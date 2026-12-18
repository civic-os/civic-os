-- Verify civic_os:v0-98-0-interface-keys on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- the helpers, closed to PUBLIC
SELECT 1 / COUNT(*) FROM pg_proc
WHERE oid = 'metadata._interface_key_rows(text,text,text,text,text[],oid,text,text)'::regprocedure AND NOT prosecdef;
SELECT 1 / (CASE WHEN metadata._interface_keys_ok('["a","b"]') AND NOT metadata._interface_keys_ok('["a","a"]') THEN 1 ELSE 0 END);
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'metadata._interface_key_rows(text,text,text,text,text[],oid,text,text)', 'EXECUTE') THEN 0 ELSE 1 END);

-- a declaration with keys parses; a table that does not exist gives one missing_table row
SELECT 1 / (CASE WHEN (
  SELECT array_agg(difference) FROM public.compare_interface(
    '{"elements":[{"element":"table","name":"public.v0_98_0_no_such_table","columns":[{"name":"status_id","keys":["a"],"keys_column":"k"}]},
                  {"element":"dimension","key":"v0_98_0_no_such_dimension","keys":["x"]}]}'::jsonb)
) = ARRAY['missing_dimension', 'missing_table'] THEN 1 ELSE 0 END);

-- assert_interface() words the new codes
SELECT 1 / COUNT(*) FROM pg_proc
WHERE oid = 'public.assert_interface(jsonb)'::regprocedure AND prosrc LIKE '%keys_unresolved%';

ROLLBACK;
