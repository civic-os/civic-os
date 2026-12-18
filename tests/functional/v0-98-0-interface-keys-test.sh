#!/bin/bash
# =============================================================================
# Functional Test: v0-98-0 keys in interface declarations (issue #234)
# =============================================================================
# Covers:
#   - a table column's "keys" are looked up through its live foreign key: Status and Category columns in
#     metadata.statuses / metadata.categories scoped by the column's type in metadata.properties, a registered
#     dimension's external_id column, and any other lookup table through "keys_column";
#   - missing_key (error) per missing key, inactive_key (info) for a dimension value that is only inactive,
#     keys_unresolved (error) when there is no foreign key, no status type, no key column, or no SELECT;
#     extra live values are ignored; a missing table or column reports only that;
#   - dimension elements take "keys", checked against the registry's external_id column;
#   - rows RLS hides read as missing (invoker rights);
#   - malformed "keys" and "keys_column" raise 22023;
#   - assert_interface() raises 55000 naming the missing key, and passes on inactive keys alone.
#
# All fixtures are created inside one transaction that is rolled back.
#
# Usage:
#   ./tests/functional/v0-98-0-interface-keys-test.sh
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

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
INSERT INTO metadata.status_types (entity_type) VALUES ('ik_request'), ('ik_other');
INSERT INTO metadata.statuses (entity_type, display_name, status_key) VALUES
  ('ik_request', 'Approved', 'approved'), ('ik_request', 'Paid', 'paid'), ('ik_request', 'Draft', 'draft'),
  ('ik_other', 'Rejected', 'rejected');
INSERT INTO metadata.category_groups (entity_type) VALUES ('ik_kind');
INSERT INTO metadata.categories (entity_type, display_name, category_key) VALUES ('ik_kind', 'Urgent', 'urgent');

CREATE TABLE public.ik_programs (
  id BIGSERIAL PRIMARY KEY,
  display_name TEXT NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  code TEXT
);
INSERT INTO public.ik_programs (display_name, is_active, code) VALUES
  ('Youth', true, 'youth'), ('Retired', false, 'retired'), ('Teens', true, 'teens'), ('Teens (old)', false, 'teens');
CREATE TABLE public.ik_sites (id BIGSERIAL PRIMARY KEY, display_name TEXT NOT NULL, is_active BOOLEAN NOT NULL DEFAULT TRUE);
CREATE TABLE public.ik_funds (id BIGSERIAL PRIMARY KEY, fund_code TEXT NOT NULL);
INSERT INTO public.ik_funds (fund_code) VALUES ('general'), ('restricted');
CREATE SCHEMA ik_private;
CREATE TABLE ik_private.codes (id BIGSERIAL PRIMARY KEY, code TEXT NOT NULL);
INSERT INTO ik_private.codes (code) VALUES ('a');
GRANT SELECT ON ik_private.codes TO authenticated;

CREATE TABLE public.ik_requests (
  id BIGSERIAL PRIMARY KEY,
  status_id INT REFERENCES metadata.statuses(id),
  kind_id INT REFERENCES metadata.categories(id),
  program_id BIGINT REFERENCES public.ik_programs(id),
  fund_id BIGINT REFERENCES public.ik_funds(id),
  untyped_status_id INT REFERENCES metadata.statuses(id),
  private_id BIGINT REFERENCES ik_private.codes(id),
  loose_id BIGINT
);
CREATE INDEX ON public.ik_requests(status_id);
CREATE INDEX ON public.ik_requests(kind_id);
CREATE INDEX ON public.ik_requests(program_id);
CREATE INDEX ON public.ik_requests(fund_id);
CREATE INDEX ON public.ik_requests(untyped_status_id);
CREATE INDEX ON public.ik_requests(private_id);
GRANT SELECT ON public.ik_programs, public.ik_sites, public.ik_requests TO authenticated;

INSERT INTO metadata.properties (table_name, column_name, status_entity_type) VALUES ('ik_requests', 'status_id', 'ik_request');
INSERT INTO metadata.properties (table_name, column_name, category_entity_type) VALUES ('ik_requests', 'kind_id', 'ik_kind');

SELECT public.register_dimension('ik_program', 'Program', 'public', 'ik_programs', p_external_id_column := 'code');
SELECT public.register_dimension('ik_site', 'Site', 'public', 'ik_sites');

-- ---------------------------------------------------------------------------
-- 1. Status and Category columns
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"status_id","type":"integer","keys":["approved","paid"]},
      {"name":"kind_id","keys":["urgent"]}]}]}') = '{}',
    'present status and category keys give no rows, and extra live values (draft) are ignored';

  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"status_id","keys":["rejected","approved","closed"]}]}]}')
    = ARRAY['missing_key:status_id:closed', 'missing_key:status_id:rejected'],
    'one missing_key per missing key, ordered by key; a key of another status type does not count';

  ASSERT (SELECT severity || '|' || actual FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"status_id","keys":["closed"]}]}]}')) = 'error|no row in metadata.statuses.status_key for status ik_request',
    'missing_key is an error naming the table, key column and status type';

  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"kind_id","keys":["routine"]}]}]}') = ARRAY['missing_key:kind_id:routine'],
    'a missing category key';

  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"untyped_status_id","keys":["approved"]}]}]}') = ARRAY['keys_unresolved:untyped_status_id:keys approved'],
    'a status column with no status type in metadata.properties cannot be checked';
END $$;

-- ---------------------------------------------------------------------------
-- 2. Dimension and plain lookup columns
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"program_id","keys":["youth","retired","teens","ghost"]}]}]}')
    = ARRAY['inactive_key:program_id:retired', 'missing_key:program_id:ghost'],
    'a dimension column checks external ids; inactive only is info; one active row of a key is enough';
  ASSERT (SELECT severity FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"program_id","keys":["retired"]}]}]}')) = 'info', 'inactive_key is info';

  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"fund_id","keys":["general","endowment"],"keys_column":"fund_code"}]}]}') = ARRAY['missing_key:fund_id:endowment'],
    'keys_column names the key column of any other lookup table';
  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"fund_id","keys":["general"]}]}]}') = ARRAY['keys_unresolved:fund_id:keys general'],
    'without keys_column a plain lookup cannot be checked';
  ASSERT (SELECT actual FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"fund_id","keys":["general"],"keys_column":"code"}]}]}')) = 'public.ik_funds has no column code',
    'a keys_column the table lacks is named';
  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"program_id","keys":["Youth"],"keys_column":"display_name"}]}]}') = '{}',
    'keys_column overrides the dimension external_id column';

  ASSERT (SELECT difference || '|' || actual FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"loose_id","keys":["x"]}]}]}')) = 'keys_unresolved|the column has no foreign key',
    'a column with no foreign key cannot be checked';

  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"gone_id","keys":["x"]}]}]}') = ARRAY['missing_column:gone_id:column'],
    'a missing column reports only that';
  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_nothing","columns":[
      {"name":"status_id","keys":["x"]}]}]}') = ARRAY['missing_table::table'],
    'a missing table reports only that';
END $$;

-- ---------------------------------------------------------------------------
-- 3. Dimension elements
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT pg_temp.diffs('{"elements":[{"element":"dimension","key":"ik_program","keys":["youth","retired","ghost"]}]}')
    = ARRAY['inactive_key:external_id:retired', 'missing_key:external_id:ghost'],
    'dimension keys check the registry external_id column';
  ASSERT (SELECT difference || '|' || actual FROM public.compare_interface('{"elements":[{"element":"dimension","key":"ik_site","keys":["main"]}]}'))
    = 'keys_unresolved|the dimension has no external_id column',
    'a dimension without an external_id column cannot be checked';
  ASSERT pg_temp.diffs('{"elements":[{"element":"dimension","key":"ik_none","keys":["main"]}]}') = ARRAY['missing_dimension::registered'],
    'an unregistered dimension reports only that';
END $$;

-- ---------------------------------------------------------------------------
-- 4. Malformed declarations (22023)
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_bad TEXT;
BEGIN
  FOREACH v_bad IN ARRAY ARRAY[
    '{"name":"status_id","keys":"approved"}',
    '{"name":"status_id","keys":[]}',
    '{"name":"status_id","keys":["a","a"]}',
    '{"name":"status_id","keys":[" "]}',
    '{"name":"status_id","keys":[1]}',
    '{"name":"status_id","keys":null}',
    '{"name":"fund_id","keys_column":"fund_code"}',
    '{"name":"fund_id","keys":["a"],"keys_column":""}',
    '{"name":"fund_id","keys":["a"],"keys_column":3}'
  ] LOOP
    ASSERT pg_temp.expect_sqlstate(format($q$SELECT * FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_requests","columns":[%s]}]}')$q$, v_bad), '22023'),
      format('malformed column %s raises 22023', v_bad);
  END LOOP;
  ASSERT pg_temp.expect_sqlstate($q$SELECT * FROM public.compare_interface('{"elements":[{"element":"dimension","key":"ik_program","keys":["a",""]}]}')$q$, '22023'),
    'malformed dimension keys raise 22023';
  ASSERT pg_temp.expect_sqlstate($q$SELECT * FROM public.compare_interface('{"elements":[{"element":"dimension","key":"ik_program","keys_column":"code"}]}')$q$, '22023'),
    'dimension elements take no keys_column';
  ASSERT pg_temp.expect_sqlstate($q$SELECT * FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_nothing","columns":[{"name":"x","keys":[]}]}]}')$q$, '22023'),
    'a malformed declaration raises even when the table is missing';
END $$;

-- ---------------------------------------------------------------------------
-- 5. assert_interface()
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_detail TEXT;
  v_raised BOOLEAN := false;
BEGIN
  BEGIN
    PERFORM public.assert_interface('{"template":"ik","elements":[{"element":"table","name":"public.ik_requests","source":"ik.sql","columns":[
      {"name":"status_id","keys":["approved","closed"]},{"name":"loose_id","keys":["x"]}]}]}');
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
    v_raised := true;
  END;
  ASSERT v_raised, 'assert_interface() raises 55000 on a missing key';
  ASSERT v_detail LIKE '%public.ik_requests.status_id: key closed is missing (no row in metadata.statuses.status_key for status ik_request) (required by ik.sql)%',
    format('the DETAIL names the missing key: %s', v_detail);
  ASSERT v_detail LIKE '%public.ik_requests.loose_id: cannot check keys x: the column has no foreign key (required by ik.sql)%',
    format('and the unresolved lookup: %s', v_detail);

  PERFORM public.assert_interface('{"elements":[{"element":"dimension","key":"ik_program","keys":["retired"]}]}');
END $$;

-- ---------------------------------------------------------------------------
-- 6. Invoker rights: column privileges and RLS
-- ---------------------------------------------------------------------------
REVOKE ALL ON public.ik_funds FROM authenticated;
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT (SELECT difference || '|' || actual FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"fund_id","keys":["general"],"keys_column":"fund_code"}]}]}')) = 'keys_unresolved|no SELECT on public.ik_funds.fund_code',
    'a caller without SELECT on the key column gets keys_unresolved, never an error';
  ASSERT (SELECT difference || '|' || actual FROM public.compare_interface('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"private_id","keys":["a"],"keys_column":"code"}]}]}')) = 'keys_unresolved|no USAGE on schema ik_private',
    'a caller without USAGE on the key table''s schema gets keys_unresolved, even with SELECT on the table';
  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"status_id","keys":["approved"]}]}]}') = '{}',
    'signed-in callers read statuses';
END $$;
RESET ROLE;

GRANT SELECT ON public.ik_funds TO authenticated;
ALTER TABLE public.ik_funds ENABLE ROW LEVEL SECURITY;
CREATE POLICY ik_funds_general ON public.ik_funds FOR SELECT TO authenticated USING (fund_code = 'general');
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT pg_temp.diffs('{"elements":[{"element":"table","name":"public.ik_requests","columns":[
      {"name":"fund_id","keys":["general","restricted"],"keys_column":"fund_code"}]}]}') = ARRAY['missing_key:fund_id:restricted'],
    'a row RLS hides from the caller reads as missing';
END $$;
RESET ROLE;

-- web_anon cannot run the comparison or the helpers
DO $$
BEGIN
  ASSERT NOT has_function_privilege('web_anon', 'public.compare_interface(jsonb)', 'EXECUTE'), 'web_anon cannot compare';
  ASSERT NOT has_function_privilege('web_anon', 'metadata._interface_key_rows(text,text,text,text,text[],oid,text,text)', 'EXECUTE'),
    'web_anon cannot run the lookup helper';
  ASSERT NOT has_function_privilege('web_anon', 'metadata._interface_keys_ok(jsonb)', 'EXECUTE'),
    'web_anon cannot run the shape helper';
END $$;

ROLLBACK;
SQL
then
  echo "PASS: v0-98-0 interface keys"
else
  echo "FAIL: v0-98-0 interface keys"
  exit 1
fi
