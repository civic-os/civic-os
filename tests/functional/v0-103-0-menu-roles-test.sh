#!/bin/bash
# v0-103-0-menu-roles-test.sh
# Copyright (C) 2023-2026 Civic OS, L3C
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Asserts:
#   - a tree whose nodes name no roles looks the same to every caller
#   - a node that names roles hides its whole branch from a caller without one of them, at every depth; a
#     node without its own follows its parent, and its own roles only narrow the branch (a caller must pass
#     both, with a different role for each if need be); an empty list leaves it to admins; admins see all
#   - anonymous, stored, derived and admin callers each get their own rows, and a denied entity the caller
#     can read returns as a stub, so buildMenu does not list it as unplaced
#   - a caller who may edit the menu but is not admin reads every node, with role_visible as it applies to
#     them; everyone else never learns which roles a node names
#   - set_menu_node_roles(), save_menu_tree() and get_menu_roles() check permission (42501), the roles and
#     the payload (22023) and the node (P0002); a save without the key keeps stored roles, null clears
#     them, and a child lifted past a node the save drops is never shown to more people than before
#   - deleting a role, also a node's last one, never widens a node and moves the menu version, so a save
#     that read the tree before it is refused (PT409)
#   - buildMenu gives the server's rows and the full rows with the caller's roles applied the same menu
#
# Fixtures and assertions run in a rolled-back transaction. Needs packages/core/dist (npm run build:packages).
#
# Usage: ./tests/functional/v0-103-0-menu-roles-test.sh
# Environment: DATABASE_URL (superuser)

set -euo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CORE="$ROOT/packages/core/dist/index.js"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

if [ ! -f "$CORE" ]; then
  echo "FAIL: $CORE is missing; run npm run build:packages first"
  exit 1
fi

# One line per caller: what the browser fetches, plus the caller's roles
EXPORT_SQL="SELECT 'JSON', :'label', json_build_object(
  'entities', (SELECT COALESCE(json_agg(json_build_object('table_name', se.table_name, 'display_name', se.display_name, 'sort_order', se.sort_order)), '[]') FROM public.schema_entities se),
  'rows', (SELECT COALESCE(json_agg(row_to_json(m)), '[]') FROM public.schema_menu_nodes m),
  'dashboards', (SELECT COALESCE(json_agg(d.id), '[]') FROM metadata.dashboards d),
  'roles', to_json(public.get_user_roles()));"

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -At -F $'\t' -v export_sql="$EXPORT_SQL" > "$OUT/fixture.out" <<'SQL'
BEGIN;
SELECT set_config('request.jwt.claims', '{}', true) IS NULL;
SELECT set_config('request.headers', '{}', true) IS NULL;

INSERT INTO metadata.civic_os_users (id, display_name) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'mr admin'),
  ('00000000-0000-0000-0000-0000000000e2', 'mr user'),
  ('00000000-0000-0000-0000-0000000000e3', 'mr client')
ON CONFLICT DO NOTHING;

INSERT INTO metadata.roles (role_key, display_name) VALUES
  ('mr_lead', 'MR lead'), ('mr_aide', 'MR aide'), ('mr_menu', 'MR menu editor'), ('mr_gone', 'MR gone');
INSERT INTO metadata.permission_roles (role_id, permission_id)
SELECT r.id, p.id FROM metadata.roles r CROSS JOIN metadata.permissions p
WHERE r.role_key = 'mr_menu' AND p.table_name = 'metadata.menu_nodes' AND p.permission = 'update';

CREATE TABLE public.mr_open (id INT PRIMARY KEY);
CREATE TABLE public.mr_staff (id INT PRIMARY KEY);
CREATE TABLE public.mr_deep (id INT PRIMARY KEY);
CREATE TABLE public.mr_both (id INT PRIMARY KEY);
CREATE TABLE public.mr_top (id INT PRIMARY KEY);
CREATE TABLE public.mr_under (id INT PRIMARY KEY);
CREATE TABLE public.mr_secret (id INT PRIMARY KEY);
CREATE TABLE public.mr_mine (id INT PRIMARY KEY);
GRANT SELECT ON public.mr_open, public.mr_staff, public.mr_deep, public.mr_both, public.mr_top, public.mr_under,
  public.mr_secret, public.mr_mine TO web_anon, authenticated;

-- A role computed per request from a linked record
CREATE TABLE public.mr_ext (
  id BIGSERIAL PRIMARY KEY,
  user_id UUID NOT NULL UNIQUE REFERENCES metadata.civic_os_users(id),
  display_name TEXT);
INSERT INTO metadata.entities (table_name, display_name) VALUES ('mr_ext', 'MR extension');
INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column) VALUES ('mr_ext', 'user_id');
SELECT public.add_profile_extension_role('mr_ext', 'mr_client', 'MR client') IS NULL;
INSERT INTO public.mr_ext (user_id, display_name) VALUES ('00000000-0000-0000-0000-0000000000e3', 'x');

INSERT INTO metadata.dashboards (display_name, is_public, created_by) VALUES
  ('MR public', TRUE, '00000000-0000-0000-0000-0000000000e1'),
  ('MR leads', FALSE, '00000000-0000-0000-0000-0000000000e1');
INSERT INTO metadata.dashboard_roles (dashboard_id, role_id, mode)
SELECT d.id, r.id, 'show' FROM metadata.dashboards d, metadata.roles r WHERE d.display_name = 'MR leads' AND r.role_key = 'mr_lead';

-- mr_open                          everyone
-- h_lead   (roles set below)       a heading three levels deep
--   mr_staff                       no roles
--   h_sub                          no roles
--     mr_deep                      no roles, depth 3
--     mr_both                      roles set below, depth 3
--   dashboard:<MR public>          no roles
-- mr_top   (roles set below)       an entity with an entity below it
--   mr_under                       no roles
-- h_admin                          roles set below
--   mr_secret
-- mr_mine                          roles set below
DELETE FROM metadata.menu_nodes;
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, display_name, parent_node_key, sort_order) VALUES
  ('mr_open', 'entity', 'mr_open', NULL, NULL, 1),
  ('h_lead', 'heading', NULL, 'Leads', NULL, 2),
  ('mr_top', 'entity', 'mr_top', NULL, NULL, 3),
  ('h_admin', 'heading', NULL, 'Admins', NULL, 4),
  ('mr_mine', 'entity', 'mr_mine', NULL, NULL, 5);
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, display_name, parent_node_key, sort_order) VALUES
  ('mr_staff', 'entity', 'mr_staff', NULL, 'h_lead', 1),
  ('h_sub', 'heading', NULL, 'Sub', 'h_lead', 2),
  ('mr_under', 'entity', 'mr_under', NULL, 'mr_top', 1),
  ('mr_secret', 'entity', 'mr_secret', NULL, 'h_admin', 1);
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, display_name, parent_node_key, sort_order) VALUES
  ('mr_deep', 'entity', 'mr_deep', NULL, 'h_sub', 1),
  ('mr_both', 'entity', 'mr_both', NULL, 'h_sub', 2);
INSERT INTO metadata.menu_nodes (node_key, node_kind, parent_node_key, dashboard_id, sort_order)
SELECT 'dashboard:' || d.id, 'dashboard', 'h_lead', d.id, 3 FROM metadata.dashboards d WHERE d.display_name = 'MR public';

-- The rows a sidebar shows, as key:parent, and the stubs: rows that only keep an entity out of the tail
CREATE FUNCTION public.mr_shape() RETURNS TEXT LANGUAGE sql AS $$
  SELECT string_agg(CASE WHEN m.node_kind = 'dashboard' THEN 'dash' ELSE m.node_key END || ':' || COALESCE(m.parent_node_key, '-'), ' '
                    ORDER BY (m.node_kind = 'dashboard'), m.node_key COLLATE "C")
  FROM public.schema_menu_nodes m WHERE NOT m.is_hidden AND (m.node_key LIKE 'mr\_%' OR m.node_key LIKE 'h\_%' OR m.node_kind = 'dashboard') $$;
CREATE FUNCTION public.mr_stubs() RETURNS TEXT LANGUAGE sql AS $$
  SELECT string_agg(m.node_key, ' ' ORDER BY m.node_key COLLATE "C") FROM public.schema_menu_nodes m WHERE m.is_hidden $$;
-- A node's roles as stored: 'all' when not limited, else its keys ('' = admins only)
CREATE FUNCTION public.mr_roles(p_key TEXT) RETURNS TEXT LANGUAGE sql SECURITY DEFINER AS $$
  SELECT CASE WHEN NOT n.limit_to_roles THEN 'all' ELSE COALESCE((
    SELECT string_agg(r.role_key, ',' ORDER BY r.role_key COLLATE "C") FROM metadata.menu_node_roles nr
    JOIN metadata.roles r ON r.id = nr.role_id WHERE nr.node_key = n.node_key), '') END
  FROM metadata.menu_nodes n WHERE n.node_key = p_key $$;
-- The SQLSTATE a statement raises, or 'ok'
CREATE FUNCTION public.mr_raises(p_sql TEXT) RETURNS TEXT LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE;
END $$;
CREATE FUNCTION public.mr_message(p_sql TEXT) RETURNS TEXT LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $$;
CREATE FUNCTION public.mr_version() RETURNS TIMESTAMPTZ LANGUAGE sql SECURITY DEFINER AS $$ SELECT changed_at FROM metadata.menu_version $$;
-- The payload an editor that predates roles sends: every key except visible_to_roles
CREATE FUNCTION public.mr_payload() RETURNS JSONB LANGUAGE sql AS $$
  SELECT jsonb_agg(jsonb_build_object('node_key', m.node_key, 'node_kind', m.node_kind, 'target_key', m.target_key,
    'display_name', m.base_display_name, 'icon', m.icon, 'parent_node_key', m.parent_node_key, 'sort_order', m.sort_order,
    'is_hidden', m.is_hidden, 'collapsed_by_default', m.collapsed_by_default, 'dashboard_id', m.dashboard_id))
  FROM public.schema_menu_nodes m $$;
-- The payload with one node's visible_to_roles set
CREATE FUNCTION public.mr_payload_with(p_key TEXT, p_roles JSONB) RETURNS JSONB LANGUAGE sql AS $$
  SELECT jsonb_agg(CASE WHEN e->>'node_key' = p_key THEN e || jsonb_build_object('visible_to_roles', p_roles) ELSE e END)
  FROM jsonb_array_elements(public.mr_payload()) e $$;
GRANT EXECUTE ON FUNCTION public.mr_shape(), public.mr_stubs(), public.mr_roles(TEXT), public.mr_raises(TEXT), public.mr_message(TEXT),
  public.mr_version(), public.mr_payload(), public.mr_payload_with(TEXT, JSONB) TO web_anon, authenticated;

-- ---------------------------------------------------------------------------
-- 1. No roles set: the tree is everyone's
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.menu_nodes WHERE limit_to_roles), 'a new node is not limited';
END $$;
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE web_anon;
DO $$
BEGIN
  ASSERT public.mr_shape() = 'h_admin:- h_lead:- h_sub:h_lead mr_both:h_sub mr_deep:h_sub mr_mine:- mr_open:- mr_secret:h_admin mr_staff:h_lead mr_top:- mr_under:mr_top dash:h_lead',
    'without roles an anonymous caller sees the whole tree: ' || public.mr_shape();
  ASSERT public.mr_stubs() IS NULL, 'without roles nothing is held back';
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;

-- ---------------------------------------------------------------------------
-- 2. The setter, from the deployment session
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_before TIMESTAMPTZ := public.mr_version();
BEGIN
  PERFORM public.set_menu_node_roles('h_lead', ARRAY['mr_lead']);
  ASSERT public.mr_version() > v_before, 'setting roles moves the menu version';
  PERFORM public.set_menu_node_roles('mr_both', ARRAY['mr_aide']);
  PERFORM public.set_menu_node_roles('mr_top', ARRAY['mr_aide', 'mr_lead', 'mr_aide']);
  PERFORM public.set_menu_node_roles('h_admin', '{}');
  PERFORM public.set_menu_node_roles('mr_mine', ARRAY['mr_client']);
  ASSERT public.mr_roles('mr_top') = 'mr_aide,mr_lead', 'a role named twice is stored once';
  ASSERT public.mr_roles('h_admin') = '', 'an empty list limits the node to no role';
  ASSERT public.mr_roles('mr_staff') = 'all', 'children keep no roles of their own';
  ASSERT public.mr_raises($q$SELECT public.set_menu_node_roles('h_lead', ARRAY['mr_lead', 'nope'])$q$) = '22023', 'an unknown role is refused';
  ASSERT public.mr_message($q$SELECT public.set_menu_node_roles('h_lead', ARRAY['mr_lead', 'nope'])$q$) = 'Unknown role in the menu: nope',
    'the message names the role';
  ASSERT public.mr_raises($q$SELECT public.set_menu_node_roles('h_lead', ARRAY[NULL]::TEXT[])$q$) = '22023', 'a NULL role is refused';
  ASSERT public.mr_raises($q$SELECT public.set_menu_node_roles('nope', ARRAY['mr_lead'])$q$) = 'P0002', 'an unknown node is refused';
  ASSERT public.mr_roles('h_lead') = 'mr_lead', 'a refused call changes nothing';
  ASSERT public.mr_raises($q$INSERT INTO metadata.menu_node_roles (node_key, role_id) VALUES ('h_lead', 32000)$q$) = '23503',
    'the role must exist';
  ASSERT public.mr_raises($q$INSERT INTO metadata.menu_node_roles (node_key, role_id) SELECT 'nope', id FROM metadata.roles LIMIT 1$q$) = '23503',
    'the node must exist';
END $$;

-- ---------------------------------------------------------------------------
-- 3. Each caller's rows
-- ---------------------------------------------------------------------------
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE web_anon;
DO $$
BEGIN
  ASSERT public.mr_shape() = 'mr_open:-', 'anonymous: every limited branch is gone at every depth: ' || public.mr_shape();
  ASSERT public.mr_stubs() = 'mr_both mr_deep mr_mine mr_secret mr_staff mr_top mr_under',
    'anonymous: readable entities in a denied branch return as stubs: ' || public.mr_stubs();
  ASSERT NOT EXISTS (SELECT 1 FROM public.schema_menu_nodes WHERE visible_to_roles IS NOT NULL OR NOT role_visible),
    'anonymous: no row says which roles a node names';
  ASSERT NOT EXISTS (SELECT 1 FROM public.schema_menu_nodes WHERE is_hidden AND (parent_node_key IS NOT NULL OR base_display_name IS NOT NULL)),
    'anonymous: a stub carries neither its place nor a label';
  ASSERT (SELECT count(*) FROM metadata.menu_node_roles) = 0, 'anonymous: the table of roles reads empty';
  ASSERT public.mr_raises('SELECT * FROM public.get_menu_roles()') = '42501', 'anonymous: get_menu_roles() is refused';
  ASSERT public.mr_raises($q$SELECT public.set_menu_node_roles('mr_open', NULL)$q$) = '42501', 'anonymous: the setter is refused';
END $$;
\set label r:anonymous
:export_sql

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","roles":["user"]}', true) IS NULL;
DO $$
BEGIN
  ASSERT public.mr_shape() = 'mr_open:-', 'user: ' || public.mr_shape();
  ASSERT (SELECT count(*) FROM metadata.menu_node_roles) = 0, 'user: the table of roles reads empty';
  ASSERT public.mr_raises('SELECT * FROM public.get_menu_roles()') = '42501', 'user: get_menu_roles() is refused';
  ASSERT public.mr_raises($q$SELECT public.set_menu_node_roles('h_lead', NULL)$q$) = '42501', 'user: the setter is refused';
  ASSERT public.mr_raises($q$SELECT public.save_menu_tree('[]')$q$) = '42501', 'user: the save is refused';
  ASSERT public.mr_raises($q$INSERT INTO metadata.menu_node_roles (node_key, role_id) SELECT 'mr_open', id FROM metadata.roles WHERE role_key = 'user'$q$) = '42501',
    'user: a direct insert is refused';
  DELETE FROM metadata.menu_node_roles;
  ASSERT NOT FOUND, 'user: a direct delete reaches no row';
END $$;
\set label r:user
:export_sql

SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","roles":["user","mr_lead"]}', true) IS NULL;
DO $$
BEGIN
  ASSERT public.mr_shape() = 'h_lead:- h_sub:h_lead mr_deep:h_sub mr_open:- mr_staff:h_lead mr_top:- mr_under:mr_top dash:h_lead',
    'lead: children without roles follow the parent at depth 2 and 3, and a child with its own only narrows: ' || public.mr_shape();
  ASSERT public.mr_stubs() = 'mr_both mr_mine mr_secret', 'lead stubs: ' || public.mr_stubs();
END $$;
\set label r:lead
:export_sql

SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","roles":["user","mr_aide"]}', true) IS NULL;
DO $$
BEGIN
  ASSERT public.mr_shape() = 'mr_open:- mr_top:- mr_under:mr_top',
    'aide: a child''s own role never opens a branch the parent closes: ' || public.mr_shape();
END $$;
\set label r:aide
:export_sql

SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","roles":["user","mr_aide","mr_lead"]}', true) IS NULL;
DO $$
BEGIN
  ASSERT public.mr_shape() = 'h_lead:- h_sub:h_lead mr_both:h_sub mr_deep:h_sub mr_open:- mr_staff:h_lead mr_top:- mr_under:mr_top dash:h_lead',
    'both roles: a different role may pass each level: ' || public.mr_shape();
END $$;
\set label r:both
:export_sql

SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","roles":["admin"]}', true) IS NULL;
DO $$
BEGIN
  ASSERT public.mr_shape() = 'h_admin:- h_lead:- h_sub:h_lead mr_both:h_sub mr_deep:h_sub mr_mine:- mr_open:- mr_secret:h_admin mr_staff:h_lead mr_top:- mr_under:mr_top dash:h_lead',
    'admin: everything, holding none of the roles: ' || public.mr_shape();
  ASSERT NOT EXISTS (SELECT 1 FROM public.schema_menu_nodes WHERE NOT role_visible), 'admin: role_visible is true throughout';
  ASSERT (SELECT visible_to_roles FROM public.schema_menu_nodes WHERE node_key = 'mr_top') = ARRAY['mr_aide', 'mr_lead'], 'admin: roles read sorted';
  ASSERT (SELECT visible_to_roles FROM public.schema_menu_nodes WHERE node_key = 'h_admin') = '{}', 'admin: admins only reads as an empty list';
  ASSERT (SELECT visible_to_roles IS NULL FROM public.schema_menu_nodes WHERE node_key = 'mr_staff'), 'admin: no roles reads as NULL';
END $$;
\set label r:full
:export_sql

SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","roles":["user","mr_menu","mr_aide"]}', true) IS NULL;
DO $$
DECLARE
  v_role RECORD;
BEGIN
  ASSERT (SELECT count(*) FROM public.schema_menu_nodes) = 12, 'menu editor: reads every node';
  ASSERT (SELECT visible_to_roles FROM public.schema_menu_nodes WHERE node_key = 'h_lead') = ARRAY['mr_lead'], 'menu editor: reads the roles';
  ASSERT (SELECT string_agg(node_key, ' ' ORDER BY node_key COLLATE "C") FROM public.schema_menu_nodes WHERE NOT role_visible) = 'h_admin h_lead mr_mine',
    'menu editor: role_visible answers for each node by itself';
  ASSERT NOT EXISTS (SELECT 1 FROM public.schema_menu_nodes WHERE is_hidden), 'menu editor: is_hidden stays what is stored';

  SELECT * INTO v_role FROM public.get_menu_roles() WHERE role_key = 'mr_client';
  ASSERT v_role.display_name = 'MR client' AND v_role.is_derived, 'get_menu_roles(): a derived role is marked';
  ASSERT (SELECT NOT is_derived AND display_name = 'MR lead' FROM public.get_menu_roles() WHERE role_key = 'mr_lead'), 'get_menu_roles(): a stored role';
  ASSERT EXISTS (SELECT 1 FROM public.get_menu_roles() WHERE role_key = 'anonymous'), 'get_menu_roles(): anonymous is offered';
END $$;
\set label r:editor
:export_sql
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","roles":["admin"]}', true) IS NULL;

DO $$
DECLARE
  v_pub INT := (SELECT id FROM metadata.dashboards WHERE display_name = 'MR public');
  v_lead INT := (SELECT id FROM metadata.dashboards WHERE display_name = 'MR leads');
BEGIN
  ASSERT (SELECT v_pub = ANY (dashboard_ids) AND v_lead = ANY (dashboard_ids) FROM public.get_menu_roles() WHERE role_key = 'mr_lead'),
    'get_menu_roles(): public dashboards and the role''s own';
  ASSERT (SELECT v_pub = ANY (dashboard_ids) AND NOT v_lead = ANY (dashboard_ids) FROM public.get_menu_roles() WHERE role_key = 'mr_aide'),
    'get_menu_roles(): not another role''s';
  ASSERT (SELECT v_lead = ANY (dashboard_ids) FROM public.get_menu_roles() WHERE role_key = 'admin'), 'get_menu_roles(): every one for admin';
END $$;

-- A derived role, as PostgREST runs the request
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE web_anon;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e3","role":"authenticated","roles":["user"]}', true) IS NULL;
SELECT metadata.check_jwt() IS NULL;
DO $$
BEGIN
  ASSERT 'mr_client' = ANY (public.get_user_roles()), 'the derived role is held for this request';
  ASSERT public.mr_shape() = 'mr_mine:- mr_open:-', 'client: a derived role opens its node: ' || public.mr_shape();
END $$;
\set label r:client
:export_sql
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{}', true) IS NULL, set_config('civic_os.derived_roles', '', true) IS NULL;

-- ---------------------------------------------------------------------------
-- 4. save_menu_tree(), as a menu editor who is not admin
-- ---------------------------------------------------------------------------
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated","roles":["user","mr_menu"]}', true) IS NULL;
DO $$
DECLARE
  v_tree JSONB;
BEGIN
  PERFORM public.save_menu_tree(public.mr_payload(), public.mr_version());
  ASSERT public.mr_roles('h_lead') = 'mr_lead' AND public.mr_roles('mr_top') = 'mr_aide,mr_lead' AND public.mr_roles('h_admin') = ''
     AND public.mr_roles('mr_both') = 'mr_aide' AND public.mr_roles('mr_staff') = 'all',
    'a save without the key keeps every node''s roles, an empty list included';

  PERFORM public.save_menu_tree(public.mr_payload_with('mr_staff', '["mr_lead", "mr_aide"]'));
  ASSERT public.mr_roles('mr_staff') = 'mr_aide,mr_lead', 'an array sets the roles';
  PERFORM public.save_menu_tree(public.mr_payload_with('mr_staff', '[]'));
  ASSERT public.mr_roles('mr_staff') = '', 'an empty array leaves the node to admins';
  PERFORM public.save_menu_tree(public.mr_payload_with('mr_staff', 'null'));
  ASSERT public.mr_roles('mr_staff') = 'all', 'null clears the roles';

  ASSERT public.mr_message($q$SELECT public.save_menu_tree(public.mr_payload_with('mr_staff', '["mr_lead", "nope"]'))$q$) = 'Unknown role in the menu: nope',
    'a save that names an unknown role is refused';
  ASSERT public.mr_raises($q$SELECT public.save_menu_tree(public.mr_payload_with('mr_staff', '["nope"]'))$q$) = '22023', 'with 22023';
  ASSERT public.mr_raises($q$SELECT public.save_menu_tree(public.mr_payload_with('mr_staff', '["mr_lead", null]'))$q$) = '22023', 'a null item is refused';
  ASSERT public.mr_raises($q$SELECT public.save_menu_tree(public.mr_payload_with('mr_staff', '"mr_lead"'))$q$) = '22023', 'a value that is not a list is refused';
  ASSERT public.mr_message($q$SELECT public.save_menu_tree(public.mr_payload_with('mr_staff', '{"a":1}'))$q$) = 'visible_to_roles must be an array of role keys or null: mr_staff',
    'the message names the node';
  ASSERT (SELECT count(*) FROM public.schema_menu_nodes) = 12 AND public.mr_roles('h_lead') = 'mr_lead', 'a refused save changes nothing';

  -- A node added in the same save
  v_tree := public.mr_payload() || '[{"node_key":"h_new","node_kind":"heading","display_name":"New","sort_order":9,"visible_to_roles":["mr_aide"]},
                                     {"node_key":"h_plain","node_kind":"heading","display_name":"Plain","sort_order":10}]';
  PERFORM public.save_menu_tree(v_tree);
  ASSERT public.mr_roles('h_new') = 'mr_aide' AND public.mr_roles('h_plain') = 'all', 'new nodes take the roles given, or none';
  PERFORM public.save_menu_tree((SELECT jsonb_agg(e) FROM jsonb_array_elements(public.mr_payload()) e WHERE e->>'node_key' NOT IN ('h_new', 'h_plain')));
  ASSERT public.mr_roles('h_new') IS NULL, 'a node left out of the save is gone';
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{}', true) IS NULL;
DO $$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.menu_node_roles nr WHERE nr.node_key = 'h_new'), 'and its roles with it';
END $$;

-- An entity that is no longer one is dropped from the save, and its child moves up. The child had to pass
-- the dropped node's roles, so it takes them.
CREATE TABLE public.mr_child (id INT PRIMARY KEY);
CREATE TABLE public.mr_child2 (id INT PRIMARY KEY);
GRANT SELECT ON public.mr_child, public.mr_child2 TO web_anon, authenticated;
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, parent_node_key, sort_order) VALUES
  ('mr_child', 'entity', 'mr_child', 'mr_top', 2), ('mr_child2', 'entity', 'mr_child2', 'mr_top', 3);
SELECT public.set_menu_node_roles('mr_child', ARRAY['mr_lead', 'mr_client']) IS NULL;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated","roles":["admin"]}', true) IS NULL;
CREATE TEMP TABLE mr_before AS SELECT public.mr_payload() AS tree;
DROP TABLE public.mr_top;
DO $$
BEGIN
  PERFORM public.save_menu_tree((SELECT tree FROM mr_before));
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.menu_nodes WHERE node_key = 'mr_top'), 'the entity that is gone is not saved';
  ASSERT (SELECT parent_node_key IS NULL FROM metadata.menu_nodes WHERE node_key = 'mr_under'), 'its child moves up';
  ASSERT public.mr_roles('mr_under') = 'mr_aide,mr_lead', 'a child without roles takes those it stood under: ' || public.mr_roles('mr_under');
  ASSERT public.mr_roles('mr_child') = 'mr_lead', 'a child with its own keeps the roles both had: ' || public.mr_roles('mr_child');
END $$;

-- ---------------------------------------------------------------------------
-- 5. Deleting a role
-- ---------------------------------------------------------------------------
SELECT public.set_menu_node_roles('mr_open', ARRAY['mr_gone']) IS NULL, public.set_menu_node_roles('mr_staff', ARRAY['mr_gone', 'mr_lead']) IS NULL;
DO $$
DECLARE
  v_version TIMESTAMPTZ := public.mr_version();
  v_tree JSONB := public.mr_payload();
  v_state TEXT := 'ok';
BEGIN
  DELETE FROM metadata.roles WHERE role_key = 'mr_gone';
  ASSERT public.mr_roles('mr_open') = '', 'a node whose last role is deleted is left to admins, not opened';
  ASSERT public.mr_roles('mr_staff') = 'mr_lead', 'a node with other roles keeps them';
  ASSERT public.mr_version() > v_version, 'the delete moves the menu version';
  BEGIN
    PERFORM public.save_menu_tree(v_tree, v_version);
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    v_state := SQLSTATE;
  END;
  ASSERT v_state = 'PT409', 'a save that read the tree before the delete is refused';
END $$;
SELECT set_config('request.jwt.claims', '{}', true) IS NULL;
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE web_anon;
DO $$
BEGIN
  ASSERT public.mr_shape() IS NULL, 'the node stays closed to others: ' || public.mr_shape();
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT public.set_menu_node_roles('mr_open', NULL) IS NULL;
DO $$ BEGIN ASSERT public.mr_roles('mr_open') = 'all', 'NULL removes the limit'; END $$;

ROLLBACK;
SQL
echo "PASS: per-caller rows, inheritance and narrowing, permission checks, saves and role deletes"

# --------------------------------------------------------------------------
# buildMenu over the caller's rows = buildMenu over the full rows with the caller's roles applied
# --------------------------------------------------------------------------
grep -h '^JSON' "$OUT/fixture.out" | node --input-type=module -e '
import { readFileSync } from "node:fs";
import { isDeepStrictEqual } from "node:util";
const { buildMenu } = await import(process.argv[1]);
const exports = new Map(readFileSync(0, "utf8").trim().split("\n").map(l => { const [, label, json] = l.split("\t"); return [label, JSON.parse(json)]; }));
const flatten = (entries, parent, out) => { for (const e of entries) { out.push(`${e.key}:${parent ?? "-"}`); flatten(e.children, e.key, out); } return out; };
const full = exports.get("r:full").rows;
let failed = 0, checked = 0;
for (const [label, { entities, rows, dashboards, roles }] of exports) {
  if (label === "r:full") continue;
  const seen = new Set(dashboards);
  const applied = full.map(r => ({
    ...r,
    dashboard_display_name: seen.has(r.dashboard_id) ? r.dashboard_display_name : null,
    is_hidden: r.is_hidden || (r.visible_to_roles !== null && !r.visible_to_roles.some(k => roles.includes(k))),
  }));
  // A menu editor reads every node; role_visible says which ones their own sidebar leaves out
  const mine = buildMenu(entities, rows.map(r => ({ ...r, is_hidden: r.is_hidden || !r.role_visible })));
  if (!isDeepStrictEqual(mine, buildMenu(entities, applied))) { failed++; console.log(`FAIL: ${label}: buildMenu differs from the full rows`); }
  const placed = flatten(mine, null, []);
  const denied = full.filter(r => r.node_key.startsWith("mr_") && !placed.some(p => p.startsWith(`${r.node_key}:`))).map(r => r.node_key);
  if (label !== "r:both" && denied.length === 0) { failed++; console.log(`FAIL: ${label}: nothing was held back`); }
  if (label !== "r:editor") {
    const keys = new Set(rows.map(r => r.node_key));
    const rendered = flatten(mine.filter(e => keys.has(e.key)), null, []).sort();
    const server = rows.filter(r => !r.is_hidden).map(r => `${r.node_key}:${r.parent_node_key ?? "-"}`).sort();
    if (!isDeepStrictEqual(rendered, server)) { failed++; console.log(`FAIL: ${label}: server rows ${server} != rendered ${rendered}`); }
  }
  checked++;
}
if (checked !== 7) { console.log(`FAIL: ${checked} callers exported, expected 7`); process.exit(1); }
if (failed) process.exit(1);
console.log(`PASS: the server filters as buildMenu does for ${checked} callers`);
' "$CORE"
