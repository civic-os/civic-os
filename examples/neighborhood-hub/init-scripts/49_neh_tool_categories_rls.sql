-- Neighborhood Engagement Hub - Row-level security on tool_categories
-- 49: Completes 48 against the rule script 38 set: every public table has RLS
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Script 48 re-created tool_categories as a table after script 38 had put RLS on every table, and it
-- granted SELECT to web_anon and full CRUD to authenticated with no policies. Any signed-in user could
-- then create, rename or retire categories whatever their permission rows said. The policies below are
-- script 38's, as it applies them to tool_types: anonymous and signed-in callers read through
-- has_permission('tool_categories', 'read'), and writes need the matching permission. The user role gains
-- read, which every signed-in user holds, as it has on tool_types.
-- tests/functional/neh-access-hardening-test.sh checks that every public base table has RLS.

BEGIN;

ALTER TABLE public.tool_categories ENABLE ROW LEVEL SECURITY;

-- The (SELECT ...) wrapper makes has_permission an InitPlan evaluated once per query (see script 38).
DROP POLICY IF EXISTS rbac_select ON public.tool_categories;
CREATE POLICY rbac_select ON public.tool_categories
  FOR SELECT TO web_anon, authenticated
  USING ((SELECT has_permission('tool_categories', 'read')));

DROP POLICY IF EXISTS rbac_insert ON public.tool_categories;
CREATE POLICY rbac_insert ON public.tool_categories
  FOR INSERT TO authenticated
  WITH CHECK ((SELECT has_permission('tool_categories', 'create')));

DROP POLICY IF EXISTS rbac_update ON public.tool_categories;
CREATE POLICY rbac_update ON public.tool_categories
  FOR UPDATE TO authenticated
  USING ((SELECT has_permission('tool_categories', 'update')));

DROP POLICY IF EXISTS rbac_delete ON public.tool_categories;
CREATE POLICY rbac_delete ON public.tool_categories
  FOR DELETE TO authenticated
  USING ((SELECT has_permission('tool_categories', 'delete')));

-- Every signed-in user holds "user". Script 38 keeps its read on tool_types, and anonymous visitors read
-- categories, so signed-in users who are not borrowers read them too; otherwise the category embedded in
-- each tool type would read as empty for them.
INSERT INTO metadata.permission_roles (permission_id, role_id)
SELECT pm.id, r.id
FROM metadata.permissions pm
JOIN metadata.roles r ON r.role_key = 'user'
WHERE pm.table_name = 'tool_categories' AND pm.permission = 'read'
ON CONFLICT (permission_id, role_id) DO NOTHING;

-- The init scripts run as the deployment role, which create_schema_decision() admits since v0.84.0.
SELECT public.create_schema_decision(
  p_title          := 'RLS on tool_categories',
  p_entity_types   := ARRAY['tool_categories']::NAME[],
  p_context        := 'Script 38 put RLS on every table. Script 48 re-created tool_categories afterwards with table grants to web_anon and authenticated and no policies, so every signed-in user could write categories regardless of their permission rows.',
  p_decision       := 'Enable RLS on tool_categories with one policy per operation from has_permission, as script 38 does for tool_types: anonymous and signed-in callers read with the read permission, writes need create, update or delete. The user role gets read, as it has on tool_types.',
  p_rationale      := 'Permission rows only restrict access when a policy consults them; the table grants alone admit every signed-in user.',
  p_consequences   := 'Every signed-in user and anonymous visitor reads categories, as before; only roles holding create, update or delete permissions write them. A new table still needs its own policies.',
  p_migration_id   := 'neighborhood-hub/49_neh_tool_categories_rls');

COMMIT;

NOTIFY pgrst, 'reload schema';
