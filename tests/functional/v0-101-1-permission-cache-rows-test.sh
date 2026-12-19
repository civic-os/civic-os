#!/bin/bash
# =============================================================================
# Functional Test: v0-101-1 permission cache rows (SQL)
# =============================================================================
# Covers v0-101-1-permission-cache-rows in one rolled-back transaction, so it runs on a bare migrated
# database (CI) as well as on an example stack:
#   - D1/D2: a grant or revoke on permission_roles (direct, in bulk, and through set_role_permission() as
#     an admin over the API path) moves the roles row of schema_cache_versions for holders of the changed
#     role only;
#   - D3: moving a grant between roles moves both, updating a permission moves its holders, deleting a
#     permission (its grants first) moves its holders, and TRUNCATE moves every role;
#   - D4: the entities row follows metadata.entities only;
#   - D5: the row follows the effective roles: anonymous, an impersonating admin (the impersonated roles,
#     not admin) and a derived role;
#   - D6: a touch queues no river job and leaves role_key and is_derived as they were;
#   - equal role lists give equal rows, in any order.
#
# Every statement of one transaction shares now(), so a second touch of a role would not move its version:
# pg_temp.rewind() sets every role's updated_at to a fixed past time (triggers off) before each scenario.
#
# Usage:
#   ./tests/functional/v0-101-1-permission-cache-rows-test.sh
#
# Environment overrides (the psql user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'

echo -e "${BOLD}v0-101-1 permission cache rows (rolled back)${NC}"

OUT=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null 2>&1 <<'SQL'
BEGIN;
SET LOCAL client_min_messages = notice;
SELECT set_config('request.jwt.claims', '{}', true);
SELECT set_config('request.headers', '{}', true);
SELECT set_config('civic_os.derived_roles', '', true);

-- The roles row for a signed-in caller whose token carries p_roles (no derived roles, no impersonation).
CREATE FUNCTION pg_temp.row_for(p_roles text[], p_derived text DEFAULT '', p_impersonate text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  v text;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', 'e0000000-0000-4000-8000-00000000000a',
    'realm_access', json_build_object('roles', to_json(p_roles)))::text, true);
  PERFORM set_config('request.headers',
    CASE WHEN p_impersonate IS NULL THEN '{}' ELSE json_build_object('x-impersonate-roles', p_impersonate)::text END, true);
  PERFORM set_config('civic_os.derived_roles', p_derived, true);
  SELECT version INTO v FROM public.schema_cache_versions WHERE cache_name = 'roles';
  PERFORM set_config('request.jwt.claims', '{}', true);
  PERFORM set_config('request.headers', '{}', true);
  PERFORM set_config('civic_os.derived_roles', '', true);
  RETURN v;
END $$;

CREATE FUNCTION pg_temp.anon_row() RETURNS text LANGUAGE sql AS $$
  SELECT version FROM public.schema_cache_versions WHERE cache_name = 'roles';
$$;

CREATE FUNCTION pg_temp.entities_row() RETURNS text LANGUAGE sql AS $$
  SELECT version FROM public.schema_cache_versions WHERE cache_name = 'entities';
$$;

-- Every role back to one past version, with triggers off, so the next touch is visible.
CREATE FUNCTION pg_temp.rewind() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('session_replication_role', 'replica', true);
  UPDATE metadata.roles SET updated_at = '2001-01-01 00:00:00+00';
  PERFORM set_config('session_replication_role', 'origin', true);
END $$;

-- Rows before an action, by caller label.
CREATE TEMP TABLE pcr_before (caller text PRIMARY KEY, version text);
CREATE FUNCTION pg_temp.snapshot() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  DELETE FROM pcr_before;
  INSERT INTO pcr_before VALUES
    ('user', pg_temp.row_for(ARRAY['user'])),
    ('editor', pg_temp.row_for(ARRAY['user', 'editor'])),
    ('staff', pg_temp.row_for(ARRAY['user', 'pcr_staff'])),
    ('anonymous', pg_temp.anon_row()),
    ('impersonating_editor', pg_temp.row_for(ARRAY['user', 'admin'], '', 'editor')),
    ('derived', pg_temp.row_for(ARRAY['user'], 'pcr_derived')),
    ('entities', pg_temp.entities_row());
END $$;

CREATE FUNCTION pg_temp.now_row(p_caller text) RETURNS text LANGUAGE sql AS $$
  SELECT CASE p_caller
    WHEN 'user' THEN pg_temp.row_for(ARRAY['user'])
    WHEN 'editor' THEN pg_temp.row_for(ARRAY['user', 'editor'])
    WHEN 'staff' THEN pg_temp.row_for(ARRAY['user', 'pcr_staff'])
    WHEN 'anonymous' THEN pg_temp.anon_row()
    WHEN 'impersonating_editor' THEN pg_temp.row_for(ARRAY['user', 'admin'], '', 'editor')
    WHEN 'derived' THEN pg_temp.row_for(ARRAY['user'], 'pcr_derived')
    WHEN 'entities' THEN pg_temp.entities_row()
  END;
$$;

-- Asserts that exactly the callers in p_moved see a new row.
CREATE FUNCTION pg_temp.expect_moved(p_what text, p_moved text[]) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT caller, version FROM pcr_before LOOP
    IF r.caller = ANY(p_moved) THEN
      ASSERT pg_temp.now_row(r.caller) <> r.version, format('%s: the row of %s must move', p_what, r.caller);
    ELSE
      ASSERT pg_temp.now_row(r.caller) = r.version, format('%s: the row of %s must stay', p_what, r.caller);
    END IF;
  END LOOP;
END $$;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA pg_temp TO PUBLIC;
GRANT ALL ON pcr_before TO PUBLIC;

-- Throwaway table with its permissions, and a derived role on a throwaway profile extension.
CREATE TABLE public.pcr_thing (id BIGSERIAL PRIMARY KEY, display_name TEXT);
INSERT INTO metadata.permissions (table_name, permission) VALUES
  ('pcr_thing', 'read'), ('pcr_thing', 'create'), ('pcr_thing', 'update'), ('pcr_thing', 'delete')
ON CONFLICT DO NOTHING;
DELETE FROM metadata.permission_roles
WHERE permission_id IN (SELECT id FROM metadata.permissions WHERE table_name = 'pcr_thing');

CREATE TABLE public.pcr_ext (
  id BIGSERIAL PRIMARY KEY,
  user_id UUID NOT NULL UNIQUE REFERENCES metadata.civic_os_users(id),
  display_name TEXT);
INSERT INTO metadata.entities (table_name, display_name) VALUES ('pcr_ext', 'PCR extension');
INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column) VALUES ('pcr_ext', 'user_id');
SELECT public.add_profile_extension_role('pcr_ext', 'pcr_derived');
-- A stored role of its own (a bare database has only anonymous, user, editor and admin).
INSERT INTO metadata.roles (role_key, display_name) VALUES ('pcr_staff', 'PCR staff');

CREATE TEMP TABLE pcr_ids AS
SELECT (SELECT id FROM metadata.roles WHERE role_key = 'user') AS r_user,
       (SELECT id FROM metadata.roles WHERE role_key = 'editor') AS r_editor,
       (SELECT id FROM metadata.roles WHERE role_key = 'pcr_staff') AS r_staff,
       (SELECT id FROM metadata.roles WHERE role_key = 'admin') AS r_admin,
       (SELECT id FROM metadata.roles WHERE role_key = 'anonymous') AS r_anon,
       (SELECT id FROM metadata.roles WHERE role_key = 'pcr_derived') AS r_derived,
       (SELECT id FROM metadata.permissions WHERE table_name = 'pcr_thing' AND permission = 'read') AS p_read,
       (SELECT id FROM metadata.permissions WHERE table_name = 'pcr_thing' AND permission = 'create') AS p_create,
       (SELECT id FROM metadata.permissions WHERE table_name = 'pcr_thing' AND permission = 'update') AS p_update,
       (SELECT id FROM metadata.permissions WHERE table_name = 'pcr_thing' AND permission = 'delete') AS p_delete;
GRANT ALL ON pcr_ids TO PUBLIC;

CREATE TEMP TABLE pcr_roles_before AS SELECT id, role_key, is_derived FROM metadata.roles;
CREATE TEMP TABLE pcr_jobs_before AS SELECT count(*) AS n FROM metadata.river_job;

-- ---------------------------------------------------------------------------
-- Shape: equal role lists give equal rows; different lists differ
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.row_for(ARRAY['user', 'editor']) = pg_temp.row_for(ARRAY['editor', 'user']),
    'role order does not matter';
  ASSERT pg_temp.row_for(ARRAY['user', 'editor', 'editor']) = pg_temp.row_for(ARRAY['user', 'editor']),
    'a repeated role does not matter';
  ASSERT pg_temp.row_for(ARRAY['user', 'editor']) <> pg_temp.row_for(ARRAY['user']), 'different roles differ';
  ASSERT pg_temp.row_for(ARRAY['user'], 'pcr_derived') <> pg_temp.row_for(ARRAY['user']),
    'a derived role is part of the row';
  ASSERT pg_temp.row_for(ARRAY['user', 'admin'], '', 'editor') = pg_temp.row_for(ARRAY['editor']),
    'an impersonating admin gets the row of the impersonated roles';
  ASSERT pg_temp.anon_row() = pg_temp.row_for(ARRAY['anonymous']), 'no claims: the anonymous role';
  ASSERT pg_temp.row_for(ARRAY['user', 'pcr_unknown']) <> pg_temp.row_for(ARRAY['user']),
    'a token role with no metadata.roles row still counts';
END $$;

-- ---------------------------------------------------------------------------
-- D2 / D1: grant and revoke, direct
-- ---------------------------------------------------------------------------
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
INSERT INTO metadata.permission_roles (permission_id, role_id) SELECT p_create, r_editor FROM pcr_ids;
SELECT pg_temp.expect_moved('grant create to editor', ARRAY['editor', 'impersonating_editor']);

SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
DELETE FROM metadata.permission_roles WHERE (permission_id, role_id) = (SELECT p_create, r_editor FROM pcr_ids);
SELECT pg_temp.expect_moved('revoke create from editor', ARRAY['editor', 'impersonating_editor']);

-- A statement that changes nothing touches nothing.
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
DELETE FROM metadata.permission_roles WHERE (permission_id, role_id) = (SELECT p_create, r_editor FROM pcr_ids);
SELECT pg_temp.expect_moved('revoke of a grant that is not there', ARRAY[]::text[]);

-- One statement, two roles.
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
INSERT INTO metadata.permission_roles (permission_id, role_id)
SELECT p_read, r_editor FROM pcr_ids UNION ALL SELECT p_read, r_staff FROM pcr_ids;
SELECT pg_temp.expect_moved('bulk grant of read to editor and pcr_staff', ARRAY['editor', 'staff', 'impersonating_editor']);

-- ---------------------------------------------------------------------------
-- D1 through the API path: set_role_permission() as an admin (authenticator, then authenticated)
-- ---------------------------------------------------------------------------
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT set_config('request.jwt.claims', json_build_object('sub', 'e0000000-0000-4000-8000-0000000000ad',
  'realm_access', json_build_object('roles', json_build_array('user', 'admin')))::text, true);
SET LOCAL ROLE authenticated;
SELECT public.set_role_permission((SELECT r_editor FROM pcr_ids), 'pcr_thing', 'read', false);
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{}', true);
DO $$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.permission_roles
                     WHERE (permission_id, role_id) = (SELECT p_read, r_editor FROM pcr_ids)),
    'set_role_permission() revoked read from editor';
END $$;
SELECT pg_temp.expect_moved('set_role_permission() revoke as admin', ARRAY['editor', 'impersonating_editor']);

-- ---------------------------------------------------------------------------
-- D3: a grant moved between roles, a permission changed, a permission deleted, truncate
-- ---------------------------------------------------------------------------
INSERT INTO metadata.permission_roles (permission_id, role_id) SELECT p_update, r_editor FROM pcr_ids;
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
UPDATE metadata.permission_roles SET role_id = (SELECT r_staff FROM pcr_ids)
WHERE (permission_id, role_id) = (SELECT p_update, r_editor FROM pcr_ids);
SELECT pg_temp.expect_moved('update grant from editor to pcr_staff', ARRAY['editor', 'staff', 'impersonating_editor']);

-- pcr_staff holds read and update on pcr_thing; editor holds none.
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
UPDATE metadata.permissions SET table_name = 'pcr_thing_renamed' WHERE id = (SELECT p_update FROM pcr_ids);
SELECT pg_temp.expect_moved('update of a permission pcr_staff holds', ARRAY['staff']);

SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
UPDATE metadata.permissions SET table_name = 'pcr_thing_renamed' WHERE id = (SELECT p_delete FROM pcr_ids);
SELECT pg_temp.expect_moved('update of a permission no one holds', ARRAY[]::text[]);

SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
DELETE FROM metadata.permission_roles WHERE permission_id = (SELECT p_update FROM pcr_ids);
DELETE FROM metadata.permissions WHERE id = (SELECT p_update FROM pcr_ids);
SELECT pg_temp.expect_moved('delete of a permission and its grants', ARRAY['staff']);

SELECT pg_temp.rewind();
SAVEPOINT before_truncate;
TRUNCATE metadata.permission_roles;
DO $$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.roles WHERE updated_at <> now()), 'TRUNCATE touches every role';
END $$;
ROLLBACK TO SAVEPOINT before_truncate;

-- ---------------------------------------------------------------------------
-- D5: anonymous and derived roles
-- ---------------------------------------------------------------------------
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
INSERT INTO metadata.permission_roles (permission_id, role_id) SELECT p_read, r_anon FROM pcr_ids;
SELECT pg_temp.expect_moved('grant read to anonymous', ARRAY['anonymous']);

SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
INSERT INTO metadata.permission_roles (permission_id, role_id) SELECT p_read, r_derived FROM pcr_ids;
SELECT pg_temp.expect_moved('grant read to a derived role', ARRAY['derived']);

SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
DELETE FROM metadata.permission_roles WHERE (permission_id, role_id) = (SELECT p_read, r_derived FROM pcr_ids);
SELECT pg_temp.expect_moved('revoke read from a derived role', ARRAY['derived']);

-- An impersonating admin follows the impersonated role, not admin.
SELECT pg_temp.rewind(); SELECT pg_temp.snapshot();
INSERT INTO metadata.permission_roles (permission_id, role_id) SELECT p_create, r_admin FROM pcr_ids;
SELECT pg_temp.expect_moved('grant create to admin', ARRAY[]::text[]);

-- ---------------------------------------------------------------------------
-- D4: the entities row follows metadata.entities, nothing else
-- ---------------------------------------------------------------------------
-- Earlier rows of this transaction share now(): move them back first, triggers off.
SET LOCAL session_replication_role = replica;
UPDATE metadata.entities SET updated_at = '2001-01-01 00:00:00+00';
SET LOCAL session_replication_role = origin;
SELECT pg_temp.snapshot();
INSERT INTO metadata.entities (table_name, display_name) VALUES ('pcr_thing', 'PCR thing');
SELECT pg_temp.expect_moved('new metadata.entities row', ARRAY['entities']);

-- ---------------------------------------------------------------------------
-- D6: no river job, role keys and derived flags unchanged
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT (SELECT count(*) FROM metadata.river_job) = (SELECT n FROM pcr_jobs_before),
    'touching roles queues no river job';
  ASSERT NOT EXISTS (SELECT 1 FROM pcr_roles_before b JOIN metadata.roles r USING (id)
                     WHERE r.role_key IS DISTINCT FROM b.role_key OR r.is_derived IS DISTINCT FROM b.is_derived),
    'touching roles leaves role_key and is_derived';
END $$;

ROLLBACK;
SQL
)
RC=$?

if [ $RC -eq 0 ]; then
  echo -e "${GREEN}PASS${NC}: permission cache rows"
  exit 0
fi
echo -e "${RED}FAIL${NC}: permission cache rows"
echo "$OUT"
exit 1
