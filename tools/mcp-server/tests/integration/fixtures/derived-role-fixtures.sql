-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Test-only profile extension with a derived role (v0.101.0) for the MCP
-- integration tests (throwaway database). The pothole example has no profile
-- extension, so this one creates its own table; it belongs to no example and
-- no migration, and lives only as long as the test stack.
--
-- A linked row in mcp_client_profile gives its user the derived role
-- mcp_client, which alone holds read on mcp_client_profile. The test adds and
-- removes the row mid-session and checks that the MCP server's per-user
-- schema follows (the per-caller roles row of schema_cache_versions).
-- mcp_client also holds update on mcp_client_profile, which
-- mcp-permission-cache-tests.mjs (v0.101.1) revokes and grants again mid-session.
-- Idempotent so ./run-tests.sh can re-run against a running stack.

CREATE TABLE IF NOT EXISTS public.mcp_client_profile (
  id BIGSERIAL PRIMARY KEY,
  display_name TEXT NOT NULL DEFAULT 'MCP client profile',
  user_id UUID NOT NULL UNIQUE REFERENCES metadata.civic_os_users(id) ON DELETE CASCADE
);

GRANT SELECT, UPDATE ON public.mcp_client_profile TO authenticated;

INSERT INTO metadata.entities (table_name, display_name, description, sort_order)
VALUES ('mcp_client_profile', 'MCP Client Profiles', 'Test-only profile extension', 900)
ON CONFLICT (table_name) DO NOTHING;

INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column)
VALUES ('mcp_client_profile', 'user_id')
ON CONFLICT (table_name) DO NOTHING;

INSERT INTO metadata.permissions (table_name, permission)
VALUES ('mcp_client_profile', 'read'), ('mcp_client_profile', 'update')
ON CONFLICT (table_name, permission) DO NOTHING;

-- Runs as postgres with no JWT: the deployment role path of _is_db_admin().
SELECT public.add_profile_extension_role('mcp_client_profile', 'mcp_client', 'MCP Client');

INSERT INTO metadata.permission_roles (permission_id, role_id)
SELECT p.id, r.id
FROM metadata.permissions p, metadata.roles r
WHERE p.table_name = 'mcp_client_profile' AND p.permission IN ('read', 'update') AND r.role_key = 'mcp_client'
ON CONFLICT DO NOTHING;

-- No user starts with a profile row (a re-run starts clean).
DELETE FROM public.mcp_client_profile;

NOTIFY pgrst, 'reload schema';
