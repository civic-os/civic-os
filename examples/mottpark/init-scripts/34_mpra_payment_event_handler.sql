-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- 34_mpra_payment_event_handler.sql
-- Mott Park: keep reservation payments in step with card payments and refunds (Civic OS v0.93.0+)
--
-- Core calls the function named in metadata.entities.payment_event_rpc when a payment or refund of
-- the entity succeeds or fails (docs/INTEGRATOR_GUIDE.md, Payment Events). This script moves the
-- example from its own trigger on payments.transactions (sync_reservation_payment_status, last in
-- 26_mpra_secured_status.sql) to that handler, and adds the refunds the trigger never recorded:
--   payment_succeeded  Paid, paid amount, payment date, Credit Card, then the auto-secure check
--   payment_failed /   clear the link on a Pending payment, so the payer can try again
--   payment_canceled
--   refund_succeeded   Paid -> Refunded; a partial refund adds a note with the amounts refunded and
--                      kept. A payment already Refunded (by hand) does not change. The refunded
--                      amount itself is on the payment (the badge and payment_refunds), since
--                      18_mpra_payment_method.sql dropped refund_amount and refund_processed_at.
--   refund_failed      a note with the amount and Stripe's reason, saying so when the payment is
--                      marked Refunded but no card refund has succeeded. The payer reads the notes
--                      on their reservation, so the note gives only Stripe's sentence: the worker
--                      stores it with "(Stripe code: ...)" appended, which the note leaves out;
--                      staff read the full text on /admin/payments and in the failure email.
-- Staff may still mark a payment Refunded by hand (status transition Paid -> Refunded).
-- 04_'s status note ("<type> refunded (<amount>)") now names the amount the card refunds returned
-- ("$100.00 of $150.00"), since the handler marks partial refunds Refunded; before, only staff did.
-- Notes go on the reservation request, the entity with notes enabled.
--
-- The handler runs inside core's dispatch: an error here is logged in payment_event_failures and
-- never blocks the payment status. No SECURITY DEFINER: core's dispatch is a definer function, so
-- the handler already runs with its owner's rights whichever role changed the payment.

BEGIN;

CREATE OR REPLACE FUNCTION public.handle_reservation_payment_event(p_event JSONB)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, metadata, pg_catalog
AS $$
DECLARE
  v_event TEXT := p_event->>'event';
  v_transaction_id UUID := (p_event->>'transaction_id')::UUID;
  v_payment reservation_payments%ROWTYPE;
  v_paid_id INT := get_status_id('reservation_payment', 'paid');
  v_pending_id INT := get_status_id('reservation_payment', 'pending');
  v_refunded_id INT := get_status_id('reservation_payment', 'refunded');
  v_total_refunded NUMERIC := (p_event->>'total_refunded')::NUMERIC;
  v_note TEXT;
  v_reason TEXT;
BEGIN
  SELECT * INTO v_payment
  FROM reservation_payments
  WHERE id = (p_event->>'entity_id')::BIGINT
  FOR UPDATE;

  -- A payment retried after a failure links a new transaction: ignore events of the old one.
  IF NOT FOUND OR v_payment.payment_transaction_id IS DISTINCT FROM v_transaction_id THEN
    RETURN;
  END IF;

  CASE v_event
    WHEN 'payment_succeeded' THEN
      IF v_payment.status_id IS DISTINCT FROM v_paid_id THEN
        UPDATE reservation_payments
        SET status_id = v_paid_id,
            payment_date = (now() AT TIME ZONE 'America/Detroit')::DATE,
            paid_amount = (p_event->>'amount')::NUMERIC::MONEY,
            payment_method_id = get_status_id('payment_method', 'credit_card')
        WHERE id = v_payment.id;

        PERFORM check_and_secure_reservation(v_payment.reservation_request_id);
      END IF;

    WHEN 'payment_failed', 'payment_canceled' THEN
      IF v_payment.status_id = v_pending_id THEN
        UPDATE reservation_payments
        SET payment_transaction_id = NULL
        WHERE id = v_payment.id;
      END IF;

    WHEN 'refund_succeeded' THEN
      IF v_payment.status_id = v_paid_id THEN
        UPDATE reservation_payments
        SET status_id = v_refunded_id
        WHERE id = v_payment.id;

        IF NOT (p_event->>'fully_refunded')::BOOLEAN THEN
          v_note := format(
            '**Partial card refund** for %s: %s refunded of %s, %s kept. The payment is marked Refunded.',
            v_payment.display_name,
            v_total_refunded::MONEY,
            (p_event->>'amount')::NUMERIC::MONEY,
            ((p_event->>'amount')::NUMERIC - v_total_refunded)::MONEY);
        END IF;
      END IF;

    WHEN 'refund_failed' THEN
      -- Stripe's sentence without the worker's "(Stripe code: ...)" suffix, ending in a period.
      v_reason := COALESCE(
        NULLIF(btrim(regexp_replace(p_event->>'error_message', '\s*\(Stripe code: [^)]*\)$', '')), ''),
        'none given');
      IF v_reason !~ '[.!?]$' THEN
        v_reason := v_reason || '.';
      END IF;
      v_note := format(
        '**Card refund failed** for %s: %s refund not made. Reason: %s',
        v_payment.display_name,
        (p_event->>'refund_amount')::NUMERIC::MONEY,
        v_reason);
      IF v_payment.status_id = v_refunded_id AND v_total_refunded = 0 THEN
        v_note := v_note || ' This payment is marked Refunded, but no card refund has succeeded.';
      END IF;

    ELSE
      NULL;
  END CASE;

  IF v_note IS NOT NULL THEN
    PERFORM create_entity_note(
      p_entity_type := 'reservation_requests'::NAME,
      p_entity_id := v_payment.reservation_request_id::TEXT,
      p_content := v_note,
      p_note_type := 'system',
      p_author_id := NULL
    );
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.handle_reservation_payment_event(JSONB) FROM PUBLIC;

COMMENT ON FUNCTION public.handle_reservation_payment_event(JSONB) IS
  'Payment event handler for reservation_payments (metadata.entities.payment_event_rpc): marks card '
  'payments Paid and refunds Refunded, clears a failed payment''s link, and notes partial and failed refunds.';

-- The handler replaces the example's own trigger; with both, a payment would be written twice.
DROP TRIGGER IF EXISTS sync_reservation_payment_status_trigger ON payments.transactions;
DROP FUNCTION IF EXISTS public.sync_reservation_payment_status();

-- 04_mpra_new_features.sql's status note, unchanged but for the Refunded amount: the sum of the
-- payment's succeeded card refunds when it has any, against the card payment's base amount (the
-- event's amount, as in the handler's partial note): "$100.00 of $150.00" for a partial refund.
-- With no card refund (marked by hand) it is the payment amount. The handler's refund_succeeded
-- update runs after the refund row is succeeded, in the same transaction, so the sum includes it.
CREATE OR REPLACE FUNCTION add_payment_status_change_note()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public
AS $$
DECLARE
  v_payment_type TEXT;
  v_note_content TEXT;
  v_actor_name TEXT;
  v_new_status TEXT;
  v_refunded NUMERIC;
  v_charged NUMERIC;
BEGIN
  -- Get payment type name
  SELECT display_name INTO v_payment_type
  FROM reservation_payment_types
  WHERE id = NEW.payment_type_id;

  -- Get actor name
  SELECT display_name INTO v_actor_name
  FROM metadata.civic_os_users
  WHERE id = current_user_id();

  -- Get the new status display name
  SELECT display_name INTO v_new_status
  FROM metadata.statuses
  WHERE id = NEW.status_id;

  -- Build note content based on the status change
  CASE v_new_status
    WHEN 'Paid' THEN
      v_note_content := format('**%s payment received** (%s)', v_payment_type, NEW.amount::TEXT);
    WHEN 'Refunded' THEN
      SELECT sum(r.amount), t.amount INTO v_refunded, v_charged
      FROM payments.transactions t
      JOIN payments.refunds r ON r.transaction_id = t.id AND r.status = 'succeeded'
      WHERE t.id = NEW.payment_transaction_id
      GROUP BY t.amount;

      v_note_content := format('**%s refunded** (%s) by %s', v_payment_type,
        CASE
          WHEN v_refunded IS NULL THEN NEW.amount::TEXT
          WHEN v_refunded >= v_charged THEN v_refunded::MONEY::TEXT
          ELSE format('%s of %s', v_refunded::MONEY::TEXT, v_charged::MONEY::TEXT)
        END,
        COALESCE(v_actor_name, 'System'));
    WHEN 'Waived' THEN
      v_note_content := format('**%s waived** by %s', v_payment_type, COALESCE(v_actor_name, 'System'));
    ELSE
      RETURN NEW; -- Don't create note for other status changes
  END CASE;

  -- Create system note on the parent reservation request
  PERFORM create_entity_note(
    p_entity_type := 'reservation_requests'::NAME,
    p_entity_id := NEW.reservation_request_id::TEXT,
    p_content := v_note_content,
    p_note_type := 'system',
    p_author_id := current_user_id()
  );

  RETURN NEW;
END;
$$;

-- An upsert, so a missing metadata row cannot leave the handler silently unregistered.
INSERT INTO metadata.entities (table_name, payment_event_rpc)
VALUES ('reservation_payments', 'handle_reservation_payment_event')
ON CONFLICT (table_name) DO UPDATE SET payment_event_rpc = EXCLUDED.payment_event_rpc;

-- Causal bindings written by 25_mpra_causal_bindings.sql still name the dropped trigger.
DELETE FROM metadata.property_change_triggers
 WHERE table_name = 'transactions' AND function_name = 'sync_reservation_payment_status';

UPDATE metadata.status_transitions
   SET description = 'Card payment received (handle_reservation_payment_event, the payment event handler) '
                     'or manual recording (record_cash/check/money_order/cashapp_payment RPCs).'
 WHERE entity_type = 'reservation_payment'
   AND from_status_id = get_status_id('reservation_payment', 'pending')
   AND to_status_id = get_status_id('reservation_payment', 'paid');

UPDATE metadata.status_transitions
   SET description = 'Card refund succeeded (handle_reservation_payment_event), or marked by hand when the '
                     'money was returned another way.'
 WHERE entity_type = 'reservation_payment'
   AND from_status_id = get_status_id('reservation_payment', 'paid')
   AND to_status_id = get_status_id('reservation_payment', 'refunded');

-- Direct INSERT (not the create_schema_decision RPC, which requires an admin
-- JWT) because init scripts run without JWT context. Guarded for re-runs.
INSERT INTO metadata.schema_decisions (title, decision, rationale, entity_types)
SELECT
  'Sync reservation payments through the payment event handler',
  'handle_reservation_payment_event() is named in metadata.entities.payment_event_rpc for '
  'reservation_payments. It replaces the sync_reservation_payment_status trigger on '
  'payments.transactions and also records card refunds: a succeeded refund marks a Paid payment '
  'Refunded (a partial refund adds a note with the amount kept), and a failed refund adds a note.',
  'The example''s refund trigger was dropped earlier, so card refunds never reached their payment '
  'records. Core now calls one handler per entity for payment and refund outcomes and logs its '
  'errors without blocking the payment, so the example uses it instead of triggers on core tables. '
  'Partial refunds still mark the payment Refunded, since the payment has no partial state; staff '
  'may still mark a payment Refunded by hand when money is returned another way. The Refunded status '
  'note names the amount the card refunds returned, so a partial refund does not read as a full one. '
  'The failed refund note gives only Stripe''s reason: the payer reads the reservation''s notes.',
  ARRAY['reservation_payments', 'reservation_requests']::NAME[]
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions
  WHERE title = 'Sync reservation payments through the payment event handler'
);

NOTIFY pgrst, 'reload schema';

COMMIT;
