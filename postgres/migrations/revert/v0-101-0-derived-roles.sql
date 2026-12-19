-- Revert civic_os:v0-101-0-derived-roles from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Restores every function and the schema_cache_versions view from their definitions before
-- v0.101.0, then drops the rules table, the guards and metadata.roles.is_derived. Derived roles are
-- kept as ordinary roles (their dashboard_roles and permission_roles rows stay); delete or reassign
-- them by hand before reverting if they should go.

BEGIN;

-- Translations: delete only rows still holding the seeded text (an integrator-edited row stays)
DELETE FROM metadata.translations t
USING (VALUES
  ('permissions.derived_badge', 'en', 'Derived'),
  ('permissions.derived_badge', 'es', 'Derivado'),
  ('permissions.derived_badge', 'ar', 'مشتق'),
  ('permissions.derived_badge', 'fr', 'Dérivé'),
  ('permissions.derived_badge', 'de', 'Abgeleitet'),
  ('permissions.derived_badge', 'ps', 'مشتق'),
  ('permissions.derived_hint', 'en', 'Profile records give this role, so it cannot be assigned to users or delegated.'),
  ('permissions.derived_hint', 'es', 'Los registros de perfil otorgan este rol, por lo que no se puede asignar a usuarios ni delegar.'),
  ('permissions.derived_hint', 'ar', 'تمنح سجلات الملف الشخصي هذا الدور، لذا لا يمكن إسناده إلى المستخدمين أو تفويضه.'),
  ('permissions.derived_hint', 'fr', 'Les fiches de profil donnent ce rôle : il ne peut donc être ni attribué aux utilisateurs ni délégué.'),
  ('permissions.derived_hint', 'de', 'Profildatensätze vergeben diese Rolle, daher kann sie weder Benutzern zugewiesen noch delegiert werden.'),
  ('permissions.derived_hint', 'ps', 'د پروفایل ریکارډونه دا رول ورکوي، نو کاروونکو ته نه ورکول کیږي او نه سپارل کیږي.')
) AS seeded(source_key, locale, translated_text)
WHERE t.source_type = 'ui' AND t.source_key = seeded.source_key
  AND t.locale = seeded.locale AND t.translated_text = seeded.translated_text;

-- schema_cache_versions: back to timestamptz versions without the roles row (v0.100.0)
DROP VIEW public.schema_cache_versions;

CREATE VIEW public.schema_cache_versions AS
SELECT 'entities'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(entities.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities), ( SELECT COALESCE(max(permissions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permissions), ( SELECT COALESCE(max(roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.roles), ( SELECT COALESCE(max(permission_roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permission_roles)) AS version
UNION ALL
 SELECT 'properties'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(properties.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.properties), ( SELECT COALESCE(max(validations.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.validations), ( SELECT COALESCE(max(dimensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.dimensions)) AS version
UNION ALL
 SELECT 'constraint_messages'::text AS cache_name,
    ( SELECT COALESCE(max(constraint_messages.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.constraint_messages) AS version
UNION ALL
 SELECT 'introspection'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(rpc_functions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_functions), ( SELECT COALESCE(max(database_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.database_triggers), ( SELECT COALESCE(max(rpc_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_entity_effects), ( SELECT COALESCE(max(trigger_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.trigger_entity_effects), ( SELECT COALESCE(max(notification_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.notification_triggers)) AS version
UNION ALL
 SELECT 'categories'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(categories.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.categories), ( SELECT COALESCE(max(category_groups.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.category_groups)) AS version
UNION ALL
 SELECT 'translations'::text AS cache_name,
    ( SELECT COALESCE(max(translations_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.translations_version) AS version
UNION ALL
 SELECT 'profile_extensions'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(user_profile_extensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.user_profile_extensions), ( SELECT COALESCE(max(e.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities e JOIN metadata.user_profile_extensions x ON x.table_name = e.table_name)) AS version
UNION ALL
 SELECT 'instance_config'::text AS cache_name,
    ( SELECT COALESCE(max(instance_config.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.instance_config) AS version
UNION ALL
 SELECT 'statuses'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(statuses.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.statuses), ( SELECT COALESCE(max(status_types.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.status_types)) AS version
UNION ALL
 SELECT 'menu'::text AS cache_name,
    ( SELECT COALESCE(max(menu_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.menu_version) AS version
UNION ALL
 SELECT 'reports'::text AS cache_name,
    ( SELECT COALESCE(max(reports_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.reports_version) AS version;

COMMENT ON VIEW public.schema_cache_versions IS
    'Cache version timestamps for frontend cache invalidation. Includes entities, properties,
     constraint_messages, introspection, categories, translations, profile_extensions, instance_config,
     statuses, menu, and reports. The properties version also follows metadata.dimensions since v0.86.0, and the
     profile_extensions version follows the metadata.entities rows of extension tables since v0.100.0.';


GRANT SELECT ON public.schema_cache_versions TO web_anon, authenticated;

-- Functions (definitions before v0.101.0)
CREATE OR REPLACE FUNCTION metadata.check_jwt()
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_mode TEXT;
  v_method TEXT;
  v_path TEXT;
BEGIN
  -- Step 1: Set role based on JWT (existing behavior)
  IF current_setting('request.jwt.claims', true)::json->>'sub' IS NOT NULL THEN
    EXECUTE 'SET LOCAL ROLE authenticated';
  ELSE
    EXECUTE 'SET LOCAL ROLE web_anon';
  END IF;

  -- Step 2: Check maintenance mode
  v_mode := coalesce(nullif(current_setting('app.settings.maintenance_mode', true), ''), 'off');

  IF v_mode = 'off' THEN
    RETURN;
  END IF;

  -- Step 3: Admin bypass — let admins through with a header flag
  IF metadata.is_admin() THEN
    PERFORM set_config(
      'response.headers',
      '[{"X-Maintenance-Mode": "' || v_mode || '-admin"}, {"Access-Control-Expose-Headers": "X-Maintenance-Mode"}]',
      true
    );
    RETURN;
  END IF;

  -- Step 4: Full maintenance — block everything
  IF v_mode = 'full' THEN
    RAISE EXCEPTION 'System is undergoing maintenance'
      USING ERRCODE = 'PT503';
  END IF;

  -- Step 5: Read-only maintenance — block write methods
  IF v_mode = 'readonly' THEN
    PERFORM set_config(
      'response.headers',
      '[{"X-Maintenance-Mode": "readonly"}, {"Access-Control-Expose-Headers": "X-Maintenance-Mode"}]',
      true
    );

    v_method := upper(coalesce(current_setting('request.method', true), 'GET'));
    v_path := coalesce(current_setting('request.path', true), '');

    -- Block write methods on table endpoints.
    -- Allow POST to /rpc/* paths: PostgREST RPCs always use POST even for
    -- read-only functions (get_dashboards, get_translations, etc.).
    -- Write RPCs are still protected by their own SECURITY DEFINER/RLS logic.
    IF v_method IN ('POST', 'PATCH', 'PUT', 'DELETE') THEN
      IF v_method = 'POST' AND v_path LIKE '/rpc/%' THEN
        -- Allow RPC calls through in readonly mode
        NULL;
      ELSE
        RAISE EXCEPTION 'System is in read-only maintenance mode'
          USING ERRCODE = 'PT503';
      END IF;
    END IF;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION metadata.get_user_roles()
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
AS $function$
DECLARE
  jwt_claims JSON;
  jwt_sub TEXT;
  roles_array TEXT[];
  request_headers JSON;
  impersonate_header TEXT;
BEGIN
  -- Get full JWT claims as JSON
  BEGIN
    jwt_claims := current_setting('request.jwt.claims', true)::JSON;
  EXCEPTION WHEN OTHERS THEN
    RETURN ARRAY['anonymous'];
  END;

  IF jwt_claims IS NULL THEN
    RETURN ARRAY['anonymous'];
  END IF;

  -- Extract sub from JSON claims
  jwt_sub := jwt_claims->>'sub';

  IF jwt_sub IS NULL OR jwt_sub = '' THEN
    RETURN ARRAY['anonymous'];
  END IF;

  -- Get real roles from JWT (removed dead client-specific fallback in v0.41.2)
  BEGIN
    IF jwt_claims->'realm_access'->'roles' IS NOT NULL THEN
      SELECT ARRAY(SELECT json_array_elements_text(jwt_claims->'realm_access'->'roles'))
      INTO roles_array;
    ELSIF jwt_claims->'roles' IS NOT NULL THEN
      SELECT ARRAY(SELECT json_array_elements_text(jwt_claims->'roles'))
      INTO roles_array;
    ELSE
      roles_array := ARRAY[]::TEXT[];
    END IF;
  EXCEPTION WHEN OTHERS THEN
    roles_array := ARRAY[]::TEXT[];
  END;

  -- Check for impersonation header (only if real user is admin)
  IF 'admin' = ANY(roles_array) THEN
    BEGIN
      request_headers := current_setting('request.headers', true)::JSON;
      -- PostgREST lowercases header names
      impersonate_header := request_headers->>'x-impersonate-roles';

      IF impersonate_header IS NOT NULL AND impersonate_header != '' THEN
        -- Parse comma-separated roles and return them
        SELECT ARRAY(
          SELECT trim(unnest(string_to_array(impersonate_header, ',')))
        ) INTO roles_array;

        RETURN roles_array;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      -- Header not present or invalid JSON, continue with real roles
      NULL;
    END;
  END IF;

  -- Return real roles
  RETURN roles_array;
END;
$function$;

CREATE OR REPLACE FUNCTION metadata.trg_roles_sync_keycloak()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'metadata', 'public'
AS $function$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- Skip built-in roles — these exist in Keycloak realm config already
    IF NEW.role_key IN ('anonymous', 'user', 'admin', 'editor', 'manager') THEN
      RETURN NEW;
    END IF;

    INSERT INTO metadata.river_job (kind, args, queue, priority, max_attempts, scheduled_at, state)
    VALUES (
      'sync_keycloak_role',
      jsonb_build_object(
        'role_name', NEW.role_key,
        'description', COALESCE(NEW.description, ''),
        'action', 'create'
      ),
      'user_provisioning',
      1,
      5,
      NOW(),
      'available'
    );

    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    INSERT INTO metadata.river_job (kind, args, queue, priority, max_attempts, scheduled_at, state)
    VALUES (
      'sync_keycloak_role',
      jsonb_build_object(
        'role_name', OLD.role_key,
        'description', '',
        'action', 'delete'
      ),
      'user_provisioning',
      1,
      5,
      NOW(),
      'available'
    );

    RETURN OLD;
  END IF;

  RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_manageable_roles()
 RETURNS TABLE(role_id smallint, display_name text, description text, role_key text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'metadata', 'public'
AS $function$
DECLARE
    v_user_roles TEXT[];
BEGIN
    IF is_admin() THEN
        RETURN QUERY
        SELECT r.id, r.display_name::TEXT, r.description::TEXT, r.role_key::TEXT
        FROM metadata.roles r
        WHERE NOT metadata.is_keycloak_system_role(r.display_name)
          AND r.role_key != 'anonymous'
        ORDER BY r.display_name;
        RETURN;
    END IF;

    v_user_roles := get_user_roles();

    RETURN QUERY
    SELECT DISTINCT r.id, r.display_name::TEXT, r.description::TEXT, r.role_key::TEXT
    FROM metadata.role_can_manage rcm
    JOIN metadata.roles mr ON mr.id = rcm.manager_role_id
    JOIN metadata.roles r ON r.id = rcm.managed_role_id
    WHERE mr.role_key = ANY(v_user_roles)
      AND r.role_key != 'anonymous'
    ORDER BY r.display_name;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_user_default_dashboard()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'metadata'
AS $function$
DECLARE
  v_user_id UUID;
  v_dashboard_id INT;
  v_roles TEXT[];
BEGIN
  v_user_id := public.current_user_id();
  v_roles := public.get_user_roles();

  -- Tier 1: user preference, unless the user can no longer see that dashboard
  IF v_user_id IS NOT NULL THEN
    SELECT default_dashboard_id INTO v_dashboard_id
    FROM metadata.user_dashboard_preferences
    WHERE user_id = v_user_id;

    IF v_dashboard_id IS NOT NULL AND metadata.can_see_dashboard(v_dashboard_id) THEN
      RETURN v_dashboard_id;
    END IF;
  END IF;

  -- Tier 2: role default (highest priority among the caller's roles; anonymous callers use the anonymous role)
  SELECT dr.dashboard_id INTO v_dashboard_id
  FROM metadata.dashboard_roles dr
  JOIN metadata.roles r ON r.id = dr.role_id
  WHERE dr.mode = 'default'
    AND r.role_key = ANY(v_roles)
    AND metadata.can_see_dashboard(dr.dashboard_id)
  ORDER BY dr.priority DESC, dr.dashboard_id
  LIMIT 1;

  IF v_dashboard_id IS NOT NULL THEN
    RETURN v_dashboard_id;
  END IF;

  -- Tier 3: system default, if the caller can see it (tiers 2 and 3 check too, like tier 1)
  SELECT d.id INTO v_dashboard_id
  FROM metadata.dashboards d
  WHERE d.is_default = TRUE
    AND d.is_public = TRUE
    AND metadata.dashboard_visible(d.id, d.is_public, d.created_by)
  LIMIT 1;

  IF v_dashboard_id IS NOT NULL THEN
    RETURN v_dashboard_id;
  END IF;

  -- Tier 4: nothing above applied, so the first dashboard the caller can see. Listed dashboards come
  -- first, so a user is not dropped onto a drill-down page; an unlisted one is still better than none.
  SELECT d.id INTO v_dashboard_id
  FROM metadata.dashboards d
  WHERE metadata.dashboard_visible(d.id, d.is_public, d.created_by)
  ORDER BY d.show_in_selector DESC, d.sort_order, d.id
  LIMIT 1;

  RETURN v_dashboard_id;
END;
$function$;

DROP FUNCTION public.get_roles();

CREATE FUNCTION public.get_roles()
 RETURNS TABLE(id smallint, display_name text, description text, role_key text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
AS $function$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin access required';
  END IF;

  RETURN QUERY
  SELECT r.id, r.display_name, r.description, r.role_key::TEXT
  FROM metadata.roles r
  WHERE NOT metadata.is_keycloak_system_role(r.display_name)
  ORDER BY r.id;
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.get_roles() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_roles() TO authenticated;

-- Guards and derived-role objects
DROP TRIGGER IF EXISTS role_can_manage_derived_check ON metadata.role_can_manage;
DROP FUNCTION IF EXISTS metadata.role_can_manage_derived_check();
DROP TRIGGER IF EXISTS user_roles_derived_check ON metadata.user_roles;
DROP FUNCTION IF EXISTS metadata.user_roles_derived_check();

DROP FUNCTION IF EXISTS public.add_profile_extension_role(NAME, TEXT, TEXT, NAME, TEXT[]);
DROP TABLE IF EXISTS metadata.profile_extension_roles;
DROP FUNCTION IF EXISTS metadata.profile_extension_roles_check();
DROP FUNCTION IF EXISTS metadata._impersonating();
DROP FUNCTION IF EXISTS metadata._derived_role_keys(UUID);
DROP FUNCTION IF EXISTS metadata._extension_user_column(NAME);

DROP TRIGGER IF EXISTS trg_roles_zz_derived_check ON metadata.roles;
DROP FUNCTION IF EXISTS metadata.roles_derived_check();
ALTER TABLE metadata.roles DROP COLUMN IF EXISTS is_derived;

NOTIFY pgrst, 'reload schema';

COMMIT;
