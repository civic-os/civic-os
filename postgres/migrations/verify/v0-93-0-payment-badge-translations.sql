-- Verify civic_os:v0-93-0-payment-badge-translations

DO $$
BEGIN
  -- Existence only: an integrator may have customized the text, or a row may predate this change
  IF (SELECT COUNT(DISTINCT source_key) FROM metadata.translations
      WHERE source_type = 'ui'
        AND source_key IN ('payment.badge.none', 'payment.badge.refunded', 'payment.badge.partial_refund', 'payment.badge.refund_pending', 'payment.badge.refund_failed', 'payment.badge.subject', 'payment.badge.partial_detail', 'payment.badge.full_detail', 'payment.badge.refund_count', 'payment.badge.refund_error', 'a11y.handler_errors')) <> 11 THEN
    RAISE EXCEPTION 'Expected a translation row for each of the 11 payment badge and handler errors keys';
  END IF;
END $$;
