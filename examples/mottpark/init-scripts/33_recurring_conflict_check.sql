-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- 33_recurring_conflict_check.sql
-- Mott Park: conflict check for the create-series wizard (Civic OS v0.92.0+)
--
-- The clubhouse is one room, so any two bookings at the same time conflict. Requests may overlap
-- while Pending or Approved; when one reaches Secured (deposit paid or fees waived,
-- 26_mpra_secured_status.sql) it is copied into public_calendar_events, whose exclusion constraint
-- (no_overlapping_approved_events) refuses a second event in the same slot. A new recurring series
-- of requests creates its requests as Pending, so nothing stops it at creation; the date fails later,
-- when its request is secured. The wizard lists, for each date of the new series:
--   * booked events (Secured or Completed) from public_calendar_events, which every user may read
--     and whose names already hide private events ("Private Event");
--   * Pending and Approved requests the caller may read (RLS: their own, or all with
--     reservation_requests:read), labelled with their status.
-- The list is a warning: the series is still created.
--
-- SECURITY INVOKER: the caller's grants and RLS decide what it sees.

BEGIN;

CREATE OR REPLACE FUNCTION public.check_clubhouse_request_conflicts(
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
  )
  SELECT occ.idx,
         format('%s (booked: a request on this date cannot be secured)', e.display_name),
         'public_calendar_events',
         e.id::text
  FROM occ JOIN public_calendar_events e ON e.time_slot && occ.slot
  UNION ALL
  -- Labelled with the status's current name, so a renamed status reads as it does elsewhere.
  SELECT occ.idx, format('%s (%s)', r.display_name, s.display_name), 'reservation_requests', r.id::text
  FROM occ
  JOIN reservation_requests r ON r.time_slot && occ.slot
  JOIN metadata.statuses s ON s.id = r.status_id
  WHERE s.entity_type = 'reservation_request'
    -- Keys, not display names, which admins rename. Approved requests still compete: the
    -- slot locks only when one reaches Secured (26_mpra_secured_status.sql).
    AND s.status_key IN ('pending', 'approved')
  ORDER BY 1, 2
$$;

REVOKE EXECUTE ON FUNCTION public.check_clubhouse_request_conflicts(JSONB, TSTZRANGE[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.check_clubhouse_request_conflicts(JSONB, TSTZRANGE[]) TO authenticated;

UPDATE metadata.entities
   SET recurring_conflict_rpc = 'check_clubhouse_request_conflicts'
 WHERE table_name = 'reservation_requests';

-- Direct INSERT (not the create_schema_decision RPC, which requires an admin
-- JWT) because init scripts run without JWT context. Guarded for re-runs.
INSERT INTO metadata.schema_decisions (title, decision, rationale, entity_types)
SELECT
  'List a new request series'' overlaps in the create-series wizard',
  'check_clubhouse_request_conflicts() returns, for each date of a new recurring series of '
  'reservation requests, the booked public calendar events and the Pending and Approved requests whose time '
  'slot overlaps it. It is named in metadata.entities.recurring_conflict_rpc for '
  'reservation_requests.',
  'Pending and Approved requests may overlap, so series creation never reports a conflict; the '
  'clubhouse''s public_calendar_events constraint refuses an overlapping event only when a request '
  'reaches Secured. Showing the overlaps when the series is created lets the requester pick another '
  'time first. Booked events come from public_calendar_events, which hides private events'' details '
  'from every reader; requests come through RLS, so a user sees only those they may read.',
  ARRAY['reservation_requests', 'public_calendar_events']::NAME[]
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions
  WHERE title = 'List a new request series'' overlaps in the create-series wizard'
);

NOTIFY pgrst, 'reload schema';

COMMIT;
