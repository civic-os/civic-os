-- Revert civic_os:v0-103-0-menu-roles
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Restores the v0.83.0 menu objects (bodies, comments and grants as that change left them) and drops the
-- role table and flag. Lossy: every node's roles are lost, and a node that was limited shows to everyone
-- its parent shows to. Export schema_menu_nodes first.

BEGIN;

DROP FUNCTION public.get_menu_roles();
DROP FUNCTION public.set_menu_node_roles(TEXT, TEXT[]);
DROP VIEW public.schema_menu_nodes;

CREATE OR REPLACE FUNCTION metadata.menu_visible_tree(p_targets TEXT[])
RETURNS TABLE (node_key TEXT, parent_node_key TEXT, is_stub BOOLEAN)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
  WITH RECURSIVE nodes AS (
    -- target_ok: the node's own target is shown to this caller. link_ok: a heading's dashboard link is.
    SELECT n.node_key, n.node_kind, n.target_key, n.parent_node_key, n.is_hidden,
           CASE n.node_kind
             WHEN 'heading' THEN TRUE
             WHEN 'entity' THEN COALESCE(n.target_key::TEXT = ANY (p_targets), FALSE)
             ELSE n.dashboard_id IS NOT NULL AND metadata.can_see_dashboard(n.dashboard_id)
           END AS target_ok,
           n.node_kind = 'heading' AND n.dashboard_id IS NOT NULL AND metadata.can_see_dashboard(n.dashboard_id) AS link_ok
    FROM metadata.menu_nodes n
  ), walk AS (
    -- hid: inside a hidden subtree. kept: rendered for this caller. carry: the parent its children get.
    SELECT n.node_key, n.node_kind, n.target_key, n.link_ok, h.hid, k.kept, NULL::TEXT AS eff_parent,
           CASE WHEN k.kept THEN n.node_key END AS carry, 1 AS depth
    FROM nodes n
    CROSS JOIN LATERAL (SELECT n.is_hidden AS hid) h
    CROSS JOIN LATERAL (SELECT NOT h.hid AND n.target_ok AS kept) k
    WHERE n.parent_node_key IS NULL
    UNION ALL
    SELECT c.node_key, c.node_kind, c.target_key, c.link_ok, h.hid, k.kept, w.carry,
           CASE WHEN k.kept THEN c.node_key ELSE w.carry END, w.depth + 1
    FROM walk w
    JOIN nodes c ON c.parent_node_key = w.node_key
    CROSS JOIN LATERAL (SELECT w.hid OR c.is_hidden AS hid) h
    CROSS JOIN LATERAL (SELECT NOT h.hid AND c.target_ok AS kept) k
    WHERE w.depth < 50
  ), live(node_key) AS (
    -- Every kept node above kept content (an entity or dashboard node, or a heading with a link the
    -- caller can see), through effective parents.
    SELECT w.eff_parent FROM walk w
    WHERE w.kept AND (w.node_kind <> 'heading' OR w.link_ok) AND w.eff_parent IS NOT NULL
    UNION
    SELECT w.eff_parent FROM live l JOIN walk w ON w.node_key = l.node_key WHERE w.eff_parent IS NOT NULL
  )
  SELECT w.node_key, w.eff_parent, FALSE
  FROM walk w
  WHERE w.kept AND (w.node_kind <> 'heading' OR w.link_ok OR w.node_key IN (SELECT l.node_key FROM live l))
  UNION ALL
  SELECT w.node_key, NULL, TRUE
  FROM walk w
  WHERE w.hid AND w.node_kind = 'entity' AND w.target_key::TEXT = ANY (p_targets);
$$;

COMMENT ON FUNCTION metadata.menu_visible_tree(TEXT[]) IS
    'The menu nodes buildMenu renders for a set of entity targets and the caller''s dashboard visibility, with effective parents, plus a stub per entity node inside a hidden subtree whose target is in the set. The caller passes its own schema_entities names. Added in v0.81.2; dashboard nodes and heading links since v0.83.0.';

CREATE VIEW public.schema_menu_nodes
WITH (security_invoker = true) AS
WITH vis AS MATERIALIZED (
    SELECT v.node_key, v.parent_node_key, v.is_stub
    FROM metadata.menu_visible_tree(ARRAY(SELECT se.table_name::TEXT FROM public.schema_entities se)) v
    WHERE NOT (SELECT metadata.can_read_full_menu())
)
SELECT
    n.node_key,
    n.node_kind,
    n.target_key,
    metadata.t('menu_node', n.node_key || '.display_name', n.display_name) AS display_name,
    n.icon,
    CASE WHEN v.node_key IS NULL THEN n.parent_node_key ELSE v.parent_node_key END AS parent_node_key,
    n.sort_order,
    n.is_hidden,
    n.collapsed_by_default,
    n.display_name AS base_display_name,
    n.dashboard_id,
    CASE WHEN d.id IS NOT NULL
         THEN metadata.t('dashboard', 'dashboard.' || d.id::TEXT || '.display_name', d.display_name::TEXT)
    END AS dashboard_display_name
FROM metadata.menu_nodes n
LEFT JOIN vis v ON v.node_key = n.node_key AND NOT v.is_stub
LEFT JOIN metadata.dashboards d ON d.id = n.dashboard_id
UNION ALL
SELECT
    v.node_key,
    'entity'::TEXT,
    v.node_key::NAME,
    NULL::TEXT,
    NULL::TEXT,
    NULL::TEXT,
    NULL::INT,
    TRUE,
    FALSE,
    NULL::TEXT,
    NULL::INT,
    NULL::TEXT
FROM vis v
WHERE v.is_stub;

COMMENT ON VIEW public.schema_menu_nodes IS
    'Sidebar menu nodes for the frontend, filtered per caller (v0.81.2): menu managers and translators read every node; everyone else reads the nodes buildMenu renders for them, with effective parents, plus a stub (key and target only, hidden) for each hidden entity node whose entity they can see. display_name is translated through metadata.t() (source type menu_node, key <node_key>.display_name); base_display_name is the untranslated label for the menu editor. sort_order is raw (NULL counts as 0). dashboard_id is the dashboard a dashboard node or a linked heading opens; dashboard_display_name is its translated title, NULL when the caller cannot see it (v0.83.0). Added in v0.81.0.';

GRANT SELECT ON public.schema_menu_nodes TO web_anon, authenticated;

CREATE OR REPLACE FUNCTION public.save_menu_tree(p_nodes JSONB, p_expected_version TIMESTAMPTZ DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_nodes JSONB;
  v_skipped JSONB;
  v_unreached TEXT;
  v_current TIMESTAMPTZ;
  v_count INT;
BEGIN
  IF NOT metadata.can_manage_menu() THEN
    RAISE EXCEPTION 'Permission to manage the menu is required' USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_nodes IS NULL OR jsonb_typeof(p_nodes) <> 'array' THEN
    RAISE EXCEPTION 'p_nodes must be a JSON array of menu nodes' USING ERRCODE = 'invalid_parameter_value';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('civic_os.menu_tree'));

  -- Read after the lock: in READ COMMITTED this statement sees a save that committed while we waited.
  IF p_expected_version IS NOT NULL THEN
    SELECT changed_at INTO v_current FROM metadata.menu_version WHERE singleton;
    IF v_current IS DISTINCT FROM p_expected_version THEN
      RAISE EXCEPTION 'The menu was changed by someone else since it was loaded'
        USING ERRCODE = 'PT409',
              DETAIL = format('Expected menu version %s, stored menu version %s.', p_expected_version, v_current),
              HINT = format('Reload the menu (stored version %s) and apply your changes again.', v_current);
    END IF;
  END IF;

  -- Mark dropped targets, then give every kept node its nearest kept ancestor as parent. A parent that
  -- is not in the input stays as given, and the reachability check below rejects it.
  WITH RECURSIVE input AS (
    -- COALESCE: a NULL kind must stay a kept node, so the table's NOT NULL rejects it instead of it vanishing.
    SELECT x.*,
           COALESCE(x.node_kind = 'entity'
             AND EXISTS (SELECT 1 FROM metadata.menu_nodes m
                         WHERE m.node_key = x.node_key AND m.node_kind = 'entity' AND m.target_key = x.target_key)
             AND NOT metadata.menu_target_eligible(x.target_key::NAME),
             FALSE) AS skipped
    FROM jsonb_to_recordset(p_nodes) AS x(
      node_key TEXT, node_kind TEXT, target_key TEXT, display_name TEXT, icon TEXT,
      parent_node_key TEXT, sort_order INT, is_hidden BOOLEAN, collapsed_by_default BOOLEAN, dashboard_id INT)
  ), up AS (
    -- hid: a skipped node passed on the way up was hidden. The sidebar hides a hidden node's whole
    -- subtree whether or not its target exists, so a child lifted past one stays hidden.
    SELECT k.node_key, k.parent_node_key AS cand, 0 AS steps, FALSE AS hid FROM input k WHERE NOT k.skipped
    UNION ALL
    SELECT u.node_key, s.parent_node_key, u.steps + 1, u.hid OR COALESCE(s.is_hidden, FALSE)
    FROM up u JOIN input s ON s.node_key = u.cand AND s.skipped
    WHERE u.steps < 20
  ), lifted AS (
    SELECT DISTINCT ON (u.node_key) u.node_key, u.cand, u.hid
    FROM up u
    WHERE NOT EXISTS (SELECT 1 FROM input s WHERE s.node_key = u.cand AND s.skipped)
    ORDER BY u.node_key, u.steps
  )
  SELECT
    -- No lifted row means the chain never left skipped nodes (a cycle): keep the given parent, which is
    -- then missing from the kept set, so the reachability check rejects the node.
    COALESCE((SELECT jsonb_agg(CASE WHEN l.node_key IS NULL THEN to_jsonb(i) - 'skipped'
                                    WHEN l.hid THEN jsonb_set(jsonb_set(to_jsonb(i) - 'skipped', '{parent_node_key}',
                                                   COALESCE(to_jsonb(l.cand), 'null'::jsonb)), '{is_hidden}', 'true'::jsonb)
                                    ELSE jsonb_set(to_jsonb(i) - 'skipped', '{parent_node_key}',
                                                   COALESCE(to_jsonb(l.cand), 'null'::jsonb)) END)
              FROM input i LEFT JOIN lifted l ON l.node_key = i.node_key
              WHERE NOT i.skipped), '[]'::jsonb),
    COALESCE((SELECT jsonb_agg(i.node_key ORDER BY i.node_key) FROM input i WHERE i.skipped), '[]'::jsonb)
  INTO v_nodes, v_skipped;

  WITH RECURSIVE input AS (
    SELECT x.* FROM jsonb_to_recordset(v_nodes) AS x(node_key TEXT, parent_node_key TEXT)
  ), tree AS (
    SELECT i.node_key, 1 AS depth FROM input i WHERE i.parent_node_key IS NULL
    UNION ALL
    SELECT i.node_key, t.depth + 1 FROM input i JOIN tree t ON i.parent_node_key = t.node_key WHERE t.depth < 20
  )
  SELECT string_agg(i.node_key, ', ' ORDER BY i.node_key) INTO v_unreached
  FROM input i
  WHERE i.node_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM tree t WHERE t.node_key = i.node_key);

  IF v_unreached IS NOT NULL THEN
    RAISE EXCEPTION 'Menu nodes with an unknown parent or part of a cycle: %', v_unreached
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  DELETE FROM metadata.menu_nodes WHERE TRUE;

  -- One statement, parents first: the row trigger sees the rows inserted before it in the same statement,
  -- the parent FK is checked at the end of it, and the insert policy is evaluated once, not once per node.
  INSERT INTO metadata.menu_nodes (
    node_key, node_kind, target_key, display_name, icon, parent_node_key,
    sort_order, is_hidden, collapsed_by_default, dashboard_id
  )
  WITH RECURSIVE input AS (
    SELECT x.* FROM jsonb_to_recordset(v_nodes) AS x(
      node_key TEXT, node_kind TEXT, target_key TEXT, display_name TEXT, icon TEXT,
      parent_node_key TEXT, sort_order INT, is_hidden BOOLEAN, collapsed_by_default BOOLEAN, dashboard_id INT)
  ), tree AS (
    SELECT i.*, 1 AS depth FROM input i WHERE i.parent_node_key IS NULL
    UNION ALL
    SELECT i.*, t.depth + 1 FROM input i JOIN tree t ON i.parent_node_key = t.node_key WHERE t.depth < 20
  )
  SELECT t.node_key, t.node_kind, t.target_key, t.display_name, t.icon, t.parent_node_key,
         t.sort_order, COALESCE(t.is_hidden, FALSE), COALESCE(t.collapsed_by_default, FALSE), t.dashboard_id
  FROM tree t
  ORDER BY t.depth, t.sort_order NULLS FIRST, t.node_key;
  GET DIAGNOSTICS v_count = ROW_COUNT;

  -- An empty array deletes everything; the statement trigger has stamped the version either way.
  RETURN jsonb_build_object(
    'nodes', v_count,
    'skipped', v_skipped,
    'menu_version', (SELECT changed_at FROM metadata.menu_version WHERE singleton)
  );
END;
$$;

COMMENT ON FUNCTION public.save_menu_tree(JSONB, TIMESTAMPTZ) IS
    'Replace the whole sidebar menu tree in one transaction. Requires is_admin() or the metadata.menu_nodes:update permission (SECURITY INVOKER: the table policies apply). p_nodes: JSON array of objects keyed by metadata.menu_nodes column names (dashboard_id since v0.83.0). p_expected_version: the menu version the caller loaded; a different stored version raises PT409 (HTTP 409); NULL skips the check. Stored entity nodes whose target is no longer an entity are skipped and their children lifted. Returns the node count, the skipped keys and the new menu version. Added in v0.81.0; invoker with a version check since v0.81.2.';

DROP FUNCTION metadata.menu_role_visible(TEXT);
DROP TABLE metadata.menu_node_roles;
ALTER TABLE metadata.menu_nodes DROP COLUMN limit_to_roles;

NOTIFY pgrst, 'reload schema';

COMMIT;
