#!/usr/bin/env node
/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Fails when a functional test script runs in no CI workflow.
 *
 *   node scripts/check-functional-coverage.mjs   (npm run check:functional-coverage)
 *
 * Every tests/functional/*.sh must be named, outside a comment, in some
 * .github/workflows/*.yml. There is no allowlist: a script that cannot run in
 * CI is deleted, with its reason in the commit message, rather than kept
 * where nothing runs it. See docs/development/TESTING.md (Full-stack run).
 */
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const FUNCTIONAL_DIR = join(ROOT, 'tests', 'functional');
const WORKFLOW_DIR = join(ROOT, '.github', 'workflows');

/**
 * A workflow's text without comments, so a commented-out script does not count: whole comment
 * lines, and a trailing comment after whitespace (`run: x # y-test.sh`). `${#arr[@]}` and `"#"`
 * have no whitespace before the `#`, so they are kept.
 */
export function stripComments(text) {
  return text
    .split('\n')
    .filter((line) => !line.trimStart().startsWith('#'))
    .map((line) => line.replace(/\s#.*$/, ''))
    .join('\n');
}

function escapeRegExp(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/**
 * Whether a workflow names the script: its file name as a whole word, so
 * `a-test.sh` is not found inside `extra-a-test.sh`.
 */
export function names(workflowText, script) {
  const pattern = new RegExp(`(^|[^A-Za-z0-9._-])${escapeRegExp(script)}(?![A-Za-z0-9._-])`, 'm');
  return pattern.test(stripComments(workflowText));
}

/** The scripts no workflow names, sorted. */
export function uncovered(scripts, workflowTexts) {
  return scripts.filter((s) => !workflowTexts.some((w) => names(w, s))).sort();
}

function main() {
  const scripts = readdirSync(FUNCTIONAL_DIR).filter((f) => f.endsWith('.sh'));
  const workflows = readdirSync(WORKFLOW_DIR)
    .filter((f) => f.endsWith('.yml') || f.endsWith('.yaml'))
    .map((f) => readFileSync(join(WORKFLOW_DIR, f), 'utf8'));
  const missing = uncovered(scripts, workflows);
  if (missing.length > 0) {
    console.error(`${missing.length} of ${scripts.length} functional scripts run in no workflow:`);
    for (const s of missing) console.error(`  tests/functional/${s}`);
    console.error('Add each to the workflow job whose stack it needs (docs/development/TESTING.md, Full-stack run), or delete it.');
    process.exit(1);
  }
  console.log(`All ${scripts.length} functional scripts run in a workflow.`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
