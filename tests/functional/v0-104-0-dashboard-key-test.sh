#!/bin/bash
# =============================================================================
# Functional Test: v0-104-0 dashboard keys (metadata.dashboards.dashboard_key)
# =============================================================================
# A dashboard key is an optional, stable name that scripts use to find a dashboard; ids differ per instance
# and display names can be edited. Runs the way PostgREST does (authenticator -> web_anon/authenticated, JWT
# in request.jwt.claims).
# Asserts:
#   - the column is optional, and any number of dashboards may have no key
#   - a malformed key is refused by dashboards_key_format, a duplicate by dashboards_dashboard_key_key
#   - a key is set once: NULL -> key passes, key -> other key and key -> NULL raise 22023, writing the same
#     key again passes
#   - renaming a dashboard leaves its key, and a script that upserts by key updates the renamed row
#   - get_dashboards() and get_dashboard() return the key, anonymous too, and a key opens nothing: a
#     non-public dashboard stays hidden
#   - deleting a dashboard frees its key
# Everything runs in one transaction that is rolled back.
#
# Usage: ./tests/functional/v0-104-0-dashboard-key-test.sh
# Environment: DATABASE_URL (superuser, to create fixtures)
# =============================================================================

set -euo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"

if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<'SQL'
BEGIN;

INSERT INTO metadata.civic_os_users (id, display_name) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'key creator'),
  ('00000000-0000-0000-0000-0000000000f2', 'key viewer');

-- Runs p_sql, which must fail with p_state (and on p_constraint, when given).
CREATE FUNCTION pg_temp.expect_error(p_sql TEXT, p_state TEXT, p_constraint TEXT, p_label TEXT)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE v_state TEXT; v_constraint TEXT;
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_constraint = CONSTRAINT_NAME;
    ASSERT v_state = p_state, format('%s: expected SQLSTATE %s, got %s (%s)', p_label, p_state, v_state, SQLERRM);
    ASSERT p_constraint IS NULL OR v_constraint = p_constraint,
      format('%s: expected constraint %s, got %s', p_label, p_constraint, v_constraint);
    RETURN;
  END;
  RAISE EXCEPTION '%: accepted, expected SQLSTATE %', p_label, p_state;
END $$;

CREATE TEMP TABLE ids (k TEXT PRIMARY KEY, id INT);
GRANT ALL ON ids TO PUBLIC;
WITH ins AS (
  INSERT INTO metadata.dashboards (display_name, is_public, created_by, sort_order, dashboard_key) VALUES
    ('KT public',  TRUE,  '00000000-0000-0000-0000-0000000000f1', 9000, 'kt_public'),
    ('KT private', FALSE, '00000000-0000-0000-0000-0000000000f1', 9001, 'kt_private'),
    ('KT none 1',  TRUE,  '00000000-0000-0000-0000-0000000000f1', 9002, NULL),
    ('KT none 2',  TRUE,  '00000000-0000-0000-0000-0000000000f1', 9003, NULL)
  RETURNING id, display_name)
INSERT INTO ids SELECT replace(lower(substr(display_name, 4)), ' ', ''), id FROM ins;

-- ---------------------------------------------------------------------------
-- Format and uniqueness
-- ---------------------------------------------------------------------------
DO $$
DECLARE v_bad TEXT;
BEGIN
  ASSERT (SELECT is_nullable FROM information_schema.columns
          WHERE table_schema = 'metadata' AND table_name = 'dashboards' AND column_name = 'dashboard_key') = 'YES',
    'dashboard_key is optional';
  ASSERT (SELECT count(*) FROM metadata.dashboards WHERE display_name LIKE 'KT none%' AND dashboard_key IS NULL) = 2,
    'two dashboards may have no key';

  FOREACH v_bad IN ARRAY ARRAY['Bad-Key', '1a', '_a', 'a b', 'a.b', '', 'Upper', E'a\n', repeat('a', 64)] LOOP
    PERFORM pg_temp.expect_error(
      format('INSERT INTO metadata.dashboards (display_name, dashboard_key) VALUES (''KT bad'', %L)', v_bad),
      '23514', 'dashboards_key_format', format('key %L', v_bad));
  END LOOP;

  PERFORM pg_temp.expect_error(
    $q$INSERT INTO metadata.dashboards (display_name, dashboard_key) VALUES ('KT dup', 'kt_public')$q$,
    '23505', 'dashboards_dashboard_key_key', 'duplicate key');

  INSERT INTO metadata.dashboards (display_name, dashboard_key) VALUES
    ('KT longest', 'k' || repeat('a', 62)), ('KT shortest', 'k');
END $$;

-- ---------------------------------------------------------------------------
-- Set once
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  UPDATE metadata.dashboards SET dashboard_key = 'kt_adopted' WHERE id = (SELECT id FROM ids WHERE k = 'none1');
  ASSERT FOUND AND (SELECT dashboard_key FROM metadata.dashboards WHERE id = (SELECT id FROM ids WHERE k = 'none1'))
    = 'kt_adopted', 'a dashboard without a key can be given one';

  PERFORM pg_temp.expect_error(
    $q$UPDATE metadata.dashboards SET dashboard_key = 'kt_other' WHERE dashboard_key = 'kt_adopted'$q$,
    '22023', NULL, 'changing a key');
  PERFORM pg_temp.expect_error(
    $q$UPDATE metadata.dashboards SET dashboard_key = NULL WHERE dashboard_key = 'kt_adopted'$q$,
    '22023', NULL, 'clearing a key');

  UPDATE metadata.dashboards SET dashboard_key = 'kt_adopted' WHERE dashboard_key = 'kt_adopted';
  ASSERT FOUND, 'writing the same key again passes';

  UPDATE metadata.dashboards SET display_name = 'KT renamed' WHERE dashboard_key = 'kt_public';
  ASSERT (SELECT dashboard_key FROM metadata.dashboards WHERE id = (SELECT id FROM ids WHERE k = 'public'))
    = 'kt_public', 'renaming a dashboard leaves its key';
END $$;

-- An install script that upserts by key finds the renamed dashboard instead of creating a second one
INSERT INTO metadata.dashboards (dashboard_key, display_name, description)
VALUES ('kt_public', 'KT public', 'from the script')
ON CONFLICT (dashboard_key) DO UPDATE SET description = EXCLUDED.description;

DO $$
BEGIN
  ASSERT (SELECT id FROM metadata.dashboards WHERE dashboard_key = 'kt_public') = (SELECT id FROM ids WHERE k = 'public'),
    'the upsert kept the row';
  ASSERT (SELECT (display_name, description) = ('KT renamed', 'from the script')
          FROM metadata.dashboards WHERE dashboard_key = 'kt_public'),
    'the upsert changed only the column it names';
  ASSERT (SELECT count(*) FROM metadata.dashboards WHERE display_name IN ('KT public', 'KT renamed')) = 1,
    'the upsert created no second dashboard';
END $$;

-- ---------------------------------------------------------------------------
-- Signed-in user without a grant on the private dashboard
-- ---------------------------------------------------------------------------
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000000f2","role":"authenticated","roles":["user"]}', true);

DO $$
BEGIN
  ASSERT (SELECT dashboard_key FROM public.get_dashboards() WHERE id = (SELECT id FROM ids WHERE k = 'public'))
    = 'kt_public', 'authenticated: get_dashboards returns the key';
  ASSERT (SELECT count(*) FROM public.get_dashboards() WHERE id = (SELECT id FROM ids WHERE k = 'none2')
          AND dashboard_key IS NULL) = 1, 'authenticated: get_dashboards returns NULL for a dashboard without a key';
  ASSERT public.get_dashboard((SELECT id FROM ids WHERE k = 'public'))->>'dashboard_key' = 'kt_public',
    'authenticated: get_dashboard returns the key';
  ASSERT (public.get_dashboard((SELECT id FROM ids WHERE k = 'none2'))::JSONB) @> '{"dashboard_key": null}',
    'authenticated: get_dashboard returns the property as null, not left out';
  ASSERT NOT EXISTS (SELECT 1 FROM public.get_dashboards() WHERE dashboard_key = 'kt_private'),
    'authenticated: a non-public dashboard is not listed';
  ASSERT public.get_dashboard((SELECT id FROM ids WHERE k = 'private')) IS NULL,
    'authenticated: a non-public dashboard does not open';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.dashboards WHERE dashboard_key = 'kt_private'),
    'authenticated: RLS hides the non-public dashboard and its key';
END $$;

-- ---------------------------------------------------------------------------
-- Anonymous
-- ---------------------------------------------------------------------------
RESET ROLE;
SET LOCAL ROLE web_anon;
SELECT set_config('request.jwt.claims', '{}', true);

DO $$
BEGIN
  ASSERT (SELECT dashboard_key FROM public.get_dashboards() WHERE id = (SELECT id FROM ids WHERE k = 'public'))
    = 'kt_public', 'anonymous: get_dashboards returns the key';
  ASSERT public.get_dashboard((SELECT id FROM ids WHERE k = 'public'))->>'dashboard_key' = 'kt_public',
    'anonymous: get_dashboard returns the key';
  ASSERT NOT EXISTS (SELECT 1 FROM public.get_dashboards() WHERE dashboard_key = 'kt_private'),
    'anonymous: a non-public dashboard is not listed';
  ASSERT public.get_dashboard((SELECT id FROM ids WHERE k = 'private')) IS NULL,
    'anonymous: a non-public dashboard does not open';
END $$;

RESET ROLE;
RESET SESSION AUTHORIZATION;

-- ---------------------------------------------------------------------------
-- A deleted dashboard frees its key
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  DELETE FROM metadata.dashboards WHERE dashboard_key = 'kt_public';
  INSERT INTO metadata.dashboards (display_name, dashboard_key) VALUES ('KT again', 'kt_public');
  ASSERT (SELECT id FROM metadata.dashboards WHERE dashboard_key = 'kt_public') <> (SELECT id FROM ids WHERE k = 'public'),
    'a deleted dashboard''s key can be used by a new one';
END $$;

ROLLBACK;
SQL
then
  echo "PASS: dashboard keys are optional, checked, unique, set once, returned by both RPCs and never grant access"
else
  echo "FAIL: dashboard key checks (see the error above)"
  exit 1
fi
