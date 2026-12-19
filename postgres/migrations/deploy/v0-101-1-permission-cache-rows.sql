-- Deploy civic_os:v0-101-1-permission-cache-rows to pg
-- requires: v0-101-0-derived-roles
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Permission caches follow each caller's roles. Until v0.101.0 the entities row of
-- schema_cache_versions folded in the latest updated_at of permissions, roles and permission_roles,
-- so a grant moved it for everyone and a revoke (a DELETE, which leaves no updated_at behind)
-- moved it for no one: open browsers and MCP sessions kept a revoked permission until a reload.
--
--   1. metadata.touch_roles_for_grants(): a role's updated_at moves whenever its grants change
--      (permission_roles insert, update, delete or truncate, and an update of a permission it holds)
--   2. schema_cache_versions: the entities row follows metadata.entities only, and the roles row is,
--      per caller, the md5 of each of the caller's roles with that role's updated_at, so a grant or
--      revoke moves it only for the holders of the role it changed
--
-- Derived roles (v0.101.0) keep working: get_user_roles() lists them, so a derived role appearing or
-- ending changes the caller's list and the row with it.

BEGIN;

-- ============================================================================
-- 1. Touch a role when its grants change
-- ============================================================================
-- Statement-level, with transition tables: a bulk grant updates each role once. SECURITY INVOKER:
-- permission_roles is written only by the deployment role and by definer functions owned by it,
-- which may update metadata.roles. The touch changes only updated_at, so the role key and derived
-- guards pass and the Keycloak sync trigger (INSERT and DELETE only) queues nothing.

CREATE FUNCTION metadata.touch_roles_for_grants()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  IF TG_OP = 'TRUNCATE' THEN
    UPDATE metadata.roles SET updated_at = now();
  ELSIF TG_TABLE_NAME = 'permissions' THEN
    -- A permission changed (renamed table or kind): its holders' grants mean something else now
    UPDATE metadata.roles r SET updated_at = now()
    WHERE r.id IN (SELECT pr.role_id FROM metadata.permission_roles pr
                   WHERE pr.permission_id IN (SELECT id FROM new_rows UNION SELECT id FROM old_rows));
  ELSIF TG_OP = 'INSERT' THEN
    UPDATE metadata.roles r SET updated_at = now()
    WHERE r.id IN (SELECT role_id FROM new_rows);
  ELSIF TG_OP = 'DELETE' THEN
    UPDATE metadata.roles r SET updated_at = now()
    WHERE r.id IN (SELECT role_id FROM old_rows);
  ELSE
    -- UPDATE: a row moved between roles or permissions touches both sides
    UPDATE metadata.roles r SET updated_at = now()
    WHERE r.id IN (SELECT role_id FROM new_rows UNION SELECT role_id FROM old_rows);
  END IF;
  RETURN NULL;
END;
$$;

COMMENT ON FUNCTION metadata.touch_roles_for_grants() IS
  'Trigger: sets metadata.roles.updated_at for every role whose grants a statement on permission_roles '
  'or permissions changed, so the per-caller roles row of schema_cache_versions moves for its holders. '
  'Added in v0.101.1.';

REVOKE EXECUTE ON FUNCTION metadata.touch_roles_for_grants() FROM PUBLIC;

CREATE TRIGGER trg_permission_roles_touch_roles_insert
  AFTER INSERT ON metadata.permission_roles
  REFERENCING NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION metadata.touch_roles_for_grants();

CREATE TRIGGER trg_permission_roles_touch_roles_update
  AFTER UPDATE ON metadata.permission_roles
  REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION metadata.touch_roles_for_grants();

CREATE TRIGGER trg_permission_roles_touch_roles_delete
  AFTER DELETE ON metadata.permission_roles
  REFERENCING OLD TABLE AS old_rows
  FOR EACH STATEMENT EXECUTE FUNCTION metadata.touch_roles_for_grants();

CREATE TRIGGER trg_permission_roles_touch_roles_truncate
  AFTER TRUNCATE ON metadata.permission_roles
  FOR EACH STATEMENT EXECUTE FUNCTION metadata.touch_roles_for_grants();

CREATE TRIGGER trg_permissions_touch_roles_update
  AFTER UPDATE ON metadata.permissions
  REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION metadata.touch_roles_for_grants();

-- ============================================================================
-- 2. schema_cache_versions: entities without permissions, roles per caller
-- ============================================================================
-- Re-created from v0.101.0 with DROP and CREATE; it stays a definer view (allowlisted: the roles
-- row reads the caller's own roles through get_user_roles(), which every API role may call) and
-- its grants are repeated. Role versions are epoch seconds, so the row does not depend on the
-- session's TimeZone or DateStyle.

DROP VIEW public.schema_cache_versions;

CREATE VIEW public.schema_cache_versions AS
SELECT 'entities'::text AS cache_name,
    ( SELECT COALESCE(max(entities.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities)::text AS version
UNION ALL
 SELECT 'properties'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(properties.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.properties), ( SELECT COALESCE(max(validations.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.validations), ( SELECT COALESCE(max(dimensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.dimensions))::text AS version
UNION ALL
 SELECT 'constraint_messages'::text AS cache_name,
    ( SELECT COALESCE(max(constraint_messages.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.constraint_messages)::text AS version
UNION ALL
 SELECT 'introspection'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(rpc_functions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_functions), ( SELECT COALESCE(max(database_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.database_triggers), ( SELECT COALESCE(max(rpc_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_entity_effects), ( SELECT COALESCE(max(trigger_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.trigger_entity_effects), ( SELECT COALESCE(max(notification_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.notification_triggers))::text AS version
UNION ALL
 SELECT 'categories'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(categories.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.categories), ( SELECT COALESCE(max(category_groups.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.category_groups))::text AS version
UNION ALL
 SELECT 'translations'::text AS cache_name,
    ( SELECT COALESCE(max(translations_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.translations_version)::text AS version
UNION ALL
 SELECT 'profile_extensions'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(user_profile_extensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.user_profile_extensions), ( SELECT COALESCE(max(e.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities e JOIN metadata.user_profile_extensions x ON x.table_name = e.table_name))::text AS version
UNION ALL
 SELECT 'instance_config'::text AS cache_name,
    ( SELECT COALESCE(max(instance_config.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.instance_config)::text AS version
UNION ALL
 SELECT 'statuses'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(statuses.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.statuses), ( SELECT COALESCE(max(status_types.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.status_types))::text AS version
UNION ALL
 SELECT 'menu'::text AS cache_name,
    ( SELECT COALESCE(max(menu_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.menu_version)::text AS version
UNION ALL
 SELECT 'reports'::text AS cache_name,
    ( SELECT COALESCE(max(reports_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.reports_version)::text AS version
UNION ALL
 SELECT 'roles'::text AS cache_name,
    ( SELECT md5(COALESCE(string_agg(k.role_key || ':' || COALESCE(extract(epoch FROM r.updated_at)::text, ''),
                                     ',' ORDER BY k.role_key), ''))
           FROM ( SELECT DISTINCT unnest(metadata.get_user_roles()) AS role_key) k
             LEFT JOIN metadata.roles r ON r.role_key::text = k.role_key) AS version;

COMMENT ON VIEW public.schema_cache_versions IS
    'Cache versions for frontend cache invalidation, compared for equality only (text since v0.101.0). '
    'Includes entities, properties, constraint_messages, introspection, categories, translations, '
    'profile_extensions, instance_config, statuses, menu, reports and roles. The properties version also '
    'follows metadata.dimensions since v0.86.0, and the profile_extensions version follows the '
    'metadata.entities rows of extension tables since v0.100.0. The roles row is per caller: since v0.101.1 '
    'the md5 of each of the caller''s roles (get_user_roles(), derived roles included) with that role''s '
    'updated_at, which moves when its grants change; the entities row no longer follows permissions.';

GRANT SELECT ON public.schema_cache_versions TO web_anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
