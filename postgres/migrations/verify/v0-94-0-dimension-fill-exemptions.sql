-- Verify civic_os:v0-94-0-dimension-fill-exemptions on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT dimension_key, table_schema, table_name, column_name, created_at, updated_at
FROM metadata.dimension_fill_exemptions WHERE FALSE;
SELECT 'public.set_dimension_fill_exempt(text, name, name, name, boolean)'::regprocedure;
SELECT 'metadata._install_dimension_fill(text, name, name, name)'::regprocedure;
SELECT 'metadata._drop_dimension_fill(text, name, name, name)'::regprocedure;
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'public.set_dimension_fill_exempt(text, name, name, name, boolean)', 'EXECUTE')
                 THEN 0 ELSE 1 END);
SELECT fill_exempt_columns, missing_columns FROM public.schema_dimensions WHERE FALSE;
SELECT 1 / COUNT(*) FROM pg_class
WHERE oid = 'public.schema_dimensions'::regclass AND reloptions @> ARRAY['security_invoker=true'];
SELECT 1 / (CASE WHEN has_table_privilege('web_anon', 'public.schema_dimensions', 'SELECT') THEN 1 ELSE 0 END);
SELECT 1 / (CASE WHEN pg_get_functiondef('public.register_dimension(text, text, name, name, name, name, name, name, name, bigint, boolean, integer, name)'::regprocedure)
                      LIKE '%dimension_fill_exemptions%' THEN 1 ELSE 0 END);

ROLLBACK;
