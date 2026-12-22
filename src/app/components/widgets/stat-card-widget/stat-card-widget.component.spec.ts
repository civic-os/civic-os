/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import { ComponentFixture, TestBed } from '@angular/core/testing';
import { provideZonelessChangeDetection, signal } from '@angular/core';
import { of, throwError } from 'rxjs';
import type { ReportPeriodRow, ReportView } from '@civic-os/core';
import { localDate, StatCardWidgetComponent } from './stat-card-widget.component';
import { DataService } from '../../../services/data.service';
import { SchemaService } from '../../../services/schema.service';
import { ThemeService } from '../../../services/theme.service';
import { TranslationService } from '../../../services/translation.service';
import { LocaleService } from '../../../services/locale.service';
import { CLOCK } from '../../../sdk/clock';
import { DashboardWidget, StatCardWidgetConfig } from '../../../interfaces/dashboard';
import { advanceTime, useFakeTimeInEachTest } from '../../../testing/fake-time';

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
    default_comparison: 'prior_period',
    sort_order: 0,
    measures: [
      {
        measure_key: 'borrowers',
        column_name: 'borrowers',
        display_name: 'Borrowers',
        unit_label: 'people',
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

const MONTHS: ReportPeriodRow[] = [
  { bucket_kind: 'month', bucket_start: '2026-10-01', bucket_end: '2026-11-01' },
  { bucket_kind: 'month', bucket_start: '2026-11-01', bucket_end: '2026-12-01' },
  { bucket_kind: 'month', bucket_start: '2026-12-01', bucket_end: '2027-01-01' },
];

const row = (start: string, borrowers: number | null, extra: Record<string, unknown> = {}) => ({
  bucket_start: start,
  borrowers,
  borrowers_suppressed: false,
  reservations: 3,
  ...extra,
});

describe('StatCardWidgetComponent', () => {
  useFakeTimeInEachTest();
  const settle = () => advanceTime(10);

  let fixture: ComponentFixture<StatCardWidgetComponent>;
  let data: { getData: ReturnType<typeof vi.fn>; callRpc: ReturnType<typeof vi.fn> };
  let schema: { getReports: ReturnType<typeof vi.fn> };
  let translate: { get: ReturnType<typeof vi.fn>; version: () => number };

  const widget = (config: StatCardWidgetConfig, extra: Partial<DashboardWidget> = {}): DashboardWidget => ({
    id: 7,
    dashboard_id: 1,
    widget_type: 'stat_card',
    title: null,
    entity_key: null,
    refresh_interval_seconds: null,
    sort_order: 1,
    width: 1,
    height: 1,
    config,
    created_at: '2026-12-01T00:00:00Z',
    updated_at: '2026-12-01T00:00:00Z',
    ...extra,
  });

  async function render(w: DashboardWidget) {
    fixture = TestBed.createComponent(StatCardWidgetComponent);
    fixture.componentRef.setInput('widget', w);
    fixture.detectChanges();
    await settle();
    fixture.detectChanges();
  }

  const text = () => (fixture.nativeElement as HTMLElement).textContent?.replace(/\s+/g, ' ').trim() ?? '';
  const badge = () => (fixture.nativeElement as HTMLElement).querySelector('.badge');

  beforeEach(async () => {
    data = {
      callRpc: vi.fn(() => of(MONTHS)),
      getData: vi.fn(() => of([row('2026-11-01', 10), row('2026-12-01', 12)])),
    };
    schema = { getReports: vi.fn(() => of([report()])) };
    translate = { get: vi.fn((key: string) => key), version: () => 1 };

    await TestBed.configureTestingModule({
      imports: [StatCardWidgetComponent],
      providers: [
        provideZonelessChangeDetection(),
        { provide: DataService, useValue: data },
        { provide: SchemaService, useValue: schema },
        { provide: TranslationService, useValue: translate },
        { provide: LocaleService, useValue: { locale: signal('en') } },
        { provide: ThemeService, useValue: { theme: signal('corporate'), isDark: signal(false) } },
        { provide: CLOCK, useValue: { now: () => new Date(2026, 11, 18, 12, 0, 0) } },
      ],
    }).compileComponents();
  });

  it('asks for the periods of its window, then reads the VIEW with every grain column pinned', async () => {
    await render(widget({ report: 'tool_borrowers' }));

    expect(data.callRpc).toHaveBeenCalledWith('report_periods', {
      p_bucket_kind: 'month',
      p_from: '2023-12-18',
      p_to: '2026-12-18',
    });
    expect(data.getData).toHaveBeenCalledTimes(1);
    const query = data.getData.mock.calls[0][0];
    expect(query).toMatchObject({ key: 'report_tool_borrowers', isSummaryView: true });
    expect(query.filters).toEqual([
      { column: 'bucket_kind', operator: 'eq', value: 'month' },
      { column: 'all_categories', operator: 'is', value: true },
      { column: 'bucket_start', operator: 'in', value: ['2026-10-01', '2026-11-01', '2026-12-01'] },
    ]);
  });

  it('shows the value, its unit, the label, the period and a good rise', async () => {
    await render(widget({ report: 'tool_borrowers' }));

    expect(text()).toContain('12');
    expect(text()).toContain('people');
    expect(text()).toContain('Borrowers');
    expect(text()).toContain('December 2026');
    expect(badge()?.classList).toContain('badge-success');
    expect(badge()?.textContent).toContain('20%');
    expect(badge()?.textContent).toContain('arrow_upward');
    expect(translate.get).toHaveBeenCalledWith('a11y.stat_card.change_up', { change: '20%', period: 'November 2026' });
  });

  it('colors a fall of a measure where up is good as bad', async () => {
    data.getData.mockReturnValue(of([row('2026-11-01', 12), row('2026-12-01', 9)]));
    await render(widget({ report: 'tool_borrowers' }));

    expect(badge()?.classList).toContain('badge-error');
    expect(badge()?.textContent).toContain('arrow_downward');
    expect(translate.get).toHaveBeenCalledWith('a11y.stat_card.change_down', { change: '25%', period: 'November 2026' });
  });

  it('colors a change of a neutral measure as neutral', async () => {
    await render(widget({ report: 'tool_borrowers', measure: 'reservations' }));
    // both months hold 3 reservations
    expect(badge()?.classList).toContain('badge-neutral');
    expect(translate.get).toHaveBeenCalledWith('a11y.stat_card.change_flat', expect.objectContaining({ period: 'November 2026' }));
  });

  it('shows no comparison when the card asks for none', async () => {
    await render(widget({ report: 'tool_borrowers', comparison: 'none' }));
    expect(text()).toContain('12');
    expect(badge()).toBeNull();
  });

  it('uses the widget label over the measure name', async () => {
    await render(widget({ report: 'tool_borrowers', label: 'People who borrowed tools' }));
    expect(text()).toContain('People who borrowed tools');
    expect(text()).not.toContain('Borrowers');
  });

  it('reads a money measure as numeric and shows it and its change in US dollars without a unit label', async () => {
    const [measure, ...rest] = report().measures;
    schema.getReports.mockReturnValue(
      of([report({ measures: [{ ...measure, format: 'money', unit_label: null }, ...rest] })]),
    );
    data.getData.mockReturnValue(of([row('2026-11-01', 1000), row('2026-12-01', 1234.5)]));
    await render(widget({ report: 'tool_borrowers' }));

    expect(data.getData.mock.calls[0][0].fields).toContain('borrowers::numeric');
    expect(text()).toContain('$1,234.50');
    expect(badge()?.classList).toContain('badge-success');
    expect(badge()?.textContent).toContain('23%');
  });

  it('says a suppressed count is too few to show, without a value or comparison', async () => {
    data.getData.mockReturnValue(of([row('2026-11-01', 10), row('2026-12-01', null, { borrowers_suppressed: true })]));
    await render(widget({ report: 'tool_borrowers' }));
    expect(text()).toContain('dashboard.stat_card.suppressed');
    expect(text()).toContain('December 2026');
    expect(badge()).toBeNull();
  });

  it('says there is no data yet when the bucket has no row', async () => {
    data.getData.mockReturnValue(of([]));
    await render(widget({ report: 'tool_borrowers' }));
    expect(text()).toContain('dashboard.stat_card.empty');
  });

  it('shows the missing state, and reads nothing, when the report is not registered', async () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => undefined);
    await render(widget({ report: 'gone' }));
    expect(text()).toContain('dashboard.stat_card.missing');
    expect(data.callRpc).not.toHaveBeenCalled();
    expect(data.getData).not.toHaveBeenCalled();
    warn.mockRestore();
  });

  it('shows the missing state when a measure the card names is gone', async () => {
    await render(widget({ report: 'tool_borrowers', measure: 'volunteers' }));
    expect(text()).toContain('dashboard.stat_card.missing');
  });

  it('ignores a pin on an axis the report dropped, with a console warning', async () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => undefined);
    await render(widget({ report: 'tool_borrowers', pins: { neighborhood: 3 } }));
    expect(warn).toHaveBeenCalledWith(expect.stringContaining('neighborhood'));
    expect(text()).toContain('12');
    warn.mockRestore();
  });

  it('shows a translated error when the VIEW cannot be read', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    data.getData.mockReturnValue(throwError(() => new Error('boom')));
    await render(widget({ report: 'tool_borrowers' }));
    expect(text()).toContain('dashboard.stat_card.error');
    expect((fixture.nativeElement as HTMLElement).querySelector('[role="alert"]')).not.toBeNull();
    error.mockRestore();
  });

  it('reloads on its refresh interval and keeps the shown value while it does', async () => {
    await render(widget({ report: 'tool_borrowers' }, { refresh_interval_seconds: 60 }));
    expect(data.getData).toHaveBeenCalledTimes(1);

    data.getData.mockReturnValue(of([row('2026-11-01', 10), row('2026-12-01', 15)]));
    await advanceTime(60_000);
    fixture.detectChanges();

    expect(data.getData).toHaveBeenCalledTimes(2);
    expect(text()).toContain('15');
    expect(text()).not.toContain('dashboard.stat_card.error');
  });

  it('names quarters and fiscal years through translations', async () => {
    data.callRpc.mockReturnValue(of([
      { bucket_kind: 'quarter', bucket_start: '2026-07-01', bucket_end: '2026-10-01' },
      { bucket_kind: 'quarter', bucket_start: '2026-10-01', bucket_end: '2027-01-01' },
    ]));
    data.getData.mockReturnValue(of([row('2026-07-01', 4), row('2026-10-01', 5)]));
    await render(widget({ report: 'tool_borrowers', bucket: 'quarter' }));
    expect(translate.get).toHaveBeenCalledWith('dashboard.stat_card.period_quarter', { quarter: 4, year: '2026' });
    expect(translate.get).toHaveBeenCalledWith('dashboard.stat_card.period_quarter', { quarter: 3, year: '2026' });
  });

  it('names a fiscal year that spans two calendar years by both', async () => {
    data.callRpc.mockReturnValue(of([
      { bucket_kind: 'fiscal_year', bucket_start: '2025-07-01', bucket_end: '2026-07-01' },
      { bucket_kind: 'fiscal_year', bucket_start: '2026-07-01', bucket_end: '2027-07-01' },
    ]));
    data.getData.mockReturnValue(of([row('2025-07-01', 40), row('2026-07-01', 50)]));
    await render(widget({ report: 'tool_borrowers', bucket: 'fiscal_year' }));
    expect(translate.get).toHaveBeenCalledWith('dashboard.stat_card.period_fiscal_years', { from: '2026', to: '2027' });
  });

  it('names a calendar fiscal year by its one year', async () => {
    data.callRpc.mockReturnValue(of([
      { bucket_kind: 'fiscal_year', bucket_start: '2026-01-01', bucket_end: '2027-01-01' },
    ]));
    data.getData.mockReturnValue(of([row('2026-01-01', 50)]));
    await render(widget({ report: 'tool_borrowers', bucket: 'fiscal_year', comparison: 'none' }));
    expect(translate.get).toHaveBeenCalledWith('dashboard.stat_card.period_fiscal_year', { year: '2026' });
  });

  it('names a year bucket by the year', async () => {
    data.callRpc.mockReturnValue(of([{ bucket_kind: 'year', bucket_start: '2026-01-01', bucket_end: '2027-01-01' }]));
    data.getData.mockReturnValue(of([row('2026-01-01', 50)]));
    await render(widget({ report: 'tool_borrowers', bucket: 'year', comparison: 'none' }));
    expect(text()).toContain('2026');
    expect(text()).toContain('50');
  });

  it('shows no data when today falls in no bucket it was given', async () => {
    data.callRpc.mockReturnValue(of([]));
    data.getData.mockReturnValue(of([]));
    await render(widget({ report: 'tool_borrowers' }));
    expect(text()).toContain('dashboard.stat_card.empty');
  });
});

describe('localDate', () => {
  it('formats the local calendar date', () => {
    expect(localDate(new Date(2026, 0, 5, 23, 59))).toBe('2026-01-05');
  });
});
