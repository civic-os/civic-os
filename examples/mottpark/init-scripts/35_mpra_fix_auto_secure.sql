-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- 35_mpra_fix_auto_secure.sql
-- Mott Park: fix the auto-secure check's competing-request query
--
-- check_and_secure_reservation() (26_mpra_secured_status.sql) selected rr.role_key, a column
-- reservation_requests does not have, so every call that reached the Secured transition failed:
-- a paid or waived security deposit on an Approved request raised "column rr.role_key does not
-- exist", whether the deposit was paid by card, recorded by hand or waived. The loop reads
-- v_competing.display_name, so this selects rr.display_name, as the deployed instance does.

BEGIN;

CREATE OR REPLACE FUNCTION public.check_and_secure_reservation(p_reservation_request_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata
AS $$
DECLARE
  v_request RECORD;
  v_approved_status_id INT;
  v_secured_status_id INT;
  v_cancelled_payment_status_id INT;
  v_pending_payment_status_id INT;
  v_deposit_ok BOOLEAN;
  v_competing RECORD;
  v_secured_display_name TEXT;
BEGIN
  v_approved_status_id := get_status_id('reservation_request', 'approved');
  v_secured_status_id := get_status_id('reservation_request', 'secured');
  v_cancelled_payment_status_id := get_status_id('reservation_payment', 'cancelled');
  v_pending_payment_status_id := get_status_id('reservation_payment', 'pending');

  -- Check reservation is in Approved status
  SELECT * INTO v_request
  FROM reservation_requests
  WHERE id = p_reservation_request_id;

  IF NOT FOUND OR v_request.status_id != v_approved_status_id THEN
    RETURN;  -- Not in Approved status, nothing to do
  END IF;

  -- Check if security deposit is Paid or Waived
  SELECT EXISTS (
    SELECT 1
    FROM reservation_payments rp
    JOIN reservation_payment_types rpt ON rp.payment_type_id = rpt.id
    WHERE rp.reservation_request_id = p_reservation_request_id
      AND rpt.code = 'security_deposit'
      AND rp.status_id IN (
        get_status_id('reservation_payment', 'paid'),
        get_status_id('reservation_payment', 'waived')
      )
  ) INTO v_deposit_ok;

  IF v_deposit_ok THEN
    -- Transition to Secured (fires sync_public_calendar_event, notification, etc.)
    UPDATE reservation_requests
    SET status_id = v_secured_status_id
    WHERE id = p_reservation_request_id;

    -- Get the display name of the newly secured request for audit notes
    v_secured_display_name := COALESCE(v_request.display_name, 'Request #' || p_reservation_request_id);

    -- Cancel security deposit payments on competing Approved requests with
    -- overlapping time slots. This prevents Stripe payments from being initiated
    -- on requests that can no longer win the slot.
    FOR v_competing IN
      SELECT rr.id, rr.display_name, rp.id AS deposit_payment_id
      FROM reservation_requests rr
      JOIN reservation_payments rp ON rp.reservation_request_id = rr.id
      JOIN reservation_payment_types rpt ON rp.payment_type_id = rpt.id
      WHERE rr.status_id = v_approved_status_id
        AND rr.id != p_reservation_request_id
        AND rr.time_slot && v_request.time_slot  -- tstzrange overlap
        AND rpt.code = 'security_deposit'
        AND rp.status_id = v_pending_payment_status_id
    LOOP
      -- Cancel the competing deposit payment
      UPDATE reservation_payments
      SET status_id = v_cancelled_payment_status_id
      WHERE id = v_competing.deposit_payment_id;

      -- Audit note on the competing request explaining why
      PERFORM create_entity_note(
        p_entity_type := 'reservation_requests'::NAME,
        p_entity_id := v_competing.id::TEXT,
        p_content := format(
          '**Security deposit cancelled** - the time slot has been confirmed by another reservation (%s). '
          'This request remains Approved but cannot be secured for this time slot. '
          'Please contact the requestor to reschedule or cancel.',
          v_secured_display_name
        ),
        p_note_type := 'system',
        p_author_id := NULL
      );

      -- Send notification to the competing requestor
      PERFORM create_notification(
        p_user_id := (SELECT requestor_id FROM reservation_requests WHERE id = v_competing.id),
        p_template_name := 'reservation_slot_unavailable',
        p_entity_type := 'reservation_requests',
        p_entity_id := v_competing.id::TEXT,
        p_entity_data := jsonb_build_object(
          'competing_event', v_secured_display_name,
          'event_name', v_competing.display_name
        ),
        p_channels := ARRAY['email']::TEXT[]
      );
    END LOOP;
  END IF;
END;
$$;

COMMIT;
