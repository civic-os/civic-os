#!/bin/bash
# =============================================================================
# v0.97.0 consent evidence retention (client-intake), issue #165
#
# client-intake's run_consent_evidence_retention() deletes, with reason 'retention', the evidence
# files of consents revoked or expired more than consent_evidence_retention_days ago (default 365).
# The consent records stay. The consolidated worker removes the objects after FILE_ORPHAN_TTL
# (default 7 days), and until then clearing deleted_at undoes a wrong run.
#
#   R1  a consent revoked 400 days ago: its evidence is marked retention, the consent is unchanged,
#       the file has no URLs
#   R2  a consent expired 400 days ago: the same
#   R3  a consent revoked 100 days ago: kept
#   R4  an active consent granted three years ago: kept
#   R5  an old revoked consent with no evidence: nothing to do, no error
#   R6  a second run deletes nothing and keeps the first time
#   R7  a tick inside the grace keeps the objects; clearing deleted_at restores the file, and the
#       next run marks it again
#   R8  after the grace the objects are gone, objects_purged_at is set, and the consent still reads
#   R9  a 30-day period set through set_instance_config marks R3's evidence
#   R10 the reconcile tick never restores a retention file (its consent still holds it)
#   R11 metadata.delete_file is not an API function, and refuses NULL, 'unreferenced' and unknown keys
#   R12 an admin lists retention deletes through files?deleted_reason_key=eq.retention
#   R13 the deletion reason is translated (Accept-Language: es)
#
# Each tick runs `consolidated-worker file-reconcile` in the worker's image and environment. Run it
# against a client-intake stack whose worker does not tick by itself (FILE_RECONCILE_INTERVAL=0,
# set by tests/e2e/env/client-intake.compose-env for the nightly run); a stack that ticks every few
# minutes can purge or restore between steps. Needs jq and psql.
#
# Environment overrides:
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db (superuser)
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   S3_URL         http://localhost:9000     S3_BUCKET     civic-os-files
#   S3_ROOT_USER / S3_ROOT_PASSWORD   minioadmin (signed HEADs: objects are private)
#   COMPOSE_DIR    examples/client-intake    WORKER_SERVICE consolidated-worker
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"
POSTGREST_URL="${POSTGREST_URL:-http://localhost:3000}"
KEYCLOAK_URL="${KEYCLOAK_URL:-http://localhost:8082}"
KEYCLOAK_REALM="${KEYCLOAK_REALM:-civic-os-dev}"
KEYCLOAK_CLIENT="${KEYCLOAK_CLIENT:-civic-os-dev-client}"
S3_URL="${S3_URL:-http://localhost:9000}"
S3_BUCKET="${S3_BUCKET:-civic-os-files}"
COMPOSE_DIR="${COMPOSE_DIR:-$SCRIPT_DIR/../../examples/client-intake}"
WORKER_SERVICE="${WORKER_SERVICE:-consolidated-worker}"
WAIT="${WAIT:-60}"

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'
PASS=0; FAIL=0
pass() { echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1)); }
fail() { echo -e "  ${RED}FAIL${NC} $1"; FAIL=$((FAIL + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
q() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -Atq -c "$1"; }
# The SQLSTATE a statement raises, or 'ok'.
sqlstate() {
  local out
  out=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -Atq -c "$1" 2>&1) && { echo ok; return; }
  echo "$out" | sed -n 's/.*ERROR: *\([0-9A-Z]\{5\}\):.*/\1/p' | head -1
}
section() { echo ""; echo -e "${BOLD}$1${NC}"; }
compose() { (cd "$COMPOSE_DIR" && docker compose "$@"); }

TMP=$(mktemp -d)
cleanup() {
  [ -n "${RUN:-}" ] && {
    q "DELETE FROM public.client_consents WHERE client_id IN (SELECT id FROM public.clients WHERE last_name = '$RUN')" > /dev/null
    q "DELETE FROM public.clients WHERE last_name = '$RUN'" > /dev/null
    [ "${#CREATED_FILES[@]}" -gt 0 ] && {
      IDS=$(printf "'%s'," "${CREATED_FILES[@]}"); IDS=${IDS%,}
      q "DELETE FROM metadata.files WHERE id IN ($IDS)" > /dev/null
    }
  }
  q "UPDATE metadata.instance_config SET config_value = NULL WHERE config_key = 'consent_evidence_retention_days'" > /dev/null
  rm -rf "$TMP"
}
trap cleanup EXIT
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==' | base64 -d > "$TMP/pixel.png"

get_token() {
  curl -s -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
    -d "client_id=$KEYCLOAK_CLIENT" -d "username=$1" -d "password=$1" -d "grant_type=password" | jq -r '.access_token // empty'
}

# Upload a consent's evidence the way the Edit page does; prints the file id.
upload_evidence() { # consent id, file name
  local issued url file_id key bucket size
  size=$(wc -c < "$TMP/pixel.png" | tr -d ' ')
  issued=$(curl -s -X POST "$POSTGREST_URL/rpc/request_file_upload" -H "Authorization: Bearer $ADMIN" \
    -H "Content-Type: application/json" \
    -d "{\"p_entity_type\":\"client_consents\",\"p_entity_id\":\"$1\",\"p_file_name\":\"$2\",\"p_file_type\":\"image/png\"}")
  url=$(echo "$issued" | jq -r '.url // empty'); file_id=$(echo "$issued" | jq -r '.file_id // empty')
  key=$(echo "$issued" | jq -r '.key // empty'); bucket=$(echo "$issued" | jq -r '.bucket // empty')
  [ -z "$url" ] && return 1
  [ "$(curl -s -o /dev/null -w '%{http_code}' -X PUT "$url" -H "Content-Type: image/png" --data-binary @"$TMP/pixel.png")" = "200" ] || return 1
  curl -s -X POST "$POSTGREST_URL/rpc/create_file_record" -H "Authorization: Bearer $ADMIN" -H "Content-Type: application/json" \
    -d "{\"p_id\":\"$file_id\",\"p_entity_type\":\"client_consents\",\"p_entity_id\":\"$1\",\"p_property_name\":\"evidence_file\",\"p_file_name\":\"$2\",\"p_file_type\":\"image/png\",\"p_file_size\":$size,\"p_s3_bucket\":\"$bucket\",\"p_s3_original_key\":\"$key\",\"p_thumbnail_status\":\"pending\"}" \
    | jq -r '.id // empty'
}

# A consent for a new client of this run; prints its id. Arguments: status key, granted, expires,
# revoked (SQL date expressions; 'NULL' for none).
consent() {
  local client
  client=$(q "INSERT INTO public.clients (first_name, last_name) VALUES ('Retention', '$RUN') RETURNING id")
  q "INSERT INTO public.client_consents (client_id, status_id, method_id, granted_date, expires_date, revoked_date)
     VALUES ($client,
             (SELECT id FROM metadata.statuses WHERE entity_type = 'client_consent' AND status_key = '$1'),
             (SELECT id FROM metadata.categories WHERE entity_type = 'consent_method' AND category_key = 'written'),
             $2, $3, $4)
     RETURNING id"
}

# A consent with evidence whose thumbnails are done (a live thumbnail job holds back the purge);
# prints "<consent id> <file id>".
consent_with_evidence() {
  local c f
  c=$(consent "$@")
  f=$(upload_evidence "$c" "evidence-$c.png") || { echo "$c"; return 1; }
  CREATED_FILES+=("$f")
  q "UPDATE public.client_consents SET evidence_file = '$f' WHERE id = $c" > /dev/null
  echo "$c $f"
}

wait_for() {
  local got=""
  for _ in $(seq 1 "$WAIT"); do got=$(q "$1" 2>/dev/null); [ "$got" = "$2" ] && break; sleep 1; done
  echo "$got"
}

object_status() {
  curl -s -o /dev/null -w '%{http_code}' -I --aws-sigv4 "aws:amz:us-east-1:s3" \
    --user "${S3_ROOT_USER:-minioadmin}:${S3_ROOT_PASSWORD:-minioadmin}" "$S3_URL/$S3_BUCKET/$1"
}
objects_present() {
  local k n=0
  for k in $(q "SELECT concat_ws(' ', s3_original_key, s3_thumbnail_small_key, s3_thumbnail_medium_key, s3_thumbnail_large_key) FROM metadata.files WHERE id = '$1'"); do
    [ "$(object_status "$k")" = "200" ] && n=$((n + 1))
  done
  echo "$n"
}

reason() { q "SELECT coalesce(c.category_key, '') FROM metadata.files f LEFT JOIN metadata.categories c ON c.id = f.deleted_reason_id WHERE f.id = '$1'"; }
run_job() { q "SELECT public.run_consent_evidence_retention()"; }
tick() {
  compose run --rm --no-deps "$WORKER_SERVICE" ./consolidated-worker file-reconcile > "$TMP/tick.log" 2>&1 && return 0
  echo "  tick failed; its last output:"; tail -n 20 "$TMP/tick.log" | sed 's/^/    /'
  return 1
}

ADMIN=$(get_token testadmin)
[ -z "$ADMIN" ] && { echo "No token from $KEYCLOAK_URL"; exit 1; }
curl -s -o /dev/null -X POST "$POSTGREST_URL/rpc/refresh_current_user" -H "Authorization: Bearer $ADMIN"
RUN="retention-$(date +%s)"
CREATED_FILES=()
q "UPDATE metadata.instance_config SET config_value = NULL WHERE config_key = 'consent_evidence_retention_days'" > /dev/null

read -r C1 F1 <<< "$(consent_with_evidence revoked 'CURRENT_DATE - 500' 'CURRENT_DATE + 230' 'CURRENT_DATE - 400')"
read -r C2 F2 <<< "$(consent_with_evidence expired 'CURRENT_DATE - 800' 'CURRENT_DATE - 400' NULL)"
read -r C3 F3 <<< "$(consent_with_evidence revoked 'CURRENT_DATE - 200' 'CURRENT_DATE + 500' 'CURRENT_DATE - 100')"
read -r C4 F4 <<< "$(consent_with_evidence active 'CURRENT_DATE - 1095' 'CURRENT_DATE + 100' NULL)"
C5=$(consent revoked 'CURRENT_DATE - 500' 'CURRENT_DATE + 230' 'CURRENT_DATE - 400')
for f in "$F1" "$F2" "$F3" "$F4"; do
  [ -n "$f" ] || { echo "An evidence upload failed"; exit 1; }
  check "setup. evidence $f has its thumbnails" "completed" "$(wait_for "SELECT thumbnail_status FROM metadata.files WHERE id = '$f'" completed)"
done
CONSENT_BEFORE=$(q "SELECT row_to_json(c)::text FROM public.client_consents c WHERE id = $C1")

# -----------------------------------------------------------------------------
section "R1 to R5. The first run"
# -----------------------------------------------------------------------------
RESULT=$(run_job)
check "the job succeeds" "true" "$(echo "$RESULT" | jq -r '.success')"
check "it reports the period" "365" "$(echo "$RESULT" | jq -r '.details.retention_days')"
[ "$(echo "$RESULT" | jq -r '.details.deleted')" -ge 2 ] && pass "it counts at least R1 and R2" || fail "it counted $(echo "$RESULT" | jq -r '.details.deleted')"
check "R1. revoked 400 days ago: marked retention" "retention" "$(reason "$F1")"
check "R1. by no one (a job)" "t" "$(q "SELECT deleted_by IS NULL FROM metadata.files WHERE id = '$F1'")"
check "R1. the consent is unchanged" "$CONSENT_BEFORE" "$(q "SELECT row_to_json(c)::text FROM public.client_consents c WHERE id = $C1")"
check "R1. no URLs" "|||" "$(curl -s "$POSTGREST_URL/files?id=eq.$F1&select=url,thumb_small_url,thumb_medium_url,thumb_large_url" -H "Authorization: Bearer $ADMIN" | jq -r '.[0] | [.url, .thumb_small_url, .thumb_medium_url, .thumb_large_url] | map(. // "") | join("|")')"
check "R2. expired 400 days ago: marked retention" "retention" "$(reason "$F2")"
check "R3. revoked 100 days ago: kept" "" "$(reason "$F3")"
check "R4. active for three years: kept" "" "$(reason "$F4")"
check "R5. the consent without evidence still has none" "" "$(q "SELECT coalesce(evidence_file::text, '') FROM public.client_consents WHERE id = $C5")"

# -----------------------------------------------------------------------------
section "R6. A second run"
# -----------------------------------------------------------------------------
FIRST=$(q "SELECT deleted_at FROM metadata.files WHERE id = '$F1'")
check "R6. deletes nothing" "0" "$(run_job | jq -r '.details.deleted')"
check "R6. keeps the first time" "$FIRST" "$(q "SELECT deleted_at FROM metadata.files WHERE id = '$F1'")"

# -----------------------------------------------------------------------------
section "R7, R10. Inside the grace"
# -----------------------------------------------------------------------------
tick; check "a tick runs" "0" "$?"
check "R7. the objects stay" "4" "$(objects_present "$F1")"
check "R10. the tick does not restore a retention file" "retention" "$(reason "$F1")"
q "UPDATE metadata.files SET deleted_at = NULL, deleted_reason_id = NULL WHERE id = '$F2'" > /dev/null
URL_F2=$(curl -s "$POSTGREST_URL/files?id=eq.$F2&select=url" -H "Authorization: Bearer $ADMIN" | jq -r '.[0].url // empty')
check "R7. clearing deleted_at restores the file" "200" "$(curl -s -o /dev/null -w '%{http_code}' "$URL_F2")"
check "R7. the next run marks it again" "1" "$(run_job | jq -r '.details.deleted')"
check "R7. as retention" "retention" "$(reason "$F2")"

# -----------------------------------------------------------------------------
section "R8. After the grace"
# -----------------------------------------------------------------------------
q "UPDATE metadata.files SET deleted_at = now() - interval '8 days' WHERE id IN ('$F1', '$F2')" > /dev/null
tick; check "a tick runs" "0" "$?"
check "R8. the purge is recorded" "true|true" "$(q "SELECT bool_and(objects_purged_at IS NOT NULL) || '|' || (count(*) = 2) FROM metadata.files WHERE id IN ('$F1', '$F2')")"
check "R8. R1's objects are gone" "0" "$(objects_present "$F1")"
check "R8. R2's objects are gone" "0" "$(objects_present "$F2")"
check "R8. R3's objects stay" "4" "$(objects_present "$F3")"
EMBED=$(curl -s "$POSTGREST_URL/client_consents?id=eq.$C1&select=id,evidence_file:files!evidence_file(id,url,deleted_reason_key)" -H "Authorization: Bearer $ADMIN")
check "R8. the consent still reads, holding the deleted file" "$C1|$F1|null|retention" "$(echo "$EMBED" | jq -r '.[0] | "\(.id)|\(.evidence_file.id)|\(.evidence_file.url)|\(.evidence_file.deleted_reason_key)"')"

# -----------------------------------------------------------------------------
section "R9. A shorter period"
# -----------------------------------------------------------------------------
check "R9. an admin sets 30 days" "200" "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$POSTGREST_URL/rpc/set_instance_config" \
  -H "Authorization: Bearer $ADMIN" -H "Content-Type: application/json" -d '{"p_key":"consent_evidence_retention_days","p_value":"30"}')"
check "R9. the run uses it" "30" "$(run_job | jq -r '.details.retention_days')"
check "R9. R3's evidence is marked" "retention" "$(reason "$F3")"
check "R9. R4's is still kept" "" "$(reason "$F4")"

# -----------------------------------------------------------------------------
section "R11. delete_file is for SQL only"
# -----------------------------------------------------------------------------
R11_BODY=$(jq -nc --arg f "$F4" '{p_file_id: $f, p_reason_key: "retention"}')
check "R11. not an API function" "404" "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$POSTGREST_URL/rpc/delete_file" \
  -H "Authorization: Bearer $ADMIN" -H "Content-Type: application/json" --data-raw "$R11_BODY")"
check "R11. a NULL reason is refused" "22023" "$(sqlstate "SELECT metadata.delete_file('$F4', NULL)")"
check "R11. 'unreferenced' is refused" "22023" "$(sqlstate "SELECT metadata.delete_file('$F4', 'unreferenced')")"
check "R11. an unknown reason is refused" "22023" "$(sqlstate "SELECT metadata.delete_file('$F4', 'shredded')")"
check "R11. nothing was marked" "" "$(reason "$F4")"

# -----------------------------------------------------------------------------
section "R12, R13. Reading retention deletes"
# -----------------------------------------------------------------------------
IN="$F1,$F2,$F3,$F4"
check "R12. an admin lists them" "3" "$(curl -s "$POSTGREST_URL/files?deleted_reason_key=eq.retention&id=in.($IN)&select=id" -H "Authorization: Bearer $ADMIN" | jq 'length')"
check "R13. the reason in Spanish" "Fin del período de conservación" \
  "$(curl -s "$POSTGREST_URL/client_consents?id=eq.$C1&select=evidence_file:files!evidence_file(deleted_reason)" -H "Authorization: Bearer $ADMIN" -H "Accept-Language: es" | jq -r '.[0].evidence_file.deleted_reason')"

echo ""
echo -e "${BOLD}Passed: $PASS  Failed: $FAIL${NC}"
[ "$FAIL" -eq 0 ]
