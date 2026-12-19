-- Verify civic_os:v0-94-0-dimension-ancestors on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT 'public.dimension_ancestors(text, bigint)'::regprocedure;
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'public.dimension_ancestors(text, bigint)', 'EXECUTE')
                 THEN 1 ELSE 0 END);
SELECT 1 / (CASE WHEN NOT prosecdef THEN 1 ELSE 0 END)
FROM pg_proc WHERE oid = 'public.dimension_ancestors(text, bigint)'::regprocedure;

ROLLBACK;
