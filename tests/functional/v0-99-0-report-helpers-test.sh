#!/bin/bash
# =============================================================================
# Functional Test: v0-99-0 report helpers (issue #298)
# =============================================================================
#   1. (rolled back) Config keys and small-cell suppression
#      - report_min_cell_size defaults to 5 and fiscal_year_start_month to 1, in group reporting, not public.
#      - A minimum below 1, a month outside 1-12, and the same in default_value, raise check_violation.
#      - report_cell_suppressed(): NULL and 0 are shown, 1-4 hidden, 5 shown; a minimum of 1 shows every count;
#        a minimum of 10 hides 9. web_anon and authenticated can call it.
#   2. (rolled back) dimension_closure()
#      - A 3-level tree: every value with itself at depth 0 and each ancestor above it; retired values included.
#      - A flat dimension returns each value with itself; an unknown key raises 22023.
#      - A cycle made after dropping the parent guard is walked once and the call returns.
#      - RLS: a hidden parent cuts the path, a hidden value has no pairs; it runs as the caller.
#   3. (rolled back) report_periods()
#      - month, quarter, year and fiscal_year buckets, half-open, every bucket intersecting [from, to].
#      - A fiscal year starting in July; start month 1 equals the calendar year.
#      - Unknown kind, NULL input, from after to, a span of 100 years or more raise 22023.
#   4. (rolled back) Cost: a closure over a 1,111-value tree joined to 10,000 facts; prints the time.
#
# Usage:
#   ./tests/functional/v0-99-0-report-helpers-test.sh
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

# -----------------------------------------------------------------------------
echo -e "${BOLD}1. Config keys and small-cell suppression (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<SQL
BEGIN;
$HELPERS

DO \$\$
BEGIN
  ASSERT (SELECT default_value = '5' AND config_value IS NULL AND group_key = 'reporting' AND NOT is_public
          FROM metadata.instance_config WHERE config_key = 'report_min_cell_size'), 'report_min_cell_size seeded';
  ASSERT (SELECT default_value = '1' AND config_value IS NULL AND group_key = 'reporting' AND NOT is_public
          FROM metadata.instance_config WHERE config_key = 'fiscal_year_start_month'), 'fiscal_year_start_month seeded';
  ASSERT metadata.report_min_cell_size() = 5, 'the default minimum is 5';
  ASSERT metadata.fiscal_year_start_month() = 1, 'the default fiscal start is January';

  ASSERT pg_temp.expect_sqlstate(\$q\$UPDATE metadata.instance_config SET config_value = '0' WHERE config_key = 'report_min_cell_size'\$q\$, '23514'),
    'a minimum below 1 is refused';
  ASSERT pg_temp.expect_sqlstate(\$q\$UPDATE metadata.instance_config SET default_value = '-3' WHERE config_key = 'report_min_cell_size'\$q\$, '23514'),
    'a default minimum below 1 is refused';
  ASSERT pg_temp.expect_sqlstate(\$q\$UPDATE metadata.instance_config SET config_value = '13' WHERE config_key = 'fiscal_year_start_month'\$q\$, '23514'),
    'month 13 is refused';
  ASSERT pg_temp.expect_sqlstate(\$q\$UPDATE metadata.instance_config SET config_value = '0' WHERE config_key = 'fiscal_year_start_month'\$q\$, '23514'),
    'month 0 is refused';
  ASSERT pg_temp.expect_sqlstate(\$q\$UPDATE metadata.instance_config SET config_value = 'six' WHERE config_key = 'report_min_cell_size'\$q\$, '23514'),
    'a word is refused by the integer rule';

  ASSERT NOT public.report_cell_suppressed(NULL), 'NULL is not suppressed';
  ASSERT NOT public.report_cell_suppressed(0), 'zero is shown';
  ASSERT public.report_cell_suppressed(1) AND public.report_cell_suppressed(4), '1 to 4 are hidden';
  ASSERT NOT public.report_cell_suppressed(5), '5 is shown';
  ASSERT NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.report_cell_suppressed(bigint)'::regprocedure),
    'report_cell_suppressed runs as the caller';
  ASSERT has_function_privilege('web_anon', 'public.report_cell_suppressed(bigint)', 'EXECUTE'), 'web_anon can call it';
  ASSERT has_function_privilege('authenticated', 'public.report_cell_suppressed(bigint)', 'EXECUTE'), 'authenticated can call it';
END \$\$;

UPDATE metadata.instance_config SET config_value = ' 1 ' WHERE config_key = 'report_min_cell_size';
DO \$\$
BEGIN
  ASSERT (SELECT config_value FROM metadata.instance_config WHERE config_key = 'report_min_cell_size') = '1', 'stored trimmed';
  ASSERT NOT public.report_cell_suppressed(1), 'a minimum of 1 shows every count';
END \$\$;
UPDATE metadata.instance_config SET config_value = '10' WHERE config_key = 'report_min_cell_size';
UPDATE metadata.instance_config SET config_value = '7' WHERE config_key = 'fiscal_year_start_month';

SET LOCAL ROLE web_anon;
DO \$\$
BEGIN
  ASSERT public.report_cell_suppressed(9), 'web_anon reads the minimum through the definer reader';
  ASSERT NOT public.report_cell_suppressed(10), '10 is shown at a minimum of 10';
  ASSERT (SELECT bucket_start FROM public.report_periods('fiscal_year', DATE '2026-03-01', DATE '2026-03-01')) = DATE '2025-07-01',
    'web_anon reads the fiscal start month';
END \$\$;
RESET ROLE;

-- a blank value falls back to the default
UPDATE metadata.instance_config SET config_value = '' WHERE config_key = 'report_min_cell_size';
DO \$\$
BEGIN
  ASSERT metadata.report_min_cell_size() = 5, 'blank falls back to the default';
END \$\$;

ROLLBACK;
SQL
then pass "defaults, value checks, suppression at 5, 1 and 10, anonymous callers"
else fail "config keys and suppression (see the psql error above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}2. dimension_closure() (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<SQL
BEGIN;
$HELPERS
-- 'descendant>ancestor@depth' pairs, sorted
CREATE FUNCTION pg_temp.pairs(p_key text) RETURNS text LANGUAGE sql AS \$\$
  SELECT coalesce(string_agg(descendant_id || '>' || ancestor_id || '@' || depth, ' '
                             ORDER BY descendant_id, depth), '')
  FROM public.dimension_closure(p_key)
\$\$;
GRANT EXECUTE ON FUNCTION pg_temp.pairs(text) TO PUBLIC;

-- programs: 1 Root > 2 Youth > 3 Tutoring; 1 Root > 4 Adult (retired) > 5 Literacy
CREATE TABLE public.dc_programs (
  id BIGSERIAL PRIMARY KEY,
  parent_id BIGINT REFERENCES public.dc_programs(id),
  display_name TEXT NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT TRUE
);
CREATE INDEX ON public.dc_programs(parent_id);
INSERT INTO public.dc_programs (id, parent_id, display_name, is_active) VALUES
  (1, NULL, 'Root', TRUE), (2, 1, 'Youth', TRUE), (3, 2, 'Tutoring', TRUE), (4, 1, 'Adult', FALSE), (5, 4, 'Literacy', TRUE);
CREATE TABLE public.dc_sites (id BIGSERIAL PRIMARY KEY, display_name TEXT NOT NULL, is_active BOOLEAN NOT NULL DEFAULT TRUE);
INSERT INTO public.dc_sites (id, display_name) VALUES (1, 'Site A'), (2, 'Site B');

SELECT set_config('request.jwt.claims', '{}', true);
SELECT public.register_dimension('dc_program', 'Program', 'public', 'dc_programs', p_parent_column := 'parent_id');
SELECT public.register_dimension('dc_site', 'Site', 'public', 'dc_sites');

DO \$\$
BEGIN
  ASSERT pg_temp.pairs('dc_program') = '1>1@0 2>2@0 2>1@1 3>3@0 3>2@1 3>1@2 4>4@0 4>1@1 5>5@0 5>4@1 5>1@2',
    'each value with itself and every ancestor; retired Adult included';
  ASSERT pg_temp.pairs('dc_site') = '1>1@0 2>2@0', 'a flat dimension pairs each value with itself';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT * FROM public.dimension_closure('dc_nope')\$q\$, '22023'), 'an unknown dimension';
  ASSERT NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.dimension_closure(text)'::regprocedure), 'runs as the caller';
  ASSERT has_function_privilege('web_anon', 'public.dimension_closure(text)', 'EXECUTE'), 'web_anon can call it';
  ASSERT has_function_privilege('authenticated', 'public.dimension_closure(text)', 'EXECUTE'), 'authenticated can call it';
END \$\$;

-- a cycle made after dropping the parent guard: 1 > 2 > 3 > 1
DROP TRIGGER tree_parent_guard ON public.dc_programs;
UPDATE public.dc_programs SET parent_id = 3 WHERE id = 1;
DO \$\$
BEGIN
  ASSERT (SELECT count(*) FROM public.dimension_closure('dc_program') WHERE descendant_id = 3) = 3,
    'a cycle is walked once: 3 reaches 3, 2 and 1';
  ASSERT (SELECT count(*) FROM public.dimension_closure('dc_program') WHERE descendant_id = 5) = 5,
    'below the cycle: 5, 4, 1, 3, 2';
END \$\$;
UPDATE public.dc_programs SET parent_id = NULL WHERE id = 1;

-- RLS: authenticated cannot read Adult (4)
ALTER TABLE public.dc_programs ENABLE ROW LEVEL SECURITY;
CREATE POLICY dc_hide_adult ON public.dc_programs FOR SELECT TO authenticated USING (id <> 4);
GRANT SELECT ON public.dc_programs TO authenticated;
SET LOCAL ROLE authenticated;
DO \$\$
BEGIN
  ASSERT pg_temp.pairs('dc_program') = '1>1@0 2>2@0 2>1@1 3>3@0 3>2@1 3>1@2 5>5@0',
    'Adult has no pairs and cuts Literacy''s path';
END \$\$;
RESET ROLE;

ROLLBACK;
SQL
then pass "pairs at every depth, retired values, flat and unknown dimensions, cycles, RLS cut"
else fail "dimension_closure (see the psql error above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}3. report_periods() (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<SQL
BEGIN;
$HELPERS
-- 'start..end' buckets, in order
CREATE FUNCTION pg_temp.buckets(p_kind text, p_from date, p_to date) RETURNS text LANGUAGE sql AS \$\$
  SELECT coalesce(string_agg(bucket_start || '..' || bucket_end, ' ' ORDER BY bucket_start), '')
  FROM public.report_periods(p_kind, p_from, p_to)
\$\$;

DO \$\$
BEGIN
  ASSERT pg_temp.buckets('month', '2026-01-15', '2026-03-01') = '2026-01-01..2026-02-01 2026-02-01..2026-03-01 2026-03-01..2026-04-01',
    'every month the range touches, half-open';
  ASSERT pg_temp.buckets('month', '2026-01-31', '2026-02-28') = '2026-01-01..2026-02-01 2026-02-01..2026-03-01',
    'no end-of-month drift';
  ASSERT pg_temp.buckets('quarter', '2026-02-10', '2026-07-01') = '2026-01-01..2026-04-01 2026-04-01..2026-07-01 2026-07-01..2026-10-01',
    'quarters';
  ASSERT pg_temp.buckets('year', '2025-12-31', '2026-01-01') = '2025-01-01..2026-01-01 2026-01-01..2027-01-01', 'years';
  ASSERT pg_temp.buckets('fiscal_year', '2026-03-01', '2026-08-01') = pg_temp.buckets('year', '2026-03-01', '2026-08-01'),
    'fiscal start 1 is the calendar year';
  ASSERT (SELECT bool_and(bucket_kind = 'quarter') FROM public.report_periods('quarter', '2026-01-01', '2026-12-31')), 'bucket_kind echoed';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT * FROM public.report_periods('week', '2026-01-01', '2026-02-01')\$q\$, '22023'), 'unknown kind';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT * FROM public.report_periods('month', NULL, '2026-02-01')\$q\$, '22023'), 'NULL from';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT * FROM public.report_periods(NULL, '2026-01-01', '2026-02-01')\$q\$, '22023'), 'NULL kind';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT * FROM public.report_periods('month', '2026-03-01', '2026-02-01')\$q\$, '22023'), 'from after to';
  ASSERT pg_temp.expect_sqlstate(\$q\$SELECT * FROM public.report_periods('year', '1926-01-01', '2026-01-01')\$q\$, '22023'), '100 years';
  ASSERT (SELECT count(*) FROM public.report_periods('year', '1926-01-02', '2026-01-01')) = 101, 'just under 100 years';
  ASSERT NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.report_periods(text, date, date)'::regprocedure), 'runs as the caller';
END \$\$;

UPDATE metadata.instance_config SET config_value = '7' WHERE config_key = 'fiscal_year_start_month';
DO \$\$
BEGIN
  ASSERT pg_temp.buckets('fiscal_year', '2026-03-01', '2026-08-01') = '2025-07-01..2026-07-01 2026-07-01..2027-07-01',
    'a July fiscal year: March is in FY starting 2025, August in FY starting 2026';
  ASSERT pg_temp.buckets('fiscal_year', '2026-07-01', '2026-07-01') = '2026-07-01..2027-07-01', 'the first day of a fiscal year';
  ASSERT pg_temp.buckets('fiscal_year', '2026-06-30', '2026-06-30') = '2025-07-01..2026-07-01', 'the last day of a fiscal year';
END \$\$;

ROLLBACK;
SQL
then pass "month, quarter, year and fiscal-year buckets, July fiscal years, input errors"
else fail "report_periods (see the psql error above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}4. Cost of a closure rollup (rolled back)${NC}"
# -----------------------------------------------------------------------------
MS=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -Atq <<'SQL'
BEGIN;
CREATE TABLE public.dc_cost (
  id BIGSERIAL PRIMARY KEY,
  parent_id BIGINT REFERENCES public.dc_cost(id),
  display_name TEXT NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT TRUE
);
CREATE INDEX ON public.dc_cost(parent_id);
-- 1 root, 10 programs, 100 subprograms, 1,000 leaves
INSERT INTO public.dc_cost (id, parent_id, display_name) VALUES (1, NULL, 'Root');
INSERT INTO public.dc_cost (id, parent_id, display_name) SELECT g, 1, 'P' || g FROM generate_series(2, 11) g;
INSERT INTO public.dc_cost (id, parent_id, display_name) SELECT g, 2 + (g % 10), 'S' || g FROM generate_series(12, 111) g;
INSERT INTO public.dc_cost (id, parent_id, display_name) SELECT g, 12 + (g % 100), 'L' || g FROM generate_series(112, 1111) g;
SELECT set_config('request.jwt.claims', '{}', true) \g /dev/null
SELECT public.register_dimension('dc_cost', 'Cost', 'public', 'dc_cost', p_parent_column := 'parent_id') \g /dev/null
CREATE TEMP TABLE dc_cost_facts AS SELECT g AS id, 112 + (g % 1000) AS program_id, g % 700 AS person_id FROM generate_series(1, 10000) g;
DO $$
DECLARE
  v_start timestamptz := clock_timestamp();
  v_root bigint;
BEGIN
  SELECT count(DISTINCT f.person_id) INTO v_root
  FROM dc_cost_facts f JOIN public.dimension_closure('dc_cost') c ON c.descendant_id = f.program_id
  WHERE c.ancestor_id = 1;
  IF v_root <> 700 THEN
    RAISE EXCEPTION 'expected 700 people at the root, got %', v_root;
  END IF;
  PERFORM count(*) FROM (
    SELECT c.ancestor_id, count(DISTINCT f.person_id)
    FROM dc_cost_facts f JOIN public.dimension_closure('dc_cost') c ON c.descendant_id = f.program_id
    GROUP BY c.ancestor_id) x;
  PERFORM set_config('dc.ms', round(extract(epoch FROM clock_timestamp() - v_start) * 1000)::text, true);
END $$;
SELECT current_setting('dc.ms');
ROLLBACK;
SQL
)
if [[ "$MS" =~ ^[0-9]+$ ]]; then
  pass "10,000 facts rolled up a 1,111-value tree (unduplicated at every level) in ${MS} ms"
else
  fail "the cost run did not finish: $MS"
fi

echo ""
echo -e "${BOLD}Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC}"
[ "$FAIL" -eq 0 ]
