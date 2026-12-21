#!/bin/bash
# =============================================================================
# Functional Test: v0-102-0 report elements in interface declarations (issue #301)
# =============================================================================
# Covers:
#   - a "report" element names a registered report by key: missing_report when the key is not registered;
#   - "view" (bare or public.-qualified) must be the VIEW the registry names: report_mismatch otherwise, and when
#     the registered VIEW is gone;
#   - "runs_as" is read from the live VIEW's security_invoker option: runs_as_mismatch both ways, and after an
#     ALTER VIEW changes it;
#   - "measures" and "axes" must be registered (missing_measure, missing_axis), and the columns the registry
#     names for them must still be in the VIEW (report_mismatch with the column);
#   - "columns" are checked on the registered VIEW: missing_column, type_mismatch, widened (info);
#   - malformed report elements raise 22023, even when the report is not registered;
#   - assert_interface() words each difference and raises 55000; info rows alone pass;
#   - signed-in callers can compare; web_anon cannot.
#
# All fixtures are created inside one transaction that is rolled back.
#
# Usage:
#   ./tests/functional/v0-102-0-interface-reports-test.sh
#
# Environment overrides (the connecting user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -euo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"

if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<'SQL'
BEGIN;

SET LOCAL request.jwt.claims = '{}';

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $f$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text) TO PUBLIC;

-- differences of one declaration as 'difference:column:expected' strings, in compare_interface() order
CREATE FUNCTION pg_temp.diffs(p_decl jsonb) RETURNS text[] LANGUAGE sql AS $f$
  SELECT coalesce(array_agg(difference || ':' || coalesce(column_name, '') || ':' || coalesce(expected, '')), '{}')
  FROM public.compare_interface(p_decl)
$f$;
GRANT EXECUTE ON FUNCTION pg_temp.diffs(jsonb) TO PUBLIC;

-- one report element, wrapped in a declaration
CREATE FUNCTION pg_temp.rep(p_el text) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT jsonb_build_object('template', 'ir@1.0.0', 'elements', jsonb_build_array(p_el::jsonb))
$f$;
GRANT EXECUTE ON FUNCTION pg_temp.rep(text) TO PUBLIC;

-- ---------------------------------------------------------------------------
-- Fixtures: an invoker report VIEW and an owner report VIEW over one table
-- ---------------------------------------------------------------------------
CREATE TABLE public.ir_visits (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  site_id BIGINT NOT NULL,
  visited_on DATE NOT NULL,
  amount NUMERIC(12,2) NOT NULL DEFAULT 0
);
GRANT SELECT ON public.ir_visits TO authenticated;

CREATE VIEW public.ir_report WITH (security_invoker = true) AS
SELECT 'month'::text AS bucket_kind,
       date_trunc('month', v.visited_on)::date AS bucket_start,
       v.site_id,
       false AS all_sites,
       count(*) AS visits,
       count(*) < 3 AS visits_suppressed,
       sum(v.amount)::numeric(12,2) AS amount,
       count(DISTINCT v.visited_on)::integer AS days
FROM public.ir_visits v
GROUP BY 1, 2, 3;

CREATE VIEW public.ir_owner_report AS SELECT * FROM public.ir_report;
GRANT SELECT ON public.ir_report, public.ir_owner_report TO authenticated;

DO $$
DECLARE
  v_def jsonb := '{
    "display_name": "IR visits",
    "grain_columns": ["bucket_kind", "bucket_start", "site_id", "all_sites"],
    "period_column": "bucket_start",
    "bucket_kind_column": "bucket_kind",
    "default_bucket_kind": "month",
    "measures": [
      {"measure_key": "visits", "column_name": "visits", "display_name": "Visits", "additivity": "additive",
       "suppressed_column": "visits_suppressed"},
      {"measure_key": "amount", "column_name": "amount", "display_name": "Amount", "additivity": "additive",
       "format": "money"},
      {"measure_key": "days", "column_name": "days", "display_name": "Days", "additivity": "non_additive"}],
    "axes": [
      {"axis_key": "site", "column_name": "site_id", "display_name": "Site", "all_values_column": "all_sites"}]
  }';
BEGIN
  PERFORM public.register_report_view(v_def || '{"report_key": "ir_rep", "view_name": "ir_report"}');
  PERFORM public.register_report_view(v_def || '{"report_key": "ir_owner", "view_name": "ir_owner_report",
    "runs_as_reason": "test fixture"}');
  ASSERT (SELECT runs_as FROM metadata.report_views WHERE report_key = 'ir_rep') = 'invoker', 'fixture runs as invoker';
  ASSERT (SELECT runs_as FROM metadata.report_views WHERE report_key = 'ir_owner') = 'owner', 'fixture runs as owner';
END $$;

-- ---------------------------------------------------------------------------
-- 1. A matching declaration has no differences
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","source":"ir.sql","view":"ir_report",
      "runs_as":"invoker","measures":["visits","amount"],"axes":["site"],
      "columns":[{"name":"bucket_kind","type":"text"},{"name":"bucket_start","type":"date"},
                 {"name":"site_id","type":"bigint"},{"name":"visits","type":"bigint"},
                 {"name":"amount","type":"numeric(12,2)"},{"name":"days"}]}')) = '{}',
    'a declaration matching the registry and the VIEW has no differences';
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","view":"public.ir_report"}')) = '{}',
    'view may be qualified with public';
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep"}')) = '{}',
    'a key alone checks only that the report is registered';
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_owner","runs_as":"owner","measures":["days"]}')) = '{}',
    'an owner report declared as owner matches';
END $$;

-- ---------------------------------------------------------------------------
-- 2. Registration and the VIEW
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_none","view":"ir_report","measures":["visits"],
      "columns":[{"name":"visits","type":"bigint"}]}')) = ARRAY['missing_report::registered'],
    'an unregistered report reports only that';

  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","view":"ir_owner_report"}'))
    = ARRAY['report_mismatch::view ir_owner_report'],
    'a report registered on another VIEW is a report_mismatch';
  ASSERT (SELECT actual FROM public.compare_interface(pg_temp.rep('{"element":"report","key":"ir_rep","view":"ir_owner_report"}')))
    = 'view ir_report', 'the actual names the registered VIEW';

  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","runs_as":"owner"}'))
    = ARRAY['runs_as_mismatch::owner'], 'an invoker VIEW declared as owner is a runs_as_mismatch';
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_owner","runs_as":"invoker"}'))
    = ARRAY['runs_as_mismatch::invoker'], 'an owner VIEW declared as invoker is a runs_as_mismatch';
END $$;

-- runs_as is read from the live VIEW, not from the registry row
ALTER VIEW public.ir_report SET (security_invoker = false);
DO $$
BEGIN
  ASSERT (SELECT difference || '|' || actual FROM public.compare_interface(pg_temp.rep('{"element":"report","key":"ir_rep","runs_as":"invoker"}')))
    = 'runs_as_mismatch|owner', 'an ALTER VIEW that drops security_invoker shows at once';
END $$;
ALTER VIEW public.ir_report SET (security_invoker = on);
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","runs_as":"invoker"}')) = '{}',
    'security_invoker = on reads as invoker';
END $$;

-- ---------------------------------------------------------------------------
-- 3. Measures and axes
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","measures":["visits","ghosts"],"axes":["site","region"]}'))
    = ARRAY['missing_axis::region', 'missing_measure::ghosts'],
    'unregistered measures and axes are named';
END $$;

-- a column the registry names for a measure or axis, renamed away in the VIEW
ALTER VIEW public.ir_report RENAME COLUMN visits_suppressed TO visits_hidden;
ALTER VIEW public.ir_report RENAME COLUMN all_sites TO every_site;
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","measures":["visits","amount"],"axes":["site"]}'))
    = ARRAY['report_mismatch:all_sites:axis site', 'report_mismatch:visits_suppressed:measure visits'],
    'a registered column the VIEW lost is a report_mismatch naming the column';
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","measures":["amount"]}')) = '{}',
    'measures and axes not declared are not looked at';
END $$;
ALTER VIEW public.ir_report RENAME COLUMN visits_hidden TO visits_suppressed;
ALTER VIEW public.ir_report RENAME COLUMN every_site TO all_sites;

-- ---------------------------------------------------------------------------
-- 4. Columns
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","columns":[
      {"name":"gone"},{"name":"gone_too","type":"integer"},
      {"name":"bucket_kind","type":"integer"},{"name":"visits","type":"integer"},
      {"name":"amount","type":"numeric(10,2)"},{"name":"days","type":"bigint"},{"name":"bucket_start","type":"varchar(10)"}]}'))
    = ARRAY['widened:amount:numeric(10,2)', 'type_mismatch:bucket_kind:integer', 'type_mismatch:bucket_start:character varying(10)',
            'type_mismatch:days:bigint', 'missing_column:gone:column', 'missing_column:gone_too:integer',
            'widened:visits:integer'],
    'columns are checked on the registered VIEW';
  ASSERT (SELECT severity FROM public.compare_interface(pg_temp.rep('{"element":"report","key":"ir_rep","columns":[{"name":"visits","type":"integer"}]}')))
    = 'info', 'a widened column is info';
  ASSERT (SELECT actual FROM public.compare_interface(pg_temp.rep('{"element":"report","key":"ir_rep","columns":[{"name":"days","type":"bigint"}]}')))
    = 'integer', 'a narrower column names its live type';
END $$;

-- ---------------------------------------------------------------------------
-- 5. Malformed report elements (22023)
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_bad TEXT;
BEGIN
  FOREACH v_bad IN ARRAY ARRAY[
    '{"element":"report"}',
    '{"element":"report","key":"Bad-Key"}',
    '{"element":"report","key":5}',
    '{"element":"report","key":"ir_rep","name":"ir_rep"}',
    '{"element":"report","key":"ir_rep","view":5}',
    '{"element":"report","key":"ir_rep","view":"other.ir_report"}',
    '{"element":"report","key":"ir_rep","view":"a.b.c"}',
    '{"element":"report","key":"ir_rep","runs_as":"definer"}',
    '{"element":"report","key":"ir_rep","runs_as":true}',
    '{"element":"report","key":"ir_rep","measures":[]}',
    '{"element":"report","key":"ir_rep","measures":"visits"}',
    '{"element":"report","key":"ir_rep","measures":["visits","visits"]}',
    '{"element":"report","key":"ir_rep","axes":[""]}',
    '{"element":"report","key":"ir_rep","axes":[1]}',
    '{"element":"report","key":"ir_rep","columns":{}}',
    '{"element":"report","key":"ir_rep","columns":[{"type":"integer"}]}',
    '{"element":"report","key":"ir_rep","columns":["visits"]}',
    '{"element":"report","key":"ir_rep","columns":[{"name":"visits","nullable":true}]}',
    '{"element":"report","key":"ir_rep","columns":[{"name":"visits","type":"no_such_type"}]}',
    '{"element":"report","key":"ir_none","measures":[]}'
  ] LOOP
    ASSERT pg_temp.expect_sqlstate(format($q$SELECT * FROM public.compare_interface(pg_temp.rep(%L))$q$, v_bad), '22023'),
      format('malformed report element %s raises 22023', v_bad);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- 6. assert_interface()
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_detail TEXT;
  v_message TEXT;
  v_raised BOOLEAN := false;
BEGIN
  BEGIN
    PERFORM public.assert_interface('{"template":"ir@1.0.0","elements":[
      {"element":"report","key":"ir_none","source":"ir.sql"},
      {"element":"report","key":"ir_rep","source":"ir.sql","view":"ir_owner_report","runs_as":"owner",
       "measures":["ghosts"],"axes":["region"],"columns":[{"name":"days","type":"bigint"},{"name":"visits","type":"integer"}]}]}');
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL, v_message = MESSAGE_TEXT;
    v_raised := true;
  END;
  ASSERT v_raised, 'assert_interface() raises 55000 on report differences';
  ASSERT v_message = 'interface check failed for ir@1.0.0: 6 differences', format('the message counts errors only: %s', v_message);
  ASSERT v_detail LIKE '%ir_none: report is not registered (required by ir.sql)%', format('missing_report: %s', v_detail);
  ASSERT v_detail LIKE '%ir_rep: view ir_report, required view ir_owner_report (required by ir.sql)%', format('report_mismatch: %s', v_detail);
  ASSERT v_detail LIKE '%ir_rep: the view runs as invoker, required owner (required by ir.sql)%', format('runs_as_mismatch: %s', v_detail);
  ASSERT v_detail LIKE '%ir_rep: measure ghosts is not registered (required by ir.sql)%', format('missing_measure: %s', v_detail);
  ASSERT v_detail LIKE '%ir_rep: axis region is not registered (required by ir.sql)%', format('missing_axis: %s', v_detail);
  ASSERT v_detail LIKE '%ir_rep.days: type integer, required bigint (required by ir.sql)%', format('type_mismatch: %s', v_detail);
  ASSERT v_detail NOT LIKE '%ir_rep.visits%', format('widened is a NOTICE, not an error line: %s', v_detail);

  -- info rows alone pass
  PERFORM public.assert_interface(pg_temp.rep('{"element":"report","key":"ir_rep","columns":[{"name":"visits","type":"integer"}]}'));
END $$;

DO $$
DECLARE
  v_detail TEXT;
BEGIN
  ALTER VIEW public.ir_report RENAME COLUMN visits_suppressed TO visits_hidden;
  BEGIN
    PERFORM public.assert_interface(pg_temp.rep('{"element":"report","key":"ir_rep","measures":["visits"]}'));
    RAISE EXCEPTION 'assert_interface() passed a stale registry column';
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
  END;
  ASSERT v_detail = 'ir_rep.visits_suppressed: the registry names a column the view no longer has, required measure visits',
    format('a stale registry column names the column and the measure: %s', v_detail);
  ALTER VIEW public.ir_report RENAME COLUMN visits_hidden TO visits_suppressed;
END $$;

-- ---------------------------------------------------------------------------
-- 7. Rights: signed-in callers compare; web_anon cannot
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","view":"ir_report","runs_as":"invoker",
      "measures":["visits"],"axes":["site"],"columns":[{"name":"visits","type":"bigint"}]}')) = '{}',
    'a signed-in caller reads the registry and the catalog';
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_rep","runs_as":"owner"}')) = ARRAY['runs_as_mismatch::owner'],
    'and sees the same differences';
END $$;
RESET ROLE;

DO $$
BEGIN
  ASSERT NOT has_function_privilege('web_anon', 'public.compare_interface(jsonb)', 'EXECUTE'), 'web_anon cannot compare';
  ASSERT NOT has_function_privilege('web_anon', 'public.assert_interface(jsonb)', 'EXECUTE'), 'web_anon cannot assert';
  ASSERT NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.compare_interface(jsonb)'::regprocedure),
    'compare_interface() stays SECURITY INVOKER';
END $$;

-- ---------------------------------------------------------------------------
-- 8. A registered VIEW that is gone (nothing guards a DROP of a registered VIEW)
-- ---------------------------------------------------------------------------
DROP VIEW public.ir_owner_report;
DO $$
BEGIN
  ASSERT pg_temp.diffs(pg_temp.rep('{"element":"report","key":"ir_owner","measures":["days"],"columns":[{"name":"days"}]}'))
    = ARRAY['report_mismatch::view ir_owner_report'],
    'a dropped VIEW reports only a report_mismatch';
  ASSERT (SELECT actual FROM public.compare_interface(pg_temp.rep('{"element":"report","key":"ir_owner","view":"ir_owner_report"}')))
    = 'the registry names ir_owner_report, which is not a view in public', 'and says why';
END $$;

ROLLBACK;
SQL
then
  echo "PASS: v0-102-0 interface reports"
else
  echo "FAIL: v0-102-0 interface reports"
  exit 1
fi
