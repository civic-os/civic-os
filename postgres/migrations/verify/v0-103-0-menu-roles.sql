-- Verify civic_os:v0-103-0-menu-roles
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT node_key, role_id FROM metadata.menu_node_roles WHERE FALSE;
SELECT limit_to_roles FROM metadata.menu_nodes WHERE FALSE;

SELECT 1 / COUNT(*) FROM pg_class
WHERE oid = 'metadata.menu_node_roles'::regclass AND relrowsecurity;

SELECT 1 / (CASE WHEN COUNT(*) = 2 THEN 1 ELSE 0 END) FROM pg_trigger
WHERE tgrelid = 'metadata.menu_node_roles'::regclass
  AND tgname IN ('menu_node_roles_stamp_version', 'menu_node_roles_stamp_version_truncate');

SELECT node_key, visible_to_roles, role_visible FROM public.schema_menu_nodes WHERE FALSE;
SELECT 1 / COUNT(*) FROM pg_class
WHERE oid = 'public.schema_menu_nodes'::regclass AND reloptions @> ARRAY['security_invoker=true'];

SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'metadata.menu_role_visible(text)', 'EXECUTE')
                  AND has_function_privilege('authenticated', 'metadata.menu_role_visible(text)', 'EXECUTE')
                  AND has_function_privilege('authenticated', 'public.set_menu_node_roles(text, text[])', 'EXECUTE')
                  AND has_function_privilege('authenticated', 'public.get_menu_roles()', 'EXECUTE')
                  AND has_function_privilege('authenticated', 'public.save_menu_tree(jsonb, timestamptz)', 'EXECUTE')
                  AND NOT has_function_privilege('web_anon', 'public.set_menu_node_roles(text, text[])', 'EXECUTE')
                  AND NOT has_function_privilege('web_anon', 'public.get_menu_roles()', 'EXECUTE')
                 THEN 1 ELSE 0 END);

ROLLBACK;
