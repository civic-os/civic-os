/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, inject, it } from 'vitest';
import { RecurrenceError, expandRecurrence } from './expand.js';

interface ExpansionCase {
  name: string;
  tz: string;
  dtstart: string;
  rrule: string;
  from?: string;
  until: string;
  expected: Array<{ date: string; start: string }>;
}

declare module 'vitest' {
  export interface ProvidedContext {
    rruleExpansionCases: { cases: ExpansionCase[] };
  }
}

const HOUR = 60 * 60 * 1000;
const iso = (s: string) => new Date(s).toISOString();

describe('expandRecurrence: shared fixture with the consolidated worker', () => {
  const { cases } = inject('rruleExpansionCases');

  it('has cases to run', () => {
    expect(cases.length).toBeGreaterThan(10);
  });

  it.each(cases.map((c) => [c.name, c] as const))('%s', (_name, c) => {
    const got = expandRecurrence({
      rrule: c.rrule,
      dtstart: c.dtstart,
      timeZone: c.tz,
      durationMs: 2 * HOUR,
      limit: 500,
      ...(c.from === undefined ? {} : { from: c.from }),
      until: c.until,
    });
    expect(got.map((o) => ({ date: o.date, start: o.start }))).toEqual(
      c.expected.map((e) => ({ date: e.date, start: iso(e.start) })),
    );
    for (const o of got) expect(Date.parse(o.end) - Date.parse(o.start)).toBe(2 * HOUR);
  });
});

describe('expandRecurrence', () => {
  const weekly = { rrule: 'FREQ=WEEKLY;BYDAY=WE', dtstart: '2027-03-03T18:00', timeZone: 'America/Detroit' };

  it('keeps 18:00 local across the March 2027 DST change in Detroit', () => {
    const got = expandRecurrence({ ...weekly, durationMs: HOUR, limit: 3 });
    expect(got).toEqual([
      { date: '2027-03-03', start: iso('2027-03-03T23:00:00Z'), end: iso('2027-03-04T00:00:00Z') },
      { date: '2027-03-10', start: iso('2027-03-10T23:00:00Z'), end: iso('2027-03-11T00:00:00Z') },
      { date: '2027-03-17', start: iso('2027-03-17T22:00:00Z'), end: iso('2027-03-17T23:00:00Z') },
    ]);
  });

  it('stops at limit for an open-ended rule without until', () => {
    expect(expandRecurrence({ ...weekly, durationMs: HOUR, limit: 7 })).toHaveLength(7);
  });

  it('stops at the rule end before limit', () => {
    expect(expandRecurrence({ ...weekly, rrule: 'FREQ=WEEKLY;COUNT=2', durationMs: HOUR, limit: 100 })).toHaveLength(2);
  });

  it('accepts a leading RRULE: and surrounding space', () => {
    const got = expandRecurrence({ ...weekly, rrule: '  RRULE:FREQ=WEEKLY;BYDAY=WE ', durationMs: HOUR, limit: 2 });
    expect(got.map((o) => o.date)).toEqual(['2027-03-03', '2027-03-10']);
  });

  it('takes the duration from end, measured as elapsed time in the zone', () => {
    // 01:00 to 03:00 on the spring-forward night is one hour of elapsed time.
    const got = expandRecurrence({
      rrule: 'FREQ=DAILY;COUNT=1',
      dtstart: '2027-03-14T01:00',
      end: '2027-03-14T03:00',
      timeZone: 'America/New_York',
      limit: 1,
    });
    expect(Date.parse(got[0].end) - Date.parse(got[0].start)).toBe(HOUR);
  });

  it('returns nothing when from is after until', () => {
    expect(expandRecurrence({ ...weekly, durationMs: HOUR, limit: 5, from: '2027-04-01', until: '2027-03-31' })).toEqual([]);
  });

  it('ignores a from before dtstart', () => {
    const got = expandRecurrence({ ...weekly, durationMs: HOUR, limit: 1, from: '2020-01-01' });
    expect(got[0].date).toBe('2027-03-03');
  });

  it('ignores a TZID in the rule: the zone comes from timeZone', () => {
    const got = expandRecurrence({ ...weekly, rrule: 'FREQ=WEEKLY;TZID=Asia/Tokyo', durationMs: HOUR, limit: 1 });
    expect(got[0].start).toBe(iso('2027-03-03T23:00:00Z'));
  });

  it.each([
    ['a rule without FREQ', { rrule: 'BYDAY=WE' }, /no FREQ/],
    ['an empty rule', { rrule: '' }, /no FREQ/],
    ['a rule that is not a string', { rrule: undefined as unknown as string }, /rule is required/],
    ['a DTSTART line in the rule', { rrule: 'DTSTART:20270303T180000\nRRULE:FREQ=WEEKLY' }, /rule alone/],
    ['an unknown property', { rrule: 'FREQ=WEEKLY;FOO=1' }, /cannot be read/],
    ['an unknown frequency', { rrule: 'FREQ=SOMETIMES' }, /cannot be read/],
    ['a bad weekday', { rrule: 'FREQ=WEEKLY;BYDAY=XX' }, /cannot be read/],
    ['a bad UNTIL', { rrule: 'FREQ=WEEKLY;UNTIL=2027' }, /cannot be read/],
    ['a bad dtstart', { dtstart: '2027-02-30T18:00' }, /dtstart/],
    ['an unknown zone', { timeZone: 'Mars/Olympus_Mons' }, /Unknown time zone/],
    ['a missing zone', { timeZone: '' }, /time zone is required/],
    ['a zero limit', { limit: 0 }, /limit/],
    ['a fractional limit', { limit: 1.5 }, /limit/],
    ['a bad from', { from: '2027-13-01' }, /from must be a date/],
    ['a bad until', { until: '03/31/2027' }, /until must be a date/],
    ['no duration', { durationMs: undefined }, /durationMs or end/],
    ['both duration forms', { end: '2027-03-03T19:00' }, /not both/],
    ['a bad end', { durationMs: undefined, end: '2027-03-03 19:00' }, /end must be/],
    ['an end before the start', { durationMs: undefined, end: '2027-03-03T17:00' }, /end after it starts/],
    ['a zero duration', { durationMs: 0 }, /end after it starts/],
    ['a NaN duration', { durationMs: Number.NaN }, /end after it starts/],
  ])('throws RecurrenceError for %s', (_name, override, message) => {
    const options = { ...weekly, durationMs: HOUR, limit: 5, ...override };
    expect(() => expandRecurrence(options)).toThrow(RecurrenceError);
    expect(() => expandRecurrence(options)).toThrow(message);
  });

  it('names its error class', () => {
    expect(new RecurrenceError('x').name).toBe('RecurrenceError');
    expect(new RecurrenceError('x')).toBeInstanceOf(RangeError);
  });
});
