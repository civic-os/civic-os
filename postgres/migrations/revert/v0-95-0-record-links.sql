-- Revert civic_os:v0-95-0-record-links from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

DELETE FROM metadata.constraint_messages
WHERE constraint_name IN ('record_link_duplicate_email', 'record_link_account_has_record');

-- Per-table objects first, while the config still names the tables.
DO $$
DECLARE
  v_table NAME;
BEGIN
  FOR v_table IN SELECT table_name FROM metadata.user_profile_extensions WHERE link_email_column IS NOT NULL LOOP
    PERFORM metadata._record_link_drop_objects(v_table);
  END LOOP;
END;
$$;

DROP VIEW IF EXISTS public.record_link_problems;
DROP VIEW IF EXISTS public.record_link_history;

DROP FUNCTION IF EXISTS public.dismiss_record_link_problem(BIGINT);
DROP FUNCTION IF EXISTS public.move_profile_record(NAME, TEXT, UUID);
DROP FUNCTION IF EXISTS public.unlink_profile_record(NAME, TEXT);

-- Restore the v0.74.0 refresh_current_user() before dropping what the new one calls.
CREATE OR REPLACE FUNCTION public.refresh_current_user()
RETURNS metadata.civic_os_users AS $$
DECLARE
  v_user_id UUID;
  v_display_name TEXT;
  v_email TEXT;
  v_first_name TEXT;
  v_last_name TEXT;
  v_user_roles TEXT[];
  v_role_name TEXT;
  v_role_id SMALLINT;
  v_filtered_roles TEXT[] := '{}';
  v_result metadata.civic_os_users;
  v_rows_inserted INT;
BEGIN
  v_user_id := public.current_user_id();
  v_display_name := public.current_user_name();
  v_email := public.current_user_email();

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'No authenticated user found in JWT';
  END IF;

  IF v_display_name IS NULL OR v_display_name = '' THEN
    RAISE EXCEPTION 'No display name found in JWT (name or preferred_username claim required)';
  END IF;

  -- Read first_name/last_name from JWT given_name/family_name claims (OIDC standard)
  -- Fall back to last-space split of display_name for non-OIDC providers
  v_first_name := public.current_user_first_name();
  v_last_name := public.current_user_last_name();

  IF v_first_name IS NULL THEN
    -- Fallback: parse from display_name (supports non-Keycloak providers)
    -- "John Michael Doe" → first="John Michael", last="Doe"
    -- "SingleName" → first="SingleName", last=NULL
    IF position(' ' IN TRIM(v_display_name)) > 0 THEN
      v_last_name := split_part(TRIM(v_display_name), ' ',
                       array_length(string_to_array(TRIM(v_display_name), ' '), 1));
      v_first_name := TRIM(LEFT(TRIM(v_display_name),
                       length(TRIM(v_display_name)) - length(v_last_name) - 1));
    ELSE
      v_first_name := TRIM(v_display_name);
      v_last_name := NULL;
    END IF;
  END IF;

  -- Insert-only user record (no update on conflict).
  -- First login: creates the record. Subsequent logins: no-op.
  -- After first login, profile data is managed by:
  --   Users: /profile page → update_own_profile() RPC
  --   Admins: User Management → update_user_info() RPC
  INSERT INTO metadata.civic_os_users (id, display_name, created_at, updated_at)
  VALUES (v_user_id, public.format_public_display_name(v_display_name), NOW(), NOW())
  ON CONFLICT (id) DO NOTHING;

  -- Track whether this is a genuinely new user (not just zero roles).
  -- ROW_COUNT from INSERT ... ON CONFLICT DO NOTHING: 1 = new user, 0 = existing.
  -- Checking civic_os_users (not user_roles) is deliberate: an admin could revoke
  -- ALL roles, making the user look "new" if we checked user_roles, and
  -- re-bootstrapping from JWT would undo the admin's revocation.
  GET DIAGNOSTICS v_rows_inserted = ROW_COUNT;

  -- Insert-only private user record (same rationale as above).
  -- NOTE: phone is intentionally excluded — database is the authority for phone,
  -- not JWT claims. Phone is managed via profile page and admin UI (since v0.65.0).
  -- last_login_at is set on INSERT but also updated below for returning users.
  INSERT INTO metadata.civic_os_users_private (id, display_name, email, first_name, last_name, last_login_at, created_at, updated_at)
  VALUES (v_user_id, v_display_name, v_email, v_first_name, v_last_name, NOW(), NOW(), NOW())
  ON CONFLICT (id) DO UPDATE
    SET last_login_at = NOW();

  -- Existing user: skip all role sync. Civic OS admin manages roles after first login.
  IF v_rows_inserted = 0 THEN
    SELECT * INTO v_result FROM metadata.civic_os_users WHERE id = v_user_id;
    RETURN v_result;
  END IF;

  -- === FIRST LOGIN ONLY: Bootstrap roles from JWT ===

  -- Use get_real_user_roles() to ignore impersonation header (v0.41.2 fix)
  v_user_roles := public.get_real_user_roles();

  -- Phase 1: Build filtered roles array (skip system roles, auto-create unknown)
  FOREACH v_role_name IN ARRAY v_user_roles
  LOOP
    IF metadata.is_keycloak_system_role(v_role_name) THEN
      CONTINUE;
    END IF;

    -- Lookup role_id by role_key (JWT role names match role_key)
    SELECT id INTO v_role_id
    FROM metadata.roles
    WHERE role_key = v_role_name;

    -- If role doesn't exist, auto-create it from JWT claim.
    -- Explicitly set role_key = display_name to match the Keycloak role name
    -- (bypasses trigger's snake_case transformation for JWT-sourced roles).
    IF v_role_id IS NULL THEN
      INSERT INTO metadata.roles (display_name, role_key)
      VALUES (v_role_name, v_role_name)
      RETURNING id INTO v_role_id;

      RAISE NOTICE 'Auto-created role "%" from JWT', v_role_name;
    END IF;

    v_filtered_roles := array_append(v_filtered_roles, v_role_name);
  END LOOP;

  -- Phase 2 (DELETE) removed entirely — this was the cascade bug.
  -- Roles are only removed by admin action (revoke_user_role RPC),
  -- which correctly syncs to Keycloak via trigger + worker.

  -- Phase 3: Insert roles from JWT (first login only; triggers fire assign jobs)
  INSERT INTO metadata.user_roles (user_id, role_id, synced_at)
  SELECT v_user_id, r.id, NOW()
  FROM metadata.roles r
  WHERE r.role_key = ANY(v_filtered_roles)
    AND NOT EXISTS (
      SELECT 1 FROM metadata.user_roles ur
      WHERE ur.user_id = v_user_id AND ur.role_id = r.id
    );

  -- Phase 4 (touch synced_at) removed — unnecessary on first login.

  SELECT * INTO v_result
  FROM metadata.civic_os_users
  WHERE id = v_user_id;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

COMMENT ON FUNCTION public.refresh_current_user() IS
    'First-login bootstrapper: creates user record and syncs roles from JWT on
     first login only. Subsequent logins only update last_login_at. Civic OS is
     the sole authority for user data and roles after initial bootstrap. Users
     update their own profile via /profile page (update_own_profile RPC), admins
     via User Management (update_user_info RPC). Role changes flow one way:
     Civic OS DB → Keycloak via trigger + worker pipeline. Phone excluded from
     JWT sync since v0.65.0 (database is the authority for phone).
     Fixed in v0.74.0 to eliminate the role sync cascade bug (see
     docs/notes/ROLE_SYNC_CASCADE_BUG.md). Preserves v0.41.2 fix:
     uses get_real_user_roles() to prevent impersonation poisoning.';

REVOKE EXECUTE ON FUNCTION public.refresh_current_user() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.refresh_current_user() TO authenticated;

DROP FUNCTION IF EXISTS metadata.link_records_for_user(UUID);

DROP TRIGGER IF EXISTS user_profile_extensions_link_install ON metadata.user_profile_extensions;
DROP TRIGGER IF EXISTS user_profile_extensions_link_check ON metadata.user_profile_extensions;
DROP FUNCTION IF EXISTS metadata.user_profile_extensions_link_install();
DROP FUNCTION IF EXISTS metadata.user_profile_extensions_link_check();
DROP FUNCTION IF EXISTS metadata.record_link_trigger();
DROP FUNCTION IF EXISTS metadata.record_link_check();
DROP FUNCTION IF EXISTS metadata._record_link_candidates(NAME, TEXT, TEXT);
DROP FUNCTION IF EXISTS metadata._set_record_user(NAME, TEXT, UUID, TEXT, BOOLEAN);
DROP FUNCTION IF EXISTS metadata._record_link_problem(TEXT, NAME, TEXT, TEXT, UUID);
DROP FUNCTION IF EXISTS metadata._record_link_drop_objects(NAME);
DROP FUNCTION IF EXISTS metadata._record_link_index_name(NAME);
DROP FUNCTION IF EXISTS metadata._record_pk_type(NAME);
DROP FUNCTION IF EXISTS metadata._record_pk_column(NAME);

-- The v0.66.1 view, without link_email_column.
DROP VIEW IF EXISTS public.user_profile_extensions;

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
  e.exempt_roles
FROM metadata.user_profile_extensions e
LEFT JOIN metadata.entities ent ON ent.table_name = e.table_name
ORDER BY e.sort_order, e.table_name;

ALTER VIEW public.user_profile_extensions SET (security_invoker = true);
GRANT SELECT ON public.user_profile_extensions TO web_anon, authenticated;

ALTER TABLE metadata.user_profile_extensions DROP COLUMN IF EXISTS link_email_column;

DROP TABLE IF EXISTS metadata.record_link_blocks;
DROP TABLE IF EXISTS metadata.record_link_problems;
DROP TABLE IF EXISTS metadata.record_links;

DROP FUNCTION IF EXISTS public.current_user_email_verified();
DROP TRIGGER IF EXISTS clear_email_verified_on_change ON metadata.civic_os_users_private;
DROP FUNCTION IF EXISTS metadata.clear_email_verified_on_change();
DROP INDEX IF EXISTS metadata.civic_os_users_private_verified_email;
ALTER TABLE metadata.civic_os_users_private DROP COLUMN IF EXISTS email_verified_at;

COMMIT;
