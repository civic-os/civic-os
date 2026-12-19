#!/bin/bash
# =============================================================================
# Functional Test: v0-94-0 dimension fill exemptions (issue #228)
# =============================================================================
# Covers metadata.dimension_fill_exemptions, set_dimension_fill_exempt(), the exemption check in
# register_dimension() and schema_dimensions.fill_exempt_columns:
#   1. (rolled back)
#      - An exemption made before registration holds: register_dimension() installs no fill trigger on the
#        column, re-registration does not bring it back, and an insert leaves it NULL while the other
#        referencing columns of the same table are filled.
#      - Clearing it restores the trigger at once; exempting a registered dimension's column drops it at once;
#        both touch the registry row's updated_at; both are idempotent.
#      - Refusals: a NOT NULL column (22023), a missing column, a column that is not an FK to the registered
#        dimension, the dimension table's own parent column, a malformed key (22023); clearing an exemption on
#        that parent column installs no fill.
#      - A column made NOT NULL after its exemption keeps the fill on re-registration.
#      - A trigger of the same name that is not the dimension fill is left alone.
#      - Scope: the deployment role exempts columns in any schema; over the API a non-admin JWT is refused
#        (42501), an admin JWT is limited to public (42501 otherwise); web_anon cannot execute the setter and
#        reads fill_exempt_columns.
#   2. (committed, cleaned up) Over PostgREST with a Keycloak admin token: the setter, then an insert that
#      leaves the exempt column empty while another column is filled, and fill_exempt_columns.
#
# Usage:
#   ./tests/functional/v0-94-0-dimension-fill-exemptions-test.sh
#
# Environment overrides (the psql user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   SKIP_API=1     skip section 2 (no PostgREST or Keycloak running)
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"
POSTGREST_URL="${POSTGREST_URL:-http://localhost:3000}"
KEYCLOAK_URL="${KEYCLOAK_URL:-http://localhost:8082}"
KEYCLOAK_REALM="${KEYCLOAK_REALM:-civic-os-dev}"
KEYCLOAK_CLIENT="${KEYCLOAK_CLIENT:-civic-os-dev-client}"

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'
PASS=0; FAIL=0
pass() { echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1)); }
fail() { echo -e "  ${RED}FAIL${NC} $1"; FAIL=$((FAIL + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
check_contains() { case "$3" in *"$2"*) pass "$1";; *) fail "$1 (expected to contain '$2', got '$3')";; esac; }
q() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -Atq -c "$1"; }

# -----------------------------------------------------------------------------
echo -e "${BOLD}1. Exemptions, triggers, refusals and scope (rolled back)${NC}"
# -----------------------------------------------------------------------------
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<'SQL'
BEGIN;

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;
CREATE FUNCTION pg_temp.triggers(p_table regclass) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(tgname, ',' ORDER BY tgname), '') FROM pg_trigger WHERE tgrelid = p_table AND NOT tgisinternal
$$;
CREATE FUNCTION pg_temp.exempt(p_key text) RETURNS text LANGUAGE sql AS $$
  SELECT array_to_string(fill_exempt_columns, ',') FROM public.schema_dimensions WHERE dimension_key = p_key
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text), pg_temp.triggers(regclass), pg_temp.exempt(text) TO PUBLIC;

-- sites: 1 Site A, 2 Site B
CREATE TABLE public.fe_sites (id BIGSERIAL PRIMARY KEY, display_name TEXT NOT NULL, is_active BOOLEAN NOT NULL DEFAULT TRUE);
INSERT INTO public.fe_sites (id, display_name) VALUES (1, 'Site A'), (2, 'Site B');
-- a task: the site it belongs to (filled), the site it is assigned to (or nobody), a required site
CREATE TABLE public.fe_tasks (
  id BIGSERIAL PRIMARY KEY,
  site_id BIGINT REFERENCES public.fe_sites(id),
  assigned_site_id BIGINT REFERENCES public.fe_sites(id),
  req_site_id BIGINT NOT NULL REFERENCES public.fe_sites(id),
  note TEXT
);
CREATE INDEX ON public.fe_tasks(site_id);
CREATE INDEX ON public.fe_tasks(assigned_site_id);
CREATE INDEX ON public.fe_tasks(req_site_id);
CREATE TABLE public.fe_notes (id BIGSERIAL PRIMARY KEY, site_id BIGINT REFERENCES public.fe_sites(id));
CREATE INDEX ON public.fe_notes(site_id);
CREATE FUNCTION public.fe_noop() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$;
CREATE SCHEMA fe_x;
CREATE TABLE fe_x.links (id BIGSERIAL PRIMARY KEY, site_id BIGINT REFERENCES public.fe_sites(id));
CREATE INDEX ON fe_x.links(site_id);
GRANT USAGE ON SCHEMA fe_x TO authenticated;

-- ---------------------------------------------------------------------------
-- As the deployment role
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '{}', true);
DO $$
DECLARE
  v_row public.fe_tasks%ROWTYPE;
  v_stamp timestamptz;
BEGIN
  -- an exemption before registration is stored and honored by the registration
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'assigned_site_id');
  ASSERT (SELECT count(*) FROM metadata.dimension_fill_exemptions WHERE dimension_key = 'fe_site') = 1,
    'an exemption may precede registration';
  PERFORM public.register_dimension('fe_site', 'Site', 'public', 'fe_sites', p_default_value_id := 1);
  ASSERT pg_temp.triggers('public.fe_tasks') = 'dimension_default_req_site_id,dimension_default_site_id',
    'registration skips the exempt column: ' || pg_temp.triggers('public.fe_tasks');
  ASSERT pg_temp.triggers('fe_x.links') = 'dimension_default_site_id', 'and fills the other referencing tables';
  ASSERT pg_temp.exempt('fe_site') = 'public.fe_tasks.assigned_site_id', 'schema_dimensions lists the exemption';

  INSERT INTO public.fe_tasks (note) VALUES ('no sites') RETURNING * INTO v_row;
  ASSERT v_row.site_id = 1 AND v_row.req_site_id = 1, 'the other columns of the table are filled';
  ASSERT v_row.assigned_site_id IS NULL, 'the exempt column stays empty';

  -- re-registration keeps the exemption
  PERFORM public.register_dimension('fe_site', 'Site', 'public', 'fe_sites');
  ASSERT pg_temp.triggers('public.fe_tasks') = 'dimension_default_req_site_id,dimension_default_site_id',
    're-registration does not bring the fill back';

  -- clearing it restores the fill at once and moves updated_at
  UPDATE metadata.dimensions SET updated_at = '2000-01-01' WHERE dimension_key = 'fe_site';
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'assigned_site_id', false);
  ASSERT pg_temp.triggers('public.fe_tasks') = 'dimension_default_assigned_site_id,dimension_default_req_site_id,dimension_default_site_id',
    'clearing the exemption restores the trigger';
  ASSERT pg_temp.exempt('fe_site') = '', 'fill_exempt_columns is empty, not NULL';
  ASSERT (SELECT updated_at > '2000-01-01' FROM metadata.dimensions WHERE dimension_key = 'fe_site'), 'clearing moves updated_at';
  INSERT INTO public.fe_tasks (note) VALUES ('filled again') RETURNING * INTO v_row;
  ASSERT v_row.assigned_site_id = 1, 'and the column is filled again';
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'assigned_site_id', false);  -- idempotent

  -- exempting a registered dimension's column drops its trigger at once
  UPDATE metadata.dimensions SET updated_at = '2000-01-01' WHERE dimension_key = 'fe_site';
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'assigned_site_id');
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'assigned_site_id');  -- idempotent
  ASSERT pg_temp.triggers('public.fe_tasks') = 'dimension_default_req_site_id,dimension_default_site_id',
    'exempting drops the trigger at once';
  ASSERT (SELECT updated_at > '2000-01-01' FROM metadata.dimensions WHERE dimension_key = 'fe_site'), 'exempting moves updated_at';
  ASSERT (SELECT count(*) FROM metadata.dimension_fill_exemptions WHERE dimension_key = 'fe_site') = 1, 'one row per column';

  -- other schemas, as the deployment role
  PERFORM public.set_dimension_fill_exempt('fe_site', 'fe_x', 'links', 'site_id');
  ASSERT pg_temp.triggers('fe_x.links') = '', 'the deployment role exempts columns in other schemas';
  ASSERT pg_temp.exempt('fe_site') = 'fe_x.links.site_id,public.fe_tasks.assigned_site_id', 'sorted schema.table.column';
  PERFORM public.set_dimension_fill_exempt('fe_site', 'fe_x', 'links', 'site_id', false);
  ASSERT pg_temp.triggers('fe_x.links') = 'dimension_default_site_id', 'and clears them';

  -- refusals
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'req_site_id')$q$, '22023'),
    'a NOT NULL column cannot be exempted (22023)';
  ASSERT pg_temp.triggers('public.fe_tasks') LIKE '%dimension_default_req_site_id%', 'and keeps its fill';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'nope')$q$, '22023'),
    'a missing column (22023)';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'note')$q$, '22023'),
    'a column that is not an FK to the dimension (22023)';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('Fe-Site', 'public', 'fe_tasks', 'site_id')$q$, '22023'),
    'a malformed key (22023)';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'public', NULL, 'site_id')$q$, '22023'),
    'a NULL table (22023)';

  -- the dimension table's own parent column is never filled: it cannot be exempted, and clearing adds no fill
  ALTER TABLE public.fe_sites ADD COLUMN parent_id BIGINT REFERENCES public.fe_sites(id);
  CREATE INDEX ON public.fe_sites(parent_id);
  PERFORM public.register_dimension('fe_site', 'Site', 'public', 'fe_sites', p_parent_column := 'parent_id');
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'public', 'fe_sites', 'parent_id')$q$, '22023'),
    'the parent column of the dimension table cannot be exempted (22023)';
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_sites', 'parent_id', false);
  ASSERT pg_temp.triggers('public.fe_sites') NOT LIKE '%dimension_default%', 'clearing it installs no fill on the parent column';
  INSERT INTO public.fe_sites (id, display_name) VALUES (3, 'Site C');
  ASSERT (SELECT parent_id IS NULL FROM public.fe_sites WHERE id = 3), 'a new root stays a root';

  -- a column made NOT NULL after its exemption keeps the fill on re-registration
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'site_id');
  ASSERT pg_temp.triggers('public.fe_tasks') = 'dimension_default_req_site_id', 'site_id exempt too';
  UPDATE public.fe_tasks SET site_id = 2 WHERE site_id IS NULL;
  ALTER TABLE public.fe_tasks ALTER COLUMN site_id SET NOT NULL;
  PERFORM public.register_dimension('fe_site', 'Site', 'public', 'fe_sites');
  ASSERT pg_temp.triggers('public.fe_tasks') = 'dimension_default_req_site_id,dimension_default_site_id',
    'an exempt column now NOT NULL keeps the fill';
  ALTER TABLE public.fe_tasks ALTER COLUMN site_id DROP NOT NULL;
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'site_id', false);

  -- a trigger of the same name that is not the dimension fill is left alone
  DROP TRIGGER dimension_default_site_id ON public.fe_notes;
  CREATE TRIGGER dimension_default_site_id BEFORE INSERT ON public.fe_notes FOR EACH ROW EXECUTE FUNCTION public.fe_noop();
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_notes', 'site_id');
  ASSERT pg_temp.triggers('public.fe_notes') = 'dimension_default_site_id', 'an integrator trigger of that name stays';
  ASSERT (SELECT tgfoid = 'public.fe_noop()'::regprocedure FROM pg_trigger
          WHERE tgrelid = 'public.fe_notes'::regclass AND tgname = 'dimension_default_site_id'), 'untouched';
  PERFORM public.register_dimension('fe_site', 'Site', 'public', 'fe_sites');
  ASSERT (SELECT tgfoid = 'public.fe_noop()'::regprocedure FROM pg_trigger
          WHERE tgrelid = 'public.fe_notes'::regclass AND tgname = 'dimension_default_site_id'), 'also by re-registration';
END $$;

-- ---------------------------------------------------------------------------
-- Over the API (authenticator)
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000094c1","role":"authenticated","roles":["manager"]}', true);
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'site_id')$q$, '42501'),
    'a non-admin JWT cannot exempt (42501)';
  ASSERT pg_temp.exempt('fe_site') = 'public.fe_notes.site_id,public.fe_tasks.assigned_site_id', 'authenticated reads fill_exempt_columns';
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000094c2","role":"authenticated","roles":["admin"]}', true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'fe_x', 'links', 'site_id')$q$, '42501'),
    'an admin JWT cannot exempt a column outside public (42501)';
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'assigned_site_id', false);
  ASSERT pg_temp.triggers('public.fe_tasks') LIKE 'dimension_default_assigned_site_id,%', 'an admin JWT clears a public exemption';
  PERFORM public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'assigned_site_id');
  ASSERT pg_temp.triggers('public.fe_tasks') NOT LIKE '%assigned_site_id%', 'and sets one';
END $$;
RESET ROLE;
RESET SESSION AUTHORIZATION;

SELECT set_config('request.jwt.claims', '{}', true);
SET LOCAL ROLE web_anon;
DO $$
BEGIN
  ASSERT pg_temp.exempt('fe_site') LIKE '%public.fe_tasks.assigned_site_id%', 'web_anon reads fill_exempt_columns';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.set_dimension_fill_exempt('fe_site', 'public', 'fe_tasks', 'site_id')$q$, '42501'),
    'web_anon cannot execute the setter';
END $$;
RESET ROLE;

ROLLBACK;
SQL
then
  pass "exempt before and after registration, re-registration, clear, refusals, NOT NULL, foreign triggers, API scope"
else
  fail "exemption checks (see the assertion above)"
fi

# -----------------------------------------------------------------------------
echo -e "${BOLD}2. Over PostgREST${NC}"
# -----------------------------------------------------------------------------
if [ "${SKIP_API:-0}" = "1" ]; then
  echo "  (skipped: SKIP_API=1)"
else
  cleanup_api() {
    q "DROP TABLE IF EXISTS public.fe_api_tasks; DROP TABLE IF EXISTS public.fe_api_sites;
       DELETE FROM metadata.dimension_fill_exemptions WHERE dimension_key = 'fe_api_site';
       DELETE FROM metadata.dimensions WHERE dimension_key = 'fe_api_site'; NOTIFY pgrst, 'reload schema';" >/dev/null
  }
  cleanup_api
  trap cleanup_api EXIT
  q "CREATE TABLE public.fe_api_sites (id BIGSERIAL PRIMARY KEY, display_name TEXT NOT NULL, is_active BOOLEAN NOT NULL DEFAULT TRUE);
     CREATE TABLE public.fe_api_tasks (id BIGSERIAL PRIMARY KEY, site_id BIGINT REFERENCES public.fe_api_sites(id),
       assigned_site_id BIGINT REFERENCES public.fe_api_sites(id), note TEXT);
     CREATE INDEX ON public.fe_api_tasks(site_id);
     CREATE INDEX ON public.fe_api_tasks(assigned_site_id);
     GRANT SELECT, INSERT, UPDATE, DELETE ON public.fe_api_sites, public.fe_api_tasks TO authenticated;
     GRANT USAGE ON SEQUENCE public.fe_api_tasks_id_seq TO authenticated;
     INSERT INTO public.fe_api_sites (id, display_name) VALUES (1, 'Site A');
     SELECT public.register_dimension('fe_api_site', 'Site', 'public', 'fe_api_sites', p_default_value_id := 1);
     NOTIFY pgrst, 'reload schema';" >/dev/null
  sleep 2
  TOKEN=$(curl -s -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
    -d grant_type=password -d client_id="$KEYCLOAK_CLIENT" -d username=testadmin -d password=testadmin |
    python3 -c "import sys,json;print(json.load(sys.stdin)['access_token'])")

  check "an admin exempts a column over the API" "204" \
    "$(curl -s -o /dev/null -w "%{http_code}" -X POST "$POSTGREST_URL/rpc/set_dimension_fill_exempt" \
        -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
        -d '{"p_dimension_key":"fe_api_site","p_table_schema":"public","p_table_name":"fe_api_tasks","p_column_name":"assigned_site_id"}')"

  CREATED=$(curl -s -X POST "$POSTGREST_URL/fe_api_tasks" -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" -H "Prefer: return=representation" -d '{"note":"from the API"}')
  check "an insert over the API fills the other column and leaves the exempt one empty" "1 None" \
    "$(echo "$CREATED" | python3 -c "import sys,json;r=json.load(sys.stdin)[0];print(r['site_id'], r['assigned_site_id'])")"

  check_contains "schema_dimensions over the API lists the exemption" '"fill_exempt_columns":["public.fe_api_tasks.assigned_site_id"]' \
    "$(curl -s "$POSTGREST_URL/schema_dimensions?dimension_key=eq.fe_api_site" -H "Authorization: Bearer $TOKEN")"
  cleanup_api
  trap - EXIT
fi

echo ""
echo -e "${BOLD}Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC}"
[ "$FAIL" -eq 0 ]
