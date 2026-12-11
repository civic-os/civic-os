/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import { RecurrenceError, expandRecurrence } from './expand.js';
import { untilFromEndDate } from './until.js';

const HOUR = 3_600_000;

describe('untilFromEndDate', () => {
  it('returns the end of that day with no Z', () => {
    expect(untilFromEndDate('2027-04-20')).toBe('20270420T235959');
  });

  it('includes the end date when expanded', () => {
    const got = expandRecurrence({
      rrule: `FREQ=WEEKLY;BYDAY=TU;UNTIL=${untilFromEndDate('2027-04-20')}`,
      dtstart: '2027-04-06T18:00',
      timeZone: 'America/Los_Angeles',
      durationMs: HOUR,
      limit: 10,
    });
    expect(got.map((o) => o.date)).toEqual(['2027-04-06', '2027-04-13', '2027-04-20']);
  });

  it.each(['2027-02-29', '20270420', '', 'not a date', undefined as unknown as string])('rejects %j', (value) => {
    expect(() => untilFromEndDate(value)).toThrow(RecurrenceError);
  });
});
