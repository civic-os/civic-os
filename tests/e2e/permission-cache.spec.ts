/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

/**
 * Role cache freshness in open tabs (pothole, v0.101.1). Runs in the integrity project; see
 * tests/e2e/README.md "Data-integrity suite".
 *
 * testadmin revokes delete on Issue from the editor role on the Permissions page while two
 * testeditor tabs and a testuser tab stay open. On their next in-app navigation (no reload)
 * the editor tabs drop the Delete button, each after one schema refetch, and the testuser tab,
 * whose roles did not change, refetches nothing. The re-grant brings the button back the same
 * way. Delete on Issue is held by editor and admin only in pothole (04_pot_hole_permissions.sql);
 * testeditor's create and update also come through the user role, so revoking those from editor
 * would change nothing testeditor sees.
 *
 * Before v0.101.1 a revoke left the entities and roles versions where they were, so open tabs
 * kept the button until a reload.
 */

import { test, expect, type Page, type Request } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { newPinnedContext } from './lib/harness.ts';
import { listRow } from './lib/ui.ts';

const PG = {
  bin: process.env.E2E_PSQL || 'psql',
  host: process.env.E2E_PG_HOST || 'localhost',
  port: process.env.E2E_PG_PORT || '15432',
  user: process.env.E2E_PG_USER || 'postgres',
  db: process.env.E2E_PG_DB || 'civic_os_db',
  password: process.env.E2E_PG_PASSWORD || 'securepassword123',
};

function sql(query: string): string {
  return execFileSync(
    PG.bin,
    ['-X', '-q', '-tA', '-v', 'ON_ERROR_STOP=1', '-h', PG.host, '-p', PG.port, '-U', PG.user, '-d', PG.db, '-c', query],
    { env: { ...process.env, PGPASSWORD: PG.password }, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  ).trim();
}

const ISSUE = 'Permission Cache Issue';
const EDITOR_HOLDS_DELETE = `SELECT count(*) FROM metadata.permission_roles pr
  JOIN metadata.permissions p ON p.id = pr.permission_id JOIN metadata.roles r ON r.id = pr.role_id
  WHERE p.table_name = 'Issue' AND p.permission = 'delete' AND r.role_key = 'editor'`;

/** Puts back editor's delete on Issue and removes the seeded issue, whatever state a failure left. */
function restore() {
  sql(`INSERT INTO metadata.permission_roles (permission_id, role_id)
       SELECT p.id, r.id FROM metadata.permissions p, metadata.roles r
       WHERE p.table_name = 'Issue' AND p.permission = 'delete' AND r.role_key = 'editor'
       ON CONFLICT DO NOTHING`);
  sql(`DELETE FROM public."Issue" WHERE display_name = '${ISSUE}'`);
}

/** One open tab: its page, the schema_entities requests it sent, and the console errors it logged. */
interface Tab { name: string; page: Page; schemaRequests: string[]; errors: string[] }

function watch(name: string, page: Page): Tab {
  const tab: Tab = { name, page, schemaRequests: [], errors: [] };
  page.on('request', (r: Request) => {
    if (new URL(r.url()).pathname.endsWith('/schema_entities')) tab.schemaRequests.push(r.url());
  });
  // Requests the pinned context blocks (third parties) log ERR_BLOCKED_BY_CLIENT; they are not app errors.
  page.on('console', (m) => {
    if (m.type() === 'error' && !m.text().includes('ERR_BLOCKED_BY_CLIENT')) tab.errors.push(m.text());
  });
  page.on('pageerror', (e) => tab.errors.push(e.message));
  return tab;
}

const deleteButton = (page: Page) => page.getByRole('button', { name: 'Delete', exact: true });

/** List, then the issue's detail page, both through the router (the first load is the only page load). */
async function openIssue(tab: Tab) {
  await tab.page.goto('/view/Issue');
  await listRow(tab.page, ISSUE).click();
  await expect(tab.page.getByRole('heading', { level: 1 })).toContainText(ISSUE);
}

/**
 * Two in-app navigations: the sidebar's Issues link (pothole's menu, 17_menu_layout.sql) and the row
 * again. Each one runs the schema version guard; neither loads the page. Returns the
 * schema_entities requests sent. (history.back() would do too, but a popstate trips the account
 * link's dev-mode NG0100 in AppComponent, which binds window.location.href through a function.)
 */
async function navigateAgain(tab: Tab): Promise<number> {
  const before = tab.schemaRequests.length;
  const loads: string[] = [];
  const onLoad = () => loads.push(tab.page.url());
  tab.page.on('load', onLoad);
  await tab.page.getByRole('button', { name: 'Open navigation menu' }).click();
  await tab.page.getByRole('navigation', { name: 'Sidebar' }).getByRole('link', { name: 'Issues', exact: true }).click();
  await expect(tab.page).toHaveURL(/\/view\/Issue$/);
  await listRow(tab.page, ISSUE).click();
  await expect(tab.page.getByRole('heading', { level: 1 })).toContainText(ISSUE);
  tab.page.off('load', onLoad);
  expect(loads, `${tab.name}: no page load`).toEqual([]);
  return tab.schemaRequests.length - before;
}

async function setEditorDelete(admin: Page, enabled: boolean) {
  const box = admin.getByRole('checkbox', { name: 'Delete permission for Issue', exact: true });
  await expect(box).toBeChecked({ checked: !enabled });
  await box.click();
  await expect.poll(() => sql(EDITOR_HOLDS_DELETE), { message: `editor delete on Issue ${enabled ? 'granted' : 'revoked'}` })
    .toBe(enabled ? '1' : '0');
  await expect(box).toBeChecked({ checked: enabled });
}

test.describe('role cache freshness', () => {
  test.beforeAll(restore);
  test.afterAll(restore);

  test('a revoke and a re-grant reach open tabs on their next navigation', async ({ browser }) => {
    sql(`INSERT INTO public."Issue" (display_name, created_user)
         SELECT '${ISSUE}', id FROM metadata.civic_os_users ORDER BY id LIMIT 1`);

    const adminContext = await newPinnedContext(browser, 'testadmin');
    const editorContext = await newPinnedContext(browser, 'testeditor');
    const userContext = await newPinnedContext(browser, 'testuser');
    try {
      const admin = await adminContext.newPage();
      const editors = [watch('testeditor tab 1', await editorContext.newPage()), watch('testeditor tab 2', await editorContext.newPage())];
      const user = watch('testuser', await userContext.newPage());

      await test.step('open tabs: editors see Delete, testuser does not', async () => {
        for (const tab of [...editors, user]) await openIssue(tab);
        for (const tab of editors) await expect(deleteButton(tab.page), tab.name).toBeVisible();
        await expect(deleteButton(user.page)).toHaveCount(0);
      });

      await test.step('testadmin revokes delete on Issue from editor', async () => {
        await admin.goto('/permissions');
        await admin.getByLabel('Select Role').selectOption({ label: 'editor' });
        await setEditorDelete(admin, false);
      });

      await test.step('editor tabs drop Delete after one schema refetch; testuser refetches nothing', async () => {
        for (const tab of editors) {
          expect(await navigateAgain(tab), `${tab.name}: schema_entities requests`).toBe(1);
          await expect(deleteButton(tab.page), tab.name).toHaveCount(0);
        }
        expect(await navigateAgain(user), 'testuser: schema_entities requests').toBe(0);
      });

      await test.step('testadmin grants it back; editor tabs show Delete again', async () => {
        await setEditorDelete(admin, true);
        for (const tab of editors) {
          expect(await navigateAgain(tab), `${tab.name}: schema_entities requests`).toBe(1);
          await expect(deleteButton(tab.page), tab.name).toBeVisible();
        }
        expect(await navigateAgain(user), 'testuser: schema_entities requests').toBe(0);
      });

      for (const tab of [...editors, user]) expect(tab.errors, `${tab.name}: console errors`).toEqual([]);
    } finally {
      await Promise.all([adminContext.close(), editorContext.close(), userContext.close()]);
    }
  });
});
