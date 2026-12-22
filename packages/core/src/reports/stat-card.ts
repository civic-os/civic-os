/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

/*
 * The stat card's rules (v0.99.0, issue #279), with no I/O: which report row a card reads, which buckets it
 * asks for, which cells it shows and how two cells compare. A host runs the two requests itself:
 * `rpc/report_periods` over {@link statCardWindow}, then one read of the report's VIEW with
 * {@link statCardQuery}, and hands the answers to {@link pickStatCardCells}.
 */

import type { StatCardWidgetConfig } from '../model/dashboard.js';
import type { FilterCriteria } from '../model/query.js';
import type {
  ReportAxis,
  ReportBucketKind,
  ReportComparison,
  ReportMeasure,
  ReportPeriodChoice,
  ReportTrend,
  ReportView,
} from '../model/report.js';

const BUCKET_KINDS: readonly ReportBucketKind[] = ['month', 'quarter', 'year', 'fiscal_year'];
const PERIODS: readonly ReportPeriodChoice[] = ['current', 'previous', 'last_complete'];
const COMPARISONS: readonly ReportComparison[] = ['none', 'prior_period', 'prior_year'];

/**
 * Why a card cannot show its report: the report key is not registered, the measure key is not one of the
 * report's, or the report's VIEW has lost a registered column.
 *
 * @consumer typed StatCardPlanResult
 */
export type StatCardMissingReason = 'report' | 'measure' | 'columns';

/**
 * A card that can be read: the report and measure it shows, the bucket kind, period and comparison after the
 * widget's overrides, and the pins (column filters) that leave one row per bucket.
 *
 * @consumer typed StatCardPlanResult
 */
export interface StatCardPlan {
  kind: 'ready';
  report: ReportView;
  measure: ReportMeasure;
  bucketKind: ReportBucketKind;
  period: ReportPeriodChoice;
  comparison: ReportComparison;
  /** One filter per grain column except the period column; the bucket kind column is pinned too. */
  pins: FilterCriteria[];
  /** Problems the card works around (a pin key the report no longer has, an unknown override). */
  warnings: string[];
}

/**
 * The result of {@link planStatCard}.
 *
 * @consumer typed planStatCard
 */
export type StatCardPlanResult =
  | StatCardPlan
  | { kind: 'missing'; reason: StatCardMissingReason; warnings: string[] };

/**
 * One row of `rpc/report_periods`: a half-open `[bucket_start, bucket_end)` bucket, dates as `YYYY-MM-DD`.
 *
 * @consumer typed pickStatCardCells
 */
export interface ReportPeriodRow {
  bucket_kind: string;
  bucket_start: string;
  bucket_end: string;
}

/**
 * A cell a stat card shows: its bucket, and its value, or why there is none.
 *
 * @consumer typed StatCardCells
 */
export interface StatCardCell {
  bucket: ReportPeriodRow;
  /** `value` when the row holds a number; `suppressed` when its small-cell flag is set; `empty` with no row or a NULL. */
  state: 'value' | 'suppressed' | 'empty';
  value: number | null;
}

/**
 * The cells {@link pickStatCardCells} picked: the one shown and, with a comparison, the one it is compared
 * with. `current` is undefined when the window holds no bucket for the period (no data for `last_complete`).
 *
 * @consumer typed pickStatCardCells
 */
export interface StatCardCells {
  current: StatCardCell | undefined;
  previous: StatCardCell | undefined;
}

/**
 * How a value moved against the one it is compared with. `tone` follows the measure's trend: `good`, `bad`,
 * or `neutral` for a flat value or a `neutral` measure. `percent` is NULL when the earlier value is 0.
 *
 * @consumer typed compareStatCardCells
 */
export interface StatCardDelta {
  delta: number;
  percent: number | null;
  direction: 'up' | 'down' | 'flat';
  tone: 'good' | 'bad' | 'neutral';
}

/**
 * Resolves a stat card's config against the report registry: the report and measure it names, its bucket
 * kind, period and comparison (the widget's overrides, else the report's defaults), and one pin per grain
 * column other than the period column. An axis pin comes from the widget's `pins`, else the axis's
 * `default_pin`; a NULL pin is the all-values row. A pin key the report does not have is dropped with a
 * warning, as is an override outside the allowed values. A missing report, measure or column gives
 * `{ kind: 'missing' }`, which a card shows as "no longer in this report", never as a load error.
 *
 * @consumer app
 */
export function planStatCard(reports: readonly ReportView[], config: StatCardWidgetConfig): StatCardPlanResult {
  const warnings: string[] = [];
  const report = reports.find(r => r.report_key === config.report);
  if (!report) return { kind: 'missing', reason: 'report', warnings };
  if (report.missing_columns && report.missing_columns.length > 0) return { kind: 'missing', reason: 'columns', warnings };

  const measureKey = config.measure ?? report.default_measure_key;
  const measure = report.measures.find(m => m.measure_key === measureKey);
  if (!measure) return { kind: 'missing', reason: 'measure', warnings };

  const bucketKind = pick(config.bucket, BUCKET_KINDS, report.default_bucket_kind, 'bucket', warnings);
  const period = pick(config.period, PERIODS, report.default_period, 'period', warnings);
  const comparison = pick(config.comparison, COMPARISONS, report.default_comparison, 'comparison', warnings);

  const pinValues = config.pins ?? {};
  for (const key of Object.keys(pinValues)) {
    if (!report.axes.some(a => a.axis_key === key)) {
      warnings.push(`Stat card for report "${report.report_key}" pins axis "${key}", which the report does not have; the pin is ignored`);
    }
  }

  const pins: FilterCriteria[] = [];
  if (report.bucket_kind_column) {
    pins.push({ column: report.bucket_kind_column, operator: 'eq', value: bucketKind });
  } else if (bucketKind !== report.default_bucket_kind) {
    // The VIEW holds one bucket kind; another cannot be read from it.
    warnings.push(`Report "${report.report_key}" has only ${report.default_bucket_kind} buckets; the bucket override "${bucketKind}" is ignored`);
    return finish(report, measure, report.default_bucket_kind, period, comparison, pins, pinValues, warnings);
  }
  return finish(report, measure, bucketKind, period, comparison, pins, pinValues, warnings);
}

function finish(
  report: ReportView,
  measure: ReportMeasure,
  bucketKind: ReportBucketKind,
  period: ReportPeriodChoice,
  comparison: ReportComparison,
  pins: FilterCriteria[],
  pinValues: Record<string, string | number | null>,
  warnings: string[],
): StatCardPlan {
  for (const axis of report.axes) {
    const value = Object.prototype.hasOwnProperty.call(pinValues, axis.axis_key) ? pinValues[axis.axis_key] : axis.default_pin;
    pins.push(...axisPins(axis, value ?? null));
  }
  return { kind: 'ready', report, measure, bucketKind, period, comparison, pins, warnings };
}

/** The filters that leave one value of an axis: the all-values row for NULL, else the value's own row. */
function axisPins(axis: ReportAxis, value: string | number | null): FilterCriteria[] {
  if (value === null) {
    return axis.all_values_column
      ? [{ column: axis.all_values_column, operator: 'is', value: true }]
      : [{ column: axis.column_name, operator: 'is', value: null }];
  }
  const pins: FilterCriteria[] = [{ column: axis.column_name, operator: 'eq', value }];
  if (axis.all_values_column) pins.push({ column: axis.all_values_column, operator: 'is', value: false });
  return pins;
}

function pick<T extends string>(value: T | undefined, allowed: readonly T[], fallback: T, name: string, warnings: string[]): T {
  if (value === undefined || value === null) return fallback;
  if (allowed.includes(value)) return value;
  warnings.push(`Unknown stat card ${name} "${String(value)}"; using "${fallback}"`);
  return fallback;
}

/**
 * The date range a card asks `rpc/report_periods` for: three years back from `today` (`YYYY-MM-DD`), which
 * holds the current bucket, the previous one and either one's bucket a year earlier, for every bucket kind.
 *
 * @consumer app
 */
export function statCardWindow(today: string): { from: string; to: string } {
  return { from: shiftYears(today, -3), to: today };
}

/**
 * The VIEW read for a plan: the columns to select and the filters, which add the period column limited to
 * the window's bucket starts to the plan's pins. One request reads every candidate bucket at once.
 *
 * A `money` measure is read as `numeric`: PostgREST sends a PostgreSQL `money` column as text in the
 * database's currency format (`"$1,234.50"`), and the cast keeps the column's name in the row.
 *
 * @consumer app
 */
export function statCardQuery(plan: StatCardPlan, periods: readonly ReportPeriodRow[]): { select: string[]; filters: FilterCriteria[] } {
  const select = unique([
    plan.report.period_column,
    plan.measure.format === 'money' ? `${plan.measure.column_name}::numeric` : plan.measure.column_name,
    ...(plan.measure.suppressed_column ? [plan.measure.suppressed_column] : []),
  ]);
  const starts = unique(periods.map(p => p.bucket_start));
  return {
    select,
    filters: [...plan.pins, { column: plan.report.period_column, operator: 'in', value: starts }],
  };
}

/**
 * Picks the cells a card shows from the window's buckets and the VIEW rows {@link statCardQuery} read.
 * `current` is the bucket holding `today`, `previous` the one before it, and `last_complete` the newest
 * bucket that ended by `today` and has a row. The compared cell is the bucket before the shown one
 * (`prior_period`) or the bucket starting a year earlier (`prior_year`).
 *
 * @consumer app
 */
export function pickStatCardCells(
  plan: StatCardPlan,
  periods: readonly ReportPeriodRow[],
  rows: readonly Record<string, unknown>[],
  today: string,
): StatCardCells {
  const buckets = [...periods].sort((a, b) => compare(a.bucket_start, b.bucket_start));
  const byStart = new Map<string, Record<string, unknown>>();
  for (const row of rows) {
    const start = dateOf(row[plan.report.period_column]);
    if (start) byStart.set(start, row);
  }

  const nowIndex = buckets.findIndex(b => b.bucket_start <= today && today < b.bucket_end);
  let index: number;
  if (plan.period === 'current') {
    index = nowIndex;
  } else if (plan.period === 'previous') {
    index = nowIndex > 0 ? nowIndex - 1 : -1;
  } else {
    index = -1;
    for (let i = buckets.length - 1; i >= 0; i--) {
      if (buckets[i].bucket_end <= today && byStart.has(buckets[i].bucket_start)) {
        index = i;
        break;
      }
    }
  }
  if (index < 0) return { current: undefined, previous: undefined };

  const cell = (bucket: ReportPeriodRow | undefined): StatCardCell | undefined =>
    bucket ? toCell(plan.measure, bucket, byStart.get(bucket.bucket_start)) : undefined;

  let earlier: ReportPeriodRow | undefined;
  if (plan.comparison === 'prior_period') {
    earlier = index > 0 ? buckets[index - 1] : undefined;
  } else if (plan.comparison === 'prior_year') {
    const start = shiftYears(buckets[index].bucket_start, -1);
    earlier = buckets.find(b => b.bucket_start === start);
  }
  return { current: cell(buckets[index]), previous: cell(earlier) };
}

function toCell(measure: ReportMeasure, bucket: ReportPeriodRow, row: Record<string, unknown> | undefined): StatCardCell {
  if (!row) return { bucket, state: 'empty', value: null };
  if (measure.suppressed_column && row[measure.suppressed_column] === true) return { bucket, state: 'suppressed', value: null };
  const value = toNumber(row[measure.column_name]);
  return value === null ? { bucket, state: 'empty', value: null } : { bucket, state: 'value', value };
}

/**
 * Compares a shown cell with the earlier one, coloring the change by the measure's trend. Undefined when
 * either cell has no value (suppressed or empty), so a card never shows a change it cannot back.
 *
 * @consumer app
 */
export function compareStatCardCells(
  current: StatCardCell | undefined,
  previous: StatCardCell | undefined,
  trend: ReportTrend,
): StatCardDelta | undefined {
  if (current?.state !== 'value' || previous?.state !== 'value') return undefined;
  const now = current.value as number;
  const before = previous.value as number;
  const delta = now - before;
  const direction = delta > 0 ? 'up' : delta < 0 ? 'down' : 'flat';
  const tone =
    direction === 'flat' || trend === 'neutral'
      ? 'neutral'
      : (direction === 'up') === (trend === 'up_is_good') ? 'good' : 'bad';
  return { delta, percent: before === 0 ? null : (delta / Math.abs(before)) * 100, direction, tone };
}

function toNumber(value: unknown): number | null {
  if (typeof value === 'number') return Number.isFinite(value) ? value : null;
  if (typeof value === 'string' && value.trim() !== '') {
    const n = Number(value);
    return Number.isFinite(n) ? n : null;
  }
  return null;
}

/** The `YYYY-MM-DD` part of a date or timestamp value, or undefined. */
function dateOf(value: unknown): string | undefined {
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}/.test(value) ? value.slice(0, 10) : undefined;
}

/** `YYYY-MM-DD` moved by whole years; February 29 becomes February 28 in a common year. */
function shiftYears(date: string, years: number): string {
  const year = Number(date.slice(0, 4)) + years;
  const month = date.slice(5, 7);
  let day = date.slice(8, 10);
  if (month === '02' && day === '29' && !isLeap(year)) day = '28';
  return `${String(year).padStart(4, '0')}-${month}-${day}`;
}

function isLeap(year: number): boolean {
  return (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
}

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function unique<T>(values: readonly T[]): T[] {
  return [...new Set(values)];
}
