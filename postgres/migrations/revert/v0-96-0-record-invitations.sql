-- Revert civic_os:v0-96-0-record-invitations from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- templates and settings
DELETE FROM metadata.notification_templates WHERE name = 'record_invitation';
DELETE FROM metadata.notifications WHERE template_name = 'record_linked';
DELETE FROM metadata.notification_templates WHERE name = 'record_linked';

-- the v0.95.0 record link trigger, which sends no profile updated email
CREATE OR REPLACE FUNCTION metadata.record_link_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_new JSONB := to_jsonb(NEW);
  v_old JSONB;
  v_email_col TEXT := TG_ARGV[0];
  v_user_col TEXT := TG_ARGV[1];
  v_pk_col TEXT := TG_ARGV[2];
  v_record_id TEXT := v_new->>v_pk_col;
  v_old_user UUID;
  v_new_user UUID := (v_new->>v_user_col)::uuid;
  v_source TEXT;
  v_actor UUID := metadata.current_user_id();
  v_email TEXT;
  v_users UUID[];
  v_taken BOOLEAN;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    v_old := to_jsonb(OLD);
    v_old_user := (v_old->>v_user_col)::uuid;

    IF v_old_user IS DISTINCT FROM v_new_user THEN
      v_source := COALESCE(NULLIF(current_setting('civic_os.link_source', true), ''), 'manual');
      INSERT INTO metadata.record_links (table_name, record_id, from_user_id, to_user_id, source, actor_id)
      VALUES (TG_TABLE_NAME, v_record_id, v_old_user, v_new_user, v_source, v_actor);

      IF v_old_user IS NOT NULL THEN
        INSERT INTO metadata.record_link_blocks (table_name, record_id, user_id, created_by)
        VALUES (TG_TABLE_NAME, v_record_id, v_old_user, v_actor)
        ON CONFLICT DO NOTHING;
      END IF;

      IF v_new_user IS NOT NULL THEN
        UPDATE metadata.record_link_problems
        SET resolved_at = now()
        WHERE table_name = TG_TABLE_NAME AND record_id = v_record_id
          AND resolved_at IS NULL AND dismissed_at IS NULL;
      END IF;
    END IF;

    -- Only a record that was and stays unlinked, with a new address, is matched here; an unlink
    -- is never followed by an automatic link.
    IF v_new_user IS NOT NULL OR v_old_user IS NOT NULL
       OR NULLIF(lower(btrim(v_old->>v_email_col)), '') IS NOT DISTINCT FROM NULLIF(lower(btrim(v_new->>v_email_col)), '') THEN
      RETURN NULL;
    END IF;
  ELSIF v_new_user IS NOT NULL THEN
    RETURN NULL;
  END IF;

  v_email := NULLIF(lower(btrim(v_new->>v_email_col)), '');
  IF v_email IS NULL THEN
    RETURN NULL;
  END IF;

  v_users := ARRAY(SELECT metadata._record_link_candidates(TG_TABLE_NAME, v_record_id, v_email));
  IF cardinality(v_users) = 0 THEN
    RETURN NULL;
  ELSIF cardinality(v_users) > 1 THEN
    PERFORM metadata._record_link_problem('ambiguous_account', TG_TABLE_NAME, v_email, v_record_id, NULL);
    RETURN NULL;
  END IF;

  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1)', TG_TABLE_NAME, v_user_col)
  INTO v_taken USING v_users[1];
  IF v_taken THEN
    -- The check trigger refuses this; reached only when the account linked in between.
    PERFORM metadata._record_link_problem('account_has_record', TG_TABLE_NAME, v_email, v_record_id, v_users[1]);
    RETURN NULL;
  END IF;

  PERFORM metadata._set_record_user(TG_TABLE_NAME, v_record_id, v_users[1], 'record_write', true);
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.record_link_trigger() FROM PUBLIC;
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
DROP FUNCTION IF EXISTS metadata._record_link_notify(NAME, TEXT, UUID);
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
