#!/bin/bash
# =============================================================================
# Functional Test: v0-104-1 system notes cannot be written over the API (issue #322)
# =============================================================================
# Section 1 (SQL) writes, edits and deletes notes the way PostgREST does: session user
# `authenticator`, then SET ROLE authenticated, with the caller in request.jwt.claims. It checks
#   - system notes: refused by direct call and direct insert, for admins too; accepted from
#     SECURITY DEFINER functions and from any trigger, deferred ones included
#   - the functions behind create_entity_note() refuse a direct call
#   - ordinary notes: created with notes:create (notes:read is not needed), only under one's own
#     name; content is editable, type, record and author are not
#   - an existing system note: nobody edits it, only an admin deletes it
#   - migrations and workers (no JWT) still write any note
# All fixtures live in one transaction that is rolled back.
#
# Section 2 (API) repeats the direct calls over HTTP with real Keycloak tokens, on the
# community-center example's reservation_requests notes. It deletes what it wrote.
#
# Usage:
#   ./tests/functional/v0-104-1-system-notes-test.sh
#
# Environment overrides (the connecting user must be a superuser, to create fixtures):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   SKIP_API=1     skip section 2 (no PostgREST or Keycloak running)
# =============================================================================

set -uo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"
POSTGREST_URL="${POSTGREST_URL:-http://localhost:3000}"
KEYCLOAK_URL="${KEYCLOAK_URL:-http://localhost:8082}"
KEYCLOAK_REALM="${KEYCLOAK_REALM:-civic-os-dev}"
KEYCLOAK_CLIENT="${KEYCLOAK_CLIENT:-civic-os-dev-client}"
FAIL=0

echo "1. SQL"
if ! psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -At <<'SQL'
\o /dev/null
BEGIN;

-- ---------------------------------------------------------------------------
-- Fixtures (as the superuser)
-- ---------------------------------------------------------------------------
INSERT INTO metadata.civic_os_users (id, display_name) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'system notes test A'),
  ('00000000-0000-0000-0000-0000000000c2', 'system notes test B'),
  ('00000000-0000-0000-0000-0000000000c3', 'system notes test admin');

CREATE TABLE public.sysnote_ent (id int PRIMARY KEY, display_name text);
INSERT INTO metadata.entities (table_name, enable_notes) VALUES ('sysnote_ent', true)
  ON CONFLICT (table_name) DO UPDATE SET enable_notes = true;
INSERT INTO metadata.permissions (table_name, permission)
VALUES ('sysnote_ent:notes', 'read'), ('sysnote_ent:notes', 'create') ON CONFLICT DO NOTHING;

-- sysnote_plain holds no notes permission, sysnote_create only create, sysnote_rw both. The
-- admin role gets none either: admins write notes without the grant.
INSERT INTO metadata.roles (role_key, display_name) VALUES
  ('sysnote_plain', 'sysnote_plain'), ('sysnote_create', 'sysnote_create'), ('sysnote_rw', 'sysnote_rw');
INSERT INTO metadata.permission_roles (role_id, permission_id)
SELECT r.id, p.id FROM metadata.roles r, metadata.permissions p
WHERE p.table_name = 'sysnote_ent:notes'
  AND ((r.role_key = 'sysnote_create' AND p.permission::text = 'create') OR r.role_key = 'sysnote_rw')
ON CONFLICT DO NOTHING;

INSERT INTO metadata.entity_notes (id, entity_type, entity_id, author_id, content, note_type) VALUES
  (990000001, 'sysnote_ent', '1', '00000000-0000-0000-0000-0000000000c1', 'old system note', 'system'),
  (990000002, 'sysnote_ent', '1', '00000000-0000-0000-0000-0000000000c1', 'old note', 'note'),
  (990000003, 'sysnote_ent', '1', '00000000-0000-0000-0000-0000000000c1', 'note to delete', 'note'),
  (990000004, 'sysnote_ent', '1', '00000000-0000-0000-0000-0000000000c1', 'system note for the admin to delete', 'system');

-- What an integrator installs: actions and triggers, with the owner's or the caller's rights
CREATE FUNCTION public.sysnote_action_definer() RETURNS bigint LANGUAGE sql SECURITY DEFINER AS
  $$ SELECT public.create_entity_note('sysnote_ent', '1', 'definer action', 'system') $$;
CREATE FUNCTION public.sysnote_action_invoker() RETURNS bigint LANGUAGE sql AS
  $$ SELECT public.create_entity_note('sysnote_ent', '1', 'invoker action', 'system') $$;

CREATE TABLE public.sysnote_t_definer (i int);
CREATE TABLE public.sysnote_t_invoker (i int);
CREATE TABLE public.sysnote_t_deferred (i int);
CREATE TABLE public.sysnote_t_raw (i int);
CREATE TABLE public.sysnote_t_other (i int);
GRANT INSERT ON public.sysnote_t_definer, public.sysnote_t_invoker, public.sysnote_t_deferred,
  public.sysnote_t_raw, public.sysnote_t_other TO authenticated;

CREATE FUNCTION public.sysnote_trg_definer() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN PERFORM public.create_entity_note('sysnote_ent', '1', TG_ARGV[0], 'system'); RETURN NEW; END $$;
CREATE FUNCTION public.sysnote_trg_invoker() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN PERFORM public.create_entity_note('sysnote_ent', '1', TG_ARGV[0], 'system'); RETURN NEW; END $$;
CREATE FUNCTION public.sysnote_trg_raw() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN INSERT INTO public.entity_notes (entity_type, entity_id, author_id, content, note_type)
      VALUES ('sysnote_ent', '1', public.current_user_id(), 'raw insert in a trigger', 'system'); RETURN NEW; END $$;
CREATE FUNCTION public.sysnote_trg_other() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN PERFORM public.create_entity_note('sysnote_ent', '1', 'invoker trigger, other author', 'system', true,
        '00000000-0000-0000-0000-0000000000c1'); RETURN NEW; END $$;
CREATE TRIGGER t BEFORE INSERT ON public.sysnote_t_definer
  FOR EACH ROW EXECUTE FUNCTION public.sysnote_trg_definer('definer trigger');
CREATE TRIGGER t BEFORE INSERT ON public.sysnote_t_invoker
  FOR EACH ROW EXECUTE FUNCTION public.sysnote_trg_invoker('invoker trigger');
CREATE CONSTRAINT TRIGGER t AFTER INSERT ON public.sysnote_t_deferred DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.sysnote_trg_invoker('deferred invoker trigger');
CREATE TRIGGER t BEFORE INSERT ON public.sysnote_t_raw
  FOR EACH ROW EXECUTE FUNCTION public.sysnote_trg_raw();
CREATE TRIGGER t BEFORE INSERT ON public.sysnote_t_other
  FOR EACH ROW EXECUTE FUNCTION public.sysnote_trg_other();
GRANT EXECUTE ON FUNCTION public.sysnote_action_definer(), public.sysnote_action_invoker(),
  public.sysnote_trg_definer(), public.sysnote_trg_invoker(), public.sysnote_trg_raw(),
  public.sysnote_trg_other() TO authenticated;

-- check() runs one statement with the caller's rights and records '<n> rows' or the SQLSTATE
CREATE TEMP TABLE results (n serial, name text, expected text, actual text);
GRANT INSERT ON results TO authenticated;
GRANT USAGE ON SEQUENCE results_n_seq TO authenticated;
CREATE FUNCTION pg_temp.check(p_name text, p_expected text, p_sql text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_rows int; v_actual text;
BEGIN
  BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    v_actual := v_rows || ' rows';
  EXCEPTION WHEN OTHERS THEN
    v_actual := SQLSTATE;
  END;
  INSERT INTO pg_temp.results (name, expected, actual) VALUES (p_name, p_expected, v_actual);
END $$;
CREATE FUNCTION pg_temp.act_as(p_sub text, p_role text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', format(
    '{"sub":"00000000-0000-0000-0000-0000000000%s","role":"authenticated","realm_access":{"roles":["%s"]}}',
    p_sub, p_role), true) $$;
GRANT EXECUTE ON FUNCTION pg_temp.check(text, text, text), pg_temp.act_as(text, text) TO PUBLIC;

SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;

-- ---------------------------------------------------------------------------
-- A signed-in user with no notes permission
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_as('c2', 'sysnote_plain');
SELECT pg_temp.check('direct call for a system note is refused', '42501',
  $$SELECT create_entity_note('sysnote_ent', '1', 'direct system', 'system')$$);
SELECT pg_temp.check('direct call for a note without the permission is refused', 'P0001',
  $$SELECT create_entity_note('sysnote_ent', '1', 'direct note, no permission')$$);
SELECT pg_temp.check('a definer action writes a system note', '1 rows',
  $$SELECT sysnote_action_definer()$$);
SELECT pg_temp.check('an action with the caller''s rights is refused', '42501',
  $$SELECT sysnote_action_invoker()$$);
SELECT pg_temp.check('a definer trigger writes a system note', '1 rows',
  $$INSERT INTO sysnote_t_definer VALUES (1)$$);
SELECT pg_temp.check('a trigger with the caller''s rights writes a system note', '1 rows',
  $$INSERT INTO sysnote_t_invoker VALUES (1)$$);
SELECT pg_temp.check('a deferred trigger with the caller''s rights is accepted', '1 rows',
  $$INSERT INTO sysnote_t_deferred VALUES (1)$$);
SET CONSTRAINTS ALL IMMEDIATE;
SELECT pg_temp.check('a trigger with the caller''s rights cannot name another author', 'P0001',
  $$INSERT INTO sysnote_t_other VALUES (1)$$);
SELECT pg_temp.check('the trigger helper refuses a direct call', '42501',
  $$SELECT metadata.create_trigger_system_note('sysnote_ent', '1', 'helper', true, NULL)$$);
SELECT pg_temp.check('the internal writer refuses a direct call', '42501',
  $$SELECT metadata._create_entity_note('sysnote_ent', '1', 'internal', 'system', true, NULL)$$);

-- ---------------------------------------------------------------------------
-- notes:create without notes:read
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_as('c1', 'sysnote_create');
SELECT pg_temp.check('a note needs notes:create only', '1 rows',
  $$SELECT create_entity_note('sysnote_ent', '1', 'direct note')$$);
SELECT pg_temp.check('direct call for a system note is refused with notes:create too', '42501',
  $$SELECT create_entity_note('sysnote_ent', '1', 'direct system', 'system')$$);
SELECT pg_temp.check('direct call with a NULL type is refused', '42501',
  $$SELECT create_entity_note('sysnote_ent', '1', 'direct null type', NULL)$$);
SELECT pg_temp.check('direct call naming another author is refused', 'P0001',
  $$SELECT create_entity_note('sysnote_ent', '1', 'other author', 'note', true, '00000000-0000-0000-0000-0000000000c2')$$);
SELECT pg_temp.check('inserting one''s own system note is refused', '42501',
  $$INSERT INTO entity_notes (entity_type, entity_id, author_id, content, note_type)
    VALUES ('sysnote_ent', '1', '00000000-0000-0000-0000-0000000000c1', 'inserted system', 'system')$$);
SELECT pg_temp.check('a trigger that inserts the row itself with the caller''s rights is refused', '42501',
  $$INSERT INTO sysnote_t_raw VALUES (1)$$);
SELECT pg_temp.check('inserting a note as someone else is refused', '42501',
  $$INSERT INTO entity_notes (entity_type, entity_id, author_id, content)
    VALUES ('sysnote_ent', '1', '00000000-0000-0000-0000-0000000000c2', 'inserted as B')$$);
SELECT pg_temp.check('inserting one''s own note is accepted', '1 rows',
  $$INSERT INTO entity_notes (entity_type, entity_id, author_id, content)
    VALUES ('sysnote_ent', '1', '00000000-0000-0000-0000-0000000000c1', 'inserted note')$$);

-- ---------------------------------------------------------------------------
-- The author, with read and create: editing and deleting
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_as('c1', 'sysnote_rw');
SELECT pg_temp.check('the author edits a note''s text', '1 rows',
  $$UPDATE entity_notes SET content = 'edited note', updated_at = now() WHERE id = 990000002$$);
SELECT pg_temp.check('the author cannot turn a note into a system note', '42501',
  $$UPDATE entity_notes SET note_type = 'system' WHERE id = 990000002$$);
SELECT pg_temp.check('the author cannot move a note to another record', '42501',
  $$UPDATE entity_notes SET entity_id = '2' WHERE id = 990000002$$);
SELECT pg_temp.check('the author cannot give a note to someone else', '42501',
  $$UPDATE entity_notes SET author_id = '00000000-0000-0000-0000-0000000000c2' WHERE id = 990000002$$);
SELECT pg_temp.check('the author cannot edit a system note', '0 rows',
  $$UPDATE entity_notes SET content = 'forged' WHERE id = 990000001$$);
SELECT pg_temp.check('the author cannot delete a system note', '0 rows',
  $$DELETE FROM entity_notes WHERE id = 990000001$$);
SELECT pg_temp.check('the author deletes a note', '1 rows',
  $$DELETE FROM entity_notes WHERE id = 990000003$$);

-- ---------------------------------------------------------------------------
-- An admin
-- ---------------------------------------------------------------------------
SELECT pg_temp.act_as('c3', 'admin');
SELECT pg_temp.check('an admin without the notes permission writes a note', '1 rows',
  $$SELECT create_entity_note('sysnote_ent', '1', 'admin note')$$);
SELECT pg_temp.check('an admin''s direct call for a system note is refused', '42501',
  $$SELECT create_entity_note('sysnote_ent', '1', 'admin system', 'system')$$);
SELECT pg_temp.check('an admin''s direct call naming another author is refused', 'P0001',
  $$SELECT create_entity_note('sysnote_ent', '1', 'admin as A', 'note', true, '00000000-0000-0000-0000-0000000000c1')$$);
SELECT pg_temp.check('an admin cannot edit a system note', '0 rows',
  $$UPDATE entity_notes SET content = 'forged' WHERE id = 990000004$$);
SELECT pg_temp.check('an admin deletes a system note', '1 rows',
  $$DELETE FROM entity_notes WHERE id = 990000004$$);

-- ---------------------------------------------------------------------------
-- A migration or worker (no JWT), then exactly the accepted notes exist
-- ---------------------------------------------------------------------------
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{}', true);
SELECT pg_temp.check('a migration writes a system note under any name', '1 rows',
  $$SELECT create_entity_note('sysnote_ent', '1', 'migration', 'system', true, '00000000-0000-0000-0000-0000000000c1')$$);
INSERT INTO results (name, expected, actual)
SELECT 'only the accepted writes left a note',
  'admin note/note, deferred invoker trigger/system, definer action/system, definer trigger/system, direct note/note, '
    || 'edited note/note, inserted note/note, invoker trigger/system, migration/system, old system note/system',
  string_agg(content || '/' || note_type, ', ' ORDER BY content COLLATE "C")
FROM metadata.entity_notes WHERE entity_type = 'sysnote_ent';

\o
SELECT CASE WHEN actual = expected THEN '  PASS ' || name
            ELSE '  FAIL ' || name || ' (expected ' || expected || ', got ' || coalesce(actual, 'nothing') || ')' END
FROM results ORDER BY n;
\o /dev/null
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM pg_temp.results) = 32, 'a check did not run';
  ASSERT NOT EXISTS (SELECT 1 FROM pg_temp.results WHERE actual IS DISTINCT FROM expected), 'checks failed';
END $$;
ROLLBACK;
SQL
then FAIL=1; fi

echo "2. API"
if [ "${SKIP_API:-0}" = "1" ]; then
  echo "  (skipped: SKIP_API=1)"
else
  check() { # name expected actual
    if [ "$2" = "$3" ]; then echo "  PASS $1"; else echo "  FAIL $1 (expected '$2', got '$3')"; FAIL=1; fi
  }
  q() { psql "$DATABASE_URL" -Atq -v ON_ERROR_STOP=1 -c "$1"; }
  token() {
    curl -s -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
      -d grant_type=password -d client_id="$KEYCLOAK_CLIENT" -d username="$1" -d password="$1" |
      python3 -c "import sys,json;print(json.load(sys.stdin)['access_token'])"
  }
  BODY_FILE=$(mktemp)
  RECORD="system-notes-test"
  cleanup() { q "DELETE FROM metadata.entity_notes WHERE entity_type = 'reservation_requests' AND entity_id = '$RECORD'"; }
  trap 'cleanup; rm -f "$BODY_FILE"' EXIT
  # call <token> <method> <path> <json> -> "<http status> <error code, row count or value>"
  call() {
    local code
    code=$(curl -s -o "$BODY_FILE" -w "%{http_code}" -X "$2" "$POSTGREST_URL/$3" -H "Authorization: Bearer $1" \
      -H "Content-Type: application/json" -H "Prefer: return=representation" -d "$4")
    echo "$code $(python3 -c "import sys,json
b=json.load(open(sys.argv[1]))
print(b['code'] if isinstance(b,dict) else '%d rows' % len(b) if isinstance(b,list) else type(b).__name__)" "$BODY_FILE")"
  }
  note() { echo "{\"p_entity_type\":\"reservation_requests\",\"p_entity_id\":\"$RECORD\",\"p_content\":\"$1\",\"p_note_type\":\"$2\"}"; }
  count() { q "SELECT count(*) FROM metadata.entity_notes WHERE entity_type = 'reservation_requests' AND entity_id = '$RECORD'"; }

  cleanup
  USER_TOKEN=$(token testuser); EDITOR_TOKEN=$(token testeditor); ADMIN_TOKEN=$(token testadmin)
  for t in "$USER_TOKEN" "$EDITOR_TOKEN" "$ADMIN_TOKEN"; do
    curl -s -o /dev/null -X POST "$POSTGREST_URL/rpc/refresh_current_user" -H "Authorization: Bearer $t"
  done

  # PostgREST answers 42501 with 401, because Keycloak tokens carry no role claim (issue #211)
  for who in USER EDITOR ADMIN; do
    t="${who}_TOKEN"
    check "$who: a system note is refused" "401 42501" "$(call "${!t}" POST rpc/create_entity_note "$(note forged system)")"
  done
  check "the refused calls left no note" "0" "$(count)"
  check "the trigger helper is not exposed" "404 PGRST202" "$(call "$EDITOR_TOKEN" POST rpc/create_trigger_system_note '{}')"
  check "an editor writes a note" "200 int" "$(call "$EDITOR_TOKEN" POST rpc/create_entity_note "$(note mine note)")"
  ID=$(cat "$BODY_FILE")
  check "its author edits the text" "200 1 rows" "$(call "$EDITOR_TOKEN" PATCH "entity_notes?id=eq.$ID" '{"content":"edited"}')"
  check "its author cannot change the type" "401 42501" "$(call "$EDITOR_TOKEN" PATCH "entity_notes?id=eq.$ID" '{"note_type":"system"}')"
  SYSTEM_ID=$(q "SELECT create_entity_note('reservation_requests', '$RECORD', 'from a migration', 'system', true, author_id)
                 FROM metadata.entity_notes WHERE id = $ID")
  check "the author of a system note cannot edit it" "200 0 rows" "$(call "$EDITOR_TOKEN" PATCH "entity_notes?id=eq.$SYSTEM_ID" '{"content":"forged"}')"
  check "the author of a system note cannot delete it" "200 0 rows" "$(call "$EDITOR_TOKEN" DELETE "entity_notes?id=eq.$SYSTEM_ID" '')"
  check "an admin deletes a system note" "200 1 rows" "$(call "$ADMIN_TOKEN" DELETE "entity_notes?id=eq.$SYSTEM_ID" '')"
  check "its author deletes a note" "200 1 rows" "$(call "$EDITOR_TOKEN" DELETE "entity_notes?id=eq.$ID" '')"
fi

if [ "$FAIL" = "0" ]; then echo "PASS: system notes"; else echo "FAIL: system notes"; exit 1; fi
