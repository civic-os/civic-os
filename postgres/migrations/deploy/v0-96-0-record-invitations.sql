-- Deploy civic_os:v0-96-0-record-invitations to pg
-- requires: v0-95-0-record-link-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Staff who may edit a person's record invite that person to sign in, or create their account,
-- without user management rights (issue #225). Builds on record linking (v0.95.0):
--   1. record_links.source gains 'invite' and 'provision'.
--   2. user_profile_extensions gains link_first_name_column and link_last_name_column, checked by
--      their own trigger and shown in public.user_profile_extensions.
--   3. metadata.record_invitations (one row per record, SHA-256 of a single-use token, status,
--      expiry from config record_invite_ttl_days) with RLS, and the invoker view
--      public.record_invitations, which never shows the hash and reports 'expired'.
--   4. public.invite_record_person() and public.provision_record_person() (invoker: read the record
--      as the caller) over definer metadata._invite_record_person() and
--      metadata._provision_record_person(). Outcomes return {success, status, message}; only
--      permission (42501), a hidden or missing record (P0002) and an unlinked table (22023) raise.
--   5. public.accept_record_invitation(p_token): links the record to the signed-in caller.
--   6. user_provisioning.link_table / link_record_id and metadata.link_provisioned_record(), which
--      the provisioning worker calls once the account exists.
--   7. metadata.record_invitation_send_failed(), which the email worker calls when an invitation
--      email fails for good.
--   8. zz_civic_os_record_invite_cancel on every linked table: an address change, a link made
--      another way or a delete cancels the open invitation.
--   9. metadata.is_bulk_import(): true for requests that carry X-Civic-OS-Import: 1.
--  10. Template record_invitation, config key record_invite_ttl_days, result messages.
--  11. Template record_linked and metadata._record_link_notify(): the account is told its profile
--      was updated when staff link a record to it (a record write, or an invite or create account
--      that links at once). Sign-in, accepting an invitation and the provisioning callback send
--      nothing. metadata.record_link_trigger() is replaced to call it.
--
-- See docs/notes/RECORD_LINKING_DESIGN.md (Part 2).

BEGIN;

-- ============================================================================
-- 1. HISTORY SOURCES
-- ============================================================================

ALTER TABLE metadata.record_links DROP CONSTRAINT record_links_source_check;
ALTER TABLE metadata.record_links ADD CONSTRAINT record_links_source_check
  CHECK (source IN ('sign_in', 'record_write', 'admin_unlink', 'admin_move', 'manual', 'invite', 'provision'));

-- ============================================================================
-- 2. NAME COLUMNS
-- ============================================================================

ALTER TABLE metadata.user_profile_extensions
  ADD COLUMN link_first_name_column NAME,
  ADD COLUMN link_last_name_column NAME;

COMMENT ON COLUMN metadata.user_profile_extensions.link_first_name_column IS
  'Column holding the person''s first name, used in invitation emails and required, with
   link_last_name_column, to create their account from the record (v0.96.0).';
COMMENT ON COLUMN metadata.user_profile_extensions.link_last_name_column IS
  'Column holding the person''s last name, required with link_first_name_column to create their
   account from the record (v0.96.0).';

-- Name columns: set by an admin or the deployment role, each an existing text column.
CREATE OR REPLACE FUNCTION metadata.user_profile_extensions_name_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_rel REGCLASS;
  v_col NAME;
  v_type OID;
  v_typname NAME;
BEGIN
  IF TG_OP = 'UPDATE'
     AND NEW.link_first_name_column IS NOT DISTINCT FROM OLD.link_first_name_column
     AND NEW.link_last_name_column IS NOT DISTINCT FROM OLD.link_last_name_column
     AND NEW.table_name IS NOT DISTINCT FROM OLD.table_name THEN
    RETURN NEW;
  END IF;

  IF NOT metadata._is_db_admin() THEN
    IF (TG_OP = 'INSERT' AND (NEW.link_first_name_column IS NOT NULL OR NEW.link_last_name_column IS NOT NULL))
       OR (TG_OP = 'UPDATE' AND (NEW.link_first_name_column IS DISTINCT FROM OLD.link_first_name_column
                                 OR NEW.link_last_name_column IS DISTINCT FROM OLD.link_last_name_column)) THEN
      RAISE EXCEPTION 'Only an admin or the deployment role may set link_first_name_column or link_last_name_column'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  v_rel := to_regclass(format('public.%I', NEW.table_name));
  FOREACH v_col IN ARRAY ARRAY[NEW.link_first_name_column, NEW.link_last_name_column] LOOP
    CONTINUE WHEN v_col IS NULL;
    IF v_rel IS NULL THEN
      RAISE EXCEPTION 'Table public.% does not exist', NEW.table_name USING ERRCODE = '22023';
    END IF;
    v_type := NULL;
    SELECT a.atttypid INTO v_type
    FROM pg_attribute a
    WHERE a.attrelid = v_rel AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped;
    IF v_type IS NULL THEN
      RAISE EXCEPTION 'Column %.% does not exist', NEW.table_name, v_col USING ERRCODE = '22023';
    END IF;
    WHILE (SELECT typtype FROM pg_type WHERE oid = v_type) = 'd' LOOP
      v_type := (SELECT typbasetype FROM pg_type WHERE oid = v_type);
    END LOOP;
    SELECT typname INTO v_typname FROM pg_type WHERE oid = v_type;
    IF v_typname NOT IN ('text', 'varchar', 'bpchar', 'citext') THEN
      RAISE EXCEPTION 'Column %.% is %, not a text column', NEW.table_name, v_col, v_typname
        USING ERRCODE = '22023';
    END IF;
  END LOOP;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.user_profile_extensions_name_check() FROM PUBLIC;

CREATE TRIGGER user_profile_extensions_name_check
  BEFORE INSERT OR UPDATE ON metadata.user_profile_extensions
  FOR EACH ROW EXECUTE FUNCTION metadata.user_profile_extensions_name_check();

DROP VIEW IF EXISTS public.user_profile_extensions;
CREATE VIEW public.user_profile_extensions AS
SELECT e.table_name, e.sort_order,
  e.is_required AND NOT (e.exempt_roles && metadata.get_user_roles()::NAME[]) AS is_required,
  metadata.t('entity', e.table_name::TEXT || '.display_name', COALESCE(e.display_name, ent.display_name, e.table_name::TEXT)) AS display_name,
  metadata.t('entity', e.table_name::TEXT || '.description', e.description) AS description,
  e.user_fk_column,
  COALESCE(e.user_fk_constraint, e.table_name || '_' || e.user_fk_column || '_fkey') AS user_fk_constraint,
  e.exempt_roles,
  e.link_email_column,
  e.link_first_name_column,
  e.link_last_name_column
FROM metadata.user_profile_extensions e
LEFT JOIN metadata.entities ent ON ent.table_name = e.table_name
ORDER BY e.sort_order, e.table_name;
ALTER VIEW public.user_profile_extensions SET (security_invoker = true);
GRANT SELECT ON public.user_profile_extensions TO web_anon, authenticated;

-- ============================================================================
-- 3. INVITATIONS
-- ============================================================================

INSERT INTO metadata.instance_config
  (config_key, config_value, default_value, config_type, display_name, description, group_key, sort_order, is_public)
VALUES
  ('record_invite_ttl_days', NULL, '14', 'integer', 'Invitation lifetime (days)',
   'How many days a sign-in invitation sent from a person''s record stays valid.', 'integrations', 40, false)
ON CONFLICT (config_key) DO NOTHING;

CREATE TABLE metadata.record_invitations (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name NAME NOT NULL,
  record_id TEXT NOT NULL,
  email TEXT NOT NULL,
  status TEXT NOT NULL CONSTRAINT record_invitations_status_check
    CHECK (status IN ('sent', 'resent', 'accepted', 'failed', 'canceled')),
  token_hash BYTEA NOT NULL,
  expires_at TIMESTAMPTZ NOT NULL,
  send_count INT NOT NULL DEFAULT 1,
  last_sent_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  job_id BIGINT,
  invited_by UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  accepted_by UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  accepted_at TIMESTAMPTZ,
  error TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT record_invitations_record UNIQUE (table_name, record_id)
);

CREATE UNIQUE INDEX record_invitations_token ON metadata.record_invitations (token_hash);
CREATE INDEX record_invitations_job ON metadata.record_invitations (job_id);
CREATE INDEX record_invitations_invited_by ON metadata.record_invitations (invited_by);
CREATE INDEX record_invitations_accepted_by ON metadata.record_invitations (accepted_by);

COMMENT ON TABLE metadata.record_invitations IS
  'The latest sign-in invitation for each linked profile extension record: the SHA-256 of its
   single-use token (never the token), status, expiry and send count. Written only by the
   invitation functions (v0.96.0).';

-- Whether the caller can see a record through RLS. Invoker: answers for the caller only.
CREATE OR REPLACE FUNCTION metadata._record_visible(p_table NAME, p_record_id TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_rel REGCLASS := to_regclass(format('public.%I', p_table));
  v_pk NAME;
  v_found BOOLEAN;
BEGIN
  IF v_rel IS NULL THEN
    RETURN false;
  END IF;
  v_pk := metadata._record_pk_column(p_table);
  IF v_pk IS NULL OR NOT has_column_privilege(v_rel, v_pk, 'SELECT') THEN
    RETURN false;
  END IF;
  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = CAST($1 AS %s))',
                 p_table, v_pk, metadata._record_pk_type(p_table))
  INTO v_found USING p_record_id;
  RETURN v_found;
EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN
  RETURN false;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_visible(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._record_visible(NAME, TEXT) TO authenticated;
-- The invoker check reads the key column's name and type from the catalog.
GRANT EXECUTE ON FUNCTION metadata._record_pk_column(NAME) TO authenticated;
GRANT EXECUTE ON FUNCTION metadata._record_pk_type(NAME) TO authenticated;

ALTER TABLE metadata.record_invitations ENABLE ROW LEVEL SECURITY;

CREATE POLICY record_invitations_select ON metadata.record_invitations
  FOR SELECT TO authenticated
  USING (
    metadata.is_admin()
    OR invited_by = metadata.current_user_id()
    OR (metadata.has_permission(table_name::TEXT, 'update') AND metadata._record_visible(table_name, record_id))
  );

-- Every column but the token hash.
GRANT SELECT (id, table_name, record_id, email, status, expires_at, send_count, last_sent_at, job_id,
              invited_by, accepted_by, accepted_at, error, created_at, updated_at)
  ON metadata.record_invitations TO authenticated;

CREATE VIEW public.record_invitations WITH (security_invoker = true) AS
SELECT i.id, i.table_name, i.record_id, i.email,
  CASE WHEN i.status IN ('sent', 'resent') AND i.expires_at < now() THEN 'expired' ELSE i.status END AS status,
  i.expires_at, i.send_count, i.last_sent_at,
  i.invited_by, inviter.display_name AS invited_by_name,
  i.accepted_by, accepter.display_name AS accepted_by_name, i.accepted_at,
  i.error, i.created_at, i.updated_at,
  metadata.t('entity', i.table_name::TEXT || '.display_name',
             COALESCE(e.display_name, ent.display_name, i.table_name::TEXT)) AS table_display_name
FROM metadata.record_invitations i
LEFT JOIN metadata.user_profile_extensions e ON e.table_name = i.table_name
LEFT JOIN metadata.entities ent ON ent.table_name = i.table_name
LEFT JOIN metadata.civic_os_users inviter ON inviter.id = i.invited_by
LEFT JOIN metadata.civic_os_users accepter ON accepter.id = i.accepted_by;

GRANT SELECT ON public.record_invitations TO authenticated;

-- A result for an action or trigger: {success, status, message}, the message translated.
CREATE OR REPLACE FUNCTION metadata._record_invite_result(p_success BOOLEAN, p_status TEXT, p_default TEXT)
RETURNS JSONB
LANGUAGE sql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
  SELECT jsonb_build_object(
    'success', p_success,
    'status', p_status,
    'message', metadata.t('ui', 'record_invitations.result.' || p_status, p_default));
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_invite_result(BOOLEAN, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._record_invite_result(BOOLEAN, TEXT, TEXT) TO authenticated;

-- The linked record, locked, as JSON; raises P0002 when it does not exist. Definer callers only.
CREATE OR REPLACE FUNCTION metadata._record_for_invite(p_table NAME, p_record_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_row JSONB;
BEGIN
  EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE %I = CAST($1 AS %s) FOR UPDATE',
                 p_table, metadata._record_pk_column(p_table), metadata._record_pk_type(p_table))
  INTO v_row USING p_record_id;
  IF v_row IS NULL THEN
    RAISE EXCEPTION 'Record % of % not found', p_record_id, p_table USING ERRCODE = 'P0002';
  END IF;
  RETURN v_row;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_for_invite(NAME, TEXT) FROM PUBLIC;

-- The extension row of a linked table, or 22023.
CREATE OR REPLACE FUNCTION metadata._record_invite_extension(p_table NAME)
RETURNS metadata.user_profile_extensions
LANGUAGE plpgsql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_ext metadata.user_profile_extensions;
BEGIN
  SELECT * INTO v_ext FROM metadata.user_profile_extensions
  WHERE table_name = p_table AND link_email_column IS NOT NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Table % does not link records by email', p_table
      USING ERRCODE = '22023', HINT = 'record_link_table_not_linked';
  END IF;
  RETURN v_ext;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_invite_extension(NAME) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._record_invite_extension(NAME) TO authenticated;

-- The checks every invite and create call shares, as the caller: a linked table, update
-- permission on it, and a record the caller can see.
CREATE OR REPLACE FUNCTION metadata._record_invite_guard(p_table NAME, p_record_id TEXT)
RETURNS VOID
LANGUAGE plpgsql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  PERFORM metadata._record_invite_extension(p_table);
  IF NOT (metadata.has_permission(p_table::TEXT, 'update') OR metadata.is_admin()) THEN
    RAISE EXCEPTION 'Permission denied: % update required', p_table USING ERRCODE = '42501';
  END IF;
  IF NOT metadata._record_visible(p_table, p_record_id) THEN
    RAISE EXCEPTION 'Record % of % not found', p_record_id, p_table USING ERRCODE = 'P0002';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_invite_guard(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._record_invite_guard(NAME, TEXT) TO authenticated;

-- Lock the record as the caller, after the guard. FOR UPDATE needs the caller's UPDATE privilege
-- on the table and passes the row through its UPDATE policies, so a caller with update permission
-- whose row policy keeps them from editing this record can't invite or create an account for it
-- (42501). Locking here also takes the record before any invitation row, the order record writes
-- and their cancel trigger take. Volatile, so it can't live in the STABLE guard.
CREATE OR REPLACE FUNCTION metadata._record_invite_lock(p_table NAME, p_record_id TEXT)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_found BOOLEAN;
BEGIN
  EXECUTE format('SELECT true FROM public.%I WHERE %I = CAST($1 AS %s) FOR UPDATE',
                 p_table, metadata._record_pk_column(p_table), metadata._record_pk_type(p_table))
  INTO v_found USING p_record_id;
  IF v_found IS NULL THEN
    RAISE EXCEPTION 'Permission denied: record % of % is not editable', p_record_id, p_table
      USING ERRCODE = '42501';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_invite_lock(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._record_invite_lock(NAME, TEXT) TO authenticated;

-- Links the record now when its address belongs to exactly one verified account with no record
-- here. Returns the outcome, or NULL when no single verified account matches.
CREATE OR REPLACE FUNCTION metadata._record_invite_link_now(
  p_ext metadata.user_profile_extensions, p_record_id TEXT, p_email TEXT, p_source TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_users UUID[];
  v_taken BOOLEAN;
BEGIN
  v_users := ARRAY(SELECT metadata._record_link_candidates(p_ext.table_name, p_record_id, p_email));
  IF cardinality(v_users) > 1 THEN
    RETURN metadata._record_invite_result(false, 'ambiguous_account',
      'More than one account uses this email address, so the record was not linked.');
  ELSIF cardinality(v_users) = 0 THEN
    RETURN NULL;
  END IF;

  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1)', p_ext.table_name, p_ext.user_fk_column)
  INTO v_taken USING v_users[1];
  IF v_taken THEN
    RETURN metadata._record_invite_result(false, 'account_has_record',
      'The account with this email address already has a record here.');
  END IF;

  IF metadata._set_record_user(p_ext.table_name, p_record_id, v_users[1], p_source, true) = 1 THEN
    PERFORM metadata._record_link_notify(p_ext.table_name, p_record_id, v_users[1]);
  END IF;
  RETURN metadata._record_invite_result(true, 'linked',
    'This email address already has an account, so the record is now linked to it.');
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_invite_link_now(metadata.user_profile_extensions, TEXT, TEXT, TEXT) FROM PUBLIC;

CREATE OR REPLACE FUNCTION metadata._invite_record_person(p_table NAME, p_record_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_ext metadata.user_profile_extensions;
  v_row JSONB;
  v_email TEXT;
  v_result JSONB;
  v_token TEXT;
  v_ttl INT;
  v_expires TIMESTAMPTZ;
  v_job BIGINT;
  v_status TEXT;
  v_inviter TEXT;
BEGIN
  v_ext := metadata._record_invite_extension(p_table);
  IF NOT (metadata.has_permission(p_table::TEXT, 'update') OR metadata.is_admin()) THEN
    RAISE EXCEPTION 'Permission denied: % update required', p_table USING ERRCODE = '42501';
  END IF;

  v_row := metadata._record_for_invite(p_table, p_record_id);
  IF v_row->>v_ext.user_fk_column IS NOT NULL THEN
    RETURN metadata._record_invite_result(false, 'already_linked', 'This record is already linked to an account.');
  END IF;
  v_email := NULLIF(lower(btrim(v_row->>v_ext.link_email_column)), '');
  IF v_email IS NULL THEN
    RETURN metadata._record_invite_result(false, 'no_email', 'This record has no email address.');
  END IF;

  v_result := metadata._record_invite_link_now(v_ext, p_record_id, v_email, 'invite');
  IF v_result IS NOT NULL THEN
    RETURN v_result;
  END IF;

  BEGIN
    v_ttl := NULLIF(public.get_config('record_invite_ttl_days'), '')::INT;
  EXCEPTION WHEN invalid_text_representation THEN
    v_ttl := NULL;
  END;
  v_ttl := GREATEST(COALESCE(v_ttl, 14), 1);
  v_expires := now() + make_interval(days => v_ttl);
  v_token := replace(gen_random_uuid()::TEXT, '-', '') || replace(gen_random_uuid()::TEXT, '-', '');
  SELECT display_name INTO v_inviter FROM metadata.civic_os_users WHERE id = metadata.current_user_id();

  INSERT INTO metadata.river_job (kind, args, queue, priority, max_attempts, scheduled_at, state)
  VALUES ('send_email',
          jsonb_build_object(
            'to', to_jsonb(ARRAY[btrim(v_row->>v_ext.link_email_column)]),
            'cc', '[]'::jsonb,
            'template_name', 'record_invitation',
            'entity_type', p_table,
            'entity_id', p_record_id,
            'entity_data', jsonb_build_object(
              'token', v_token,
              'email', btrim(v_row->>v_ext.link_email_column),
              'first_name', COALESCE(btrim(v_row->>v_ext.link_first_name_column), ''),
              'inviter_name', COALESCE(v_inviter, ''),
              'expires_on', to_char(v_expires, 'YYYY-MM-DD')),
            'reply_to', ''),
          'notifications', 2, 5, now(), 'available')
  RETURNING id INTO v_job;

  INSERT INTO metadata.record_invitations
    (table_name, record_id, email, status, token_hash, expires_at, job_id, invited_by)
  VALUES (p_table, p_record_id, v_email, 'sent', sha256(convert_to(v_token, 'UTF8')), v_expires, v_job,
          metadata.current_user_id())
  ON CONFLICT (table_name, record_id) DO UPDATE SET
    email = EXCLUDED.email,
    status = CASE WHEN metadata.record_invitations.status IN ('sent', 'resent') THEN 'resent' ELSE 'sent' END,
    send_count = CASE WHEN metadata.record_invitations.status IN ('sent', 'resent')
                      THEN metadata.record_invitations.send_count + 1 ELSE 1 END,
    token_hash = EXCLUDED.token_hash,
    expires_at = EXCLUDED.expires_at,
    last_sent_at = now(),
    job_id = EXCLUDED.job_id,
    invited_by = EXCLUDED.invited_by,
    accepted_by = NULL,
    accepted_at = NULL,
    error = NULL,
    updated_at = now()
  RETURNING status INTO v_status;

  IF v_status = 'resent' THEN
    RETURN metadata._record_invite_result(true, 'resent', 'Invitation sent again. The earlier link no longer works.');
  END IF;
  RETURN metadata._record_invite_result(true, 'sent', 'Invitation sent.');
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._invite_record_person(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._invite_record_person(NAME, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.invite_record_person(p_table NAME, p_record_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  PERFORM metadata._record_invite_guard(p_table, p_record_id);
  PERFORM metadata._record_invite_lock(p_table, p_record_id);
  RETURN metadata._invite_record_person(p_table, p_record_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.invite_record_person(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.invite_record_person(NAME, TEXT) TO authenticated;

COMMENT ON FUNCTION public.invite_record_person(NAME, TEXT) IS
  'Invite the person a linked profile extension record describes to sign in: links the record at
   once when its address belongs to one verified account, otherwise emails a single-use link.
   Requires update permission on the table and a record the caller can see. Returns
   {success, status, message} (v0.96.0).';

ALTER TABLE metadata.user_provisioning
  ADD COLUMN link_table NAME,
  ADD COLUMN link_record_id TEXT,
  ADD CONSTRAINT user_provisioning_link_check CHECK ((link_table IS NULL) = (link_record_id IS NULL));

COMMENT ON COLUMN metadata.user_provisioning.link_table IS
  'With link_record_id: the profile extension record to link once the account exists (v0.96.0).';

CREATE OR REPLACE FUNCTION metadata._provision_record_person(p_table NAME, p_record_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_ext metadata.user_profile_extensions;
  v_row JSONB;
  v_email TEXT;
  v_result JSONB;
  v_first TEXT;
  v_last TEXT;
  v_provision_id BIGINT;
BEGIN
  v_ext := metadata._record_invite_extension(p_table);
  IF NOT (metadata.has_permission(p_table::TEXT, 'update') OR metadata.is_admin()) THEN
    RAISE EXCEPTION 'Permission denied: % update required', p_table USING ERRCODE = '42501';
  END IF;

  v_row := metadata._record_for_invite(p_table, p_record_id);
  IF v_row->>v_ext.user_fk_column IS NOT NULL THEN
    RETURN metadata._record_invite_result(false, 'already_linked', 'This record is already linked to an account.');
  END IF;
  v_email := NULLIF(lower(btrim(v_row->>v_ext.link_email_column)), '');
  IF v_email IS NULL THEN
    RETURN metadata._record_invite_result(false, 'no_email', 'This record has no email address.');
  END IF;

  v_result := metadata._record_invite_link_now(v_ext, p_record_id, v_email, 'provision');
  IF v_result IS NOT NULL THEN
    RETURN v_result;
  END IF;

  -- An account that has not verified this address: creating another would collide in the
  -- identity provider; the person signs in or accepts an invitation instead.
  IF EXISTS (SELECT 1 FROM metadata.civic_os_users_private WHERE lower(btrim(email::TEXT)) = v_email) THEN
    RETURN metadata._record_invite_result(false, 'account_exists',
      'An account with this email address already exists. Send an invitation instead.');
  END IF;

  v_first := NULLIF(btrim(v_row->>v_ext.link_first_name_column), '');
  v_last := NULLIF(btrim(v_row->>v_ext.link_last_name_column), '');
  IF v_first IS NULL OR v_last IS NULL THEN
    RETURN metadata._record_invite_result(false, 'no_name',
      'An account needs a first and last name. Add them to the record first.');
  END IF;

  IF EXISTS (SELECT 1 FROM metadata.user_provisioning
             WHERE lower(btrim(email::TEXT)) = v_email AND status NOT IN ('completed', 'failed')) THEN
    RETURN metadata._record_invite_result(false, 'provision_pending',
      'An account for this email address is already being created.');
  END IF;

  BEGIN
    INSERT INTO metadata.user_provisioning
      (email, first_name, last_name, initial_roles, send_welcome_email, requested_by, link_table, link_record_id)
    VALUES (btrim(v_row->>v_ext.link_email_column), v_first, v_last, ARRAY['user'], true,
            metadata.current_user_id(), p_table, p_record_id)
    RETURNING id INTO v_provision_id;
  EXCEPTION WHEN unique_violation THEN
    RETURN metadata._record_invite_result(false, 'provision_pending',
      'An account for this email address is already being created.');
  END;

  INSERT INTO metadata.river_job (kind, args, queue, priority, max_attempts, scheduled_at, state)
  VALUES ('provision_keycloak_user', jsonb_build_object('provision_id', v_provision_id),
          'user_provisioning', 1, 5, now(), 'available');

  RETURN metadata._record_invite_result(true, 'requested',
    'The account is being created. The record links to it when it is ready, and the person gets a welcome email.');
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._provision_record_person(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._provision_record_person(NAME, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.provision_record_person(p_table NAME, p_record_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  PERFORM metadata._record_invite_guard(p_table, p_record_id);
  PERFORM metadata._record_invite_lock(p_table, p_record_id);
  RETURN metadata._provision_record_person(p_table, p_record_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.provision_record_person(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.provision_record_person(NAME, TEXT) TO authenticated;

COMMENT ON FUNCTION public.provision_record_person(NAME, TEXT) IS
  'Create an account, with the user role only, for the person a linked profile extension record
   describes, and link the record once it exists. Links at once when one verified account has the
   address. Requires update permission on the table and a record the caller can see. Returns
   {success, status, message} (v0.96.0).';

-- Called by the provisioning worker once the account exists. Links the record if it is still
-- unlinked and still has the address the account was made for. Returns the records linked.
CREATE OR REPLACE FUNCTION metadata.link_provisioned_record(p_provision_id BIGINT)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_prov metadata.user_provisioning;
  v_ext metadata.user_profile_extensions;
  v_row JSONB;
  v_taken BOOLEAN;
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Only an admin or the deployment role may link provisioned records' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_prov FROM metadata.user_provisioning WHERE id = p_provision_id;
  IF NOT FOUND OR v_prov.link_table IS NULL OR v_prov.keycloak_user_id IS NULL THEN
    RETURN 0;
  END IF;
  SELECT * INTO v_ext FROM metadata.user_profile_extensions
  WHERE table_name = v_prov.link_table AND link_email_column IS NOT NULL;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM metadata.civic_os_users WHERE id = v_prov.keycloak_user_id) THEN
    RETURN 0;
  END IF;

  BEGIN
    v_row := metadata._record_for_invite(v_prov.link_table, v_prov.link_record_id);
  EXCEPTION WHEN no_data_found OR invalid_text_representation THEN
    RETURN 0;
  END;
  IF v_row->>v_ext.user_fk_column IS NOT NULL
     OR NULLIF(lower(btrim(v_row->>v_ext.link_email_column)), '') IS DISTINCT FROM lower(btrim(v_prov.email::TEXT)) THEN
    RETURN 0;
  END IF;
  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1)', v_ext.table_name, v_ext.user_fk_column)
  INTO v_taken USING v_prov.keycloak_user_id;
  IF v_taken THEN
    RETURN 0;
  END IF;

  BEGIN
    RETURN metadata._set_record_user(v_prov.link_table, v_prov.link_record_id, v_prov.keycloak_user_id, 'provision', true);
  EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN 0;
  END;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.link_provisioned_record(BIGINT) FROM PUBLIC;

-- Called by the email worker when an invitation email fails for good.
CREATE OR REPLACE FUNCTION metadata.record_invitation_send_failed(p_job_id BIGINT, p_error TEXT)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_count INT;
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Only an admin or the deployment role may mark invitations failed' USING ERRCODE = '42501';
  END IF;
  UPDATE metadata.record_invitations
  SET status = 'failed', error = left(p_error, 1000), updated_at = now()
  WHERE job_id = p_job_id AND status IN ('sent', 'resent');
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.record_invitation_send_failed(BIGINT, TEXT) FROM PUBLIC;

-- Accept an invitation as the signed-in caller: links the record to the caller, whatever their
-- address. Single use. Returns {success, status, table_name, record_id}.
CREATE OR REPLACE FUNCTION public.accept_record_invitation(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_user UUID := metadata.current_user_id();
  v_inv metadata.record_invitations;
  v_ext metadata.user_profile_extensions;
  v_row JSONB;
  v_taken BOOLEAN;
BEGIN
  IF v_user IS NULL OR NOT EXISTS (SELECT 1 FROM metadata.civic_os_users WHERE id = v_user) THEN
    RAISE EXCEPTION 'Sign in to accept an invitation' USING ERRCODE = '42501';
  END IF;
  IF p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RETURN jsonb_build_object('success', false, 'status', 'invalid');
  END IF;

  -- Read without a lock to find the record, lock the record, then lock the invitation: record
  -- writes lock the record before their cancel trigger updates the invitation, so taking the
  -- invitation first could deadlock against them. A token never moves to another record.
  SELECT * INTO v_inv FROM metadata.record_invitations
  WHERE token_hash = sha256(convert_to(p_token, 'UTF8'));
  IF FOUND AND v_inv.status NOT IN ('failed', 'accepted') THEN
    SELECT * INTO v_ext FROM metadata.user_profile_extensions
    WHERE table_name = v_inv.table_name AND link_email_column IS NOT NULL;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'status', 'canceled');
    END IF;

    BEGIN
      v_row := metadata._record_for_invite(v_inv.table_name, v_inv.record_id);
    EXCEPTION WHEN no_data_found OR invalid_text_representation THEN
      RETURN jsonb_build_object('success', false, 'status', 'not_found');
    END;

    SELECT * INTO v_inv FROM metadata.record_invitations WHERE id = v_inv.id FOR UPDATE;
  END IF;

  IF NOT FOUND OR v_inv.status = 'failed' THEN
    RETURN jsonb_build_object('success', false, 'status', 'invalid');
  END IF;

  IF v_inv.status = 'accepted' THEN
    -- Opening the link again after accepting it is still a success for the person who accepted.
    RETURN jsonb_build_object('success', v_inv.accepted_by = v_user,
                              'status', CASE WHEN v_inv.accepted_by = v_user THEN 'accepted' ELSE 'already_used' END,
                              'table_name', v_inv.table_name, 'record_id', v_inv.record_id);
  END IF;

  -- Signing in with the invited address links the record at sign-in, which cancels the
  -- invitation; the person who now holds the record has what the invitation offered.
  IF v_row->>v_ext.user_fk_column = v_user::TEXT THEN
    UPDATE metadata.record_invitations
    SET status = 'accepted', accepted_by = v_user, accepted_at = now(), updated_at = now()
    WHERE id = v_inv.id;
    RETURN jsonb_build_object('success', true, 'status', 'accepted',
                              'table_name', v_inv.table_name, 'record_id', v_inv.record_id);
  END IF;

  IF v_inv.status = 'canceled' THEN
    RETURN jsonb_build_object('success', false, 'status', 'canceled');
  ELSIF v_inv.expires_at < now() THEN
    RETURN jsonb_build_object('success', false, 'status', 'expired');
  END IF;

  IF v_row->>v_ext.user_fk_column IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'status', 'already_linked');
  END IF;

  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1)', v_ext.table_name, v_ext.user_fk_column)
  INTO v_taken USING v_user;
  IF v_taken THEN
    RETURN jsonb_build_object('success', false, 'status', 'account_has_record');
  END IF;

  BEGIN
    -- Accepted first, so the cancel trigger the link fires leaves this invitation alone.
    UPDATE metadata.record_invitations
    SET status = 'accepted', accepted_by = v_user, accepted_at = now(), updated_at = now()
    WHERE id = v_inv.id;
    PERFORM metadata._set_record_user(v_inv.table_name, v_inv.record_id, v_user, 'invite', true);
  EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN jsonb_build_object('success', false, 'status', 'account_has_record');
  END;

  RETURN jsonb_build_object('success', true, 'status', 'accepted',
                            'table_name', v_inv.table_name, 'record_id', v_inv.record_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.accept_record_invitation(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.accept_record_invitation(TEXT) TO authenticated;

-- ============================================================================
-- 4. CANCELLATION
-- ============================================================================

-- AFTER UPDATE OF <email>, <user> OR DELETE on a linked table. Arguments: email column, user
-- column, primary key column. Cancels the record's open invitation when its address changes,
-- when it is linked another way, or when it is deleted.
CREATE OR REPLACE FUNCTION metadata.record_invite_cancel()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_old JSONB := to_jsonb(OLD);
  v_new JSONB;
  v_email_col TEXT := TG_ARGV[0];
  v_user_col TEXT := TG_ARGV[1];
  v_pk_col TEXT := TG_ARGV[2];
BEGIN
  IF TG_OP = 'UPDATE' THEN
    v_new := to_jsonb(NEW);
    IF v_new->>v_user_col IS NULL
       AND NULLIF(lower(btrim(v_old->>v_email_col)), '') IS NOT DISTINCT FROM NULLIF(lower(btrim(v_new->>v_email_col)), '')
       AND v_old->>v_pk_col IS NOT DISTINCT FROM v_new->>v_pk_col THEN
      RETURN NULL;
    END IF;
  END IF;

  UPDATE metadata.record_invitations
  SET status = 'canceled', updated_at = now()
  WHERE table_name = TG_TABLE_NAME AND record_id = v_old->>v_pk_col AND status IN ('sent', 'resent');
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.record_invite_cancel() FROM PUBLIC;

-- Installs or drops the cancel trigger with linking, next to the link triggers.
CREATE OR REPLACE FUNCTION metadata._record_invite_install(p_table NAME, p_email NAME, p_user NAME)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_pk NAME := metadata._record_pk_column(p_table);
BEGIN
  EXECUTE format(
    'CREATE OR REPLACE TRIGGER zz_civic_os_record_invite_cancel AFTER UPDATE OF %I, %I, %I OR DELETE ON public.%I '
    || 'FOR EACH ROW EXECUTE FUNCTION metadata.record_invite_cancel(%L, %L, %L)',
    p_email, p_user, v_pk, p_table, p_email, p_user, v_pk);
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_invite_install(NAME, NAME, NAME) FROM PUBLIC;

CREATE OR REPLACE FUNCTION metadata.user_profile_extensions_invite_install()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER  -- creates triggers on instance tables; the link check gates who changes the row
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') AND OLD.link_email_column IS NOT NULL THEN
    IF TG_OP = 'DELETE'
       OR NEW.link_email_column IS DISTINCT FROM OLD.link_email_column
       OR NEW.user_fk_column IS DISTINCT FROM OLD.user_fk_column
       OR NEW.table_name IS DISTINCT FROM OLD.table_name THEN
      IF to_regclass(format('public.%I', OLD.table_name)) IS NOT NULL THEN
        EXECUTE format('DROP TRIGGER IF EXISTS zz_civic_os_record_invite_cancel ON public.%I', OLD.table_name);
      END IF;
    ELSE
      RETURN NULL;
    END IF;
  END IF;

  IF TG_OP = 'DELETE' OR NEW.link_email_column IS NULL THEN
    RETURN NULL;
  END IF;

  PERFORM metadata._record_invite_install(NEW.table_name, NEW.link_email_column, NEW.user_fk_column);
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.user_profile_extensions_invite_install() FROM PUBLIC;

CREATE TRIGGER user_profile_extensions_invite_install
  AFTER INSERT OR UPDATE OR DELETE ON metadata.user_profile_extensions
  FOR EACH ROW EXECUTE FUNCTION metadata.user_profile_extensions_invite_install();

-- Tables linked before this migration.
DO $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT table_name, link_email_column, user_fk_column FROM metadata.user_profile_extensions
           WHERE link_email_column IS NOT NULL AND to_regclass(format('public.%I', table_name)) IS NOT NULL LOOP
    PERFORM metadata._record_invite_install(r.table_name, r.link_email_column, r.user_fk_column);
  END LOOP;
END;
$$;

-- ============================================================================
-- 5. BULK IMPORTS
-- ============================================================================

-- True for a request that carries X-Civic-OS-Import: 1, which the app's Excel import sends, so an
-- instance trigger can skip invitations for imported rows.
CREATE OR REPLACE FUNCTION metadata.is_bulk_import()
RETURNS BOOLEAN
LANGUAGE sql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
  SELECT COALESCE(NULLIF(current_setting('request.headers', true), '')::json->>'x-civic-os-import', '') = '1';
$$;

REVOKE EXECUTE ON FUNCTION metadata.is_bulk_import() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata.is_bulk_import() TO authenticated, web_anon;

-- ============================================================================
-- 6. TEMPLATE
-- ============================================================================

INSERT INTO metadata.notification_templates (name, description, subject_template, html_template, text_template, entity_type)
VALUES (
  'record_invitation',
  'Invitation to sign in, sent from a person''s record (invite_record_person)',
  'You''re invited to {{.Metadata.site_name}}',
  $html$<div style="font-family: sans-serif; max-width: 600px; margin: 0 auto;">
    <h2 style="color: #3B82F6;">You're invited to {{.Metadata.site_name}}</h2>
    <p>{{if .Entity.first_name}}Hello {{.Entity.first_name}},{{else}}Hello,{{end}}</p>
    <p>{{if .Entity.inviter_name}}{{.Entity.inviter_name}} has invited you{{else}}You have been invited{{end}} to sign in to {{.Metadata.site_name}}, where you can see and update your information.</p>
    <p style="margin: 24px 0;">
        <a href="{{.Metadata.site_url}}/invite/{{.Entity.token}}" style="background-color: #3B82F6; color: #ffffff; padding: 12px 24px; text-decoration: none; border-radius: 6px; display: inline-block;">Accept invitation</a>
    </p>
    <p>This invitation was sent to {{.Entity.email}}. When you open the link, sign in with an account that uses that address, or create one there. Another account you already use works too. The link works once and expires on {{.Entity.expires_on}}.</p>
    <p style="color: #6b7280; font-size: 14px;">If you were not expecting this invitation, you can ignore this email.</p>
</div>$html$,
  $text$You're invited to {{.Metadata.site_name}}

{{if .Entity.first_name}}Hello {{.Entity.first_name}},{{else}}Hello,{{end}}

{{if .Entity.inviter_name}}{{.Entity.inviter_name}} has invited you{{else}}You have been invited{{end}} to sign in to {{.Metadata.site_name}}, where you can see and update your information.

Accept the invitation: {{.Metadata.site_url}}/invite/{{.Entity.token}}

This invitation was sent to {{.Entity.email}}. When you open the link, sign in with an account that uses that address, or create one there. Another account you already use works too. The link works once and expires on {{.Entity.expires_on}}.

If you were not expecting this invitation, you can ignore this email.$text$,
  NULL
)
ON CONFLICT (name) DO NOTHING;

-- ============================================================================
-- 7. PROFILE UPDATED EMAIL
-- ============================================================================

INSERT INTO metadata.notification_templates (name, description, subject_template, html_template, text_template, entity_type)
VALUES (
  'record_linked',
  'Sent to an account when staff link a person''s record to it (a record write, or an invite or create account that links at once)',
  'Your {{.Metadata.site_name}} profile has been updated',
  $html$<div style="font-family: sans-serif; max-width: 600px; margin: 0 auto;">
    <h2 style="color: #3B82F6;">Your profile has been updated</h2>
    <p>{{if .Entity.first_name}}Hello {{.Entity.first_name}},{{else}}Hello,{{end}}</p>
    <p>Information about you{{if .Entity.profile_name}} ({{.Entity.profile_name}}){{end}} has been added to your {{.Metadata.site_name}} profile. It is linked to your account for {{.Entity.email}}.</p>
    <p style="margin: 24px 0;">
        <a href="{{.Metadata.site_url}}/profile" style="background-color: #3B82F6; color: #ffffff; padding: 12px 24px; text-decoration: none; border-radius: 6px; display: inline-block;">Sign in</a>
    </p>
    <p>Sign in with {{.Entity.email}} to see and update it.</p>
</div>$html$,
  $text$Your profile has been updated

{{if .Entity.first_name}}Hello {{.Entity.first_name}},{{else}}Hello,{{end}}

Information about you{{if .Entity.profile_name}} ({{.Entity.profile_name}}){{end}} has been added to your {{.Metadata.site_name}} profile. It is linked to your account for {{.Entity.email}}.

Sign in: {{.Metadata.site_url}}/profile

Sign in with {{.Entity.email}} to see and update it.$text$,
  NULL
)
ON CONFLICT (name) DO NOTHING;

-- Tells an account that staff linked a record to it. Called only where staff link a record
-- (the record write trigger and _record_invite_link_now), after the link was written; a sign-in,
-- an accepted invitation and the provisioning callback link a record the person asked for.
CREATE OR REPLACE FUNCTION metadata._record_link_notify(p_table NAME, p_record_id TEXT, p_user_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_ext metadata.user_profile_extensions;
  v_row JSONB;
BEGIN
  SELECT * INTO v_ext FROM metadata.user_profile_extensions e
  WHERE e.table_name = p_table AND e.link_email_column IS NOT NULL;
  -- create_notification() raises on a missing template: an instance that deleted it sends none,
  -- and its record saves still succeed.
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM metadata.notification_templates WHERE name = 'record_linked') THEN
    RETURN;
  END IF;

  EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE %I = CAST($1 AS %s)',
                 p_table, metadata._record_pk_column(p_table), metadata._record_pk_type(p_table))
  INTO v_row USING p_record_id;

  PERFORM public.create_notification(
    p_user_id := p_user_id,
    p_template_name := 'record_linked',
    p_entity_type := p_table::TEXT,
    p_entity_id := p_record_id,
    p_entity_data := jsonb_build_object(
      'email', btrim(v_row->>v_ext.link_email_column),
      'first_name', CASE WHEN v_ext.link_first_name_column IS NOT NULL
                         THEN COALESCE(btrim(v_row->>v_ext.link_first_name_column), '') ELSE '' END,
      'profile_name', COALESCE(v_ext.display_name, '')));
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_link_notify(NAME, TEXT, UUID) FROM PUBLIC;

-- The v0.95.0 trigger, now telling the account when a record write links it.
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

  IF metadata._set_record_user(TG_TABLE_NAME, v_record_id, v_users[1], 'record_write', true) = 1 THEN
    PERFORM metadata._record_link_notify(TG_TABLE_NAME, v_record_id, v_users[1]);
  END IF;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.record_link_trigger() FROM PUBLIC;

COMMIT;
