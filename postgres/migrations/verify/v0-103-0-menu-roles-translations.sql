-- Verify civic_os:v0-103-0-menu-roles-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

DO $$
BEGIN
  IF (
    SELECT COUNT(*) FROM metadata.translations
    WHERE source_type = 'ui'
      AND source_key IN (
        'admin_menu.visible_to',
        'admin_menu.visible_to_value',
        'admin_menu.who_sees',
        'admin_menu.everyone',
        'admin_menu.same_as',
        'admin_menu.roles_from',
        'admin_menu.only_these_roles',
        'admin_menu.admins_only',
        'admin_menu.roles_help',
        'admin_menu.roles_disjoint',
        'admin_menu.roles_above_admins_only',
        'admin_menu.roles_load_error',
        'admin_menu.preview_as',
        'admin_menu.preview_everything',
        'admin_menu.preview_role_help',
        'admin_menu.preview_anonymous_help',
        'a11y.admin_menu.visible_to'
      )
      AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps')
  ) <> 102 THEN
    RAISE EXCEPTION 'Expected 17 keys x 6 locales (102 rows)';
  END IF;
END $$;
