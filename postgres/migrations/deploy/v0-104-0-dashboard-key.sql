-- Deploy civic_os:v0-104-0-dashboard-key
-- Requires: v0-103-1-drop-upsert-property-metadata-12
--
-- v0.104.0 -- Dashboard keys (issue 318): a name for a dashboard that scripts can rely on. The id differs per
-- instance and an admin may change display_name, so a script had no sure way to find a dashboard it created.
--   1. metadata.dashboards.dashboard_key TEXT, unique, in the format of report_key (v0.99.0). Nullable: existing
--      dashboards, core's own Welcome included, keep NULL. Which key a dashboard gets is instance content.
--   2. The key is write-once, like role_key: NULL to a value adopts an existing dashboard, and after that it can
--      neither change nor be cleared. Deleting the dashboard frees the key; core keeps no record of it.
--   3. get_dashboards() returns the key (new return type, so DROP + CREATE), and so does get_dashboard().
-- Routes, menu_nodes and dashboard_roles stay on the id. Setting a key moves no row of schema_cache_versions:
-- no page shows it, so an open browser has nothing to refresh.

BEGIN;

-- ============================================================================
-- 1. Column
-- ============================================================================

ALTER TABLE metadata.dashboards
  ADD COLUMN dashboard_key TEXT,
  ADD CONSTRAINT dashboards_dashboard_key_key UNIQUE (dashboard_key),
  ADD CONSTRAINT dashboards_key_format
    CHECK (dashboard_key ~ '^[a-z][a-z0-9_]*$' AND length(dashboard_key) <= 63);

COMMENT ON COLUMN metadata.dashboards.dashboard_key IS
  'Stable key for scripts to find this dashboard by, since id differs per instance and display_name may be edited. Lowercase letters, digits and underscores, starting with a letter, at most 63 characters. Optional; once set it cannot change or be cleared. Added in v0.104.0.';

-- ============================================================================
-- 2. Write-once
-- ============================================================================

CREATE FUNCTION metadata.protect_dashboard_key()
RETURNS TRIGGER AS $$
BEGIN
  IF OLD.dashboard_key IS NOT NULL AND NEW.dashboard_key IS DISTINCT FROM OLD.dashboard_key THEN
    RAISE EXCEPTION 'dashboard_key "%" cannot be changed or cleared once set', OLD.dashboard_key
      USING ERRCODE = '22023',
            HINT = 'Scripts find the dashboard by this key. Change display_name to rename the dashboard.';
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION metadata.protect_dashboard_key() IS
  'Keeps metadata.dashboards.dashboard_key write-once: NULL to a value is allowed, any later change raises 22023.';

REVOKE EXECUTE ON FUNCTION metadata.protect_dashboard_key() FROM PUBLIC;

CREATE TRIGGER trg_dashboards_protect_key
  BEFORE UPDATE OF dashboard_key ON metadata.dashboards
  FOR EACH ROW EXECUTE FUNCTION metadata.protect_dashboard_key();

-- ============================================================================
-- 3. get_dashboards(): new return type
-- ============================================================================

DROP FUNCTION public.get_dashboards();

CREATE FUNCTION public.get_dashboards()
RETURNS TABLE (
  id INT,
  display_name VARCHAR(100),
  description TEXT,
  is_default BOOLEAN,
  is_public BOOLEAN,
  show_title BOOLEAN,
  sort_order INT,
  created_by UUID,
  created_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ,
  is_role_default BOOLEAN,
  show_in_selector BOOLEAN,
  dashboard_key TEXT
) AS $$
DECLARE
  v_roles TEXT[];
BEGIN
  v_roles := public.get_user_roles();

  RETURN QUERY
  SELECT
    d.id,
    metadata.t('dashboard', 'dashboard.' || d.id::text || '.display_name', d.display_name::text)::VARCHAR(100) AS display_name,
    metadata.t('dashboard', 'dashboard.' || d.id::text || '.description', d.description) AS description,
    d.is_default,
    d.is_public,
    d.show_title,
    d.sort_order,
    d.created_by,
    d.created_at,
    d.updated_at,
    EXISTS (
      SELECT 1
      FROM metadata.dashboard_roles dr
      JOIN metadata.roles r ON r.id = dr.role_id
      WHERE dr.dashboard_id = d.id
        AND dr.mode = 'default'
        AND r.role_key = ANY(v_roles)
    ) AS is_role_default,
    d.show_in_selector,
    d.dashboard_key
  FROM metadata.dashboards d
  WHERE metadata.dashboard_visible(d.id, d.is_public, d.created_by)
  ORDER BY d.sort_order ASC, d.display_name ASC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER STABLE SET search_path = public, metadata;

COMMENT ON FUNCTION public.get_dashboards() IS
  'Returns the dashboards the current user can see (see metadata.dashboard_visible), listed or not. display_name and description are translated via metadata.t(). is_role_default marks the default of one of the caller''s roles. show_in_selector = false marks a dashboard the selector leaves out. dashboard_key is the stable key scripts use, NULL when none was set.';

REVOKE EXECUTE ON FUNCTION public.get_dashboards() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_dashboards() TO web_anon, authenticated;

-- ============================================================================
-- 4. get_dashboard(): same signature, adds the key
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_dashboard(p_dashboard_id INT)
RETURNS JSON AS $$
DECLARE
  v_dashboard JSON;
  v_widgets JSON;
  v_result JSON;
BEGIN

  IF NOT metadata.can_see_dashboard(p_dashboard_id) THEN
    RETURN NULL;
  END IF;

  -- Get dashboard data
  SELECT row_to_json(d.*) INTO v_dashboard
  FROM metadata.dashboards d
  WHERE d.id = p_dashboard_id;

  -- Get widgets with translated title and config
  SELECT json_agg(widget_row ORDER BY widget_row.sort_order) INTO v_widgets
  FROM (
    SELECT
      w.id,
      w.dashboard_id,
      w.widget_type,
      metadata.t('dashboard', 'dashboard.' || p_dashboard_id || '.widget.' || w.id || '.title', w.title) AS title,
      w.entity_key,
      w.refresh_interval_seconds,
      w.sort_order,
      w.width,
      w.height,
      metadata.translate_widget_config(w.widget_type, p_dashboard_id, w.id, w.config) AS config,
      w.created_at,
      w.updated_at
    FROM metadata.dashboard_widgets w
    WHERE w.dashboard_id = p_dashboard_id
  ) widget_row;

  -- Combine into single JSON object with translated dashboard fields
  v_result := jsonb_build_object(
    'id', (v_dashboard->>'id')::INT,
    'dashboard_key', v_dashboard->>'dashboard_key',
    'display_name', metadata.t('dashboard', 'dashboard.' || p_dashboard_id::text || '.display_name',
      v_dashboard->>'display_name'),
    'description', metadata.t('dashboard', 'dashboard.' || p_dashboard_id::text || '.description',
      v_dashboard->>'description'),
    'is_default', (v_dashboard->>'is_default')::BOOLEAN,
    'is_public', (v_dashboard->>'is_public')::BOOLEAN,
    'show_title', (v_dashboard->>'show_title')::BOOLEAN,
    'show_in_selector', (v_dashboard->>'show_in_selector')::BOOLEAN,
    'sort_order', (v_dashboard->>'sort_order')::INT,
    'created_by', (v_dashboard->>'created_by')::UUID,
    'created_at', v_dashboard->>'created_at',
    'updated_at', v_dashboard->>'updated_at',
    'widgets', COALESCE(v_widgets, '[]'::json)
  );

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER STABLE
SET search_path = public, metadata;

REVOKE EXECUTE ON FUNCTION public.get_dashboard(INT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_dashboard(INT) TO web_anon, authenticated;

COMMIT;
