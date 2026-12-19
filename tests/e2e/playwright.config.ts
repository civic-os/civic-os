/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import { defineConfig } from '@playwright/test';
import path from 'node:path';

const example = process.env.E2E_EXAMPLE || 'pothole';
const artifactDir = process.env.E2E_ARTIFACT_DIR || path.join(import.meta.dirname, '.artifacts', 'adhoc', example);

export default defineConfig({
  testDir: './flows',
  // Flows within an example share created records and must run in file order, one at a time.
  fullyParallel: false,
  workers: 1,
  retries: 0,
  forbidOnly: true,
  timeout: 10 * 60_000,
  expect: { timeout: 20_000 },
  reporter: [['list']],
  outputDir: path.join(artifactDir, 'test-results'),
  use: {
    browserName: 'chromium',
    headless: true,
    actionTimeout: 20_000,
    navigationTimeout: 45_000,
    trace: 'retain-on-failure',
  },
  projects: [
    { name: 'auth', testMatch: /auth\.setup\.ts$/ },
    {
      name: 'flows',
      testMatch: new RegExp(`/${example}\\.spec\\.ts$`),
      // Saving a retain-on-failure trace stalls some failed flows until the test timeout
      // (Playwright 1.59.1, reproduced in the P0.5 verification). A failed flow keeps
      // error-context.md (ARIA snapshot) and a screenshot instead.
      use: { trace: 'off', screenshot: 'only-on-failure' },
      dependencies: ['auth'],
    },
    // Data-integrity suite (pothole and community-center; run-integrity.sh). Not part of the
    // equivalence flows. integrity.spec.ts needs pothole's columns, integrity-series.spec.ts
    // community-center's series; each example runs only its own files. permission-cache.spec.ts
    // (v0.101.1) needs pothole's grants and runs with pothole's.
    {
      name: 'integrity',
      testDir: import.meta.dirname,
      testMatch: example === 'community-center'
        ? /\/tests\/e2e\/integrity-series\.spec\.ts$/
        : /\/tests\/e2e\/(integrity|permission-cache)\.spec\.ts$/,
      testIgnore: ['**/node_modules/**', '**/.artifacts/**'],
      // Each test takes well under a minute; this bounds a failed test's teardown.
      timeout: 3 * 60_000,
      // Saving a retain-on-failure trace stalls a failed test until the timeout here
      // (Playwright 1.59.1 against the dev server; not caused by the fake clock).
      // A failure keeps error-context.md (ARIA snapshot) and a screenshot instead.
      use: { trace: 'off', screenshot: 'only-on-failure' },
      dependencies: ['auth'],
    },
    // Record linking by verified email (v0.95.0) on client-intake: a standalone spec, not an
    // equivalence flow. It signs in its own users, so it needs no auth project.
    {
      name: 'record-links',
      testDir: import.meta.dirname,
      testMatch: /\/tests\/e2e\/record-links\.spec\.ts$/,
      testIgnore: ['**/node_modules/**', '**/.artifacts/**'],
      timeout: 3 * 60_000,
      use: { trace: 'off', screenshot: 'only-on-failure' },
    },
    {
      name: 'record-invitations',
      testDir: import.meta.dirname,
      testMatch: /\/tests\/e2e\/record-invitations\.spec\.ts$/,
      testIgnore: ['**/node_modules/**', '**/.artifacts/**'],
      timeout: 3 * 60_000,
      use: { trace: 'off', screenshot: 'only-on-failure' },
    },
  ],
});
