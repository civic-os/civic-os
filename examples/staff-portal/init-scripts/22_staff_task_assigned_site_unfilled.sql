-- ============================================================================
-- Staff Portal example: an empty "Assigned to Site" means the task is not assigned by site
-- 22: Dimension fill exemption (v0.94.0+)
-- ============================================================================
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Registering sites as the `site` dimension (21) gave every foreign key to sites the default fill, including
-- staff_tasks.assigned_to_site_id, the column that assigns a task to everyone at a site. An empty value there is
-- meaningful: the task goes to a person (assigned_to_id) or a role (assigned_to_role_id) instead. With the fill:
--   - a task assigned to a person also got Freedom School Site A as its "Assigned to Site";
--   - a task assigned to a role was filled with Site A, and the expansion trigger (15) checks the site before the
--     role, so it went to every staff member at Site A instead of the staff members with that role.
-- Exempting the column keeps it empty unless the user picks a site. The form leaves it empty and visible, and
-- re-registering the dimension keeps the exemption. staff_tasks.site_id keeps the fill.

BEGIN;

SELECT public.set_dimension_fill_exempt('site', 'public', 'staff_tasks', 'assigned_to_site_id');

-- The init scripts run as the deployment role, which create_schema_decision() admits since v0.84.0.
SELECT public.create_schema_decision(
  p_title          := 'Assigned to Site is not filled with the default site',
  p_entity_types   := ARRAY['staff_tasks']::NAME[],
  p_property_names := ARRAY['assigned_to_site_id']::NAME[],
  p_context        := 'Registering sites as a dimension filled every empty foreign key to sites with Freedom School Site A, including assigned_to_site_id, where empty means the task is assigned to a person or a role. Person tasks got a stray site, and role tasks went to everyone at Site A, since the expansion trigger checks the site before the role.',
  p_decision       := 'Exempt staff_tasks.assigned_to_site_id from the site default fill with set_dimension_fill_exempt().',
  p_rationale      := 'Assignment by site must be a choice the user makes. The exemption survives re-registering the dimension, and the form stops preselecting the default there.',
  p_consequences   := 'A task assigned to a person or a role keeps an empty Assigned to Site and reaches the right staff members. staff_tasks.site_id still gets the default site.',
  p_migration_id   := 'staff-portal/22_staff_task_assigned_site_unfilled');

COMMIT;

NOTIFY pgrst, 'reload schema';
