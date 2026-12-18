/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

/**
 * Record invitations (v0.96.0, issue #225) on client-intake, whose "Client Profile"
 * extension (clients) names `email` as its link column (init script 33_) and offers
 * the "Invite to Sign In" and "Create Account" actions to staff (init script 34_).
 * Not an equivalence flow: nothing is recorded. Each run creates its own Keycloak
 * users and clients with a run suffix, so the spec runs again on the same stack.
 *
 *   01 staff invite a walk-in from the client's Detail page; Inbucket holds the email
 *      with its /invite/ link
 *   02 the link, opened signed out, offers one Continue to the sign-in page; registering
 *      there with a new account (another address) returns to the page, accepts, links
 *      the record, and the profile shows it
 *   03 "Create Account" on another client: the worker creates the account and links
 *      the record before anyone signs in, and the welcome email arrives
 *   04 an Excel import of clients sends X-Civic-OS-Import: 1 and sends no invitation
 *   05 in Arabic, the action result and the invite page are translated, right to left
 *   06 staff create a client at the address of a verified account with no record: the
 *      record links on save and the account gets "Your profile has been updated", naming
 *      the address and linking to /profile; accepting in 02 sent no such email
 *
 * Run against a client-intake stack (with its worker and Inbucket) and `npm start`:
 *   cd tests/e2e && npx playwright test --project record-invitations
 */

import { test, expect, type Browser, type Page } from '@playwright/test';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import * as XLSX from 'xlsx';
import { APP_ORIGIN, POSTGREST_ORIGIN, KEYCLOAK_ORIGIN, KEYCLOAK_REALM, KEYCLOAK_CLIENT_ID } from './lib/config.mjs';

test.describe.configure({ mode: 'serial' });

const INBUCKET_ORIGIN = process.env['INBUCKET_ORIGIN'] ?? 'http://localhost:9100';
const RUN = Date.now().toString(36);
const SHOT_DIR = path.join(import.meta.dirname, '.artifacts', 'record-invitations');

interface Person { username: string; email: string; password: string; first: string; id?: string }

function person(key: string, first: string): Person {
  return { username: `ri-${key}-${RUN}`, email: `ri-${key}-${RUN}@example.test`, password: crypto.randomBytes(12).toString('hex'), first };
}

const staff = person('staff', 'Sana');
const walkin = person('walkin', 'Amina');
// The walk-in registers with a personal address, not the one on their record.
const walkinOwn = person('own', 'Amina');
const created = person('created', 'Carlos');
const imported = person('imported', 'Ines');
const arabic = person('arabic', 'Layla');
const verified = person('verified', 'Noor');

let admin: string;
let staffToken: string;
let walkinToken: string;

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
  const res = await fetch(`${base}/users`, {
    method: 'POST', headers,
    body: JSON.stringify({
      username: p.username, email: p.email, emailVerified: true, enabled: true, firstName: p.first, lastName: 'Invitetest',
      credentials: [{ type: 'password', value: p.password, temporary: false }],
    }),
  });
  expect(res.status, `create ${p.username}`).toBe(201);
  const [user] = await (await fetch(`${base}/users?username=${p.username}&exact=true`, { headers })).json();
  const mappings = [];
  for (const role of ['user', ...roles]) {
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

async function newClient(p: Person, lastName: string): Promise<{ id: number; user_id: string | null }> {
  const [row] = await api(admin, 'POST', 'clients', { first_name: p.first, last_name: lastName, email: p.email });
  return row;
}

async function clientUser(id: number): Promise<string | null> {
  const [row] = await api(admin, 'GET', `clients?id=eq.${id}&select=user_id`);
  return row.user_id;
}

/** The messages Inbucket holds for an address (its mailbox is the local part). */
async function mailbox(email: string): Promise<Array<{ id: string; subject: string }>> {
  const res = await fetch(`${INBUCKET_ORIGIN}/api/v1/mailbox/${encodeURIComponent(email.split('@')[0])}`);
  return res.ok ? res.json() : [];
}

/** Waits for a message to an address and returns its text body. */
async function awaitMail(email: string, timeout = 60_000): Promise<{ subject: string; text: string }> {
  let found: { id: string; subject: string } | undefined;
  await expect.poll(async () => (found = (await mailbox(email))[0]), { timeout, message: `mail to ${email}` }).toBeTruthy();
  const res = await fetch(`${INBUCKET_ORIGIN}/api/v1/mailbox/${encodeURIComponent(email.split('@')[0])}/${found!.id}`);
  const msg = await res.json();
  return { subject: found!.subject, text: `${msg.body?.text ?? ''}\n${msg.body?.html ?? ''}` };
}

function inviteToken(text: string): string {
  const m = text.match(/\/invite\/([0-9a-f]{64})/);
  expect(m, 'an /invite/ link in the email').not.toBeNull();
  return m![1];
}

async function newPage(browser: Browser, locale: string): Promise<Page> {
  const context = await browser.newContext({ baseURL: APP_ORIGIN, viewport: { width: 1280, height: 900 } });
  await context.addInitScript((l) => {
    if (!localStorage.getItem('civic-os-locale')) localStorage.setItem('civic-os-locale', l);
  }, locale);
  return context.newPage();
}

/** A browser session signed in through the Keycloak login page. */
async function signIn(browser: Browser, p: { username: string; password: string }, returnUrl: string, locale = 'en'): Promise<Page> {
  const page = await newPage(browser, locale);
  await page.goto(`/login?returnUrl=${encodeURIComponent(returnUrl)}`);
  await page.waitForURL(/\/realms\/.*\/protocol\/openid-connect\/auth/);
  await page.locator('#username').fill(p.username);
  await page.locator('#password').fill(p.password);
  await page.locator('#kc-login').click();
  await page.waitForURL((u) => u.origin === APP_ORIGIN && !u.pathname.startsWith('/login'));
  return page;
}

/** Runs a Detail page action through its confirmation dialog. */
async function runAction(page: Page, label: string, confirm: string) {
  await page.getByRole('button', { name: label, exact: true }).click();
  await page.getByRole('dialog').getByRole('button', { name: confirm, exact: true }).click();
}

async function shot(page: Page, name: string) {
  fs.mkdirSync(SHOT_DIR, { recursive: true });
  await page.evaluate(() => Promise.race([
    Promise.all(document.getAnimations()
      .filter(a => a.effect?.getComputedTiming().endTime !== Infinity)
      .map(a => a.finished.catch(() => undefined))),
    new Promise(resolve => setTimeout(resolve, 1_500)),
  ]));
  await page.screenshot({ path: path.join(SHOT_DIR, `${name}.png`), fullPage: true });
}

let walkinClient: { id: number };
let walkinInviteToken: string;

test.beforeAll(async () => {
  await createUser(staff, ['staff']);
  admin = await userToken('testadmin', 'testadmin');
  await api(admin, 'POST', 'rpc/refresh_current_user', {});
  // Staff need a Client Profile of their own to pass the profile check; it links at their first sign-in.
  await api(admin, 'POST', 'clients', { first_name: staff.first, last_name: 'Invitetest', email: staff.email });
  staffToken = await userToken(staff.username, staff.password);
  await api(staffToken, 'POST', 'rpc/refresh_current_user', {});
});

test('01 staff invite a walk-in and the email carries the invitation link', async ({ browser }) => {
  walkinClient = await newClient(walkin, 'Walkin');
  const page = await signIn(browser, staff, `/view/clients/${walkinClient.id}`);
  await runAction(page, 'Invite to Sign In', 'Confirm');
  await expect(page.getByText('Invitation sent.')).toBeVisible();
  await shot(page, '01-invitation-sent');

  const mail = await awaitMail(walkin.email);
  expect(mail.text).toContain(`This invitation was sent to ${walkin.email}.`);
  walkinInviteToken = inviteToken(mail.text);
  expect(await clientUser(walkinClient.id)).toBeNull();
  await page.context().close();
});

test('02 the link offers Continue to the sign-in page, and registering there accepts and links the record', async ({ browser }) => {
  const page = await newPage(browser, 'en');
  await page.goto(`/invite/${walkinInviteToken}`);
  await expect(page.getByRole('heading', { name: 'Your invitation' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Continue', exact: true })).toBeVisible();
  await shot(page, '02-invite-signed-out');

  await page.getByRole('button', { name: 'Continue', exact: true }).click();
  await page.waitForURL(/\/protocol\/openid-connect\/auth/);
  await page.locator('#kc-registration a').click();
  await page.waitForURL(/\/login-actions\/registration|\/protocol\/openid-connect\/registrations/);
  await page.locator('#firstName').fill(walkinOwn.first);
  await page.locator('#lastName').fill('Walkin');
  await page.locator('#email').fill(walkinOwn.email);
  if (await page.locator('#username').isVisible()) await page.locator('#username').fill(walkinOwn.username);
  await page.locator('#password').fill(walkinOwn.password);
  await page.locator('#password-confirm').fill(walkinOwn.password);
  await page.locator('#kc-register-form [type=submit]').click();

  await page.waitForURL((u) => u.origin === APP_ORIGIN && u.pathname === `/invite/${walkinInviteToken}`);
  await expect(page.getByText("You're all set. Your record is now linked to your account.")).toBeVisible({ timeout: 20_000 });
  await shot(page, '02-invite-accepted');

  walkinToken = await userToken(walkinOwn.username, walkinOwn.password);
  const [me] = await api(walkinToken, 'GET', 'clients?select=id,user_id');
  expect(me.id).toBe(walkinClient.id);
  expect(await clientUser(walkinClient.id)).toBe(me.user_id);

  await page.getByRole('link', { name: 'Go to my profile' }).click();
  await page.waitForURL(/\/profile/);
  await expect(page.getByText('Walkin').first()).toBeVisible();
  await shot(page, '02-profile');

  // Opening the link again is still a success for the person who accepted it.
  await page.goto(`/invite/${walkinInviteToken}`);
  await expect(page.getByText("You're all set. Your record is now linked to your account.")).toBeVisible();
  await page.context().close();
});

test('03 Create Account makes the account, links the record before sign-in and sends the welcome email', async ({ browser }) => {
  const client = await newClient(created, 'Created');
  const page = await signIn(browser, staff, `/view/clients/${client.id}`);
  await runAction(page, 'Create Account', 'Confirm');
  await expect(page.getByText(/The account is being created/)).toBeVisible();
  await shot(page, '03-account-requested');

  await expect.poll(() => clientUser(client.id), { timeout: 60_000, message: 'record linked by the worker' }).not.toBeNull();
  const mail = await awaitMail(created.email);
  expect(mail.text).not.toMatch(/\/invite\//);
  await page.reload();
  await expect(page.getByRole('button', { name: 'Create Account', exact: true })).toHaveCount(0);
  await page.context().close();
});

test('04 an Excel import marks its request and sends no invitation', async ({ browser }) => {
  const rows = [
    { 'First Name': 'hint', 'Last Name': 'hint', Email: 'hint' },
    { 'First Name': 'First Name', 'Last Name': 'Last Name', Email: 'Email' },
    { 'First Name': imported.first, 'Last Name': 'Imported', Email: imported.email },
  ];
  const book = XLSX.utils.book_new();
  XLSX.utils.book_append_sheet(book, XLSX.utils.json_to_sheet(rows, { skipHeader: true }), 'Import Data');
  fs.mkdirSync(SHOT_DIR, { recursive: true });
  const file = path.join(SHOT_DIR, `import-${RUN}.xlsx`);
  // The ESM build of xlsx has no file system access: write the bytes ourselves.
  fs.writeFileSync(file, XLSX.write(book, { type: 'buffer', bookType: 'xlsx' }));

  const page = await signIn(browser, staff, '/view/clients');
  await page.getByRole('button', { name: 'Import', exact: true }).click();
  await page.locator('input[type=file]').setInputFiles(file);
  await expect(page.getByText('Validation successful! 1 rows ready to import.')).toBeVisible({ timeout: 20_000 });
  const insert = page.waitForRequest((r) => r.method() === 'POST' && new URL(r.url()).pathname === '/clients');
  await page.getByRole('button', { name: 'Proceed with Import' }).click();
  expect((await insert).headers()['x-civic-os-import']).toBe('1');
  await expect(page.getByText('Successfully imported 1 records!')).toBeVisible({ timeout: 20_000 });
  await shot(page, '04-import-done');

  const [row] = await api(admin, 'GET', `clients?email=eq.${imported.email}&select=id,user_id`);
  expect(row.user_id).toBeNull();
  await page.waitForTimeout(5_000);
  expect(await mailbox(imported.email)).toHaveLength(0);
  await page.context().close();
});

test('05 in Arabic the action result and the invite page are translated and right to left', async ({ browser }) => {
  const client = await newClient(arabic, 'Arabic');
  const page = await signIn(browser, staff, `/view/clients/${client.id}`, 'ar');
  await expect(page.locator('html')).toHaveAttribute('dir', 'rtl');
  await runAction(page, 'دعوة لتسجيل الدخول', 'تأكيد');
  await expect(page.getByText('تم إرسال الدعوة.')).toBeVisible();
  await shot(page, '05-ar-invitation-sent');
  await page.context().close();

  const token = inviteToken((await awaitMail(arabic.email)).text);
  const invite = await newPage(browser, 'ar');
  await invite.goto(`/invite/${token}`);
  await expect(invite.locator('html')).toHaveAttribute('dir', 'rtl');
  await expect(invite.getByRole('heading', { name: 'دعوتك' })).toBeVisible();
  await expect(invite.getByRole('button', { name: 'متابعة', exact: true })).toBeVisible();
  await shot(invite, '05-ar-invite-page');

  // The walk-in, signed in, opens an invitation meant for someone else's record.
  const other = await signIn(browser, walkinOwn, `/invite/${token}`, 'ar');
  await expect(other.locator('html')).toHaveAttribute('dir', 'rtl');
  await expect(other.getByRole('alert')).toBeVisible();
  await shot(other, '05-ar-account-has-record');
  expect(await clientUser(client.id)).toBeNull();
  await invite.context().close();
  await other.context().close();
});

test('06 a staff-created record that links to a verified account sends the profile updated email', async ({ browser }) => {
  await createUser(verified, []);
  // The account signs in once, which stamps its verified address; it has no record yet.
  await api(await userToken(verified.username, verified.password), 'POST', 'rpc/refresh_current_user', {});

  const page = await signIn(browser, staff, '/create/clients');
  await page.getByRole('textbox', { name: 'First Name' }).fill(verified.first);
  await page.getByRole('textbox', { name: 'Last Name' }).fill('Verified');
  await page.getByRole('textbox', { name: 'Email' }).fill(verified.email);
  await page.getByRole('button', { name: 'Save', exact: true }).click();
  await expect(page.getByRole('button', { name: /^View / })).toBeVisible();
  const [row] = await api(admin, 'GET', `clients?email=eq.${verified.email}&select=id,user_id`);
  expect(row.user_id, 'linked on save').toBe(verified.id);
  await page.context().close();

  const mail = await awaitMail(verified.email);
  expect(mail.subject).toMatch(/profile has been updated$/);
  expect(mail.text).toContain(`Hello ${verified.first},`);
  expect(mail.text).toContain(`linked to your account for ${verified.email}`);
  expect(mail.text).toMatch(/href="https?:\/\/[^"]+\/profile"/);

  // Accepting an invitation (02) is the person's own act and sends no such email.
  const own = await mailbox(walkinOwn.email);
  expect(own.filter((m) => /profile has been updated/.test(m.subject))).toHaveLength(0);
});
