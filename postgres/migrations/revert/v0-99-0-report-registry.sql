-- Revert civic_os:v0-99-0-report-registry from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

-- Restores schema_cache_versions (v0.86.0), translate_widget_config() (v0.80.2) and
-- get_translation_defaults() (v0.81.3), then drops the registry. Stat card widgets that name a report keep
-- their config; the v0.97.x app shows them as an unknown widget type.

BEGIN;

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
           FROM metadata.menu_version) AS version;

CREATE OR REPLACE FUNCTION metadata.translate_widget_config(
  p_widget_type TEXT,
  p_dashboard_id INT,
  p_widget_id INT,
  p_config JSONB
) RETURNS JSONB AS $$
DECLARE
  v_locale TEXT;
  v_key_prefix TEXT;
  v_result JSONB;
  v_buttons JSONB;
  v_chips JSONB;
  v_i INT;
BEGIN
  v_locale := metadata.current_locale();

  -- Short-circuit for English (zero overhead)
  IF v_locale = 'en' OR v_locale IS NULL THEN
    RETURN p_config;
  END IF;

  -- Null config returns null
  IF p_config IS NULL THEN
    RETURN NULL;
  END IF;

  v_key_prefix := 'dashboard.' || p_dashboard_id || '.widget.' || p_widget_id;
  v_result := p_config;

  CASE p_widget_type
    WHEN 'markdown' THEN
      IF v_result ? 'content' THEN
        v_result := jsonb_set(v_result, '{content}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.content',
            v_result->>'content')));
      END IF;

    WHEN 'nav_buttons' THEN
      -- header and description
      IF v_result ? 'header' THEN
        v_result := jsonb_set(v_result, '{header}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.header',
            v_result->>'header')));
      END IF;
      IF v_result ? 'description' THEN
        v_result := jsonb_set(v_result, '{description}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.description',
            v_result->>'description')));
      END IF;
      -- buttons[].text
      IF v_result ? 'buttons' AND jsonb_array_length(v_result->'buttons') > 0 THEN
        v_buttons := v_result->'buttons';
        FOR v_i IN 0..jsonb_array_length(v_buttons) - 1 LOOP
          IF v_buttons->v_i ? 'text' THEN
            v_buttons := jsonb_set(v_buttons, ARRAY[v_i::text, 'text'],
              to_jsonb(metadata.t('widget_config',
                v_key_prefix || '.buttons.' || v_i || '.text',
                v_buttons->v_i->>'text')));
          END IF;
        END LOOP;
        v_result := jsonb_set(v_result, '{buttons}', v_buttons);
      END IF;

    WHEN 'dashboard_navigation' THEN
      -- backward.text
      IF v_result #> '{backward,text}' IS NOT NULL THEN
        v_result := jsonb_set(v_result, '{backward,text}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.backward.text',
            v_result #>> '{backward,text}')));
      END IF;
      -- forward.text
      IF v_result #> '{forward,text}' IS NOT NULL THEN
        v_result := jsonb_set(v_result, '{forward,text}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.forward.text',
            v_result #>> '{forward,text}')));
      END IF;
      -- chips[].text
      IF v_result ? 'chips' AND jsonb_array_length(v_result->'chips') > 0 THEN
        v_chips := v_result->'chips';
        FOR v_i IN 0..jsonb_array_length(v_chips) - 1 LOOP
          IF v_chips->v_i ? 'text' THEN
            v_chips := jsonb_set(v_chips, ARRAY[v_i::text, 'text'],
              to_jsonb(metadata.t('widget_config',
                v_key_prefix || '.chips.' || v_i || '.text',
                v_chips->v_i->>'text')));
          END IF;
        END LOOP;
        v_result := jsonb_set(v_result, '{chips}', v_chips);
      END IF;

    WHEN 'filtered_list' THEN
      -- emptyMessage: the integrator's text for an empty list. Guarded on a string so a JSON null leaves
      -- the config alone (jsonb_set with a SQL NULL value would null the whole config).
      IF jsonb_typeof(v_result -> 'emptyMessage') = 'string' THEN
        v_result := jsonb_set(v_result, '{emptyMessage}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.emptyMessage',
            v_result->>'emptyMessage')));
      END IF;

    ELSE
      -- Other widget types (map, calendar, chart): no translatable config text
      NULL;
  END CASE;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql STABLE;

COMMENT ON FUNCTION metadata.translate_widget_config(TEXT, INT, INT, JSONB) IS
  'Translates text fields in widget config JSONB based on widget type (markdown, nav_buttons, dashboard_navigation, filtered_list). Uses metadata.t() with source_type=widget_config.';

CREATE OR REPLACE FUNCTION public.get_translation_defaults()
RETURNS TABLE(source_type TEXT, source_key TEXT, default_text TEXT)
AS $$
BEGIN
  -- Force English locale so VIEWs (schema_entities, schema_properties, statuses,
  -- categories) return untranslated default text via metadata.t() short-circuit.
  -- Uses request.headers JSON blob (PostgREST 13+ format) that current_locale() reads.
  -- This is transaction-local and does not affect other concurrent requests.
  PERFORM set_config('request.headers', '{"accept-language":"en"}', true);

  RETURN QUERY
  -- UI strings from translations table
  SELECT t.source_type::TEXT, t.source_key, t.translated_text
  FROM metadata.translations t
  WHERE t.locale = 'en'

  UNION ALL

  -- Entity display names (from VIEW to include auto-detected entities)
  SELECT 'entity'::TEXT, se.table_name || '.display_name', se.display_name
  FROM public.schema_entities se

  UNION ALL

  -- Entity descriptions
  SELECT 'entity'::TEXT, se.table_name || '.description', se.description
  FROM public.schema_entities se
  WHERE se.description IS NOT NULL

  UNION ALL

  -- Property display names (from VIEW to include auto-detected properties)
  SELECT 'property'::TEXT, sp.table_name || '.' || sp.column_name || '.display_name',
    sp.display_name
  FROM public.schema_properties sp

  UNION ALL

  -- Property descriptions
  SELECT 'property'::TEXT, sp.table_name || '.' || sp.column_name || '.description',
    sp.description
  FROM public.schema_properties sp
  WHERE sp.description IS NOT NULL

  UNION ALL

  -- Status display names (from VIEW for translated defaults)
  SELECT 'status'::TEXT, s.entity_type || '.' || s.status_key || '.display_name',
    s.display_name
  FROM public.statuses s

  UNION ALL

  -- Status descriptions
  SELECT 'status'::TEXT, s.entity_type || '.' || s.status_key || '.description',
    s.description
  FROM public.statuses s
  WHERE s.description IS NOT NULL

  UNION ALL

  -- Category display names (from VIEW for translated defaults)
  SELECT 'category'::TEXT, c.entity_type || '.' || c.category_key || '.display_name',
    c.display_name
  FROM public.categories c

  UNION ALL

  -- Category descriptions
  SELECT 'category'::TEXT, c.entity_type || '.' || c.category_key || '.description',
    c.description
  FROM public.categories c
  WHERE c.description IS NOT NULL

  UNION ALL

  -- Entity action display names
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.display_name',
    ea.display_name
  FROM metadata.entity_actions ea

  UNION ALL

  -- Entity action descriptions
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.description',
    ea.description
  FROM metadata.entity_actions ea
  WHERE ea.description IS NOT NULL

  UNION ALL

  -- Entity action confirmation messages
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.confirmation_message',
    ea.confirmation_message
  FROM metadata.entity_actions ea
  WHERE ea.confirmation_message IS NOT NULL

  UNION ALL

  -- Entity action disabled tooltips
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.disabled_tooltip',
    ea.disabled_tooltip
  FROM metadata.entity_actions ea
  WHERE ea.disabled_tooltip IS NOT NULL

  UNION ALL

  -- Entity action success messages
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.success_message',
    ea.default_success_message
  FROM metadata.entity_actions ea
  WHERE ea.default_success_message IS NOT NULL

  UNION ALL

  -- Action param display names (JOIN to resolve table_name + action_name)
  SELECT 'action_param'::TEXT,
    ea.table_name::TEXT || '.' || ea.action_name || '.' || p.param_name || '.display_name',
    p.display_name
  FROM metadata.entity_action_params p
  JOIN metadata.entity_actions ea ON ea.id = p.entity_action_id

  UNION ALL

  -- Action param placeholders
  SELECT 'action_param'::TEXT,
    ea.table_name::TEXT || '.' || ea.action_name || '.' || p.param_name || '.placeholder',
    p.placeholder
  FROM metadata.entity_action_params p
  JOIN metadata.entity_actions ea ON ea.id = p.entity_action_id
  WHERE p.placeholder IS NOT NULL

  UNION ALL

  -- Guided form step display names
  SELECT 'guided_form_step'::TEXT,
    gfs.guided_form_key::TEXT || '.' || gfs.step_key::TEXT || '.display_name',
    gfs.display_name
  FROM metadata.guided_form_steps gfs

  UNION ALL

  -- Guided form step descriptions
  SELECT 'guided_form_step'::TEXT,
    gfs.guided_form_key::TEXT || '.' || gfs.step_key::TEXT || '.description',
    gfs.description
  FROM metadata.guided_form_steps gfs
  WHERE gfs.description IS NOT NULL

  UNION ALL

  -- Static text content
  SELECT 'static_text'::TEXT, st.table_name::TEXT || '.' || st.id::TEXT, st.content
  FROM metadata.static_text st

  UNION ALL

  -- Dashboard display names
  SELECT 'dashboard'::TEXT, 'dashboard.' || d.id::TEXT || '.display_name',
    d.display_name::TEXT
  FROM metadata.dashboards d

  UNION ALL

  -- Dashboard descriptions
  SELECT 'dashboard'::TEXT, 'dashboard.' || d.id::TEXT || '.description',
    d.description
  FROM metadata.dashboards d
  WHERE d.description IS NOT NULL

  UNION ALL

  -- Dashboard widget titles
  SELECT 'dashboard'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.title',
    w.title
  FROM metadata.dashboard_widgets w
  WHERE w.title IS NOT NULL

  UNION ALL

  -- Widget config: markdown content
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.content',
    w.config->>'content'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'markdown' AND w.config ? 'content'

  UNION ALL

  -- Widget config: nav_buttons header
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.header',
    w.config->>'header'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'nav_buttons' AND w.config ? 'header'

  UNION ALL

  -- Widget config: nav_buttons description
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.description',
    w.config->>'description'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'nav_buttons' AND w.config ? 'description'

  UNION ALL

  -- Widget config: nav_buttons button text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.buttons.' || (idx - 1)::TEXT || '.text',
    btn->>'text'
  FROM metadata.dashboard_widgets w,
    jsonb_array_elements(w.config->'buttons') WITH ORDINALITY AS t(btn, idx)
  WHERE w.widget_type = 'nav_buttons' AND w.config ? 'buttons' AND btn ? 'text'

  UNION ALL

  -- Widget config: dashboard_navigation backward text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.backward.text',
    w.config #>> '{backward,text}'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'dashboard_navigation' AND w.config #> '{backward,text}' IS NOT NULL

  UNION ALL

  -- Widget config: dashboard_navigation forward text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.forward.text',
    w.config #>> '{forward,text}'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'dashboard_navigation' AND w.config #> '{forward,text}' IS NOT NULL

  UNION ALL

  -- Widget config: dashboard_navigation chips text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.chips.' || (idx - 1)::TEXT || '.text',
    chip->>'text'
  FROM metadata.dashboard_widgets w,
    jsonb_array_elements(w.config->'chips') WITH ORDINALITY AS t(chip, idx)
  WHERE w.widget_type = 'dashboard_navigation' AND w.config ? 'chips' AND chip ? 'text'

  UNION ALL

  -- Widget config: filtered_list empty message. A string only, as translate_widget_config() checks, so a
  -- JSON null yields no row.
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.emptyMessage',
    w.config->>'emptyMessage'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'filtered_list' AND jsonb_typeof(w.config -> 'emptyMessage') = 'string'

  UNION ALL

  -- Menu node labels (headings, and entity nodes that override the entity name)
  SELECT 'menu_node'::TEXT, n.node_key || '.display_name', n.display_name
  FROM metadata.menu_nodes n
  WHERE n.display_name IS NOT NULL

  UNION ALL

  -- Instance config key labels (RLS on metadata.instance_config: anonymous callers see public keys only)
  SELECT 'instance_config'::TEXT, ic.config_key || '.display_name', ic.display_name
  FROM metadata.instance_config ic

  UNION ALL

  -- Instance config key descriptions
  SELECT 'instance_config'::TEXT, ic.config_key || '.description', ic.description
  FROM metadata.instance_config ic
  WHERE ic.description IS NOT NULL

  UNION ALL

  -- Instance config group labels
  SELECT 'instance_config_group'::TEXT, icg.group_key || '.display_name', icg.display_name
  FROM metadata.instance_config_groups icg

  UNION ALL

  -- Instance config group descriptions
  SELECT 'instance_config_group'::TEXT, icg.group_key || '.description', icg.description
  FROM metadata.instance_config_groups icg
  WHERE icg.description IS NOT NULL
  ;
END;
$$ LANGUAGE plpgsql STABLE;

COMMENT ON FUNCTION public.get_translation_defaults() IS
  'Returns English default text for all translatable keys. UI strings from metadata.translations, instance metadata from source tables. Used by Translation Admin page.';

GRANT EXECUTE ON FUNCTION public.get_translation_defaults() TO web_anon, authenticated;

DROP VIEW IF EXISTS public.schema_report_views;
DROP FUNCTION IF EXISTS public.unregister_report_view(TEXT);
DROP FUNCTION IF EXISTS public.register_report_view(JSONB);
DROP FUNCTION IF EXISTS metadata._report_widget_notices(TEXT, TEXT[], TEXT[]);
DROP TABLE IF EXISTS metadata.report_view_axes;
DROP TABLE IF EXISTS metadata.report_view_measures;
DROP TABLE IF EXISTS metadata.report_views;
DROP FUNCTION IF EXISTS metadata.reports_stamp_version();
DROP TABLE IF EXISTS metadata.reports_version;

COMMIT;
