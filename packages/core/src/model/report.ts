/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * The bucket kinds `report_periods()` produces (v0.99.0). `fiscal_year` starts at the instance's
 * `fiscal_year_start_month`.
 *
 * @consumer typed ReportView
 */
export type ReportBucketKind = 'month' | 'quarter' | 'year' | 'fiscal_year';

/**
 * Which bucket a stat card shows: the one holding today (`current`), the one before it (`previous`), or the
 * most recent one before today that has a row in the report (`last_complete`), for data that arrives late.
 *
 * @consumer typed ReportView
 */
export type ReportPeriodChoice = 'current' | 'previous' | 'last_complete';

/**
 * What a stat card compares its value with: nothing, the bucket before it, or the same bucket a year earlier.
 *
 * @consumer typed ReportView
 */
export type ReportComparison = 'none' | 'prior_period' | 'prior_year';

/**
 * How a measure's value is formatted.
 *
 * @consumer typed ReportMeasure
 */
export type ReportMeasureFormat = 'number' | 'money' | 'percent' | 'hours';

/**
 * Whether totals of a measure may be summed: across axes and periods (`additive`), across axis values only
 * (`snapshot`), or never (`non_additive`, such as an unduplicated count).
 *
 * @consumer typed ReportMeasure
 */
export type ReportAdditivity = 'additive' | 'snapshot' | 'non_additive';

/**
 * Which direction of change is good news, for the color of a comparison.
 *
 * @consumer typed ReportMeasure
 */
export type ReportTrend = 'up_is_good' | 'down_is_good' | 'neutral';

/**
 * A measure of a registered report: one column of its VIEW (v0.99.0).
 *
 * @consumer typed ReportView
 */
export interface ReportMeasure {
  measure_key: string;
  column_name: string;
  /** Translated through `metadata.t()`. */
  display_name: string;
  /** Translated; NULL for none. */
  unit_label: string | null;
  format: ReportMeasureFormat;
  additivity: ReportAdditivity;
  /** The VIEW column holding the cell's distinct-person count, when the measure is suppressed by one. */
  cell_size_column: string | null;
  /** The VIEW's boolean small-cell flag: true when the value is withheld (the value column is then NULL). */
  suppressed_column: string | null;
  trend: ReportTrend;
  sort_order: number;
}

/**
 * A breakdown axis of a registered report (v0.99.0).
 *
 * @consumer typed ReportView
 */
export interface ReportAxis {
  axis_key: string;
  column_name: string;
  /** Translated through `metadata.t()`. */
  display_name: string;
  /** A registered dimension, or NULL for a plain breakdown. */
  dimension_key: string | null;
  is_demographic: boolean;
  /** `includes_descendants` when a parent's row counts its subtree. */
  rollup: 'includes_descendants' | 'leaf';
  /** The VIEW's boolean marking the all-values row; NULL means that row has a NULL axis value. */
  all_values_column: string | null;
  /** The value a stat card pins when its widget does not; NULL pins the all-values row. */
  default_pin: string | null;
  sort_order: number;
}

/**
 * A row of `public.schema_report_views` (v0.99.0): a report VIEW registered with `register_report_view()`,
 * named by a stable key so widgets survive a change of VIEW or columns.
 *
 * @consumer app
 */
export interface ReportView {
  report_key: string;
  /** The VIEW in `public` that holds the report now. */
  view_name: string;
  pack_key: string | null;
  /** Translated through `metadata.t()`. */
  display_name: string;
  description: string | null;
  /** The columns that make a row unique; a stat card pins every one of them. */
  grain_columns: string[];
  period_column: string;
  bucket_kind_column: string | null;
  /** `owner` VIEWs total rows the viewer may not be able to list. */
  runs_as: 'invoker' | 'owner';
  default_measure_key: string;
  default_bucket_kind: ReportBucketKind;
  default_period: ReportPeriodChoice;
  default_comparison: ReportComparison;
  sort_order: number;
  measures: ReportMeasure[];
  axes: ReportAxis[];
  /** Registered columns the VIEW no longer has; a report with any is treated as missing. */
  missing_columns: string[];
}
