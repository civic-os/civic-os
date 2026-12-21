#!/bin/bash
# =============================================================================
# Functional Test: Neighborhood Hub funder summary and the report interface check
# =============================================================================
# Verifies init script 51_neh_funder_summary.sql against the live report it
# reads, through the report element of compare_interface() (core v0.102.0):
#
#   - The declaration pack:neh_funder_summary stored at install still matches
#     report tool_borrowers: no error rows, and assert_interface() passes
#   - Each way the report can change under the pack is caught, by code: an
#     unknown key, a re-registration onto another VIEW, owner rights, an
#     unknown measure or axis, a renamed registry column, a changed column
#     type (a widened one passes with a notice), and DROP VIEW is refused
#   - Over PostgREST: the check runs for signed-in callers and not for
#     anonymous ones, and the reader VIEW counts with each caller's rights
#
# Every change to the report runs as postgres inside a transaction that rolls
# back. The one committed fixture, a served reservation of testmanager's, is
# marked and removed at the start of a run and again on exit; testmanager's
# borrower row, created by the user sync, stays (as in neh-access-hardening).
# Run it against the neighborhood-hub stack only. CI runs it in the full-stack
# workflow's compare job for neighborhood-hub, on the stack compare kept.
#
# Usage:
#   ./tests/functional/neh-report-interface-test.sh
#
# Environment overrides (defaults match the local docker-compose stack):
#   POSTGREST_URL    http://localhost:3000
#   KEYCLOAK_URL     http://localhost:8082
#   KEYCLOAK_REALM   civic-os-dev
#   KEYCLOAK_CLIENT  civic-os-dev-client
#   DB_HOST          localhost
#   DB_PORT          15432
#   DB_NAME          civic_os_db
#   DB_USER          postgres
#   DB_PASS          securepassword123
#
# Prerequisites: curl, jq, psql.
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
BOLD='\033[1m'

PASS=0
FAIL=0

POSTGREST_URL="${POSTGREST_URL:-http://localhost:3000}"
KEYCLOAK_URL="${KEYCLOAK_URL:-http://localhost:8082}"
KEYCLOAK_REALM="${KEYCLOAK_REALM:-civic-os-dev}"
KEYCLOAK_CLIENT="${KEYCLOAK_CLIENT:-civic-os-dev-client}"
DB_HOST="${DB_HOST:-localhost}"
DB_PORT="${DB_PORT:-15432}"
DB_NAME="${DB_NAME:-civic_os_db}"
DB_USER="${DB_USER:-postgres}"
export PGPASSWORD="${DB_PASS:-securepassword123}"

MARKER="neh-report-interface-fixture"
PACK="pack:neh_funder_summary"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_50="$SCRIPT_DIR/../../examples/neighborhood-hub/init-scripts/50_neh_lending_report.sql"
# The declaration the pack stored when it installed; every case edits a copy.
DECL="(SELECT interface FROM metadata.modules WHERE module_key = '$PACK')"

HTTP_STATUS=""
HTTP_BODY=""

# =============================================================================
# Helpers
# =============================================================================

pass() {
  echo -e "  ${GREEN}PASS${NC} $1"
  PASS=$((PASS + 1))
}

fail() {
  echo -e "  ${RED}FAIL${NC} $1"
  if [ -n "${2:-}" ]; then
    echo -e "       ${2}"
  fi
  FAIL=$((FAIL + 1))
}

section() {
  echo ""
  echo -e "${BOLD}━━━ $1 ━━━${NC}"
}

assert_eq() {
  if [ "$2" = "$3" ]; then
    pass "$1"
  else
    fail "$1" "expected '$2', got '$3'"
  fi
}

die() {
  echo -e "${RED}$1${NC}" >&2
  exit 2
}

sql() {
  psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -X -q -t -A -v ON_ERROR_STOP=1 -c "$1"
}

# The error rows of compare_interface() after a change, rolled back.
# Each row reads difference:column:expected, sorted, joined by commas.
# Usage: errors_after <setup-sql> <declaration-expression>
errors_after() {
  local out
  out=$(sql "
    BEGIN;
    SET LOCAL request.jwt.claims = '{}';
    $1;
    SELECT 'R:' || coalesce(string_agg(difference || ':' || coalesce(column_name, '') || ':' || coalesce(expected, ''),
                               ',' ORDER BY difference, column_name, expected), '')
    FROM public.compare_interface($2) WHERE severity = 'error';
    ROLLBACK;" 2>&1)
  case "$out" in
    *R:*) echo "${out#*R:}" ;;
    *) echo "$out" ;;
  esac
}

# Usage: api <method> <path> <token-or-empty> [json-body]
# Sets HTTP_STATUS and HTTP_BODY.
api() {
  local method="$1" path="$2" token="$3" body="${4:-}" raw
  local -a args=(-s -m 20 -X "$method" "$POSTGREST_URL/$path" -H "Content-Type: application/json" -w $'\n%{http_code}')
  if [ -n "$token" ]; then
    args+=(-H "Authorization: Bearer $token")
  fi
  if [ -n "$body" ]; then
    args+=(-d "$body")
  fi
  raw=$(curl "${args[@]}" 2>/dev/null) || true
  HTTP_STATUS="${raw##*$'\n'}"
  HTTP_BODY="${raw%$'\n'*}"
  if [ -z "$HTTP_STATUS" ]; then
    HTTP_STATUS="000"
  fi
}

get_token() {
  curl -s -m 15 -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
    -d "client_id=$KEYCLOAK_CLIENT" -d "grant_type=password" \
    -d "username=$1" -d "password=$1" 2>/dev/null | jq -r '.access_token // empty'
}

cleanup_rows() {
  sql "
    DELETE FROM tool_reservation_tool_items WHERE tool_reservation_tools_id IN (
      SELECT t.id FROM tool_reservation_tools t JOIN tool_reservations r ON r.id = t.tool_reservation_id
      WHERE r.notes = '$MARKER');
    DELETE FROM tool_reservation_tools WHERE tool_reservation_id IN (SELECT id FROM tool_reservations WHERE notes = '$MARKER');
    DELETE FROM tool_reservations WHERE notes = '$MARKER';" >/dev/null 2>&1
}

# =============================================================================
# Preflight
# =============================================================================

section "Preflight"

for cmd in curl jq psql; do
  command -v "$cmd" >/dev/null || die "$cmd is required"
done
[ "$(sql "SELECT to_regclass('public.report_lending_fiscal_summary') IS NOT NULL;")" = "t" ] \
  || die "report_lending_fiscal_summary not found on $DB_HOST:$DB_PORT: this test needs the neighborhood-hub stack with script 51"
[ "$(sql "SELECT $DECL IS NOT NULL;")" = "t" ] \
  || die "$PACK is not registered with its declaration"
[ -f "$SCRIPT_50" ] || die "script 50 not found at $SCRIPT_50"

cleanup_rows
trap cleanup_rows EXIT
pass "database is a neighborhood-hub instance with $PACK installed"

# =============================================================================
# The stored declaration matches the live report
# =============================================================================

section "The installed pack still matches report tool_borrowers"

assert_eq "the stored declaration names report tool_borrowers" "report:tool_borrowers" \
  "$(sql "SELECT e ->> 'element' || ':' || (e ->> 'key') FROM jsonb_array_elements($DECL -> 'elements') e WHERE e ->> 'element' = 'report';")"
assert_eq "compare_interface() returns no row for it" "" "$(errors_after "SELECT 1" "$DECL")"
out=$(sql "SET request.jwt.claims = '{}'; SELECT public.assert_interface($DECL);" 2>&1)
case "$out" in
  *ERROR*) fail "assert_interface() passes" "${out:0:200}" ;;
  *) pass "assert_interface() passes" ;;
esac

# =============================================================================
# Changes to the report under the pack, each rolled back
# =============================================================================

section "Each change to the report is caught"

assert_eq "an unregistered key is missing_report" "missing_report::registered" \
  "$(errors_after "SELECT 1" "jsonb_set($DECL, '{elements,0,key}', '\"tool_borrowerz\"')")"

# Script 50's own registration, re-run with the VIEW changed: register_report_view()
# replaces a key's registration, so this is how a later install could move it.
REGISTRATION=$(sed -n '/register_report_view(\$j\$/,/^}\$j\$::jsonb/p' "$SCRIPT_50" | sed -e '1s/.*\$j\${/{/' -e '$s/}\$j\$::jsonb.*/}/')
[ -n "$REGISTRATION" ] || die "could not read report tool_borrowers' registration from $SCRIPT_50"
assert_eq "re-registering the key onto another VIEW is report_mismatch" \
  "report_mismatch::view report_tool_borrowers" \
  "$(errors_after "
    CREATE VIEW public.report_tool_borrowers_copy WITH (security_invoker = true) AS SELECT * FROM public.report_tool_borrowers;
    SELECT public.register_report_view(jsonb_set(\$j\$$REGISTRATION\$j\$::jsonb, '{view_name}', '\"report_tool_borrowers_copy\"'))" "$DECL")"

assert_eq "owner rights on the VIEW are runs_as_mismatch" "runs_as_mismatch::invoker" \
  "$(errors_after "ALTER VIEW public.report_tool_borrowers SET (security_invoker = false)" "$DECL")"

assert_eq "an unknown measure and axis are missing_measure and missing_axis" \
  "missing_axis::program,missing_measure::loans" \
  "$(errors_after "SELECT 1" "jsonb_set(jsonb_set($DECL,
      '{elements,0,measures}', ($DECL -> 'elements' -> 0 -> 'measures') || '[\"loans\"]'),
      '{elements,0,axes}', ($DECL -> 'elements' -> 0 -> 'axes') || '[\"program\"]')")"

assert_eq "a registry column the VIEW renamed is report_mismatch" \
  "missing_column:borrowers_suppressed:boolean,report_mismatch:borrowers_suppressed:measure borrowers" \
  "$(errors_after "ALTER VIEW public.report_tool_borrowers RENAME COLUMN borrowers_suppressed TO hidden" "$DECL")"

TYPED="jsonb_set($DECL, '{elements,0,columns,3,type}', '\"%s\"')"
assert_eq "a changed column type is type_mismatch" "type_mismatch:borrowers:text" \
  "$(errors_after "SELECT 1" "$(printf "$TYPED" text)")"
assert_eq "a column the pack reads narrower than the report is widened, not an error" "" \
  "$(errors_after "SELECT 1" "$(printf "$TYPED" integer)")"
out=$(sql "SET request.jwt.claims = '{}'; SELECT public.assert_interface($(printf "$TYPED" integer));" 2>&1)
case "$out" in
  *"tool_borrowers.borrowers: type bigint, declared integer (widened, accepted) (required by report_lending_fiscal_summary)"*)
    pass "assert_interface() passes a widened column with a notice naming the reader" ;;
  *) fail "assert_interface() passes a widened column with a notice naming the reader" "${out:0:240}" ;;
esac

out=$(sql "SET request.jwt.claims = '{}'; SELECT public.assert_interface($(printf "$TYPED" text));" 2>&1)
case "$out" in
  *"interface check failed for neh_funder_summary@1.0.0: 1 difference"*"tool_borrowers.borrowers: type bigint, required text (required by report_lending_fiscal_summary)"*)
    pass "assert_interface() stops an install on a changed type and names the reader" ;;
  *) fail "assert_interface() stops an install on a changed type and names the reader" "${out:0:240}" ;;
esac

out=$(sql "BEGIN; DROP VIEW public.report_tool_borrowers; ROLLBACK;" 2>&1)
case "$out" in
  *"other objects depend on it"*) pass "DROP VIEW report_tool_borrowers is refused while the reader depends on it" ;;
  *) fail "DROP VIEW report_tool_borrowers is refused while the reader depends on it" "${out:0:200}" ;;
esac

assert_eq "nothing above outlived its transaction" "" "$(errors_after "SELECT 1" "$DECL")"

# =============================================================================
# Over PostgREST
# =============================================================================

section "Over PostgREST, by role"

T_USER=$(get_token testuser)
T_MANAGER=$(get_token testmanager)
T_ADMIN=$(get_token testadmin)
for pair in "testuser:$T_USER" "testmanager:$T_MANAGER" "testadmin:$T_ADMIN"; do
  [ -n "${pair#*:}" ] || die "no token for ${pair%%:*}"
done

BODY=$(sql "SELECT jsonb_build_object('p_declared', $DECL);")
for pair in "testadmin:$T_ADMIN" "testuser:$T_USER"; do
  api POST rpc/compare_interface "${pair#*:}" "$BODY"
  assert_eq "${pair%%:*} runs the check and it returns no row" "200 []" "$HTTP_STATUS $(echo "$HTTP_BODY" | jq -c .)"
done
api POST rpc/compare_interface "" "$BODY"
case "$HTTP_STATUS" in
  401|403) pass "anonymous callers cannot run the check ($HTTP_STATUS)" ;;
  *) fail "anonymous callers cannot run the check" "$HTTP_STATUS ${HTTP_BODY:0:160}" ;;
esac

# One served reservation of testmanager's this fiscal year. The reader VIEW and
# the report under it are security_invoker, so an admin counts it and a
# borrower who does not own it does not.
api POST rpc/refresh_current_user "$T_MANAGER" '{}'
UID_B=$(echo "$T_MANAGER" | cut -d. -f2 | tr '_-' '/+' | awk '{l=length($0)%4; if(l==2)$0=$0"=="; if(l==3)$0=$0"="; print}' | base64 -d 2>/dev/null | jq -r .sub)
BORROWER_B=$(sql "SELECT id FROM borrowers WHERE user_id = '$UID_B';")
[ -n "$BORROWER_B" ] || die "the user sync did not create a borrower for testmanager"
sql "
  WITH r AS (
    INSERT INTO tool_reservations (borrower_id, created_by, notes, timeslot, guided_form_status_id, workflow_status_id)
    VALUES ($BORROWER_B, '$UID_B', '$MARKER',
      tstzrange(now() - interval '2 hours', now() - interval '1 hour'),
      (SELECT id FROM metadata.statuses WHERE entity_type = 'guided_form' AND status_key = 'submitted'),
      (SELECT id FROM metadata.statuses WHERE entity_type = 'tool_reservations' AND status_key = 'completed'))
    RETURNING id),
  t AS (INSERT INTO tool_reservation_tools (tool_reservation_id) SELECT id FROM r RETURNING id)
  INSERT INTO tool_reservation_tool_items (tool_reservation_tools_id, tool_type_id)
  SELECT t.id, (SELECT min(id) FROM tool_types) FROM t;" >/dev/null

FY=$(sql "SELECT max(bucket_start) FROM public.report_lending_fiscal_summary;")
read_fy() {
  api GET "report_lending_fiscal_summary?bucket_start=eq.$FY&select=reservations" "$1"
  echo "$HTTP_STATUS $(echo "$HTTP_BODY" | jq -c '[.[].reservations]' 2>/dev/null)"
}
ADMIN_BEFORE=$(sql "SELECT reservations FROM public.report_lending_fiscal_summary WHERE bucket_start = '$FY';")
assert_eq "testadmin reads this fiscal year's reservations, the fixture included" "200 [$ADMIN_BEFORE]" "$(read_fy "$T_ADMIN")"
[ "$ADMIN_BEFORE" -ge 1 ] && pass "the fixture counts as served ($ADMIN_BEFORE this fiscal year)" \
  || fail "the fixture counts as served" "postgres reads $ADMIN_BEFORE"
assert_eq "testmanager, its borrower, counts it" "200 [1]" "$(read_fy "$T_MANAGER")"
assert_eq "testuser, another borrower, does not" "200 [0]" "$(read_fy "$T_USER")"

# =============================================================================
# Summary
# =============================================================================

echo ""
echo -e "${BOLD}Passed: $PASS, Failed: $FAIL${NC}"
if [ "$FAIL" -gt 0 ]; then
  exit 1
fi
