/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

/**
 * rrule.js loader. The package ships a CommonJS UMD bundle as `main` and an
 * ES module build as `module`, with no `exports` map. Bundlers (esbuild, Vite)
 * pick the ES build and see named exports; Node's ESM loader picks the UMD
 * bundle and sees only a default export. Importing the namespace and picking
 * whichever side carries `RRule` works under both.
 */
import * as rruleNamespace from 'rrule';

/** The part of rrule.js the core uses. */
export type RRuleModule = Pick<typeof rruleNamespace, 'RRule'>;

/** The module object that carries `RRule`: the namespace itself, or its default export. */
export function pickRRuleModule(ns: unknown): RRuleModule {
  const candidate = (ns ?? {}) as { RRule?: unknown; default?: { RRule?: unknown } };
  if (typeof candidate.RRule === 'function') return candidate as RRuleModule;
  if (candidate.default && typeof candidate.default.RRule === 'function') return candidate.default as RRuleModule;
  throw new Error('rrule did not load: neither its named exports nor its default export carry RRule.');
}

export const { RRule } = pickRRuleModule(rruleNamespace);
