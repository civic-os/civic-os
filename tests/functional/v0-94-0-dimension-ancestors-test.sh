#!/bin/bash
# =============================================================================
# Functional Test: v0-94-0 dimension_ancestors() (issue #229)
# =============================================================================
#   1. (rolled back)
#      - A 3-level tree: a leaf returns itself, its parent and the root at distances 0, 1, 2 with their parents,
#        nearest first; the root returns itself with parent_id NULL.
#      - A retired ancestor is included.
#      - A flat dimension returns the value alone (distance 0, parent_id NULL); a missing value returns no rows;
#        an unknown dimension raises 22023.
#      - A cycle made after dropping the parent guard is walked once and the call returns.
#      - RLS: as authenticated, a parent the caller cannot read stops the walk, and the last row's parent_id
#        names it; web_anon and authenticated can execute the function, and it runs as the caller.
#   2. (rolled back) Cost: 1,000 rows rolled up with one LATERAL call each, on a 3-level tree; prints the time.
#
# Usage:
#   ./tests/functional/v0-94-0-dimension-ancestors-test.sh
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

# -----------------------------------------------------------------------------
echo -e "${BOLD}1. Paths, flat and missing values, cycles and RLS (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<'SQL'
BEGIN;

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;
-- 'value:distance:parent' rows, nearest first
CREATE FUNCTION pg_temp.path(p_key text, p_id bigint) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(value_id || ':' || distance || ':' || coalesce(parent_id::text, '-'), ' '
                             ORDER BY distance), '')
  FROM public.dimension_ancestors(p_key, p_id)
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text), pg_temp.path(text, bigint) TO PUBLIC;

-- programs: 1 Root > 2 Youth > 3 Tutoring; 4 Adult (retired) > 5 Literacy
CREATE TABLE public.da_programs (
  id BIGSERIAL PRIMARY KEY,
  parent_id BIGINT REFERENCES public.da_programs(id),
  display_name TEXT NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT TRUE
);
CREATE INDEX ON public.da_programs(parent_id);
INSERT INTO public.da_programs (id, parent_id, display_name, is_active) VALUES
  (1, NULL, 'Root', TRUE), (2, 1, 'Youth', TRUE), (3, 2, 'Tutoring', TRUE), (4, 1, 'Adult', FALSE), (5, 4, 'Literacy', TRUE);
CREATE TABLE public.da_sites (id BIGSERIAL PRIMARY KEY, display_name TEXT NOT NULL, is_active BOOLEAN NOT NULL DEFAULT TRUE);
INSERT INTO public.da_sites (id, display_name) VALUES (1, 'Site A');

SELECT set_config('request.jwt.claims', '{}', true);
SELECT public.register_dimension('da_program', 'Program', 'public', 'da_programs', p_parent_column := 'parent_id');
SELECT public.register_dimension('da_site', 'Site', 'public', 'da_sites');

DO $$
BEGIN
  ASSERT pg_temp.path('da_program', 3) = '3:0:2 2:1:1 1:2:-', 'a leaf, its parent and the root, nearest first';
  ASSERT pg_temp.path('da_program', 1) = '1:0:-', 'the root alone, with no parent';
  ASSERT pg_temp.path('da_program', 5) = '5:0:4 4:1:1 1:2:-', 'a retired ancestor is included';
  ASSERT pg_temp.path('da_site', 1) = '1:0:-', 'a flat dimension returns the value alone';
  ASSERT pg_temp.path('da_program', 999) = '', 'a missing value returns no rows';
  ASSERT pg_temp.path('da_site', 999) = '', 'a missing flat value returns no rows';
  ASSERT pg_temp.expect_sqlstate($q$SELECT * FROM public.dimension_ancestors('da_nope', 1)$q$, '22023'), 'an unknown dimension';
  ASSERT NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.dimension_ancestors(text, bigint)'::regprocedure),
    'runs as the caller';
  ASSERT has_function_privilege('web_anon', 'public.dimension_ancestors(text, bigint)', 'EXECUTE'), 'web_anon can call it';
  ASSERT has_function_privilege('authenticated', 'public.dimension_ancestors(text, bigint)', 'EXECUTE'), 'authenticated can call it';
END $$;

-- a cycle made after dropping the parent guard: 1 > 2 > 3 > 1
DROP TRIGGER tree_parent_guard ON public.da_programs;
UPDATE public.da_programs SET parent_id = 3 WHERE id = 1;
DO $$
BEGIN
  ASSERT pg_temp.path('da_program', 3) = '3:0:2 2:1:1 1:2:3', 'a cycle is walked once and the call returns';
END $$;
UPDATE public.da_programs SET parent_id = NULL WHERE id = 1;

-- RLS: authenticated cannot read Youth (2)
ALTER TABLE public.da_programs ENABLE ROW LEVEL SECURITY;
CREATE POLICY da_hide_youth ON public.da_programs FOR SELECT TO authenticated USING (id <> 2);
GRANT SELECT ON public.da_programs TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT pg_temp.path('da_program', 3) = '3:0:2', 'a hidden parent stops the walk; parent_id names the cut';
  ASSERT pg_temp.path('da_program', 5) = '5:0:4 4:1:1 1:2:-', 'a path without hidden rows is complete';
  ASSERT pg_temp.path('da_program', 2) = '', 'a hidden value returns no rows';
END $$;
RESET ROLE;

ROLLBACK;
SQL
then pass "paths nearest first, retired ancestors, flat and missing values, unknown key, cycles, RLS cut"
else fail "paths, flat and missing values, cycles and RLS (see the psql error above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}2. Cost of 1,000 LATERAL calls (rolled back)${NC}"
# -----------------------------------------------------------------------------
MS=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -Atq <<'SQL'
BEGIN;
CREATE TABLE public.da_cost_programs (
  id BIGSERIAL PRIMARY KEY,
  parent_id BIGINT REFERENCES public.da_cost_programs(id),
  display_name TEXT NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT TRUE
);
CREATE INDEX ON public.da_cost_programs(parent_id);
-- 1 root, 10 programs, 100 leaves
INSERT INTO public.da_cost_programs (id, parent_id, display_name) VALUES (1, NULL, 'Root');
INSERT INTO public.da_cost_programs (id, parent_id, display_name) SELECT g, 1, 'P' || g FROM generate_series(2, 11) g;
INSERT INTO public.da_cost_programs (id, parent_id, display_name) SELECT g, 2 + (g % 10), 'L' || g FROM generate_series(12, 111) g;
SELECT set_config('request.jwt.claims', '{}', true) \g /dev/null
SELECT public.register_dimension('da_cost', 'Cost', 'public', 'da_cost_programs', p_parent_column := 'parent_id') \g /dev/null
CREATE TEMP TABLE da_cost_rows AS SELECT g AS id, 12 + (g % 100) AS program_id FROM generate_series(1, 1000) g;
DO $$
DECLARE
  v_start timestamptz := clock_timestamp();
  v_rows bigint;
BEGIN
  SELECT count(*) INTO v_rows FROM da_cost_rows r CROSS JOIN LATERAL public.dimension_ancestors('da_cost', r.program_id) a;
  IF v_rows <> 3000 THEN
    RAISE EXCEPTION 'expected 3000 rolled-up rows, got %', v_rows;
  END IF;
  PERFORM set_config('da.ms', round(extract(epoch FROM clock_timestamp() - v_start) * 1000)::text, true);
END $$;
SELECT current_setting('da.ms');
ROLLBACK;
SQL
)
if [[ "$MS" =~ ^[0-9]+$ ]]; then
  pass "1,000 rows rolled up a 3-level tree (3,000 rows) in ${MS} ms"
else
  fail "the cost run did not finish: $MS"
fi

echo ""
echo -e "${BOLD}Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC}"
[ "$FAIL" -eq 0 ]
