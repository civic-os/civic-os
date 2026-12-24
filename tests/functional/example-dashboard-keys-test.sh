#!/bin/bash
# =============================================================================
# Functional Test: every dashboard of an example has its key
# =============================================================================
# Each example's *_dashboard_keys.sql init script adopts the example's dashboards by display_name. A script
# that misses one (a renamed or added dashboard) fails silently, so this checks a built example database.
# Asserts:
#   - no dashboard is without a key
#   - every key the example should have exists
# community-center creates two of its dashboards only when a user already exists, which a new stack does not
# have, so there only `welcome` is required and the others are reported when present.
#
# Usage: ./tests/functional/example-dashboard-keys-test.sh <example>
# Environment: DATABASE_URL (default: the example stacks' Postgres on port 15432)
# =============================================================================

set -euo pipefail

EXAMPLE="${1:?usage: $0 <example>}"
DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"

OPTIONAL=""
case "$EXAMPLE" in
  broader-impacts)  EXPECTED="broader_impacts" ;;
  client-intake)    EXPECTED="ecs_intake ecs_welcome my_services" ;;
  community-center) EXPECTED="welcome"; OPTIONAL="community_center_overview calendar_widget_tests" ;;
  mottpark)         EXPECTED="clubhouse_reservations reservation_management welcome mottfest mottfest_management mottfest_thanks" ;;
  neighborhood-hub) EXPECTED="neighborhood_hub neh_borrower neh_staff neh_admin neh_lending_impact" ;;
  pothole)          EXPECTED="editor_workqueue welcome" ;;
  staff-portal)     EXPECTED="staff_portal admin_overview welcome" ;;
  storymap)         EXPECTED="foundation_year building_momentum acceleration impact_at_scale" ;;
  *) echo "unknown example: $EXAMPLE" >&2; exit 2 ;;
esac

query() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -XAtq -c "$1"; }

FAILED=0
KEYS="$(query "SELECT dashboard_key FROM metadata.dashboards WHERE dashboard_key IS NOT NULL ORDER BY 1")"
MISSING="$(query "SELECT id || ' ' || display_name FROM metadata.dashboards WHERE dashboard_key IS NULL ORDER BY id")"

if [ -n "$MISSING" ]; then
  echo "FAIL: $EXAMPLE has dashboards without a key; add them to its *_dashboard_keys.sql:"
  echo "$MISSING"
  FAILED=1
fi

for key in $EXPECTED; do
  if ! grep -qx "$key" <<<"$KEYS"; then
    echo "FAIL: $EXAMPLE has no dashboard with the key $key"
    FAILED=1
  fi
done

for key in $OPTIONAL; do
  if grep -qx "$key" <<<"$KEYS"; then echo "note: $key is present"; else echo "note: $key is absent (no user at init)"; fi
done

[ "$FAILED" = 0 ] || exit 1
echo "PASS: $EXAMPLE dashboards all have keys: $(echo $KEYS)"
