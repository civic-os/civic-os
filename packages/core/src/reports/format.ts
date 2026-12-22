/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

/*
 * How a report measure's value reads (v0.99.0): the registry's `format` and `unit_label` turned into text in
 * a locale, so every client shows a measure the same way. Formatting only, through `Intl`: no translation.
 */

import type { ReportMeasure } from '../model/report.js';
import type { StatCardDelta } from './stat-card.js';

/**
 * A formatted measure value: the number as text, and the unit label to show after it (NULL when the text
 * already names the unit, as a currency or an hours value does).
 *
 * @consumer typed formatReportValue
 */
export interface FormattedReportValue {
  text: string;
  unit: string | null;
}

/** The parts of a measure that decide how its values read. */
type MeasureFormat = Pick<ReportMeasure, 'format' | 'unit_label'>;

/**
 * Formats a measure value in `locale`:
 * - `number`: up to two decimals, grouped.
 * - `money`: two decimals, in US dollars when there is no `unit_label`, as record pages show money. An ISO 4217
 *   code (`EUR`) names another currency and is not repeated; any other label follows a number with no symbol.
 * - `percent`: the value is a number of percent (42.5, not 0.425), shown with up to one decimal.
 * - `hours`: up to one decimal; with no `unit_label`, the locale's own hours unit.
 * Any other `unit_label` is returned as `unit`, for the host to show after the number.
 *
 * @consumer app
 */
export function formatReportValue(value: number, measure: MeasureFormat, locale: string): FormattedReportValue {
  const unit = measure.unit_label && measure.unit_label.trim() !== '' ? measure.unit_label : null;
  switch (measure.format) {
    case 'money': {
      const currency = unit === null ? 'USD' : /^[A-Z]{3}$/.test(unit) ? unit : null;
      if (currency) {
        const formatted = tryFormat(locale, { style: 'currency', currency }, value);
        if (formatted) return { text: formatted, unit: null };
      }
      return { text: format(locale, { minimumFractionDigits: 2, maximumFractionDigits: 2 }, value), unit };
    }
    case 'percent':
      return { text: format(locale, { style: 'percent', maximumFractionDigits: 1 }, value / 100), unit };
    case 'hours':
      if (!unit) {
        return { text: format(locale, { style: 'unit', unit: 'hour', unitDisplay: 'short', maximumFractionDigits: 1 }, value), unit: null };
      }
      return { text: format(locale, { maximumFractionDigits: 1 }, value), unit };
    default:
      return { text: format(locale, { maximumFractionDigits: 2 }, value), unit };
  }
}

/**
 * The size of a change, unsigned (the direction is the host's arrow): the percent change when there is one,
 * else the absolute change in the measure's own format, with its unit when it has one.
 *
 * @consumer app
 */
export function formatReportChange(delta: StatCardDelta, measure: MeasureFormat, locale: string): string {
  if (delta.percent !== null) {
    return format(locale, { style: 'percent', maximumFractionDigits: 0 }, Math.abs(delta.percent) / 100);
  }
  const { text, unit } = formatReportValue(Math.abs(delta.delta), measure, locale);
  return unit ? `${text} ${unit}` : text;
}

function format(locale: string, options: Intl.NumberFormatOptions, value: number): string {
  return tryFormat(locale, options, value) ?? new Intl.NumberFormat('en', options).format(value);
}

/** Formats, or NULL when `Intl` refuses the locale or the options (an unknown currency code). */
function tryFormat(locale: string, options: Intl.NumberFormatOptions, value: number): string | null {
  try {
    return new Intl.NumberFormat(locale, options).format(value);
  } catch {
    return null;
  }
}
