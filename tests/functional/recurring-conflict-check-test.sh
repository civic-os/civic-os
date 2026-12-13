#!/bin/bash
# =============================================================================
# Recurring Conflict Check: community-center's check_reservation_request_conflicts() (v0.92.0)
# =============================================================================
# The create-series wizard calls the function named in
# metadata.entities.recurring_conflict_rpc with the series template and its
# occurrence ranges, and lists what it returns per date. community-center names
# check_reservation_request_conflicts() (init script 25) for reservation_requests:
# Pending or Approved requests on the template's resource, plus that resource's
# reservations no listed request accounts for.
#
# Covers:
#   1. The entity names the function, and schema_entities serves it.
#   2. Through PostgREST as testeditor: an overlapping Pending request on the
#      same resource is returned with its occurrence index, name, entity type and
#      id; a Denied one is not; another resource's request is not; an Approved
#      request is returned once and its own reservation is not repeated; a
#      reservation made without a request is returned; a date with no overlap
#      returns nothing.
#   3. A template without a resource returns nothing; anonymous callers are
#      refused.
#   4. The function runs with the caller's rights: in psql, as authenticated with
#      claims that carry no role, the caller sees only their own request
#      (select_own_requests), while every role in the example may read all.
#
# Usage:
#   ./tests/functional/recurring-conflict-check-test.sh
#
# Environment overrides (defaults match the community-center docker-compose stack):
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDB     psql access for setup and assertions
#
# Prerequisites: community-center example running, test users testuser and
# testeditor.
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
BODY_FILE=$(mktemp); trap 'rm -f "$BODY_FILE"' EXIT
# conflicts <token or ""> <template json> <occurrence ranges json> -> "<http status> <compact rows>"
# Rows print as idx|entity_type|entity_id|display_name, one per line joined by ';'.
conflicts() {
  local auth=()  # expanded as ${auth[@]+...}: bash 3.2 (macOS) treats an empty array as unset under set -u
  [ -n "$1" ] && auth=(-H "Authorization: Bearer $1")
  local code
  code=$(curl -s -o "$BODY_FILE" -w "%{http_code}" -X POST "$POSTGREST_URL/rpc/check_reservation_request_conflicts" \
    ${auth[@]+"${auth[@]}"} -H "Content-Type: application/json" \
    -d "{\"p_template\":$2,\"p_occurrences\":$3}")
  if [ "$code" = "200" ]; then
    echo "$code $(python3 -c "import sys,json
rows=json.load(open(sys.argv[1]))
print(';'.join('%s|%s|%s|%s'%(r['occurrence_index'],r['entity_type'],r['entity_id'],r['display_name']) for r in rows))" "$BODY_FILE")"
  else
    echo "$code"
    echo "    response body: $(head -c 400 "$BODY_FILE")" >&2
  fi
}

PREFIX="conflict-check-"
cleanup() {
  q "delete from reservation_requests where purpose like '${PREFIX}%'" >/dev/null
  q "delete from reservations where purpose like '${PREFIX}%'" >/dev/null
  q "delete from resources where display_name like '${PREFIX}%'" >/dev/null
}
cleanup

USER_TOKEN=$(token testuser); EDITOR_TOKEN=$(token testeditor)
for t in "$USER_TOKEN" "$EDITOR_TOKEN"; do
  curl -s -o /dev/null -X POST "$POSTGREST_URL/rpc/refresh_current_user" \
    -H "Authorization: Bearer $t" -H "Content-Type: application/json" -d '{}'
done
USER_ID=$(sub_of "$USER_TOKEN"); EDITOR_ID=$(sub_of "$EDITOR_TOKEN")
status_id() { q "select id from metadata.statuses where entity_type='reservation_request' and display_name='$1'"; }
PENDING=$(status_id Pending); APPROVED=$(status_id Approved); DENIED=$(status_id Denied)

# Two resources of our own, so seed and mock data never overlap the checked slots.
R=$(q "insert into resources (display_name) values ('${PREFIX}room-r') returning id")
S=$(q "insert into resources (display_name) values ('${PREFIX}room-s') returning id")

# Occurrence 1: 2031-03-04 10:00-11:00 UTC. Occurrence 2: 2031-03-11 10:00-11:00. Occurrence 3: 2031-03-18.
OCC='["[\"2031-03-04 10:00:00+00\",\"2031-03-04 11:00:00+00\")","[\"2031-03-11 10:00:00+00\",\"2031-03-11 11:00:00+00\")","[\"2031-03-18 10:00:00+00\",\"2031-03-18 11:00:00+00\")"]'
request() { # resource requested_by status slot purpose -> id
  q "insert into reservation_requests (resource_id, requested_by, status_id, time_slot, purpose, attendee_count)
     values ($1, '$2', $3, '$4', '${PREFIX}$5', 3) returning id" | head -1
}
# On R, overlapping occurrence 1 (half an hour in): a Pending request by the editor
P1=$(request "$R" "$EDITOR_ID" "$PENDING" '[2031-03-04 10:30:00+00,2031-03-04 12:00:00+00)' pending-r)
# On R, overlapping occurrence 1: a Denied request (left out)
request "$R" "$EDITOR_ID" "$DENIED" '[2031-03-04 09:00:00+00,2031-03-04 10:30:00+00)' denied-r >/dev/null
# On S, overlapping occurrence 1: another resource (left out)
request "$S" "$EDITOR_ID" "$PENDING" '[2031-03-04 10:00:00+00,2031-03-04 11:00:00+00)' pending-s >/dev/null
# On R, overlapping occurrence 2: an Approved request; its trigger writes the linked reservation
A1=$(request "$R" "$EDITOR_ID" "$APPROVED" '[2031-03-11 10:00:00+00,2031-03-11 11:00:00+00)' approved-r)
A1_RES=$(q "select reservation_id from reservation_requests where id=$A1")
# On R, touching occurrence 2's end only (ranges are half-open, so no overlap)
request "$R" "$EDITOR_ID" "$PENDING" '[2031-03-11 11:00:00+00,2031-03-11 12:00:00+00)' adjacent-r >/dev/null
# On R, overlapping occurrence 3: a reservation staff made without a request
D1=$(q "insert into reservations (resource_id, reserved_by, time_slot, purpose, attendee_count)
        values ($R, '$EDITOR_ID', '[2031-03-18 10:15:00+00,2031-03-18 10:45:00+00)', '${PREFIX}direct-r', 3) returning id" | head -1)
# On R, overlapping occurrence 1: testuser's own Pending request (for section 4)
U1=$(request "$R" "$USER_ID" "$PENDING" '[2031-03-04 10:45:00+00,2031-03-04 11:15:00+00)' user-own-r)

# -----------------------------------------------------------------------------
section "1. reservation_requests names the conflict check"
check "metadata.entities names check_reservation_request_conflicts" "check_reservation_request_conflicts" \
  "$(q "select recurring_conflict_rpc from metadata.entities where table_name='reservation_requests'")"
check "schema_entities serves it" "check_reservation_request_conflicts" \
  "$(curl -s "$POSTGREST_URL/schema_entities?table_name=eq.reservation_requests&select=recurring_conflict_rpc" \
      -H "Authorization: Bearer $EDITOR_TOKEN" | python3 -c "import sys,json;print(json.load(sys.stdin)[0]['recurring_conflict_rpc'])")"
check "the reservation request was approved into a reservation" "yes" "$([ -n "$A1_RES" ] && echo yes || echo no)"

# -----------------------------------------------------------------------------
section "2. testeditor sees each date's overlaps on the template's resource"
# Built outside "$( )": bash 3.2 brace-expands a quoted {..,..} argument nested in a command substitution.
TEMPLATE_R="{\"resource_id\":$R,\"purpose\":\"x\"}"
EXPECTED="1|reservation_requests|$P1|Request #$P1 - ${PREFIX}pending-r (Pending);1|reservation_requests|$U1|Request #$U1 - ${PREFIX}user-own-r (Pending);2|reservation_requests|$A1|Request #$A1 - ${PREFIX}approved-r (Approved);3|reservations|$D1|Reservation #$D1 - ${PREFIX}direct-r"
check "Pending and Approved requests and the unlinked reservation, by date; not Denied, not resource S, not the adjacent slot, not the approved request's own reservation" \
  "200 $EXPECTED" "$(conflicts "$EDITOR_TOKEN" "$TEMPLATE_R" "$OCC")"
check "resource S has only its own request" "200 1|reservation_requests|$(q "select id from reservation_requests where purpose='${PREFIX}pending-s'")|Request #$(q "select id from reservation_requests where purpose='${PREFIX}pending-s'") - ${PREFIX}pending-s (Pending)" \
  "$(conflicts "$EDITOR_TOKEN" "{\"resource_id\":$S}" "$OCC")"
check "a resource id sent as a string works the same" "200 $EXPECTED" \
  "$(conflicts "$EDITOR_TOKEN" "{\"resource_id\":\"$R\"}" "$OCC")"
check "a date with no overlap returns nothing" "200 " \
  "$(conflicts "$EDITOR_TOKEN" "{\"resource_id\":$R}" '["[\"2031-04-01 10:00:00+00\",\"2031-04-01 11:00:00+00\")"]')"

# -----------------------------------------------------------------------------
section "3. Edge callers"
check "a template without a resource returns nothing" "200 " "$(conflicts "$EDITOR_TOKEN" '{"purpose":"x"}' "$OCC")"
check "an empty occurrence list returns nothing" "200 " "$(conflicts "$EDITOR_TOKEN" "{\"resource_id\":$R}" '[]')"
ANON=$(conflicts "" "{\"resource_id\":$R}" "$OCC")
check "anonymous callers are refused" "refused" "$([ "$ANON" = "401" ] || [ "$ANON" = "403" ] && echo refused || echo "$ANON")"
check "web_anon has no EXECUTE" "f" \
  "$(q "select has_function_privilege('web_anon', 'public.check_reservation_request_conflicts(jsonb, tstzrange[])', 'EXECUTE')")"

# -----------------------------------------------------------------------------
section "4. The caller's rights decide what it sees"
as_roleless() { # sub -> idx|entity_type|entity_id rows joined by ';'
  psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -Atq -v ON_ERROR_STOP=1 <<SQL | tr '\n' ';' | sed 's/;$//'
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"$1","realm_access":{"roles":[]}}', true);
select occurrence_index || '|' || entity_type || '|' || entity_id
from public.check_reservation_request_conflicts('{"resource_id":$R}'::jsonb,
  array['[2031-03-04 10:00:00+00,2031-03-04 11:00:00+00)', '[2031-03-11 10:00:00+00,2031-03-11 11:00:00+00)']::tstzrange[])
where entity_type = 'reservation_requests';
rollback;
SQL
}
OUT=$(as_roleless "$USER_ID" | sed 's/^[^;]*;//')  # drop set_config's echo
check "a caller with no role sees only their own request" "1|reservation_requests|$U1" "$OUT"
check "  while testuser's own token (role user, which may read all) sees every request" \
  "3" "$(conflicts "$USER_TOKEN" "{\"resource_id\":$R}" "$OCC" | sed 's/^200 //' | tr ';' '\n' | grep -c '|reservation_requests|')"

cleanup

echo ""
echo -e "${BOLD}Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC}"
[ "$FAIL" -eq 0 ]
