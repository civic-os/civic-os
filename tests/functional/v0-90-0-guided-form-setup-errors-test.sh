#!/bin/bash
# =============================================================================
# Functional Test: v0-90-0 the guided form setup functions raise on failure
# =============================================================================
# register_guided_form(), add_guided_form_step(), add_guided_form_step_condition() and
# rebuild_guided_form_triggers() used to catch every error and return {success: false}, and
# grant_guided_form_permissions() returned it for an unknown form; install scripts never read it (#192). This test checks, each case in its own rolled-back transaction:
#
#   D1  a refused add_guided_form_step() stops a psql script run with ON_ERROR_STOP that ignores the
#       result (#192's shape: CREATE POLICY fails after ENABLE ROW LEVEL SECURITY), so the statement
#       after it never runs;
#   D2  a refused call leaves nothing behind: an INTEGER PK registration adds no status column and no
#       guided_forms row; a heading-key conflict adds no status column, step, entity or menu row and
#       leaves RLS off;
#   D3  each failure path raises its SQLSTATE: 42501 non-admin, 42P01 missing table, 22023 bad input,
#       23505 duplicate form, step key, step order or heading key;
#   D4  rebuild_guided_form_triggers() refuses a user JWT and the API role without claims (42501) and
#       runs for an admin JWT and for the deployment role;
#   D5  success results keep their v0.89.1 keys.
#
# Cases report through WARNINGs, so on the old code every case reports its own failure instead of the
# first one stopping the run. DB-admin refusals run as authenticator (SET LOCAL SESSION AUTHORIZATION)
# with request.jwt.claims '{}', since postgres passes metadata._is_db_admin() as a superuser.
#
# Usage:
#   ./tests/functional/v0-90-0-guided-form-setup-errors-test.sh
#
# Environment overrides (the psql user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -euo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"
OUT="$(mktemp)"
trap 'rm -f "$OUT"' EXIT

# -----------------------------------------------------------------------------
# D1: a bare SELECT of a refused step stops the script
# -----------------------------------------------------------------------------
# The step table already carries a gf_child_select policy, so add_guided_form_step()'s CREATE POLICY
# fails after it has enabled RLS. The script never commits: on the old code the call returns
# success = false, the next statement prints the marker, and the step table is left without RLS.
set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -qAt >"$OUT" 2>&1 <<'SQL'
BEGIN;
CREATE TABLE public.gfe_d1_apps (id BIGSERIAL PRIMARY KEY, created_by UUID);
CREATE TABLE public.gfe_d1_details (id BIGSERIAL PRIMARY KEY, app_id BIGINT REFERENCES public.gfe_d1_apps(id));
CREATE POLICY gf_child_select ON public.gfe_d1_details FOR SELECT USING (true);
SELECT public.register_guided_form('gfe_d1', 'gfe_d1_apps') IS NOT NULL;
SELECT public.add_guided_form_step('gfe_d1', 'details', 'Details', 1, 'gfe_d1_details', 'app_id');
SELECT 'D1-MARKER rls=' || relrowsecurity FROM pg_class WHERE oid = 'public.gfe_d1_details'::regclass;
ROLLBACK;
SQL
D1_EXIT=$?
set -e

FAILED=0
if [ "$D1_EXIT" -eq 3 ] && ! grep -q 'D1-MARKER' "$OUT" && grep -q 'gf_child_select' "$OUT"; then
  echo "ok: D1 a refused add_guided_form_step() stops the script (exit 3, CREATE POLICY error)"
else
  echo "FAIL: D1 expected exit 3 and no marker, got exit $D1_EXIT:"
  sed 's/^/    /' "$OUT"
  FAILED=1
fi

# -----------------------------------------------------------------------------
# D2-D5
# -----------------------------------------------------------------------------
set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null >"$OUT" 2>&1 <<'SQL'
-- pg_temp.expect_error(label, sql, sqlstate): runs sql in a subtransaction and reports whether it raised
-- that SQLSTATE. pg_temp.expect(label, condition). Both report through WARNING so every case reports.
CREATE FUNCTION pg_temp.expect_error(p_label text, p_sql text, p_state text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE r text;
BEGIN
  EXECUTE p_sql INTO r;
  RAISE WARNING 'FAIL: % (expected SQLSTATE %, the call returned %)', p_label, p_state, r;
EXCEPTION WHEN OTHERS THEN
  IF SQLSTATE = p_state THEN
    RAISE NOTICE 'ok: % (% %)', p_label, SQLSTATE, SQLERRM;
  ELSE
    RAISE WARNING 'FAIL: % (expected SQLSTATE %, got % %)', p_label, p_state, SQLSTATE, SQLERRM;
  END IF;
END $$;
CREATE FUNCTION pg_temp.expect(p_label text, p_ok boolean) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF COALESCE(p_ok, false) THEN
    RAISE NOTICE 'ok: %', p_label;
  ELSE
    RAISE WARNING 'FAIL: %', p_label;
  END IF;
END $$;
CREATE FUNCTION pg_temp.keys(p jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(p) k
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_error(text, text, text), pg_temp.expect(text, boolean), pg_temp.keys(jsonb) TO PUBLIC;

-- Fixture DDL, repeated in each transaction
CREATE FUNCTION pg_temp.fixtures() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  CREATE TABLE public.gfe_apps (id BIGSERIAL PRIMARY KEY, created_by UUID, note TEXT);
  CREATE TABLE public.gfe_details (id BIGSERIAL PRIMARY KEY, app_id BIGINT REFERENCES public.gfe_apps(id));
  CREATE TABLE public.gfe_more (id BIGSERIAL PRIMARY KEY, app_id BIGINT REFERENCES public.gfe_apps(id));
  CREATE TABLE public.gfe_heading (id BIGSERIAL PRIMARY KEY, app_id BIGINT REFERENCES public.gfe_apps(id));
  CREATE TABLE public.gfe_int_apps (id SERIAL PRIMARY KEY, created_by UUID);
  CREATE TABLE public.gfe_nopk_apps (id BIGINT, created_by UUID);
  CREATE TABLE public.gfe_noowner_apps (id BIGSERIAL PRIMARY KEY);
END $$;

-- ---------------------------------------------------------------------------
-- register_guided_form(): refusals as the deployment role, and nothing left behind (D2, D3, D5)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT pg_temp.fixtures();
SELECT pg_temp.expect_error('register: missing parent table',
  $$SELECT public.register_guided_form('gfe_x', 'gfe_no_such_table')::text$$, '42P01');
SELECT pg_temp.expect_error('register: INTEGER primary key',
  $$SELECT public.register_guided_form('gfe_int', 'gfe_int_apps')::text$$, '22023');
SELECT pg_temp.expect('register: a refused INTEGER PK registration adds no status column',
  NOT EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'gfe_int_apps'
                AND column_name IN ('status_id', 'guided_form_status_id', 'submitted_at')));
SELECT pg_temp.expect('register: a refused registration stores no guided_forms row',
  NOT EXISTS (SELECT 1 FROM metadata.guided_forms WHERE guided_form_key = 'gfe_int'));
SELECT pg_temp.expect_error('register: no primary key',
  $$SELECT public.register_guided_form('gfe_nopk', 'gfe_nopk_apps')::text$$, '22023');
SELECT pg_temp.expect_error('register: no ownership column',
  $$SELECT public.register_guided_form('gfe_noowner', 'gfe_noowner_apps')::text$$, '22023');
SELECT pg_temp.expect('register: a refused ownership check adds no status column',
  NOT EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'gfe_noowner_apps' AND column_name = 'status_id'));

DO $$
DECLARE r jsonb;
BEGIN
  r := public.register_guided_form('gfe', 'gfe_apps');
  PERFORM pg_temp.expect('register: success keeps its keys, got ' || r::text,
    (r->>'success')::boolean AND pg_temp.keys(r) = ARRAY['guided_form_key', 'success']);
END $$;
SELECT pg_temp.expect_error('register: the form key exists',
  $$SELECT public.register_guided_form('gfe', 'gfe_apps')::text$$, '23505');
ROLLBACK;

-- ---------------------------------------------------------------------------
-- add_guided_form_step(): refusals, duplicates and the heading conflict (D2, D3, D5)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT pg_temp.fixtures();
SELECT public.register_guided_form('gfe', 'gfe_apps');
SELECT pg_temp.expect_error('step: unknown form',
  $$SELECT public.add_guided_form_step('gfe_nope', 'details', 'Details', 1, 'gfe_details', 'app_id')::text$$, '22023');
SELECT pg_temp.expect_error('step: missing step table',
  $$SELECT public.add_guided_form_step('gfe', 'details', 'Details', 1, 'gfe_no_such_table', 'app_id')::text$$, '42P01');

DO $$
DECLARE r jsonb;
BEGIN
  r := public.add_guided_form_step('gfe', 'details', 'Details', 1, 'gfe_details', 'app_id');
  PERFORM pg_temp.expect('step: success keeps its keys, got ' || r::text,
    (r->>'success')::boolean AND pg_temp.keys(r) = ARRAY['step_key', 'success']);
END $$;
SELECT pg_temp.expect_error('step: the step key exists in the form',
  $$SELECT public.add_guided_form_step('gfe', 'details', 'Details again', 2, 'gfe_more', 'app_id')::text$$, '23505');
SELECT pg_temp.expect_error('step: the step order is taken',
  $$SELECT public.add_guided_form_step('gfe', 'more', 'More', 1, 'gfe_more', 'app_id')::text$$, '23505');
SELECT pg_temp.expect('step: the refused duplicates add no status column to their table',
  NOT EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'gfe_more' AND column_name = 'status_id'));
DO $$
BEGIN
  PERFORM public.add_guided_form_step('gfe', 'more', 'More', 0, 'gfe_more', 'app_id');
  PERFORM pg_temp.expect('step: order 0 is refused', false);
EXCEPTION WHEN unique_violation THEN
  PERFORM pg_temp.expect('step: a taken order names the step holding it, got ' || SQLERRM,
    SQLERRM LIKE '%taken by step __parent__%');
END $$;

INSERT INTO metadata.menu_nodes (node_key, node_kind, display_name, sort_order)
VALUES ('gfe_heading', 'heading', 'Same name', 1);
SELECT pg_temp.expect_error('step: a heading holds the step table''s menu key',
  $$SELECT public.add_guided_form_step('gfe', 'heading', 'Heading', 3, 'gfe_heading', 'app_id')::text$$, '23505');
SELECT pg_temp.expect('step: the heading conflict adds no status column',
  NOT EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public' AND table_name = 'gfe_heading' AND column_name = 'status_id'));
SELECT pg_temp.expect('step: the heading conflict stores no step',
  NOT EXISTS (SELECT 1 FROM metadata.guided_form_steps WHERE guided_form_key = 'gfe' AND step_key = 'heading'));
SELECT pg_temp.expect('step: the heading conflict adds no entity row',
  NOT EXISTS (SELECT 1 FROM metadata.entities WHERE table_name = 'gfe_heading'));
SELECT pg_temp.expect('step: the heading conflict leaves only the heading node',
  (SELECT count(*) = 1 AND bool_and(node_kind = 'heading' AND NOT is_hidden)
   FROM metadata.menu_nodes WHERE node_key = 'gfe_heading'));
SELECT pg_temp.expect('step: the heading conflict leaves RLS off',
  NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.gfe_heading'::regclass));
ROLLBACK;

-- ---------------------------------------------------------------------------
-- add_guided_form_step_condition() (D3, D5)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT pg_temp.fixtures();
SELECT public.register_guided_form('gfe', 'gfe_apps');
SELECT public.add_guided_form_step('gfe', 'details', 'Details', 1, 'gfe_details', 'app_id');
SELECT pg_temp.expect_error('condition: unknown step',
  $$SELECT public.add_guided_form_step_condition('gfe', 'nope', 'skip_if', 'note', 'is_null')::text$$, '22023');
SELECT pg_temp.expect_error('condition: step zero',
  $$SELECT public.add_guided_form_step_condition('gfe', '__parent__', 'skip_if', 'note', 'is_null')::text$$, '22023');
SELECT pg_temp.expect_error('condition: an unknown operator raises its CHECK violation',
  $$SELECT public.add_guided_form_step_condition('gfe', 'details', 'skip_if', 'note', 'like', 'x')::text$$, '23514');
DO $$
DECLARE r jsonb;
BEGIN
  r := public.add_guided_form_step_condition('gfe', 'details', 'skip_if', 'note', 'is_null');
  PERFORM pg_temp.expect('condition: success keeps its keys, got ' || r::text,
    (r->>'success')::boolean AND pg_temp.keys(r) = ARRAY['success']);
END $$;
ROLLBACK;

-- ---------------------------------------------------------------------------
-- rebuild_guided_form_triggers() as the deployment role (D4, D5)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT pg_temp.fixtures();
SELECT public.register_guided_form('gfe', 'gfe_apps');
SELECT set_config('request.jwt.claims', '{}', true);
DO $$
DECLARE r jsonb;
BEGIN
  r := public.rebuild_guided_form_triggers();
  PERFORM pg_temp.expect('rebuild: the deployment role runs it, keys kept, got ' || r::text,
    (r->>'success')::boolean AND pg_temp.keys(r) = ARRAY['success', 'triggers_rebuilt']
    AND (r->>'triggers_rebuilt')::int = (SELECT count(*) FROM metadata.guided_forms WHERE is_enabled));
END $$;
ROLLBACK;

-- ---------------------------------------------------------------------------
-- grant_guided_form_permissions() as the deployment role (D3, D5)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT pg_temp.fixtures();
SELECT public.register_guided_form('gfe', 'gfe_apps');
SELECT pg_temp.expect_error('grant: unknown form',
  $$SELECT public.grant_guided_form_permissions('nope', (SELECT id FROM metadata.roles WHERE role_key = 'user'))::text$$, '22023');
DO $$
DECLARE r jsonb;
BEGIN
  r := public.grant_guided_form_permissions('gfe', (SELECT id FROM metadata.roles WHERE role_key = 'user'), ARRAY['read']);
  PERFORM pg_temp.expect('grant: success keeps its keys, got ' || r::text,
    (r->>'success')::boolean AND pg_temp.keys(r) = ARRAY['assigned', 'parent_table', 'skipped', 'success']);
END $$;
ROLLBACK;

-- ---------------------------------------------------------------------------
-- Over the API role: a user JWT is refused by all five (D3, D4)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT pg_temp.fixtures();
SELECT public.register_guided_form('gfe', 'gfe_apps');
SELECT public.add_guided_form_step('gfe', 'details', 'Details', 1, 'gfe_details', 'app_id');
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000190e1","role":"authenticated","roles":["user"]}', true);
SELECT pg_temp.expect_error('user JWT: register',
  $$SELECT public.register_guided_form('gfe_u', 'gfe_int_apps')::text$$, '42501');
SELECT pg_temp.expect_error('user JWT: add step',
  $$SELECT public.add_guided_form_step('gfe', 'more', 'More', 2, 'gfe_more', 'app_id')::text$$, '42501');
SELECT pg_temp.expect_error('user JWT: add condition',
  $$SELECT public.add_guided_form_step_condition('gfe', 'details', 'skip_if', 'note', 'is_null')::text$$, '42501');
SELECT pg_temp.expect_error('user JWT: rebuild triggers',
  $$SELECT public.rebuild_guided_form_triggers()::text$$, '42501');
SELECT pg_temp.expect_error('user JWT: grant permissions',
  $$SELECT public.grant_guided_form_permissions('gfe', 1)::text$$, '42501');
SELECT set_config('request.jwt.claims', '{}', true);
SELECT pg_temp.expect_error('API role without claims: rebuild triggers',
  $$SELECT public.rebuild_guided_form_triggers()::text$$, '42501');
ROLLBACK;

-- ---------------------------------------------------------------------------
-- Over the API role: an admin JWT runs rebuild (D4)
-- ---------------------------------------------------------------------------
BEGIN;
SELECT pg_temp.fixtures();
SELECT public.register_guided_form('gfe', 'gfe_apps');
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000190e2","role":"authenticated","roles":["admin"]}', true);
DO $$
DECLARE r jsonb;
BEGIN
  r := public.rebuild_guided_form_triggers();
  PERFORM pg_temp.expect('admin JWT: rebuild triggers runs, got ' || r::text, (r->>'success')::boolean);
END $$;
ROLLBACK;
SQL
PSQL_EXIT=$?
set -e

sed -En 's/^(NOTICE|WARNING):  (ok|FAIL): /\2: /p' "$OUT"
if [ "$PSQL_EXIT" -ne 0 ]; then
  echo "FAIL: psql exited $PSQL_EXIT:"
  grep -v '^NOTICE:' "$OUT" | sed 's/^/    /'
  FAILED=1
fi
if grep -q '^WARNING:  FAIL:' "$OUT"; then
  FAILED=1
fi
if ! grep -q '^NOTICE:  ok:' "$OUT"; then
  echo "FAIL: no case reported"
  FAILED=1
fi

if [ "$FAILED" -ne 0 ]; then
  echo "v0-90-0 guided form setup errors: FAILED"
  exit 1
fi
echo "v0-90-0 guided form setup errors: PASS"
