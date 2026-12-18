#!/bin/bash
# =============================================================================
# Functional Test: v0-100-0 turning an entity off (SQL)
# =============================================================================
# Covers v0-100-0-entity-enabled on throwaway tables, in one rolled-back transaction, so it runs on a bare
# migrated database (CI) as well as on an example stack:
#   - metadata.entities.is_enabled defaults to true; entity_enabled() follows the flag, an unknown name is
#     enabled, '<entity>:notes' follows its entity and a guided-form step table follows its form's parent;
#   - has_permission(): an off entity grants nothing to users or anonymous callers, admins keep it, and a
#     permission nobody holds stays false for admins too;
#   - schema_entities: an off entity is listed to admins (is_enabled false) and the deployment role, never
#     to users; schema_contract_hash() is the same for a user and an admin and across a toggle;
#   - public.user_profile_extensions: an off extension is hidden from users and never required;
#   - the menu and profile_extensions cache versions move when the flag changes;
#   - set_entity_enabled(): 42501 for a non-admin session, 22004 for NULLs, 42P01 for a missing table or a
#     sequence, 42704 for an unregistered view, 22023 for a registered dimension (also through a direct UPDATE); its warnings
#     (required_reference, no_row_security, ungated_policy, view_not_enforced) and none when turning on;
#   - upsert_entity_metadata() keeps the flag and save_menu_tree() keeps an off entity's node;
#   - grants: the helpers are closed to PUBLIC, set_entity_enabled() is open to authenticated only.
#
# Usage:
#   ./tests/functional/v0-100-0-entity-enabled-test.sh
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

echo -e "${BOLD}v0-100-0 turning an entity off (rolled back)${NC}"

OUT=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null 2>&1 <<'SQL'
BEGIN;
SET LOCAL client_min_messages = notice;
SELECT set_config('request.jwt.claims', '{}', true);

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;

CREATE FUNCTION pg_temp.as_claims(p_sub uuid, p_admin boolean) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', p_sub,
    'realm_access', json_build_object('roles', CASE WHEN p_admin THEN json_build_array('admin') ELSE json_build_array('user') END))::text, true)::void;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text), pg_temp.as_claims(uuid, boolean) TO PUBLIC;

-- Throwaway entities: ee_main (RLS with a has_permission() policy), ee_ref (a NOT NULL foreign key into
-- ee_main), ee_open (no RLS), ee_rls (RLS, one permissive policy without has_permission(), one with, one restrictive without), ee_view, ee_step (a step of a
-- guided form on ee_main), ee_dim (a registered dimension).
CREATE TABLE public.ee_main (id BIGSERIAL PRIMARY KEY, display_name TEXT);
ALTER TABLE public.ee_main ENABLE ROW LEVEL SECURITY;
CREATE POLICY ee_main_read ON public.ee_main FOR SELECT USING (public.has_permission('ee_main', 'read'));
CREATE TABLE public.ee_ref (id BIGSERIAL PRIMARY KEY, main_id BIGINT NOT NULL REFERENCES public.ee_main(id),
                            opt_id BIGINT REFERENCES public.ee_main(id), display_name TEXT);
CREATE INDEX ON public.ee_ref (main_id);
CREATE INDEX ON public.ee_ref (opt_id);
CREATE TABLE public.ee_open (id BIGSERIAL PRIMARY KEY, display_name TEXT);
CREATE TABLE public.ee_rls (id BIGSERIAL PRIMARY KEY, display_name TEXT);
ALTER TABLE public.ee_rls ENABLE ROW LEVEL SECURITY;
CREATE POLICY ee_rls_read ON public.ee_rls FOR SELECT USING (true);
CREATE POLICY ee_rls_insert ON public.ee_rls FOR INSERT WITH CHECK (public.has_permission('ee_rls', 'create'));
CREATE POLICY ee_rls_limit ON public.ee_rls AS RESTRICTIVE FOR UPDATE USING (id > 0);
CREATE VIEW public.ee_view WITH (security_invoker = true) AS SELECT id, display_name FROM public.ee_main;
CREATE TABLE public.ee_step (id BIGSERIAL PRIMARY KEY, main_id BIGINT REFERENCES public.ee_main(id), display_name TEXT);
CREATE INDEX ON public.ee_step (main_id);
CREATE TABLE public.ee_dim (id BIGSERIAL PRIMARY KEY, display_name TEXT NOT NULL, is_active BOOLEAN NOT NULL DEFAULT true);
CREATE SEQUENCE public.ee_seq;
GRANT SELECT ON public.ee_main, public.ee_ref, public.ee_open, public.ee_rls, public.ee_view, public.ee_step TO authenticated, web_anon;

-- Read permissions on ee_main and its notes for user and anonymous (and admin, which never inherits).
INSERT INTO metadata.permissions (table_name, permission)
VALUES ('ee_main', 'read'), ('ee_main:notes', 'read'), ('ee_step', 'read');
INSERT INTO metadata.permission_roles (permission_id, role_id)
SELECT p.id, r.id FROM metadata.permissions p, metadata.roles r
WHERE p.table_name IN ('ee_main', 'ee_main:notes', 'ee_step') AND p.permission = 'read'
  AND r.role_key IN ('user', 'anonymous', 'admin');

INSERT INTO metadata.guided_forms (guided_form_key, parent_table) VALUES ('ee_form', 'ee_main');
INSERT INTO metadata.guided_form_steps (guided_form_key, step_key, display_name, step_table, parent_fk_column, step_order)
VALUES ('ee_form', 'parent', 'Parent', 'ee_main', NULL, 1), ('ee_form', 'step', 'Step', 'ee_step', 'main_id', 2);

-- An extension row on ee_main, dated a day back with triggers off (no install side effects), so the
-- profile_extensions version can be seen to move to the transaction timestamp.
SET LOCAL session_replication_role = replica;
INSERT INTO metadata.user_profile_extensions (table_name, sort_order, is_required, display_name, created_at, updated_at)
VALUES ('ee_main', 99, true, 'EE', now() - interval '1 day', now() - interval '1 day');
SET LOCAL session_replication_role = origin;

-- A dimension on ee_dim (direct row: the registry triggers are not under test here).
INSERT INTO metadata.dimensions (dimension_key, display_name, table_schema, table_name, active_column)
VALUES ('ee_dim', 'EE dimension', 'public', 'ee_dim', 'is_active');

CREATE TEMP TABLE ee_state (k text PRIMARY KEY, v text);
GRANT ALL ON ee_state TO PUBLIC;

-- ---------------------------------------------------------------------------
-- 1. Enabled by default; the deployment role and an admin JWT can turn entities off
-- ---------------------------------------------------------------------------
DO $$
DECLARE v_res jsonb;
BEGIN
  ASSERT metadata.entity_enabled('ee_main') AND metadata.entity_enabled('ee_nothing_here'),
    'no row, or no such table, counts as enabled';
  ASSERT (SELECT column_default = 'true' AND is_nullable = 'NO' FROM information_schema.columns
          WHERE table_schema = 'metadata' AND table_name = 'entities' AND column_name = 'is_enabled'),
    'is_enabled NOT NULL DEFAULT true';
  ASSERT metadata.sees_off_entities(), 'the deployment role (superuser, no JWT) sees off entities';
END $$;

-- The hash and versions before any toggle, as a user and as an admin.
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000e1', false);
INSERT INTO ee_state VALUES ('hash_user_on', metadata.schema_contract_hash());
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000e2', true);
INSERT INTO ee_state VALUES ('hash_admin_on', metadata.schema_contract_hash());
SELECT set_config('request.jwt.claims', '{}', true);
INSERT INTO ee_state SELECT 'v_' || cache_name, version::text FROM public.schema_cache_versions
WHERE cache_name IN ('menu', 'profile_extensions');

-- ---------------------------------------------------------------------------
-- 2. Turning ee_main off (deployment role): result, warnings, flag, versions
-- ---------------------------------------------------------------------------
DO $$
DECLARE v_res jsonb; v_codes text[];
BEGIN
  v_res := public.set_entity_enabled('ee_main', false);
  ASSERT v_res->>'table_name' = 'ee_main' AND (v_res->>'enabled')::boolean = false, 'result names the table and state';
  ASSERT v_res->'warnings' @> '[{"code":"required_reference","table":"ee_ref","column":"main_id"}]'::jsonb,
    format('required_reference for ee_ref.main_id: %s', v_res);
  ASSERT NOT v_res->'warnings' @> '[{"column":"opt_id"}]'::jsonb, 'a nullable reference is not a warning';
  SELECT array_agg(w->>'code') INTO v_codes FROM jsonb_array_elements(v_res->'warnings') w;
  ASSERT NOT v_codes && ARRAY['no_row_security', 'ungated_policy', 'view_not_enforced'],
    format('ee_main is protected by a has_permission() policy: %s', v_res);
  ASSERT (SELECT NOT is_enabled FROM metadata.entities WHERE table_name = 'ee_main'), 'the row was created off';

  ASSERT NOT metadata.entity_enabled('ee_main'), 'ee_main is off';
  ASSERT NOT metadata.entity_enabled('ee_main:notes'), 'its notes follow it';
  ASSERT NOT metadata.entity_enabled('ee_step'), 'its guided-form step table follows it';
  ASSERT metadata.entity_enabled('ee_ref'), 'a referencing entity stays on';

  ASSERT (SELECT version::text FROM public.schema_cache_versions WHERE cache_name = 'menu')
         > (SELECT v FROM ee_state WHERE k = 'v_menu'), 'the menu version moved';
  ASSERT (SELECT version::text FROM public.schema_cache_versions WHERE cache_name = 'profile_extensions')
         > (SELECT v FROM ee_state WHERE k = 'v_profile_extensions'), 'the profile_extensions version moved';
END $$;

-- ---------------------------------------------------------------------------
-- 3. What a user sees and holds
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000e1', false);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT NOT public.has_permission('ee_main', 'read'), 'user: no read on an off entity';
  ASSERT NOT public.has_permission('ee_main:notes', 'read'), 'user: no notes read';
  ASSERT NOT public.has_permission('ee_step', 'read'), 'user: no read on its step table';
  ASSERT NOT EXISTS (SELECT 1 FROM public.schema_entities WHERE table_name IN ('ee_main', 'ee_step')),
    'user: schema_entities leaves out the entity and its step';
  ASSERT EXISTS (SELECT 1 FROM public.schema_entities WHERE table_name = 'ee_ref' AND is_enabled),
    'user: a referencing entity is listed, enabled';
  ASSERT NOT metadata.sees_off_entities(), 'user: does not see off entities';
  ASSERT NOT EXISTS (SELECT 1 FROM public.user_profile_extensions WHERE table_name = 'ee_main'),
    'user: the off extension is hidden';
  ASSERT metadata.schema_contract_hash() = (SELECT v FROM ee_state WHERE k = 'hash_user_on'),
    'user: the hash is unchanged by the toggle';
END $$;
RESET ROLE;

-- Anonymous: no claims, web_anon, connected as authenticator like PostgREST (a postgres session with no
-- JWT is the deployment role and sees off entities).
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT set_config('request.jwt.claims', '{}', true);
SET LOCAL ROLE web_anon;
DO $$
BEGIN
  ASSERT NOT public.has_permission('ee_main', 'read'), 'anonymous: no read on an off entity';
  ASSERT NOT EXISTS (SELECT 1 FROM public.schema_entities WHERE table_name = 'ee_main'), 'anonymous: not listed';
  ASSERT NOT metadata.sees_off_entities(), 'anonymous: does not see off entities';
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;

-- ---------------------------------------------------------------------------
-- 4. What an admin sees and holds
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000e2', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT public.has_permission('ee_main', 'read'), 'admin: keeps read';
  ASSERT public.has_permission('ee_main:notes', 'read'), 'admin: keeps notes read';
  ASSERT NOT public.has_permission('ee_main', 'delete'), 'admin: a permission nobody holds stays false';
  ASSERT (SELECT NOT is_enabled FROM public.schema_entities WHERE table_name = 'ee_main'),
    'admin: listed with is_enabled false';
  ASSERT (SELECT NOT is_enabled FROM public.schema_entities WHERE table_name = 'ee_step'),
    'admin: the step table is listed as off';
  ASSERT (SELECT NOT is_required FROM public.user_profile_extensions WHERE table_name = 'ee_main'),
    'admin: the off extension is listed and not required';
  ASSERT metadata.schema_contract_hash() = (SELECT v FROM ee_state WHERE k = 'hash_admin_on'),
    'admin: the hash is unchanged by the toggle';
  ASSERT metadata.schema_contract_hash() = (SELECT v FROM ee_state WHERE k = 'hash_user_on'),
    'the hash is the same for a user and an admin';
END $$;
RESET ROLE;

-- upsert_entity_metadata() (admin) keeps the flag.
SELECT public.upsert_entity_metadata('ee_main', 'EE Main', 'Throwaway', 5);
DO $$
BEGIN
  ASSERT (SELECT NOT is_enabled AND display_name = 'EE Main' FROM metadata.entities WHERE table_name = 'ee_main'),
    'upsert_entity_metadata keeps is_enabled';
END $$;

-- save_menu_tree() (admin) keeps the node of an off entity.
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, sort_order) VALUES ('ee_main', 'entity', 'ee_main', 9999);
DO $$
DECLARE v_nodes jsonb;
BEGIN
  SELECT jsonb_agg(to_jsonb(m) - 'created_at' - 'updated_at') INTO v_nodes FROM metadata.menu_nodes m;
  PERFORM public.save_menu_tree(v_nodes, NULL);
  ASSERT EXISTS (SELECT 1 FROM metadata.menu_nodes WHERE node_key = 'ee_main'), 'save_menu_tree keeps the node';
END $$;

-- ---------------------------------------------------------------------------
-- 5. Guards and the other warnings
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '{}', true);
DO $$
DECLARE v_res jsonb;
BEGIN
  ASSERT pg_temp.expect_sqlstate('SELECT public.set_entity_enabled(NULL, false)', '22004'), 'NULL table: 22004';
  ASSERT pg_temp.expect_sqlstate('SELECT public.set_entity_enabled(''ee_main'', NULL)', '22004'), 'NULL flag: 22004';
  ASSERT pg_temp.expect_sqlstate('SELECT public.set_entity_enabled(''ee_nothing_here'', false)', '42P01'), 'missing: 42P01';
  ASSERT pg_temp.expect_sqlstate('SELECT public.set_entity_enabled(''ee_seq'', false)', '42P01'), 'a sequence: 42P01';
  ASSERT pg_temp.expect_sqlstate('SELECT public.set_entity_enabled(''ee_dim'', false)', '22023'), 'a dimension: 22023';
  ASSERT pg_temp.expect_sqlstate(
    'INSERT INTO metadata.entities (table_name, is_enabled) VALUES (''ee_dim'', false)', '22023'),
    'a dimension inserted off: 22023';
  INSERT INTO metadata.entities (table_name) VALUES ('ee_dim');
  ASSERT pg_temp.expect_sqlstate('UPDATE metadata.entities SET is_enabled = false WHERE table_name = ''ee_dim''', '22023'),
    'a dimension updated off: 22023';

  v_res := public.set_entity_enabled('ee_open', false);
  ASSERT v_res->'warnings' @> '[{"code":"no_row_security"}]'::jsonb, format('no_row_security: %s', v_res);
  v_res := public.set_entity_enabled('ee_rls', false);
  ASSERT v_res->'warnings' @> '[{"code":"ungated_policy","policy":"ee_rls_read","command":"SELECT"}]'::jsonb,
    format('ungated_policy names the policy and command: %s', v_res);
  ASSERT (SELECT count(*) FROM jsonb_array_elements(v_res->'warnings') w WHERE w->>'code' = 'ungated_policy') = 1,
    format('a has_permission() policy and a restrictive policy are not warned about: %s', v_res);
  ASSERT pg_temp.expect_sqlstate('SELECT public.set_entity_enabled(''ee_view'', true)', '42704'),
    'an unregistered view: 42704';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.entities WHERE table_name = 'ee_view'),
    'a refused unregistered view gets no metadata.entities row';
  INSERT INTO metadata.entities (table_name) VALUES ('ee_view');
  v_res := public.set_entity_enabled('ee_view', false);
  ASSERT v_res->'warnings' @> '[{"code":"view_not_enforced"}]'::jsonb, format('view_not_enforced: %s', v_res);
  ASSERT (SELECT NOT is_enabled FROM metadata.entities WHERE table_name = 'ee_view'), 'a view can be turned off';

  v_res := public.set_entity_enabled('ee_main', true);
  ASSERT v_res->'warnings' = '[]'::jsonb AND metadata.entity_enabled('ee_main') AND metadata.entity_enabled('ee_step'),
    format('turning on: no warnings, entity and step back on: %s', v_res);
END $$;

-- A non-admin session (authenticator, no JWT; postgres with SET ROLE would pass the guard).
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT set_config('request.jwt.claims', '{}', true);
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate('SELECT public.set_entity_enabled(''ee_main'', false)', '42501'), 'no admin: 42501';
END $$;
RESET SESSION AUTHORIZATION;

-- ---------------------------------------------------------------------------
-- 6. Grants
-- ---------------------------------------------------------------------------
DO $$
DECLARE v_fn regprocedure;
BEGIN
  FOREACH v_fn IN ARRAY ARRAY['metadata.entity_enabled(text)', 'metadata.sees_off_entities()',
                              'public.set_entity_enabled(name, boolean)', 'metadata.check_entity_enabled()']::regprocedure[]
  LOOP
    ASSERT NOT EXISTS (SELECT 1 FROM pg_proc p, aclexplode(p.proacl) a WHERE p.oid = v_fn AND a.grantee = 0),
      format('%s is closed to PUBLIC', v_fn);
  END LOOP;
  ASSERT has_function_privilege('authenticated', 'public.set_entity_enabled(name, boolean)', 'EXECUTE')
         AND NOT has_function_privilege('web_anon', 'public.set_entity_enabled(name, boolean)', 'EXECUTE'),
    'set_entity_enabled: authenticated only';
  ASSERT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.set_entity_enabled(name, boolean)'::regprocedure),
    'set_entity_enabled is a definer';
  ASSERT (SELECT 'security_invoker=true' = ANY (reloptions) FROM pg_class WHERE oid = 'public.user_profile_extensions'::regclass),
    'public.user_profile_extensions stays security_invoker';
  RAISE NOTICE 'ALL ASSERTIONS PASSED';
END $$;

ROLLBACK;
SQL
)
RC=$?

if [ $RC -eq 0 ] && grep -q "ALL ASSERTIONS PASSED" <<<"$OUT"; then
  echo -e "${GREEN}PASS${NC}: turning an entity off"
  exit 0
fi
echo "$OUT"
echo -e "${RED}FAIL${NC}: turning an entity off"
exit 1
