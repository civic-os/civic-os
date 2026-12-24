-- ============================================================================
-- Neighborhood Hub example: stable keys for its dashboards
-- 52: Dashboard Keys (metadata.dashboards.dashboard_key, v0.104.0+)
-- ============================================================================
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Ids differ per instance and an admin may rename a dashboard, so later scripts
-- find these dashboards by key. This script looks each one up by display_name
-- once, to adopt it; a key cannot change after that.
--
-- Safe to re-run: a dashboard that has a key is left alone, a key already in use is
-- not given out again, and a dashboard that does not exist is skipped. If two
-- dashboards share a name before either has the key, the unique key refuses both.
--
-- Requires: 10, 50 (dashboards), 46 (menu layout), 47 (menu dashboards)
-- ============================================================================

BEGIN;

UPDATE metadata.dashboards d
SET dashboard_key = v.dashboard_key
FROM (VALUES
  ('neighborhood_hub',   'Neighborhood Engagement Hub'),
  ('neh_borrower',       'NEH Borrower'),
  ('neh_staff',          'NEH Staff'),
  ('neh_admin',          'NEH Admin'),
  ('neh_lending_impact', 'NEH Lending Impact')
) AS v(dashboard_key, display_name)
WHERE d.display_name = v.display_name
  AND d.dashboard_key IS NULL
  AND NOT EXISTS (SELECT 1 FROM metadata.dashboards k WHERE k.dashboard_key = v.dashboard_key);

-- The menu placements of script 47, found by key. Later scripts should copy this
-- form: it still works after an admin renames a dashboard, and it only fills in what
-- is missing, so a dashboard an admin placed elsewhere in the menu stays there. A
-- placement an admin removed comes back when this runs again.
UPDATE metadata.menu_nodes n
SET dashboard_id = d.id
FROM metadata.dashboards d
WHERE d.dashboard_key = 'neh_staff'
  AND n.node_key = 'tool_lending'
  AND n.dashboard_id IS NULL
  AND NOT EXISTS (SELECT 1 FROM metadata.menu_nodes m WHERE m.dashboard_id = d.id);

INSERT INTO metadata.menu_nodes (node_key, node_kind, dashboard_id, parent_node_key, sort_order)
SELECT 'dashboard:' || d.id, 'dashboard', d.id, p.node_key, v.sort_order
FROM (VALUES ('neh_borrower', 40), ('neh_admin', 50)) AS v(dashboard_key, sort_order)
JOIN metadata.dashboards d ON d.dashboard_key = v.dashboard_key
JOIN metadata.menu_nodes p ON p.node_key = 'tool_lending'
WHERE NOT EXISTS (SELECT 1 FROM metadata.menu_nodes m WHERE m.dashboard_id = d.id);

-- ============================================================================
-- SCHEMA DECISION
-- ============================================================================
-- Direct INSERT (not the create_schema_decision RPC, which requires an admin
-- JWT) because init scripts run without JWT context. Guarded for re-runs.
INSERT INTO metadata.schema_decisions (title, decision, rationale)
SELECT
  'Give the dashboards stable keys',
  'Each dashboard carries a dashboard_key, and scripts find it by that key instead of by '
  'display_name or id.',
  'Ids differ per instance and an admin may rename a dashboard, so a script that looked one up '
  'by name could miss it or create a second copy. A key is set once and never changes.'
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions WHERE title = 'Give the dashboards stable keys'
);

COMMIT;
