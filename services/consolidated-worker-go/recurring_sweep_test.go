// Copyright (C) 2023-2026 Civic OS, L3C
// SPDX-License-Identifier: AGPL-3.0-or-later

package main

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/riverqueue/river/rivertype"
)

type fakeSweepDB struct {
	series      []sweepSeries
	existing    map[int64]map[string]bool
	seriesErr   error
	existingErr map[int64]error
}

func (f *fakeSweepDB) ActiveSeries(context.Context) ([]sweepSeries, error) {
	return f.series, f.seriesErr
}

func (f *fakeSweepDB) ExistingDates(_ context.Context, id int64) (map[string]bool, error) {
	if err := f.existingErr[id]; err != nil {
		return nil, err
	}
	if f.existing[id] == nil {
		return map[string]bool{}, nil
	}
	return f.existing[id], nil
}

func datePtr(s string) *time.Time { d := date(s); return &d }

// now: 2027-03-10 15:00 in Detroit (20:00Z; EST until Mar 14)
var sweepNow = time.Date(2027, 3, 10, 20, 0, 0, 0, time.UTC)

func newTestSweep(db *fakeSweepDB, ins *fakeInserter, cfg expansionConfig) *RecurringSweepCron {
	return &RecurringSweepCron{db: db, inserter: ins, cfg: cfg, now: func() time.Time { return sweepNow }}
}

func detroitSeries(id int64, rule string, dtstart time.Time) sweepSeries {
	tz := "America/Detroit"
	return sweepSeries{SeriesRecord: SeriesRecord{ID: id, RRULE: rule, Dtstart: dtstart, Timezone: &tz, Status: "active"}}
}

func insertedArgs(t *testing.T, ins *fakeInserter) []ExpandRecurringSeriesArgs {
	t.Helper()
	var out []ExpandRecurringSeriesArgs
	for _, a := range ins.args {
		out = append(out, a.(ExpandRecurringSeriesArgs))
	}
	return out
}

func TestRecurringSweepConfig(t *testing.T) {
	tests := []struct {
		value string
		want  time.Duration
	}{
		{"", 6 * time.Hour},
		{"0", 0},
		{"30m", 30 * time.Minute},
		{" 2h ", 2 * time.Hour},
		{"often", 6 * time.Hour},
		{"-1h", 6 * time.Hour},
	}
	for _, tt := range tests {
		got := recurringSweepConfig(func(k string) string {
			if k == "RECURRING_SWEEP_INTERVAL" {
				return tt.value
			}
			return ""
		})
		if got != tt.want {
			t.Errorf("RECURRING_SWEEP_INTERVAL=%q: %s, want %s", tt.value, got, tt.want)
		}
	}
}

func TestRecurringSweep_ZeroIntervalDisables(t *testing.T) {
	c := newTestSweep(&fakeSweepDB{}, &fakeInserter{}, expansionConfig{})
	c.Start(context.Background())
	if c.done != nil {
		t.Fatal("Start with interval 0 started the ticker")
	}
	c.Stop()
}

func TestRecurringSweep_NeverQueuesThePast(t *testing.T) {
	// Daily since January, never expanded: the job starts today, not at dtstart
	s := detroitSeries(1, "FREQ=DAILY", time.Date(2027, 1, 1, 18, 0, 0, 0, time.UTC))
	ins := &fakeInserter{result: &rivertype.JobInsertResult{}}
	c := newTestSweep(&fakeSweepDB{series: []sweepSeries{s}}, ins, expansionConfig{HorizonDays: 5, MaxDays: 30})

	plan, ok, err := c.planSweep(s, map[string]bool{})
	if err != nil || !ok {
		t.Fatalf("planSweep: ok=%t err=%v", ok, err)
	}
	assertDates(t, plan.Dates, []string{"2027-03-10", "2027-03-11", "2027-03-12", "2027-03-13", "2027-03-14", "2027-03-15"})

	st := c.RunTick(context.Background())
	args := insertedArgs(t, ins)
	if st.Queued != 1 || len(args) != 1 {
		t.Fatalf("queued %d (%d inserts), want 1", st.Queued, len(args))
	}
	if a := args[0]; a.SeriesID != 1 || a.From == nil || !a.From.Equal(date("2027-03-10")) || !a.ExpandUntil.Equal(date("2027-03-15")) {
		t.Fatalf("args = %+v, want series 1 from 2027-03-10 until 2027-03-15", a)
	}
}

func TestRecurringSweep_FillsAGapBelowExpandedUntil(t *testing.T) {
	// expand_series_instances raised expanded_until to 03-31 when it queued its
	// job, which then failed for good after creating 03-10: the sweep starts today
	s := detroitSeries(1, "FREQ=WEEKLY;BYDAY=WE", time.Date(2027, 1, 6, 18, 0, 0, 0, time.UTC))
	s.ExpandedUntil = datePtr("2027-03-31")
	existing := map[string]bool{"2027-03-10": true}
	c := newTestSweep(&fakeSweepDB{}, &fakeInserter{}, expansionConfig{HorizonDays: 30, MaxDays: 30})

	plan, _, err := c.planSweep(s, existing)
	if err != nil {
		t.Fatal(err)
	}
	if !plan.From.Equal(date("2027-03-10")) || !plan.Until.Equal(date("2027-04-09")) {
		t.Fatalf("window %v..%v, want 2027-03-10..2027-04-09", plan.From, plan.Until)
	}
	assertDates(t, plan.Dates, []string{"2027-03-17", "2027-03-24", "2027-03-31", "2027-04-07"})
}

func TestRecurringSweep_SkipsDatesWithAnInstanceRow(t *testing.T) {
	// A cancelled or conflict_skipped instance is a row too: those dates stay empty
	s := detroitSeries(1, "FREQ=DAILY;COUNT=100", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	existing := map[string]bool{"2027-03-11": true, "2027-03-12": true}
	c := newTestSweep(&fakeSweepDB{}, &fakeInserter{}, expansionConfig{HorizonDays: 3, MaxDays: 3})

	plan, _, err := c.planSweep(s, existing)
	if err != nil {
		t.Fatal(err)
	}
	assertDates(t, plan.Dates, []string{"2027-03-10", "2027-03-13"})
}

func TestRecurringSweep_SkipsCompleteEndedAndExhaustedSeries(t *testing.T) {
	complete := detroitSeries(1, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	ended := detroitSeries(2, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	ended.EffectiveUntil = datePtr("2027-03-09")
	exhausted := detroitSeries(3, "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270302T235959", time.Date(2027, 2, 2, 18, 0, 0, 0, time.UTC))
	endsToday := detroitSeries(4, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	endsToday.EffectiveUntil = datePtr("2027-03-10")

	db := &fakeSweepDB{
		series:   []sweepSeries{complete, ended, exhausted, endsToday},
		existing: map[int64]map[string]bool{1: {"2027-03-10": true, "2027-03-11": true}},
	}
	ins := &fakeInserter{result: &rivertype.JobInsertResult{}}
	st := newTestSweep(db, ins, expansionConfig{HorizonDays: 1, MaxDays: 1}).RunTick(context.Background())

	if st.Series != 4 || st.UpToDate != 2 || st.Ended != 1 || st.Queued != 1 || st.Errors != 0 {
		t.Fatalf("stats = %+v, want 4 series, 2 up to date, 1 ended, 1 queued", st)
	}
	if args := insertedArgs(t, ins); len(args) != 1 || args[0].SeriesID != 4 {
		t.Fatalf("queued %+v, want series 4 only", args)
	}
}

func TestRecurringSweep_CountsDuplicates(t *testing.T) {
	s := detroitSeries(1, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	ins := &fakeInserter{result: &rivertype.JobInsertResult{UniqueSkippedAsDuplicate: true}}
	st := newTestSweep(&fakeSweepDB{series: []sweepSeries{s}}, ins, expansionConfig{HorizonDays: 2}).RunTick(context.Background())
	if st.Queued != 0 || st.Duplicates != 1 {
		t.Fatalf("stats = %+v, want 1 duplicate and none queued", st)
	}
}

func TestRecurringSweep_DryRunInsertsNothing(t *testing.T) {
	s := detroitSeries(7, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	ins := &fakeInserter{}
	var out bytes.Buffer
	c := newTestSweep(&fakeSweepDB{series: []sweepSeries{s}}, ins, expansionConfig{HorizonDays: 1})
	c.dryRun = true
	c.out = &out

	st := c.RunTick(context.Background())
	if len(ins.args) != 0 {
		t.Fatalf("dry run inserted %d jobs", len(ins.args))
	}
	if st.Queued != 1 {
		t.Fatalf("stats = %+v, want 1 that would be queued", st)
	}
	if want := "series 7: would queue 2 date(s) 2027-03-10..2027-03-11: 2027-03-10 2027-03-11"; strings.TrimSpace(out.String()) != want {
		t.Fatalf("output %q, want %q", out.String(), want)
	}
}

func TestRecurringSweep_ErrorsSkipOnlyTheirSeries(t *testing.T) {
	a := detroitSeries(1, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	bad := detroitSeries(2, "NOT A RULE", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	unreadable := detroitSeries(3, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	db := &fakeSweepDB{
		series:      []sweepSeries{bad, unreadable, a},
		existingErr: map[int64]error{3: errors.New("boom")},
	}
	ins := &fakeInserter{result: &rivertype.JobInsertResult{}}
	st := newTestSweep(db, ins, expansionConfig{HorizonDays: 1}).RunTick(context.Background())
	if st.Errors != 2 || st.Queued != 1 {
		t.Fatalf("stats = %+v, want 2 errors and series 1 queued", st)
	}

	// An insert failure is an error too
	failing := &fakeInserter{err: errors.New("db down")}
	st = newTestSweep(&fakeSweepDB{series: []sweepSeries{a}}, failing, expansionConfig{HorizonDays: 1}).RunTick(context.Background())
	if st.Errors != 1 || st.Queued != 0 {
		t.Fatalf("stats = %+v, want 1 error", st)
	}

	// Reading the series failing stops the tick
	st = newTestSweep(&fakeSweepDB{seriesErr: errors.New("db down")}, ins, expansionConfig{}).RunTick(context.Background())
	if st.Errors != 1 || st.Series != 0 {
		t.Fatalf("stats = %+v, want 1 error", st)
	}
}

func TestActiveSeriesSQL_ActiveOnly(t *testing.T) {
	if !strings.Contains(activeSeriesSQL, "WHERE s.status = 'active'") {
		t.Fatalf("activeSeriesSQL = %q, want only active series", activeSeriesSQL)
	}
}

// A job the SQL functions inserted has no unique key, so River cannot dedupe
// against it: the query flags the series from river_job, in every unfinished state.
func TestActiveSeriesSQL_FlagsUnfinishedJobs(t *testing.T) {
	for _, want := range []string{"j.kind = 'expand_recurring_series'", "'available'", "'pending'", "'retryable'", "'running'", "'scheduled'", "j.args->>'series_id' = s.id::text"} {
		if !strings.Contains(activeSeriesSQL, want) {
			t.Errorf("activeSeriesSQL lacks %s", want)
		}
	}
}

func TestRecurringSweep_SkipsSeriesWithAnUnfinishedJob(t *testing.T) {
	s := detroitSeries(3, "FREQ=DAILY", time.Date(2027, 3, 1, 18, 0, 0, 0, time.UTC))
	s.Queued = true
	for _, dry := range []bool{false, true} {
		ins := &fakeInserter{}
		var out bytes.Buffer
		c := newTestSweep(&fakeSweepDB{series: []sweepSeries{s}}, ins, expansionConfig{HorizonDays: 1})
		c.dryRun, c.out = dry, &out
		st := c.RunTick(context.Background())
		if len(ins.args) != 0 || st.Queued != 0 || st.Duplicates != 1 {
			t.Fatalf("dry run %t: inserted %d, stats %+v; want nothing inserted and 1 already queued", dry, len(ins.args), st)
		}
		if !strings.HasPrefix(out.String(), "series 3: already queued 2 date(s) 2027-03-10..2027-03-11") {
			t.Fatalf("dry run %t: output %q", dry, out.String())
		}
	}
}
