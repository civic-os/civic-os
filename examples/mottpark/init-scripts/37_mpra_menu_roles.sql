-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- 37_mpra_menu_roles.sql
-- Mott Park: show the Managers menu heading to managers only (Civic OS v0.103.0+)
--
-- The heading names one role. Its entries, manager_events and holiday_rules, name none, so they
-- take the heading's: everyone else loses the whole branch. Admins always see every entry.
--
-- This arranges the sidebar and nothing else. Who may read or change the records is still decided
-- by grants, RBAC permissions and RLS. An admin can change the choice at /admin/menu, and running
-- this script again would set it back.

BEGIN;

SELECT public.set_menu_node_roles('managers', '{manager}');

-- ============================================================================
-- SCHEMA DECISION
-- ============================================================================

INSERT INTO metadata.schema_decisions (title, decision, rationale, entity_types)
SELECT
  'Show the Managers menu heading to managers only',
  'The managers menu node is limited to the manager role. The two entities under it have no roles '
  'of their own and follow the heading.',
  'Everyone signed in saw a Managers heading over pages that only staff work in. Limiting the '
  'heading rather than each entry means an entity placed under it later is covered without '
  'another setting. The limit is navigation only: permissions and RLS on manager_events and '
  'holiday_rules are unchanged.',
  ARRAY['manager_events', 'holiday_rules']::NAME[]
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions WHERE title = 'Show the Managers menu heading to managers only'
);

NOTIFY pgrst, 'reload schema';

COMMIT;
