-- Deploy civic_os:v0-93-0-payment-entity-events to pg
-- requires: v0-92-1-series-template-remove-keys
--
-- Payment events: tell an entity when its payment or refund succeeds or fails, and make failed refunds
-- visible.
--
--   1. metadata.entities.payment_event_rpc names a handler public.<fn>(jsonb). Only the deployment role
--      (an install script, no JWT) may set it: the handler runs with the payment worker's rights, which
--      an API admin must not be able to borrow. A trigger refuses a name with no such function (22023).
--   2. payments.entity_event_failures records each handler error and how it was resolved: superseded
--      by a later handled event of the same kind, or dismissed by an admin after a repair by hand
--      (dismiss_payment_event_failure). public.payment_event_failures shows them to admins.
--   3. payments.dispatch_entity_event(jsonb) calls the handler inside a subtransaction: a handler error
--      rolls back only the handler's work and is recorded, so the payment or refund status always
--      commits. It never raises.
--   4. Triggers on payments.transactions (succeeded, failed, canceled) and payments.refunds (succeeded,
--      failed) build the version 1 event and dispatch it.
--   5. public.payment_transactions gains last_refund_failed, last_refund_error and entity_event_error.
--   6. A failed refund emails the person who initiated it (template payment_refund_failed).
--
-- See docs/notes/PAYMENT_EVENTS_DESIGN.md.

BEGIN;

-- ============================================================================
-- 1. metadata.entities.payment_event_rpc
-- ============================================================================

ALTER TABLE metadata.entities ADD COLUMN payment_event_rpc NAME;

COMMENT ON COLUMN metadata.entities.payment_event_rpc IS
  'Name of a function public.<name>(jsonb) called with one payment event (payment_succeeded, payment_failed, payment_canceled, refund_succeeded, refund_failed) for this entity''s payments. It runs in the payment worker''s transaction; an error rolls back only the handler and is recorded in payments.entity_event_failures. Set only by the deployment role (install scripts). NULL: no events. See docs/notes/PAYMENT_EVENTS_DESIGN.md.';

CREATE FUNCTION metadata.check_payment_event_rpc()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
DECLARE
  v_proc regprocedure;
  v_kind "char";
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.payment_event_rpc IS NOT DISTINCT FROM OLD.payment_event_rpc THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' AND NEW.payment_event_rpc IS NULL THEN
    RETURN NEW;
  END IF;

  -- The handler runs with the payment worker's rights (a superuser in the shipped compose files), so
  -- naming one is an install-script action, never an API one.
  IF NOT metadata._is_deployer() THEN
    RAISE EXCEPTION 'Only the deployment role can set payment_event_rpc on %', NEW.table_name
      USING ERRCODE = '42501',
            HINT = 'Register the handler in an install script run by the database owner, without a JWT.';
  END IF;

  IF NEW.payment_event_rpc IS NULL THEN
    RETURN NEW;
  END IF;

  v_proc := to_regprocedure(format('public.%I(jsonb)', NEW.payment_event_rpc));
  IF v_proc IS NULL THEN
    RAISE EXCEPTION 'payment_event_rpc %: no function public.%(jsonb)', NEW.payment_event_rpc, NEW.payment_event_rpc
      USING ERRCODE = '22023',
            HINT = 'Create public.<name>(p_event jsonb) first; it receives one payment event.';
  END IF;

  SELECT p.prokind INTO v_kind FROM pg_proc p WHERE p.oid = v_proc;
  IF v_kind <> 'f' THEN
    RAISE EXCEPTION 'payment_event_rpc %: public.%(jsonb) is a procedure or aggregate, not a function', NEW.payment_event_rpc, NEW.payment_event_rpc
      USING ERRCODE = '22023';
  END IF;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.check_payment_event_rpc() FROM PUBLIC;

COMMENT ON FUNCTION metadata.check_payment_event_rpc() IS
  'Trigger on metadata.entities: only the deployment role may change payment_event_rpc (42501), and the name must be a function public.<name>(jsonb) (22023).';

CREATE TRIGGER check_payment_event_rpc
  BEFORE INSERT OR UPDATE OF payment_event_rpc ON metadata.entities
  FOR EACH ROW EXECUTE FUNCTION metadata.check_payment_event_rpc();

-- ============================================================================
-- 2. payments.entity_event_failures and its admin view
-- ============================================================================

CREATE TABLE payments.entity_event_failures (
  id             BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event          TEXT NOT NULL,
  transaction_id UUID NOT NULL REFERENCES payments.transactions(id) ON DELETE CASCADE,
  refund_id      UUID REFERENCES payments.refunds(id) ON DELETE CASCADE,
  entity_type    TEXT NOT NULL,
  entity_id      TEXT,
  handler        NAME NOT NULL,
  error_message  TEXT NOT NULL,
  error_detail   TEXT,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  resolved_at    TIMESTAMPTZ,
  -- superseded: a later event of the same kind (payment_* for the payment, refund_* for the same refund)
  -- was handled without error. dismissed: an admin marked it resolved after repairing the record.
  resolution        TEXT CHECK (resolution IN ('superseded', 'dismissed')),
  resolved_by_event TEXT,
  resolved_by       UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  CONSTRAINT entity_event_failures_resolution_complete CHECK (
    (resolved_at IS NULL AND resolution IS NULL AND resolved_by_event IS NULL AND resolved_by IS NULL)
    OR (resolved_at IS NOT NULL AND resolution = 'superseded' AND resolved_by_event IS NOT NULL AND resolved_by IS NULL)
    OR (resolved_at IS NOT NULL AND resolution = 'dismissed' AND resolved_by_event IS NULL))
);

CREATE INDEX idx_entity_event_failures_transaction
  ON payments.entity_event_failures (transaction_id, created_at DESC);
CREATE INDEX idx_entity_event_failures_refund
  ON payments.entity_event_failures (refund_id) WHERE refund_id IS NOT NULL;
CREATE INDEX idx_entity_event_failures_unresolved
  ON payments.entity_event_failures (created_at DESC) WHERE resolved_at IS NULL;
CREATE INDEX idx_entity_event_failures_resolved_by
  ON payments.entity_event_failures (resolved_by) WHERE resolved_by IS NOT NULL;

-- No API role reaches the payments schema; RLS with no policies keeps it that way if a grant is added.
ALTER TABLE payments.entity_event_failures ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE payments.entity_event_failures IS
  'One row per payment event handler error. The payment or refund status committed; only the handler''s work rolled back. Events are not replayed: a failure is resolved (resolved_at, resolution) when a later event of the same kind is handled without error (superseded; payment_* for the payment, refund_* for the same refund) or when an admin dismisses it after repairing the record (dismissed, resolved_by).';

CREATE VIEW public.payment_event_failures WITH (security_barrier = true) AS
SELECT f.id,
       f.event,
       f.transaction_id,
       f.refund_id,
       f.entity_type,
       f.entity_id,
       f.handler,
       f.error_message,
       f.error_detail,
       f.created_at,
       f.resolved_at,
       f.resolution,
       f.resolved_by_event,
       f.resolved_by,
       u.display_name AS resolved_by_name
FROM payments.entity_event_failures f
LEFT JOIN metadata.civic_os_users u ON u.id = f.resolved_by
WHERE metadata.is_admin();

GRANT SELECT ON public.payment_event_failures TO authenticated;

COMMENT ON VIEW public.payment_event_failures IS
  'Payment event handler errors, for admins only (the view filters per caller: the payments schema is unreachable by API roles).';

-- ============================================================================
-- 3. Dispatch
-- ============================================================================

CREATE FUNCTION payments.dispatch_entity_event(p_event JSONB)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = payments, metadata, public
AS $$
DECLARE
  v_handler NAME;
  v_message TEXT;
  v_detail TEXT;
  v_hint TEXT;
  v_state TEXT;
  v_context TEXT;
BEGIN
  IF p_event->>'entity_type' IS NULL THEN
    RETURN;
  END IF;

  SELECT e.payment_event_rpc INTO v_handler
  FROM metadata.entities e
  WHERE e.table_name = (p_event->>'entity_type')::name;

  IF v_handler IS NULL THEN
    RETURN;
  END IF;

  BEGIN
    EXECUTE format('SELECT public.%I($1)', v_handler) USING p_event;

    -- A handled event supersedes earlier failures of the same kind only: payment events (no refund)
    -- for the payment, refund events for the same refund. A refund note does not mean the payment was
    -- recorded, so it never clears a payment failure.
    UPDATE payments.entity_event_failures
    SET resolved_at = now(),
        resolution = 'superseded',
        resolved_by_event = p_event->>'event'
    WHERE transaction_id = (p_event->>'transaction_id')::uuid
      AND refund_id IS NOT DISTINCT FROM (p_event->>'refund_id')::uuid
      AND resolved_at IS NULL;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT,
                            v_detail = PG_EXCEPTION_DETAIL,
                            v_hint = PG_EXCEPTION_HINT,
                            v_state = RETURNED_SQLSTATE,
                            v_context = PG_EXCEPTION_CONTEXT;
    BEGIN
      INSERT INTO payments.entity_event_failures
        (event, transaction_id, refund_id, entity_type, entity_id, handler, error_message, error_detail)
      VALUES (
        p_event->>'event',
        (p_event->>'transaction_id')::uuid,
        (p_event->>'refund_id')::uuid,
        p_event->>'entity_type',
        p_event->>'entity_id',
        v_handler,
        v_message,
        concat_ws(E'\n',
          'SQLSTATE ' || v_state,
          'DETAIL: ' || nullif(v_detail, ''),
          'HINT: ' || nullif(v_hint, ''),
          'CONTEXT: ' || nullif(v_context, ''))
      );
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'payment event %: could not record the handler error: %', p_event->>'event', SQLERRM;
    END;
    RAISE WARNING 'payment event % for %/%: handler % failed: % (SQLSTATE %)',
      p_event->>'event', p_event->>'entity_type', p_event->>'entity_id', v_handler, v_message, v_state;
  END;
EXCEPTION WHEN OTHERS THEN
  -- Dispatch never blocks a payment or refund status write.
  RAISE WARNING 'payment event %: dispatch failed: %', p_event->>'event', SQLERRM;
END;
$$;

REVOKE EXECUTE ON FUNCTION payments.dispatch_entity_event(JSONB) FROM PUBLIC;

COMMENT ON FUNCTION payments.dispatch_entity_event(JSONB) IS
  'Calls the entity''s payment_event_rpc with one event inside a subtransaction. A handler error rolls back only the handler, is recorded in payments.entity_event_failures and raised as a WARNING; a success resolves earlier failures of the same kind (payment events for the payment, refund events for the same refund). Never raises.';

-- An admin marks a failure resolved after repairing the record by hand. The row stays, with who and when.
CREATE FUNCTION public.dismiss_payment_event_failure(p_failure_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = payments, metadata, public
AS $$
BEGIN
  IF NOT metadata.is_admin() THEN
    RAISE EXCEPTION 'Only admins can dismiss payment event failures' USING ERRCODE = '42501';
  END IF;

  UPDATE payments.entity_event_failures
  SET resolved_at = now(),
      resolution = 'dismissed',
      resolved_by = metadata.current_user_id()
  WHERE id = p_failure_id
    AND resolved_at IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Payment event failure % does not exist or is already resolved', p_failure_id
      USING ERRCODE = '22023';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.dismiss_payment_event_failure(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dismiss_payment_event_failure(BIGINT) TO authenticated;

COMMENT ON FUNCTION public.dismiss_payment_event_failure(BIGINT) IS
  'Admin only: marks an unresolved payment event handler error dismissed (resolution, resolved_by, resolved_at) after the record was repaired by hand. 42501 for non-admins, 22023 when it does not exist or is already resolved.';

-- ============================================================================
-- 4. Events
-- ============================================================================

-- Version 1 of the event. Amounts are numeric dollars. total_refunded counts succeeded refunds, this one
-- included; fully_refunded compares it with the base amount (the processing fee is not counted).
CREATE FUNCTION payments.build_entity_event(p_event TEXT, p_transaction_id UUID, p_refund_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = payments, metadata, public
AS $$
DECLARE
  v_tx payments.transactions%ROWTYPE;
  v_refund payments.refunds%ROWTYPE;
  v_total_refunded NUMERIC;
BEGIN
  SELECT * INTO v_tx FROM payments.transactions WHERE id = p_transaction_id;
  IF p_refund_id IS NOT NULL THEN
    SELECT * INTO v_refund FROM payments.refunds WHERE id = p_refund_id;
  END IF;

  SELECT COALESCE(sum(r.amount), 0) INTO v_total_refunded
  FROM payments.refunds r
  WHERE r.transaction_id = p_transaction_id AND r.status = 'succeeded';

  RETURN jsonb_build_object(
    'version', 1,
    'event', p_event,
    'entity_type', v_tx.entity_type,
    'entity_id', v_tx.entity_id,
    'transaction_id', v_tx.id,
    'refund_id', v_refund.id,
    'amount', v_tx.amount,
    'currency', v_tx.currency,
    'refund_amount', v_refund.amount,
    'total_refunded', v_total_refunded,
    'max_refundable', v_tx.max_refundable,
    'fully_refunded', v_total_refunded >= v_tx.amount,
    'error_message', CASE WHEN p_refund_id IS NULL THEN v_tx.error_message ELSE v_refund.error_message END,
    'occurred_at', now()
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION payments.build_entity_event(TEXT, UUID, UUID) FROM PUBLIC;

COMMENT ON FUNCTION payments.build_entity_event(TEXT, UUID, UUID) IS
  'Builds a version 1 payment event: {version, event, entity_type, entity_id, transaction_id, refund_id, amount, currency, refund_amount, total_refunded, max_refundable, fully_refunded, error_message, occurred_at}.';

CREATE FUNCTION payments.transaction_entity_event()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = payments, metadata, public
AS $$
BEGIN
  IF NEW.entity_type IS NOT NULL THEN
    PERFORM payments.dispatch_entity_event(
      payments.build_entity_event('payment_' || NEW.status, NEW.id, NULL));
  END IF;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION payments.transaction_entity_event() FROM PUBLIC;

COMMENT ON FUNCTION payments.transaction_entity_event() IS
  'Trigger on payments.transactions: sends payment_succeeded, payment_failed or payment_canceled to the entity''s payment_event_rpc.';

CREATE TRIGGER entity_event_on_status
  AFTER UPDATE OF status ON payments.transactions
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status IN ('succeeded', 'failed', 'canceled'))
  EXECUTE FUNCTION payments.transaction_entity_event();

CREATE FUNCTION payments.refund_entity_event()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = payments, metadata, public
AS $$
DECLARE
  v_entity_type TEXT;
BEGIN
  SELECT t.entity_type INTO v_entity_type FROM payments.transactions t WHERE t.id = NEW.transaction_id;
  IF v_entity_type IS NOT NULL THEN
    PERFORM payments.dispatch_entity_event(
      payments.build_entity_event('refund_' || NEW.status, NEW.transaction_id, NEW.id));
  END IF;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION payments.refund_entity_event() FROM PUBLIC;

COMMENT ON FUNCTION payments.refund_entity_event() IS
  'Trigger on payments.refunds: sends refund_succeeded or refund_failed to the entity''s payment_event_rpc.';

CREATE TRIGGER entity_event_on_insert
  AFTER INSERT ON payments.refunds
  FOR EACH ROW
  WHEN (NEW.status IN ('succeeded', 'failed'))
  EXECUTE FUNCTION payments.refund_entity_event();

CREATE TRIGGER entity_event_on_status
  AFTER UPDATE OF status ON payments.refunds
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status IN ('succeeded', 'failed'))
  EXECUTE FUNCTION payments.refund_entity_event();

-- ============================================================================
-- 5. public.payment_transactions: failed refund and handler error columns
-- ============================================================================
-- As v0-76-9 left it, with three columns appended. CREATE OR REPLACE resets view options, so
-- security_barrier is repeated. last_refund_failed: the newest refund failed (a later success clears
-- it), shown to everyone who sees the payment, like the refund totals. last_refund_error: that refund's
-- error, only to refund readers (payers cannot read refunds). entity_event_error: the newest unresolved
-- handler error, only to payment managers.

CREATE OR REPLACE VIEW public.payment_transactions WITH (security_barrier = true) AS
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
       COALESCE(e.display_name, t.entity_type) AS entity_display_name,
       COALESCE(r_last.status = 'failed', false) AS last_refund_failed,
       CASE WHEN r_last.status = 'failed' AND metadata.has_permission('payment_refunds', 'read')
            THEN r_last.error_message END AS last_refund_error,
       CASE WHEN metadata.has_permission('payment_transactions', 'read')
            THEN f_last.error_message END AS entity_event_error
FROM payments.transactions t
LEFT JOIN civic_os_users u ON t.user_id = u.id
LEFT JOIN entities e ON t.entity_type = e.table_name
LEFT JOIN LATERAL (
    SELECT COALESCE(sum(refunds.amount) FILTER (WHERE refunds.status = 'succeeded'::text), 0::numeric) AS total_refunded,
           count(*) FILTER (WHERE refunds.status = 'succeeded'::text) AS refund_count,
           count(*) FILTER (WHERE refunds.status = 'pending'::text) AS pending_count
    FROM payments.refunds
    WHERE refunds.transaction_id = t.id
) r_agg ON true
LEFT JOIN LATERAL (
    SELECT r.status, r.error_message
    FROM payments.refunds r
    WHERE r.transaction_id = t.id
    ORDER BY r.created_at DESC, r.id DESC
    LIMIT 1
) r_last ON true
LEFT JOIN LATERAL (
    SELECT f.error_message
    FROM payments.entity_event_failures f
    WHERE f.transaction_id = t.id AND f.resolved_at IS NULL
    ORDER BY f.created_at DESC, f.id DESC
    LIMIT 1
) f_last ON true
WHERE t.user_id = metadata.current_user_id()
   OR metadata.has_permission('payment_transactions', 'read');

-- ============================================================================
-- 6. Failed refund email to its initiator
-- ============================================================================

INSERT INTO metadata.notification_templates (name, description, entity_type, subject_template, html_template, text_template)
VALUES (
  'payment_refund_failed',
  'Notify the person who initiated a refund that the payment processor refused it',
  'payments.refunds',
  'Refund failed: {{.Entity.payment.description}}',
  '<div style="font-family: sans-serif; max-width: 600px; margin: 0 auto;">
        <h2 style="color: #dc2626;">Refund Failed</h2>
        <p>The payment processor did not refund this payment. No money was returned.</p>
        <table style="width: 100%; border-collapse: collapse; margin: 12px 0;">
            <tr>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;"><strong>Payment:</strong></td>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;">{{.Entity.payment.description}}</td>
            </tr>
            <tr>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;"><strong>Amount Paid:</strong></td>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;">{{.Entity.payment.display_name}}</td>
            </tr>
            <tr>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;"><strong>Refund Requested:</strong></td>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;">{{.Entity.amount}}</td>
            </tr>
            <tr>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;"><strong>Reason:</strong></td>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;">{{.Entity.reason}}</td>
            </tr>
            <tr>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;"><strong>Error:</strong></td>
                <td style="padding: 8px; border-bottom: 1px solid #e5e7eb;">{{.Entity.error_message}}</td>
            </tr>
        </table>
        <p><a href="{{.Metadata.site_url}}/admin/payments" style="color: #2563eb;">Open Payments</a> to review the payment and try the refund again.</p>
    </div>',
  'Refund Failed

The payment processor did not refund this payment. No money was returned.

Payment: {{.Entity.payment.description}}
Amount Paid: {{.Entity.payment.display_name}}
Refund Requested: {{.Entity.amount}}
Reason: {{.Entity.reason}}
Error: {{.Entity.error_message}}

Review the payment and try the refund again: {{.Metadata.site_url}}/admin/payments'
)
ON CONFLICT (name) DO NOTHING;

CREATE FUNCTION payments.notify_refund_failed()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = payments, metadata, public
AS $$
DECLARE
  v_tx payments.transactions%ROWTYPE;
BEGIN
  SELECT * INTO v_tx FROM payments.transactions WHERE id = NEW.transaction_id;

  -- A notification problem must not roll back the refund's failed status.
  BEGIN
    PERFORM public.create_notification(
      p_user_id := NEW.initiated_by,
      p_template_name := 'payment_refund_failed',
      p_entity_type := 'payments.refunds',
      p_entity_id := NEW.id::text,
      p_entity_data := jsonb_build_object(
        'id', NEW.id,
        'amount', '$' || to_char(NEW.amount, 'FM999,999,990.00'),
        'reason', NEW.reason,
        'error_message', COALESCE(NEW.error_message, 'No error message from the payment processor'),
        'payment', jsonb_build_object(
          'id', v_tx.id,
          'description', COALESCE(v_tx.description, 'Payment'),
          'display_name', v_tx.display_name,
          'entity_type', v_tx.entity_type,
          'entity_id', v_tx.entity_id
        )
      ),
      p_channels := ARRAY['email']
    );
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'refund %: could not notify its initiator of the failure: %', NEW.id, SQLERRM;
  END;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION payments.notify_refund_failed() FROM PUBLIC;

COMMENT ON FUNCTION payments.notify_refund_failed() IS
  'Trigger on payments.refunds: emails the refund''s initiator (template payment_refund_failed) when the refund fails. Never blocks the status write.';

CREATE TRIGGER refund_failed_notification
  AFTER UPDATE OF status ON payments.refunds
  FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'failed')
  EXECUTE FUNCTION payments.notify_refund_failed();

-- A refund recorded already failed (as entity_event_on_insert sends it) notifies too.
CREATE TRIGGER refund_failed_notification_on_insert
  AFTER INSERT ON payments.refunds
  FOR EACH ROW
  WHEN (NEW.status = 'failed')
  EXECUTE FUNCTION payments.notify_refund_failed();

COMMIT;
