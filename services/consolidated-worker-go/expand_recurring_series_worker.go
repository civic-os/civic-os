package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"regexp"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/riverqueue/river"
	"github.com/riverqueue/river/rivertype"
	"github.com/teambition/rrule-go"
)

// ============================================================================
// Job Definition: Expand Recurring Series
// ============================================================================

// ExpandRecurringSeriesArgs defines the arguments for expanding a recurring series.
//
// ExpandUntil and From are dates in the series time zone, carried as midnight UTC
// (the SQL functions write to_char(date::timestamptz, ...Z) with the database in
// UTC); only their date part is read. The worker expands at least to the end of
// ExpandUntil, and further when expansionTarget says so. From, set by the sweep,
// starts the expansion on that date so it never reaches into the past; without it
// the expansion starts at dtstart.
type ExpandRecurringSeriesArgs struct {
	SeriesID    int64      `json:"series_id" river:"unique"`
	ExpandUntil time.Time  `json:"expand_until"`
	From        *time.Time `json:"from,omitempty"`
}

// Kind returns the job type identifier for River routing
func (ExpandRecurringSeriesArgs) Kind() string {
	return "expand_recurring_series"
}

// InsertOpts specifies River job insertion options.
//
// One waiting or running expansion per series: a job inserted from Go while another
// for the same series has not finished is skipped as a duplicate (SeriesID is the
// only river:"unique" field). Finished jobs do not count, so the next sweep can queue
// again. Jobs the SQL functions insert directly carry no unique key and are not
// de-duplicated; expanding twice is safe because planOccurrences skips dates that
// already have an instance row.
func (ExpandRecurringSeriesArgs) InsertOpts() river.InsertOpts {
	return river.InsertOpts{
		Queue:       "recurring",
		MaxAttempts: 10,
		Priority:    2,
		UniqueOpts: river.UniqueOpts{
			ByArgs: true,
			ByState: []rivertype.JobState{
				rivertype.JobStateAvailable,
				rivertype.JobStatePending,
				rivertype.JobStateRetryable,
				rivertype.JobStateRunning,
				rivertype.JobStateScheduled,
			},
		},
	}
}

// ============================================================================
// Series Data Structures
// ============================================================================

// SeriesRecord represents a time_slot_series row
type SeriesRecord struct {
	ID               int64
	GroupID          *int64
	EntityTable      string
	EntityTemplate   map[string]interface{}
	RRULE            string
	Dtstart          time.Time
	Duration         time.Duration
	Timezone         *string
	TimeSlotProperty string
	Status           string
	ExpandedUntil    *time.Time
	CreatedBy        *string
}

// TableColumnInfo caches column existence checks for a target table.
// Queried once per expansion to avoid per-INSERT schema lookups.
type TableColumnInfo struct {
	HasCreatedBy bool
}

// ============================================================================
// Worker Implementation: Expand Recurring Series Worker
// ============================================================================

// ExpandRecurringSeriesWorker implements River's Worker interface
type ExpandRecurringSeriesWorker struct {
	river.WorkerDefaults[ExpandRecurringSeriesArgs]
	dbPool                     *pgxpool.Pool
	recurringSeriesHorizonDays int
	recurringSeriesMaxDays     int
}

// Defaults for RECURRING_SERIES_HORIZON_DAYS and RECURRING_SERIES_MAX_DAYS.
const (
	defaultRecurringSeriesHorizonDays = 180
	defaultRecurringSeriesMaxDays     = 730
)

// expansionConfig says how far ahead series are expanded, in days from today in
// the series time zone.
type expansionConfig struct {
	HorizonDays int // open-ended rules (no COUNT or UNTIL)
	MaxDays     int // bounded rules (COUNT or UNTIL): their end, but no further than this
}

func (w *ExpandRecurringSeriesWorker) expansionConfig() expansionConfig {
	return expansionConfig{HorizonDays: w.recurringSeriesHorizonDays, MaxDays: w.recurringSeriesMaxDays}
}

// Work executes the series expansion job
func (w *ExpandRecurringSeriesWorker) Work(ctx context.Context, job *river.Job[ExpandRecurringSeriesArgs]) error {
	startTime := time.Now()
	log.Printf("[Job %d] Starting recurring series expansion (attempt %d/%d)", job.ID, job.Attempt, job.MaxAttempts)
	log.Printf("[Job %d] Series ID: %d, Expand Until: %s", job.ID, job.Args.SeriesID, job.Args.ExpandUntil.Format("2006-01-02"))

	// 1. Fetch series record
	series, err := w.fetchSeries(ctx, job.Args.SeriesID)
	if err != nil {
		log.Printf("[Job %d] Error fetching series: %v", job.ID, err)
		return fmt.Errorf("failed to fetch series: %w", err)
	}

	if series.Status != "active" {
		log.Printf("[Job %d] Series status is '%s', skipping expansion", job.ID, series.Status)
		return nil
	}

	log.Printf("[Job %d] Series: entity_table=%s, rrule=%s", job.ID, series.EntityTable, series.RRULE)

	// 2. Validate template against schema (detect drift)
	driftIssues, err := w.checkSchemaDrift(ctx, series)
	if err != nil {
		log.Printf("[Job %d] Error checking schema drift: %v", job.ID, err)
		return fmt.Errorf("failed to check schema drift: %w", err)
	}

	// Separate hard drift (missing/extra columns) from JWT warnings
	var hardDrift []string
	for _, issue := range driftIssues {
		if isJWTWarning(issue) {
			log.Printf("[Job %d] JWT warning (non-blocking): %s", job.ID, issue)
		} else {
			hardDrift = append(hardDrift, issue)
		}
	}

	if len(hardDrift) > 0 {
		log.Printf("[Job %d] Schema drift detected, pausing series: %v", job.ID, hardDrift)
		err = w.pauseSeriesWithReason(ctx, series.ID, "Schema drift detected")
		if err != nil {
			log.Printf("[Job %d] Error pausing series: %v", job.ID, err)
		}

		// Notify series creator about schema drift (non-blocking, optional)
		if series.CreatedBy != nil {
			w.notifySeriesSchemasDrift(ctx, series, hardDrift, job.ID)
		}

		return nil // Don't fail the job, just skip expansion
	}

	// 2b. Check target table columns (once per expansion)
	colInfo, err := w.getTableColumnInfo(ctx, series.EntityTable)
	if err != nil {
		log.Printf("[Job %d] Error checking table columns: %v", job.ID, err)
		return fmt.Errorf("failed to check table columns: %w", err)
	}

	// 3. Parse RRULE and generate occurrences, from the lower bound (or dtstart) to
	// the later of the requested date and the series' expansion target
	target := expansionTarget(series, time.Now(), w.expansionConfig())
	until := calendarDate(job.Args.ExpandUntil)
	if target.After(until) {
		until = target
	}
	var from *time.Time
	if job.Args.From != nil {
		f := calendarDate(*job.Args.From)
		from = &f
	}
	expansion, err := w.expandWindow(series, from, until)
	if err != nil {
		log.Printf("[Job %d] Error generating occurrences: %v", job.ID, err)
		return fmt.Errorf("failed to generate occurrences: %w", err)
	}
	occurrences := expansion.Occurrences

	log.Printf("[Job %d] Generated %d potential occurrences through %s (rule exhausted: %t)",
		job.ID, len(occurrences), until.Format("2006-01-02"), expansion.Exhausted)

	// 4. Get existing instance dates to skip
	existingDates, err := w.getExistingInstanceDates(ctx, series.ID)
	if err != nil {
		log.Printf("[Job %d] Error getting existing dates: %v", job.ID, err)
		return fmt.Errorf("failed to get existing dates: %w", err)
	}

	log.Printf("[Job %d] Found %d existing instances", job.ID, len(existingDates))

	// 5. Create new instances
	created := 0
	skipped := 0
	failed := 0

	// occurrence_date is the LOCAL date in the series timezone, not the UTC date
	loc := seriesLocation(series)
	for _, planned := range planOccurrences(occurrences, loc, existingDates) {
		occDate, dateKey := planned.Start, planned.Date

		// Build time_slot from occurrence + duration
		endTime := occDate.Add(series.Duration)
		timeSlot := fmt.Sprintf("[%s,%s)",
			occDate.Format(time.RFC3339),
			endTime.Format(time.RFC3339))

		// Prepare entity record
		record := make(map[string]interface{})
		for k, v := range series.EntityTemplate {
			record[k] = v
		}
		record[series.TimeSlotProperty] = timeSlot

		// Insert entity + junction record atomically in a single transaction.
		// This prevents orphaned entities if the junction INSERT fails.
		entityID, err := w.insertEntityWithInstance(ctx, series, dateKey, record, colInfo)
		if err != nil {
			errType := classifyInsertError(err)
			log.Printf("[Job %d] Failed to insert entity for %s (%s): %v", job.ID, dateKey, errType, err)
			// Create exception junction record (outside the failed tx) for tracking
			err = w.createInstanceRecord(ctx, series.ID, dateKey, series.EntityTable, nil, true, errType)
			if err != nil {
				log.Printf("[Job %d] Failed to create exception instance: %v", job.ID, err)
			}
			if errType == "conflict_skipped" {
				skipped++
			} else {
				failed++
			}
			continue
		}

		_ = entityID // Used for logging below

		created++
	}

	// 6. Update expanded_until: the window end, or the rule's last date when it ran out
	err = w.updateExpandedUntil(ctx, series.ID, expansion.ExpandedThrough)
	if err != nil {
		log.Printf("[Job %d] Error updating expanded_until: %v", job.ID, err)
		return fmt.Errorf("failed to update expanded_until: %w", err)
	}

	duration := time.Since(startTime)
	log.Printf("[Job %d] ✓ Completed: %d created, %d conflict_skipped, %d insert_failed, took %v", job.ID, created, skipped, failed, duration)

	return nil
}

// fetchSeries retrieves series record from database
func (w *ExpandRecurringSeriesWorker) fetchSeries(ctx context.Context, seriesID int64) (*SeriesRecord, error) {
	query := `
		SELECT
			id, group_id, entity_table, entity_template, rrule,
			dtstart, duration::text, timezone, time_slot_property, status,
			expanded_until, created_by
		FROM metadata.time_slot_series
		WHERE id = $1
	`

	var series SeriesRecord
	var templateJSON []byte
	var durationStr string

	err := w.dbPool.QueryRow(ctx, query, seriesID).Scan(
		&series.ID, &series.GroupID, &series.EntityTable, &templateJSON,
		&series.RRULE, &series.Dtstart, &durationStr, &series.Timezone,
		&series.TimeSlotProperty, &series.Status, &series.ExpandedUntil,
		&series.CreatedBy,
	)
	if err != nil {
		return nil, err
	}

	// Parse template JSON
	if err := json.Unmarshal(templateJSON, &series.EntityTemplate); err != nil {
		return nil, fmt.Errorf("failed to parse entity_template: %w", err)
	}

	// Parse duration (PostgreSQL interval to Go duration)
	series.Duration, err = parsePGInterval(durationStr)
	if err != nil {
		return nil, fmt.Errorf("failed to parse duration: %w", err)
	}

	return &series, nil
}

// seriesExpansion is the result of expanding a series over a window of local dates.
type seriesExpansion struct {
	// Occurrences are UTC start instants inside the window, in rule order.
	Occurrences []time.Time
	// Exhausted is true when the rule has no occurrence after the window.
	Exhausted bool
	// ExpandedThrough is the local date the series is expanded through: the
	// window's last date, or the rule's last occurrence date when it is exhausted
	// (the window's last date if the rule never produced one).
	ExpandedThrough time.Time
}

// ruleIterator is the part of rrule.RRule and rrule.Set the expansion uses.
type ruleIterator interface {
	Between(after, before time.Time, inc bool) []time.Time
	Before(dt time.Time, inc bool) time.Time
	After(dt time.Time, inc bool) time.Time
}

// parseSeriesRule parses the series rule with its wall-clock dtstart.
//
// dtstart is stored as TIMESTAMP (wall-clock local time) in the database. pgx reads
// it as time.Time tagged with UTC, but the numeric values represent local wall-clock
// time, and the rule repeats those numbers (a "floating" expansion). UNTIL is read
// the same way whether or not it ends in Z (rrule-go parses both in UTC), so it is
// compared as wall-clock numbers too. convertToUTC() then resolves each result in
// the series time zone.
func parseSeriesRule(series *SeriesRecord) (ruleIterator, error) {
	ruleStr := fmt.Sprintf("DTSTART:%s\nRRULE:%s",
		series.Dtstart.Format("20060102T150405"),
		series.RRULE)

	ruleSet, err := rrule.StrToRRuleSet(ruleStr)
	if err == nil {
		return ruleSet, nil
	}
	// Try simpler format if the full format fails
	rule, err := rrule.StrToRRule(series.RRULE)
	if err != nil {
		return nil, fmt.Errorf("failed to parse RRULE: %w", err)
	}
	rule.DTStart(series.Dtstart)
	return rule, nil
}

// expandWindow returns the series' occurrences from the start of local date from
// (nil: from dtstart) through the end of local date until, both in the series time
// zone (only the date part of each is read), with whether the rule ends inside the
// window.
func (w *ExpandRecurringSeriesWorker) expandWindow(series *SeriesRecord, from *time.Time, until time.Time) (seriesExpansion, error) {
	rule, err := parseSeriesRule(series)
	if err != nil {
		return seriesExpansion{}, err
	}
	loc := seriesLocation(series)

	lower := series.Dtstart
	if from != nil {
		if f := calendarDate(*from); f.After(lower) {
			lower = f
		}
	}
	lastDay := calendarDate(until)
	upper := lastDay.Add(24*time.Hour - time.Second) // 23:59:59 wall clock

	result := seriesExpansion{ExpandedThrough: lastDay}
	if !lower.After(upper) {
		result.Occurrences = convertToUTC(rule.Between(lower, upper, true), loc)
	}
	if rule.After(upper, false).IsZero() {
		result.Exhausted = true
		if last := rule.Before(upper, true); !last.IsZero() {
			result.ExpandedThrough = calendarDate(last)
		}
	}
	return result, nil
}

// generateOccurrences returns the series' occurrence start instants (UTC) from
// dtstart through the end of local date until.
func (w *ExpandRecurringSeriesWorker) generateOccurrences(series *SeriesRecord, until time.Time) ([]time.Time, error) {
	expansion, err := w.expandWindow(series, nil, until)
	return expansion.Occurrences, err
}

// calendarDate keeps the date part of t's own numbers (midnight, tagged UTC). Job
// arguments carry local dates as midnight UTC, and floating rule results carry
// wall-clock numbers tagged UTC, so neither is converted.
func calendarDate(t time.Time) time.Time {
	y, m, d := t.Date()
	return time.Date(y, m, d, 0, 0, 0, 0, time.UTC)
}

// ruleIsBounded reports whether the rule ends by itself (COUNT or UNTIL).
func ruleIsBounded(rule string) bool {
	opt, err := rrule.StrToROption(rule)
	if err != nil {
		return false
	}
	return opt.Count > 0 || !opt.Until.IsZero()
}

// expansionTarget is the local date a series should be expanded through: today in
// the series time zone plus HorizonDays for an open-ended rule, or plus MaxDays for
// a bounded one (never less than the horizon), so a bounded series reaches its own
// end unless that is further away than the cap. The rule's end stops the expansion
// sooner by itself.
func expansionTarget(series *SeriesRecord, now time.Time, cfg expansionConfig) time.Time {
	today := calendarDate(now.In(seriesLocation(series)))
	days := cfg.HorizonDays
	if ruleIsBounded(series.RRULE) && cfg.MaxDays > days {
		days = cfg.MaxDays
	}
	return today.AddDate(0, 0, days)
}

// seriesLocation returns the series' IANA timezone, or UTC when it is unset or invalid.
func seriesLocation(series *SeriesRecord) *time.Location {
	if series.Timezone == nil || *series.Timezone == "" {
		return time.UTC
	}
	loc, err := time.LoadLocation(*series.Timezone)
	if err != nil {
		log.Printf("[Warning] Invalid timezone '%s', falling back to UTC: %v", *series.Timezone, err)
		return time.UTC
	}
	return loc
}

// occurrenceDate returns the YYYY-MM-DD key stored in time_slot_instances.occurrence_date:
// the occurrence's date in the series timezone. occ is the UTC instant from
// generateOccurrences; formatting it directly would give the UTC date, which is the
// neighbouring day for evening occurrences west of UTC and morning ones east of it
// (and skipped/doubled dates across DST changes). split_series_from_date's split
// date, UNTIL and the instance de-duplication all compare against this local date.
func occurrenceDate(occ time.Time, loc *time.Location) string {
	return occ.In(loc).Format("2006-01-02")
}

// convertToUTC converts a slice of wall-clock times (numbers tagged UTC, as rrule
// returns them for a wall-clock dtstart) in loc to UTC instants.
// This ensures storage is always UTC while respecting wall-clock DST transitions.
func convertToUTC(times []time.Time, loc *time.Location) []time.Time {
	result := make([]time.Time, len(times))
	for i, t := range times {
		result[i] = wallClockInstant(t, loc)
	}
	return result
}

// wallClockInstant resolves a wall-clock time in loc to a UTC instant exactly as
// PostgreSQL's `timestamp AT TIME ZONE loc` does, so the worker and the SQL
// split functions agree inside DST transition hours (time.Date picks the
// other offset in some zones):
//   - ambiguous time (clocks fall back): the offset in effect AFTER the transition
//   - nonexistent time (clocks spring forward): the offset in effect BEFORE it
//
// wall carries the wall-clock numbers; its own location is ignored. Pinned by
// testdata/dst_wallclock_cases.json, which tests/functional/recurring-dst-agreement-test.sh
// also checks against PostgreSQL.
func wallClockInstant(wall time.Time, loc *time.Location) time.Time {
	naive := time.Date(wall.Year(), wall.Month(), wall.Day(), wall.Hour(), wall.Minute(), wall.Second(), 0, time.UTC)

	// Offsets in effect a day either side (no zone changes offset twice within 48 h)
	_, offBefore := naive.Add(-24 * time.Hour).In(loc).Zone()
	_, offAfter := naive.Add(24 * time.Hour).In(loc).Zone()

	candBefore := naive.Add(-time.Duration(offBefore) * time.Second)
	candAfter := naive.Add(-time.Duration(offAfter) * time.Second)
	if offBefore == offAfter {
		return candBefore
	}

	offsetAt := func(t time.Time) int { _, off := t.In(loc).Zone(); return off }
	validBefore := offsetAt(candBefore) == offBefore
	validAfter := offsetAt(candAfter) == offAfter

	switch {
	case validBefore && validAfter:
		return candAfter // ambiguous: PostgreSQL takes the later (post-transition) offset
	case validAfter:
		return candAfter
	default:
		return candBefore // valid only before the transition, or nonexistent (gap)
	}
}

// plannedOccurrence is one occurrence the expansion will create.
type plannedOccurrence struct {
	Date  string    // occurrence_date: local date in the series timezone
	Start time.Time // UTC start instant
}

// planOccurrences turns generated occurrences into the ones to create: keyed by
// local date (occurrenceDate), skipping dates already in time_slot_instances and
// any date repeated within the batch (first wins). Repeats inside a batch used to
// insert an entity whose instance row then hit ON CONFLICT DO NOTHING, leaving a
// booking that no series knew about.
func planOccurrences(occurrences []time.Time, loc *time.Location, existing map[string]bool) []plannedOccurrence {
	seen := make(map[string]bool, len(existing)+len(occurrences))
	for date := range existing {
		seen[date] = true
	}
	planned := make([]plannedOccurrence, 0, len(occurrences))
	for _, occ := range occurrences {
		date := occurrenceDate(occ, loc)
		if seen[date] {
			continue
		}
		seen[date] = true
		planned = append(planned, plannedOccurrence{Date: date, Start: occ})
	}
	return planned
}

// getExistingInstanceDates returns a map of already-expanded dates
func (w *ExpandRecurringSeriesWorker) getExistingInstanceDates(ctx context.Context, seriesID int64) (map[string]bool, error) {
	return existingInstanceDates(ctx, w.dbPool, seriesID)
}

// existingInstanceDates returns the local dates that already have a
// time_slot_instances row for the series. Cancelled and conflict_skipped rows count:
// they are tombstones, so an expansion never recreates those dates.
func existingInstanceDates(ctx context.Context, pool *pgxpool.Pool, seriesID int64) (map[string]bool, error) {
	query := `
		SELECT occurrence_date
		FROM metadata.time_slot_instances
		WHERE series_id = $1
	`

	rows, err := pool.Query(ctx, query, seriesID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	dates := make(map[string]bool)
	for rows.Next() {
		var date time.Time
		if err := rows.Scan(&date); err != nil {
			return nil, err
		}
		dates[date.Format("2006-01-02")] = true
	}

	return dates, rows.Err()
}

// getTableColumnInfo queries information_schema once to check which standard
// columns exist on the target table. Called once per expansion, not per INSERT.
func (w *ExpandRecurringSeriesWorker) getTableColumnInfo(ctx context.Context, tableName string) (*TableColumnInfo, error) {
	query := `
		SELECT EXISTS(
			SELECT 1 FROM information_schema.columns
			WHERE table_schema = 'public' AND table_name = $1 AND column_name = 'created_by'
		)
	`
	info := &TableColumnInfo{}
	err := w.dbPool.QueryRow(ctx, query, tableName).Scan(&info.HasCreatedBy)
	return info, err
}

// insertEntityRecord inserts a new entity record and returns its ID.
// Each INSERT runs in its own transaction with JWT GUC set so that
// current_user_id() returns the series creator's UUID. One tx per occurrence
// ensures a single conflict doesn't roll back all inserts.
func (w *ExpandRecurringSeriesWorker) insertEntityRecord(ctx context.Context, tableName string, record map[string]interface{}, createdBy *string, colInfo *TableColumnInfo) (int64, error) {
	// Begin a transaction so we can set the JWT GUC
	tx, err := w.dbPool.Begin(ctx)
	if err != nil {
		return 0, fmt.Errorf("failed to begin transaction: %w", err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck // rollback is a no-op after commit

	// Set JWT claims GUC so current_user_id() works for column defaults.
	// The 'true' arg scopes to this transaction; auto-resets when conn returns to pool.
	// UUID format is validated as defense-in-depth against JSON injection.
	if createdBy != nil {
		if !uuidPattern.MatchString(*createdBy) {
			return 0, fmt.Errorf("invalid created_by UUID format: %s", *createdBy)
		}
		claimsJSON := fmt.Sprintf(`{"sub":"%s","role":"authenticated"}`, *createdBy)
		_, err = tx.Exec(ctx, "SELECT set_config('request.jwt.claims', $1, true)", claimsJSON)
		if err != nil {
			return 0, fmt.Errorf("failed to set JWT GUC: %w", err)
		}
	}

	// Build INSERT query dynamically
	columns := make([]string, 0, len(record)+1)
	values := make([]interface{}, 0, len(record)+1)
	placeholders := make([]string, 0, len(record)+1)

	i := 1
	for col, val := range record {
		columns = append(columns, col)
		values = append(values, val)
		placeholders = append(placeholders, fmt.Sprintf("$%d", i))
		i++
	}

	// Only add created_by if the column actually exists on the target table
	if createdBy != nil && colInfo.HasCreatedBy {
		columns = append(columns, "created_by")
		values = append(values, *createdBy)
		placeholders = append(placeholders, fmt.Sprintf("$%d", i))
	}

	query := fmt.Sprintf(
		"INSERT INTO public.%s (%s) VALUES (%s) RETURNING id",
		tableName,
		joinStrings(columns, ", "),
		joinStrings(placeholders, ", "),
	)

	var entityID int64
	err = tx.QueryRow(ctx, query, values...).Scan(&entityID)
	if err != nil {
		return 0, err
	}

	if err = tx.Commit(ctx); err != nil {
		return 0, fmt.Errorf("failed to commit: %w", err)
	}

	return entityID, nil
}

// insertEntityWithInstance atomically inserts an entity record AND its junction
// record in a single transaction. This prevents orphaned entities when the
// junction INSERT fails (e.g., due to a unique constraint on series_id + occurrence_date).
func (w *ExpandRecurringSeriesWorker) insertEntityWithInstance(
	ctx context.Context, series *SeriesRecord, occurrenceDate string,
	record map[string]interface{}, colInfo *TableColumnInfo,
) (int64, error) {
	tx, err := w.dbPool.Begin(ctx)
	if err != nil {
		return 0, fmt.Errorf("failed to begin transaction: %w", err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck // rollback is a no-op after commit

	// Set JWT claims GUC so current_user_id() works for column defaults
	if series.CreatedBy != nil {
		if !uuidPattern.MatchString(*series.CreatedBy) {
			return 0, fmt.Errorf("invalid created_by UUID format: %s", *series.CreatedBy)
		}
		claimsJSON := fmt.Sprintf(`{"sub":"%s","role":"authenticated"}`, *series.CreatedBy)
		_, err = tx.Exec(ctx, "SELECT set_config('request.jwt.claims', $1, true)", claimsJSON)
		if err != nil {
			return 0, fmt.Errorf("failed to set JWT GUC: %w", err)
		}
	}

	// 1. Build and execute entity INSERT
	columns := make([]string, 0, len(record)+1)
	values := make([]interface{}, 0, len(record)+1)
	placeholders := make([]string, 0, len(record)+1)

	i := 1
	for col, val := range record {
		columns = append(columns, col)
		values = append(values, val)
		placeholders = append(placeholders, fmt.Sprintf("$%d", i))
		i++
	}

	if series.CreatedBy != nil && colInfo.HasCreatedBy {
		columns = append(columns, "created_by")
		values = append(values, *series.CreatedBy)
		placeholders = append(placeholders, fmt.Sprintf("$%d", i))
	}

	entityQuery := fmt.Sprintf(
		"INSERT INTO public.%s (%s) VALUES (%s) RETURNING id",
		series.EntityTable,
		joinStrings(columns, ", "),
		joinStrings(placeholders, ", "),
	)

	var entityID int64
	err = tx.QueryRow(ctx, entityQuery, values...).Scan(&entityID)
	if err != nil {
		return 0, err
	}

	// 2. Insert junction record in the same transaction
	instanceQuery := `
		INSERT INTO metadata.time_slot_instances
		(series_id, occurrence_date, entity_table, entity_id, is_exception, exception_type)
		VALUES ($1, $2, $3, $4, $5, NULLIF($6, ''))
		ON CONFLICT (series_id, occurrence_date) DO NOTHING
	`
	_, err = tx.Exec(ctx, instanceQuery,
		series.ID, occurrenceDate, series.EntityTable, &entityID, false, "")
	if err != nil {
		return 0, fmt.Errorf("failed to create instance record: %w", err)
	}

	if err = tx.Commit(ctx); err != nil {
		return 0, fmt.Errorf("failed to commit: %w", err)
	}

	return entityID, nil
}

// createInstanceRecord creates a junction record
func (w *ExpandRecurringSeriesWorker) createInstanceRecord(ctx context.Context, seriesID int64, occurrenceDate string, entityTable string, entityID *int64, isException bool, exceptionType string) error {
	query := `
		INSERT INTO metadata.time_slot_instances
		(series_id, occurrence_date, entity_table, entity_id, is_exception, exception_type)
		VALUES ($1, $2, $3, $4, $5, NULLIF($6, ''))
		ON CONFLICT (series_id, occurrence_date) DO NOTHING
	`

	_, err := w.dbPool.Exec(ctx, query, seriesID, occurrenceDate, entityTable, entityID, isException, exceptionType)
	return err
}

// updateExpandedUntilSQL never lowers expanded_until: a job for a nearer date (the
// creation job's default, or a manual expansion) must not undo a longer expansion.
// GREATEST ignores NULL, so a series without a value takes the new date.
const updateExpandedUntilSQL = `
		UPDATE metadata.time_slot_series
		SET expanded_until = GREATEST(expanded_until, $1::date)
		WHERE id = $2
	`

// updateExpandedUntil raises the series expanded_until field to the given local date
func (w *ExpandRecurringSeriesWorker) updateExpandedUntil(ctx context.Context, seriesID int64, expandedUntil time.Time) error {
	_, err := w.dbPool.Exec(ctx, updateExpandedUntilSQL, expandedUntil.Format("2006-01-02"), seriesID)
	return err
}

// checkSchemaDrift validates template against current schema
func (w *ExpandRecurringSeriesWorker) checkSchemaDrift(ctx context.Context, series *SeriesRecord) ([]string, error) {
	templateJSON, err := json.Marshal(series.EntityTemplate)
	if err != nil {
		return nil, err
	}

	query := `
		SELECT field, issue
		FROM metadata.validate_template_against_schema($1, $2)
	`

	rows, err := w.dbPool.Query(ctx, query, series.EntityTable, templateJSON)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var issues []string
	for rows.Next() {
		var field, issue string
		if err := rows.Scan(&field, &issue); err != nil {
			return nil, err
		}
		issues = append(issues, fmt.Sprintf("%s: %s", field, issue))
	}

	return issues, rows.Err()
}

// pauseSeriesWithReason pauses a series due to an issue
func (w *ExpandRecurringSeriesWorker) pauseSeriesWithReason(ctx context.Context, seriesID int64, reason string) error {
	query := `
		UPDATE metadata.time_slot_series
		SET status = 'needs_attention'
		WHERE id = $1
	`

	_, err := w.dbPool.Exec(ctx, query, seriesID)
	return err
}

// ============================================================================
// Helper Functions
// ============================================================================

// parsePGInterval parses a PostgreSQL interval string to Go duration
func parsePGInterval(interval string) (time.Duration, error) {
	// PostgreSQL intervals can be in various formats:
	// "02:00:00" (HH:MM:SS)
	// "1 day 02:00:00"
	// "PT2H" (ISO 8601)

	// Try simple HH:MM:SS format first
	d, err := time.ParseDuration(
		interval + "s",
	)
	if err == nil {
		return d, nil
	}

	// Try parsing as hours:minutes:seconds
	var hours, minutes, seconds int
	_, err = fmt.Sscanf(interval, "%d:%d:%d", &hours, &minutes, &seconds)
	if err == nil {
		return time.Duration(hours)*time.Hour +
			time.Duration(minutes)*time.Minute +
			time.Duration(seconds)*time.Second, nil
	}

	// Try "N day(s) HH:MM:SS" format (PostgreSQL multi-day interval output)
	var days int
	_, err = fmt.Sscanf(interval, "%d day %d:%d:%d", &days, &hours, &minutes, &seconds)
	if err != nil {
		// Try plural "days"
		_, err = fmt.Sscanf(interval, "%d days %d:%d:%d", &days, &hours, &minutes, &seconds)
	}
	if err == nil {
		return time.Duration(days)*24*time.Hour +
			time.Duration(hours)*time.Hour +
			time.Duration(minutes)*time.Minute +
			time.Duration(seconds)*time.Second, nil
	}

	// Fail with error instead of silent default - this will cause job retry and alert operators
	return 0, fmt.Errorf("could not parse PostgreSQL interval '%s': unsupported format", interval)
}

// joinStrings joins strings with a separator
func joinStrings(strs []string, sep string) string {
	if len(strs) == 0 {
		return ""
	}
	result := strs[0]
	for i := 1; i < len(strs); i++ {
		result += sep + strs[i]
	}
	return result
}

// uuidPattern validates UUID format to prevent JSON injection in the JWT GUC.
// The created_by column is UUID type in PostgreSQL so values are pre-validated,
// but this is defense-in-depth for the fmt.Sprintf into JSON.
var uuidPattern = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

// classifyInsertError inspects a PostgreSQL error to determine if it was a
// legitimate time-slot conflict (exclusion_violation 23P01) or some other
// failure like a missing column or NOT NULL violation. This prevents the
// worker from silently mislabeling all errors as "conflict_skipped".
func classifyInsertError(err error) string {
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && pgErr.Code == "23P01" {
		return "conflict_skipped"
	}
	return "insert_failed"
}

// isJWTWarning returns true if a schema drift issue string describes a
// NOT NULL column with a current_user_id() default. These columns will
// resolve correctly at runtime when the worker sets the JWT GUC, so they
// should not cause the series to pause.
func isJWTWarning(issue string) bool {
	return strings.Contains(issue, "current_user_id()") &&
		strings.Contains(issue, "NOT NULL")
}

// notifySeriesSchemasDrift attempts to send a notification to the series creator
// about schema drift. This is non-blocking - failures are logged but don't stop the worker.
// Requires 'series_schema_drift' notification template to be configured in metadata.notification_templates.
func (w *ExpandRecurringSeriesWorker) notifySeriesSchemasDrift(ctx context.Context, series *SeriesRecord, driftIssues []string, jobID int64) {
	// Check if the notification template exists
	var templateExists bool
	err := w.dbPool.QueryRow(ctx, `
		SELECT EXISTS(
			SELECT 1 FROM metadata.notification_templates
			WHERE name = 'series_schema_drift'
		)
	`).Scan(&templateExists)

	if err != nil || !templateExists {
		log.Printf("[Job %d] Schema drift notification skipped: template 'series_schema_drift' not configured", jobID)
		return
	}

	// Build entity data for notification template
	entityData := map[string]interface{}{
		"series_id":     series.ID,
		"group_id":      series.GroupID,
		"entity_table":  series.EntityTable,
		"drift_issues":  driftIssues,
		"drift_summary": joinStrings(driftIssues, "; "),
	}
	entityDataJSON, err := json.Marshal(entityData)
	if err != nil {
		log.Printf("[Job %d] Schema drift notification skipped: failed to marshal entity data: %v", jobID, err)
		return
	}

	// Insert notification record and queue job
	_, err = w.dbPool.Exec(ctx, `
		WITH notif AS (
			INSERT INTO metadata.notifications (user_id, template_name, entity_type, entity_id, entity_data, channels)
			VALUES ($1, 'series_schema_drift', 'time_slot_series', $2::TEXT, $3::JSONB, ARRAY['email'])
			RETURNING id
		)
		INSERT INTO river_job (state, queue, kind, args, scheduled_at)
		SELECT
			'available',
			'notifications',
			'send_notification',
			jsonb_build_object(
				'notification_id', notif.id::TEXT,
				'user_id', $1::TEXT,
				'template_name', 'series_schema_drift',
				'entity_type', 'time_slot_series',
				'entity_id', $2::TEXT,
				'entity_data', $3::JSONB,
				'channels', ARRAY['email']
			),
			NOW()
		FROM notif
	`, series.CreatedBy, series.ID, entityDataJSON)

	if err != nil {
		log.Printf("[Job %d] Schema drift notification skipped: failed to queue notification: %v", jobID, err)
		return
	}

	log.Printf("[Job %d] Schema drift notification queued for user %s", jobID, *series.CreatedBy)
}
