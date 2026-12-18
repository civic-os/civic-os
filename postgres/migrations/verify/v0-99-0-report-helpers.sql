-- Verify civic_os:v0-99-0-report-helpers on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT 'public.dimension_closure(text)'::regprocedure;
SELECT 'public.report_periods(text, date, date)'::regprocedure;
SELECT 'public.report_cell_suppressed(bigint)'::regprocedure;
SELECT 'metadata.report_min_cell_size()'::regprocedure;
SELECT 'metadata.fiscal_year_start_month()'::regprocedure;
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'public.report_periods(text, date, date)', 'EXECUTE')
                  AND has_function_privilege('web_anon', 'public.dimension_closure(text)', 'EXECUTE')
                  AND has_function_privilege('web_anon', 'public.report_cell_suppressed(bigint)', 'EXECUTE')
                 THEN 1 ELSE 0 END);
SELECT 1 / (CASE WHEN COUNT(*) = 2 THEN 1 ELSE 0 END)
FROM metadata.instance_config WHERE config_key IN ('report_min_cell_size', 'fiscal_year_start_month');
SELECT 1 / (CASE WHEN COUNT(*) = 4 THEN 1 ELSE 0 END)
FROM public.report_periods('quarter', DATE '2026-01-01', DATE '2026-12-31');

ROLLBACK;
