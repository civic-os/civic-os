#!/bin/bash
# =============================================================================
# Functional Test: v0-93-0 payment events
# =============================================================================
# An entity names a handler public.<fn>(jsonb) in metadata.entities.payment_event_rpc; the triggers on
# payments.transactions and payments.refunds send it each payment and refund outcome. This test checks,
# in one rolled-back transaction:
#
#   D1  registration: 22023 for a name with no function public.<name>(jsonb) and for a procedure; a valid
#       function is accepted from the deployment role; an admin JWT and a manager JWT get 42501;
#   D2  payment events: one per status change (succeeded, failed, canceled), none on a repeat or on an
#       update of another column, none for pending;
#   D3  refund events: refund_succeeded with fully_refunded false for a partial refund and true once the
#       base amount is refunded, total_refunded counts this refund; an INSERT already succeeded delivers one;
#   D4  refund failed (by update or recorded failed): one refund_failed event, one payment_refund_failed notification, to the initiator
#       only; last_refund_failed and last_refund_error are set, and a later success clears them;
#   D5  handler error: the status commits, the handler's own writes roll back, a failure row names the
#       handler and error, entity_event_error shows it; a dropped handler is recorded too; a later handled
#       event of the same kind supersedes a failure (payment events for the payment, refund events for the
#       same refund) and no other; an admin dismisses one (42501 for a manager, 22023 when resolved or
#       unknown), and the view keeps the history with who resolved it;
#   D6  no handler, or no entity_type: nothing is delivered or logged;
#   D7  access: payment_event_failures shows rows to admins only; the payer sees last_refund_failed but
#       not the refund or handler error; API roles cannot read payments.entity_event_failures or execute
#       the dispatch functions.
#
# D8 (revert) is covered by test.yml's stepwise revert check, which requires an exact schema round trip.
#
# Cases report through WARNINGs, so every case reports its own result.
#
# Usage:
#   ./tests/functional/payment-entity-events-test.sh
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
EXPECTED_OK=58

set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null >"$OUT" 2>&1 <<'SQL'
BEGIN;

-- Helpers are created before any role switch: API roles cannot create temporary objects.
CREATE FUNCTION pg_temp.expect_error(p_label text, p_sql text, p_state text, p_like text DEFAULT '%') RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RAISE WARNING 'FAIL: % (expected SQLSTATE %, the statement succeeded)', p_label, p_state;
EXCEPTION WHEN OTHERS THEN
  IF SQLSTATE = p_state AND SQLERRM LIKE p_like THEN
    RAISE NOTICE 'ok: % (% %)', p_label, SQLSTATE, SQLERRM;
  ELSE
    RAISE WARNING 'FAIL: % (expected SQLSTATE % like %, got % %)', p_label, p_state, p_like, SQLSTATE, SQLERRM;
  END IF;
END $$;
CREATE FUNCTION pg_temp.expect(p_label text, p_ok boolean) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF COALESCE(p_ok, false) THEN
    RAISE NOTICE 'ok: %', p_label;
  ELSE
    RAISE WARNING 'FAIL: %', p_label;
  END IF;
END $$;
CREATE FUNCTION pg_temp.rows_affected(p_sql text) RETURNS int
LANGUAGE plpgsql AS $$
DECLARE n int;
BEGIN
  EXECUTE p_sql;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_error(text, text, text, text), pg_temp.expect(text, boolean),
  pg_temp.rows_affected(text) TO PUBLIC;

-- ---------------------------------------------------------------------------
-- Fixtures (as the superuser, the deployment role)
-- ---------------------------------------------------------------------------
INSERT INTO metadata.civic_os_users (id, display_name) VALUES
  ('00000000-0000-0000-0000-0000000093a1', 'pee payer'),
  ('00000000-0000-0000-0000-0000000093a2', 'pee refunder');
INSERT INTO metadata.civic_os_users_private (id, display_name, email, first_name, last_name) VALUES
  ('00000000-0000-0000-0000-0000000093a1', 'Pee Payer', 'payer@example.invalid', 'Pee', 'Payer'),
  ('00000000-0000-0000-0000-0000000093a2', 'Pee Refunder', 'refunder@example.invalid', 'Pee', 'Refunder');

CREATE TABLE public.pee_records (id text PRIMARY KEY);
CREATE TABLE public.pee_log (n serial PRIMARY KEY, event jsonb NOT NULL);
CREATE FUNCTION public.pee_handler(p_event jsonb) RETURNS void LANGUAGE sql AS
  $$ INSERT INTO public.pee_log (event) VALUES (p_event) $$;
CREATE FUNCTION public.pee_bad_handler(p_event jsonb) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.pee_log (event) VALUES (p_event);
  RAISE EXCEPTION 'pee handler refused % for %', p_event->>'event', p_event->>'entity_id'
    USING DETAIL = 'pee detail', HINT = 'pee hint';
END $$;
CREATE FUNCTION public.pee_dropped(p_event jsonb) RETURNS void LANGUAGE sql AS $$ SELECT $$;
CREATE PROCEDURE public.pee_proc(p_event jsonb) LANGUAGE sql AS $$ SELECT $$;

INSERT INTO metadata.entities (table_name, display_name) VALUES
  ('pee_records', 'Pee records'), ('pee_quiet', 'Pee quiet');

-- ===========================================================================
-- D1 registration
-- ===========================================================================
SELECT pg_temp.expect_error('D1 a name with no public.<name>(jsonb) is refused',
  $$UPDATE metadata.entities SET payment_event_rpc = 'pee_nope' WHERE table_name = 'pee_records'$$,
  '22023', '%no function public.pee_nope(jsonb)%');
SELECT pg_temp.expect_error('D1 a name with no function is refused on INSERT',
  $$INSERT INTO metadata.entities (table_name, payment_event_rpc) VALUES ('pee_other', 'pee_nope')$$,
  '22023', '%no function%');
SELECT pg_temp.expect_error('D1 a procedure is refused',
  $$UPDATE metadata.entities SET payment_event_rpc = 'pee_proc' WHERE table_name = 'pee_records'$$,
  '22023', '%procedure%');
UPDATE metadata.entities SET payment_event_rpc = 'pee_handler' WHERE table_name = 'pee_records';
SELECT pg_temp.expect('D1 the deployment role registers a valid handler',
  (SELECT payment_event_rpc = 'pee_handler' FROM metadata.entities WHERE table_name = 'pee_records'));

SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["admin"]}', true);
SELECT pg_temp.expect_error('D1 an admin JWT cannot change payment_event_rpc',
  $$UPDATE metadata.entities SET payment_event_rpc = 'pee_bad_handler' WHERE table_name = 'pee_records'$$,
  '42501', '%deployment role%');
SELECT pg_temp.expect_error('D1 an admin JWT cannot clear payment_event_rpc',
  $$UPDATE metadata.entities SET payment_event_rpc = NULL WHERE table_name = 'pee_records'$$,
  '42501', '%deployment role%');
SELECT pg_temp.expect_error('D1 an admin JWT cannot insert an entity with a handler',
  $$INSERT INTO metadata.entities (table_name, payment_event_rpc) VALUES ('pee_admin', 'pee_handler')$$,
  '42501', '%deployment role%');
UPDATE metadata.entities SET description = 'admin edit' WHERE table_name = 'pee_records';
SELECT pg_temp.expect('D1 an admin JWT still edits other entity columns',
  (SELECT description = 'admin edit' FROM metadata.entities WHERE table_name = 'pee_records'));
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["manager"]}', true);
SELECT pg_temp.expect('D1 a manager JWT cannot set payment_event_rpc (RLS matches no row)',
  pg_temp.rows_affected($$UPDATE metadata.entities SET payment_event_rpc = 'pee_handler' WHERE table_name = 'pee_quiet'$$) = 0);
RESET ROLE;
RESET SESSION AUTHORIZATION;
SELECT set_config('request.jwt.claims', '{}', true);

-- ===========================================================================
-- D2 payment events
-- ===========================================================================
INSERT INTO payments.transactions (id, user_id, amount, status, description, entity_type, entity_id) VALUES
  ('93000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000093a1', 100, 'pending', 'pee pay 1', 'pee_records', 'r1'),
  ('93000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000093a1', 40, 'pending', 'pee pay 2', 'pee_records', 'r2'),
  ('93000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-0000000093a1', 40, 'pending', 'pee pay 3', 'pee_records', 'r3');

SELECT pg_temp.expect('D2 inserting pending payments sends nothing', (SELECT count(*) = 0 FROM public.pee_log));

UPDATE payments.transactions SET status = 'succeeded' WHERE id = '93000000-0000-0000-0000-000000000001';
SELECT pg_temp.expect('D2 succeeded sends one payment_succeeded',
  (SELECT count(*) = 1 FROM public.pee_log WHERE event->>'event' = 'payment_succeeded'));
SELECT pg_temp.expect('D2 the event carries version 1 and the payment',
  (SELECT event->>'version' = '1' AND event->>'entity_type' = 'pee_records' AND event->>'entity_id' = 'r1'
      AND event->>'transaction_id' = '93000000-0000-0000-0000-000000000001'
      AND (event->>'amount')::numeric = 100 AND event->>'currency' = 'USD'
      AND event->'refund_id' = 'null'::jsonb AND (event->>'total_refunded')::numeric = 0
      AND (event->>'fully_refunded')::boolean = false AND event ? 'occurred_at'
   FROM public.pee_log WHERE event->>'event' = 'payment_succeeded'));
SELECT pg_temp.expect('D2 the payload has exactly the version 1 keys',
  (SELECT array_agg(k ORDER BY k) = ARRAY['amount','currency','entity_id','entity_type','error_message','event',
     'fully_refunded','max_refundable','occurred_at','refund_amount','refund_id','total_refunded','transaction_id','version']
   FROM public.pee_log, jsonb_object_keys(event) k WHERE event->>'event' = 'payment_succeeded'));

UPDATE payments.transactions SET status = 'succeeded' WHERE id = '93000000-0000-0000-0000-000000000001';
UPDATE payments.transactions SET description = 'pee pay 1 renamed' WHERE id = '93000000-0000-0000-0000-000000000001';
SELECT pg_temp.expect('D2 a repeated status and another column send nothing',
  (SELECT count(*) = 1 FROM public.pee_log));

UPDATE payments.transactions SET status = 'failed', error_message = 'card declined' WHERE id = '93000000-0000-0000-0000-000000000002';
UPDATE payments.transactions SET status = 'canceled' WHERE id = '93000000-0000-0000-0000-000000000003';
SELECT pg_temp.expect('D2 failed sends payment_failed with the payment error',
  (SELECT count(*) = 1 AND bool_and(event->>'error_message' = 'card declined' AND event->>'entity_id' = 'r2')
   FROM public.pee_log WHERE event->>'event' = 'payment_failed'));
SELECT pg_temp.expect('D2 canceled sends payment_canceled',
  (SELECT count(*) = 1 FROM public.pee_log WHERE event->>'event' = 'payment_canceled' AND event->>'entity_id' = 'r3'));
UPDATE payments.transactions SET status = 'succeeded' WHERE id = '93000000-0000-0000-0000-000000000002';
SELECT pg_temp.expect('D2 failed then succeeded sends a second event',
  (SELECT count(*) = 1 FROM public.pee_log WHERE event->>'event' = 'payment_succeeded' AND event->>'entity_id' = 'r2'));

-- ===========================================================================
-- D3 refund events
-- ===========================================================================
TRUNCATE public.pee_log;
INSERT INTO payments.refunds (id, transaction_id, amount, reason, initiated_by, status) VALUES
  ('93100000-0000-0000-0000-000000000001', '93000000-0000-0000-0000-000000000001', 30, 'pee partial refund', '00000000-0000-0000-0000-0000000093a2', 'pending');
SELECT pg_temp.expect('D3 a pending refund sends nothing', (SELECT count(*) = 0 FROM public.pee_log));
UPDATE payments.refunds SET status = 'succeeded' WHERE id = '93100000-0000-0000-0000-000000000001';
SELECT pg_temp.expect('D3 a partial refund sends refund_succeeded, not fully refunded',
  (SELECT count(*) = 1 AND bool_and((event->>'refund_amount')::numeric = 30 AND (event->>'total_refunded')::numeric = 30
      AND (event->>'fully_refunded')::boolean = false AND event->>'refund_id' = '93100000-0000-0000-0000-000000000001')
   FROM public.pee_log WHERE event->>'event' = 'refund_succeeded'));
INSERT INTO payments.refunds (id, transaction_id, amount, reason, initiated_by, status) VALUES
  ('93100000-0000-0000-0000-000000000002', '93000000-0000-0000-0000-000000000001', 70, 'pee rest refunded', '00000000-0000-0000-0000-0000000093a2', 'succeeded');
SELECT pg_temp.expect('D3 an INSERT already succeeded sends one event, fully refunded',
  (SELECT count(*) = 1 AND bool_and((event->>'total_refunded')::numeric = 100 AND (event->>'fully_refunded')::boolean)
   FROM public.pee_log WHERE event->>'refund_id' = '93100000-0000-0000-0000-000000000002'));
UPDATE payments.refunds SET processed_at = now() WHERE id = '93100000-0000-0000-0000-000000000002';
SELECT pg_temp.expect('D3 updating another refund column sends nothing', (SELECT count(*) = 2 FROM public.pee_log));

-- ===========================================================================
-- D4 refund failed
-- ===========================================================================
TRUNCATE public.pee_log;
INSERT INTO payments.refunds (id, transaction_id, amount, reason, initiated_by, status, created_at) VALUES
  ('93100000-0000-0000-0000-000000000003', '93000000-0000-0000-0000-000000000002', 10, 'pee failing refund', '00000000-0000-0000-0000-0000000093a2', 'pending', now() - interval '2 minutes');
UPDATE payments.refunds SET status = 'failed', error_message = 'charge already disputed' WHERE id = '93100000-0000-0000-0000-000000000003';
SELECT pg_temp.expect('D4 a failed refund sends one refund_failed with its error',
  (SELECT count(*) = 1 AND bool_and(event->>'error_message' = 'charge already disputed' AND (event->>'total_refunded')::numeric = 0)
   FROM public.pee_log WHERE event->>'event' = 'refund_failed'));
SELECT pg_temp.expect('D4 one payment_refund_failed notification, to the initiator',
  (SELECT count(*) = 1 AND bool_and(user_id = '00000000-0000-0000-0000-0000000093a2' AND channels = ARRAY['email']
      AND entity_data->>'error_message' = 'charge already disputed' AND entity_data->>'amount' = '$10.00'
      AND entity_data->'payment'->>'description' = 'pee pay 2')
   FROM metadata.notifications WHERE template_name = 'payment_refund_failed'
     AND entity_id = '93100000-0000-0000-0000-000000000003'));
INSERT INTO payments.refunds (id, transaction_id, amount, reason, initiated_by, status, error_message, created_at) VALUES
  ('93100000-0000-0000-0000-000000000007', '93000000-0000-0000-0000-000000000002', 10, 'pee refund recorded failed', '00000000-0000-0000-0000-0000000093a2', 'failed', 'card expired', now() - interval '3 minutes');
SELECT pg_temp.expect('D4 a refund inserted already failed sends refund_failed and notifies its initiator',
  (SELECT count(*) = 1 FROM public.pee_log WHERE event->>'event' = 'refund_failed'
     AND event->>'refund_id' = '93100000-0000-0000-0000-000000000007')
  AND (SELECT count(*) = 1 AND bool_and(user_id = '00000000-0000-0000-0000-0000000093a2' AND entity_data->>'error_message' = 'card expired')
   FROM metadata.notifications WHERE template_name = 'payment_refund_failed'
     AND entity_id = '93100000-0000-0000-0000-000000000007'));
SELECT pg_temp.expect('D4 the payer gets no failed-refund notification',
  (SELECT count(*) = 0 FROM metadata.notifications
   WHERE template_name = 'payment_refund_failed' AND user_id = '00000000-0000-0000-0000-0000000093a1'));

-- ===========================================================================
-- D5 handler error
-- ===========================================================================
UPDATE metadata.entities SET payment_event_rpc = 'pee_bad_handler' WHERE table_name = 'pee_records';
TRUNCATE public.pee_log;
INSERT INTO payments.transactions (id, user_id, amount, status, description, entity_type, entity_id) VALUES
  ('93000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-0000000093a1', 25, 'pending', 'pee pay 4', 'pee_records', 'r4');
UPDATE payments.transactions SET status = 'succeeded' WHERE id = '93000000-0000-0000-0000-000000000004';
SELECT pg_temp.expect('D5 the payment status commits despite the handler error',
  (SELECT status = 'succeeded' FROM payments.transactions WHERE id = '93000000-0000-0000-0000-000000000004'));
SELECT pg_temp.expect('D5 the handler''s own writes roll back', (SELECT count(*) = 0 FROM public.pee_log));
SELECT pg_temp.expect('D5 a failure row names the event, handler and error',
  (SELECT count(*) = 1 AND bool_and(event = 'payment_succeeded' AND handler = 'pee_bad_handler'
      AND entity_type = 'pee_records' AND entity_id = 'r4' AND refund_id IS NULL AND resolved_at IS NULL
      AND error_message = 'pee handler refused payment_succeeded for r4'
      AND error_detail LIKE 'SQLSTATE P0001%' AND error_detail LIKE '%DETAIL: pee detail%' AND error_detail LIKE '%HINT: pee hint%')
   FROM payments.entity_event_failures WHERE transaction_id = '93000000-0000-0000-0000-000000000004'));

INSERT INTO payments.refunds (id, transaction_id, amount, reason, initiated_by, status) VALUES
  ('93100000-0000-0000-0000-000000000004', '93000000-0000-0000-0000-000000000004', 5, 'pee refund on bad handler', '00000000-0000-0000-0000-0000000093a2', 'pending');
UPDATE payments.refunds SET status = 'succeeded' WHERE id = '93100000-0000-0000-0000-000000000004';
SELECT pg_temp.expect('D5 the refund status commits and its failure names the refund',
  (SELECT r.status = 'succeeded' AND EXISTS (SELECT 1 FROM payments.entity_event_failures f
     WHERE f.refund_id = r.id AND f.event = 'refund_succeeded')
   FROM payments.refunds r WHERE r.id = '93100000-0000-0000-0000-000000000004'));

UPDATE metadata.entities SET payment_event_rpc = 'pee_dropped' WHERE table_name = 'pee_records';
DROP FUNCTION public.pee_dropped(jsonb);
INSERT INTO payments.transactions (id, user_id, amount, status, description, entity_type, entity_id) VALUES
  ('93000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-0000000093a1', 25, 'pending', 'pee pay 5', 'pee_records', 'r5');
UPDATE payments.transactions SET status = 'succeeded' WHERE id = '93000000-0000-0000-0000-000000000005';
SELECT pg_temp.expect('D5 a dropped handler is recorded, the status still commits',
  (SELECT t.status = 'succeeded' AND EXISTS (SELECT 1 FROM payments.entity_event_failures f
     WHERE f.transaction_id = t.id AND f.handler = 'pee_dropped' AND f.error_detail LIKE 'SQLSTATE 42883%')
   FROM payments.transactions t WHERE t.id = '93000000-0000-0000-0000-000000000005'));

-- ===========================================================================
-- D7 access (before D5's failures are resolved)
-- ===========================================================================
SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["admin"]}', true);
SELECT pg_temp.expect('D7 an admin reads payment_event_failures',
  (SELECT count(*) = 3 FROM public.payment_event_failures WHERE entity_type = 'pee_records'));
SELECT pg_temp.expect('D7 an admin sees entity_event_error on the payment',
  (SELECT entity_event_error = 'pee handler refused refund_succeeded for r4'
   FROM public.payment_transactions WHERE id = '93000000-0000-0000-0000-000000000004'));
SELECT pg_temp.expect('D7 an admin sees last_refund_failed and its error',
  (SELECT last_refund_failed AND last_refund_error = 'charge already disputed'
   FROM public.payment_transactions WHERE id = '93000000-0000-0000-0000-000000000002'));
SELECT pg_temp.expect('D7 a payment without refunds is not marked failed',
  (SELECT NOT last_refund_failed AND last_refund_error IS NULL
   FROM public.payment_transactions WHERE id = '93000000-0000-0000-0000-000000000003'));
SELECT pg_temp.expect_error('D7 authenticated cannot read payments.entity_event_failures',
  $$SELECT 1 FROM payments.entity_event_failures$$, '42501');
SELECT pg_temp.expect_error('D7 authenticated cannot call dispatch_entity_event',
  $$SELECT payments.dispatch_entity_event('{}'::jsonb)$$, '42501');

SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["manager"]}', true);
SELECT pg_temp.expect('D7 a manager reads no payment_event_failures',
  (SELECT count(*) = 0 FROM public.payment_event_failures));

SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a1","role":"authenticated","roles":["user"]}', true);
SELECT pg_temp.expect('D7 the payer sees their own payments only',
  (SELECT count(*) = 5 AND bool_and(user_id = '00000000-0000-0000-0000-0000000093a1') FROM public.payment_transactions));
SELECT pg_temp.expect('D7 the payer sees last_refund_failed but not the refund error',
  (SELECT last_refund_failed AND last_refund_error IS NULL
   FROM public.payment_transactions WHERE id = '93000000-0000-0000-0000-000000000002'));
SELECT pg_temp.expect('D7 the payer does not see the handler error',
  (SELECT entity_event_error IS NULL FROM public.payment_transactions WHERE id = '93000000-0000-0000-0000-000000000004'));
SELECT pg_temp.expect('D7 the payer reads no payment_event_failures',
  (SELECT count(*) = 0 FROM public.payment_event_failures));
RESET ROLE;

SET LOCAL ROLE web_anon;
SELECT set_config('request.jwt.claims', '{}', true);
SELECT pg_temp.expect_error('D7 anonymous cannot read payment_event_failures',
  $$SELECT 1 FROM public.payment_event_failures$$, '42501');
RESET ROLE;
RESET SESSION AUTHORIZATION;

-- ===========================================================================
-- D5 (continued) resolution: superseded by a later event of the same kind, or dismissed by an admin
-- ===========================================================================
UPDATE metadata.entities SET payment_event_rpc = 'pee_handler' WHERE table_name = 'pee_records';
-- A handled event for another refund resolves nothing: tx 4 still has a payment and a refund 4 failure.
INSERT INTO payments.refunds (id, transaction_id, amount, reason, initiated_by, status) VALUES
  ('93100000-0000-0000-0000-000000000005', '93000000-0000-0000-0000-000000000004', 5, 'pee refund on good handler', '00000000-0000-0000-0000-0000000093a2', 'succeeded');
SELECT pg_temp.expect('D5 a handled event for another refund leaves the payment''s failures unresolved',
  (SELECT count(*) = 2 AND bool_and(resolved_at IS NULL) FROM payments.entity_event_failures
   WHERE transaction_id = '93000000-0000-0000-0000-000000000004'));
-- A later event for the same refund supersedes that refund's failure only.
UPDATE payments.refunds SET status = 'failed', error_message = 'pee reversed' WHERE id = '93100000-0000-0000-0000-000000000004';
SELECT pg_temp.expect('D5 a handled event for the same refund supersedes its failure only',
  (SELECT count(*) = 2 AND bool_and(CASE WHEN refund_id IS NULL THEN resolved_at IS NULL AND resolution IS NULL
                        ELSE resolved_at IS NOT NULL AND resolution = 'superseded' AND resolved_by_event = 'refund_failed' AND resolved_by IS NULL END)
   FROM payments.entity_event_failures WHERE transaction_id = '93000000-0000-0000-0000-000000000004'));
-- A payment event supersedes the payment's failure (here a redelivered payment_succeeded).
UPDATE payments.transactions SET status = 'pending' WHERE id = '93000000-0000-0000-0000-000000000005';
UPDATE payments.transactions SET status = 'succeeded' WHERE id = '93000000-0000-0000-0000-000000000005';
SELECT pg_temp.expect('D5 a handled payment event supersedes the payment''s failure',
  (SELECT count(*) = 1 AND bool_and(resolution = 'superseded' AND resolved_by_event = 'payment_succeeded' AND resolved_at IS NOT NULL)
   FROM payments.entity_event_failures WHERE transaction_id = '93000000-0000-0000-0000-000000000005'));

SET LOCAL SESSION AUTHORIZATION authenticator;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["admin"]}', true);
SELECT pg_temp.expect('D5 entity_event_error shows the payment''s remaining failure',
  (SELECT entity_event_error = 'pee handler refused payment_succeeded for r4'
   FROM public.payment_transactions WHERE id = '93000000-0000-0000-0000-000000000004'));
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["manager"]}', true);
SELECT pg_temp.expect_error('D5 a manager cannot dismiss a failure',
  $$SELECT public.dismiss_payment_event_failure(1)$$, '42501');
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["admin"]}', true);
SELECT public.dismiss_payment_event_failure((SELECT id FROM public.payment_event_failures
  WHERE transaction_id = '93000000-0000-0000-0000-000000000004' AND refund_id IS NULL));
SELECT pg_temp.expect('D5 an admin dismisses a failure, which records who and when',
  (SELECT count(*) = 1 AND bool_and(resolution = 'dismissed' AND resolved_at IS NOT NULL AND resolved_by_event IS NULL
      AND resolved_by = '00000000-0000-0000-0000-0000000093a2' AND resolved_by_name = 'pee refunder')
   FROM public.payment_event_failures WHERE transaction_id = '93000000-0000-0000-0000-000000000004' AND refund_id IS NULL));
SELECT pg_temp.expect_error('D5 a resolved failure cannot be dismissed again',
  $$SELECT public.dismiss_payment_event_failure((SELECT id FROM public.payment_event_failures
      WHERE transaction_id = '93000000-0000-0000-0000-000000000004' AND refund_id IS NULL))$$, '22023');
SELECT pg_temp.expect_error('D5 an unknown failure cannot be dismissed',
  $$SELECT public.dismiss_payment_event_failure(-1)$$, '22023');
SELECT pg_temp.expect('D5 entity_event_error clears once every failure is resolved, and the history stays',
  (SELECT entity_event_error IS NULL FROM public.payment_transactions WHERE id = '93000000-0000-0000-0000-000000000004')
  AND (SELECT count(*) = 2 FROM public.payment_event_failures WHERE transaction_id = '93000000-0000-0000-0000-000000000004'));
RESET ROLE;
RESET SESSION AUTHORIZATION;

-- ===========================================================================
-- D4 (continued) a later successful refund clears the failed flags
-- ===========================================================================
INSERT INTO payments.refunds (id, transaction_id, amount, reason, initiated_by, status) VALUES
  ('93100000-0000-0000-0000-000000000006', '93000000-0000-0000-0000-000000000002', 10, 'pee retried refund', '00000000-0000-0000-0000-0000000093a2', 'pending');
UPDATE payments.refunds SET status = 'succeeded' WHERE id = '93100000-0000-0000-0000-000000000006';
SELECT set_config('request.jwt.claims',
  '{"sub":"00000000-0000-0000-0000-0000000093a2","role":"authenticated","roles":["admin"]}', true);
SELECT pg_temp.expect('D4 a later success clears last_refund_failed and last_refund_error',
  (SELECT NOT t.last_refund_failed AND t.last_refund_error IS NULL
   FROM public.payment_transactions t WHERE t.id = '93000000-0000-0000-0000-000000000002'));
SELECT pg_temp.expect('D4 a refund that succeeds sends no failure notification',
  (SELECT count(*) = 0 FROM metadata.notifications WHERE template_name = 'payment_refund_failed'
     AND entity_id = '93100000-0000-0000-0000-000000000006'));
SELECT set_config('request.jwt.claims', '{}', true);

-- ===========================================================================
-- D6 no handler, or no entity
-- ===========================================================================
TRUNCATE public.pee_log;
INSERT INTO payments.transactions (id, user_id, amount, status, description, entity_type, entity_id) VALUES
  ('93000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-0000000093a1', 12, 'pending', 'pee quiet', 'pee_quiet', 'q1'),
  ('93000000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-0000000093a1', 12, 'pending', 'pee unknown', 'pee_unregistered', 'u1'),
  ('93000000-0000-0000-0000-000000000008', '00000000-0000-0000-0000-0000000093a1', 12, 'pending', 'pee no entity', NULL, NULL);
UPDATE payments.transactions SET status = 'succeeded'
 WHERE id IN ('93000000-0000-0000-0000-000000000006', '93000000-0000-0000-0000-000000000007', '93000000-0000-0000-0000-000000000008');
INSERT INTO payments.refunds (transaction_id, amount, reason, initiated_by, status) VALUES
  ('93000000-0000-0000-0000-000000000006', 2, 'pee quiet refund', '00000000-0000-0000-0000-0000000093a2', 'succeeded'),
  ('93000000-0000-0000-0000-000000000008', 2, 'pee no entity refund', '00000000-0000-0000-0000-0000000093a2', 'succeeded');
SELECT pg_temp.expect('D6 an entity without a handler, an unregistered entity and no entity are all quiet',
  (SELECT count(*) = 0 FROM public.pee_log));
SELECT pg_temp.expect('D6 no failure rows without a handler',
  (SELECT count(*) = 0 FROM payments.entity_event_failures
   WHERE transaction_id IN ('93000000-0000-0000-0000-000000000006', '93000000-0000-0000-0000-000000000007', '93000000-0000-0000-0000-000000000008')));

-- ===========================================================================
-- Function security
-- ===========================================================================
SELECT pg_temp.expect('PUBLIC cannot execute the payment event functions',
  NOT has_function_privilege('public', 'payments.dispatch_entity_event(jsonb)', 'EXECUTE')
  AND NOT has_function_privilege('public', 'payments.build_entity_event(text, uuid, uuid)', 'EXECUTE')
  AND NOT has_function_privilege('public', 'payments.notify_refund_failed()', 'EXECUTE')
  AND NOT has_function_privilege('public', 'metadata.check_payment_event_rpc()', 'EXECUTE')
  AND NOT has_function_privilege('public', 'public.dismiss_payment_event_failure(bigint)', 'EXECUTE')
  AND NOT has_function_privilege('web_anon', 'public.dismiss_payment_event_failure(bigint)', 'EXECUTE'));
SELECT pg_temp.expect('payment_event_failures is a security_barrier view granted to authenticated only',
  (SELECT reloptions @> ARRAY['security_barrier=true'] FROM pg_class WHERE oid = 'public.payment_event_failures'::regclass)
  AND has_table_privilege('authenticated', 'public.payment_event_failures', 'SELECT')
  AND NOT has_table_privilege('web_anon', 'public.payment_event_failures', 'SELECT'));
SELECT pg_temp.expect('payment_transactions keeps security_barrier and its grants',
  (SELECT reloptions @> ARRAY['security_barrier=true'] FROM pg_class WHERE oid = 'public.payment_transactions'::regclass)
  AND has_table_privilege('authenticated', 'public.payment_transactions', 'SELECT')
  AND has_table_privilege('web_anon', 'public.payment_transactions', 'SELECT'));

ROLLBACK;
SQL
PSQL_EXIT=$?
set -e

sed -En 's/^(NOTICE|WARNING):  (ok|FAIL): /\2: /p' "$OUT"
if [ "$PSQL_EXIT" -ne 0 ]; then
  echo "FAIL: psql exited $PSQL_EXIT:"
  grep -v '^NOTICE:' "$OUT" | sed 's/^/    /'
  FAILED=1
fi
if grep -q '^WARNING:  FAIL:' "$OUT"; then
  FAILED=1
fi
# The dispatch reports each handler error as a WARNING, which a payment worker log shows.
if grep -q "^WARNING:  payment event payment_succeeded for pee_records/r4: handler pee_bad_handler failed" "$OUT"; then
  echo "ok: D5 a handler error is raised as a WARNING"
else
  echo "FAIL: D5 no WARNING for the handler error"; FAILED=1
fi
if [ "$(grep -c '^NOTICE:  ok:' "$OUT")" -ne "$EXPECTED_OK" ]; then
  echo "FAIL: expected $EXPECTED_OK cases to pass, got $(grep -c '^NOTICE:  ok:' "$OUT")"
  FAILED=1
fi

if [ "$FAILED" -ne 0 ]; then
  echo "v0-93-0 payment entity events: FAILED"
  exit 1
fi
echo "v0-93-0 payment entity events: PASS"
