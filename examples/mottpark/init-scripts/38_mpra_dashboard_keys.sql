-- ============================================================================
-- Mott Park example: stable keys for its dashboards
-- 38: Dashboard Keys (metadata.dashboards.dashboard_key, v0.104.0+)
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
-- Requires: 02, 03 (dashboards); 37_mottfest_dashboards_menu.sql for the Mott Fest ones
-- ============================================================================

BEGIN;

UPDATE metadata.dashboards d
SET dashboard_key = v.dashboard_key
FROM (VALUES
  ('clubhouse_reservations', 'Mott Park Clubhouse Reservations'),
  ('reservation_management', 'Reservation Management'),
  ('welcome',                'Welcome'),
  ('mottfest',               'Mott Fest'),
  ('mottfest_management',    'Mott Fest Management'),
  ('mottfest_thanks',        'Thanks for your feedback')
) AS v(dashboard_key, display_name)
WHERE d.display_name = v.display_name
  AND d.dashboard_key IS NULL
  AND NOT EXISTS (SELECT 1 FROM metadata.dashboards k WHERE k.dashboard_key = v.dashboard_key);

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
