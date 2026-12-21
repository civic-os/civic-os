-- Verify civic_os:v0-102-0-interface-reports on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- a report element parses; an unregistered key gives one missing_report row
SELECT 1 / (CASE WHEN (
  SELECT array_agg(difference) FROM public.compare_interface(
    '{"elements":[{"element":"report","key":"v0_102_0_no_such_report","view":"report_x","runs_as":"invoker",
                   "measures":["m"],"axes":["a"],"columns":[{"name":"c","type":"date"}]}]}'::jsonb)
) = ARRAY['missing_report'] THEN 1 ELSE 0 END);

-- both functions stay invoker, closed to PUBLIC
SELECT 1 / COUNT(*) FROM pg_proc
WHERE oid = 'public.compare_interface(jsonb)'::regprocedure AND NOT prosecdef;
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'public.compare_interface(jsonb)', 'EXECUTE') THEN 0 ELSE 1 END);

-- assert_interface() words the new codes
SELECT 1 / COUNT(*) FROM pg_proc
WHERE oid = 'public.assert_interface(jsonb)'::regprocedure AND prosrc LIKE '%runs_as_mismatch%';

ROLLBACK;
