#!/bin/bash
# =============================================================================
# Recurring Series: Expansion Targets and the Sweep (v0.89.0)
# =============================================================================
# Since v0.89.0 the consolidated worker expands a bounded series (COUNT or UNTIL)
# to its end, at most RECURRING_SERIES_MAX_DAYS ahead, and an open-ended one to
# RECURRING_SERIES_HORIZON_DAYS ahead; every RECURRING_SWEEP_INTERVAL its
# RecurringSweepCron queues an expansion for any active series missing dates
# between today and that target (whatever expanded_until says: a job that failed
# for good leaves rows missing below it).
# `consolidated-worker recurring-sweep [--dry-run]` runs one sweep.
#
# Covers (each against a live worker):
#   1. D1: a 40-week series is complete after its creation job, and
#      expanded_until is its last date (it used to stop at creation + 90 days).
#   2. D7: --dry-run lists a stalled series' missing future dates and changes
#      nothing; D5: paused-for-drift, ended and exhausted series are not listed.
#   3. D6: with the worker stopped, two sweeps queue one job (the second finds
#      it waiting); D4: once it runs, the missing future dates are back, but a
#      deleted past occurrence and a cancelled future one stay absent; a third
#      sweep queues nothing.
#   4. A sweep while a series' creation job (inserted by SQL, so without River's
#      unique key) is still waiting reports it already queued and adds no job.
#      D3: an open-ended series is filled to the horizon, and a sweep with a
#      longer horizon adds only the dates after its previous last.
#
# Usage:
#   ./tests/functional/recurring-sweep-test.sh
#
# Environment overrides (defaults match the community-center docker-compose stack):
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDB     psql access for setup and assertions
#   COMPOSE_DIR    examples/community-center (the worker runs the sweep subcommand)
#   WORKER_SERVICE consolidated-worker
#
# Prerequisites: community-center example running with the consolidated worker,
# test users testuser, testmanager and testadmin. The test stops and restarts the worker.
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'
PASS=0; FAIL=0

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
POSTGREST_URL="${POSTGREST_URL:-http://localhost:3000}"
KEYCLOAK_URL="${KEYCLOAK_URL:-http://localhost:8082}"
KEYCLOAK_REALM="${KEYCLOAK_REALM:-civic-os-dev}"
KEYCLOAK_CLIENT="${KEYCLOAK_CLIENT:-civic-os-dev-client}"
PGHOST="${PGHOST:-localhost}"; PGPORT="${PGPORT:-15432}"; PGUSER="${PGUSER:-postgres}"
PGPASSWORD="${PGPASSWORD:-securepassword123}"; PGDB="${PGDB:-civic_os_db}"
COMPOSE_DIR="${COMPOSE_DIR:-$SCRIPT_DIR/../../examples/community-center}"
WORKER_SERVICE="${WORKER_SERVICE:-consolidated-worker}"
TZ_NAME="America/Detroit"
export PGPASSWORD

section() { echo ""; echo -e "${BOLD}$1${NC}"; }
check() { # name expected actual
  if [ "$2" = "$3" ]; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1));
  else echo -e "  ${RED}FAIL${NC} $1 (expected '$2', got '$3')"; FAIL=$((FAIL + 1)); fi
}
q() { psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDB" -Atq -c "$1"; }
compose() { (cd "$COMPOSE_DIR" && docker compose "$@"); }
token() {
  curl -s -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
    -d grant_type=password -d client_id="$KEYCLOAK_CLIENT" -d username="$1" -d password="$1" |
    python3 -c "import sys,json;print(json.load(sys.stdin)['access_token'])"
}
BODY_FILE=$(mktemp); SWEEP_OUT=$(mktemp); trap 'rm -f "$BODY_FILE" "$SWEEP_OUT"; compose start "$WORKER_SERVICE" >/dev/null 2>&1' EXIT
rpc() { # token fn json -> "<http status> <body>"
  curl -s -o "$BODY_FILE" -w "%{http_code}" -X POST "$POSTGREST_URL/rpc/$2" \
    -H "Authorization: Bearer $1" -H "Content-Type: application/json" -d "$3"
  echo " $(cat "$BODY_FILE")"
}
jobs_for() { q "select count(*) from metadata.river_job where kind='expand_recurring_series' and args->>'series_id'='$1'"; }
wait_done() { # series id: no expansion job for it is left unfinished
  for _ in $(seq 1 90); do
    [ "$(jobs_for "$1")" -gt 0 ] && [ "$(q "select count(*) from metadata.river_job where kind='expand_recurring_series' and args->>'series_id'='$1' and state not in ('completed','discarded','cancelled')")" = "0" ] && return 0
    sleep 1
  done
  return 1
}
# Run the sweep subcommand with the worker's own image and environment (the
# worker may be stopped); extra arguments are `-e VAR=value` pairs then flags.
sweep() { compose run --rm --no-deps "$@" > "$SWEEP_OUT" 2>&1; }
sweep_lines() { grep -E '^series [0-9]+:' "$SWEEP_OUT"; }

cleanup() {
  q "select delete_series_group(id) from metadata.time_slot_series_groups where display_name like 'sweep-test-%'" >/dev/null
  q "delete from reservation_requests where purpose like 'sweep-test-%'" >/dev/null
}
cleanup

USER_TOKEN=$(token testuser); MANAGER_TOKEN=$(token testmanager); ADMIN_TOKEN=$(token testadmin)
for t in "$USER_TOKEN" "$MANAGER_TOKEN" "$ADMIN_TOKEN"; do rpc "$t" refresh_current_user '{}' >/dev/null; done
PENDING=$(q "select id from metadata.statuses where entity_type='reservation_request' and status_key='pending'")
USER_ID=$(echo "$USER_TOKEN" | cut -d. -f2 | python3 -c "import sys,base64,json;s=sys.stdin.read().strip();s+='='*(-len(s)%4);print(json.loads(base64.urlsafe_b64decode(s))['sub'])")
TODAY=$(q "select (now() at time zone '$TZ_NAME')::date")
HORIZON=$(compose exec -T "$WORKER_SERVICE" sh -c 'echo ${RECURRING_SERIES_HORIZON_DAYS:-180}' 2>/dev/null | tr -d '\r')
HORIZON=${HORIZON:-180}

create_series() { # name resource rrule dtstart -> series id (testmanager, Detroit)
  rpc "$MANAGER_TOKEN" create_recurring_series "{\"p_group_name\":\"$1\",\"p_group_description\":null,\"p_group_color\":null,
    \"p_entity_table\":\"reservation_requests\",\"p_entity_template\":{\"resource_id\":$2,\"purpose\":\"$1\",\"attendee_count\":4,
    \"requested_by\":\"$USER_ID\",\"status_id\":$PENDING},\"p_rrule\":\"$3\",\"p_dtstart\":\"$4\",\"p_duration\":\"00:30:00\",
    \"p_timezone\":\"$TZ_NAME\",\"p_time_slot_property\":\"time_slot\",\"p_expand_now\":true,\"p_skip_conflicts\":false}" |
    sed 's/^[0-9]* //' | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('series_id',''))
except Exception: print('')"
}
dates() { q "select coalesce(string_agg(occurrence_date::text, ',' order by occurrence_date), '') from metadata.time_slot_instances where series_id=$1 ${2:-}"; }
count() { q "select count(*) from metadata.time_slot_instances where series_id=$1 ${2:-}"; }
# Remove occurrences as if they had never been expanded (instance row and record)
unexpand() { # series id, SQL condition on i
  q "with gone as (delete from metadata.time_slot_instances i where i.series_id=$1 and $2 returning entity_id)
     delete from reservation_requests where id in (select entity_id from gone)" >/dev/null
}

# -----------------------------------------------------------------------------
section "1. A bounded series is expanded to its end at creation (D1)"
# Wednesdays 05:15 Detroit, from the Wednesday three weeks ago, 40 weeks by UNTIL
START=$(q "select d - 21 from (select '$TODAY'::date + ((3 - extract(dow from '$TODAY'::date)::int + 7) % 7) as d) w")
LAST=$(q "select '$START'::date + 39 * 7")
A=$(create_series "sweep-test-bounded" 2 "FREQ=WEEKLY;BYDAY=WE;UNTIL=$(echo "$LAST" | tr -d -)T235959" "${START}T05:15:00")
check "testmanager creates a 40-week series" "yes" "$([ -n "$A" ] && echo yes || echo no)"
wait_done "$A"; check "  its creation job finished" "0" "$?"
check "  all 40 occurrences exist" "40" "$(count "$A")"
check "  none was skipped as a conflict" "0" "$(count "$A" "and is_exception")"
check "  expanded_until is the last date" "$LAST" "$(q "select expanded_until from metadata.time_slot_series where id=$A")"

# -----------------------------------------------------------------------------
section "2. Dry run (D7) and the series it leaves out (D5)"
PAST=$(q "select '$START'::date + 7")         # a past occurrence, deleted by hand
CANCELLED=$(q "select '$START'::date + 70")   # a future one, cancelled
STALL=$(q "select '$START'::date + 29 * 7")   # where a stalled expansion stopped
unexpand "$A" "i.occurrence_date = '$PAST'"
CANCEL_ID=$(q "select entity_id from metadata.time_slot_instances where series_id=$A and occurrence_date='$CANCELLED'")
R=$(rpc "$ADMIN_TOKEN" cancel_series_occurrence "{\"p_entity_table\":\"reservation_requests\",\"p_entity_id\":$CANCEL_ID,\"p_reason\":\"sweep test\"}")
check "testadmin cancels a future occurrence (delete is admin-only here)" "200" "${R%% *}"
# As when expand_series_instances raised expanded_until and its job then failed:
# the rows stop at STALL, expanded_until still says LAST
unexpand "$A" "i.occurrence_date > '$STALL'"
check "  expanded_until still says the last date" "$LAST" "$(q "select expanded_until from metadata.time_slot_series where id=$A")"
check "the stalled series keeps 29 rows (one cancelled)" "29" "$(count "$A")"
MISSING_A=$(q "select string_agg(d::date::text, ' ' order by d) from generate_series('$STALL'::date + 7, '$LAST'::date, interval '7 days') d")

# Series the sweep must not touch, each missing future dates
B=$(create_series "sweep-test-drift" 3 "FREQ=DAILY;COUNT=20" "${TODAY}T05:15:00"); wait_done "$B"
unexpand "$B" "i.occurrence_date > '$TODAY'"; q "update metadata.time_slot_series set status='needs_attention' where id=$B" >/dev/null
C=$(create_series "sweep-test-ended" 4 "FREQ=DAILY;COUNT=20" "${TODAY}T05:15:00"); wait_done "$C"
unexpand "$C" "i.occurrence_date > '$TODAY'"; q "update metadata.time_slot_series set effective_until='$TODAY'::date - 1 where id=$C" >/dev/null
D=$(create_series "sweep-test-exhausted" 3 "FREQ=DAILY;COUNT=5" "$(q "select '$TODAY'::date - 10")T06:15:00"); wait_done "$D"
check "the three other series exist" "yes" "$([ -n "$B" ] && [ -n "$C" ] && [ -n "$D" ] && echo yes || echo no)"

JOBS_BEFORE=$(q "select count(*) from metadata.river_job")
INST_BEFORE=$(q "select count(*) from metadata.time_slot_instances")
sweep "$WORKER_SERVICE" ./consolidated-worker recurring-sweep --dry-run
check "the dry run succeeds" "0" "$?"
check "  it lists the stalled series' 10 missing dates" \
  "series $A: would queue 10 date(s) $(echo "$MISSING_A" | cut -d' ' -f1)..$LAST: $MISSING_A" "$(sweep_lines | grep "^series $A:")"
for s in "$B" "$C" "$D"; do
  check "  it leaves out series $s" "" "$(sweep_lines | grep "^series $s:")"
done
check "  it queues no job" "$JOBS_BEFORE" "$(q "select count(*) from metadata.river_job")"
check "  it creates no occurrence" "$INST_BEFORE" "$(q "select count(*) from metadata.time_slot_instances")"

# -----------------------------------------------------------------------------
section "3. The sweep fills the gap once, never the past or the cancelled (D6, D4)"
compose stop "$WORKER_SERVICE" >/dev/null 2>&1
A_JOBS=$(jobs_for "$A")
sweep "$WORKER_SERVICE" ./consolidated-worker recurring-sweep
check "the first sweep queues the stalled series" "series $A: queued 10 date(s)" "$(sweep_lines | grep "^series $A:" | cut -d: -f1-2 | sed 's/ [0-9-]*\.\.[0-9-]*$//')"
sweep "$WORKER_SERVICE" ./consolidated-worker recurring-sweep
check "a second sweep finds it already queued" "series $A: already queued 10 date(s)" "$(sweep_lines | grep "^series $A:" | cut -d: -f1-2 | sed 's/ [0-9-]*\.\.[0-9-]*$//')"
check "  one job row for the two sweeps" "$((A_JOBS + 1))" "$(jobs_for "$A")"
check "  it starts today, below expanded_until" "$TODAY" \
  "$(q "select (args->>'from')::timestamptz at time zone 'UTC' from metadata.river_job where kind='expand_recurring_series' and args->>'series_id'='$A' order by id desc limit 1" | cut -c1-10)"
compose start "$WORKER_SERVICE" >/dev/null 2>&1
wait_done "$A"; check "the worker runs it" "0" "$?"
check "  the missing future dates are back" "$(echo "$MISSING_A" | tr ' ' ',')" "$(dates "$A" "and occurrence_date > '$STALL'")"
check "  the deleted past date stays empty" "0" "$(count "$A" "and occurrence_date = '$PAST'")"
check "  the cancelled date stays cancelled, without a record" "cancelled|" \
  "$(q "select exception_type || '|' || coalesce(entity_id::text, '') from metadata.time_slot_instances where series_id=$A and occurrence_date='$CANCELLED'")"
check "  the series has 39 rows again" "39" "$(count "$A")"
check "  expanded_until is the last date" "$LAST" "$(q "select expanded_until from metadata.time_slot_series where id=$A")"
check "  the drift series got nothing" "1" "$(count "$B")"
check "  the ended series got nothing" "1" "$(count "$C")"
sweep "$WORKER_SERVICE" ./consolidated-worker recurring-sweep
check "a third sweep queues nothing for it" "" "$(sweep_lines | grep "^series $A:")"

# -----------------------------------------------------------------------------
section "4. An open-ended series keeps a rolling horizon (D3)"
# Created while the worker is stopped: its creation job, which the SQL function
# inserts without River's unique key, is still waiting when the sweep runs.
compose stop "$WORKER_SERVICE" >/dev/null 2>&1
E=$(create_series "sweep-test-open" 4 "FREQ=DAILY" "${TODAY}T05:45:00")
E_JOBS=$(jobs_for "$E")
sweep "$WORKER_SERVICE" ./consolidated-worker recurring-sweep
check "a sweep during its waiting creation job reports it already queued" "yes" \
  "$(sweep_lines | grep -q "^series $E: already queued " && echo yes || echo no)"
check "  and adds no job" "$E_JOBS" "$(jobs_for "$E")"
compose start "$WORKER_SERVICE" >/dev/null 2>&1
wait_done "$E"; check "its creation job finished" "0" "$?"
check "  it is filled to today + $HORIZON days" "$(q "select '$TODAY'::date + $HORIZON")" "$(q "select max(occurrence_date) from metadata.time_slot_instances where series_id=$E")"
check "  with one row a day" "$((HORIZON + 1))" "$(count "$E")"
PREV_LAST=$(q "select max(occurrence_date) from metadata.time_slot_instances where series_id=$E")
PREV_IDS=$(q "select string_agg(entity_id::text, ',' order by entity_id) from metadata.time_slot_instances where series_id=$E")
sweep -e RECURRING_SERIES_HORIZON_DAYS=$((HORIZON + 20)) "$WORKER_SERVICE" ./consolidated-worker recurring-sweep
check "a sweep with a 20-day longer horizon queues it" "yes" "$(sweep_lines | grep -q "^series $E: queued 20 date(s)" && echo yes || echo no)"
wait_done "$E"; check "  the worker runs it" "0" "$?"
check "  20 more days, all after the previous last" "20" "$(count "$E" "and occurrence_date > '$PREV_LAST'")"
check "  the earlier occurrences are untouched" "$PREV_IDS" \
  "$(q "select string_agg(entity_id::text, ',' order by entity_id) from metadata.time_slot_instances where series_id=$E and occurrence_date <= '$PREV_LAST'")"

cleanup

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
