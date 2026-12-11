// Copyright (C) 2023-2026 Civic OS, L3C
// SPDX-License-Identifier: AGPL-3.0-or-later

package main

import (
	"encoding/json"
	"os"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"
)

func date(s string) time.Time {
	d, err := time.Parse("2006-01-02", s)
	if err != nil {
		panic(err)
	}
	return d
}

// ----------------------------------------------------------------------------
// Shared fixture: the same cases @civic-os/core's expandRecurrence runs, so the
// previews and the worker cannot drift apart.
// ----------------------------------------------------------------------------

type expansionCase struct {
	Name     string `json:"name"`
	TZ       string `json:"tz"`
	Dtstart  string `json:"dtstart"`
	RRule    string `json:"rrule"`
	From     string `json:"from"`
	Until    string `json:"until"`
	Expected []struct {
		Date  string `json:"date"`
		Start string `json:"start"`
	} `json:"expected"`
}

func TestExpandWindow_SharedFixture(t *testing.T) {
	raw, err := os.ReadFile("testdata/rrule_expansion_cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		Cases []expansionCase `json:"cases"`
	}
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatal(err)
	}
	if len(fixture.Cases) < 10 {
		t.Fatalf("fixture has %d cases, want more than 10", len(fixture.Cases))
	}

	w := &ExpandRecurringSeriesWorker{}
	for _, c := range fixture.Cases {
		t.Run(c.Name, func(t *testing.T) {
			dtstart, err := time.Parse("2006-01-02T15:04:05", c.Dtstart)
			if err != nil {
				t.Fatal(err)
			}
			series := &SeriesRecord{RRULE: c.RRule, Dtstart: dtstart, Timezone: strPtr(c.TZ)}
			var from *time.Time
			if c.From != "" {
				f := date(c.From)
				from = &f
			}
			expansion, err := w.expandWindow(series, from, date(c.Until))
			if err != nil {
				t.Fatal(err)
			}
			planned := planOccurrences(expansion.Occurrences, seriesLocation(series), map[string]bool{})

			var got, want []string
			for _, p := range planned {
				got = append(got, p.Date+" "+p.Start.UTC().Format(time.RFC3339))
			}
			for _, e := range c.Expected {
				want = append(want, e.Date+" "+e.Start)
			}
			if !reflect.DeepEqual(got, want) {
				t.Errorf("occurrences =\n  %v\nwant\n  %v", got, want)
			}
		})
	}
}

// ----------------------------------------------------------------------------
// expandWindow: the lower bound, the inclusive end and exhaustion
// ----------------------------------------------------------------------------

func TestExpandWindow_LowerBoundSkipsEarlierDates(t *testing.T) {
	tz := "America/Detroit"
	series := &SeriesRecord{
		RRULE:    "FREQ=WEEKLY;BYDAY=WE",
		Dtstart:  time.Date(2027, 3, 3, 18, 0, 0, 0, time.UTC),
		Timezone: &tz,
	}
	from := date("2027-03-17")
	exp, err := (&ExpandRecurringSeriesWorker{}).expandWindow(series, &from, date("2027-03-31"))
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, o := range exp.Occurrences {
		got = append(got, o.Format(time.RFC3339))
	}
	// 18:00 EDT is 22:00Z; Mar 3 and Mar 10 are before the lower bound
	assertDates(t, got, []string{"2027-03-17T22:00:00Z", "2027-03-24T22:00:00Z", "2027-03-31T22:00:00Z"})
	if exp.Exhausted {
		t.Error("open-ended rule reported exhausted")
	}
	if want := date("2027-03-31"); !exp.ExpandedThrough.Equal(want) {
		t.Errorf("ExpandedThrough = %v, want %v", exp.ExpandedThrough, want)
	}
}

func TestExpandWindow_LowerBoundBeforeDtstartStartsAtDtstart(t *testing.T) {
	series := &SeriesRecord{RRULE: "FREQ=DAILY;COUNT=2", Dtstart: time.Date(2027, 3, 3, 9, 0, 0, 0, time.UTC)}
	from := date("2020-01-01")
	exp, err := (&ExpandRecurringSeriesWorker{}).expandWindow(series, &from, date("2027-12-31"))
	if err != nil {
		t.Fatal(err)
	}
	if len(exp.Occurrences) != 2 || !exp.Occurrences[0].Equal(time.Date(2027, 3, 3, 9, 0, 0, 0, time.UTC)) {
		t.Fatalf("occurrences = %v, want 2 from dtstart", exp.Occurrences)
	}
}

func TestExpandWindow_LowerBoundAfterUntilIsEmpty(t *testing.T) {
	series := &SeriesRecord{RRULE: "FREQ=DAILY", Dtstart: time.Date(2027, 3, 1, 9, 0, 0, 0, time.UTC)}
	from := date("2027-04-02")
	exp, err := (&ExpandRecurringSeriesWorker{}).expandWindow(series, &from, date("2027-04-01"))
	if err != nil {
		t.Fatal(err)
	}
	if len(exp.Occurrences) != 0 {
		t.Fatalf("occurrences = %v, want none", exp.Occurrences)
	}
}

func TestExpandWindow_ExhaustedRuleReportsItsLastDate(t *testing.T) {
	// Weekly Tuesday 18:00 Los Angeles through Jan 26 (local UNTIL): the last
	// occurrence is 2027-01-27 02:00Z, but its local date is Jan 26.
	tz := "America/Los_Angeles"
	series := &SeriesRecord{
		RRULE:    "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270126T235959",
		Dtstart:  time.Date(2027, 1, 5, 18, 0, 0, 0, time.UTC),
		Timezone: &tz,
	}
	exp, err := (&ExpandRecurringSeriesWorker{}).expandWindow(series, nil, date("2029-01-01"))
	if err != nil {
		t.Fatal(err)
	}
	if !exp.Exhausted || !exp.ExpandedThrough.Equal(date("2027-01-26")) || len(exp.Occurrences) != 4 {
		t.Fatalf("got exhausted=%t through=%v n=%d, want true 2027-01-26 4", exp.Exhausted, exp.ExpandedThrough, len(exp.Occurrences))
	}
}

func TestExpandWindow_BoundedRuleBeyondWindowIsNotExhausted(t *testing.T) {
	series := &SeriesRecord{RRULE: "FREQ=DAILY;COUNT=150", Dtstart: time.Date(2027, 1, 1, 9, 0, 0, 0, time.UTC)}
	exp, err := (&ExpandRecurringSeriesWorker{}).expandWindow(series, nil, date("2027-03-01"))
	if err != nil {
		t.Fatal(err)
	}
	// Jan 1 through Mar 1 is 60 days
	if exp.Exhausted || len(exp.Occurrences) != 60 || !exp.ExpandedThrough.Equal(date("2027-03-01")) {
		t.Fatalf("got exhausted=%t n=%d through=%v, want false 60 2027-03-01", exp.Exhausted, len(exp.Occurrences), exp.ExpandedThrough)
	}

	// A later tick continues from the next day and reaches the end
	from := date("2027-03-02")
	rest, err := (&ExpandRecurringSeriesWorker{}).expandWindow(series, &from, date("2029-01-01"))
	if err != nil {
		t.Fatal(err)
	}
	if !rest.Exhausted || len(rest.Occurrences) != 90 || !rest.ExpandedThrough.Equal(date("2027-05-30")) {
		t.Fatalf("got exhausted=%t n=%d through=%v, want true 90 2027-05-30", rest.Exhausted, len(rest.Occurrences), rest.ExpandedThrough)
	}
}

func TestExpandWindow_UntilIsTheWholeLocalDay(t *testing.T) {
	// 23:30 Los Angeles on the window's last day is still inside it
	tz := "America/Los_Angeles"
	series := &SeriesRecord{RRULE: "FREQ=DAILY", Dtstart: time.Date(2027, 3, 1, 23, 30, 0, 0, time.UTC), Timezone: &tz}
	exp, err := (&ExpandRecurringSeriesWorker{}).expandWindow(series, nil, time.Date(2027, 3, 2, 0, 0, 0, 0, time.UTC))
	if err != nil {
		t.Fatal(err)
	}
	if len(exp.Occurrences) != 2 {
		t.Fatalf("occurrences = %v, want Mar 1 and Mar 2", exp.Occurrences)
	}
}

// ----------------------------------------------------------------------------
// expansionTarget
// ----------------------------------------------------------------------------

func TestExpansionTarget(t *testing.T) {
	cfg := expansionConfig{HorizonDays: 180, MaxDays: 730}
	// 2027-03-10 03:00Z is still Mar 9 in Detroit
	now := time.Date(2027, 3, 10, 3, 0, 0, 0, time.UTC)
	detroit := "America/Detroit"

	tests := []struct {
		name string
		rule string
		tz   *string
		cfg  expansionConfig
		want string
	}{
		{"open-ended rule: the horizon", "FREQ=WEEKLY;BYDAY=WE", &detroit, cfg, "2027-09-05"},
		{"COUNT: the cap", "FREQ=WEEKLY;BYDAY=WE;COUNT=40", &detroit, cfg, "2029-03-08"},
		{"UNTIL: the cap", "FREQ=WEEKLY;BYDAY=WE;UNTIL=20271231T235959", &detroit, cfg, "2029-03-08"},
		{"UNTIL with Z: the cap", "FREQ=WEEKLY;BYDAY=WE;UNTIL=20271231T000000Z", &detroit, cfg, "2029-03-08"},
		{"today in UTC without a zone", "FREQ=DAILY", nil, cfg, "2027-09-06"},
		{"a cap below the horizon never shortens bounded rules", "FREQ=DAILY;COUNT=5", &detroit, expansionConfig{HorizonDays: 180, MaxDays: 60}, "2027-09-05"},
		{"an unreadable rule: the horizon", "NOT A RULE", &detroit, cfg, "2027-09-05"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := expansionTarget(&SeriesRecord{RRULE: tt.rule, Timezone: tt.tz}, now, tt.cfg)
			if got.Format("2006-01-02") != tt.want {
				t.Errorf("expansionTarget = %s, want %s", got.Format("2006-01-02"), tt.want)
			}
		})
	}
}

func TestCalendarDate_KeepsTheJobArgumentDate(t *testing.T) {
	// SQL writes expand_until as midnight UTC of a date
	var args ExpandRecurringSeriesArgs
	if err := json.Unmarshal([]byte(`{"series_id":5,"expand_until":"2027-04-20T00:00:00Z","from":"2027-01-26T00:00:00Z"}`), &args); err != nil {
		t.Fatal(err)
	}
	if got := calendarDate(args.ExpandUntil); !got.Equal(date("2027-04-20")) {
		t.Errorf("until = %v", got)
	}
	if args.From == nil || !calendarDate(*args.From).Equal(date("2027-01-26")) {
		t.Errorf("from = %v", args.From)
	}

	// Jobs inserted before v0.89.0 have no from
	var old ExpandRecurringSeriesArgs
	if err := json.Unmarshal([]byte(`{"series_id":5,"expand_until":"2027-04-20T00:00:00Z"}`), &old); err != nil {
		t.Fatal(err)
	}
	if old.From != nil {
		t.Errorf("from = %v, want nil", old.From)
	}
	if b, _ := json.Marshal(old); strings.Contains(string(b), "from") {
		t.Errorf("marshaled %s, want no from", b)
	}
}

// ----------------------------------------------------------------------------
// Job options and the expanded_until write
// ----------------------------------------------------------------------------

func TestExpandRecurringSeriesArgs_UniquePerSeries(t *testing.T) {
	opts := ExpandRecurringSeriesArgs{}.InsertOpts()
	if !opts.UniqueOpts.ByArgs {
		t.Fatal("UniqueOpts.ByArgs = false, want true (one waiting expansion per series)")
	}
	// Unfinished states only, so a later sweep can queue the series again
	want := []string{"available", "pending", "retryable", "running", "scheduled"}
	var got []string
	for _, s := range opts.UniqueOpts.ByState {
		got = append(got, string(s))
	}
	sort.Strings(got)
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("UniqueOpts.ByState = %v, want %v", got, want)
	}

	typ := reflect.TypeOf(ExpandRecurringSeriesArgs{})
	var unique []string
	for i := 0; i < typ.NumField(); i++ {
		if typ.Field(i).Tag.Get("river") == "unique" {
			unique = append(unique, typ.Field(i).Name)
		}
	}
	if w := []string{"SeriesID"}; !reflect.DeepEqual(unique, w) {
		t.Fatalf(`fields tagged river:"unique" = %v, want %v`, unique, w)
	}
}

func TestUpdateExpandedUntilSQL_NeverLowers(t *testing.T) {
	if !strings.Contains(updateExpandedUntilSQL, "GREATEST(expanded_until, $1::date)") {
		t.Fatalf("updateExpandedUntilSQL = %q, want GREATEST(expanded_until, $1::date)", updateExpandedUntilSQL)
	}
}
