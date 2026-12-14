-- Verify civic_os:v0-92-1-series-template-remove-keys on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- One signature each, with p_remove_keys; the old ones are gone (no overloads for PostgREST)
SELECT 1 / (CASE WHEN (SELECT count(*) FROM pg_proc WHERE proname = 'update_series_template' AND pronamespace = 'public'::regnamespace) = 1
              AND (SELECT count(*) FROM pg_proc WHERE proname = 'split_series_from_date' AND pronamespace = 'public'::regnamespace) = 1
              AND (SELECT count(*) FROM pg_proc WHERE proname = '_split_series_from_date' AND pronamespace = 'metadata'::regnamespace) = 1
            THEN 1 ELSE 0 END);

-- Definer and invoker as before, and the bodies drop the removed keys
SELECT 1 / (CASE WHEN prosecdef AND prosrc LIKE '%v_remove%' THEN 1 ELSE 0 END) FROM pg_proc
WHERE oid = 'public.update_series_template(bigint, jsonb, boolean, text[])'::regprocedure;
SELECT 1 / (CASE WHEN prosecdef AND prosrc LIKE '%v_remove%' THEN 1 ELSE 0 END) FROM pg_proc
WHERE oid = 'metadata._split_series_from_date(bigint, date, timestamp without time zone, interval, jsonb, bigint, jsonb, text[])'::regprocedure;
SELECT 1 / (CASE WHEN NOT prosecdef AND prosrc LIKE '%p_remove_keys%' THEN 1 ELSE 0 END) FROM pg_proc
WHERE oid = 'public.split_series_from_date(bigint, date, timestamp without time zone, interval, jsonb, bigint, jsonb, text[])'::regprocedure;

-- authenticated may call all three; PUBLIC (web_anon) may not
SELECT 1 / (CASE WHEN has_function_privilege('authenticated', 'public.update_series_template(bigint, jsonb, boolean, text[])', 'EXECUTE')
              AND has_function_privilege('authenticated', 'public.split_series_from_date(bigint, date, timestamp without time zone, interval, jsonb, bigint, jsonb, text[])', 'EXECUTE')
              AND has_function_privilege('authenticated', 'metadata._split_series_from_date(bigint, date, timestamp without time zone, interval, jsonb, bigint, jsonb, text[])', 'EXECUTE')
              AND NOT has_function_privilege('web_anon', 'public.update_series_template(bigint, jsonb, boolean, text[])', 'EXECUTE')
              AND NOT has_function_privilege('web_anon', 'public.split_series_from_date(bigint, date, timestamp without time zone, interval, jsonb, bigint, jsonb, text[])', 'EXECUTE')
              AND NOT has_function_privilege('web_anon', 'metadata._split_series_from_date(bigint, date, timestamp without time zone, interval, jsonb, bigint, jsonb, text[])', 'EXECUTE')
            THEN 1 ELSE 0 END);

ROLLBACK;
