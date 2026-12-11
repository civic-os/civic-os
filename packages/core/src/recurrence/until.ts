/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { RecurrenceError, parseDate } from './expand.js';

/**
 * The UNTIL value for a series that ends on `date` (`YYYY-MM-DD`): the end of
 * that day in the series' own time, `YYYYMMDDT235959`, with no `Z`, so the last
 * date is included. Recurring series store dtstart as a wall-clock time, and
 * both rrule.js and the worker compare UNTIL as wall-clock numbers.
 *
 * @consumer app
 */
export function untilFromEndDate(date: string): string {
  const w = typeof date === 'string' ? parseDate(date, 23, 59, 59) : null;
  if (!w) throw new RecurrenceError(`The end date must be YYYY-MM-DD (got ${JSON.stringify(date)}).`);
  return date.replaceAll('-', '') + 'T235959';
}
