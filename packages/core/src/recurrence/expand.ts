/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { instantOfWallClock, isValidWallClock, parseWallClock, wallClockAt, type WallClock } from '../transform/zone.js';
import { RRule } from './rrule-module.js';

/**
 * Expansion of a recurring series' rule in the series time zone, the way the
 * consolidated worker expands it (expand_recurring_series_worker.go), so a
 * preview or a conflict check shows the times the worker will store:
 * - the rule repeats in wall-clock time: an event at 18:00 stays at 18:00
 *   local across a DST change;
 * - a wall-clock time that does not exist (spring-forward gap) is shifted
 *   forward by the gap, and one that occurs twice (fall-back overlap) takes the
 *   later instant, like PostgreSQL;
 * - UNTIL is compared as wall-clock numbers, whether or not it ends in `Z`.
 *
 * The shared fixture services/consolidated-worker-go/testdata/rrule_expansion_cases.json
 * holds both implementations to the same results.
 */

/**
 * One occurrence of a recurring series.
 *
 * @consumer typed expandRecurrence
 */
export interface RecurrenceOccurrence {
  /** Start instant, UTC ISO 8601 (`2027-03-17T22:00:00.000Z`). */
  start: string;
  /** End instant (start plus the duration), UTC ISO 8601. */
  end: string;
  /** Calendar date of the start in the series time zone, `YYYY-MM-DD`. */
  date: string;
}

/**
 * Input to {@link expandRecurrence}. Give `durationMs` or `end`, not both.
 *
 * @consumer typed expandRecurrence
 */
export interface ExpandRecurrenceOptions {
  /** The rule: `FREQ=WEEKLY;BYDAY=WE;COUNT=10`, with or without a leading `RRULE:`. */
  rrule: string;
  /** Wall-clock start of the first occurrence in `timeZone`, `YYYY-MM-DDTHH:MM[:SS]`. */
  dtstart: string;
  /** IANA zone the rule repeats in, such as `America/Detroit`. */
  timeZone: string;
  /** Length of each occurrence in milliseconds. */
  durationMs?: number;
  /** Wall-clock end of the first occurrence in `timeZone`; the duration is the time between it and `dtstart`. */
  end?: string;
  /** Most occurrences to return. */
  limit: number;
  /** First local date to include, `YYYY-MM-DD`; earlier occurrences are skipped. */
  from?: string;
  /** Last local date to include, `YYYY-MM-DD` (inclusive: the window ends at 23:59:59 that day). */
  until?: string;
}

/**
 * Thrown for input {@link expandRecurrence} cannot use.
 *
 * @consumer app
 */
export class RecurrenceError extends RangeError {
  override name = 'RecurrenceError';
}

const DATE_RE = /^(\d{4})-(\d{2})-(\d{2})$/;

/** Wall-clock fields of a `YYYY-MM-DD` date at the given clock time; null when the date is not real. Internal (not in the barrel). */
export function parseDate(value: string, hour: number, minute: number, second: number): WallClock | null {
  const m = DATE_RE.exec(value);
  if (!m) return null;
  const w: WallClock = { year: +m[1], month: +m[2], day: +m[3], hour, minute, second };
  return isValidWallClock(w) ? w : null;
}

/** A wall clock as a floating `Date`: its fields stored as UTC, the way rrule.js expands without a TZID. */
function floating(w: WallClock): Date {
  const d = new Date(0);
  d.setUTCFullYear(w.year, w.month - 1, w.day);
  d.setUTCHours(w.hour, w.minute, w.second, 0);
  return d;
}

function fieldsOf(d: Date): WallClock {
  return {
    year: d.getUTCFullYear(),
    month: d.getUTCMonth() + 1,
    day: d.getUTCDate(),
    hour: d.getUTCHours(),
    minute: d.getUTCMinutes(),
    second: d.getUTCSeconds(),
  };
}

const pad = (n: number, width = 2) => String(n).padStart(width, '0');
const dateOf = (w: WallClock) => `${pad(w.year, 4)}-${pad(w.month)}-${pad(w.day)}`;

/** Last representable floating instant rrule.js iterates to when no `until` is given. */
const FAR_FUTURE = new Date(Date.UTC(9999, 11, 31, 23, 59, 59));

/** The `FREQ=…` part of a rule, without a leading `RRULE:`; throws when the rule has no FREQ or several lines. */
function ruleBody(rrule: string): string {
  if (typeof rrule !== 'string') throw new RecurrenceError('A recurrence rule is required.');
  const body = rrule.trim().replace(/^RRULE:/i, '');
  if (/[\r\n]/.test(body)) throw new RecurrenceError('Pass the rule alone: DTSTART comes from dtstart.');
  if (!/(^|;)FREQ=/i.test(body)) throw new RecurrenceError(`The recurrence rule has no FREQ: ${JSON.stringify(rrule)}.`);
  return body;
}

/**
 * Occurrences of a recurring series, in order, as the consolidated worker
 * would create them: at most `limit`, starting no earlier than `from` (or
 * `dtstart`) and ending with the rule's own end or the end of the local day
 * `until`. Throws {@link RecurrenceError} for a rule, date, zone or duration
 * it cannot use.
 *
 * @consumer app
 */
export function expandRecurrence(options: ExpandRecurrenceOptions): RecurrenceOccurrence[] {
  const { timeZone, limit } = options;
  const start = parseWallClock(options.dtstart);
  if (!start) throw new RecurrenceError(`dtstart must be a wall-clock time YYYY-MM-DDTHH:MM[:SS] (got ${JSON.stringify(options.dtstart)}).`);
  if (!Number.isInteger(limit) || limit < 1) throw new RecurrenceError(`limit must be a positive integer (got ${String(limit)}).`);

  let firstStartMs: number;
  try {
    firstStartMs = instantOfWallClock(timeZone, start, 'later');
  } catch (e) {
    throw new RecurrenceError((e as Error).message);
  }

  let durationMs: number;
  if (options.end !== undefined) {
    if (options.durationMs !== undefined) throw new RecurrenceError('Give durationMs or end, not both.');
    const end = parseWallClock(options.end);
    if (!end) throw new RecurrenceError(`end must be a wall-clock time YYYY-MM-DDTHH:MM[:SS] (got ${JSON.stringify(options.end)}).`);
    durationMs = instantOfWallClock(timeZone, end, 'later') - firstStartMs;
  } else {
    if (options.durationMs === undefined) throw new RecurrenceError('Give durationMs or end.');
    durationMs = options.durationMs;
  }
  if (!Number.isFinite(durationMs) || durationMs <= 0) throw new RecurrenceError('An occurrence must end after it starts.');

  let after = floating(start);
  if (options.from !== undefined) {
    const from = parseDate(options.from, 0, 0, 0);
    if (!from) throw new RecurrenceError(`from must be a date YYYY-MM-DD (got ${JSON.stringify(options.from)}).`);
    if (floating(from) > after) after = floating(from);
  }
  let before = FAR_FUTURE;
  if (options.until !== undefined) {
    const until = parseDate(options.until, 23, 59, 59);
    if (!until) throw new RecurrenceError(`until must be a date YYYY-MM-DD (got ${JSON.stringify(options.until)}).`);
    before = floating(until);
  }

  const body = ruleBody(options.rrule);
  let dates: Date[];
  try {
    const rule = new RRule({ ...RRule.parseString(body), dtstart: floating(start), tzid: null });
    dates = after > before ? [] : rule.between(after, before, true, (_d, i) => i < limit);
  } catch (e) {
    throw new RecurrenceError(`The recurrence rule cannot be read: ${JSON.stringify(options.rrule)} (${(e as Error).message}).`);
  }

  return dates.map((d) => {
    const startMs = instantOfWallClock(timeZone, fieldsOf(d), 'later');
    return {
      start: new Date(startMs).toISOString(),
      end: new Date(startMs + durationMs).toISOString(),
      date: dateOf(wallClockAt(timeZone, startMs)),
    };
  });
}
