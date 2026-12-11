/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { describe, expect, it } from 'vitest';
import { RRule, pickRRuleModule } from './rrule-module.js';

describe('pickRRuleModule', () => {
  class FakeRRule {}

  it('takes the named exports a bundler sees', () => {
    const ns = { RRule: FakeRRule };
    expect(pickRRuleModule(ns).RRule).toBe(FakeRRule);
  });

  it("takes the default export Node's ESM loader sees for the UMD bundle", () => {
    const ns = { default: { RRule: FakeRRule } };
    expect(pickRRuleModule(ns).RRule).toBe(FakeRRule);
  });

  it.each([[{}], [{ default: {} }], [{ RRule: 'not a class' }], [null], [undefined]])('throws when neither side carries RRule: %j', (ns) => {
    expect(() => pickRRuleModule(ns)).toThrow(/rrule did not load/);
  });

  it('loads the real RRule here', () => {
    expect(typeof RRule).toBe('function');
    expect(typeof RRule.parseString).toBe('function');
  });
});
