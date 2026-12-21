#!/bin/bash
# =============================================================================
# Per-caller role cache versions through Keycloak and PostgREST (v0.101.1)
# =============================================================================
# A grant change on a role touches that role's updated_at, and the roles row of
# schema_cache_versions hashes the caller's roles with their versions. Revokes
# leave no row behind, which the entities row (v0.101.0 and earlier) missed.
#
# Covers, against the pothole stack (Keycloak realm roles: testuser = user;
# testeditor = user, editor; testmanager = user, manager; testadmin = user, admin):
#   1. testadmin revokes delete on Issue from editor through /rpc/set_role_permission.
#      The roles row moves for testeditor and for testadmin impersonating editor,
#      and for no one else (testuser, testmanager, anonymous, testadmin). The
#      entities row moves for no one.
#   2. schema_entities turns delete off for testeditor and keeps it for testadmin;
#      DELETE /Issue as testeditor removes nothing.
#   3. The re-grant moves the same roles rows again, turns delete back on, and
#      DELETE /Issue as testeditor removes the row.
#
# Editor's create on Issue is also granted through user, so a revoke of it would
# not change what testeditor may do; delete is granted to editor and admin only.
# A trap restores the grant, so the script runs repeatedly on one stack.
#
# Usage:
#   ./tests/functional/v0-101-1-permission-cache-fullstack-test.sh
#
# Environment overrides (defaults match the pothole docker-compose stack):
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDB     psql access for setup and assertions
#
# Prerequisites: pothole example running, test users testuser, testeditor,
# testmanager and testadmin.
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'
PASS=0; FAIL=0

POSTGREST_URL="${POSTGREST_URL:-http://localhost:3000}"
KEYCLOAK_URL="${KEYCLOAK_URL:-http://localhost:8082}"
KEYCLOAK_REALM="${KEYCLOAK_REALM:-civic-os-dev}"
KEYCLOAK_CLIENT="${KEYCLOAK_CLIENT:-civic-os-dev-client}"
PGHOST="${PGHOST:-localhost}"; PGPORT="${PGPORT:-15432}"; PGUSER="${PGUSER:-postgres}"
PGPASSWORD="${PGPASSWORD:-securepassword123}"; PGDB="${PGDB:-civic_os_db}"
export PGPASSWORD

section() { echo ""; echo -e "${BOLD}$1${NC}"; }
check() { # name expected actual
  if [ "$2" = "$3" ]; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1));
  else echo -e "  ${RED}FAIL${NC} $1 (expected '$2', got '$3')"; FAIL=$((FAIL + 1)); fi
}
q() { psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -Atq -v ON_ERROR_STOP=1 -c "$1"; }
token() {
  curl -s -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
    -d grant_type=password -d client_id="$KEYCLOAK_CLIENT" -d username="$1" -d password="$1" |
    python3 -c "import sys,json;print(json.load(sys.stdin)['access_token'])"
}
sub_of() {
  echo "$1" | cut -d. -f2 | python3 -c "import sys,base64,json;s=sys.stdin.read().strip();s+='='*(-len(s)%4);print(json.loads(base64.urlsafe_b64decode(s))['sub'])"
}
BODY_FILE=$(mktemp)

# api <token or ""> <impersonated roles or ""> <curl args...> -> response body in $BODY_FILE, prints http status
api() {
  local auth=()  # expanded as ${auth[@]+...}: bash 3.2 (macOS) treats an empty array as unset under set -u
  [ -n "$1" ] && auth=(-H "Authorization: Bearer $1")
  [ -n "$2" ] && auth+=(-H "X-Impersonate-Roles: $2")
  shift 2
  curl -s -o "$BODY_FILE" -w "%{http_code}" ${auth[@]+"${auth[@]}"} "$@"
}
# version <token> <impersonated> <cache_name> -> the caller's version of that row
version() {
  api "$1" "$2" "$POSTGREST_URL/schema_cache_versions?cache_name=eq.$3" >/dev/null
  python3 -c "import sys,json;r=json.load(open(sys.argv[1]));print(r[0]['version'] if r else 'missing')" "$BODY_FILE"
}
# can_delete <token> <impersonated> -> the caller's schema_entities delete flag for Issue
can_delete() {
  api "$1" "$2" "$POSTGREST_URL/schema_entities?table_name=eq.Issue&select=delete" >/dev/null
  python3 -c "import sys,json;r=json.load(open(sys.argv[1]));print(r[0]['delete'] if r else 'missing')" "$BODY_FILE"
}
# set_delete <true|false> -> http status and success flag of set_role_permission
set_delete() {
  local code
  code=$(api "$ADMIN_TOKEN" "" -X POST "$POSTGREST_URL/rpc/set_role_permission" \
    -H "Content-Type: application/json" \
    -d "{\"p_role_id\": $EDITOR_ROLE, \"p_table_name\": \"Issue\", \"p_permission\": \"delete\", \"p_enabled\": $1}")
  echo "$code $(python3 -c "import sys,json;print(json.load(open(sys.argv[1])).get('success'))" "$BODY_FILE")"
}
# delete_issue <id> -> number of rows testeditor's DELETE removed
delete_issue() {
  api "$EDITOR_TOKEN" "" -X DELETE "$POSTGREST_URL/Issue?id=eq.$1" -H "Prefer: return=representation" >/dev/null
  python3 -c "import sys,json;r=json.load(open(sys.argv[1]));print(len(r) if isinstance(r,list) else r)" "$BODY_FILE"
}

PREFIX="v0-101-1-permission-cache-fullstack-"
EDITOR_ROLE=$(q "select id from metadata.roles where role_key = 'editor'")
DELETE_PERM=$(q "select id from metadata.permissions where table_name = 'Issue' and permission = 'delete'")
restore() {
  q "insert into metadata.permission_roles (permission_id, role_id) values ($DELETE_PERM, $EDITOR_ROLE)
       on conflict do nothing" >/dev/null
  q "delete from \"Issue\" where display_name like '${PREFIX}%'" >/dev/null
  rm -f "$BODY_FILE"
}
trap restore EXIT
restore; BODY_FILE=$(mktemp)

USER_TOKEN=$(token testuser); EDITOR_TOKEN=$(token testeditor)
MANAGER_TOKEN=$(token testmanager); ADMIN_TOKEN=$(token testadmin)
for t in "$USER_TOKEN" "$EDITOR_TOKEN" "$MANAGER_TOKEN" "$ADMIN_TOKEN"; do
  curl -s -o /dev/null -X POST "$POSTGREST_URL/rpc/refresh_current_user" \
    -H "Authorization: Bearer $t" -H "Content-Type: application/json" -d '{}'
done
EDITOR_ID=$(sub_of "$EDITOR_TOKEN")

# Callers: label|token|impersonated roles|holds editor
CALLERS=(
  "testuser|$USER_TOKEN||no"
  "testeditor|$EDITOR_TOKEN||yes"
  "testmanager|$MANAGER_TOKEN||no"
  "anonymous|||no"
  "testadmin|$ADMIN_TOKEN||no"
  "testadmin as editor|$ADMIN_TOKEN|editor|yes"
)
snapshot() { # <cache_name> -> one version per caller, in CALLERS order
  local c label tok imp holds out=()
  for c in "${CALLERS[@]}"; do
    IFS='|' read -r label tok imp holds <<<"$c"
    out+=("$(version "$tok" "$imp" "$1")")
  done
  echo "${out[@]}"
}
compare() { # <before> <after> <cache_name> <expect holders to move: yes|no>
  local before=($1) after=($2) i=0 c label tok imp holds expected
  for c in "${CALLERS[@]}"; do
    IFS='|' read -r label tok imp holds <<<"$c"
    expected=same
    [ "$4" = yes ] && [ "$holds" = yes ] && expected=moved
    if [ "${before[$i]}" = "${after[$i]}" ]; then got=same; else got=moved; fi
    check "$3 row for $label: $expected" "$expected" "$got"
    i=$((i + 1))
  done
}

ROLES_0=$(snapshot roles); ENTITIES_0=$(snapshot entities)
check "every caller reads a roles row" "0" "$(echo "$ROLES_0" | tr ' ' '\n' | grep -c missing)"
ISSUE_1=$(q "insert into \"Issue\" (display_name, created_user) values ('${PREFIX}1', '$EDITOR_ID') returning id")

# -----------------------------------------------------------------------------
section "1. A revoke moves the roles row for holders only"
check "testeditor may delete before the revoke" "True" "$(can_delete "$EDITOR_TOKEN" "")"
check "set_role_permission revokes delete on Issue from editor" "200 True" "$(set_delete false)"
ROLES_1=$(snapshot roles); ENTITIES_1=$(snapshot entities)
compare "$ROLES_0" "$ROLES_1" roles yes
compare "$ENTITIES_0" "$ENTITIES_1" entities no

# -----------------------------------------------------------------------------
section "2. The revoked permission is gone from flags and from the API"
check "schema_entities: testeditor may not delete Issue" "False" "$(can_delete "$EDITOR_TOKEN" "")"
check "schema_entities: testadmin as editor may not delete Issue" "False" "$(can_delete "$ADMIN_TOKEN" editor)"
check "schema_entities: testadmin may still delete Issue" "True" "$(can_delete "$ADMIN_TOKEN" "")"
check "DELETE /Issue as testeditor removes nothing" "0" "$(delete_issue "$ISSUE_1")"
check "the Issue row is still there" "1" "$(q "select count(*) from \"Issue\" where id = $ISSUE_1")"

# -----------------------------------------------------------------------------
section "3. The re-grant moves the roles row again and restores the permission"
check "set_role_permission grants delete on Issue to editor" "200 True" "$(set_delete true)"
ROLES_2=$(snapshot roles); ENTITIES_2=$(snapshot entities)
compare "$ROLES_1" "$ROLES_2" roles yes
compare "$ENTITIES_1" "$ENTITIES_2" entities no
check "schema_entities: testeditor may delete Issue again" "True" "$(can_delete "$EDITOR_TOKEN" "")"
check "DELETE /Issue as testeditor removes the row" "1" "$(delete_issue "$ISSUE_1")"

echo ""
echo -e "${BOLD}Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC}"
[ "$FAIL" -eq 0 ]
