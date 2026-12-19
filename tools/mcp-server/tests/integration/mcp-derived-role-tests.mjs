#!/usr/bin/env node
/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Derived roles (v0.101.0) through one MCP session: a profile record gives its
 * user a derived role, and the session's per-user schema follows when the
 * record comes and goes, without a new token or a new session.
 *
 * Needs fixtures/derived-role-fixtures.sql (a profile extension
 * mcp_client_profile whose linked row gives the derived role mcp_client, the
 * only role with read on mcp_client_profile) and a token for a plain user.
 * Rows are written with psql through docker exec, as the deployment role.
 *
 * Usage:
 *   node mcp-derived-role-tests.mjs <postgrest_url> <jwt_token> <postgres_container>
 *
 * Output format (parsed by run-tests.sh):
 *   PASS:test description
 *   FAIL:test description|reason
 */

import { execFileSync } from 'node:child_process';
import { Client } from '@modelcontextprotocol/client';
import { InMemoryTransport } from '@modelcontextprotocol/server';
import { PostgRESTClient } from '../../dist/postgrest-client.js';
import { SchemaCache } from '../../dist/schema-cache.js';
import { createServer } from '../../dist/index.js';

const [postgrestUrl, token, container] = process.argv.slice(2);

if (!postgrestUrl || !token || !container) {
  console.error('Usage: node mcp-derived-role-tests.mjs <postgrest_url> <jwt_token> <postgres_container>');
  process.exit(1);
}

const userId = JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()).sub;
if (!/^[0-9a-f-]{36}$/i.test(userId ?? '')) {
  console.log(`FAIL:Derived role setup|token has no UUID sub`);
  process.exit(1);
}

function sql(statement) {
  return execFileSync('docker', [
    'exec', '-i', container, 'psql', '-U', 'postgres', '-d', 'civic_os_test',
    '-v', 'ON_ERROR_STOP=1', '-qtA', '-c', statement,
  ], { encoding: 'utf8' }).trim();
}

const cache = new SchemaCache(new PostgRESTClient({ baseUrl: postgrestUrl }), postgrestUrl);
await cache.initialize();

const server = createServer(cache, token);
const [serverTransport, clientTransport] = InMemoryTransport.createLinkedPair();
const client = new Client({ name: 'derived-role-test-client', version: '1.0.0' });
await server.connect(serverTransport);
await client.connect(clientTransport);

/** The Permissions line list_entities gives the profile entity, '' when it is not listed. */
async function profilePermissions() {
  const result = await client.callTool({ name: 'list_entities', arguments: {} });
  const text = result.content.filter(c => c.type === 'text').map(c => c.text).join('\n');
  const entry = text.split('\n- ').find(block => block.includes('`mcp_client_profile`'));
  return entry?.match(/Permissions: ([^|\n]*)/)?.[1].trim() ?? '';
}

function check(name, ok, reason) {
  console.log(ok ? `PASS:${name}` : `FAIL:${name}|${reason}`);
}

try {
  // The first tool call waits for the session's sign-in refresh, which creates the user row
  const before = await profilePermissions();
  check('Derived role: a user without a profile record lacks read on the profile entity',
    !before.includes('read'), `permissions were "${before}"`);

  const userRow = sql(`SELECT count(*) FROM metadata.civic_os_users WHERE id = '${userId}'`);
  check('Derived role: the first tool call waited for the sign-in refresh (user row exists)',
    userRow === '1', `civic_os_users rows for the user: ${userRow}`);

  sql(`INSERT INTO public.mcp_client_profile (user_id) VALUES ('${userId}')`);
  const linked = await profilePermissions();
  check('Derived role: a linked profile record grants read in the same MCP session',
    linked.includes('read'), `permissions were "${linked}"`);

  sql(`DELETE FROM public.mcp_client_profile WHERE user_id = '${userId}'`);
  const removed = await profilePermissions();
  check('Derived role: removing the profile record withdraws read in the same MCP session',
    !removed.includes('read'), `permissions were "${removed}"`);
} catch (err) {
  console.log(`FAIL:Derived role session|${err instanceof Error ? err.message : String(err)}`);
} finally {
  try { sql(`DELETE FROM public.mcp_client_profile WHERE user_id = '${userId}'`); } catch { /* best effort */ }
  await client.close();
  await server.close();
}
