#!/usr/bin/env node
/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: AGPL-3.0-or-later
 *
 * Permission cache freshness (v0.101.1) through two MCP sessions on one shared
 * schema cache. A grant of a role is revoked and given back mid-session:
 * the session of a user who holds the role sees the change on its next tool
 * call, and the session of a user who does not hold it fetches no schema.
 *
 * Needs fixtures/derived-role-fixtures.sql: the derived role mcp_client (given
 * by a linked mcp_client_profile row) holds read and update on
 * mcp_client_profile. The holder is a plain user given a profile row; the
 * other session belongs to a user without one. Grants and rows are written
 * with psql through docker exec, as the deployment role.
 *
 * Usage:
 *   node mcp-permission-cache-tests.mjs <postgrest_url> <holder_jwt> <other_jwt> <postgres_container>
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

const [postgrestUrl, holderToken, otherToken, container] = process.argv.slice(2);

if (!postgrestUrl || !holderToken || !otherToken || !container) {
  console.error('Usage: node mcp-permission-cache-tests.mjs <postgrest_url> <holder_jwt> <other_jwt> <postgres_container>');
  process.exit(1);
}

const holderId = JSON.parse(Buffer.from(holderToken.split('.')[1], 'base64url').toString()).sub;
if (!/^[0-9a-f-]{36}$/i.test(holderId ?? '')) {
  console.log('FAIL:Permission cache setup|holder token has no UUID sub');
  process.exit(1);
}

function sql(statement) {
  return execFileSync('docker', [
    'exec', '-i', container, 'psql', '-U', 'postgres', '-d', 'civic_os_test',
    '-v', 'ON_ERROR_STOP=1', '-qtA', '-c', statement,
  ], { encoding: 'utf8' }).trim();
}

const GRANT_ROW = `
  FROM metadata.permissions p, metadata.roles r
  WHERE p.table_name = 'mcp_client_profile' AND p.permission = 'update' AND r.role_key = 'mcp_client'`;

function revokeUpdate() {
  sql(`DELETE FROM metadata.permission_roles pr USING metadata.permissions p, metadata.roles r
       WHERE pr.permission_id = p.id AND pr.role_id = r.id
         AND p.table_name = 'mcp_client_profile' AND p.permission = 'update' AND r.role_key = 'mcp_client'`);
}

function grantUpdate() {
  sql(`INSERT INTO metadata.permission_roles (permission_id, role_id) SELECT p.id, r.id ${GRANT_ROW} ON CONFLICT DO NOTHING`);
}

// Schema requests per caller, recorded at the fetch every PostgREST client uses (core's
// fetch transport reads globalThis.fetch on each request).
const schemaRequests = new Map([[holderToken, 0], [otherToken, 0]]);
const realFetch = globalThis.fetch;
globalThis.fetch = (url, init) => {
  if (/\/schema_entities(\?|$)/.test(String(url))) {
    const auth = new Headers(init?.headers).get('authorization') ?? '';
    const token = auth.replace(/^Bearer /, '');
    if (schemaRequests.has(token)) schemaRequests.set(token, schemaRequests.get(token) + 1);
  }
  return realFetch(url, init);
};

const cache = new SchemaCache(new PostgRESTClient({ baseUrl: postgrestUrl }), postgrestUrl);
await cache.initialize();

async function connect(token, name) {
  const server = createServer(cache, token);
  const [serverTransport, clientTransport] = InMemoryTransport.createLinkedPair();
  const client = new Client({ name, version: '1.0.0' });
  await server.connect(serverTransport);
  await client.connect(clientTransport);
  return { server, client };
}

function text(result) {
  return result.content.filter(c => c.type === 'text').map(c => c.text).join('\n');
}

/** The Permissions line list_entities gives the profile entity, '' when it is not listed. */
// list_entities names the update permission "edit"
const canEdit = permissions => permissions.split(',').map(p => p.trim()).includes('edit');

async function profilePermissions(client) {
  const listing = text(await client.callTool({ name: 'list_entities', arguments: {} }));
  const entry = listing.split('\n- ').find(block => block.includes('`mcp_client_profile`'));
  return entry?.match(/Permissions: ([^|\n]*)/)?.[1].trim() ?? '';
}

async function rename(client, id, displayName) {
  const result = await client.callTool({
    name: 'update_record',
    arguments: { entity: 'mcp_client_profile', id, data: { display_name: displayName } },
  });
  return { refused: /do not have permission/i.test(text(result)), text: text(result) };
}

function check(name, ok, reason) {
  console.log(ok ? `PASS:${name}` : `FAIL:${name}|${reason}`);
}

const sessions = [];
try {
  grantUpdate();
  sql(`DELETE FROM public.mcp_client_profile WHERE user_id = '${holderId}'`);

  const holder = await connect(holderToken, 'permission-cache-holder');
  const other = await connect(otherToken, 'permission-cache-other');
  sessions.push(holder, other);

  // The first tool call waits for the sign-in refresh, which creates the holder's user row
  await profilePermissions(holder.client);
  const profileId = sql(`INSERT INTO public.mcp_client_profile (user_id, display_name)
                         VALUES ('${holderId}', 'Permission cache profile') RETURNING id`);

  const before = await profilePermissions(holder.client);
  check('Permission cache: the holder starts with update on the profile entity',
    canEdit(before), `permissions were "${before}"`);
  await profilePermissions(other.client);

  const holderBefore = schemaRequests.get(holderToken);
  const otherBefore = schemaRequests.get(otherToken);

  revokeUpdate();

  const revoked = await rename(holder.client, profileId, 'Renamed after revoke');
  check('Permission cache: the holder\'s next tool call refuses the write after the revoke',
    revoked.refused, `update_record said "${revoked.text.slice(0, 200)}"`);
  const stored = sql(`SELECT display_name FROM public.mcp_client_profile WHERE id = ${profileId}`);
  check('Permission cache: the refused write changed nothing',
    stored === 'Permission cache profile', `display_name is "${stored}"`);
  check('Permission cache: the holder\'s session fetched its schema again once',
    schemaRequests.get(holderToken) - holderBefore === 1,
    `schema_entities requests: ${schemaRequests.get(holderToken) - holderBefore}`);
  const afterRevoke = await profilePermissions(holder.client);
  check('Permission cache: the holder\'s entity listing drops edit after the revoke',
    !canEdit(afterRevoke), `permissions were "${afterRevoke}"`);

  await profilePermissions(other.client);
  check('Permission cache: the other user\'s session fetched no schema after the revoke',
    schemaRequests.get(otherToken) === otherBefore,
    `schema_entities requests: ${schemaRequests.get(otherToken) - otherBefore}`);

  grantUpdate();

  const granted = await rename(holder.client, profileId, 'Renamed after grant');
  check('Permission cache: the write succeeds after the grant is given back',
    !granted.refused && /Renamed after grant|updated/i.test(granted.text),
    `update_record said "${granted.text.slice(0, 200)}"`);
  const renamed = sql(`SELECT display_name FROM public.mcp_client_profile WHERE id = ${profileId}`);
  check('Permission cache: the granted write is stored',
    renamed === 'Renamed after grant', `display_name is "${renamed}"`);

  await profilePermissions(other.client);
  check('Permission cache: the other user\'s session fetched no schema after the grant',
    schemaRequests.get(otherToken) === otherBefore,
    `schema_entities requests: ${schemaRequests.get(otherToken) - otherBefore}`);
} catch (err) {
  console.log(`FAIL:Permission cache sessions|${err instanceof Error ? err.message : String(err)}`);
} finally {
  try { grantUpdate(); } catch { /* best effort */ }
  try { sql(`DELETE FROM public.mcp_client_profile WHERE user_id = '${holderId}'`); } catch { /* best effort */ }
  for (const { client, server } of sessions) {
    await client.close();
    await server.close();
  }
  globalThis.fetch = realFetch;
}
