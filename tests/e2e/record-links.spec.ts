/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

/**
 * Record linking by verified email (v0.95.0, issue #227) on client-intake, whose
 * required "Client Profile" extension (clients) names `email` as its link column
 * (init script 33_). Not an equivalence flow: nothing is recorded. Each run creates
 * its own Keycloak users with a run suffix, so the spec runs again on the same stack.
 *
 *   01 a walk-in's record, created by staff, links at the person's first sign-in,
 *      and the profile check waits for that sign-in refresh (delayed 3 s here) instead
 *      of asking for a profile the person already has
 *   02 staff create a client with a verified account's address and it links; a second
 *      unlinked record with an address in use is refused with the translated message,
 *      in English and in Arabic (right to left)
 *   03 an admin unlinks one record and moves another from the person's profile, the
 *      history names the admin, and staff see neither control on their own profile
 *
 * Run against a client-intake stack and `npm start`:
 *   cd tests/e2e && npx playwright test --project record-links
 */

import { test, expect, type Browser, type Page } from '@playwright/test';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { APP_ORIGIN, POSTGREST_ORIGIN, KEYCLOAK_ORIGIN, KEYCLOAK_REALM, KEYCLOAK_CLIENT_ID } from './lib/config.mjs';

test.describe.configure({ mode: 'serial' });

const RUN = Date.now().toString(36);
const SHOT_DIR = path.join(import.meta.dirname, '.artifacts', 'record-links');

interface Person { username: string; email: string; password: string; first: string; id?: string }

function person(key: string, first: string): Person {
  return { username: `rl-${key}-${RUN}`, email: `rl-${key}-${RUN}@example.test`, password: crypto.randomBytes(12).toString('hex'), first };
}

const staff = person('staff', 'Sana');
const walkin = person('walkin', 'Amina');
const target = person('target', 'Tariq');
const mover = person('mover', 'Mona');

async function form(url: string, body: Record<string, string>): Promise<any> {
  const res = await fetch(url, { method: 'POST', body: new URLSearchParams(body) });
  if (!res.ok) throw new Error(`${url}: ${res.status} ${await res.text()}`);
  return res.json();
}

async function adminToken(): Promise<string> {
  const json = await form(`${KEYCLOAK_ORIGIN}/realms/master/protocol/openid-connect/token`,
    { grant_type: 'password', client_id: 'admin-cli', username: 'admin', password: 'admin' });
  return json.access_token;
}

/** Creates a Keycloak user with a verified address and the given realm roles. */
async function createUser(p: Person, roles: string[]): Promise<void> {
  const token = await adminToken();
  const base = `${KEYCLOAK_ORIGIN}/admin/realms/${KEYCLOAK_REALM}`;
  const headers = { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' };
  const created = await fetch(`${base}/users`, {
    method: 'POST', headers,
    body: JSON.stringify({
      username: p.username, email: p.email, emailVerified: true, enabled: true, firstName: p.first, lastName: 'Linktest',
      credentials: [{ type: 'password', value: p.password, temporary: false }],
    }),
  });
  expect(created.status, `create ${p.username}`).toBe(201);
  const [user] = await (await fetch(`${base}/users?username=${p.username}&exact=true`, { headers })).json();
  const mappings = [];
  for (const role of ['user', ...roles]) {
    // The worker's role sync creates instance roles in Keycloak; on a stack where it has not run, create the role here.
    let found = await fetch(`${base}/roles/${role}`, { headers });
    if (found.status === 404) {
      const made = await fetch(`${base}/roles`, { method: 'POST', headers, body: JSON.stringify({ name: role }) });
      expect(made.status, `create realm role ${role}`).toBe(201);
      found = await fetch(`${base}/roles/${role}`, { headers });
    }
    expect(found.status, `realm role ${role}`).toBe(200);
    mappings.push(await found.json());
  }
  const mapped = await fetch(`${base}/users/${user.id}/role-mappings/realm`, { method: 'POST', headers, body: JSON.stringify(mappings) });
  expect(mapped.status, `map roles to ${p.username}`).toBe(204);
  p.id = user.id;
}

async function userToken(username: string, password: string): Promise<string> {
  const json = await form(`${KEYCLOAK_ORIGIN}/realms/${KEYCLOAK_REALM}/protocol/openid-connect/token`,
    { grant_type: 'password', client_id: KEYCLOAK_CLIENT_ID, username, password });
  return json.access_token;
}

async function api<T = any>(token: string, method: string, pathName: string, body?: unknown): Promise<T> {
  const res = await fetch(`${POSTGREST_ORIGIN}/${pathName}`, {
    method,
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Prefer: 'return=representation' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${pathName}: ${res.status} ${text}`);
  return (text ? JSON.parse(text) : null) as T;
}

/** A browser session signed in through the Keycloak login page. */
async function signIn(browser: Browser, p: { username: string; password: string }, returnUrl: string, setup?: (page: Page) => Promise<void>): Promise<Page> {
  const context = await browser.newContext({ baseURL: APP_ORIGIN, viewport: { width: 1280, height: 900 } });
  await context.addInitScript(() => {
    if (!localStorage.getItem('civic-os-locale')) localStorage.setItem('civic-os-locale', 'en');
  });
  const page = await context.newPage();
  if (setup) await setup(page);
  await page.goto(`/login?returnUrl=${encodeURIComponent(returnUrl)}`);
  await page.waitForURL(/\/realms\/.*\/protocol\/openid-connect\/auth/);
  await page.locator('#username').fill(p.username);
  await page.locator('#password').fill(p.password);
  await page.locator('#kc-login').click();
  await page.waitForURL((u) => u.origin === APP_ORIGIN && !u.pathname.startsWith('/login'));
  return page;
}

async function shot(page: Page, name: string) {
  fs.mkdirSync(SHOT_DIR, { recursive: true });
  // Let transitions (modal fades) settle so the picture shows the final page. Bounded: spinners never finish.
  await page.evaluate(() => Promise.race([
    Promise.all(document.getAnimations()
      .filter(a => a.effect?.getComputedTiming().endTime !== Infinity)
      .map(a => a.finished.catch(() => undefined))),
    new Promise(resolve => setTimeout(resolve, 1_500)),
  ]));
  await page.screenshot({ path: path.join(SHOT_DIR, `${name}.png`), fullPage: true });
}

let admin: string;

test.beforeAll(async () => {
  await createUser(staff, ['staff']);
  await createUser(walkin, []);
  await createUser(target, []);
  await createUser(mover, []);
  admin = await userToken('testadmin', 'testadmin');
  await api(admin, 'POST', 'rpc/refresh_current_user', {});
  // Staff need a Client Profile of their own to pass the profile check: a walk-in record
  // made by the admin, which links at their first sign-in like anyone else's.
  await api(admin, 'POST', 'clients', { first_name: staff.first, last_name: 'Linktest', email: staff.email });
  // The move target signs in once (no record yet), so the account exists and is verified.
  await api(await userToken(mover.username, mover.password), 'POST', 'rpc/refresh_current_user', {});
});

test('01 a walk-in record links at first sign-in and the profile check waits for it', async ({ browser }) => {
  const [record] = await api(admin, 'POST', 'clients', { first_name: walkin.first, last_name: 'Walkin', email: walkin.email.toUpperCase() });
  expect(record.user_id).toBeNull();

  let refreshDone = false;
  let profileModalSeen = false;
  const page = await signIn(browser, walkin, '/', async (p) => {
    await p.route('**/rpc/refresh_current_user', async (route) => {
      await new Promise((r) => setTimeout(r, 3000));
      await route.continue();
      refreshDone = true;
    });
  });
  // Watch for the profile check's modal until the delayed refresh has answered and the app settled.
  const modal = page.getByRole('dialog', { name: 'Complete Your Profile' });
  const deadline = Date.now() + 15_000;
  let settledAt = 0;
  while (Date.now() < deadline) {
    if (await modal.isVisible()) profileModalSeen = true;
    if (refreshDone && !settledAt) settledAt = Date.now();
    if (settledAt && Date.now() - settledAt > 2000) break;
    await page.waitForTimeout(100);
  }
  expect(refreshDone, 'the sign-in refresh ran').toBe(true);
  expect(profileModalSeen, 'the profile check never asked for the linked profile').toBe(false);

  const [linked] = await api(admin, 'GET', `clients?id=eq.${record.id}&select=user_id`);
  expect(linked.user_id).toBe(walkin.id);
  const [history] = await api(admin, 'GET', `record_link_history?record_id=eq.${record.id}&select=source,to_user_id`);
  expect(history).toEqual({ source: 'sign_in', to_user_id: walkin.id });

  await page.goto('/profile');
  await expect(page.getByText('Walkin').first()).toBeVisible();
  await shot(page, '01-walkin-profile-linked');
  await page.context().close();
});

test('02 staff create a linked client, and a duplicate address is refused in English and Arabic', async ({ browser }) => {
  await api(await userToken(target.username, target.password), 'POST', 'rpc/refresh_current_user', {});
  const page = await signIn(browser, staff, '/create/clients');
  await expect(page.getByRole('textbox', { name: 'First Name' })).toBeVisible();

  await page.getByRole('textbox', { name: 'First Name' }).fill(target.first);
  await page.getByRole('textbox', { name: 'Last Name' }).fill('Walkin');
  await page.getByRole('textbox', { name: 'Email' }).fill(target.email);
  await page.getByRole('button', { name: 'Save', exact: true }).click();
  await expect(page.getByRole('button', { name: /^View / })).toBeVisible();
  const [created] = await api(admin, 'GET', `clients?email=eq.${target.email}&select=id,user_id`);
  expect(created.user_id, 'the new record links to the verified account').toBe(target.id);

  // An unlinked walk-in already holds this address.
  const nobody = `rl-nobody-${RUN}@example.test`;
  await api(admin, 'POST', 'clients', { first_name: 'First', last_name: 'Walkin', email: nobody });

  const tryDuplicate = async () => {
    await page.goto('/create/clients');
    await page.locator('input[type="text"]').first().waitFor();
    const inputs = page.locator('form input[type="text"]');
    await inputs.nth(0).fill('Second');
    await inputs.nth(1).fill('Walkin');
    await page.locator('form input[type="email"]').fill(nobody);
    await page.locator('form button[type="submit"]').click();
  };

  await tryDuplicate();
  await expect(page.getByText('Another record that is not linked to an account already uses this email address.')).toBeVisible();
  await shot(page, '02-duplicate-email-en');

  await page.evaluate(() => localStorage.setItem('civic-os-locale', 'ar'));
  await tryDuplicate();
  await expect(page.locator('html')).toHaveAttribute('dir', 'rtl');
  await expect(page.getByText('يستخدم سجل آخر غير مرتبط بحساب عنوان البريد الإلكتروني هذا بالفعل.')).toBeVisible();
  await shot(page, '02-duplicate-email-ar');

  const rows = await api(admin, 'GET', `clients?email=eq.${nobody}&select=id`);
  expect(rows, 'no second record was written').toHaveLength(1);
  await page.evaluate(() => localStorage.setItem('civic-os-locale', 'en'));
  await page.context().close();
});

test('03 an admin unlinks and moves records from a profile; staff see neither control', async ({ browser }) => {
  const page = await signIn(browser, { username: 'testadmin', password: 'testadmin' }, `/profile/${walkin.id}`);

  // Unlink the walk-in's record.
  // The visible label is the accessible name (WCAG 2.5.3); the section name is its description.
  const unlink = page.getByRole('button', { name: 'Unlink', exact: true });
  await expect(unlink).toHaveAccessibleDescription('Client Profile');
  await expect(unlink).toBeVisible();
  await shot(page, '03-admin-profile-controls');
  await unlink.click();
  const unlinkDialog = page.getByRole('dialog', { name: 'Unlink record' });
  await expect(unlinkDialog.getByText('The change is recorded in the link history.')).toBeVisible();
  await shot(page, '03-unlink-confirm');
  await unlinkDialog.getByRole('button', { name: 'Unlink', exact: true }).click();
  await expect(unlinkDialog).toBeHidden();
  const [unlinked] = await api(admin, 'GET', `clients?email=eq.${walkin.email.toUpperCase()}&select=id,user_id`);
  expect(unlinked.user_id).toBeNull();

  // A later sign-in does not link it again.
  await api(await userToken(walkin.username, walkin.password), 'POST', 'rpc/refresh_current_user', {});
  const [still] = await api(admin, 'GET', `clients?id=eq.${unlinked.id}&select=user_id`);
  expect(still.user_id, 'an unlinked record stays unlinked at sign-in').toBeNull();

  // Move the target's record to the mover.
  await page.goto(`/profile/${target.id}`);
  const move = page.getByRole('button', { name: 'Move to another account', exact: true });
  await expect(move).toHaveAccessibleDescription('Client Profile');
  await move.click();
  const picker = page.getByRole('dialog', { name: /^Move Client Profile to/ });
  // Select by the run's own address: earlier runs leave users with the same first name.
  await picker.getByRole('textbox', { name: 'Search' }).fill(mover.email);
  await picker.getByRole('row', { name: new RegExp(mover.email) }).getByRole('radio').click();
  await picker.getByRole('button', { name: 'Confirm' }).click();
  const moveDialog = page.getByRole('dialog', { name: 'Move record' });
  await expect(moveDialog).toBeVisible();
  await shot(page, '03-move-confirm');
  await moveDialog.getByRole('button', { name: 'Move to another account' }).click();
  await expect(moveDialog).toBeHidden();
  const [moved] = await api(admin, 'GET', `clients?email=eq.${target.email}&select=id,user_id`);
  expect(moved.user_id).toBe(mover.id);

  const history = await api(admin, 'GET', `record_link_history?record_id=in.(${unlinked.id},${moved.id})&source=like.admin_*&select=source,actor_id&order=id`);
  const adminId = JSON.parse(Buffer.from(admin.split('.')[1], 'base64url').toString()).sub;
  expect(history).toEqual([
    { source: 'admin_unlink', actor_id: adminId },
    { source: 'admin_move', actor_id: adminId },
  ]);
  await page.context().close();

  // Staff see no link controls on their own linked profile, and the link views return nothing.
  const staffPage = await signIn(browser, staff, '/profile');
  await expect(staffPage.getByText('Linktest').first()).toBeVisible();
  await expect(staffPage.getByRole('button', { name: 'Unlink', exact: true })).toHaveCount(0);
  await expect(staffPage.getByRole('button', { name: 'Move to another account', exact: true })).toHaveCount(0);
  const staffToken = await userToken(staff.username, staff.password);
  expect(await api(staffToken, 'GET', 'record_link_history?select=id')).toEqual([]);
  expect(await api(staffToken, 'GET', 'record_link_problems?select=id')).toEqual([]);
  await staffPage.context().close();
});
