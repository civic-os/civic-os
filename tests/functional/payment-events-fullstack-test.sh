#!/bin/bash
# =============================================================================
# Payment events and failed refunds through PostgREST (v0.93.0)
# =============================================================================
# The payment_transactions view gains last_refund_failed (every caller who sees
# the payment), last_refund_error (payment_refunds:read) and entity_event_error
# (payment_transactions:read); payment_event_failures lists handler errors to
# admins only; a refund that fails emails the staff member who initiated it.
# community-center registers no payment event handler.
#
# Covers, against the community-center stack:
#   1. testadmin reads the new columns on a payment whose last refund failed,
#      and filters payments by last_refund_failed=is.true.
#   2. The payer (testuser) sees only their own payments, with
#      last_refund_failed but without the refund error or handler error.
#   3. payment_event_failures returns no rows to testmanager, answers testadmin,
#      and refuses anonymous callers.
#   4. The payment_refund_failed notification goes to the initiator only.
#   5. Without a registered handler, no failure rows are written.
#   6. dismiss_payment_event_failure refuses testmanager; testadmin dismisses a
#      failure, which clears entity_event_error and keeps the row with who
#      resolved it; a second dismissal is refused (400).
#
# Usage:
#   ./tests/functional/payment-events-fullstack-test.sh
#
# Environment overrides (defaults match the community-center docker-compose stack):
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDB     psql access for setup and assertions
#
# Prerequisites: community-center example running, test users testuser,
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
BODY_FILE=$(mktemp); trap 'rm -f "$BODY_FILE"' EXIT
# get <token or ""> <path?query> <python expression over rows> -> "<http status> <expression>"
get() {
  local auth=()  # expanded as ${auth[@]+...}: bash 3.2 (macOS) treats an empty array as unset under set -u
  [ -n "$1" ] && auth=(-H "Authorization: Bearer $1")
  local code
  code=$(curl -s -o "$BODY_FILE" -w "%{http_code}" "$POSTGREST_URL/$2" ${auth[@]+"${auth[@]}"})
  if [ "$code" = "200" ]; then
    echo "$code $(python3 -c "import sys,json
rows=json.load(open(sys.argv[1]))
print(eval(sys.argv[2]))" "$BODY_FILE" "$3")"
  else
    echo "$code"
  fi
}

# post <token> <rpc> <json body> -> http status
post() {
  curl -s -o "$BODY_FILE" -w "%{http_code}" -X POST "$POSTGREST_URL/rpc/$2" \
    -H "Authorization: Bearer $1" -H "Content-Type: application/json" -d "$3"
}

PREFIX="payment-events-fullstack-"
cleanup() {
  q "delete from metadata.river_job where kind = 'send_notification' and args->>'notification_id' in
       (select id::text from metadata.notifications where template_name = 'payment_refund_failed'
          and entity_data->'payment'->>'description' like '${PREFIX}%')" >/dev/null
  q "delete from metadata.notifications where template_name = 'payment_refund_failed'
       and entity_data->'payment'->>'description' like '${PREFIX}%'" >/dev/null
  q "delete from payments.refunds where transaction_id in
       (select id from payments.transactions where description like '${PREFIX}%')" >/dev/null
  q "delete from payments.transactions where description like '${PREFIX}%'" >/dev/null
}
cleanup

USER_TOKEN=$(token testuser); MANAGER_TOKEN=$(token testmanager); ADMIN_TOKEN=$(token testadmin)
for t in "$USER_TOKEN" "$MANAGER_TOKEN" "$ADMIN_TOKEN"; do
  curl -s -o /dev/null -X POST "$POSTGREST_URL/rpc/refresh_current_user" \
    -H "Authorization: Bearer $t" -H "Content-Type: application/json" -d '{}'
done
USER_ID=$(sub_of "$USER_TOKEN"); MANAGER_ID=$(sub_of "$MANAGER_TOKEN"); ADMIN_ID=$(sub_of "$ADMIN_TOKEN")

# testuser's payment, refunded by testadmin and failed; testmanager's payment, never refunded.
# Rows are inserted already succeeded, which fires no create-intent job; refunds are written
# directly, which queues no refund job.
PAY=$(q "insert into payments.transactions (user_id, amount, status, description, entity_type, entity_id)
         values ('$USER_ID', 40, 'succeeded', '${PREFIX}payer', 'reservation_requests', '0') returning id")
OTHER=$(q "insert into payments.transactions (user_id, amount, status, description, entity_type, entity_id)
           values ('$MANAGER_ID', 15, 'succeeded', '${PREFIX}other', 'reservation_requests', '0') returning id")
REFUND=$(q "insert into payments.refunds (transaction_id, amount, reason, initiated_by, status)
            values ('$PAY', 40, 'payment events fullstack check', '$ADMIN_ID', 'pending') returning id")
q "update payments.refunds set status = 'failed', error_message = 'charge_disputed' where id = '$REFUND'" >/dev/null

# -----------------------------------------------------------------------------
section "1. Admins read and filter the failed refund columns"
check "testadmin reads last_refund_failed, last_refund_error and entity_event_error" \
  "200 True|charge_disputed|None" \
  "$(get "$ADMIN_TOKEN" "payment_transactions?id=eq.$PAY&select=last_refund_failed,last_refund_error,entity_event_error" \
     "'|'.join(str(r[k]) for r in rows for k in ('last_refund_failed','last_refund_error','entity_event_error'))")"
check "last_refund_failed=is.true keeps the failed payment and drops the other" \
  "200 $PAY" \
  "$(get "$ADMIN_TOKEN" "payment_transactions?id=in.($PAY,$OTHER)&last_refund_failed=is.true&select=id" \
     "','.join(r['id'] for r in rows)")"
check "a payment never refunded is not marked failed" \
  "200 False|None" \
  "$(get "$ADMIN_TOKEN" "payment_transactions?id=eq.$OTHER&select=last_refund_failed,last_refund_error" \
     "'|'.join(str(r[k]) for r in rows for k in ('last_refund_failed','last_refund_error'))")"

# -----------------------------------------------------------------------------
section "2. The payer sees the flag, not the errors"
check "testuser sees only their own payment of the two" \
  "200 $PAY" \
  "$(get "$USER_TOKEN" "payment_transactions?id=in.($PAY,$OTHER)&select=id" "','.join(r['id'] for r in rows)")"
check "testuser sees last_refund_failed but no refund or handler error" \
  "200 True|None|None" \
  "$(get "$USER_TOKEN" "payment_transactions?id=eq.$PAY&select=last_refund_failed,last_refund_error,entity_event_error" \
     "'|'.join(str(r[k]) for r in rows for k in ('last_refund_failed','last_refund_error','entity_event_error'))")"

# -----------------------------------------------------------------------------
section "3. payment_event_failures is for admins"
check "testmanager reads no rows" "200 0" "$(get "$MANAGER_TOKEN" "payment_event_failures?select=id" "len(rows)")"
check "testadmin is answered" "200 True" "$(get "$ADMIN_TOKEN" "payment_event_failures?select=id,event,handler,error_message&limit=1" "isinstance(rows, list)")"
check "anonymous callers are refused" "401" "$(get "" "payment_event_failures?select=id" "len(rows)")"

# -----------------------------------------------------------------------------
section "4. The failed refund emails its initiator only"
check "one payment_refund_failed notification to testadmin, by email" "1|{email}" \
  "$(q "select count(*) || '|' || min(channels::text) from metadata.notifications
        where template_name = 'payment_refund_failed' and entity_id = '$REFUND' and user_id = '$ADMIN_ID'")"
check "none to the payer" "0" \
  "$(q "select count(*) from metadata.notifications where template_name = 'payment_refund_failed' and entity_id = '$REFUND' and user_id <> '$ADMIN_ID'")"

# -----------------------------------------------------------------------------
section "5. No handler, no failure rows"
check "reservation_requests names no payment event handler" "" \
  "$(q "select coalesce(payment_event_rpc::text, '') from metadata.entities where table_name = 'reservation_requests'")"
check "no failure rows for either payment before section 6 adds one" "0" \
  "$(q "select count(*) from payments.entity_event_failures where transaction_id in ('$PAY', '$OTHER')")"

# -----------------------------------------------------------------------------
section "6. Only an admin dismisses a handler error, and the history stays"
# A failure row as dispatch records it (the payment's handler error); the cleanup's cascade removes it.
FAILURE=$(q "insert into payments.entity_event_failures (event, transaction_id, entity_type, entity_id, handler, error_message)
             values ('payment_succeeded', '$OTHER', 'reservation_requests', '0', 'fullstack_handler', 'fullstack refused') returning id")
code=$(post "$MANAGER_TOKEN" dismiss_payment_event_failure "{\"p_failure_id\": $FAILURE}")
check "testmanager is refused" "refused" "$( [ "$code" = 401 ] || [ "$code" = 403 ] && echo refused || echo "$code")"
check "testadmin reads entity_event_error while it is unresolved" "200 fullstack refused" \
  "$(get "$ADMIN_TOKEN" "payment_transactions?id=eq.$OTHER&select=entity_event_error" "rows[0]['entity_event_error']")"
code=$(post "$ADMIN_TOKEN" dismiss_payment_event_failure "{\"p_failure_id\": $FAILURE}")
check "testadmin dismisses it" "ok" "$( [ "$code" = 200 ] || [ "$code" = 204 ] && echo ok || echo "$code")"
check "the history records the dismissal and who made it" "200 dismissed|True|True" \
  "$(get "$ADMIN_TOKEN" "payment_event_failures?id=eq.$FAILURE&select=resolution,resolved_by,resolved_at" \
     "'|'.join([rows[0]['resolution'], str(rows[0]['resolved_by'] == '$ADMIN_ID'), str(rows[0]['resolved_at'] is not None)])")"
check "entity_event_error clears" "200 None" \
  "$(get "$ADMIN_TOKEN" "payment_transactions?id=eq.$OTHER&select=entity_event_error" "rows[0]['entity_event_error']")"
check "dismissing it again is refused" "400" "$(post "$ADMIN_TOKEN" dismiss_payment_event_failure "{\"p_failure_id\": $FAILURE}")"

cleanup

echo ""
echo -e "${BOLD}Results: ${GREEN}$PASS passed${NC}, ${RED}$FAIL failed${NC}"
[ "$FAIL" -eq 0 ]
