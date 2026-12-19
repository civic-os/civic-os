-- Revert civic_os:v0-101-1-permission-cache-rows from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Restores schema_cache_versions as v0.101.0 defined it (permissions folded into the entities row,
-- the roles row a hash of derived role keys) and drops the role touch triggers. Role updated_at
-- values the triggers set stay; nothing reads them as versions after the revert.

BEGIN;

DROP TRIGGER trg_permissions_touch_roles_update ON metadata.permissions;
DROP TRIGGER trg_permission_roles_touch_roles_truncate ON metadata.permission_roles;
DROP TRIGGER trg_permission_roles_touch_roles_delete ON metadata.permission_roles;
DROP TRIGGER trg_permission_roles_touch_roles_update ON metadata.permission_roles;
DROP TRIGGER trg_permission_roles_touch_roles_insert ON metadata.permission_roles;
DROP FUNCTION metadata.touch_roles_for_grants();

-- schema_cache_versions: back to v0.101.0
DROP VIEW public.schema_cache_versions;

CREATE VIEW public.schema_cache_versions AS
SELECT 'entities'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(entities.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities), ( SELECT COALESCE(max(permissions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permissions), ( SELECT COALESCE(max(roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.roles), ( SELECT COALESCE(max(permission_roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permission_roles))::text AS version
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
    md5(COALESCE(current_setting('civic_os.derived_roles', true), '')) AS version;

COMMENT ON VIEW public.schema_cache_versions IS
    'Cache versions for frontend cache invalidation, compared for equality only (text since v0.101.0). '
    'Includes entities, properties, constraint_messages, introspection, categories, translations, '
    'profile_extensions, instance_config, statuses, menu, reports and roles. The properties version also '
    'follows metadata.dimensions since v0.86.0, and the profile_extensions version follows the '
    'metadata.entities rows of extension tables since v0.100.0. The roles row (v0.101.0) is per caller: '
    'the md5 of the derived role keys check_jwt() computed for this request.';

GRANT SELECT ON public.schema_cache_versions TO web_anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
