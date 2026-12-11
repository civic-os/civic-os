#!/bin/bash
# =============================================================================
# Recurring Series: UNTIL as the End of a Local Day (v0.89.0)
# =============================================================================
# Since v0.89.0 a series end date is written as UNTIL=<D>T235959 with no Z, by
# the app's "ends on" field (core untilFromEndDate) and by
# metadata.modify_rrule_until() (splits and end-series). The worker expands in
# wall-clock time, so that UNTIL includes D. The old app wrote <D>T000000Z,
# midnight at the start of D, which dropped D; rules stored that way keep their
# meaning.
#
# Covers:
#   1. modify_rrule_until() output: COUNT and either UNTIL form give way to a
#      local UNTIL, separators stay clean, and web_anon and PUBLIC cannot run it.
#   2. A series created through PostgREST (testmanager) "ending on" Tuesday
#      2027-01-26 in Los Angeles includes that Tuesday, whose evening start is
#      already Wednesday in UTC.
#   3. The same rule with the old T000000Z UNTIL still stops the Tuesday before.
#
# Usage:
#   ./tests/functional/recurring-until-local-test.sh
#
# Environment overrides (defaults match the community-center docker-compose stack):
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDB     psql access for setup and assertions
#
# Prerequisites: community-center example running with the consolidated worker
# (expansion), test users testuser and testmanager.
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
q() { psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -Atq -c "$1"; }
token() {
  curl -s -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
    -d grant_type=password -d client_id="$KEYCLOAK_CLIENT" -d username="$1" -d password="$1" |
    python3 -c "import sys,json;print(json.load(sys.stdin)['access_token'])"
}
BODY_FILE=$(mktemp); trap 'rm -f "$BODY_FILE"' EXIT
rpc() { # token fn json -> "<http status> <body>"
  curl -s -o "$BODY_FILE" -w "%{http_code}" -X POST "$POSTGREST_URL/rpc/$2" \
    -H "Authorization: Bearer $1" -H "Content-Type: application/json" -d "$3"
  echo " $(cat "$BODY_FILE")"
}
until_of() { q "select metadata.modify_rrule_until('$1', DATE '$2')"; }
wait_done() { # series id: the expansion job finished
  for _ in $(seq 1 60); do
    [ "$(q "select state from metadata.river_job where kind='expand_recurring_series' and args->>'series_id'='$1' order by id desc limit 1")" = "completed" ] && return 0
    sleep 1
  done
  return 1
}

cleanup() {
  q "select delete_series_group(id) from metadata.time_slot_series_groups where display_name like 'until-local-%'" >/dev/null
  q "delete from reservation_requests where purpose like 'until-local-%'" >/dev/null
}
cleanup

# -----------------------------------------------------------------------------
section "1. modify_rrule_until() writes the end of the local day"
check "COUNT gives way to a local UNTIL" "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270420T235959" "$(until_of 'FREQ=WEEKLY;BYDAY=TU;COUNT=10' 2027-04-20)"
check "a UTC UNTIL is replaced" "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270420T235959" "$(until_of 'FREQ=WEEKLY;BYDAY=TU;UNTIL=20270601T000000Z' 2027-04-20)"
check "a local UNTIL is replaced" "FREQ=DAILY;UNTIL=20270420T235959" "$(until_of 'FREQ=DAILY;UNTIL=20270601T235959' 2027-04-20)"
check "a rule with no end gains one" "FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2;UNTIL=20270420T235959" "$(until_of 'FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2' 2027-04-20)"
check "an UNTIL in the middle leaves clean separators" "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270420T235959" "$(until_of 'FREQ=WEEKLY;COUNT=3;BYDAY=TU' 2027-04-20)"
check "web_anon cannot run it" "f" "$(q "select has_function_privilege('web_anon', 'metadata.modify_rrule_until(text, date)', 'EXECUTE')")"
check "PUBLIC cannot run it" "0" "$(q "select count(*) from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where p.oid = 'metadata.modify_rrule_until(text, date)'::regprocedure and a.grantee = 0 and a.privilege_type = 'EXECUTE'")"

# -----------------------------------------------------------------------------
USER_TOKEN=$(token testuser); MANAGER_TOKEN=$(token testmanager)
for t in "$USER_TOKEN" "$MANAGER_TOKEN"; do rpc "$t" refresh_current_user '{}' >/dev/null; done
PENDING=$(q "select id from metadata.statuses where entity_type='reservation_request' and status_key='pending'")
USER_ID=$(echo "$USER_TOKEN" | cut -d. -f2 | python3 -c "import sys,base64,json;s=sys.stdin.read().strip();s+='='*(-len(s)%4);print(json.loads(base64.urlsafe_b64decode(s))['sub'])")

create_series() { # name rrule dtstart -> series id (testmanager, Los Angeles, resource 3)
  rpc "$MANAGER_TOKEN" create_recurring_series "{\"p_group_name\":\"$1\",\"p_group_description\":null,\"p_group_color\":null,
    \"p_entity_table\":\"reservation_requests\",\"p_entity_template\":{\"resource_id\":3,\"purpose\":\"$1\",\"attendee_count\":4,
    \"requested_by\":\"$USER_ID\",\"status_id\":$PENDING},\"p_rrule\":\"$2\",\"p_dtstart\":\"$3\",\"p_duration\":\"01:00:00\",
    \"p_timezone\":\"America/Los_Angeles\",\"p_time_slot_property\":\"time_slot\",\"p_expand_now\":true,\"p_skip_conflicts\":false}" |
    sed 's/^[0-9]* //' | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('series_id',''))
except Exception: print('')"
}
dates() { q "select string_agg(occurrence_date::text, ',' order by occurrence_date) from metadata.time_slot_instances where series_id=$1"; }

# -----------------------------------------------------------------------------
section "2. A series ending on a Tuesday includes that Tuesday"
# What the app now sends for "ends on 2027-01-26" (untilFromEndDate)
S1=$(create_series "until-local-new" "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270126T235959" "2027-01-05T18:00:00")
check "testmanager creates the series through PostgREST" "yes" "$([ -n "$S1" ] && echo yes || echo no)"
wait_done "$S1"; check "  its expansion job completed" "0" "$?"
check "  the rule is stored as sent" "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270126T235959" "$(q "select rrule from metadata.time_slot_series where id=$S1")"
check "  the occurrences run through the end date" "2027-01-05,2027-01-12,2027-01-19,2027-01-26" "$(dates "$S1")"
check "  the last one starts Tuesday 18:00 in Los Angeles (Wednesday in UTC)" "2027-01-27 02:00:00+00" \
  "$(q "set timezone='UTC'; select lower(r.time_slot) from reservation_requests r join metadata.time_slot_instances i on i.entity_id=r.id where i.series_id=$S1 and i.occurrence_date='2027-01-26'")"

# -----------------------------------------------------------------------------
section "3. A rule stored with the old UTC-midnight UNTIL keeps its meaning"
# What the app wrote before v0.89.0 for the same end date
S2=$(create_series "until-local-old" "FREQ=WEEKLY;BYDAY=TU;UNTIL=20270126T000000Z" "2027-01-05T20:00:00")
check "the series is created" "yes" "$([ -n "$S2" ] && echo yes || echo no)"
wait_done "$S2"; check "  its expansion job completed" "0" "$?"
check "  it still stops the Tuesday before" "2027-01-05,2027-01-12,2027-01-19" "$(dates "$S2")"

cleanup

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
