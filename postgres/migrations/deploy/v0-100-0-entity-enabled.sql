-- Deploy civic_os:v0-100-0-entity-enabled to pg
-- requires: v0-99-0-report-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- v0.100.0 -- Turn an entity off without dropping its table (issue #196).
--
-- metadata.entities.is_enabled (default true). An entity that is off:
--   * leaves public.schema_entities for everyone but admins and the deployment role, so the app,
--     the MCP server and typed clients stop offering it (schema_properties and the menu follow,
--     since they read schema_entities; public.user_profile_extensions now checks the flag);
--   * fails metadata.has_permission() for everyone but admins, so every RLS policy, RPC guard and
--     view that asks has_permission() refuses it. Core writes no DDL and no policy on the table:
--     a table whose policies never call has_permission() stays reachable through its grants, and
--     set_entity_enabled() names that gap in its warnings;
--   * keeps its rows, its grants and its definer code: notification triggers, payment handlers,
--     iCal feeds, the recurring sweep and bridges keep running. Anonymous endpoints that should
--     stop must check metadata.entity_enabled() themselves (Integrator Guide).
--
-- metadata.entity_enabled(name) reads the flag for a permission name: '<entity>:notes' follows its
-- entity, a guided form step table follows its form's parent, and a name with no entities row
-- (metadata.*, civic_os_users_private, an unregistered table) counts as enabled.
--
-- metadata.sees_off_entities() is true for admins (impersonation-aware), the deployment role and
-- a session that set civic_os.all_entities = 'on'. schema_contract_hash() sets that GUC, so the
-- hash still covers every entity and turning one off never moves it. Clients cannot set a GUC
-- through PostgREST, and has_permission() never reads it.
--
-- public.set_entity_enabled(p_table_name, p_enabled) (admin JWT or the deployment role) writes the
-- flag and returns {table_name, enabled, warnings}: enabled entities that hold a NOT NULL foreign
-- key into it, and gaps in how its rows are protected. A BEFORE trigger refuses turning off a
-- registered dimension (22023) on every path, and an AFTER trigger moves the menu cache version.
--
-- public.schema_entities gains is_enabled at its end through CREATE OR REPLACE, which keeps its
-- dependents, comment and grants. It stays a definer bridge (no reloptions), as v0.92.0 left it.

BEGIN;

-- ============================================================================
-- 1. The column
-- ============================================================================

ALTER TABLE metadata.entities ADD COLUMN is_enabled BOOLEAN NOT NULL DEFAULT true;

COMMENT ON COLUMN metadata.entities.is_enabled IS
  'False turns the entity off: it leaves schema_entities and fails has_permission() for everyone '
  'but admins. Rows, grants and definer code stay. Set through set_entity_enabled(). Added in v0.100.0.';

-- ============================================================================
-- 2. metadata.entity_enabled() and metadata.sees_off_entities()
-- ============================================================================

CREATE FUNCTION metadata.entity_enabled(p_table_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
  SELECT COALESCE(
           (SELECT e.is_enabled FROM metadata.entities e
            WHERE e.table_name = split_part(p_table_name, ':', 1)::name),
           true)
     AND NOT EXISTS (
           SELECT 1
           FROM metadata.guided_form_steps s
           JOIN metadata.guided_forms f ON f.guided_form_key = s.guided_form_key
           JOIN metadata.entities pe ON pe.table_name = f.parent_table
           WHERE s.step_table = split_part(p_table_name, ':', 1)::name
             AND s.step_table <> f.parent_table
             AND NOT pe.is_enabled);
$$;

COMMENT ON FUNCTION metadata.entity_enabled(TEXT) IS
  'Whether the entity a permission name belongs to is on: <entity>:notes follows its entity, a guided '
  'form step table its form''s parent; names with no metadata.entities row count as on. Check it in '
  'definer and anonymous endpoints that should stop when an entity is off. Added in v0.100.0.';

REVOKE EXECUTE ON FUNCTION metadata.entity_enabled(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata.entity_enabled(TEXT) TO web_anon, authenticated;

CREATE FUNCTION metadata.sees_off_entities()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
  SELECT current_setting('civic_os.all_entities', true) IS NOT DISTINCT FROM 'on'
      OR metadata._is_deployer()
      OR metadata.is_admin();
$$;

COMMENT ON FUNCTION metadata.sees_off_entities() IS
  'True for admins (impersonation-aware), the deployment role, and a session with '
  'civic_os.all_entities = on (schema_contract_hash() sets it): they see turned-off entities in '
  'schema_entities. Added in v0.100.0.';

REVOKE EXECUTE ON FUNCTION metadata.sees_off_entities() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata.sees_off_entities() TO web_anon, authenticated;

-- ============================================================================
-- 3. metadata.has_permission(): an off entity grants nothing to non-admins
-- ============================================================================
-- The v0.36.0 body, then the flag. Checking the grant first keeps the common refusal as cheap as
-- before. When a permission is held the flag is a second statement (entity_enabled(), a primary-key
-- lookup plus the guided-form step check): about 0.1 ms per call, measured in a per-row RLS predicate;
-- folding it into the grant query was slower (docs/notes/ENTITY_ENABLED_DESIGN.md, Performance).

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

  IF NOT has_perm THEN
    RETURN false;
  END IF;

  -- v0.100.0: an entity that is off grants nothing to anyone but admins.
  RETURN metadata.entity_enabled(p_table_name) OR 'admin' = ANY(user_roles);
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

COMMENT ON FUNCTION metadata.has_permission(TEXT, TEXT) IS
  'Whether the caller''s roles hold the permission. Since v0.100.0 false for everyone but admins when '
  'the entity is off (metadata.entity_enabled()).';

-- ============================================================================
-- 4. public.schema_entities: is_enabled, and off entities only for admins
-- ============================================================================

CREATE OR REPLACE VIEW public.schema_entities AS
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
    entities.recurring_conflict_rpc,
    metadata.entity_enabled(tables.table_name::text) AS is_enabled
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
  AND (metadata.entity_enabled(tables.table_name::text) OR metadata.sees_off_entities())
ORDER BY (COALESCE(entities.sort_order, 0)), tables.table_name;

COMMENT ON VIEW public.schema_entities IS
    'Entity metadata view. Updated in v0.58.0 to wrap display_name and description '
    'with metadata.t() for multi-language support. Since v0.100.0 turned-off entities '
    '(is_enabled false) are listed only to admins and the deployment role.';

-- ============================================================================
-- 5. schema_contract_hash(): every entity, whoever asks
-- ============================================================================

-- The v0.77.0 body, with civic_os.all_entities on for the duration of the call.

CREATE OR REPLACE FUNCTION metadata.schema_contract_hash()
RETURNS TEXT
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, public
AS $$
DECLARE
  v_contract JSONB;
  v_all_entities TEXT := current_setting('civic_os.all_entities', true);
BEGIN
  -- Hash every entity, turned off or not, whoever calls. Set at run time and put back before
  -- returning: a function-level SET clause on a custom setting needs superuser on PostgreSQL 15+,
  -- which managed databases do not grant. An error rolls the setting back with its transaction.
  PERFORM set_config('civic_os.all_entities', 'on', true);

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

  PERFORM set_config('civic_os.all_entities', COALESCE(v_all_entities, ''), true);

  -- Built-in sha256() (PG 11+), not pgcrypto: on managed databases pgcrypto stays in public, not plugins.
  RETURN 'sha256:' || encode(sha256(convert_to(v_contract::text, 'UTF8')), 'hex');
END;
$$;


-- ============================================================================
-- 6. public.user_profile_extensions: no extension on an entity that is off
-- ============================================================================
-- The v0.96.0 body. Non-admins no longer see an extension whose entity is off, so the profile
-- page and the completion guard never send them to a form they cannot open; admins still see it,
-- but it no longer counts as required.

CREATE OR REPLACE VIEW public.user_profile_extensions WITH (security_invoker = true) AS
SELECT e.table_name, e.sort_order,
  e.is_required AND NOT (e.exempt_roles && metadata.get_user_roles()::NAME[])
    AND metadata.entity_enabled(e.table_name::TEXT) AS is_required,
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
WHERE metadata.entity_enabled(e.table_name::TEXT) OR metadata.sees_off_entities()
ORDER BY e.sort_order, e.table_name;

-- ============================================================================
-- 7. Triggers: no dimension turned off, and the menu follows the flag
-- ============================================================================

CREATE FUNCTION metadata.check_entity_enabled()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
BEGIN
  IF NOT NEW.is_enabled AND EXISTS (
       SELECT 1 FROM metadata.dimensions d
       WHERE d.table_schema = 'public' AND d.table_name = NEW.table_name) THEN
    RAISE EXCEPTION '% is a registered dimension and cannot be turned off', NEW.table_name
      USING ERRCODE = '22023',
            HINT = 'Records in other entities reference it as a reporting axis; deactivate its values instead.';
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.check_entity_enabled() FROM PUBLIC;

COMMENT ON FUNCTION metadata.check_entity_enabled() IS
  'Trigger on metadata.entities: a registered dimension cannot be turned off (22023). Added in v0.100.0.';

CREATE TRIGGER check_entity_enabled
  BEFORE INSERT OR UPDATE OF is_enabled ON metadata.entities
  FOR EACH ROW WHEN (NOT NEW.is_enabled)
  EXECUTE FUNCTION metadata.check_entity_enabled();

-- The menu shows each caller the entities schema_entities lists, so its cache version moves with
-- the flag (metadata.menu_nodes_stamp_version() returns NULL, as an AFTER trigger may).
CREATE TRIGGER entity_enabled_stamp_menu
  AFTER UPDATE OF is_enabled ON metadata.entities
  FOR EACH ROW WHEN (OLD.is_enabled IS DISTINCT FROM NEW.is_enabled)
  EXECUTE FUNCTION metadata.menu_nodes_stamp_version();

CREATE TRIGGER entity_enabled_stamp_menu_insert
  AFTER INSERT ON metadata.entities
  FOR EACH ROW WHEN (NOT NEW.is_enabled)
  EXECUTE FUNCTION metadata.menu_nodes_stamp_version();

-- ============================================================================
-- 8. public.set_entity_enabled()
-- ============================================================================
-- SQLSTATEs: 42501 neither an admin JWT nor the deployment role; 22004 a NULL argument;
-- 42P01 no such table or view in public; 42704 a view with no metadata.entities row; 22023 a
-- registered dimension (from the trigger).
-- Warnings (turning off only), each {code, ...}:
--   required_reference   an enabled entity holds a NOT NULL foreign key into it (table, column):
--                        non-admins can no longer pick a value for that field
--   no_row_security      a table without row level security: its grants still admit every role
--   ungated_policy       a permissive policy (policy, command) whose USING and WITH CHECK never call
--                        has_permission(), so it admits rows whatever the flag says (one per policy;
--                        the check reads the expression text, so a policy that calls has_permission()
--                        on one OR branch, or for another table, passes though it still admits rows)
--   view_not_enforced    a view: core cannot tell whether its base tables or triggers check permissions

CREATE FUNCTION public.set_entity_enabled(p_table_name NAME, p_enabled BOOLEAN)
RETURNS JSONB
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_rel REGCLASS;
  v_kind CHAR;
  v_rls BOOLEAN;
  v_warnings JSONB := '[]'::jsonb;
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Admin access required' USING ERRCODE = '42501';
  END IF;
  IF p_table_name IS NULL OR p_enabled IS NULL THEN
    RAISE EXCEPTION 'p_table_name and p_enabled are required' USING ERRCODE = '22004';
  END IF;

  v_rel := to_regclass(format('public.%I', p_table_name));
  IF v_rel IS NULL THEN
    RAISE EXCEPTION 'No table or view public.%', p_table_name USING ERRCODE = '42P01';
  END IF;
  SELECT c.relkind, c.relrowsecurity INTO v_kind, v_rls FROM pg_class c WHERE c.oid = v_rel;
  IF v_kind NOT IN ('r', 'p', 'v') THEN
    RAISE EXCEPTION 'public.% is not a table or view', p_table_name USING ERRCODE = '42P01';
  END IF;
  -- schema_entities lists a view only once it has a metadata.entities row, so writing the flag
  -- for an unregistered view would publish it as an entity.
  IF v_kind = 'v' AND NOT EXISTS (SELECT 1 FROM metadata.entities e WHERE e.table_name = p_table_name) THEN
    RAISE EXCEPTION 'public.% is a view that is not registered as an entity', p_table_name
      USING ERRCODE = '42704', HINT = 'Register it with upsert_entity_metadata() first.';
  END IF;

  INSERT INTO metadata.entities (table_name, is_enabled)
  VALUES (p_table_name, p_enabled)
  ON CONFLICT (table_name) DO UPDATE SET is_enabled = EXCLUDED.is_enabled;

  IF NOT p_enabled THEN
    SELECT v_warnings || COALESCE(jsonb_agg(
             jsonb_build_object('code', 'required_reference', 'table', w.tbl, 'column', w.col)
             ORDER BY w.tbl, w.col), '[]'::jsonb)
      INTO v_warnings
    FROM (
      SELECT DISTINCT c.relname::text AS tbl, a.attname::text AS col
      FROM pg_constraint con
      JOIN pg_class c ON c.oid = con.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = ANY(con.conkey)
      WHERE con.contype = 'f'
        AND con.confrelid = v_rel
        AND con.conrelid <> v_rel
        AND n.nspname = 'public'
        AND a.attnotnull
        AND metadata.entity_enabled(c.relname::text)
    ) w;

    IF v_kind = 'v' THEN
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'view_not_enforced'));
    ELSIF NOT v_rls THEN
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'no_row_security'));
    ELSE
      -- permissive policies OR together, so any one that skips has_permission() opens its command
      SELECT v_warnings || COALESCE(jsonb_agg(
               jsonb_build_object('code', 'ungated_policy', 'policy', p.polname, 'command', p.cmd)
               ORDER BY p.polname), '[]'::jsonb)
        INTO v_warnings
      FROM (
        SELECT pol.polname::text AS polname,
               CASE pol.polcmd WHEN 'r' THEN 'SELECT' WHEN 'a' THEN 'INSERT' WHEN 'w' THEN 'UPDATE'
                               WHEN 'd' THEN 'DELETE' ELSE 'ALL' END AS cmd
        FROM pg_policy pol
        WHERE pol.polrelid = v_rel
          AND pol.polpermissive
          AND COALESCE(pg_get_expr(pol.polqual, pol.polrelid), '') NOT ILIKE '%has_permission%'
          AND COALESCE(pg_get_expr(pol.polwithcheck, pol.polrelid), '') NOT ILIKE '%has_permission%'
      ) p;
    END IF;
  END IF;

  RETURN jsonb_build_object('table_name', p_table_name, 'enabled', p_enabled, 'warnings', v_warnings);
END;
$$;

COMMENT ON FUNCTION public.set_entity_enabled(NAME, BOOLEAN) IS
  'Turn an entity on or off (admin JWT or the deployment role). Returns {table_name, enabled, warnings}; '
  'warnings name enabled entities with a NOT NULL foreign key into it and gaps in how its rows are '
  'protected. Rows, grants and definer code are untouched. Added in v0.100.0.';

REVOKE EXECUTE ON FUNCTION public.set_entity_enabled(NAME, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_entity_enabled(NAME, BOOLEAN) TO authenticated;

-- ============================================================================
-- 9. schema_cache_versions: profile extensions follow their entity's row
-- ============================================================================
-- public.user_profile_extensions now reads the flag, so turning an extension's entity on or off must
-- refresh the profile_extensions cache in open browsers (the profile completion guard reads it). The
-- version also takes the newest updated_at of the metadata.entities rows of extension tables. Re-created
-- from its v0.99.0 definition (with the reports row) with CREATE OR REPLACE, so its owner, grants and
-- options are unchanged.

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

NOTIFY pgrst, 'reload schema';

COMMIT;
