/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import { formatReportChange, formatReportValue } from './format.js';

describe('formatReportValue', () => {
  it('groups a number and keeps up to two decimals, returning the unit label', () => {
    expect(formatReportValue(1234.567, { format: 'number', unit_label: 'people' }, 'en')).toEqual({ text: '1,234.57', unit: 'people' });
    expect(formatReportValue(12, { format: 'number', unit_label: null }, 'en')).toEqual({ text: '12', unit: null });
  });

  it('treats a blank unit label as none', () => {
    expect(formatReportValue(3, { format: 'number', unit_label: '  ' }, 'en').unit).toBeNull();
  });

  it('formats money in the currency an ISO code names, without repeating the code', () => {
    expect(formatReportValue(1500, { format: 'money', unit_label: 'USD' }, 'en')).toEqual({ text: '$1,500.00', unit: null });
  });

  it('formats money with two decimals and the label when the label is not a currency', () => {
    expect(formatReportValue(12.5, { format: 'money', unit_label: 'dollars' }, 'en')).toEqual({ text: '12.50', unit: 'dollars' });
  });

  it('formats money in US dollars when there is no unit label', () => {
    expect(formatReportValue(1234.5, { format: 'money', unit_label: null }, 'en')).toEqual({ text: '$1,234.50', unit: null });
    expect(formatReportValue(-1234.5, { format: 'money', unit_label: '  ' }, 'en')).toEqual({ text: '-$1,234.50', unit: null });
  });

  it('falls back to two decimals when Intl refuses the currency code', () => {
    expect(formatReportValue(7, { format: 'money', unit_label: 'ZZZ' }, 'en').text).toMatch(/7\.00/);
  });

  it('reads a percent value as a number of percent', () => {
    expect(formatReportValue(42.5, { format: 'percent', unit_label: null }, 'en')).toEqual({ text: '42.5%', unit: null });
  });

  it('formats hours with the locale unit, or with the label when there is one', () => {
    expect(formatReportValue(12.25, { format: 'hours', unit_label: null }, 'en')).toEqual({ text: '12.3 hr', unit: null });
    expect(formatReportValue(12.25, { format: 'hours', unit_label: 'volunteer hours' }, 'en')).toEqual({ text: '12.3', unit: 'volunteer hours' });
  });

  it('follows the locale', () => {
    expect(formatReportValue(1234.5, { format: 'number', unit_label: null }, 'de').text).toBe('1.234,5');
  });

  it('falls back to English for a locale Intl refuses', () => {
    expect(formatReportValue(1234, { format: 'number', unit_label: null }, 'not a locale!').text).toBe('1,234');
  });
});

describe('formatReportChange', () => {
  it('shows the unsigned percent change when there is one', () => {
    expect(formatReportChange({ delta: -3, percent: -12.4, direction: 'down', tone: 'bad' }, { format: 'number', unit_label: null }, 'en')).toBe('12%');
  });

  it('shows the absolute change in the measure format when the earlier value was zero', () => {
    expect(formatReportChange({ delta: 4, percent: null, direction: 'up', tone: 'good' }, { format: 'number', unit_label: 'people' }, 'en')).toBe('4 people');
    expect(formatReportChange({ delta: -2.5, percent: null, direction: 'down', tone: 'neutral' }, { format: 'hours', unit_label: null }, 'en')).toBe('2.5 hr');
  });
});
