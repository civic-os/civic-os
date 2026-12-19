#!/bin/bash
# =============================================================================
# Functional Test: v0-101-0 derived roles (SQL)
# =============================================================================
# Covers v0-101-0-derived-roles on a throwaway profile extension, in one rolled-back transaction, so it runs
# on a bare migrated database (CI) as well as on an example stack:
#   - add_profile_extension_role(): 42501 for a non-admin session, 42P01 for a table that is not an extension,
#     22023 for a bad key, a half-given status pair, a stored role's key, a column that is not a Status column
#     and a missing status key; calling it again reuses the role and renames it;
#   - a derived role never reaches Keycloak (no sync_keycloak_role job), cannot be assigned (user_roles),
#     delegated (role_can_manage) or turned into a stored role, and a built-in role cannot become derived;
#   - get_roles() marks derived roles, get_manageable_roles() leaves them out;
#   - check_jwt() computes the roles per request: a linked record gives the presence rule, a record in a
#     listed status gives the status rule, a status move takes it away, an off entity gives nothing;
#   - get_user_roles() appends them; an impersonating admin gets none, and get_real_user_roles() never has them;
#   - the roles row of schema_cache_versions follows the caller's roles (v0.101.1: a hash of each role and its
#     version; equal role lists give equal rows) and moves with a status change;
#   - _derived_role_keys() refuses another user's roles to a non-admin (42501);
#   - landing: at equal priority a stored role other than user beats a derived role, which beats user.
#
# Usage:
#   ./tests/functional/v0-101-0-derived-roles-test.sh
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

echo -e "${BOLD}v0-101-0 derived roles (rolled back)${NC}"

OUT=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null 2>&1 <<'SQL'
BEGIN;
SET LOCAL client_min_messages = notice;
SELECT set_config('request.jwt.claims', '{}', true);
SELECT set_config('request.headers', '{}', true);

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;

-- Claims for a user: p_roles are the realm roles of the token.
CREATE FUNCTION pg_temp.as_claims(p_sub uuid, p_roles text[]) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', p_sub,
    'realm_access', json_build_object('roles', to_json(p_roles)))::text, true)::void;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text), pg_temp.as_claims(uuid, text[]) TO PUBLIC;

-- Throwaway extension dr_ext: one record per user, a Status column and a plain text column.
INSERT INTO metadata.status_types (entity_type, display_name) VALUES ('dr_ext', 'DR test');
INSERT INTO metadata.statuses (entity_type, display_name, status_key, is_initial) VALUES
  ('dr_ext', 'Pending', 'pending', true), ('dr_ext', 'Active', 'active', false), ('dr_ext', 'Closed', 'closed', false);
CREATE TABLE public.dr_ext (
  id BIGSERIAL PRIMARY KEY,
  user_id UUID NOT NULL UNIQUE REFERENCES metadata.civic_os_users(id),
  status_id INT NOT NULL REFERENCES metadata.statuses(id),
  note TEXT,
  display_name TEXT);
CREATE INDEX ON public.dr_ext (status_id);
INSERT INTO metadata.properties (table_name, column_name, status_entity_type) VALUES ('dr_ext', 'status_id', 'dr_ext');
INSERT INTO metadata.entities (table_name, display_name) VALUES ('dr_ext', 'DR extension');
INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column) VALUES ('dr_ext', 'user_id');
CREATE TABLE public.dr_plain (id BIGSERIAL PRIMARY KEY, display_name TEXT);

INSERT INTO metadata.civic_os_users (id, display_name) VALUES
  ('d0000000-0000-4000-8000-00000000000a', 'DR Alice'),
  ('d0000000-0000-4000-8000-00000000000b', 'DR Bob');

-- ---------------------------------------------------------------------------
-- 1. add_profile_extension_role(): refusals
-- ---------------------------------------------------------------------------
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT pg_temp.as_claims('d0000000-0000-4000-8000-00000000000a', ARRAY['user']);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_ext', 'dr_any')$q$, '42501'),
    'a non-admin session cannot add a derived role';
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{}', true);

DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_plain', 'dr_any')$q$, '42P01'),
    'a table that is not an extension: 42P01';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_ext', 'DR-Any')$q$, '22023'),
    'a key outside [a-z0-9_]: 22023';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_ext', 'dr_any', NULL, 'status_id')$q$, '22023'),
    'a status column without keys: 22023';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_ext', 'dr_any', NULL, NULL, ARRAY['active'])$q$, '22023'),
    'status keys without a column: 22023';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_ext', 'editor')$q$, '22023'),
    'a stored role''s key: 22023';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_ext', 'dr_any', NULL, 'note', ARRAY['active'])$q$, '22023'),
    'a column that is not a Status column: 22023';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.add_profile_extension_role('dr_ext', 'dr_any', NULL, 'status_id', ARRAY['active', 'nope'])$q$, '22023'),
    'a status key the type does not have: 22023';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.roles WHERE role_key = 'dr_any'), 'refused calls leave no role behind';
END $$;

-- ---------------------------------------------------------------------------
-- 2. Rules, and what a derived role may never be
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_jobs BIGINT;
  v_id SMALLINT;
  v_again SMALLINT;
BEGIN
  SELECT count(*) INTO v_jobs FROM metadata.river_job WHERE kind = 'sync_keycloak_role';

  v_id := public.add_profile_extension_role('dr_ext', 'dr_client', 'Client', 'status_id', ARRAY['active']);
  PERFORM public.add_profile_extension_role('dr_ext', 'dr_linked', 'Linked');
  ASSERT (SELECT is_derived FROM metadata.roles WHERE id = v_id), 'the role is derived';
  ASSERT (SELECT count(*) FROM metadata.river_job WHERE kind = 'sync_keycloak_role') = v_jobs,
    'no Keycloak sync job for a derived role';

  v_again := public.add_profile_extension_role('dr_ext', 'dr_client', 'Active client', 'status_id', ARRAY['active']);
  ASSERT v_again = v_id, 'calling again reuses the role';
  ASSERT (SELECT display_name FROM metadata.roles WHERE id = v_id) = 'Active client', 'calling again renames it';
  ASSERT (SELECT count(*) FROM metadata.profile_extension_roles WHERE role_id = v_id) = 1, 'one rule per role';

  ASSERT pg_temp.expect_sqlstate(format('INSERT INTO metadata.user_roles (user_id, role_id) VALUES (%L, %s)',
           'd0000000-0000-4000-8000-00000000000b', v_id), '22023'),
    'a derived role cannot be assigned';
  ASSERT pg_temp.expect_sqlstate(format(
           'INSERT INTO metadata.role_can_manage (manager_role_id, managed_role_id) SELECT id, %s FROM metadata.roles WHERE role_key = %L',
           v_id, 'admin'), '22023'),
    'a derived role cannot be delegated';
  ASSERT pg_temp.expect_sqlstate(format('UPDATE metadata.roles SET is_derived = false WHERE id = %s', v_id), '22023'),
    'a derived role cannot become stored';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.roles SET is_derived = true WHERE role_key = 'editor'$q$, '22023'),
    'a built-in role cannot become derived';

  PERFORM pg_temp.as_claims('d0000000-0000-4000-8000-00000000000a', ARRAY['user', 'admin']);
  ASSERT (SELECT is_derived FROM public.get_roles() WHERE id = v_id), 'get_roles() marks the derived role';
  ASSERT NOT (SELECT is_derived FROM public.get_roles() WHERE role_key = 'editor'), 'get_roles() marks stored roles';
  ASSERT NOT EXISTS (SELECT 1 FROM public.get_manageable_roles() WHERE role_id = v_id),
    'get_manageable_roles() leaves derived roles out';
  PERFORM set_config('request.jwt.claims', '{}', true);
END $$;

-- Alice has an active record, Bob a pending one.
INSERT INTO public.dr_ext (user_id, status_id, display_name)
SELECT 'd0000000-0000-4000-8000-00000000000a', id, 'Alice' FROM metadata.statuses WHERE entity_type = 'dr_ext' AND status_key = 'active';
INSERT INTO public.dr_ext (user_id, status_id, display_name)
SELECT 'd0000000-0000-4000-8000-00000000000b', id, 'Bob' FROM metadata.statuses WHERE entity_type = 'dr_ext' AND status_key = 'pending';

-- ---------------------------------------------------------------------------
-- 3. Per request, as PostgREST runs it (authenticator as web_anon, then check_jwt())
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE dr_seen (label TEXT PRIMARY KEY, roles TEXT[], real_roles TEXT[], version TEXT);
GRANT ALL ON dr_seen TO PUBLIC;

CREATE FUNCTION pg_temp.request(p_label text, p_sub uuid, p_roles text[], p_impersonate text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_claims(p_sub, p_roles);
  PERFORM set_config('request.headers',
    CASE WHEN p_impersonate IS NULL THEN '{}' ELSE json_build_object('x-impersonate-roles', p_impersonate)::text END, true);
  EXECUTE 'SET LOCAL ROLE web_anon';  -- PostgREST runs the pre-request as the anonymous role
  PERFORM metadata.check_jwt();
  INSERT INTO dr_seen VALUES (p_label, metadata.get_user_roles(), metadata.get_real_user_roles(),
    (SELECT version FROM public.schema_cache_versions WHERE cache_name = 'roles'));
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.request(text, uuid, text[], text) TO PUBLIC;

SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT pg_temp.request('alice', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user']);
RESET ROLE;
SELECT pg_temp.request('bob', 'd0000000-0000-4000-8000-00000000000b', ARRAY['user']);
RESET ROLE;
SELECT pg_temp.request('alice_admin', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user', 'admin']);
RESET ROLE;
SELECT pg_temp.request('alice_impersonating', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user', 'admin'], 'user');
RESET ROLE;
DO $$
BEGIN
  PERFORM pg_temp.as_claims('d0000000-0000-4000-8000-00000000000a', ARRAY['user']);
  PERFORM set_config('request.headers', '{}', true);
  EXECUTE 'SET LOCAL ROLE web_anon';  -- PostgREST runs the pre-request as the anonymous role
  PERFORM metadata.check_jwt();
  ASSERT pg_temp.expect_sqlstate($q$SELECT metadata._derived_role_keys('d0000000-0000-4000-8000-00000000000b')$q$, '42501'),
    'a user cannot read another user''s derived roles';
  ASSERT metadata._derived_role_keys('d0000000-0000-4000-8000-00000000000a') = ARRAY['dr_client', 'dr_linked'],
    'a user reads their own';
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;

-- The record of Alice closes; the entity is then turned off.
UPDATE public.dr_ext SET status_id = (SELECT id FROM metadata.statuses WHERE entity_type = 'dr_ext' AND status_key = 'closed')
WHERE user_id = 'd0000000-0000-4000-8000-00000000000a';
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT pg_temp.request('alice_closed', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user']);
RESET ROLE;
RESET SESSION AUTHORIZATION;

UPDATE metadata.entities SET is_enabled = false WHERE table_name = 'dr_ext';
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT pg_temp.request('alice_off', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user']);
RESET ROLE;
RESET SESSION AUTHORIZATION;
UPDATE metadata.entities SET is_enabled = true WHERE table_name = 'dr_ext';

-- Alice is active again, then the status column is renamed: that rule gives no role, and the
-- request still succeeds (check_jwt() runs on every request).
UPDATE public.dr_ext SET status_id = (SELECT id FROM metadata.statuses WHERE entity_type = 'dr_ext' AND status_key = 'active')
WHERE user_id = 'd0000000-0000-4000-8000-00000000000a';
ALTER TABLE public.dr_ext RENAME COLUMN status_id TO status_ref;
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT pg_temp.request('alice_renamed', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user']);
RESET ROLE;
RESET SESSION AUTHORIZATION;
ALTER TABLE public.dr_ext RENAME COLUMN status_ref TO status_id;

DO $$
DECLARE
  r RECORD;
BEGIN
  SELECT * INTO r FROM dr_seen WHERE label = 'alice';
  ASSERT r.roles = ARRAY['user', 'dr_client', 'dr_linked'], format('alice: token roles then derived, got %s', r.roles);
  ASSERT r.real_roles = ARRAY['user'], 'alice: get_real_user_roles() has no derived roles';
  ASSERT r.version <> (SELECT version FROM dr_seen WHERE label = 'bob'), 'alice: the roles row follows the derived roles';

  SELECT * INTO r FROM dr_seen WHERE label = 'bob';
  ASSERT r.roles = ARRAY['user', 'dr_linked'], format('bob: a pending record gives only the presence rule, got %s', r.roles);
  ASSERT r.version = (SELECT version FROM dr_seen WHERE label = 'alice_closed'), 'bob: same roles, same roles row';

  SELECT * INTO r FROM dr_seen WHERE label = 'alice_admin';
  ASSERT r.roles = ARRAY['user', 'admin', 'dr_client', 'dr_linked'], format('admin: derived roles appended, got %s', r.roles);

  SELECT * INTO r FROM dr_seen WHERE label = 'alice_impersonating';
  ASSERT r.roles = ARRAY['user'], format('impersonating: only the impersonated roles, got %s', r.roles);
  ASSERT r.version = (SELECT version FROM dr_seen WHERE label = 'alice_off'), 'impersonating: the roles row of a plain user';

  SELECT * INTO r FROM dr_seen WHERE label = 'alice_closed';
  ASSERT r.roles = ARRAY['user', 'dr_linked'], format('closed: the status rule is gone, got %s', r.roles);
  ASSERT r.version <> (SELECT version FROM dr_seen WHERE label = 'alice'),
    'closed: the roles row moved';

  SELECT * INTO r FROM dr_seen WHERE label = 'alice_off';
  ASSERT r.roles = ARRAY['user'], format('off entity: no derived roles, got %s', r.roles);

  SELECT * INTO r FROM dr_seen WHERE label = 'alice_renamed';
  ASSERT r.roles = ARRAY['user', 'dr_linked'], format('renamed status column: that rule is skipped, got %s', r.roles);
END $$;

-- Outside a request (no check_jwt()), nothing is derived.
DO $$
BEGIN
  PERFORM set_config('civic_os.derived_roles', '', true);
  PERFORM pg_temp.as_claims('d0000000-0000-4000-8000-00000000000b', ARRAY['user']);
  ASSERT metadata.get_user_roles() = ARRAY['user'], 'no derived roles without check_jwt()';
  ASSERT (SELECT version FROM public.schema_cache_versions WHERE cache_name = 'roles') = (SELECT version FROM dr_seen WHERE label = 'alice_off'),
    'roles row without check_jwt()';
  PERFORM set_config('request.jwt.claims', '{}', true);
END $$;

-- ---------------------------------------------------------------------------
-- 4. Landing: tier 2 tie-break at equal priority
-- ---------------------------------------------------------------------------
-- Three public dashboards, each the default of one role at one priority, above the defaults of any example.
UPDATE public.dr_ext SET status_id = (SELECT id FROM metadata.statuses WHERE entity_type = 'dr_ext' AND status_key = 'active')
WHERE user_id = 'd0000000-0000-4000-8000-00000000000a';
INSERT INTO metadata.dashboards (display_name, is_public) VALUES ('DR user', true), ('DR derived', true), ('DR editor', true);
INSERT INTO metadata.dashboard_roles (dashboard_id, role_id, mode, priority)
SELECT d.id, r.id, 'default', 10000
FROM metadata.dashboards d
JOIN metadata.roles r ON r.role_key = CASE d.display_name WHEN 'DR user' THEN 'user'
                                                          WHEN 'DR derived' THEN 'dr_client'
                                                          ELSE 'editor' END
WHERE d.display_name IN ('DR user', 'DR derived', 'DR editor');

CREATE TEMP TABLE dr_landing (label TEXT PRIMARY KEY, dashboard TEXT);
GRANT ALL ON dr_landing TO PUBLIC;
CREATE FUNCTION pg_temp.landing(p_label text, p_sub uuid, p_roles text[]) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.as_claims(p_sub, p_roles);
  PERFORM set_config('request.headers', '{}', true);
  EXECUTE 'SET LOCAL ROLE web_anon';  -- PostgREST runs the pre-request as the anonymous role
  PERFORM metadata.check_jwt();
  INSERT INTO dr_landing VALUES (p_label, (SELECT display_name FROM public.get_dashboards() WHERE id = public.get_user_default_dashboard()));
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.landing(text, uuid, text[]) TO PUBLIC;

SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT pg_temp.landing('client', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user']);
RESET ROLE;
SELECT pg_temp.landing('client_editor', 'd0000000-0000-4000-8000-00000000000a', ARRAY['user', 'editor']);
RESET ROLE;
SELECT pg_temp.landing('pending', 'd0000000-0000-4000-8000-00000000000b', ARRAY['user']);
RESET ROLE;
RESET SESSION AUTHORIZATION;

DO $$
BEGIN
  ASSERT (SELECT dashboard FROM dr_landing WHERE label = 'client') = 'DR derived',
    format('a derived role beats user, got %s', (SELECT dashboard FROM dr_landing WHERE label = 'client'));
  ASSERT (SELECT dashboard FROM dr_landing WHERE label = 'client_editor') = 'DR editor',
    format('a stored role beats a derived role, got %s', (SELECT dashboard FROM dr_landing WHERE label = 'client_editor'));
  ASSERT (SELECT dashboard FROM dr_landing WHERE label = 'pending') = 'DR user',
    format('without the derived role, user, got %s', (SELECT dashboard FROM dr_landing WHERE label = 'pending'));
END $$;

-- ---------------------------------------------------------------------------
-- 5. Removing the extension removes its rules
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  DELETE FROM metadata.user_profile_extensions WHERE table_name = 'dr_ext';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.profile_extension_roles per
                     JOIN metadata.roles r ON r.id = per.role_id WHERE r.role_key LIKE 'dr\_%'),
    'rules go with their extension';
  ASSERT EXISTS (SELECT 1 FROM metadata.roles WHERE role_key = 'dr_client' AND is_derived),
    'the role stays (its dashboards and permissions are the integrator''s)';
  RAISE NOTICE 'ALL ASSERTIONS PASSED';
END $$;

ROLLBACK;
SQL
)
RC=$?

if [ $RC -eq 0 ] && grep -q "ALL ASSERTIONS PASSED" <<<"$OUT"; then
  echo -e "${GREEN}PASS${NC}: derived roles"
  exit 0
fi
echo "$OUT"
echo -e "${RED}FAIL${NC}: derived roles"
exit 1
