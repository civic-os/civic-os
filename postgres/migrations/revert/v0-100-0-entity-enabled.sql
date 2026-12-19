-- Revert civic_os:v0-100-0-entity-enabled from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Turns every entity back on: drops set_entity_enabled(), the triggers, the flag column and the
-- two helper functions, and restores has_permission() as v0.36.0 left it, public.user_profile_extensions
-- as v0.96.0 left it, schema_cache_versions as v0.99.0 left it, schema_contract_hash() without its
-- setting, and public.schema_entities as v0.92.0 left it. A view column cannot be removed in place,
-- so schema_entities is dropped and re-created with everything built on it captured and re-created
-- around it (the v0.92.0 revert pattern). Which entities were off is lost.

BEGIN;

-- ============================================================================
-- 1. set_entity_enabled() and the triggers
-- ============================================================================

DROP FUNCTION public.set_entity_enabled(NAME, BOOLEAN);
DROP TRIGGER entity_enabled_stamp_menu_insert ON metadata.entities;
DROP TRIGGER entity_enabled_stamp_menu ON metadata.entities;
DROP TRIGGER check_entity_enabled ON metadata.entities;
DROP FUNCTION metadata.check_entity_enabled();

-- ============================================================================
-- 1b. public.schema_cache_versions as v0.99.0 left it (the v0.86.0 body and comment plus the reports row)
-- ============================================================================

CREATE OR REPLACE VIEW public.schema_cache_versions AS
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
    ( SELECT COALESCE(max(user_profile_extensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.user_profile_extensions) AS version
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
     statuses, and menu. The properties version also follows metadata.dimensions since v0.86.0.';

-- ============================================================================
-- 2. schema_contract_hash() as v0.77.0 left it
-- ============================================================================

-- The v0.77.0 body.

CREATE OR REPLACE FUNCTION metadata.schema_contract_hash()
RETURNS TEXT
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, public
AS $$
DECLARE
  v_contract JSONB;
BEGIN
  SELECT COALESCE(jsonb_agg(e.obj ORDER BY e.table_name COLLATE "C"), '[]'::jsonb)
    INTO v_contract
  FROM (
    SELECT
      se.table_name::text AS table_name,
      jsonb_build_object(
        'table_name', se.table_name,
        'is_view', se.is_view,
        'is_rich_junction', se.is_rich_junction,
        'show_map', se.show_map,
        'map_property_name', se.map_property_name,
        'show_calendar', se.show_calendar,
        'calendar_property_name', se.calendar_property_name,
        'supports_recurring', se.supports_recurring,
        'recurring_property_name', se.recurring_property_name,
        'enable_notes', se.enable_notes,
        'has_payment', se.payment_initiation_rpc IS NOT NULL,
        'has_guided_form', se.guided_form_key IS NOT NULL,
        'properties', COALESCE((
          SELECT jsonb_agg(p.obj ORDER BY p.column_name COLLATE "C", p.obj::text COLLATE "C")
          FROM (
            SELECT sp.column_name::text AS column_name,
                   jsonb_build_object(
                     'column_name', sp.column_name,
                     'data_type', sp.data_type,
                     'udt_name', sp.udt_name,
                     'is_nullable', sp.is_nullable,
                     'is_generated', sp.is_generated,
                     'is_identity', sp.is_identity,
                     'has_default', sp.column_default IS NOT NULL,
                     'join_schema', sp.join_schema,
                     'join_table', sp.join_table,
                     'join_column', sp.join_column,
                     'geography_type', sp.geography_type,
                     'status_entity_type', sp.status_entity_type,
                     'category_entity_type', sp.category_entity_type,
                     'is_recurring', sp.is_recurring
                   ) AS obj
            FROM public.schema_properties sp
            WHERE sp.table_name = se.table_name
          ) p
        ), '[]'::jsonb),
        'm2m', COALESCE((
          SELECT jsonb_agg(m.column_name::text ORDER BY m.column_name::text COLLATE "C")
          FROM public.schema_m2m_properties m
          WHERE m.table_name = se.table_name
        ), '[]'::jsonb),
        'actions', COALESCE((
          SELECT jsonb_agg(a.obj ORDER BY a.action_name COLLATE "C")
          FROM (
            SELECT sa.action_name::text AS action_name,
                   jsonb_build_object(
                     'action_name', sa.action_name,
                     'params', COALESCE((
                       SELECT jsonb_agg(
                                jsonb_build_object('param_name', pr.param_name,
                                                   'param_type', pr.param_type,
                                                   'required', pr.required)
                                ORDER BY pr.param_name COLLATE "C")
                       FROM json_to_recordset(sa.parameters)
                            AS pr(param_name text, param_type text, required boolean)
                     ), '[]'::jsonb)
                   ) AS obj
            FROM public.schema_entity_actions sa
            WHERE sa.table_name = se.table_name
          ) a
        ), '[]'::jsonb)
      ) AS obj
    FROM public.schema_entities se
  ) e;

  -- Built-in sha256() (PG 11+), not pgcrypto: on managed databases pgcrypto stays in public, not plugins.
  RETURN 'sha256:' || encode(sha256(convert_to(v_contract::text, 'UTF8')), 'hex');
END;
$$;


-- ============================================================================
-- 3. metadata.has_permission() as v0.36.0 left it
-- ============================================================================

CREATE OR REPLACE FUNCTION metadata.has_permission(
  p_table_name TEXT,
  p_permission TEXT
)
RETURNS BOOLEAN AS $$
DECLARE
  user_roles TEXT[];
  has_perm BOOLEAN;
BEGIN
  user_roles := get_user_roles();

  SELECT EXISTS (
    SELECT 1
    FROM metadata.roles r
    JOIN metadata.permission_roles pr ON pr.role_id = r.id
    JOIN metadata.permissions p ON p.id = pr.permission_id
    WHERE r.role_key = ANY(user_roles)
      AND p.table_name = p_table_name
      AND p.permission::TEXT = p_permission
  ) INTO has_perm;

  RETURN has_perm;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

COMMENT ON FUNCTION metadata.has_permission(TEXT, TEXT) IS NULL;

-- ============================================================================
-- 4. public.user_profile_extensions as v0.96.0 left it
-- ============================================================================

CREATE OR REPLACE VIEW public.user_profile_extensions WITH (security_invoker = true) AS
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

-- ============================================================================
-- 5. public.schema_entities as v0.92.0 left it
-- ============================================================================
-- 5a. Capture and drop everything built on the view (no CASCADE: an unexpected dependent that is
-- not a view stops the revert instead of vanishing).

CREATE TEMP TABLE _v100_dependent_views ON COMMIT DROP AS
WITH RECURSIVE chain AS (
  SELECT c.oid, 1 AS lvl
  FROM pg_depend d
  JOIN pg_rewrite r ON r.oid = d.objid
  JOIN pg_class c ON c.oid = r.ev_class
  WHERE d.classid = 'pg_rewrite'::regclass
    AND d.refclassid = 'pg_class'::regclass
    AND d.refobjid = 'public.schema_entities'::regclass
    AND c.oid <> d.refobjid
  UNION ALL
  SELECT c.oid, ch.lvl + 1
  FROM chain ch
  JOIN pg_depend d ON d.refobjid = ch.oid AND d.refclassid = 'pg_class'::regclass AND d.classid = 'pg_rewrite'::regclass
  JOIN pg_rewrite r ON r.oid = d.objid
  JOIN pg_class c ON c.oid = r.ev_class
  WHERE c.oid <> ch.oid
)
SELECT n.nspname AS nsp,
       c.relname AS rel,
       c.relkind AS kind,
       max(ch.lvl) AS lvl,
       pg_get_viewdef(c.oid) AS viewdef,
       array_to_string(c.reloptions, ',') AS options,
       obj_description(c.oid, 'pg_class') AS comment,
       (SELECT string_agg(format('GRANT %s ON %I.%I TO %s', a.privilege_type, n.nspname, c.relname,
                                 CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE quote_ident(pg_get_userbyid(a.grantee)) END), '; ')
        FROM aclexplode(c.relacl) a WHERE a.grantee <> c.relowner) AS grants
FROM chain ch
JOIN pg_class c ON c.oid = ch.oid
JOIN pg_namespace n ON n.oid = c.relnamespace
GROUP BY n.nspname, c.relname, c.relkind, c.oid;

-- Row security policies that read the view or one of its dependents (v0.81.2's menu_nodes_select
-- does), rebuilt from pg_policies after the views are back.
CREATE TEMP TABLE _v100_dependent_policies ON COMMIT DROP AS
SELECT DISTINCT
       format('DROP POLICY %I ON %I.%I', p.policyname, p.schemaname, p.tablename) AS drop_sql,
       format('CREATE POLICY %I ON %I.%I AS %s FOR %s TO %s%s%s',
              p.policyname, p.schemaname, p.tablename, p.permissive, p.cmd,
              (SELECT string_agg(CASE WHEN r = 'public' THEN 'PUBLIC' ELSE quote_ident(r) END, ', ') FROM unnest(p.roles) r),
              COALESCE(' USING (' || p.qual || ')', ''),
              COALESCE(' WITH CHECK (' || p.with_check || ')', '')) AS create_sql
FROM pg_depend d
JOIN pg_policy pol ON pol.oid = d.objid
JOIN pg_class t ON t.oid = pol.polrelid
JOIN pg_namespace tn ON tn.oid = t.relnamespace
JOIN pg_policies p ON p.schemaname = tn.nspname AND p.tablename = t.relname AND p.policyname = pol.polname
WHERE d.classid = 'pg_policy'::regclass
  AND d.refclassid = 'pg_class'::regclass
  AND (d.refobjid = 'public.schema_entities'::regclass
       OR d.refobjid IN (SELECT format('%I.%I', nsp, rel)::regclass FROM _v100_dependent_views));

DO $$
DECLARE r RECORD;
BEGIN
  IF EXISTS (SELECT 1 FROM _v100_dependent_views WHERE kind <> 'v') THEN
    RAISE EXCEPTION 'A materialized view depends on public.schema_entities; drop it before this revert';
  END IF;
  FOR r IN SELECT * FROM _v100_dependent_policies LOOP
    EXECUTE r.drop_sql;
  END LOOP;
  FOR r IN SELECT * FROM _v100_dependent_views ORDER BY lvl DESC, nsp, rel LOOP
    EXECUTE format('DROP VIEW %I.%I', r.nsp, r.rel);
  END LOOP;
END $$;

DROP VIEW public.schema_entities;

-- 5b. The v0.92.0 body

CREATE VIEW public.schema_entities AS
SELECT
    metadata.t('entity', tables.table_name::text || '.display_name',
      COALESCE(entities.display_name, tables.table_name::text)) AS display_name,
    COALESCE(entities.sort_order, 0) AS sort_order,
    metadata.t('entity', tables.table_name::text || '.description',
      entities.description) AS description,
    entities.search_fields,
    COALESCE(entities.show_map, false) AS show_map,
    entities.map_property_name,
    tables.table_name,
    has_permission(tables.table_name::text, 'create'::text) AS insert,
    has_permission(tables.table_name::text, 'read'::text) AS "select",
    has_permission(tables.table_name::text, 'update'::text) AS update,
    has_permission(tables.table_name::text, 'delete'::text) AS delete,
    COALESCE(entities.show_calendar, false) AS show_calendar,
    entities.calendar_property_name,
    entities.calendar_color_property,
    entities.payment_initiation_rpc,
    entities.payment_capture_mode,
    COALESCE(entities.enable_notes, false) AS enable_notes,
    COALESCE(entities.supports_recurring, false) AS supports_recurring,
    entities.recurring_property_name,
    (tables.table_type::text = 'VIEW'::text) AS is_view,
    entities.guided_form_key,
    entities.map_color_property,
    COALESCE(entities.is_rich_junction, false) AS is_rich_junction,
    entities.fulltext_search_column,
    entities.substring_search_column,
    entities.recurring_conflict_rpc
FROM information_schema.tables
LEFT JOIN metadata.entities ON entities.table_name = tables.table_name::name
WHERE tables.table_schema::name = 'public'::name
  AND tables.table_type::text IN ('BASE TABLE', 'VIEW')
  AND (tables.table_type::text = 'BASE TABLE' OR entities.table_name IS NOT NULL)
  AND NOT (
    tables.table_type::text = 'VIEW' AND (
      tables.table_name::text LIKE 'schema_%'
      OR tables.table_name::text IN (
        'time_slot_series', 'time_slot_instances', 'civic_os_users', 'managed_users',
        'gallery_admin', 'photo_galleries', 'photo_gallery_files', 'photo_gallery_config'
      )
    )
  )
ORDER BY (COALESCE(entities.sort_order, 0)), tables.table_name;

COMMENT ON VIEW public.schema_entities IS
    'Entity metadata view. Updated in v0.58.0 to wrap display_name and description '
    'with metadata.t() for multi-language support.';

GRANT SELECT ON public.schema_entities TO web_anon, authenticated;

-- 5c. Re-create the dependent views from the captured definitions, parents first, then the policies.

DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN SELECT * FROM _v100_dependent_views ORDER BY lvl, nsp, rel LOOP
    EXECUTE format('CREATE VIEW %I.%I AS %s', r.nsp, r.rel, regexp_replace(r.viewdef, ';\s*$', ''));
    IF r.options IS NOT NULL AND r.options <> '' THEN
      EXECUTE format('ALTER VIEW %I.%I SET (%s)', r.nsp, r.rel, r.options);
    END IF;
    IF r.comment IS NOT NULL THEN
      EXECUTE format('COMMENT ON VIEW %I.%I IS %L', r.nsp, r.rel, r.comment);
    END IF;
    IF r.grants IS NOT NULL THEN
      EXECUTE r.grants;
    END IF;
  END LOOP;
  FOR r IN SELECT * FROM _v100_dependent_policies LOOP
    EXECUTE r.create_sql;
  END LOOP;
END $$;

-- ============================================================================
-- 6. The helper functions and the column
-- ============================================================================

DROP FUNCTION metadata.sees_off_entities();
DROP FUNCTION metadata.entity_enabled(TEXT);
ALTER TABLE metadata.entities DROP COLUMN is_enabled;

COMMIT;
