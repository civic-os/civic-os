-- Verify civic_os:v0-99-0-report-registry on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT report_key, view_name, grain_columns, period_column, runs_as, default_measure_key
FROM metadata.report_views WHERE FALSE;
SELECT report_key, measure_key, column_name, additivity, suppressed_column, trend
FROM metadata.report_view_measures WHERE FALSE;
SELECT report_key, axis_key, column_name, dimension_key, rollup, all_values_column, default_pin
FROM metadata.report_view_axes WHERE FALSE;
SELECT changed_at FROM metadata.reports_version WHERE singleton;

SELECT 'public.register_report_view(jsonb)'::regprocedure;
SELECT 'public.unregister_report_view(text)'::regprocedure;
SELECT report_key, measures, axes, missing_columns FROM public.schema_report_views WHERE FALSE;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.schema_cache_versions WHERE cache_name = 'reports') THEN
    RAISE EXCEPTION 'schema_cache_versions has no reports row';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid = 'public.schema_report_views'::regclass
                 AND 'security_invoker=true' = ANY (reloptions)) THEN
    RAISE EXCEPTION 'schema_report_views is not security_invoker';
  END IF;
  IF has_function_privilege('web_anon', 'public.register_report_view(jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'web_anon can execute register_report_view()';
  END IF;
END $$;

ROLLBACK;
