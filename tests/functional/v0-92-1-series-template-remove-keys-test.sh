#!/bin/bash
# =============================================================================
# Functional Test: v0-92-1 p_remove_keys on update_series_template() and split_series_from_date()
# =============================================================================
# Unchecking a field on a series' template tab must take it out of the stored template (#219):
# both RPCs merge the new template into the stored one, so a key left out kept its value. This
# test checks, in one rolled-back transaction, as the deployment role:
#
#   R1  update_series_template(p_remove_keys) drops the keys from the stored template, never a
#       Status column, ignores a key the template does not hold, and writes the new values to the
#       non-exception records while the records keep the removed columns' values;
#   R2  a key both sent and removed keeps the sent value;
#   R3  a call without p_remove_keys (named or positional, as core recordEditor and older clients
#       send it) merges as before;
#   R4  split_series_from_date(p_remove_keys) drops the keys from the new version's template only,
#       with or without a new template, and keeps the Status column.
#
# Cases report through WARNINGs, so every case reports its own result.
#
# Usage:
#   ./tests/functional/v0-92-1-series-template-remove-keys-test.sh
#
# Environment overrides (the psql user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -euo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"
OUT="$(mktemp)"
trap 'rm -f "$OUT"' EXIT
FAILED=0

set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null >"$OUT" 2>&1 <<'SQL'
CREATE FUNCTION pg_temp.expect(p_label text, p_ok boolean) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF COALESCE(p_ok, false) THEN
    RAISE NOTICE 'ok: %', p_label;
  ELSE
    RAISE WARNING 'FAIL: %', p_label;
  END IF;
END $$;

BEGIN;
-- No JWT: the deployment role passes the RPCs' owner and permission checks
SET LOCAL request.jwt.claims = '{}';

INSERT INTO metadata.status_types (entity_type, display_name) VALUES ('rtk_events', 'RTK events');
INSERT INTO metadata.statuses (entity_type, display_name, status_key, is_initial)
VALUES ('rtk_events', 'Planned', 'planned', true), ('rtk_events', 'Held', 'held', false);

CREATE TABLE public.rtk_events (
  id BIGSERIAL PRIMARY KEY,
  name TEXT,
  room TEXT,
  notes TEXT,
  status_id INT REFERENCES metadata.statuses(id),
  time_slot TSTZRANGE
);
INSERT INTO metadata.entities (table_name, display_name, supports_recurring) VALUES ('rtk_events', 'RTK events', true);
INSERT INTO metadata.properties (table_name, column_name, show_on_create, show_on_edit)
VALUES ('rtk_events', 'name', true, true), ('rtk_events', 'room', true, true),
       ('rtk_events', 'notes', true, true), ('rtk_events', 'status_id', true, true);

CREATE TEMP TABLE ids (k text PRIMARY KEY, v bigint) ON COMMIT DROP;
INSERT INTO ids SELECT 'planned', id FROM metadata.statuses WHERE entity_type = 'rtk_events' AND status_key = 'planned';
INSERT INTO ids SELECT 'held', id FROM metadata.statuses WHERE entity_type = 'rtk_events' AND status_key = 'held';

DO $$
DECLARE
  v_planned bigint := (SELECT v FROM ids WHERE k = 'planned');
  v_group bigint;
  v_series bigint;
  v_rec bigint;
BEGIN
  INSERT INTO metadata.time_slot_series_groups (display_name) VALUES ('rtk') RETURNING id INTO v_group;
  INSERT INTO metadata.time_slot_series (group_id, effective_from, entity_table, entity_template, rrule, dtstart, duration, timezone)
  VALUES (v_group, '2027-01-04', 'rtk_events',
          jsonb_build_object('name', 'A', 'room', 'R1', 'notes', 'N', 'status_id', v_planned),
          'FREQ=WEEKLY;BYDAY=MO;COUNT=4', '2027-01-04 10:00', '1 hour', 'America/New_York')
  RETURNING id INTO v_series;
  INSERT INTO ids VALUES ('series', v_series);
  -- Four Mondays: the second is an exception, the others follow the series
  FOR n IN 1..4 LOOP
    INSERT INTO public.rtk_events (name, room, notes, status_id, time_slot)
    VALUES ('A', 'R1', 'N', v_planned,
            tstzrange(('2027-01-04 10:00'::timestamp + (n - 1) * interval '7 days') AT TIME ZONE 'America/New_York',
                      ('2027-01-04 11:00'::timestamp + (n - 1) * interval '7 days') AT TIME ZONE 'America/New_York'))
    RETURNING id INTO v_rec;
    INSERT INTO ids VALUES ('rec' || n, v_rec);
    INSERT INTO metadata.time_slot_instances (series_id, occurrence_date, entity_table, entity_id, is_exception)
    VALUES (v_series, '2027-01-04'::date + (n - 1) * 7, 'rtk_events', v_rec, n = 2);
  END LOOP;
END $$;

CREATE FUNCTION pg_temp.tpl(p_series bigint) RETURNS jsonb LANGUAGE sql AS
  $$ SELECT entity_template FROM metadata.time_slot_series WHERE id = p_series $$;
CREATE FUNCTION pg_temp.rec(p_key text) RETURNS public.rtk_events LANGUAGE sql AS
  $$ SELECT e FROM public.rtk_events e WHERE id = (SELECT v FROM ids WHERE k = p_key) $$;

-- R1: room removed, the Status column kept, an unknown key ignored; records keep room
SELECT pg_temp.expect('R1 the update succeeds',
  (update_series_template((SELECT v FROM ids WHERE k = 'series'), '{"name": "B"}'::jsonb, true,
                          ARRAY['room', 'status_id', 'not_in_template']))->>'success' = 'true');
SELECT pg_temp.expect('R1 the stored template drops room, keeps notes and the Status column, takes the new name',
  pg_temp.tpl((SELECT v FROM ids WHERE k = 'series'))
    = jsonb_build_object('name', 'B', 'notes', 'N', 'status_id', (SELECT v FROM ids WHERE k = 'planned')));
SELECT pg_temp.expect('R1 a following record takes the new name and keeps its room',
  (pg_temp.rec('rec1')).name = 'B' AND (pg_temp.rec('rec1')).room = 'R1' AND (pg_temp.rec('rec3')).name = 'B');
SELECT pg_temp.expect('R1 the exception record is untouched',
  (pg_temp.rec('rec2')).name = 'A' AND (pg_temp.rec('rec2')).room = 'R1');

-- R2: sent and removed: the sent value wins
SELECT update_series_template((SELECT v FROM ids WHERE k = 'series'), '{"notes": "N2"}'::jsonb, true, ARRAY['notes']);
SELECT pg_temp.expect('R2 a key both sent and removed keeps the sent value',
  pg_temp.tpl((SELECT v FROM ids WHERE k = 'series'))->>'notes' = 'N2');

-- R3: no p_remove_keys, named (PostgREST) and positional: the old merge
SELECT update_series_template(p_series_id => (SELECT v FROM ids WHERE k = 'series'),
                              p_new_template => '{"room": "R2"}'::jsonb, p_skip_exceptions => true);
SELECT pg_temp.expect('R3 a named call without p_remove_keys merges',
  pg_temp.tpl((SELECT v FROM ids WHERE k = 'series'))
    = jsonb_build_object('name', 'B', 'notes', 'N2', 'room', 'R2', 'status_id', (SELECT v FROM ids WHERE k = 'planned')));
SELECT update_series_template((SELECT v FROM ids WHERE k = 'series'), '{"name": "B2"}'::jsonb);
SELECT pg_temp.expect('R3 a positional call without p_remove_keys merges',
  pg_temp.tpl((SELECT v FROM ids WHERE k = 'series'))->>'name' = 'B2'
    AND pg_temp.tpl((SELECT v FROM ids WHERE k = 'series')) ? 'room');

-- R4: split on the third Monday with a new name, removing notes and the Status column
INSERT INTO ids
SELECT 'v2', ((split_series_from_date(
  p_series_id => (SELECT v FROM ids WHERE k = 'series'), p_split_date => '2027-01-18',
  p_new_dtstart => '2027-01-18 10:00', p_new_template => '{"name": "C"}'::jsonb,
  p_remove_keys => ARRAY['notes', 'status_id']))->>'new_series_id')::bigint;
SELECT pg_temp.expect('R4 the new version drops notes, keeps room and the Status column, takes the new name',
  pg_temp.tpl((SELECT v FROM ids WHERE k = 'v2'))
    = jsonb_build_object('name', 'C', 'room', 'R2', 'status_id', (SELECT v FROM ids WHERE k = 'planned')));
SELECT pg_temp.expect('R4 the original version keeps its template',
  pg_temp.tpl((SELECT v FROM ids WHERE k = 'series')) ? 'notes');
SELECT pg_temp.expect('R4 a record after the split date takes the new name and keeps its notes',
  (pg_temp.rec('rec4')).name = 'C' AND (pg_temp.rec('rec4')).notes = 'N2');

-- R4: a split that only removes a key (no new template)
INSERT INTO ids
SELECT 'v3', ((split_series_from_date(
  p_series_id => (SELECT v FROM ids WHERE k = 'v2'), p_split_date => '2027-01-25',
  p_new_dtstart => '2027-01-25 10:00', p_remove_keys => ARRAY['room']))->>'new_series_id')::bigint;
SELECT pg_temp.expect('R4 a split with only p_remove_keys drops the key and keeps the rest',
  pg_temp.tpl((SELECT v FROM ids WHERE k = 'v3'))
    = jsonb_build_object('name', 'C', 'status_id', (SELECT v FROM ids WHERE k = 'planned')));

ROLLBACK;
SQL
PSQL_STATUS=$?
set -e

cat "$OUT"
if [ "$PSQL_STATUS" -ne 0 ]; then
  echo "FAIL: psql exited with $PSQL_STATUS"
  FAILED=1
fi
if grep -q '^WARNING:  FAIL:' "$OUT"; then
  FAILED=1
fi
if [ "$(grep -c '^NOTICE:  ok:' "$OUT")" -ne 11 ]; then
  echo "FAIL: expected 11 cases to pass, got $(grep -c '^NOTICE:  ok:' "$OUT")"
  FAILED=1
fi

if [ "$FAILED" -ne 0 ]; then
  echo "v0-92-1 series template remove keys: FAILED"
  exit 1
fi
echo "v0-92-1 series template remove keys: PASS"
