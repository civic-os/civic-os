-- Revert civic_os:v0-96-0-record-invitations from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- templates and settings
DELETE FROM metadata.notification_templates WHERE name = 'record_invitation';
DELETE FROM metadata.instance_config WHERE config_key = 'record_invite_ttl_days';

-- bulk imports
DROP FUNCTION IF EXISTS metadata.is_bulk_import();

-- cancellation triggers on every linked table, then the installers
DO $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT tgrelid::regclass AS rel FROM pg_trigger
           WHERE tgname = 'zz_civic_os_record_invite_cancel' AND NOT tgisinternal LOOP
    EXECUTE format('DROP TRIGGER zz_civic_os_record_invite_cancel ON %s', r.rel);
  END LOOP;
END;
$$;
DROP TRIGGER IF EXISTS user_profile_extensions_invite_install ON metadata.user_profile_extensions;
DROP FUNCTION IF EXISTS metadata.user_profile_extensions_invite_install();
DROP FUNCTION IF EXISTS metadata._record_invite_install(NAME, NAME, NAME);
DROP FUNCTION IF EXISTS metadata.record_invite_cancel();

-- invitations and account creation
DROP FUNCTION IF EXISTS public.accept_record_invitation(TEXT);
DROP FUNCTION IF EXISTS metadata.record_invitation_send_failed(BIGINT, TEXT);
DROP FUNCTION IF EXISTS metadata.link_provisioned_record(BIGINT);
DROP FUNCTION IF EXISTS public.provision_record_person(NAME, TEXT);
DROP FUNCTION IF EXISTS metadata._provision_record_person(NAME, TEXT);
ALTER TABLE metadata.user_provisioning
  DROP CONSTRAINT IF EXISTS user_provisioning_link_check,
  DROP COLUMN IF EXISTS link_table,
  DROP COLUMN IF EXISTS link_record_id;
DROP FUNCTION IF EXISTS public.invite_record_person(NAME, TEXT);
DROP FUNCTION IF EXISTS metadata._invite_record_person(NAME, TEXT);
DROP FUNCTION IF EXISTS metadata._record_invite_link_now(metadata.user_profile_extensions, TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS metadata._record_invite_lock(NAME, TEXT);
DROP FUNCTION IF EXISTS metadata._record_invite_guard(NAME, TEXT);
DROP FUNCTION IF EXISTS metadata._record_invite_extension(NAME);
DROP FUNCTION IF EXISTS metadata._record_for_invite(NAME, TEXT);
DROP FUNCTION IF EXISTS metadata._record_invite_result(BOOLEAN, TEXT, TEXT);
DROP VIEW IF EXISTS public.record_invitations;
DROP TABLE IF EXISTS metadata.record_invitations;
DROP FUNCTION IF EXISTS metadata._record_visible(NAME, TEXT);
REVOKE EXECUTE ON FUNCTION metadata._record_pk_column(NAME) FROM authenticated;
REVOKE EXECUTE ON FUNCTION metadata._record_pk_type(NAME) FROM authenticated;

-- name columns: restore the v0.95.0 view
DROP VIEW IF EXISTS public.user_profile_extensions;
DROP TRIGGER IF EXISTS user_profile_extensions_name_check ON metadata.user_profile_extensions;
DROP FUNCTION IF EXISTS metadata.user_profile_extensions_name_check();
ALTER TABLE metadata.user_profile_extensions
  DROP COLUMN IF EXISTS link_first_name_column,
  DROP COLUMN IF EXISTS link_last_name_column;

CREATE VIEW public.user_profile_extensions AS
SELECT
  e.table_name,
  e.sort_order,
  e.is_required AND NOT (e.exempt_roles && metadata.get_user_roles()::NAME[]) AS is_required,
  metadata.t('entity', e.table_name::TEXT || '.display_name',
    COALESCE(e.display_name, ent.display_name, e.table_name::TEXT)) AS display_name,
  metadata.t('entity', e.table_name::TEXT || '.description',
    e.description) AS description,
  e.user_fk_column,
  COALESCE(e.user_fk_constraint,
    e.table_name || '_' || e.user_fk_column || '_fkey') AS user_fk_constraint,
  e.exempt_roles,
  e.link_email_column
FROM metadata.user_profile_extensions e
LEFT JOIN metadata.entities ent ON ent.table_name = e.table_name
ORDER BY e.sort_order, e.table_name;

ALTER VIEW public.user_profile_extensions SET (security_invoker = true);
GRANT SELECT ON public.user_profile_extensions TO web_anon, authenticated;

-- link history: the v0.95.0 sources have no invite or provision, so those rows read as manual
ALTER TABLE metadata.record_links DROP CONSTRAINT record_links_source_check;
UPDATE metadata.record_links SET source = 'manual' WHERE source IN ('invite', 'provision');
ALTER TABLE metadata.record_links ADD CONSTRAINT record_links_source_check
  CHECK (source IN ('sign_in', 'record_write', 'admin_unlink', 'admin_move', 'manual'));

COMMIT;
