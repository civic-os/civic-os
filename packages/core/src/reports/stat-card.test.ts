/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import type { ReportView } from '../model/report.js';
import type { StatCardPlan } from './stat-card.js';
import { compareStatCardCells, pickStatCardCells, planStatCard, statCardQuery, statCardWindow } from './stat-card.js';

function report(overrides: Partial<ReportView> = {}): ReportView {
  return {
    report_key: 'tool_borrowers',
    view_name: 'report_tool_borrowers',
    pack_key: null,
    display_name: 'Tool borrowers',
    description: null,
    grain_columns: ['bucket_kind', 'bucket_start', 'category_id', 'all_categories'],
    period_column: 'bucket_start',
    bucket_kind_column: 'bucket_kind',
    runs_as: 'invoker',
    default_measure_key: 'borrowers',
    default_bucket_kind: 'month',
    default_period: 'current',
    default_comparison: 'none',
    sort_order: 0,
    measures: [
      {
        measure_key: 'borrowers',
        column_name: 'borrowers',
        display_name: 'Borrowers',
        unit_label: null,
        format: 'number',
        additivity: 'non_additive',
        cell_size_column: 'borrowers',
        suppressed_column: 'borrowers_suppressed',
        trend: 'up_is_good',
        sort_order: 0,
      },
      {
        measure_key: 'reservations',
        column_name: 'reservations',
        display_name: 'Reservations',
        unit_label: null,
        format: 'number',
        additivity: 'additive',
        cell_size_column: null,
        suppressed_column: null,
        trend: 'neutral',
        sort_order: 1,
      },
    ],
    axes: [
      {
        axis_key: 'category',
        column_name: 'category_id',
        display_name: 'Category',
        dimension_key: 'tool_category',
        is_demographic: false,
        rollup: 'includes_descendants',
        all_values_column: 'all_categories',
        default_pin: null,
        sort_order: 0,
      },
    ],
    missing_columns: [],
    ...overrides,
  };
}

function ready(result: ReturnType<typeof planStatCard>): StatCardPlan {
  if (result.kind !== 'ready') throw new Error(`expected a plan, got ${result.kind}`);
  return result;
}

const months = (starts: string[]) =>
  starts.map(start => {
    const [y, m] = start.split('-').map(Number);
    const end = m === 12 ? `${y + 1}-01-01` : `${y}-${String(m + 1).padStart(2, '0')}-01`;
    return { bucket_kind: 'month', bucket_start: start, bucket_end: end };
  });

describe('planStatCard', () => {
  it('uses the report defaults and pins the bucket kind and the all-values row', () => {
    const plan = ready(planStatCard([report()], { report: 'tool_borrowers' }));
    expect(plan.measure.measure_key).toBe('borrowers');
    expect(plan).toMatchObject({ bucketKind: 'month', period: 'current', comparison: 'none', warnings: [] });
    expect(plan.pins).toEqual([
      { column: 'bucket_kind', operator: 'eq', value: 'month' },
      { column: 'all_categories', operator: 'is', value: true },
    ]);
  });

  it('applies the widget overrides and a value pin', () => {
    const plan = ready(
      planStatCard([report()], {
        report: 'tool_borrowers',
        measure: 'reservations',
        bucket: 'quarter',
        period: 'last_complete',
        comparison: 'prior_year',
        pins: { category: 7 },
      }),
    );
    expect(plan).toMatchObject({ bucketKind: 'quarter', period: 'last_complete', comparison: 'prior_year' });
    expect(plan.measure.measure_key).toBe('reservations');
    expect(plan.pins).toEqual([
      { column: 'bucket_kind', operator: 'eq', value: 'quarter' },
      { column: 'category_id', operator: 'eq', value: 7 },
      { column: 'all_categories', operator: 'is', value: false },
    ]);
  });

  it('pins a NULL value of an axis with no all-values column, and uses default pins', () => {
    const axes = [
      { ...report().axes[0], all_values_column: null, default_pin: 'tools' },
      { ...report().axes[0], axis_key: 'site', column_name: 'site_id', all_values_column: null, default_pin: null },
    ];
    const plan = ready(planStatCard([report({ axes })], { report: 'tool_borrowers', pins: { site: null } }));
    expect(plan.pins.slice(1)).toEqual([
      { column: 'category_id', operator: 'eq', value: 'tools' },
      { column: 'site_id', operator: 'is', value: null },
    ]);
  });

  it('reports a missing report, measure or column', () => {
    expect(planStatCard([report()], { report: 'gone' })).toMatchObject({ kind: 'missing', reason: 'report' });
    expect(planStatCard([report()], { report: 'tool_borrowers', measure: 'gone' })).toMatchObject({ kind: 'missing', reason: 'measure' });
    expect(planStatCard([report({ missing_columns: ['borrowers'] })], { report: 'tool_borrowers' })).toMatchObject({
      kind: 'missing',
      reason: 'columns',
    });
  });

  it('ignores an unknown pin key or override with a warning', () => {
    const plan = ready(
      planStatCard([report()], {
        report: 'tool_borrowers',
        pins: { gone: 1 },
        bucket: 'week' as never,
        period: 'soon' as never,
        comparison: 'later' as never,
      }),
    );
    expect(plan).toMatchObject({ bucketKind: 'month', period: 'current', comparison: 'none' });
    expect(plan.warnings).toHaveLength(4);
    expect(plan.warnings[3]).toContain('"gone"');
  });

  it('keeps the only bucket kind of a report without a bucket kind column', () => {
    const plan = ready(planStatCard([report({ bucket_kind_column: null })], { report: 'tool_borrowers', bucket: 'year' }));
    expect(plan.bucketKind).toBe('month');
    expect(plan.warnings[0]).toContain('only month buckets');
    expect(plan.pins).toEqual([{ column: 'all_categories', operator: 'is', value: true }]);
    const same = ready(planStatCard([report({ bucket_kind_column: null })], { report: 'tool_borrowers', bucket: 'month' }));
    expect(same.warnings).toEqual([]);
  });
});

describe('statCardWindow and statCardQuery', () => {
  it('asks for three years back, moving February 29 to the 28th', () => {
    expect(statCardWindow('2026-12-18')).toEqual({ from: '2023-12-18', to: '2026-12-18' });
    expect(statCardWindow('2028-02-29')).toEqual({ from: '2025-02-28', to: '2028-02-29' });
    expect(statCardWindow('2024-02-29').from).toBe('2021-02-28');
  });

  it('selects the period, measure and suppressed columns and filters the window starts', () => {
    const plan = ready(planStatCard([report()], { report: 'tool_borrowers' }));
    const query = statCardQuery(plan, months(['2026-11-01', '2026-12-01', '2026-12-01']));
    expect(query.select).toEqual(['bucket_start', 'borrowers', 'borrowers_suppressed']);
    expect(query.filters.at(-1)).toEqual({ column: 'bucket_start', operator: 'in', value: ['2026-11-01', '2026-12-01'] });
    const plain = ready(planStatCard([report()], { report: 'tool_borrowers', measure: 'reservations' }));
    expect(statCardQuery(plain, []).select).toEqual(['bucket_start', 'reservations']);
  });

  it('reads a money measure as numeric, since PostgREST sends a money column as text', () => {
    const [measure] = report().measures;
    const money = report({ measures: [{ ...measure, format: 'money' }] });
    const plan = ready(planStatCard([money], { report: 'tool_borrowers' }));
    expect(statCardQuery(plan, []).select).toEqual(['bucket_start', 'borrowers::numeric', 'borrowers_suppressed']);
  });
});

describe('pickStatCardCells', () => {
  const periods = months(['2025-11-01', '2025-12-01', '2026-10-01', '2026-11-01', '2026-12-01']);
  const rows = [
    { bucket_start: '2025-12-01', borrowers: 9, borrowers_suppressed: false },
    { bucket_start: '2026-10-01', borrowers: 3, borrowers_suppressed: true },
    { bucket_start: '2026-11-01T00:00:00', borrowers: '12', borrowers_suppressed: false },
    { bucket_start: '2026-12-01', borrowers: null, borrowers_suppressed: false },
    { bucket_start: 42, borrowers: 1 },
  ];
  const planFor = (period: 'current' | 'previous' | 'last_complete', comparison: 'none' | 'prior_period' | 'prior_year') =>
    ready(planStatCard([report()], { report: 'tool_borrowers', period, comparison }));

  it('shows the current bucket, empty for a NULL value, compared with the prior period', () => {
    const cells = pickStatCardCells(planFor('current', 'prior_period'), periods, rows, '2026-12-18');
    expect(cells.current).toMatchObject({ state: 'empty', value: null, bucket: { bucket_start: '2026-12-01' } });
    expect(cells.previous).toMatchObject({ state: 'value', value: 12 });
  });

  it('shows the previous bucket compared with a year earlier, which has no row', () => {
    const cells = pickStatCardCells(planFor('previous', 'prior_year'), periods, rows, '2026-12-18');
    expect(cells.current).toMatchObject({ state: 'value', value: 12 });
    expect(cells.previous).toMatchObject({ state: 'empty', bucket: { bucket_start: '2025-11-01' } });
  });

  it('shows the last complete bucket with a row, and a suppressed earlier cell', () => {
    const cells = pickStatCardCells(planFor('last_complete', 'prior_period'), periods, rows, '2026-12-18');
    expect(cells.current?.bucket.bucket_start).toBe('2026-11-01');
    expect(cells.previous).toMatchObject({ state: 'suppressed', value: null });
    const yearAgo = pickStatCardCells(planFor('last_complete', 'prior_year'), periods, rows.slice(0, 1), '2026-12-18');
    expect(yearAgo.current?.bucket.bucket_start).toBe('2025-12-01');
    expect(yearAgo.previous).toBeUndefined();
  });

  it('has no cell when the window holds no bucket for the period', () => {
    expect(pickStatCardCells(planFor('current', 'none'), [], rows, '2026-12-18')).toEqual({ current: undefined, previous: undefined });
    expect(pickStatCardCells(planFor('previous', 'none'), months(['2026-12-01']), rows, '2026-12-18').current).toBeUndefined();
    expect(pickStatCardCells(planFor('last_complete', 'none'), periods, [], '2026-12-18').current).toBeUndefined();
    const first = pickStatCardCells(planFor('current', 'prior_period'), months(['2026-12-01']), rows, '2026-12-18');
    expect(first.previous).toBeUndefined();
  });

  it('reads numbers and numeric strings only', () => {
    const plan = planFor('current', 'none');
    const bucket = months(['2026-12-01']);
    const value = (v: unknown) => pickStatCardCells(plan, bucket, [{ bucket_start: '2026-12-01', borrowers: v }], '2026-12-18').current;
    expect(value(Infinity)?.state).toBe('empty');
    expect(value(' ')?.state).toBe('empty');
    expect(value('abc')?.state).toBe('empty');
    expect(value(true)?.state).toBe('empty');
    expect(value('4.5')).toMatchObject({ state: 'value', value: 4.5 });
  });
});

describe('compareStatCardCells', () => {
  const bucket = months(['2026-12-01'])[0];
  const cell = (value: number) => ({ bucket, state: 'value' as const, value });

  it('colors a change by the measure trend', () => {
    expect(compareStatCardCells(cell(12), cell(10), 'up_is_good')).toEqual({ delta: 2, percent: 20, direction: 'up', tone: 'good' });
    expect(compareStatCardCells(cell(8), cell(10), 'up_is_good')).toMatchObject({ direction: 'down', tone: 'bad' });
    expect(compareStatCardCells(cell(8), cell(10), 'down_is_good')).toMatchObject({ direction: 'down', tone: 'good' });
    expect(compareStatCardCells(cell(12), cell(10), 'down_is_good')).toMatchObject({ tone: 'bad' });
    expect(compareStatCardCells(cell(12), cell(10), 'neutral')).toMatchObject({ direction: 'up', tone: 'neutral' });
    expect(compareStatCardCells(cell(10), cell(10), 'up_is_good')).toMatchObject({ direction: 'flat', tone: 'neutral', percent: 0 });
  });

  it('has no percent from zero and no delta without two values', () => {
    expect(compareStatCardCells(cell(3), cell(0), 'up_is_good')).toMatchObject({ delta: 3, percent: null });
    expect(compareStatCardCells(cell(-5), cell(-10), 'up_is_good')?.percent).toBe(50);
    expect(compareStatCardCells(cell(3), undefined, 'up_is_good')).toBeUndefined();
    expect(compareStatCardCells(undefined, cell(3), 'up_is_good')).toBeUndefined();
    expect(compareStatCardCells(cell(3), { bucket, state: 'suppressed', value: null }, 'up_is_good')).toBeUndefined();
  });
});
