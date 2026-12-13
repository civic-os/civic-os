-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- 25_recurring_conflict_check.sql
-- =============================================================================
-- Community Center: conflict check for the create-series wizard (Civic OS v0.92.0+)
-- =============================================================================
-- A new recurring series of reservation requests overlaps a room's other bookings. Requests have no
-- exclusion constraint (staff decide between overlapping requests); approval writes a reservation,
-- and reservations exclude each other per room. So the wizard lists, for each date of the new series:
--   * requests on the same room still in play (Pending or Approved), with their status;
--   * reservations on that room that no listed request accounts for (made directly by staff).
-- The list is a warning: the series is still created.
--
-- SECURITY INVOKER: the caller's RLS decides what it sees (select_own_requests shows a user only their
-- own requests unless they hold reservation_requests:read).
-- =============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.check_reservation_request_conflicts(
  p_template JSONB,
  p_occurrences TSTZRANGE[]
)
RETURNS TABLE(occurrence_index INT, display_name TEXT, entity_type TEXT, entity_id TEXT)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, metadata, pg_catalog
AS $$
  WITH occ AS (
    SELECT o.slot, o.idx::int AS idx
    FROM unnest(p_occurrences) WITH ORDINALITY AS o(slot, idx)
  ),
  room AS (
    SELECT NULLIF(p_template->>'resource_id', '')::int AS resource_id
  ),
  live_requests AS (
    SELECT r.id, r.display_name, r.time_slot, r.reservation_id, s.display_name AS status_name
    FROM reservation_requests r
    JOIN metadata.statuses s ON s.id = r.status_id
    WHERE r.resource_id = (SELECT resource_id FROM room)
      AND s.entity_type = 'reservation_request'
      AND s.status_key IN ('pending', 'approved')  -- keys, not display names, which admins rename
  )
  SELECT occ.idx, format('%s (%s)', lr.display_name, lr.status_name), 'reservation_requests', lr.id::text
  FROM occ JOIN live_requests lr ON lr.time_slot && occ.slot
  UNION ALL
  SELECT occ.idx, res.display_name, 'reservations', res.id::text
  FROM occ
  JOIN reservations res ON res.time_slot && occ.slot
  WHERE res.resource_id = (SELECT resource_id FROM room)
    AND NOT EXISTS (SELECT 1 FROM live_requests lr WHERE lr.reservation_id = res.id)
  ORDER BY 1, 2
$$;

REVOKE EXECUTE ON FUNCTION public.check_reservation_request_conflicts(JSONB, TSTZRANGE[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.check_reservation_request_conflicts(JSONB, TSTZRANGE[]) TO authenticated;

UPDATE metadata.entities
   SET recurring_conflict_rpc = 'check_reservation_request_conflicts'
 WHERE table_name = 'reservation_requests';

-- Direct INSERT (not the create_schema_decision RPC, which requires an admin
-- JWT) because init scripts run without JWT context. Guarded for re-runs.
INSERT INTO metadata.schema_decisions (title, decision, rationale, entity_types)
SELECT
  'List a new request series'' overlaps in the create-series wizard',
  'check_reservation_request_conflicts() returns, for each date of a new recurring series of '
  'reservation requests, the Pending or Approved requests and the unlinked reservations on the '
  'same resource whose time slot overlaps it. It is named in '
  'metadata.entities.recurring_conflict_rpc for reservation_requests.',
  'Requests may overlap by design (staff choose between them), so the entity has no exclusion '
  'constraint and series creation never reports a conflict. Reservations exclude each other per '
  'resource, so an overlapping request will fail at approval. Showing the overlaps when the series '
  'is created lets staff pick another time first. The function runs with the caller''s rights, so '
  'a user sees only the requests RLS lets them read.',
  ARRAY['reservation_requests', 'reservations']::NAME[]
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions
  WHERE title = 'List a new request series'' overlaps in the create-series wizard'
);

NOTIFY pgrst, 'reload schema';

COMMIT;
