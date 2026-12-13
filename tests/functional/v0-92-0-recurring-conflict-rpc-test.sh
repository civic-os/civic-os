#!/bin/bash
# =============================================================================
# Functional Test: v0-92-0 metadata.entities.recurring_conflict_rpc
# =============================================================================
# An integrator names a function in public that the create-series wizard calls to list a new
# series' overlaps (issue #203). This test checks, in one rolled-back transaction:
#
#   D2  the trigger refuses a name with no function public.<name>(jsonb, tstzrange[]), a function with
#       other argument types or names, one returning another shape (columns, types or a scalar), each
#       with 22023 and its own message, on UPDATE and on INSERT; it accepts a correct function (a
#       SECURITY DEFINER one with a NOTICE) and NULL, with a NOTICE when authenticated cannot execute it;
#   D3  public.schema_entities serves the column last, NULL by default, keeps its grants and has no
#       reloptions; the views built on it (schema_properties, schema_menu_nodes) still answer;
#   D4  preview_recurring_conflicts() is gone;
#   D12 each new UI key, the conflict hook's and the wizard's, has its six core-locale rows.
#
# Cases report through WARNINGs, so every case reports its own result.
#
# Usage:
#   ./tests/functional/v0-92-0-recurring-conflict-rpc-test.sh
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
FAILED=0

set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null >"$OUT" 2>&1 <<'SQL'
-- p_like tells the refusals apart: they share SQLSTATE 22023.
CREATE FUNCTION pg_temp.expect_error(p_label text, p_sql text, p_state text, p_like text DEFAULT '%') RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE WARNING 'FAIL: % (expected SQLSTATE %, the statement succeeded)', p_label, p_state;
EXCEPTION WHEN OTHERS THEN
  IF SQLSTATE = p_state AND SQLERRM LIKE p_like THEN
    RAISE NOTICE 'ok: % (% %)', p_label, SQLSTATE, SQLERRM;
  ELSE
    RAISE WARNING 'FAIL: % (expected SQLSTATE % like %, got % %)', p_label, p_state, p_like, SQLSTATE, SQLERRM;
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

BEGIN;

CREATE TABLE public.rcr_bookings (id BIGSERIAL PRIMARY KEY, name TEXT);
INSERT INTO metadata.entities (table_name, display_name) VALUES ('rcr_bookings', 'Bookings');

-- The shape the wizard expects
CREATE FUNCTION public.rcr_good(p_template jsonb, p_occurrences tstzrange[])
RETURNS TABLE(occurrence_index int, display_name text, entity_type text, entity_id text)
LANGUAGE sql STABLE AS $$ SELECT 1, 'x', 'rcr_bookings', '1' WHERE false $$;
-- The same shape through OUT parameters
CREATE FUNCTION public.rcr_out(p_template jsonb, p_occurrences tstzrange[],
  OUT occurrence_index int, OUT display_name text, OUT entity_type text, OUT entity_id text)
RETURNS SETOF record LANGUAGE sql STABLE AS $$ SELECT 1, 'x', NULL::text, NULL::text WHERE false $$;
CREATE FUNCTION public.rcr_definer(p_template jsonb, p_occurrences tstzrange[])
RETURNS TABLE(occurrence_index int, display_name text, entity_type text, entity_id text)
LANGUAGE sql STABLE SECURITY DEFINER AS $$ SELECT 1, 'x', NULL::text, NULL::text WHERE false $$;
-- Wrong argument types
CREATE FUNCTION public.rcr_args(p_template jsonb, p_occurrences timestamptz[])
RETURNS TABLE(occurrence_index int, display_name text, entity_type text, entity_id text)
LANGUAGE sql STABLE AS $$ SELECT 1, 'x', NULL::text, NULL::text WHERE false $$;
-- Right types, other argument names (PostgREST calls by name)
CREATE FUNCTION public.rcr_names(a jsonb, b tstzrange[])
RETURNS TABLE(occurrence_index int, display_name text, entity_type text, entity_id text)
LANGUAGE sql STABLE AS $$ SELECT 1, 'x', NULL::text, NULL::text WHERE false $$;
-- Granted, so naming it raises no grant NOTICE (rcr_good is not: default privileges revoke PUBLIC)
GRANT EXECUTE ON FUNCTION public.rcr_out(jsonb, tstzrange[]) TO authenticated;
-- Wrong columns, wrong column type, scalar result
CREATE FUNCTION public.rcr_cols(p_template jsonb, p_occurrences tstzrange[])
RETURNS TABLE(occurrence_index int, label text)
LANGUAGE sql STABLE AS $$ SELECT 1, 'x' WHERE false $$;
CREATE FUNCTION public.rcr_types(p_template jsonb, p_occurrences tstzrange[])
RETURNS TABLE(occurrence_index int, display_name text, entity_type text, entity_id bigint)
LANGUAGE sql STABLE AS $$ SELECT 1, 'x', NULL::text, 1::bigint WHERE false $$;
CREATE FUNCTION public.rcr_scalar(p_template jsonb, p_occurrences tstzrange[])
RETURNS int LANGUAGE sql STABLE AS $$ SELECT 0 $$;
-- Right shape, wrong schema
CREATE FUNCTION metadata.rcr_elsewhere(p_template jsonb, p_occurrences tstzrange[])
RETURNS TABLE(occurrence_index int, display_name text, entity_type text, entity_id text)
LANGUAGE sql STABLE AS $$ SELECT 1, 'x', NULL::text, NULL::text WHERE false $$;

-- D2: refusals
SELECT pg_temp.expect_error('D2 a name with no function is refused',
  $q$UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_missing' WHERE table_name = 'rcr_bookings'$q$, '22023', '%no function%');
SELECT pg_temp.expect_error('D2 a function outside public is refused',
  $q$UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_elsewhere' WHERE table_name = 'rcr_bookings'$q$, '22023', '%no function%');
SELECT pg_temp.expect_error('D2 other argument types are refused',
  $q$UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_args' WHERE table_name = 'rcr_bookings'$q$, '22023', '%no function%');
SELECT pg_temp.expect_error('D2 other argument names are refused',
  $q$UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_names' WHERE table_name = 'rcr_bookings'$q$, '22023', '%name the arguments p_template and p_occurrences%not a, b');
SELECT pg_temp.expect_error('D2 other result columns are refused',
  $q$UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_cols' WHERE table_name = 'rcr_bookings'$q$, '22023', '%must return TABLE%');
SELECT pg_temp.expect_error('D2 another result column type is refused',
  $q$UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_types' WHERE table_name = 'rcr_bookings'$q$, '22023', '%must return TABLE%');
SELECT pg_temp.expect_error('D2 a scalar result is refused',
  $q$UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_scalar' WHERE table_name = 'rcr_bookings'$q$, '22023', '%must return TABLE%');
SELECT pg_temp.expect_error('D2 an INSERT naming a missing function is refused',
  $q$INSERT INTO metadata.entities (table_name, recurring_conflict_rpc) VALUES ('rcr_other', 'rcr_missing')$q$, '22023', '%no function%');

-- D2: accepted values
UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_good' WHERE table_name = 'rcr_bookings';
SELECT pg_temp.expect('D2 a RETURNS TABLE function is accepted',
  (SELECT recurring_conflict_rpc = 'rcr_good' FROM metadata.entities WHERE table_name = 'rcr_bookings'));
UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_out' WHERE table_name = 'rcr_bookings';
SELECT pg_temp.expect('D2 the same shape through OUT parameters is accepted',
  (SELECT recurring_conflict_rpc = 'rcr_out' FROM metadata.entities WHERE table_name = 'rcr_bookings'));
UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_definer' WHERE table_name = 'rcr_bookings';
SELECT pg_temp.expect('D2 a SECURITY DEFINER function is accepted (with a NOTICE)',
  (SELECT recurring_conflict_rpc = 'rcr_definer' FROM metadata.entities WHERE table_name = 'rcr_bookings'));
UPDATE metadata.entities SET recurring_conflict_rpc = NULL WHERE table_name = 'rcr_bookings';
SELECT pg_temp.expect('D2 NULL clears it',
  (SELECT recurring_conflict_rpc IS NULL FROM metadata.entities WHERE table_name = 'rcr_bookings'));
SELECT pg_temp.expect('D2 the trigger function is not executable by PUBLIC',
  NOT has_function_privilege('authenticated', 'metadata.check_recurring_conflict_rpc()', 'EXECUTE'));

-- D3: the view
SELECT pg_temp.expect('D3 schema_entities serves recurring_conflict_rpc as its last column',
  (SELECT column_name = 'recurring_conflict_rpc' FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'schema_entities'
    ORDER BY ordinal_position DESC LIMIT 1));
SELECT pg_temp.expect('D3 an entity without a conflict check serves NULL',
  (SELECT recurring_conflict_rpc IS NULL FROM public.schema_entities WHERE table_name = 'rcr_bookings'));
UPDATE metadata.entities SET recurring_conflict_rpc = 'rcr_good' WHERE table_name = 'rcr_bookings';
SELECT pg_temp.expect('D3 schema_entities serves the name that was set',
  (SELECT recurring_conflict_rpc = 'rcr_good' FROM public.schema_entities WHERE table_name = 'rcr_bookings'));
SELECT pg_temp.expect('D3 schema_entities has no reloptions (a definer bridge, as before)',
  (SELECT reloptions IS NULL FROM pg_class WHERE oid = 'public.schema_entities'::regclass));
SELECT pg_temp.expect('D3 web_anon and authenticated still read schema_entities',
  has_table_privilege('web_anon', 'public.schema_entities', 'SELECT')
  AND has_table_privilege('authenticated', 'public.schema_entities', 'SELECT'));
SELECT pg_temp.expect('D3 schema_properties still answers',
  (SELECT count(*) >= 0 FROM public.schema_properties WHERE table_name = 'rcr_bookings'));
SELECT pg_temp.expect('D3 schema_menu_nodes still answers',
  (SELECT count(*) >= 0 FROM public.schema_menu_nodes));

-- D4: the old RPC
SELECT pg_temp.expect('D4 preview_recurring_conflicts() is gone',
  NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'preview_recurring_conflicts'));

-- D12: translations
SELECT pg_temp.expect('D12 each new key has the six core locales',
  (SELECT count(*) = 60 FROM metadata.translations
    WHERE source_type = 'ui'
      AND source_key IN ('series.conflicts_checking', 'series.conflicts_summary', 'series.conflicts_none',
                         'series.conflicts_failed', 'series.conflicts_overlaps', 'series.preview_skip_note',
                         'series.preview_limit_note', 'series.template_help', 'series.template_required_warning',
                         'a11y.opens_new_tab')
      AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps')));

-- D12, wizard text (v0-92-0-series-wizard-translations): 29 keys x 6 locales
SELECT pg_temp.expect('D12 each wizard key has the six core locales',
  (SELECT count(*) = 174 FROM metadata.translations
    WHERE source_type = 'ui'
      AND (source_key = 'action.next'
           OR source_key IN ('series.series_info', 'series.series_info_short', 'series.template', 'series.template_short',
                             'series.schedule', 'series.schedule_short', 'series.preview', 'series.preview_short',
                             'series.entity_type', 'series.select_entity_type', 'series.no_recurring_entities',
                             'series.name', 'series.name_placeholder', 'series.description',
                             'series.description_placeholder', 'series.color', 'series.no_template_fields',
                             'series.template_intro', 'series.first_time_slot', 'series.recurrence_pattern',
                             'series.generating_preview', 'series.first_occurrence', 'series.duration',
                             'series.occurrences', 'series.upcoming_occurrences', 'series.more_occurrences',
                             'series.create', 'series.create_failed'))
      AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps')));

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
# The grant NOTICE fires for rcr_good (not granted to authenticated) and not for rcr_out (granted).
if grep -q 'recurring_conflict_rpc rcr_good: authenticated cannot execute' "$OUT"; then
  echo "ok: D2 naming a function authenticated cannot execute raises a NOTICE"
else
  echo "FAIL: D2 no NOTICE for rcr_good, which authenticated cannot execute"; FAILED=1
fi
if grep -q 'recurring_conflict_rpc rcr_out: authenticated cannot execute' "$OUT"; then
  echo "FAIL: D2 a NOTICE for rcr_out, which is granted to authenticated"; FAILED=1
else
  echo "ok: D2 naming a granted function raises no grant NOTICE"
fi
if [ "$(grep -c '^NOTICE:  ok:' "$OUT")" -ne 23 ]; then
  echo "FAIL: expected 23 cases to pass, got $(grep -c '^NOTICE:  ok:' "$OUT")"
  FAILED=1
fi

if [ "$FAILED" -ne 0 ]; then
  echo "v0-92-0 recurring conflict rpc: FAILED"
  exit 1
fi
echo "v0-92-0 recurring conflict rpc: PASS"
