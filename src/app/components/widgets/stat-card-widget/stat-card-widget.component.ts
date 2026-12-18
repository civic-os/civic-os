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

import { ChangeDetectionStrategy, Component, computed, DestroyRef, effect, inject, input, signal, untracked } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { interval, of, switchMap } from 'rxjs';
import {
  compareStatCardCells,
  formatReportChange,
  formatReportValue,
  pickStatCardCells,
  planStatCard,
  statCardQuery,
  statCardWindow,
} from '@civic-os/core';
import type { ReportPeriodRow, StatCardCell, StatCardCells, StatCardDelta, StatCardPlan } from '@civic-os/core';
import { DashboardWidget, StatCardWidgetConfig } from '../../../interfaces/dashboard';
import { DataService } from '../../../services/data.service';
import { SchemaService } from '../../../services/schema.service';
import { TranslationService } from '../../../services/translation.service';
import { LocaleService } from '../../../services/locale.service';
import { CLOCK } from '../../../sdk/clock';
import { LoadingIndicatorComponent } from '../../loading-indicator/loading-indicator.component';
import { ContrastTextDirective } from '../../../directives/contrast-text.directive';
import { TranslatePipe } from '../../../pipes/translate.pipe';

/** What a load produced. Display text is derived from it, so a language switch needs no reload. */
type LoadState =
  | { kind: 'loading' }
  | { kind: 'error' }
  | { kind: 'missing' }
  | { kind: 'ready'; plan: StatCardPlan; cells: StatCardCells };

/** The card as the template shows it. */
interface CardView {
  label: string;
  /** `value`, `suppressed` or `empty`: which of the three the shown bucket holds. */
  state: StatCardCell['state'] | 'no_period';
  value: string | null;
  unit: string | null;
  period: string | null;
  comparison: ComparisonView | null;
}

interface ComparisonView {
  direction: StatCardDelta['direction'];
  tone: StatCardDelta['tone'];
  /** The visible change, unsigned (the arrow carries the sign), e.g. "12%". */
  change: string;
  /** The earlier bucket's name, e.g. "November 2026". */
  earlier: string;
  /** The whole comparison as a sentence for screen readers, e.g. "Up 12% from November 2026". */
  sentence: string;
}

/**
 * Stat card widget (v0.99.0, issue #279): one number from a registered report VIEW, named by keys only.
 *
 * The rules live in core (`planStatCard` and friends); this component runs the two requests they ask for
 * (`rpc/report_periods` over the card's window, then one read of the VIEW with every grain column pinned)
 * and shows the result. A report, measure or column the registry no longer has shows a translated
 * "no longer in this report" state, never a load error.
 */
@Component({
  selector: 'app-stat-card-widget',
  imports: [LoadingIndicatorComponent, ContrastTextDirective, TranslatePipe],
  templateUrl: './stat-card-widget.component.html',
  styleUrl: './stat-card-widget.component.css',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class StatCardWidgetComponent {
  private readonly dataService = inject(DataService);
  private readonly schemaService = inject(SchemaService);
  private readonly translation = inject(TranslationService);
  private readonly localeService = inject(LocaleService);
  private readonly clock = inject(CLOCK);
  private readonly destroyRef = inject(DestroyRef);

  widget = input.required<DashboardWidget>();

  config = computed<StatCardWidgetConfig>(() => (this.widget().config ?? {}) as StatCardWidgetConfig);

  /** Bumped by the auto-refresh interval; the load effect reads it, so each tick reloads. */
  private readonly refreshTick = signal(0);

  readonly load = signal<LoadState>({ kind: 'loading' });

  readonly view = computed<CardView | null>(() => {
    const state = this.load();
    if (state.kind !== 'ready') return null;
    this.translation.version();
    const locale = this.localeService.locale();
    const { plan, cells } = state;
    const label = this.config().label?.trim() || plan.measure.display_name;
    const current = cells.current;
    if (!current) {
      return { label, state: 'no_period', value: null, unit: null, period: null, comparison: null };
    }
    const period = this.periodName(current.bucket, locale);
    if (current.state !== 'value') {
      return { label, state: current.state, value: null, unit: null, period, comparison: null };
    }
    const formatted = formatReportValue(current.value as number, plan.measure, locale);
    const delta = compareStatCardCells(current, cells.previous, plan.measure.trend);
    let comparison: ComparisonView | null = null;
    if (delta && cells.previous) {
      const earlier = this.periodName(cells.previous.bucket, locale);
      const change = formatReportChange(delta, plan.measure, locale);
      comparison = {
        direction: delta.direction,
        tone: delta.tone,
        change,
        earlier,
        sentence: this.translation.get(`a11y.stat_card.change_${delta.direction}`, { change, period: earlier }),
      };
    }
    return { label, state: 'value', value: formatted.text, unit: formatted.unit, period, comparison };
  });

  constructor() {
    effect((onCleanup) => {
      const cfg = this.config();
      this.refreshTick();
      const first = untracked(() => this.load().kind !== 'ready');
      if (first) this.load.set({ kind: 'loading' });

      // untracked: the services read signals of their own; tracked, they would re-run this load.
      const sub = untracked(() => {
        const today = localDate(this.clock.now());
        let plan: StatCardPlan;
        let periods: ReportPeriodRow[] = [];
        return this.schemaService.getReports().pipe(
          switchMap(reports => {
            const result = planStatCard(reports, cfg);
            for (const warning of result.warnings) console.warn(`Stat card widget ${this.widget().id}: ${warning}`);
            if (result.kind === 'missing') return of(null);
            plan = result;
            const window = statCardWindow(today);
            return this.dataService.callRpc('report_periods', {
              p_bucket_kind: plan.bucketKind,
              p_from: window.from,
              p_to: window.to,
            });
          }),
          switchMap((rows: ReportPeriodRow[] | null) => {
            if (rows === null) return of(null);
            periods = rows ?? [];
            const query = statCardQuery(plan, periods);
            return this.dataService.getData({
              key: plan.report.view_name,
              fields: query.select,
              filters: query.filters,
              isSummaryView: true,
            });
          }),
        ).subscribe({
          next: rows => {
            if (rows === null) {
              this.load.set({ kind: 'missing' });
              return;
            }
            this.load.set({ kind: 'ready', plan, cells: pickStatCardCells(plan, periods, rows as Record<string, unknown>[], today) });
          },
          error: err => {
            console.error('Stat card widget error:', err);
            this.load.set({ kind: 'error' });
          },
        });
      });
      onCleanup(() => sub.unsubscribe());
    });

    // Auto-refresh, as the calendar widget does: each tick reloads in place, keeping the shown value.
    effect((onCleanup) => {
      const seconds = this.widget().refresh_interval_seconds;
      if (!seconds || seconds <= 0) return;
      const sub = interval(seconds * 1000)
        .pipe(takeUntilDestroyed(this.destroyRef))
        .subscribe(() => this.refreshTick.update(n => n + 1));
      onCleanup(() => sub.unsubscribe());
    });
  }

  /** A bucket's name in the current language: "December 2026", "Q4 2026", "2026", "FY 2026–2027". */
  private periodName(bucket: ReportPeriodRow, locale: string): string {
    const [year, month] = bucket.bucket_start.split('-').map(Number);
    const yearText = (y: number) => formatDate(locale, { year: 'numeric' }, y, 1);
    switch (bucket.bucket_kind) {
      case 'month':
        return formatDate(locale, { month: 'long', year: 'numeric' }, year, month);
      case 'quarter':
        return this.translation.get('dashboard.stat_card.period_quarter', {
          quarter: Math.floor((month - 1) / 3) + 1,
          year: yearText(year),
        });
      case 'fiscal_year': {
        const lastYear = month === 1 ? year : year + 1;
        return lastYear === year
          ? this.translation.get('dashboard.stat_card.period_fiscal_year', { year: yearText(year) })
          : this.translation.get('dashboard.stat_card.period_fiscal_years', { from: yearText(year), to: yearText(lastYear) });
      }
      default:
        return yearText(year);
    }
  }
}

/** The local calendar date of `now` as `YYYY-MM-DD`: report buckets are calendar dates, not instants. */
export function localDate(now: Date): string {
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
}

/** Formats the first day of a month in `locale` (UTC, so the zone never moves it to the day before). */
function formatDate(locale: string, options: Intl.DateTimeFormatOptions, year: number, month: number): string {
  const date = new Date(Date.UTC(year, month - 1, 1));
  try {
    return new Intl.DateTimeFormat(locale, { ...options, timeZone: 'UTC' }).format(date);
  } catch {
    return new Intl.DateTimeFormat('en', { ...options, timeZone: 'UTC' }).format(date);
  }
}
