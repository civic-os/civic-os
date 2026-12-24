-- Deploy civic_os:v0-103-0-menu-roles
-- Requires: v0-102-0-interface-reports
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- v0.103.0 -- Sidebar menu nodes by role (issues #81 and #128).
--
--   metadata.menu_node_roles            the roles that see a node; rows only grant
--   metadata.menu_nodes.limit_to_roles  whether the node is limited to its rows
--   metadata.menu_role_visible()        whether a node's own roles admit the caller
--   metadata.menu_visible_tree()        a node that does not admit the caller hides its branch
--   public.schema_menu_nodes            gains visible_to_roles and role_visible
--   public.save_menu_tree()             reads and writes visible_to_roles
--   public.set_menu_node_roles()        sets one node's roles, for install SQL
--   public.get_menu_roles()             the roles the menu editor offers and previews
--
-- The rule: a node without roles of its own follows its parent, and a root node without roles is for
-- everyone. Roles on a node below a limited one only narrow: the caller must pass both, with the same role
-- or with two different ones. Admins see every node. This arranges navigation; it never grants or denies
-- access to an entity or a dashboard.
--
-- Why a flag beside the rows: "no rows" cannot mean both "everyone" and "nobody". Deleting a role removes
-- its rows, and without the flag a node limited to that role alone would open to everyone.
--
-- Deleting any role runs the foreign key's DELETE on metadata.menu_node_roles, whose statement trigger
-- moves the menu version even when no row matched. Role deletions are rare, and an open menu editor holds
-- a stale role list after one, so the reload it is asked for is right.
--
-- Installs no roles on any node: an existing menu looks the same after this migration.

BEGIN;

-- ============================================================================
-- 1. metadata.menu_node_roles and metadata.menu_nodes.limit_to_roles
-- ============================================================================

ALTER TABLE metadata.menu_nodes ADD COLUMN limit_to_roles BOOLEAN NOT NULL DEFAULT FALSE;

COMMENT ON COLUMN metadata.menu_nodes.limit_to_roles IS
    'TRUE: only the roles in metadata.menu_node_roles (and admins) see this node and the branch below it; with no rows, only admins do. FALSE: the node follows its parent. Write it through set_menu_node_roles() or save_menu_tree(), which keep it and the rows together. Added in v0.103.0.';

CREATE TABLE metadata.menu_node_roles (
    node_key TEXT NOT NULL REFERENCES metadata.menu_nodes(node_key) ON DELETE CASCADE,
    role_id SMALLINT NOT NULL REFERENCES metadata.roles(id) ON DELETE CASCADE,
    PRIMARY KEY (node_key, role_id)
);

CREATE INDEX idx_menu_node_roles_role_id ON metadata.menu_node_roles(role_id);

COMMENT ON TABLE metadata.menu_node_roles IS
    'Roles that see a sidebar menu node whose limit_to_roles is TRUE. Rows only grant; the flag restricts. Navigation only, never access control. Added in v0.103.0.';

ALTER TABLE metadata.menu_node_roles ENABLE ROW LEVEL SECURITY;

CREATE POLICY menu_node_roles_select ON metadata.menu_node_roles
    FOR SELECT TO web_anon, authenticated
    USING ((SELECT metadata.can_read_full_menu()));

CREATE POLICY menu_node_roles_insert ON metadata.menu_node_roles
    FOR INSERT TO authenticated
    WITH CHECK ((SELECT metadata.can_manage_menu()));

CREATE POLICY menu_node_roles_update ON metadata.menu_node_roles
    FOR UPDATE TO authenticated
    USING ((SELECT metadata.can_manage_menu()))
    WITH CHECK ((SELECT metadata.can_manage_menu()));

CREATE POLICY menu_node_roles_delete ON metadata.menu_node_roles
    FOR DELETE TO authenticated
    USING ((SELECT metadata.can_manage_menu()));

GRANT SELECT ON metadata.menu_node_roles TO web_anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON metadata.menu_node_roles TO authenticated;

CREATE TRIGGER menu_node_roles_stamp_version
    AFTER INSERT OR UPDATE OR DELETE ON metadata.menu_node_roles
    FOR EACH STATEMENT
    EXECUTE FUNCTION metadata.menu_nodes_stamp_version();

CREATE TRIGGER menu_node_roles_stamp_version_truncate
    AFTER TRUNCATE ON metadata.menu_node_roles
    FOR EACH STATEMENT
    EXECUTE FUNCTION metadata.menu_nodes_stamp_version();

-- ============================================================================
-- 2. metadata.menu_role_visible(): the caller against one node's own roles
-- ============================================================================
-- SECURITY DEFINER because ordinary callers cannot read metadata.menu_node_roles. It answers for the
-- caller only, never for a role or user passed in. get_user_roles() honors role impersonation and
-- includes derived roles.

CREATE FUNCTION metadata.menu_role_visible(p_node_key TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
  SELECT COALESCE((
    SELECT NOT n.limit_to_roles
           OR public.is_admin()
           OR EXISTS (SELECT 1 FROM metadata.menu_node_roles nr
                      JOIN metadata.roles r ON r.id = nr.role_id
                      WHERE nr.node_key = n.node_key AND r.role_key = ANY (public.get_user_roles()))
    FROM metadata.menu_nodes n
    WHERE n.node_key = p_node_key), FALSE);
$$;

COMMENT ON FUNCTION metadata.menu_role_visible(TEXT) IS
    'Whether a menu node''s own roles admit the caller: it is not limited, the caller is admin, or the caller holds one of its roles. Ignores the node''s ancestors, which menu_visible_tree() and buildMenu apply. Added in v0.103.0.';

REVOKE EXECUTE ON FUNCTION metadata.menu_role_visible(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata.menu_role_visible(TEXT) TO web_anon, authenticated;

-- ============================================================================
-- 3. metadata.menu_visible_tree(): a node that does not admit the caller hides its branch
-- ============================================================================
-- Unchanged from v0.83.0 except is_hidden in the nodes CTE. Folding the roles into it gives a denied
-- branch what a hidden one has: nothing below it shows, and an entity below it that the caller can read
-- returns as a stub, so buildMenu does not list it at the root as an unplaced entity.

CREATE OR REPLACE FUNCTION metadata.menu_visible_tree(p_targets TEXT[])
RETURNS TABLE (node_key TEXT, parent_node_key TEXT, is_stub BOOLEAN)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
  WITH RECURSIVE nodes AS (
    -- target_ok: the node's own target is shown to this caller. link_ok: a heading's dashboard link is.
    SELECT n.node_key, n.node_kind, n.target_key, n.parent_node_key,
           -- A node the caller's roles do not admit hides its whole branch, like is_hidden (v0.103.0).
           n.is_hidden OR CASE WHEN n.limit_to_roles THEN NOT metadata.menu_role_visible(n.node_key)
                               ELSE FALSE END AS is_hidden,
           CASE n.node_kind
             WHEN 'heading' THEN TRUE
             WHEN 'entity' THEN COALESCE(n.target_key::TEXT = ANY (p_targets), FALSE)
             ELSE n.dashboard_id IS NOT NULL AND metadata.can_see_dashboard(n.dashboard_id)
           END AS target_ok,
           n.node_kind = 'heading' AND n.dashboard_id IS NOT NULL AND metadata.can_see_dashboard(n.dashboard_id) AS link_ok
    FROM metadata.menu_nodes n
  ), walk AS (
    -- hid: inside a hidden subtree, or one the caller's roles do not admit. kept: rendered for this caller. carry: the parent its children get.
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
    'The menu nodes buildMenu renders for a set of entity targets and the caller''s dashboard visibility, with effective parents, plus a stub per entity node inside a hidden subtree whose target is in the set. The caller passes its own schema_entities names. Added in v0.81.2; dashboard nodes and heading links since v0.83.0; a node limited to roles the caller lacks hides its branch like is_hidden since v0.103.0.';

-- ============================================================================
-- 4. public.schema_menu_nodes: visible_to_roles and role_visible
-- ============================================================================
-- Unchanged from v0.83.0 except the two appended columns.

DROP VIEW public.schema_menu_nodes;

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
    END AS dashboard_display_name,
    CASE WHEN n.limit_to_roles AND (SELECT metadata.can_read_full_menu())
         THEN ARRAY(SELECT r.role_key::TEXT
                    FROM metadata.menu_node_roles nr
                    JOIN metadata.roles r ON r.id = nr.role_id
                    WHERE nr.node_key = n.node_key
                    ORDER BY r.role_key::TEXT)
    END AS visible_to_roles,
    CASE WHEN n.limit_to_roles THEN metadata.menu_role_visible(n.node_key) ELSE TRUE END AS role_visible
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
    NULL::TEXT,
    NULL::TEXT[],
    TRUE
FROM vis v
WHERE v.is_stub;

COMMENT ON VIEW public.schema_menu_nodes IS
    'Sidebar menu nodes for the frontend, filtered per caller (v0.81.2): menu managers and translators read every node; everyone else reads the nodes buildMenu renders for them, with effective parents, plus a stub (key and target only, hidden) for each hidden entity node whose entity they can see. display_name is translated through metadata.t() (source type menu_node, key <node_key>.display_name); base_display_name is the untranslated label for the menu editor. sort_order is raw (NULL counts as 0). dashboard_id is the dashboard a dashboard node or a linked heading opens; dashboard_display_name is its translated title, NULL when the caller cannot see it (v0.83.0). visible_to_roles holds the keys of the node''s own roles for full readers: NULL when it has none of its own (it follows its parent), empty when only admins see it. role_visible is whether the node''s own roles admit the caller; the branch below a node with FALSE is hidden too, and callers who are not full readers never receive one (v0.103.0). Added in v0.81.0.';

GRANT SELECT ON public.schema_menu_nodes TO web_anon, authenticated;

-- ============================================================================
-- 5. public.save_menu_tree(): reads and writes visible_to_roles
-- ============================================================================
-- From v0.83.0, plus the roles. The DELETE cascades to metadata.menu_node_roles, so every node's roles are
-- worked out before it and written back after the INSERT, in the same transaction.

CREATE OR REPLACE FUNCTION public.save_menu_tree(p_nodes JSONB, p_expected_version TIMESTAMPTZ DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_nodes JSONB;
  v_skipped JSONB;
  v_roles JSONB;
  v_unknown TEXT;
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

  SELECT string_agg(COALESCE(e.node ->> 'node_key', '?'), ', ') INTO v_unknown
  FROM jsonb_array_elements(p_nodes) AS e(node)
  WHERE jsonb_typeof(e.node) = 'object' AND jsonb_typeof(e.node -> 'visible_to_roles') NOT IN ('array', 'null');
  IF v_unknown IS NOT NULL THEN
    RAISE EXCEPTION 'visible_to_roles must be an array of role keys or null: %', v_unknown
      USING ERRCODE = 'invalid_parameter_value';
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
    -- subtree whether or not its target exists, so a child lifted past one stays hidden. via: the skipped
    -- nodes passed, whose roles the child takes on below.
    SELECT k.node_key, k.parent_node_key AS cand, 0 AS steps, FALSE AS hid, '{}'::TEXT[] AS via
    FROM input k WHERE NOT k.skipped
    UNION ALL
    SELECT u.node_key, s.parent_node_key, u.steps + 1, u.hid OR COALESCE(s.is_hidden, FALSE), u.via || s.node_key
    FROM up u JOIN input s ON s.node_key = u.cand AND s.skipped
    WHERE u.steps < 20
  ), lifted AS (
    SELECT DISTINCT ON (u.node_key) u.node_key, u.cand, u.hid, u.via
    FROM up u
    WHERE NOT EXISTS (SELECT 1 FROM input s WHERE s.node_key = u.cand AND s.skipped)
    ORDER BY u.node_key, u.steps
  )
  SELECT
    -- No lifted row means the chain never left skipped nodes (a cycle): keep the given parent, which is
    -- then missing from the kept set, so the reachability check rejects the node.
    COALESCE((SELECT jsonb_agg(CASE WHEN l.node_key IS NULL THEN to_jsonb(i) - 'skipped'
                                    ELSE (to_jsonb(i) - 'skipped')
                                         || jsonb_build_object('parent_node_key', l.cand, 'via', l.via)
                                         || CASE WHEN l.hid THEN '{"is_hidden": true}'::jsonb ELSE '{}'::jsonb END END)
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

  -- Role keys are resolved here, not in the client. The foreign key could only report an id.
  SELECT string_agg(DISTINCT COALESCE(k.role_key, 'null'), ', ') INTO v_unknown
  FROM jsonb_array_elements(p_nodes) AS e(node)
  CROSS JOIN LATERAL jsonb_array_elements_text(
    CASE WHEN jsonb_typeof(e.node -> 'visible_to_roles') = 'array' THEN e.node -> 'visible_to_roles' END) AS k(role_key)
  WHERE NOT EXISTS (SELECT 1 FROM metadata.roles r WHERE r.role_key = k.role_key);
  IF v_unknown IS NOT NULL THEN
    RAISE EXCEPTION 'Unknown role in the menu: %', v_unknown USING ERRCODE = 'invalid_parameter_value';
  END IF;

  -- The roles each kept node ends up with, read before the DELETE below cascades to the stored rows.
  -- A node without the visible_to_roles key (an older client) keeps its stored roles; null clears them.
  -- A child lifted past skipped nodes takes the roles every one of them and the child itself admit, so
  -- losing an entity never shows a branch to more people. v_roles has a key per limited node only.
  WITH own AS (
    SELECT g.node_key, g.limited,
           CASE WHEN NOT g.limited THEN '{}'::SMALLINT[]
                WHEN g.given IS NULL THEN ARRAY(SELECT nr.role_id FROM metadata.menu_node_roles nr WHERE nr.node_key = g.node_key)
                ELSE ARRAY(SELECT DISTINCT r.id FROM jsonb_array_elements_text(g.given) AS k(role_key)
                           JOIN metadata.roles r ON r.role_key = k.role_key)
           END AS role_ids
    FROM (
      SELECT e.node ->> 'node_key' AS node_key, e.node -> 'visible_to_roles' AS given,
             CASE WHEN e.node ? 'visible_to_roles' THEN jsonb_typeof(e.node -> 'visible_to_roles') = 'array'
                  ELSE COALESCE(m.limit_to_roles, FALSE) END AS limited
      FROM jsonb_array_elements(p_nodes) AS e(node)
      LEFT JOIN metadata.menu_nodes m ON m.node_key = e.node ->> 'node_key'
    ) g
  ), sources AS (
    SELECT x.node_key, x.node_key AS source
    FROM jsonb_to_recordset(v_nodes) AS x(node_key TEXT)
    UNION
    SELECT x.node_key, s.source
    FROM jsonb_to_recordset(v_nodes) AS x(node_key TEXT, via TEXT[]) CROSS JOIN LATERAL unnest(x.via) AS s(source)
  ), limits AS (
    SELECT s.node_key, o.source_key, o.role_ids
    FROM sources s
    JOIN (SELECT own.node_key AS source_key, own.limited, own.role_ids FROM own) o ON o.source_key = s.source AND o.limited
  )
  SELECT COALESCE(jsonb_object_agg(f.node_key, f.role_ids), '{}'::jsonb) INTO v_roles
  FROM (
    SELECT l.node_key,
           (SELECT COALESCE(jsonb_agg(r.id ORDER BY r.id), '[]'::jsonb) FROM metadata.roles r
            WHERE NOT EXISTS (SELECT 1 FROM limits l2 WHERE l2.node_key = l.node_key AND r.id <> ALL (l2.role_ids))) AS role_ids
    FROM limits l
    WHERE l.node_key IS NOT NULL
    GROUP BY l.node_key
  ) f;

  DELETE FROM metadata.menu_nodes WHERE TRUE;

  -- One statement, parents first: the row trigger sees the rows inserted before it in the same statement,
  -- the parent FK is checked at the end of it, and the insert policy is evaluated once, not once per node.
  INSERT INTO metadata.menu_nodes (
    node_key, node_kind, target_key, display_name, icon, parent_node_key,
    sort_order, is_hidden, collapsed_by_default, dashboard_id, limit_to_roles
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
         t.sort_order, COALESCE(t.is_hidden, FALSE), COALESCE(t.collapsed_by_default, FALSE), t.dashboard_id,
         COALESCE(v_roles ? t.node_key, FALSE)
  FROM tree t
  ORDER BY t.depth, t.sort_order NULLS FIRST, t.node_key;
  GET DIAGNOSTICS v_count = ROW_COUNT;

  INSERT INTO metadata.menu_node_roles (node_key, role_id)
  SELECT n.key, r.id::SMALLINT
  FROM jsonb_each(v_roles) AS n CROSS JOIN LATERAL jsonb_array_elements_text(n.value) AS r(id);

  -- An empty array deletes everything; the statement triggers have stamped the version either way.
  RETURN jsonb_build_object(
    'nodes', v_count,
    'skipped', v_skipped,
    'menu_version', (SELECT changed_at FROM metadata.menu_version WHERE singleton)
  );
END;
$$;

COMMENT ON FUNCTION public.save_menu_tree(JSONB, TIMESTAMPTZ) IS
    'Replace the whole sidebar menu tree in one transaction. Requires is_admin() or the metadata.menu_nodes:update permission (SECURITY INVOKER: the table policies apply). p_nodes: JSON array of objects keyed by metadata.menu_nodes column names (dashboard_id since v0.83.0), plus visible_to_roles, the node''s own role keys: null for none, an empty array for admins only, a missing key keeps the stored roles, an unknown key is refused (v0.103.0). p_expected_version: the menu version the caller loaded; a different stored version raises PT409 (HTTP 409); NULL skips the check. Stored entity nodes whose target is no longer an entity are skipped and their children lifted, never to more roles than the skipped node admitted. Returns the node count, the skipped keys and the new menu version. Added in v0.81.0; invoker with a version check since v0.81.2.';

-- ============================================================================
-- 6. public.set_menu_node_roles(): one node, for install SQL
-- ============================================================================
-- Role ids differ between instances, and the flag and the rows must agree, so scripts name role keys here
-- instead of writing the table. SECURITY INVOKER: the table policies apply, and a deployment role that
-- owns the tables passes them.

CREATE FUNCTION public.set_menu_node_roles(p_node_key TEXT, p_role_keys TEXT[])
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_unknown TEXT;
BEGIN
  IF row_security_active('metadata.menu_nodes') AND NOT metadata.can_manage_menu() THEN
    RAISE EXCEPTION 'Permission to manage the menu is required' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT string_agg(COALESCE(k.role_key, 'NULL'), ', ') INTO v_unknown
  FROM unnest(p_role_keys) AS k(role_key)
  WHERE NOT EXISTS (SELECT 1 FROM metadata.roles r WHERE r.role_key = k.role_key);
  IF v_unknown IS NOT NULL THEN
    RAISE EXCEPTION 'Unknown role in the menu: %', v_unknown USING ERRCODE = 'invalid_parameter_value';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('civic_os.menu_tree'));

  UPDATE metadata.menu_nodes SET limit_to_roles = (p_role_keys IS NOT NULL) WHERE node_key = p_node_key;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No menu node with the key %', COALESCE(p_node_key, 'NULL') USING ERRCODE = 'no_data_found';
  END IF;

  DELETE FROM metadata.menu_node_roles WHERE node_key = p_node_key;
  INSERT INTO metadata.menu_node_roles (node_key, role_id)
  SELECT p_node_key, r.id FROM metadata.roles r WHERE r.role_key = ANY (p_role_keys);
END;
$$;

COMMENT ON FUNCTION public.set_menu_node_roles(TEXT, TEXT[]) IS
    'Limit a sidebar menu node, and the branch below it, to roles named by key. NULL removes the limit (the node follows its parent); an empty array leaves it to admins. Raises on an unknown role (22023), a missing node (P0002) or a caller who may not edit the menu (42501). Navigation only, never access control. Added in v0.103.0.';

REVOKE EXECUTE ON FUNCTION public.set_menu_node_roles(TEXT, TEXT[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_menu_node_roles(TEXT, TEXT[]) TO authenticated;

-- ============================================================================
-- 7. public.get_menu_roles(): the roles the menu editor offers
-- ============================================================================
-- dashboard_ids feeds the editor's "preview as" selector: the dashboards metadata.dashboard_visible()
-- admits for a caller holding this role alone (public, or a dashboard_roles row; every one for admin). A
-- menu editor who is not admin cannot read metadata.dashboard_roles, hence SECURITY DEFINER with a guard.
-- Ids only: the titles come from views that check the caller.

CREATE FUNCTION public.get_menu_roles()
RETURNS TABLE (role_key TEXT, display_name TEXT, is_derived BOOLEAN, dashboard_ids INT[])
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  IF NOT metadata.can_manage_menu() THEN
    RAISE EXCEPTION 'Permission to manage the menu is required' USING ERRCODE = 'insufficient_privilege';
  END IF;

  RETURN QUERY
  SELECT r.role_key::TEXT, r.display_name::TEXT, r.is_derived,
         ARRAY(SELECT d.id FROM metadata.dashboards d
               WHERE r.role_key = 'admin' OR d.is_public
                  OR EXISTS (SELECT 1 FROM metadata.dashboard_roles dr WHERE dr.dashboard_id = d.id AND dr.role_id = r.id)
               ORDER BY d.id)
  FROM metadata.roles r
  WHERE NOT metadata.is_keycloak_system_role(r.display_name)
     OR EXISTS (SELECT 1 FROM metadata.menu_node_roles nr WHERE nr.role_id = r.id)
  ORDER BY r.id;
END;
$$;

COMMENT ON FUNCTION public.get_menu_roles() IS
    'Roles for the menu editor: key, name, whether derived, and the dashboards the role alone may see. Requires is_admin() or metadata.menu_nodes:update (42501). Leaves out Keycloak system roles unless a node names one. Added in v0.103.0.';

REVOKE EXECUTE ON FUNCTION public.get_menu_roles() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_menu_roles() TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
