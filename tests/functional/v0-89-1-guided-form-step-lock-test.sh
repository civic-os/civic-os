#!/bin/bash
# =============================================================================
# Functional Test: v0-89-1 lock_on_submit also locks guided form step tables (issue #178)
# =============================================================================
# One rolled-back transaction. It builds two throwaway guided forms, one with lock_on_submit and one
# without, each with a step table, an unsubmitted parent and a submitted parent, then acts as a
# PostgREST request would (session user authenticator, role authenticated, identity in
# request.jwt.claims):
#   - add_guided_form_step() writes the submitted_at check into the three owner write policies of the
#     locked form's step table, and not into the unlocked form's or into gf_child_select.
#   - The owner of an unsubmitted locked form can still insert, update and delete its step rows.
#   - The owner of a submitted locked form can read its step rows but cannot insert (42501), update or
#     delete them (0 rows).
#   - A role with update on the parent can still update a submitted form's step rows, and one with
#     delete can delete them.
#   - Without lock_on_submit nothing changes: the owner of a submitted form still writes its steps.
#   - Another user is refused before and after submit.
#   - metadata._guided_form_step_owner_policies() is not callable by API roles.
#   - Rebuilding a step table that carries the pre-v0.89.1 policies (what the migration does for
#     existing instances) locks it.
#
# Usage:
#   ./tests/functional/v0-89-1-guided-form-step-lock-test.sh
#
# Environment overrides (the psql user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -euo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"

if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<'SQL'
BEGIN;

-- ---------------------------------------------------------------------------
-- Fixtures (as the superuser)
-- ---------------------------------------------------------------------------
INSERT INTO metadata.civic_os_users (id, display_name) VALUES
  ('00000000-0000-0000-0000-0000000178a1', 'step lock owner'),
  ('00000000-0000-0000-0000-0000000178a2', 'step lock other');

-- locked form
CREATE TABLE public.gfl_apps (
  id BIGSERIAL PRIMARY KEY,
  display_name TEXT NOT NULL,
  created_by UUID DEFAULT public.current_user_id() REFERENCES metadata.civic_os_users(id),
  submitted_at TIMESTAMPTZ
);
CREATE TABLE public.gfl_details (
  id BIGSERIAL PRIMARY KEY,
  app_id BIGINT NOT NULL REFERENCES public.gfl_apps(id),
  note TEXT
);
CREATE INDEX ON public.gfl_details(app_id);
-- unlocked form
CREATE TABLE public.gfu_apps (LIKE public.gfl_apps INCLUDING ALL);
CREATE TABLE public.gfu_details (
  id BIGSERIAL PRIMARY KEY,
  app_id BIGINT NOT NULL REFERENCES public.gfu_apps(id),
  note TEXT
);
CREATE INDEX ON public.gfu_details(app_id);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.gfl_apps, public.gfl_details, public.gfu_apps, public.gfu_details TO authenticated;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated;

DO $$
DECLARE r JSONB;
BEGIN
  r := public.register_guided_form('gfl_form', 'gfl_apps', p_lock_on_submit => TRUE);
  ASSERT (r->>'success')::boolean, 'register locked form: ' || r::text;
  r := public.add_guided_form_step('gfl_form', 'details', 'Details', 1, 'gfl_details', 'app_id');
  ASSERT (r->>'success')::boolean, 'add locked step: ' || r::text;
  r := public.register_guided_form('gfu_form', 'gfu_apps', p_lock_on_submit => FALSE);
  ASSERT (r->>'success')::boolean, 'register unlocked form: ' || r::text;
  r := public.add_guided_form_step('gfu_form', 'details', 'Details', 1, 'gfu_details', 'app_id');
  ASSERT (r->>'success')::boolean, 'add unlocked step: ' || r::text;
END $$;

-- parents 1 (unsubmitted) and 2 (submitted) of each form, owned by a1, each with one step row
INSERT INTO public.gfl_apps (id, display_name, created_by, submitted_at) VALUES
  (1, 'open', '00000000-0000-0000-0000-0000000178a1', NULL),
  (2, 'sent', '00000000-0000-0000-0000-0000000178a1', NOW());
INSERT INTO public.gfu_apps (id, display_name, created_by, submitted_at) VALUES
  (1, 'open', '00000000-0000-0000-0000-0000000178a1', NULL),
  (2, 'sent', '00000000-0000-0000-0000-0000000178a1', NOW());
INSERT INTO public.gfl_details (id, app_id, note) VALUES (1, 1, 'open'), (2, 2, 'sent'), (3, 2, 'sent, for staff delete');
INSERT INTO public.gfu_details (id, app_id, note) VALUES (1, 1, 'open'), (2, 2, 'sent');
SELECT setval('public.gfl_details_id_seq', 100), setval('public.gfu_details_id_seq', 100);

-- editor holds read and update on the locked parent, a throwaway role holds read and delete
-- (an UPDATE or DELETE only reaches rows a SELECT policy shows, here gf_child_rbac_select)
INSERT INTO metadata.roles (role_key, display_name) VALUES ('gfl_deleter', 'Step lock test deleter');
INSERT INTO metadata.permission_roles (role_id, permission_id)
SELECT r.id, p.id FROM metadata.roles r, metadata.permissions p
WHERE p.table_name = 'gfl_apps'
  AND ((r.role_key = 'editor' AND p.permission IN ('read', 'update'))
    OR (r.role_key = 'gfl_deleter' AND p.permission IN ('read', 'delete')))
ON CONFLICT DO NOTHING;

-- the policies as built
DO $$
BEGIN
  ASSERT (SELECT COUNT(*) FROM pg_policies WHERE schemaname = 'public' AND tablename = 'gfl_details'
            AND policyname IN ('gf_child_insert', 'gf_child_update', 'gf_child_delete')
            AND COALESCE(qual, with_check) LIKE '%submitted_at IS NULL%') = 3,
    'locked form: the three owner write policies must check submitted_at';
  ASSERT (SELECT COUNT(*) FROM pg_policies WHERE schemaname = 'public' AND tablename = 'gfl_details'
            AND policyname = 'gf_child_select' AND qual NOT LIKE '%submitted_at%') = 1,
    'locked form: gf_child_select must not check submitted_at';
  ASSERT (SELECT COUNT(*) FROM pg_policies WHERE schemaname = 'public' AND tablename = 'gfu_details'
            AND policyname IN ('gf_child_insert', 'gf_child_update', 'gf_child_delete')
            AND COALESCE(qual, with_check) NOT LIKE '%submitted_at%') = 3,
    'unlocked form: the owner write policies must not check submitted_at';
  ASSERT (SELECT COUNT(*) FROM pg_policies WHERE schemaname = 'public' AND tablename = 'gfl_details') = 8,
    'locked form: four owner and four RBAC policies';
END $$;

-- Every guided form needs submitted_at on its parent (submit_guided_form() writes it). A parent
-- created without it (neighborhood-hub adds the column in a later script) gets it, hidden, from
-- register_guided_form(); a form registered before v0.89.1 gets it from add_guided_form_step(), whose
-- locked policies name it (without it the handler undid the whole step, RLS included).
CREATE TABLE public.gfn_apps (
  id BIGSERIAL PRIMARY KEY,
  display_name TEXT NOT NULL,
  created_by UUID DEFAULT public.current_user_id() REFERENCES metadata.civic_os_users(id)
);
CREATE TABLE public.gfn_details (
  id BIGSERIAL PRIMARY KEY,
  app_id BIGINT NOT NULL REFERENCES public.gfn_apps(id),
  note TEXT
);
CREATE INDEX ON public.gfn_details(app_id);
DO $$
DECLARE r JSONB;
BEGIN
  r := public.register_guided_form('gfn_form', 'gfn_apps', p_lock_on_submit => TRUE);
  ASSERT (r->>'success')::boolean, 'register locked form without submitted_at: ' || r::text;
  ASSERT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'gfn_apps' AND column_name = 'submitted_at'),
    'register_guided_form must add submitted_at to a parent that lacks it';
  -- as a form registered before v0.89.1 would be: the step must add it back
  ALTER TABLE public.gfn_apps DROP COLUMN submitted_at;
  DELETE FROM metadata.properties WHERE table_name = 'gfn_apps' AND column_name = 'submitted_at';
  r := public.add_guided_form_step('gfn_form', 'details', 'Details', 1, 'gfn_details', 'app_id');
  ASSERT (r->>'success')::boolean, 'add step to a parent without submitted_at: ' || r::text;
  ASSERT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'gfn_apps' AND column_name = 'submitted_at'),
    'add_guided_form_step must add submitted_at to a parent that lacks it';
  ASSERT (SELECT NOT (show_on_list OR show_on_create OR show_on_edit OR show_on_detail)
          FROM metadata.properties WHERE table_name = 'gfn_apps' AND column_name = 'submitted_at'),
    'the added submitted_at must be hidden';
  ASSERT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.gfn_details'::regclass),
    'the step table must have RLS enabled';
  ASSERT (SELECT COUNT(*) FROM pg_policies WHERE schemaname = 'public' AND tablename = 'gfn_details'
            AND policyname IN ('gf_child_insert', 'gf_child_update', 'gf_child_delete')
            AND COALESCE(qual, with_check) LIKE '%submitted_at IS NULL%') = 3,
    'the step table must carry the three locked owner write policies';
END $$;

-- an unlocked form needs the column too (submit writes it); a refused registration adds nothing
CREATE TABLE public.gfo_apps (
  id BIGSERIAL PRIMARY KEY,
  display_name TEXT NOT NULL,
  created_by UUID DEFAULT public.current_user_id() REFERENCES metadata.civic_os_users(id)
);
CREATE TABLE public.gfr_apps (id SERIAL PRIMARY KEY, created_by UUID);
DO $$
DECLARE r JSONB;
BEGIN
  r := public.register_guided_form('gfo_form', 'gfo_apps', p_lock_on_submit => FALSE);
  ASSERT (r->>'success')::boolean, 'register unlocked form without submitted_at: ' || r::text;
  ASSERT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'gfo_apps' AND column_name = 'submitted_at'),
    'register_guided_form must add submitted_at to an unlocked form''s parent too';
  ASSERT (SELECT NOT (show_on_list OR show_on_create OR show_on_edit OR show_on_detail)
          FROM metadata.properties WHERE table_name = 'gfo_apps' AND column_name = 'submitted_at'),
    'the submitted_at register_guided_form adds must be hidden';
  -- an INTEGER primary key is refused; since v0.90.0 the refusal raises 22023
  BEGIN
    r := public.register_guided_form('gfr_form', 'gfr_apps');
    RAISE EXCEPTION 'an INTEGER primary key must be refused: %', r USING ERRCODE = 'P0004';
  EXCEPTION WHEN invalid_parameter_value THEN
    NULL;
  END;
  ASSERT NOT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'gfr_apps' AND column_name = 'submitted_at'),
    'a refused registration must not add submitted_at';
END $$;

-- Helpers are created here, before the role switch: API roles cannot create temporary objects (v0.91.0
-- revokes TEMPORARY from PUBLIC). They are SECURITY INVOKER, so each call runs with the caller's privileges.
CREATE OR REPLACE FUNCTION pg_temp.rows_affected(p_sql text) RETURNS int LANGUAGE plpgsql AS $$
DECLARE n int;
BEGIN
  EXECUTE p_sql;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

CREATE OR REPLACE FUNCTION pg_temp.is_rejected(p_sql text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN insufficient_privilege THEN
  RETURN true;
END $$;

GRANT EXECUTE ON FUNCTION pg_temp.rows_affected(text), pg_temp.is_rejected(text) TO PUBLIC;

-- ---------------------------------------------------------------------------
-- From here on, behave like a PostgREST request: session user authenticator
-- ---------------------------------------------------------------------------
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;

-- the owner, role user
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000178a1","role":"authenticated","roles":["user"]}', true);

DO $$
BEGIN
  -- unsubmitted locked form: the owner still writes
  ASSERT pg_temp.rows_affected($q$INSERT INTO public.gfl_details (app_id, note) VALUES (1, 'added')$q$) = 1,
    'locked, unsubmitted: owner insert must pass';
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfl_details SET note = 'edited' WHERE id = 1$q$) = 1,
    'locked, unsubmitted: owner update must pass';
  ASSERT pg_temp.rows_affected($q$DELETE FROM public.gfl_details WHERE app_id = 1 AND note = 'added'$q$) = 1,
    'locked, unsubmitted: owner delete must pass';

  -- submitted locked form: readable, not writable
  ASSERT (SELECT COUNT(*) FROM public.gfl_details WHERE app_id = 2) = 2,
    'locked, submitted: the owner must still read the step rows';
  ASSERT pg_temp.is_rejected($q$INSERT INTO public.gfl_details (app_id, note) VALUES (2, 'after submit')$q$),
    'locked, submitted: owner insert must be refused';
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfl_details SET note = 'changed after submit' WHERE id = 2$q$) = 0,
    'locked, submitted: owner update must match no row';
  ASSERT pg_temp.rows_affected($q$DELETE FROM public.gfl_details WHERE id = 2$q$) = 0,
    'locked, submitted: owner delete must match no row';
  ASSERT (SELECT note FROM public.gfl_details WHERE id = 2) = 'sent',
    'locked, submitted: the step row must be unchanged';
  -- moving a step row from the open form onto the submitted one is refused too (the policy's check side)
  ASSERT pg_temp.is_rejected($q$UPDATE public.gfl_details SET app_id = 2 WHERE id = 1$q$),
    'locked: a step row must not be moved onto a submitted form';

  -- not callable over the API
  ASSERT pg_temp.is_rejected($q$SELECT metadata._guided_form_step_owner_policies('gfl_details', 'gfl_apps', 'app_id', 'created_by', FALSE)$q$),
    'the policy helper must not be callable by authenticated';

  -- unlocked form: submit changes nothing for the owner
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfu_details SET note = 'edited' WHERE id = 2$q$) = 1,
    'unlocked, submitted: owner update must pass';
  ASSERT pg_temp.rows_affected($q$INSERT INTO public.gfu_details (app_id, note) VALUES (2, 'added')$q$) = 1,
    'unlocked, submitted: owner insert must pass';
  ASSERT pg_temp.rows_affected($q$DELETE FROM public.gfu_details WHERE app_id = 2 AND note = 'added'$q$) = 1,
    'unlocked, submitted: owner delete must pass';
END $$;

-- another user, role user: refused before and after submit
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000178a2","role":"authenticated","roles":["user"]}', true);

DO $$
BEGIN
  ASSERT (SELECT COUNT(*) FROM public.gfl_details) = 0, 'another user must not read the step rows';
  ASSERT pg_temp.is_rejected($q$INSERT INTO public.gfl_details (app_id, note) VALUES (1, 'intruder')$q$),
    'another user: insert on an open form must be refused';
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfl_details SET note = 'intruder'$q$) = 0,
    'another user: update must match no row';
END $$;

-- staff with update on the parent can still correct a submitted form
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000178a2","role":"authenticated","roles":["editor"]}', true);

DO $$
BEGIN
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfl_details SET note = 'corrected by staff' WHERE id = 2$q$) = 1,
    'locked, submitted: a role with update on the parent must still update step rows';
  ASSERT pg_temp.rows_affected($q$INSERT INTO public.gfl_details (app_id, note) VALUES (2, 'added by staff')$q$) = 1,
    'locked, submitted: a role with update on the parent must still insert step rows';
  ASSERT pg_temp.rows_affected($q$DELETE FROM public.gfl_details WHERE id = 3$q$) = 0,
    'a role without delete on the parent must not delete step rows';
END $$;

SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000178a2","role":"authenticated","roles":["gfl_deleter"]}', true);

DO $$
BEGIN
  ASSERT pg_temp.rows_affected($q$DELETE FROM public.gfl_details WHERE id = 3$q$) = 1,
    'locked, submitted: a role with delete on the parent must still delete step rows';
END $$;

-- ---------------------------------------------------------------------------
-- An existing instance: a step table with the pre-v0.89.1 policies, rebuilt as the migration does
-- ---------------------------------------------------------------------------
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{}', true);

SELECT metadata._guided_form_step_owner_policies('gfl_details', 'gfl_apps', 'app_id', 'created_by', FALSE);

SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000178a1","role":"authenticated","roles":["user"]}', true);

DO $$
BEGIN
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfl_details SET note = 'old policies' WHERE id = 2$q$) = 1,
    'pre-v0.89.1 policies: the owner of a submitted form could update its step rows (the bug)';
END $$;

RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT metadata._guided_form_step_owner_policies(s.step_table, g.parent_table, s.parent_fk_column, g.ownership_column, TRUE)
FROM metadata.guided_form_steps s
JOIN metadata.guided_forms g ON g.guided_form_key = s.guided_form_key
WHERE g.guided_form_key = 'gfl_form' AND g.lock_on_submit AND s.parent_fk_column IS NOT NULL;

SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;

DO $$
BEGIN
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfl_details SET note = 'after rebuild' WHERE id = 2$q$) = 0,
    'rebuilt policies: the owner of a submitted form must not update its step rows';
  ASSERT pg_temp.rows_affected($q$UPDATE public.gfl_details SET note = 'after rebuild' WHERE id = 1$q$) = 1,
    'rebuilt policies: the owner of an open form must still update its step rows';
END $$;

ROLLBACK;
SQL
then
  echo "PASS: lock_on_submit locks guided form step tables for the owner and leaves RBAC writes and unlocked forms alone"
else
  echo "FAIL: guided form step lock (see error above)"
  exit 1
fi
