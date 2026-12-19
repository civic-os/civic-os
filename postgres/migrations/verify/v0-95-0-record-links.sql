-- Verify civic_os:v0-95-0-record-links on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT email_verified_at FROM metadata.civic_os_users_private WHERE false;
SELECT link_email_column FROM metadata.user_profile_extensions WHERE false;
SELECT link_email_column FROM public.user_profile_extensions WHERE false;
SELECT id, table_name, record_id, from_user_id, to_user_id, source, actor_id, created_at
  FROM metadata.record_links WHERE false;
SELECT id, kind, table_name, email_normalized, record_id, user_id, occurrences, dismissed_at, resolved_at
  FROM metadata.record_link_problems WHERE false;
SELECT table_name, record_id, user_id FROM metadata.record_link_blocks WHERE false;
SELECT id, source, actor_display_name FROM public.record_link_history WHERE false;
SELECT id, kind, status FROM public.record_link_problems WHERE false;

SELECT has_function_privilege('authenticated', 'public.current_user_email_verified()', 'EXECUTE');
SELECT has_function_privilege('authenticated', 'public.unlink_profile_record(name, text)', 'EXECUTE');
SELECT has_function_privilege('authenticated', 'public.move_profile_record(name, text, uuid)', 'EXECUTE');
SELECT has_function_privilege('authenticated', 'public.dismiss_record_link_problem(bigint)', 'EXECUTE');
SELECT 'metadata.link_records_for_user(uuid)'::regprocedure;
SELECT 'metadata.record_link_check()'::regprocedure;
SELECT 'metadata.record_link_trigger()'::regprocedure;

-- PUBLIC holds EXECUTE on none of the new functions.
SELECT 1 / (CASE WHEN NOT EXISTS (
  SELECT 1 FROM pg_proc p
  WHERE p.oid IN (
    'metadata.link_records_for_user(uuid)'::regprocedure,
    'metadata._set_record_user(name, text, uuid, text, boolean)'::regprocedure,
    'metadata.record_link_check()'::regprocedure,
    'metadata.record_link_trigger()'::regprocedure,
    'public.unlink_profile_record(name, text)'::regprocedure,
    'public.refresh_current_user()'::regprocedure)
    AND has_function_privilege('public', p.oid, 'EXECUTE')
) THEN 1 ELSE 0 END);

SELECT 1 / (CASE WHEN COUNT(*) = 2 THEN 1 ELSE 0 END) FROM metadata.constraint_messages
WHERE constraint_name IN ('record_link_duplicate_email', 'record_link_account_has_record');

ROLLBACK;
