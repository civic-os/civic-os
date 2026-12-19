#!/bin/bash
# =============================================================================
# Functional Test: v0-97-0 file soft delete (full stack, pothole)
# =============================================================================
# Deletes files through the API and lets the consolidated worker's FileReconcileCron do the rest,
# against RustFS:
#   D1. The uploader deletes a photo: its URLs are NULL at once, the original and its thumbnails are
#       deleted at the next tick, objects_purged_at is set, and the row stays.
#   D2. Another user cannot delete it (42501); its objects stay.
#   D3. An admin deletes another user's file.
#   D4. A file a record still holds can be deleted: the record still reads, and its embed carries the
#       deleted state and the translated reason.
#   D5. Deleting a deleted file changes nothing.
#   D6. A photo replaced on an Edit page (uploaded more than a day ago) is marked 'unreferenced'; its
#       objects stay until FILE_ORPHAN_TTL has passed since the mark, then are purged.
#   D7. The photo of a deleted record takes the same path.
#   D8. A marked file that a record holds again before its purge is restored, objects intact.
#   D9. A file with no property name (an action parameter, a note) is never marked.
#   D10. A URL signed before the delete stops working once the objects are purged.
# Ages are backdated as postgres; a "marker" file deleted with reason 'deleted' and seen purged proves a
# whole tick (mark, then purge) ran after the setup before it.
#
# Prerequisites: the pothole stack with a short reconcile interval, for example
#   FILE_RECONCILE_INTERVAL=5s docker compose up -d
# (tests/e2e/env/pothole.compose-env sets it for the nightly run), and jq.
#
# Environment overrides:
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db (superuser)
#   POSTGREST_URL  http://localhost:3000     KEYCLOAK_URL  http://localhost:8082
#   S3_URL         http://localhost:9000     S3_BUCKET     civic-os-files
#   S3_ROOT_USER / S3_ROOT_PASSWORD   minioadmin (signed HEADs: objects are private)
#   TICK_WAIT      seconds to wait for a tick's effect (default 60)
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
S3_URL="${S3_URL:-http://localhost:9000}"
S3_BUCKET="${S3_BUCKET:-civic-os-files}"
TICK_WAIT="${TICK_WAIT:-60}"

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'
PASS=0; FAIL=0
pass() { echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1)); }
fail() { echo -e "  ${RED}FAIL${NC} $1"; FAIL=$((FAIL + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
q() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -Atq -c "$1"; }
section() { echo ""; echo -e "${BOLD}$1${NC}"; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==' | base64 -d > "$TMP/pixel.png"
printf 'file delete test\n' > "$TMP/note.txt"

get_token() {
  curl -s -X POST "$KEYCLOAK_URL/realms/$KEYCLOAK_REALM/protocol/openid-connect/token" \
    -d "client_id=$KEYCLOAK_CLIENT" -d "username=$1" -d "password=$1" -d "grant_type=password" | jq -r '.access_token // empty'
}

# Upload a file for an existing record, the way the Edit page does; prints the file id.
# Arguments: token, entity type, entity id, path, name, MIME type, property name ('' for none).
upload() {
  local token="$1" entity_type="$2" entity_id="$3" path="$4" name="$5" type="$6" property="$7"
  local issued url file_id key bucket size thumb="not_applicable" prop_json="null"
  size=$(wc -c < "$path" | tr -d ' ')
  [ -n "$property" ] && prop_json="\"$property\""
  issued=$(curl -s -X POST "$POSTGREST_URL/rpc/request_file_upload" -H "Authorization: Bearer $token" \
    -H "Content-Type: application/json" \
    -d "{\"p_entity_type\":\"$entity_type\",\"p_entity_id\":\"$entity_id\",\"p_file_name\":\"$name\",\"p_file_type\":\"$type\"}")
  url=$(echo "$issued" | jq -r '.url // empty'); file_id=$(echo "$issued" | jq -r '.file_id // empty')
  key=$(echo "$issued" | jq -r '.key // empty'); bucket=$(echo "$issued" | jq -r '.bucket // empty')
  [ -z "$url" ] && return 1
  [ "$(curl -s -o /dev/null -w '%{http_code}' -X PUT "$url" -H "Content-Type: $type" --data-binary @"$path")" = "200" ] || return 1
  case "$type" in image/*) thumb="pending" ;; esac
  curl -s -X POST "$POSTGREST_URL/rpc/create_file_record" -H "Authorization: Bearer $token" -H "Content-Type: application/json" \
    -d "{\"p_id\":\"$file_id\",\"p_entity_type\":\"$entity_type\",\"p_entity_id\":\"$entity_id\",\"p_property_name\":$prop_json,\"p_file_name\":\"$name\",\"p_file_type\":\"$type\",\"p_file_size\":$size,\"p_s3_bucket\":\"$bucket\",\"p_s3_original_key\":\"$key\",\"p_thumbnail_status\":\"$thumb\"}" \
    | jq -r '.id // empty'
}

create_issue() {
  curl -s -X POST "$POSTGREST_URL/Issue" -H "Authorization: Bearer $ADMIN" -H "Content-Type: application/json" \
    -H "Prefer: return=representation" -d "{\"display_name\":\"$1\"}" | jq -r '.[0].id // empty'
}

# PATCH an Issue's photo (a file id, or null) the way the Edit page saves it; prints the HTTP status.
set_photo() {
  local value="null"; [ -n "$2" ] && value="\"$2\""
  curl -s -o /dev/null -w '%{http_code}' -X PATCH "$POSTGREST_URL/Issue?id=eq.$1" -H "Authorization: Bearer $ADMIN" \
    -H "Content-Type: application/json" -d "{\"photo\":$value}"
}

# Delete a file through the API; prints the HTTP status, and the body to $TMP/delete.json.
delete_file() {
  curl -s -o "$TMP/delete.json" -w '%{http_code}' -X POST "$POSTGREST_URL/rpc/delete_file_record" \
    -H "Authorization: Bearer $1" -H "Content-Type: application/json" -d "{\"p_file_id\":\"$2\"}"
}

# Poll SQL until it prints the expected value; prints the last value.
wait_for() {
  local sql="$1" want="$2" got=""
  for _ in $(seq 1 "$TICK_WAIT"); do
    got=$(q "$sql" 2>/dev/null)
    [ "$got" = "$want" ] && break
    sleep 1
  done
  echo "$got"
}

# Signed HEAD: 200 when the object exists, 404 when it does not.
object_status() {
  curl -s -o /dev/null -w '%{http_code}' -I --aws-sigv4 "aws:amz:us-east-1:s3" \
    --user "${S3_ROOT_USER:-minioadmin}:${S3_ROOT_PASSWORD:-minioadmin}" "$S3_URL/$S3_BUCKET/$1"
}

file_keys() {
  q "SELECT concat_ws(' ', s3_original_key, s3_thumbnail_small_key, s3_thumbnail_medium_key, s3_thumbnail_large_key) FROM metadata.files WHERE id = '$1'"
}

# How many of a file's objects answer 200.
objects_present() {
  local k n=0
  for k in $(file_keys "$1"); do [ "$(object_status "$k")" = "200" ] && n=$((n + 1)); done
  echo "$n"
}

# A whole tick ran after this call returns: a fresh file deleted with reason 'deleted' is purged.
await_tick() {
  local m
  m=$(upload "$ADMIN" Issue "$MARKER_ISSUE" "$TMP/note.txt" marker.txt text/plain photo); CREATED_FILES+=("$m")
  delete_file "$ADMIN" "$m" > /dev/null
  wait_for "SELECT objects_purged_at IS NOT NULL FROM metadata.files WHERE id = '$m'" t > /dev/null
}

ADMIN=$(get_token testadmin); USER_TOKEN=$(get_token testuser)
[ -z "$ADMIN" ] || [ -z "$USER_TOKEN" ] && { echo "No tokens from $KEYCLOAK_URL"; exit 1; }
for t in "$ADMIN" "$USER_TOKEN"; do
  curl -s -o /dev/null -X POST "$POSTGREST_URL/rpc/refresh_current_user" -H "Authorization: Bearer $t"
done
RUN="filedelete-$(date +%s)"
CREATED_FILES=()
MARKER_ISSUE=$(create_issue "$RUN marker")

# -----------------------------------------------------------------------------
section "D1. The uploader deletes a photo"
# -----------------------------------------------------------------------------
I1=$(create_issue "$RUN D1")
F1=$(upload "$ADMIN" Issue "$I1" "$TMP/pixel.png" d1.png image/png photo); CREATED_FILES+=("$F1")
check "D1. the photo is saved on the Issue" "204" "$(set_photo "$I1" "$F1")"
check "D1. thumbnails are generated" "completed" "$(wait_for "SELECT thumbnail_status FROM metadata.files WHERE id = '$F1'" completed)"
check "D1. four objects before the delete" "4" "$(objects_present "$F1")"
URL_10=$(curl -s "$POSTGREST_URL/files?id=eq.$F1&select=url" -H "Authorization: Bearer $ADMIN" | jq -r '.[0].url // empty')
[ -n "$URL_10" ] && pass "D10. a signed URL is issued before the delete" || fail "D10. no URL before the delete"
check "D10. the signed URL serves the file" "200" "$(curl -s -o /dev/null -w '%{http_code}' "$URL_10")"
check "D1. the uploader deletes it" "204" "$(delete_file "$ADMIN" "$F1")"
check "D1. no URLs at once" "|||" "$(curl -s "$POSTGREST_URL/files?id=eq.$F1&select=url,thumb_small_url,thumb_medium_url,thumb_large_url" -H "Authorization: Bearer $ADMIN" | jq -r '.[0] | [.url, .thumb_small_url, .thumb_medium_url, .thumb_large_url] | map(. // "") | join("|")')"
check "D1. marked deleted by the uploader, reason deleted" "deleted|true" "$(q "SELECT c.category_key || '|' || (f.deleted_by = f.created_by) FROM metadata.files f JOIN metadata.categories c ON c.id = f.deleted_reason_id WHERE f.id = '$F1'")"
check "D1. the purge is recorded" "t" "$(wait_for "SELECT objects_purged_at IS NOT NULL FROM metadata.files WHERE id = '$F1'" t)"
check "D1. the original and all three thumbnails are gone" "0" "$(objects_present "$F1")"
check "D1. the row stays with its keys" "4" "$(file_keys "$F1" | wc -w | tr -d ' ')"
check "D10. the URL signed before the delete no longer serves it" "404" "$(curl -s -o /dev/null -w '%{http_code}' "$URL_10")"

# -----------------------------------------------------------------------------
section "D2, D3. Who may delete"
# -----------------------------------------------------------------------------
F2=$(upload "$ADMIN" Issue "$MARKER_ISSUE" "$TMP/note.txt" d2.txt text/plain photo); CREATED_FILES+=("$F2")
check "D2. another user is refused" "401|42501" "$(delete_file "$USER_TOKEN" "$F2")|$(jq -r '.code' "$TMP/delete.json")"
check "D2. the file is not marked" "t" "$(q "SELECT deleted_at IS NULL FROM metadata.files WHERE id = '$F2'")"
F3=$(upload "$USER_TOKEN" Issue "$MARKER_ISSUE" "$TMP/note.txt" d3.txt text/plain photo); CREATED_FILES+=("$F3")
check "D3. an admin deletes another user's file" "204" "$(delete_file "$ADMIN" "$F3")"
check "D3. it is marked deleted by the admin" "f" "$(q "SELECT deleted_by = created_by FROM metadata.files WHERE id = '$F3'")"
await_tick
check "D2. the refused file's object stays" "1" "$(objects_present "$F2")"

# -----------------------------------------------------------------------------
section "D4, D5. A file a record still holds"
# -----------------------------------------------------------------------------
I4=$(create_issue "$RUN D4")
F4=$(upload "$ADMIN" Issue "$I4" "$TMP/note.txt" d4.txt text/plain photo); CREATED_FILES+=("$F4")
set_photo "$I4" "$F4" > /dev/null
check "D4. a referenced file can be deleted" "204" "$(delete_file "$ADMIN" "$F4")"
EMBED=$(curl -s "$POSTGREST_URL/Issue?id=eq.$I4&select=id,photo:files!photo(id,url,deleted_at,deleted_reason_key,deleted_reason)" \
  -H "Authorization: Bearer $ADMIN" -H "Accept-Language: en")
check "D4. the Issue still reads and holds the file" "$F4" "$(echo "$EMBED" | jq -r '.[0].photo.id // empty')"
check "D4. its embed carries the deleted state" "deleted|Deleted|true|null" "$(echo "$EMBED" | jq -r '.[0].photo | "\(.deleted_reason_key)|\(.deleted_reason)|\(.deleted_at != null)|\(.url)"')"
FIRST=$(q "SELECT deleted_at || '|' || deleted_by FROM metadata.files WHERE id = '$F4'")
check "D5. deleting it again succeeds" "204" "$(delete_file "$ADMIN" "$F4")"
check "D5. and keeps the first time and deleter" "$FIRST" "$(q "SELECT deleted_at || '|' || deleted_by FROM metadata.files WHERE id = '$F4'")"
check "D4. its objects are purged although the Issue holds it" "t" "$(wait_for "SELECT objects_purged_at IS NOT NULL FROM metadata.files WHERE id = '$F4'" t)"
check "D4. the Issue still holds it" "$F4" "$(q "SELECT photo FROM \"Issue\" WHERE id = $I4")"

# -----------------------------------------------------------------------------
section "D6 to D9. Cleanup of files records no longer hold"
# -----------------------------------------------------------------------------
# D6: a photo replaced on the Edit page
I6=$(create_issue "$RUN D6")
F6=$(upload "$ADMIN" Issue "$I6" "$TMP/note.txt" d6-old.txt text/plain photo); CREATED_FILES+=("$F6")
set_photo "$I6" "$F6" > /dev/null
F6N=$(upload "$ADMIN" Issue "$I6" "$TMP/note.txt" d6-new.txt text/plain photo); CREATED_FILES+=("$F6N")
set_photo "$I6" "$F6N" > /dev/null
# D7: the photo of a record that is deleted
I7=$(create_issue "$RUN D7")
F7=$(upload "$ADMIN" Issue "$I7" "$TMP/note.txt" d7.txt text/plain photo); CREATED_FILES+=("$F7")
set_photo "$I7" "$F7" > /dev/null
check "D7. the Issue is deleted" "204" "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$POSTGREST_URL/Issue?id=eq.$I7" -H "Authorization: Bearer $ADMIN")"
# D8: a cleared photo that is put back before its purge
I8=$(create_issue "$RUN D8")
F8=$(upload "$ADMIN" Issue "$I8" "$TMP/note.txt" d8.txt text/plain photo); CREATED_FILES+=("$F8")
set_photo "$I8" "$F8" > /dev/null
set_photo "$I8" "" > /dev/null
# D9: a file with no property name
F9=$(upload "$ADMIN" Issue "$I8" "$TMP/note.txt" d9.txt text/plain ""); CREATED_FILES+=("$F9")
# A file uploaded less than a day ago may still be waiting for its record's save.
await_tick
check "D6. a photo replaced within the day is not marked yet" "t" "$(q "SELECT deleted_at IS NULL FROM metadata.files WHERE id = '$F6'")"
q "UPDATE metadata.files SET created_at = now() - interval '2 days' WHERE id IN ('$F6', '$F6N', '$F7', '$F8', '$F9')" > /dev/null
check "D6. the replaced photo is marked unreferenced" "unreferenced" "$(wait_for "SELECT c.category_key FROM metadata.files f JOIN metadata.categories c ON c.id = f.deleted_reason_id WHERE f.id = '$F6'" unreferenced)"
check "D6. the system marked it (no deleter)" "t" "$(q "SELECT deleted_by IS NULL FROM metadata.files WHERE id = '$F6'")"
check "D7. the deleted record's photo is marked unreferenced" "unreferenced" "$(wait_for "SELECT c.category_key FROM metadata.files f JOIN metadata.categories c ON c.id = f.deleted_reason_id WHERE f.id = '$F7'" unreferenced)"
check "D8. the cleared photo is marked unreferenced" "unreferenced" "$(wait_for "SELECT c.category_key FROM metadata.files f JOIN metadata.categories c ON c.id = f.deleted_reason_id WHERE f.id = '$F8'" unreferenced)"
check "D6. the new photo is kept" "t" "$(q "SELECT deleted_at IS NULL FROM metadata.files WHERE id = '$F6N'")"
check "D9. a file with no property name is never marked" "t" "$(q "SELECT deleted_at IS NULL FROM metadata.files WHERE id = '$F9'")"
check "D8. the photo is put back" "204" "$(set_photo "$I8" "$F8")"
check "D8. the next tick restores it" "t" "$(wait_for "SELECT deleted_at IS NULL AND deleted_reason_id IS NULL FROM metadata.files WHERE id = '$F8'" t)"
await_tick
check "D6. inside the grace its object stays" "1" "$(objects_present "$F6")"
check "D7. inside the grace its object stays" "1" "$(objects_present "$F7")"
check "D8. the restored file's object is intact" "1" "$(objects_present "$F8")"
check "D8. and it is not marked again" "t" "$(q "SELECT deleted_at IS NULL FROM metadata.files WHERE id = '$F8'")"
q "UPDATE metadata.files SET deleted_at = now() - interval '8 days' WHERE id IN ('$F6', '$F7')" > /dev/null
check "D6. after the grace its objects are purged" "t" "$(wait_for "SELECT objects_purged_at IS NOT NULL FROM metadata.files WHERE id = '$F6'" t)"
check "D7. after the grace its objects are purged" "t" "$(wait_for "SELECT objects_purged_at IS NOT NULL FROM metadata.files WHERE id = '$F7'" t)"
check "D6. its object is gone" "0" "$(objects_present "$F6")"
check "D7. its object is gone" "0" "$(objects_present "$F7")"
check "D6, D7. both rows stay" "2" "$(q "SELECT count(*) FROM metadata.files WHERE id IN ('$F6', '$F7')")"
check "D9. still not marked" "t" "$(q "SELECT deleted_at IS NULL FROM metadata.files WHERE id = '$F9'")"

# -----------------------------------------------------------------------------
# Cleanup: records first, then their files (the objects of live files are left to the next run's purge)
# -----------------------------------------------------------------------------
q "DELETE FROM \"Issue\" WHERE display_name LIKE '$RUN %'" > /dev/null
IDS=$(printf "'%s'," "${CREATED_FILES[@]}"); IDS=${IDS%,}
q "DELETE FROM metadata.files WHERE id IN ($IDS)" > /dev/null

echo ""
echo -e "${BOLD}Passed: $PASS  Failed: $FAIL${NC}"
[ "$FAIL" -eq 0 ]
