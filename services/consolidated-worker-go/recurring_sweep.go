// Copyright (C) 2023-2026 Civic OS, L3C
// SPDX-License-Identifier: AGPL-3.0-or-later

package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/riverqueue/river"
	"github.com/riverqueue/river/riverdriver/riverpgxv5"
)

// ============================================================================
// Recurring Sweep Cron (v0.89.0)
//
// Series used to be expanded once, when they were created or rescheduled, to 90
// days ahead, so longer and open-ended series ran out of occurrences. Every
// RECURRING_SWEEP_INTERVAL this cron looks at each active series and, when dates
// between today and its expansion target (expansionTarget) have no instance row
// yet, queues an expand_recurring_series job for them. It only queues: the job
// inserts the records, with the same conflict handling as at creation.
//
// Guards, since nothing reviews what it creates:
//   - never into the past: the job starts today in the series time zone
//     (ExpandRecurringSeriesArgs.From). Not at expanded_until: expand_series_instances
//     raises it when it queues its job, so a job that failed for good would leave
//     a gap below it that the sweep must still fill;
//   - never a date with an instance row, cancelled and conflict_skipped included;
//   - only series with status 'active' whose effective_until is unset or not past;
//   - one unfinished job per series: River's unique key dedupes jobs inserted from
//     Go (ExpandRecurringSeriesArgs.InsertOpts), and activeSeriesSQL flags a series
//     with any unfinished expansion job, since the SQL functions insert theirs
//     without a unique key.
//
// `consolidated-worker recurring-sweep [--dry-run]` runs one tick and prints, per
// series, the dates it queued or would queue.
//
// Like FileReconcileCron, a Go ticker, not a River periodic job.
// ============================================================================

const defaultRecurringSweepInterval = 6 * time.Hour

// recurringSweepConfig reads RECURRING_SWEEP_INTERVAL (Go duration, "0" disables).
// An unreadable value falls back to the default and is logged.
func recurringSweepConfig(getenv func(string) string) time.Duration {
	interval := defaultRecurringSweepInterval
	if v := strings.TrimSpace(getenv("RECURRING_SWEEP_INTERVAL")); v != "" {
		if v == "0" {
			return 0
		}
		d, err := time.ParseDuration(v)
		if err != nil || d < 0 {
			log.Printf("[RecurringSweep] Invalid RECURRING_SWEEP_INTERVAL %q, using %s", v, defaultRecurringSweepInterval)
			return interval
		}
		interval = d
	}
	return interval
}

// sweepSeries is what the sweep reads of a series.
type sweepSeries struct {
	SeriesRecord
	EffectiveUntil *time.Time
	// Queued: an expansion job for the series has not finished. River's unique
	// key covers only jobs inserted from Go; the SQL functions insert theirs
	// directly (create_recurring_series, update_series_schedule), so the sweep
	// checks river_job itself.
	Queued bool
}

// recurringSweepDB is the sweep's database access (a fake in tests).
type recurringSweepDB interface {
	// ActiveSeries returns the series with status 'active'.
	ActiveSeries(ctx context.Context) ([]sweepSeries, error)
	// ExistingDates returns the local dates that have an instance row.
	ExistingDates(ctx context.Context, seriesID int64) (map[string]bool, error)
}

// RecurringSweepCron queues expansions for series whose future occurrences are
// missing.
type RecurringSweepCron struct {
	db       recurringSweepDB
	inserter jobInserter // the River client, set before Start
	cfg      expansionConfig
	interval time.Duration
	now      func() time.Time
	dryRun   bool      // report only, insert nothing
	out      io.Writer // per-series report (the subcommand); nil logs only
	done     chan bool
}

// NewRecurringSweepCron builds the cron over the worker's pool.
func NewRecurringSweepCron(dbPool *pgxpool.Pool, cfg expansionConfig, interval time.Duration) *RecurringSweepCron {
	return &RecurringSweepCron{
		db:       &pgRecurringSweepDB{pool: dbPool},
		cfg:      cfg,
		interval: interval,
		now:      time.Now,
	}
}

// Start runs one tick at once, then one every interval. An interval of 0 disables it.
func (c *RecurringSweepCron) Start(ctx context.Context) {
	if c.interval <= 0 {
		log.Println("[RecurringSweep] Disabled (RECURRING_SWEEP_INTERVAL=0)")
		return
	}
	// The goroutine keeps its own copy: Stop nils c.done after closing it.
	done := make(chan bool)
	c.done = done
	go func() {
		c.RunTick(ctx)
		ticker := time.NewTicker(c.interval)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				c.RunTick(ctx)
			case <-done:
				return
			case <-ctx.Done():
				return
			}
		}
	}()
	log.Printf("[RecurringSweep] Started - every %s (horizon %d days, bounded series up to %d)", c.interval, c.cfg.HorizonDays, c.cfg.MaxDays)
}

// Stop ends the ticker goroutine.
func (c *RecurringSweepCron) Stop() {
	if c.done != nil {
		close(c.done)
		c.done = nil
	}
	log.Println("[RecurringSweep] Stopped")
}

// sweepStats counts what one tick did, for its log line.
type sweepStats struct {
	Series     int // active series read
	Ended      int // effective_until in the past
	UpToDate   int // no missing dates up to the target
	Queued     int // jobs inserted (or that would be, in a dry run)
	Duplicates int // a job for the series was already waiting
	Errors     int
}

// sweepPlan is what the sweep would queue for one series.
type sweepPlan struct {
	From, Until time.Time // local dates
	Dates       []string  // local dates without an instance row
}

// planSweep returns the dates a series is missing between today and its expansion
// target, all local dates in the series zone.
// ok is false when the series has ended (effective_until before today).
func (c *RecurringSweepCron) planSweep(s sweepSeries, existing map[string]bool) (plan sweepPlan, ok bool, err error) {
	loc := seriesLocation(&s.SeriesRecord)
	now := c.now()
	today := calendarDate(now.In(loc))
	if s.EffectiveUntil != nil && calendarDate(*s.EffectiveUntil).Before(today) {
		return sweepPlan{}, false, nil
	}

	from := today
	plan = sweepPlan{From: from, Until: expansionTarget(&s.SeriesRecord, now, c.cfg)}
	if from.After(plan.Until) {
		return plan, true, nil
	}

	expansion, err := (&ExpandRecurringSeriesWorker{}).expandWindow(&s.SeriesRecord, &from, plan.Until)
	if err != nil {
		return plan, true, err
	}
	for _, p := range planOccurrences(expansion.Occurrences, loc, existing) {
		plan.Dates = append(plan.Dates, p.Date)
	}
	return plan, true, nil
}

// RunTick looks at every active series once and queues the expansions needed.
// Each series logs and skips its own failures.
func (c *RecurringSweepCron) RunTick(ctx context.Context) sweepStats {
	var st sweepStats
	series, err := c.db.ActiveSeries(ctx)
	if err != nil {
		log.Printf("[RecurringSweep] Error reading active series: %v", err)
		st.Errors++
		return st
	}
	st.Series = len(series)

	for _, s := range series {
		existing, err := c.db.ExistingDates(ctx, s.ID)
		if err != nil {
			log.Printf("[RecurringSweep] Series %d: error reading its instances: %v", s.ID, err)
			st.Errors++
			continue
		}
		plan, ok, err := c.planSweep(s, existing)
		switch {
		case err != nil:
			log.Printf("[RecurringSweep] Series %d: %v", s.ID, err)
			st.Errors++
			continue
		case !ok:
			st.Ended++
			continue
		case len(plan.Dates) == 0:
			st.UpToDate++
			continue
		}

		outcome := "would queue"
		switch {
		case s.Queued:
			st.Duplicates++
			outcome = "already queued"
		case !c.dryRun:
			from := plan.From
			res, err := c.inserter.Insert(ctx, ExpandRecurringSeriesArgs{SeriesID: s.ID, ExpandUntil: plan.Until, From: &from}, nil)
			if err != nil {
				log.Printf("[RecurringSweep] Series %d: queueing failed: %v", s.ID, err)
				st.Errors++
				continue
			}
			if res.UniqueSkippedAsDuplicate {
				st.Duplicates++
				outcome = "already queued"
			} else {
				st.Queued++
				outcome = "queued"
			}
		default:
			st.Queued++
		}
		line := fmt.Sprintf("series %d: %s %d date(s) %s..%s: %s", s.ID, outcome, len(plan.Dates),
			plan.Dates[0], plan.Dates[len(plan.Dates)-1], strings.Join(plan.Dates, " "))
		log.Printf("[RecurringSweep] %s", line)
		if c.out != nil {
			fmt.Fprintln(c.out, line)
		}
	}

	verb := "queued"
	if c.dryRun {
		verb = "would queue"
	}
	log.Printf("[RecurringSweep] Tick: %d active series, %s %d, %d already queued, %d up to date, %d ended, %d errors",
		st.Series, verb, st.Queued, st.Duplicates, st.UpToDate, st.Ended, st.Errors)
	return st
}

// activeSeriesSQL reads the series the sweep considers: active ones only (paused,
// needs_attention and ended series are never extended), each with whether an
// expansion job for it is still unfinished, whoever inserted it.
const activeSeriesSQL = `
		SELECT s.id, s.rrule, s.dtstart, s.timezone, s.expanded_until, s.effective_until,
		       EXISTS (
		           SELECT 1 FROM metadata.river_job j
		           WHERE j.kind = 'expand_recurring_series'
		             AND j.state IN ('available', 'pending', 'retryable', 'running', 'scheduled')
		             AND j.args->>'series_id' = s.id::text
		       ) AS queued
		FROM metadata.time_slot_series s
		WHERE s.status = 'active'
		ORDER BY s.id
	`

// pgRecurringSweepDB reads series and instances with the worker's pool.
type pgRecurringSweepDB struct {
	pool *pgxpool.Pool
}

func (d *pgRecurringSweepDB) ActiveSeries(ctx context.Context) ([]sweepSeries, error) {
	rows, err := d.pool.Query(ctx, activeSeriesSQL)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var out []sweepSeries
	for rows.Next() {
		var s sweepSeries
		if err := rows.Scan(&s.ID, &s.RRULE, &s.Dtstart, &s.Timezone, &s.ExpandedUntil, &s.EffectiveUntil, &s.Queued); err != nil {
			return nil, err
		}
		s.Status = "active"
		out = append(out, s)
	}
	return out, rows.Err()
}

func (d *pgRecurringSweepDB) ExistingDates(ctx context.Context, seriesID int64) (map[string]bool, error) {
	return existingInstanceDates(ctx, d.pool, seriesID)
}

// runRecurringSweep is `consolidated-worker recurring-sweep [--dry-run]`: one tick,
// with the series' dates printed. It queues through an insert-only River client, so
// a running worker does the expansion.
func runRecurringSweep(args []string) int {
	fs := flag.NewFlagSet("recurring-sweep", flag.ContinueOnError)
	dryRun := fs.Bool("dry-run", false, "print what would be queued without queueing it")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	ctx := context.Background()
	pool, err := pgxpool.New(ctx, getEnv("DATABASE_URL", ""))
	if err != nil {
		log.Printf("[recurring-sweep] database: %v", err)
		return 1
	}
	defer pool.Close()

	cfg := expansionConfig{
		HorizonDays: getEnvInt("RECURRING_SERIES_HORIZON_DAYS", defaultRecurringSeriesHorizonDays),
		MaxDays:     getEnvInt("RECURRING_SERIES_MAX_DAYS", defaultRecurringSeriesMaxDays),
	}
	cron := NewRecurringSweepCron(pool, cfg, 0)
	cron.dryRun = *dryRun
	cron.out = os.Stdout
	if !*dryRun {
		client, err := river.NewClient(riverpgxv5.New(pool), &river.Config{Schema: "metadata"})
		if err != nil {
			log.Printf("[recurring-sweep] River client: %v", err)
			return 1
		}
		cron.inserter = client
	}

	st := cron.RunTick(ctx)
	if st.Errors > 0 {
		return 1
	}
	return 0
}
