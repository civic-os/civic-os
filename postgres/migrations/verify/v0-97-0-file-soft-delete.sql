-- Verify civic_os:v0-97-0-file-soft-delete on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT deleted_at, deleted_by, deleted_reason_id, objects_purged_at FROM metadata.files WHERE false;
SELECT deleted_at, deleted_reason_key, deleted_reason, deleted_reason_description, objects_purged_at
FROM public.files WHERE false;

-- the view still honors RLS
SELECT 1 / COUNT(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relname = 'files' AND 'security_invoker=true' = ANY (c.reloptions);

SELECT 1 / (CASE WHEN COUNT(*) = 3 THEN 1 ELSE 0 END) FROM metadata.categories
WHERE entity_type = 'file_deleted_reason' AND category_key IN ('deleted', 'unreferenced', 'retention');

SELECT 1 / (CASE WHEN COUNT(*) = 30 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE source_type = 'category' AND source_key LIKE 'file\_deleted\_reason.%'
  AND locale IN ('es', 'fr', 'de', 'ar', 'ps');

-- worker and integrator functions: definers with a fixed search_path, closed to the API roles
SELECT 1 / (CASE WHEN COUNT(*) = 7 THEN 1 ELSE 0 END)
FROM pg_proc p
WHERE p.oid IN (
    'metadata._file_deleted_reason_id(text)'::regprocedure,
    'metadata.delete_file(uuid,text)'::regprocedure,
    'metadata._file_references_query()'::regprocedure,
    'metadata.mark_unreferenced_files(integer)'::regprocedure,
    'metadata.delete_orphaned_galleries(integer)'::regprocedure,
    'metadata.files_to_purge(interval,integer)'::regprocedure,
    'metadata.mark_file_purged(uuid,text)'::regprocedure)
  AND p.prosecdef
  AND p.proconfig IS NOT NULL
  AND NOT has_function_privilege('web_anon', p.oid, 'EXECUTE')
  AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE');

-- the API delete: a definer with a fixed search_path, for signed-in users only
SELECT 1 / COUNT(*) FROM pg_proc p
WHERE p.oid = 'public.delete_file_record(uuid)'::regprocedure
  AND p.prosecdef AND p.proconfig IS NOT NULL
  AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
  AND NOT has_function_privilege('web_anon', p.oid, 'EXECUTE');

SELECT 1 / COUNT(*) FROM pg_trigger
WHERE tgrelid = 'metadata.files'::regclass AND tgname = 'check_file_deleted_reason';

ROLLBACK;
