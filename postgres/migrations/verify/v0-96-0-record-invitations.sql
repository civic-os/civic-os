-- Verify civic_os:v0-96-0-record-invitations on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT id, table_name, record_id, email, status, token_hash, expires_at, send_count, last_sent_at,
       job_id, invited_by, accepted_by, accepted_at, error, created_at, updated_at
FROM metadata.record_invitations WHERE FALSE;

SELECT id, table_name, record_id, email, status, expires_at, send_count, invited_by_name, table_display_name
FROM public.record_invitations WHERE FALSE;

SELECT link_first_name_column, link_last_name_column FROM public.user_profile_extensions WHERE FALSE;
SELECT link_table, link_record_id FROM metadata.user_provisioning WHERE FALSE;

SELECT has_function_privilege('authenticated', 'public.invite_record_person(name, text)', 'EXECUTE');
SELECT has_function_privilege('authenticated', 'public.provision_record_person(name, text)', 'EXECUTE');
SELECT has_function_privilege('authenticated', 'public.accept_record_invitation(text)', 'EXECUTE');
SELECT 1/(to_regprocedure('metadata._record_invite_lock(name, text)') IS NOT NULL)::INT;
SELECT 'metadata.link_provisioned_record(bigint)'::regprocedure;
SELECT 'metadata.record_invitation_send_failed(bigint, text)'::regprocedure;
SELECT 'metadata.is_bulk_import()'::regprocedure;

-- the token hash is never readable through the API
SELECT 1 / (CASE WHEN has_column_privilege('authenticated', 'metadata.record_invitations', 'token_hash', 'SELECT')
                 THEN 0 ELSE 1 END);

-- the view keeps RLS
SELECT 1 / COUNT(*) FROM pg_class c
WHERE c.oid = 'public.record_invitations'::regclass AND 'security_invoker=true' = ANY (c.reloptions);

SELECT 1 / COUNT(*) FROM metadata.notification_templates WHERE name = 'record_invitation';
SELECT 1 / COUNT(*) FROM metadata.notification_templates WHERE name = 'record_linked';
SELECT 'metadata._record_link_notify(NAME, TEXT, UUID)'::regprocedure;
SELECT 1 / COUNT(*) FROM metadata.instance_config WHERE config_key = 'record_invite_ttl_days';

ROLLBACK;
