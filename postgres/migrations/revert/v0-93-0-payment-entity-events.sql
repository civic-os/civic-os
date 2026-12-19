-- Revert civic_os:v0-93-0-payment-entity-events from pg
--
-- Drops the event triggers, dispatch, the failure log and its view, the failed-refund notification and
-- metadata.entities.payment_event_rpc (the handler names stored in it are lost; the integrators'
-- handler functions stay). A view column cannot be removed in place, so public.payment_transactions is
-- dropped and re-created as v0-76-9 left it, with its grants. Deletes the payment_refund_failed
-- template and the notifications sent from it.
--
-- An instance that registered a handler and relied on it should restore its previous sync first (for
-- the Mott Park example, sync_reservation_payment_status_trigger).

BEGIN;

-- 6. Failed refund email
DROP TRIGGER refund_failed_notification_on_insert ON payments.refunds;
DROP TRIGGER refund_failed_notification ON payments.refunds;
DROP FUNCTION payments.notify_refund_failed();
DELETE FROM metadata.notifications WHERE template_name = 'payment_refund_failed';
DELETE FROM metadata.notification_templates WHERE name = 'payment_refund_failed';

-- 5. public.payment_transactions as v0-76-9 left it
DROP VIEW public.payment_transactions;

CREATE VIEW public.payment_transactions
WITH (security_barrier = true) AS
SELECT t.id,
    t.user_id,
    u.display_name AS user_display_name,
    u.full_name AS user_full_name,
    u.email AS user_email,
    t.amount,
    t.processing_fee,
    t.total_amount,
    t.max_refundable,
    t.fee_percent,
    t.fee_flat_cents,
    t.fee_refundable,
    t.currency,
    t.status,
    t.provider_payment_id,
    COALESCE(r_agg.total_refunded, 0::numeric) AS total_refunded,
    COALESCE(r_agg.refund_count, 0::bigint) AS refund_count,
    COALESCE(r_agg.pending_count, 0::bigint) AS pending_refund_count,
        CASE
            WHEN r_agg.total_refunded >= t.max_refundable THEN 'refunded'::text
            WHEN r_agg.total_refunded > 0::numeric THEN 'partially_refunded'::text
            WHEN r_agg.pending_count > 0 THEN 'refund_pending'::text
            ELSE COALESCE(t.status, 'unpaid'::text)
        END AS effective_status,
    t.error_message,
    t.provider,
    t.provider_client_secret,
    t.description,
    t.display_name,
    t.created_at,
    t.updated_at,
    t.entity_type,
    t.entity_id,
    COALESCE(e.display_name, t.entity_type) AS entity_display_name
   FROM payments.transactions t
     LEFT JOIN civic_os_users u ON t.user_id = u.id
     LEFT JOIN entities e ON t.entity_type = e.table_name
     LEFT JOIN LATERAL ( SELECT COALESCE(sum(refunds.amount) FILTER (WHERE refunds.status = 'succeeded'::text), 0::numeric) AS total_refunded,
            count(*) FILTER (WHERE refunds.status = 'succeeded'::text) AS refund_count,
            count(*) FILTER (WHERE refunds.status = 'pending'::text) AS pending_count
           FROM payments.refunds
          WHERE refunds.transaction_id = t.id) r_agg ON true
  WHERE t.user_id = metadata.current_user_id()
     OR metadata.has_permission('payment_transactions', 'read');

GRANT SELECT ON public.payment_transactions TO authenticated, web_anon;

-- 4. Events
DROP TRIGGER entity_event_on_status ON payments.refunds;
DROP TRIGGER entity_event_on_insert ON payments.refunds;
DROP FUNCTION payments.refund_entity_event();
DROP TRIGGER entity_event_on_status ON payments.transactions;
DROP FUNCTION payments.transaction_entity_event();
DROP FUNCTION payments.build_entity_event(TEXT, UUID, UUID);

-- 3. Dispatch
DROP FUNCTION public.dismiss_payment_event_failure(BIGINT);
DROP FUNCTION payments.dispatch_entity_event(JSONB);

-- 2. Failure log
DROP VIEW public.payment_event_failures;
DROP TABLE payments.entity_event_failures;

-- 1. metadata.entities.payment_event_rpc
DROP TRIGGER check_payment_event_rpc ON metadata.entities;
DROP FUNCTION metadata.check_payment_event_rpc();
ALTER TABLE metadata.entities DROP COLUMN payment_event_rpc;

COMMIT;
