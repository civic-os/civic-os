#!/bin/bash
# =============================================================================
# Functional Test: v0-99-0 report registry (issue #298)
# =============================================================================
#   1. (rolled back) Register, replace and read
#      - register_report_view() stores the report, its measures and axes; runs_as is read from the VIEW
#        (invoker for security_invoker = true, owner otherwise); a re-run with the same JSON is idempotent.
#      - Re-registering with fewer measures replaces the rows; the report's other rows stay.
#      - schema_report_views returns measures and axes in sort order, labels translated under
#        Accept-Language: es, and missing_columns after CREATE OR REPLACE VIEW renames a column away.
#      - schema_cache_versions' reports row moves on register, replace and unregister.
#      - get_translation_defaults() lists the report, measure and axis labels and a stat card label.
#      - translate_widget_config() translates a stat card label.
#      - A measure on a money column registers with format money, and the numeric cast the stat card reads it
#        with gives the amount (issue #313).
#   2. (rolled back) Refusals, each 22023: not a VIEW, a missing column, a bad enum, an uncovered grain
#      column, a default measure that is not a measure, an unregistered dimension, an unknown field,
#      a duplicate measure, a non-boolean suppressed column, an unknown report on unregister.
#   3. (rolled back) Guards: authenticator with a manager JWT and with no JWT gets 42501 on both RPCs;
#      an admin JWT and the deployment role (superuser, no JWT) register. web_anon cannot execute them.
#   4. NOTICEs: re-registering without a measure and a pinned axis that a stat card names, and
#      unregistering the report, each name the dashboard and widget.
#
# Usage:
#   ./tests/functional/v0-99-0-report-registry-test.sh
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
PASS=0; FAIL=0
pass() { echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1)); }
fail() { echo -e "  ${RED}FAIL${NC} $1"; FAIL=$((FAIL + 1)); }

HELPERS=$(cat <<'SQL'
CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text) TO PUBLIC;
SQL
)

# A small fact table, a registered dimension and an invoker report VIEW over them. The report JSON is kept
# in a temp table so each section can vary it with jsonb operators.
FIXTURE=$(cat <<'SQL'
CREATE TABLE public.rr_programs (
  id BIGSERIAL PRIMARY KEY,
  parent_id BIGINT REFERENCES public.rr_programs(id),
  display_name TEXT NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT TRUE
);
CREATE INDEX ON public.rr_programs(parent_id);
INSERT INTO public.rr_programs (id, parent_id, display_name) VALUES (1, NULL, 'Root'), (2, 1, 'Youth');
SELECT set_config('request.jwt.claims', '{}', true);
SELECT public.register_dimension('rr_program', 'Program', 'public', 'rr_programs', p_parent_column := 'parent_id');

CREATE VIEW public.rr_report WITH (security_invoker = true) AS
SELECT p.bucket_start AS period_start, 'month'::text AS bucket_kind, 1::bigint AS program_id,
       false AS all_programs, 3::bigint AS people, false AS people_suppressed, 7::bigint AS visits,
       'x'::text AS note
FROM public.report_periods('month', DATE '2026-01-01', DATE '2026-03-31') p;
GRANT SELECT ON public.rr_report TO web_anon, authenticated;

CREATE VIEW public.rr_owner_report AS SELECT * FROM public.rr_report;

CREATE TEMP TABLE rr_json (j jsonb);
GRANT SELECT ON rr_json TO PUBLIC;
INSERT INTO rr_json VALUES ($j${
  "report_key": "rr_test",
  "view_name": "rr_report",
  "display_name": "People served",
  "description": "People served by program",
  "grain_columns": ["period_start", "bucket_kind", "program_id", "all_programs"],
  "period_column": "period_start",
  "bucket_kind_column": "bucket_kind",
  "default_bucket_kind": "month",
  "default_comparison": "prior_period",
  "measures": [
    {"measure_key": "people", "column_name": "people", "display_name": "People", "additivity": "non_additive",
     "suppressed_column": "people_suppressed", "trend": "up_is_good"},
    {"measure_key": "visits", "column_name": "visits", "display_name": "Visits", "additivity": "additive",
     "unit_label": "visits"}
  ],
  "axes": [
    {"axis_key": "program", "column_name": "program_id", "display_name": "Program", "dimension_key": "rr_program",
     "all_values_column": "all_programs"}
  ]
}$j$);
SQL
)

# -----------------------------------------------------------------------------
echo -e "${BOLD}1. Register, replace and read (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<SQL
BEGIN;
$HELPERS
$FIXTURE

DO \$\$
DECLARE
  v_v0 timestamptz;
  v_v1 timestamptz;
  v_row record;
  v_j jsonb := (SELECT j FROM rr_json);
BEGIN
  SELECT version INTO v_v0 FROM public.schema_cache_versions WHERE cache_name = 'reports';
  PERFORM public.register_report_view(v_j);
  SELECT version INTO v_v1 FROM public.schema_cache_versions WHERE cache_name = 'reports';
  ASSERT v_v1 > v_v0, 'the reports version moves on register';

  SELECT * INTO v_row FROM metadata.report_views WHERE report_key = 'rr_test';
  ASSERT v_row.runs_as = 'invoker', 'runs_as is invoker for a security_invoker VIEW';
  ASSERT v_row.default_measure_key = 'people', 'the default measure is the first measure';
  ASSERT v_row.default_period = 'current' AND v_row.default_comparison = 'prior_period', 'defaults stored';
  ASSERT (SELECT count(*) FROM metadata.report_view_measures WHERE report_key = 'rr_test') = 2, 'two measures';
  ASSERT (SELECT rollup FROM metadata.report_view_axes WHERE report_key = 'rr_test') = 'includes_descendants',
    'a dimension axis rolls up by default';
  ASSERT (SELECT format || '/' || trend FROM metadata.report_view_measures WHERE measure_key = 'visits')
    = 'number/neutral', 'format and trend default';

  -- Idempotent re-run
  PERFORM public.register_report_view(v_j);
  ASSERT (SELECT count(*) FROM metadata.report_view_measures WHERE report_key = 'rr_test') = 2, 're-run keeps two measures';

  -- The client view
  SELECT * INTO v_row FROM public.schema_report_views WHERE report_key = 'rr_test';
  ASSERT v_row.display_name = 'People served', 'English label';
  ASSERT jsonb_path_query_array(v_row.measures, '\$[*].measure_key') = '["people", "visits"]', 'measures in order';
  ASSERT v_row.axes -> 0 ->> 'dimension_key' = 'rr_program', 'axis dimension';
  ASSERT v_row.missing_columns = '{}', 'no missing columns';

  -- Translated labels
  INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
    ('report_view', 'rr_test.display_name', 'es', 'Personas atendidas'),
    ('report_view_measure', 'rr_test.people.display_name', 'es', 'Personas'),
    ('report_view_axis', 'rr_test.program.display_name', 'es', 'Programa');
  PERFORM set_config('request.headers', '{"accept-language":"es"}', true);
  SELECT * INTO v_row FROM public.schema_report_views WHERE report_key = 'rr_test';
  ASSERT v_row.display_name = 'Personas atendidas', 'Spanish report label';
  ASSERT v_row.measures -> 0 ->> 'display_name' = 'Personas', 'Spanish measure label';
  ASSERT v_row.measures -> 1 ->> 'display_name' = 'Visits', 'untranslated measure falls back';
  ASSERT v_row.axes -> 0 ->> 'display_name' = 'Programa', 'Spanish axis label';
  PERFORM set_config('request.headers', '{"accept-language":"en"}', true);

  -- An owner VIEW records owner
  PERFORM public.register_report_view(v_j || '{"report_key": "rr_owner", "view_name": "rr_owner_report",
    "runs_as_reason": "test"}');
  ASSERT (SELECT runs_as FROM metadata.report_views WHERE report_key = 'rr_owner') = 'owner',
    'runs_as is owner for a definer VIEW';

  -- A money column registers as a money measure; the stat card reads it with ::numeric (issue #313)
  CREATE VIEW public.rr_money_report WITH (security_invoker = true) AS
    SELECT r.*, 1234.5::money AS spent FROM public.rr_report r;
  PERFORM public.register_report_view(v_j || '{"report_key": "rr_money", "view_name": "rr_money_report",
    "measures": [{"measure_key": "spent", "column_name": "spent", "display_name": "Spent",
                  "additivity": "additive", "format": "money"}]}');
  ASSERT (SELECT format || '/' || coalesce(unit_label, 'none') FROM metadata.report_view_measures
          WHERE report_key = 'rr_money') = 'money/none', 'a money column registers as a money measure';
  ASSERT (SELECT jsonb_agg(DISTINCT jsonb_typeof(to_jsonb(spent))) FROM public.rr_money_report) = '["string"]',
    'a money column is text in JSON';
  ASSERT (SELECT jsonb_agg(DISTINCT spent::numeric) FROM public.rr_money_report) = '[1234.50]',
    'the numeric cast gives the amount as a number';
  PERFORM public.unregister_report_view('rr_money');
  DROP VIEW public.rr_money_report;
  SELECT version INTO v_v1 FROM public.schema_cache_versions WHERE cache_name = 'reports';

  -- Replace with one measure
  v_v0 := v_v1;
  PERFORM public.register_report_view(jsonb_set(v_j, '{measures}', (v_j -> 'measures') - 1));
  SELECT version INTO v_v1 FROM public.schema_cache_versions WHERE cache_name = 'reports';
  ASSERT v_v1 > v_v0, 'the reports version moves on replace';
  ASSERT (SELECT array_agg(measure_key) FROM metadata.report_view_measures WHERE report_key = 'rr_test') = '{people}',
    'replace drops the measure';

  -- Unregister
  v_v0 := v_v1;
  PERFORM public.unregister_report_view('rr_owner');
  SELECT version INTO v_v1 FROM public.schema_cache_versions WHERE cache_name = 'reports';
  ASSERT v_v1 > v_v0, 'the reports version moves on unregister';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.report_view_measures WHERE report_key = 'rr_owner'), 'measures cascade';
END \$\$;

-- missing_columns after the VIEW loses a column (DROP + CREATE; CREATE OR REPLACE cannot drop one)
DROP VIEW public.rr_owner_report;
DROP VIEW public.rr_report;
CREATE VIEW public.rr_report WITH (security_invoker = true) AS
SELECT DATE '2026-01-01' AS period_start, 'month'::text AS bucket_kind, 1::bigint AS program_id,
       false AS all_programs, 3::bigint AS headcount, false AS people_suppressed;
DO \$\$
BEGIN
  ASSERT (SELECT missing_columns FROM public.schema_report_views WHERE report_key = 'rr_test') = '{people}',
    'missing_columns names the dropped measure column';
END \$\$;

-- Translation defaults and widget label translation
INSERT INTO metadata.dashboards (id, display_name) VALUES (990001, 'RR Dash');
INSERT INTO metadata.dashboard_widgets (id, dashboard_id, widget_type, config)
  VALUES (990011, 990001, 'stat_card', '{"report": "rr_test", "label": "Served this month"}');
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
  ('widget_config', 'dashboard.990001.widget.990011.label', 'es', 'Atendidas este mes');
DO \$\$
DECLARE
  v_keys text[];
BEGIN
  SELECT array_agg(source_type || ':' || source_key ORDER BY source_type || ':' || source_key COLLATE "C") INTO v_keys
  FROM public.get_translation_defaults()
  WHERE source_key LIKE 'rr_test.%' OR source_key = 'dashboard.990001.widget.990011.label';
  ASSERT v_keys = ARRAY['report_view:rr_test.description', 'report_view:rr_test.display_name',
    'report_view_axis:rr_test.program.display_name', 'report_view_measure:rr_test.people.display_name',
    'widget_config:dashboard.990001.widget.990011.label'], format('translation defaults: %s', v_keys);
  PERFORM set_config('request.headers', '{"accept-language":"es"}', true);
  ASSERT metadata.translate_widget_config('stat_card', 990001, 990011,
           '{"report": "rr_test", "label": "Served this month"}') ->> 'label' = 'Atendidas este mes',
    'stat card label translated';
  ASSERT metadata.translate_widget_config('stat_card', 990001, 990011, '{"report": "rr_test", "label": null}')
           = '{"report": "rr_test", "label": null}', 'a null label is left alone';
END \$\$;
ROLLBACK;
SQL
then pass "register, idempotent re-run, runs_as both ways, replace, unregister, labels, missing_columns, cache version"
else fail "register, replace and read (see the psql error above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}2. Refusals (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<SQL
BEGIN;
$HELPERS
$FIXTURE
CREATE TABLE public.rr_table (id int);

CREATE FUNCTION pg_temp.refused(p_change jsonb, p_label text) RETURNS void LANGUAGE plpgsql AS \$\$
BEGIN
  IF NOT pg_temp.expect_sqlstate(
       format('SELECT public.register_report_view(%L::jsonb)', (SELECT j FROM rr_json) || p_change), '22023') THEN
    RAISE EXCEPTION 'not refused with 22023: %', p_label;
  END IF;
END \$\$;

DO \$\$
DECLARE
  v_j jsonb := (SELECT j FROM rr_json);
BEGIN
  PERFORM pg_temp.refused('{"view_name": "rr_table"}', 'a table');
  PERFORM pg_temp.refused('{"view_name": "rr_nothing"}', 'no such view');
  PERFORM pg_temp.refused('{"period_column": "nope"}', 'missing period column');
  PERFORM pg_temp.refused('{"default_bucket_kind": "week"}', 'bad bucket kind');
  PERFORM pg_temp.refused('{"default_period": "next"}', 'bad default period');
  PERFORM pg_temp.refused('{"default_comparison": "yoy"}', 'bad comparison');
  PERFORM pg_temp.refused('{"default_measure_key": "nope"}', 'default measure not a measure');
  PERFORM pg_temp.refused('{"report_key": "Bad-Key"}', 'bad report key');
  PERFORM pg_temp.refused('{"colour": "red"}', 'unknown field');
  PERFORM pg_temp.refused('{"measures": []}', 'no measures');
  PERFORM pg_temp.refused('{"grain_columns": ["period_start", "bucket_kind", "program_id", "all_programs", "note"]}',
    'a grain column with no role');
  PERFORM pg_temp.refused('{"grain_columns": ["bucket_kind", "program_id", "all_programs"]}',
    'the period column outside the grain');
  PERFORM pg_temp.refused(jsonb_build_object('measures', (v_j -> 'measures') || (v_j -> 'measures' -> 0)),
    'a duplicate measure');
  PERFORM pg_temp.refused(jsonb_build_object('measures', jsonb_build_array(
    (v_j -> 'measures' -> 0) || '{"additivity": "sum"}')), 'bad additivity');
  PERFORM pg_temp.refused(jsonb_build_object('measures', jsonb_build_array(
    (v_j -> 'measures' -> 0) || '{"column_name": "nope"}')), 'missing measure column');
  PERFORM pg_temp.refused(jsonb_build_object('measures', jsonb_build_array(
    (v_j -> 'measures' -> 0) || '{"suppressed_column": "people"}')), 'a non-boolean suppressed column');
  PERFORM pg_temp.refused(jsonb_build_object('axes', jsonb_build_array(
    (v_j -> 'axes' -> 0) || '{"dimension_key": "rr_nothing"}')), 'an unregistered dimension');
  PERFORM pg_temp.refused(jsonb_build_object('axes', jsonb_build_array(
    (v_j -> 'axes' -> 0) || '{"rollup": "sum"}')), 'bad rollup');
  PERFORM pg_temp.refused(jsonb_build_object('axes', jsonb_build_array(
    (v_j -> 'axes' -> 0) || '{"all_values_column": "note"}')), 'a non-boolean all-values column');
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT public.register_report_view('[]')\$q\$, '22023'), 'an array is refused';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT public.unregister_report_view('rr_nothing')\$q\$, '22023'),
    'unregistering an unknown report is refused';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.report_views WHERE report_key = 'rr_test'), 'nothing was stored';
END \$\$;
ROLLBACK;
SQL
then pass "VIEW, column, enum, grain, default measure, dimension, field and duplicate refusals"
else fail "refusals (see the psql error above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}3. Guards (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<SQL
BEGIN;
$HELPERS
$FIXTURE
DO \$\$
BEGIN
  ASSERT NOT has_function_privilege('web_anon', 'public.register_report_view(jsonb)', 'EXECUTE'), 'web_anon register';
  ASSERT NOT has_function_privilege('web_anon', 'public.unregister_report_view(text)', 'EXECUTE'), 'web_anon unregister';
END \$\$;

-- Deployment role: superuser, no JWT
SELECT set_config('request.jwt.claims', '{}', true);
SELECT public.register_report_view((SELECT j FROM rr_json));

SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000f2","role":"authenticated","roles":["user","manager"]}', true);
DO \$\$
BEGIN
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT public.register_report_view((SELECT j FROM rr_json))\$q\$, '42501'),
    'a manager cannot register';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT public.unregister_report_view('rr_test')\$q\$, '42501'),
    'a manager cannot unregister';
  ASSERT (SELECT count(*) FROM public.schema_report_views WHERE report_key = 'rr_test') = 1, 'a manager reads the registry';
END \$\$;
SELECT set_config('request.jwt.claims', '{}', true);
DO \$\$
BEGIN
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT public.register_report_view((SELECT j FROM rr_json))\$q\$, '42501'),
    'authenticator without a JWT cannot register';
END \$\$;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","roles":["admin"]}', true);
SELECT public.register_report_view((SELECT j FROM rr_json) || '{"display_name": "By admin"}');
SELECT public.unregister_report_view('rr_test');
RESET ROLE;
SET LOCAL ROLE web_anon;
DO \$\$
BEGIN
  ASSERT (SELECT count(*) FROM public.schema_report_views) >= 0, 'web_anon reads the registry';
END \$\$;
ROLLBACK;
SQL
then pass "manager and no-JWT refused; admin JWT and deployment role register; web_anon reads only"
else fail "guards (see the psql error above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}4. NOTICEs for stat cards left behind (rolled back)${NC}"
# -----------------------------------------------------------------------------
OUT=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null 2>&1 <<SQL
BEGIN;
$FIXTURE
SELECT public.register_report_view((SELECT j FROM rr_json));
INSERT INTO metadata.dashboards (id, display_name) VALUES (990002, 'RR Impact');
INSERT INTO metadata.dashboard_widgets (id, dashboard_id, widget_type, config) VALUES
  (990021, 990002, 'stat_card', '{"report": "rr_test", "measure": "visits", "pins": {"program": 2}}'),
  (990022, 990002, 'stat_card', '{"report": "rr_test"}'),
  (990023, 990002, 'stat_card', '{"report": "other"}');
SELECT public.register_report_view(jsonb_set((SELECT j FROM rr_json), '{measures}', ((SELECT j FROM rr_json) -> 'measures') - 1)
  - 'axes' || '{"grain_columns": ["period_start", "bucket_kind"]}');
SELECT public.unregister_report_view('rr_test');
ROLLBACK;
SQL
)
EXPECT=(
  'NOTICE:  Report "rr_test" no longer has measure "visits", which dashboard "RR Impact" (id 990002) widget 990021 names'
  'NOTICE:  Report "rr_test" no longer has axis "program", which dashboard "RR Impact" (id 990002) widget 990021 pins'
  'NOTICE:  Report "rr_test" is unregistered, but dashboard "RR Impact" (id 990002) widget 990021 still names it'
  'NOTICE:  Report "rr_test" is unregistered, but dashboard "RR Impact" (id 990002) widget 990022 still names it'
)
MISSING=0
for line in "${EXPECT[@]}"; do
  if ! grep -qF "$line" <<<"$OUT"; then echo "    missing: $line"; MISSING=1; fi
done
if grep -q "990023" <<<"$OUT"; then echo "    a widget on another report was named"; MISSING=1; fi
if grep -q "ERROR" <<<"$OUT"; then echo "$OUT"; MISSING=1; fi
NOTICES=$(grep -c "NOTICE:  Report" <<<"$OUT")
if [ "$MISSING" -eq 0 ] && [ "$NOTICES" -eq 4 ]; then
  pass "dropped measure, dropped pin and unregister each name the dashboard and widget"
else
  fail "NOTICEs (got $NOTICES): $OUT"
fi

echo ""
echo -e "${BOLD}Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC}"
[ "$FAIL" -eq 0 ]
