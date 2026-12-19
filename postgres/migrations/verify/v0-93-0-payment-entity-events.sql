-- Verify civic_os:v0-93-0-payment-entity-events on pg

BEGIN;

DO $$
DECLARE
  v_fn TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'metadata' AND table_name = 'entities'
                   AND column_name = 'payment_event_rpc') THEN
    RAISE EXCEPTION 'metadata.entities.payment_event_rpc is missing';
  END IF;

  IF to_regclass('payments.entity_event_failures') IS NULL THEN
    RAISE EXCEPTION 'payments.entity_event_failures is missing';
  END IF;

  IF to_regprocedure('public.dismiss_payment_event_failure(bigint)') IS NULL
     OR has_function_privilege('public', 'public.dismiss_payment_event_failure(bigint)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.dismiss_payment_event_failure(bigint)', 'EXECUTE') THEN
    RAISE EXCEPTION 'public.dismiss_payment_event_failure(bigint) must exist, executable by authenticated and not PUBLIC';
  END IF;

  FOREACH v_fn IN ARRAY ARRAY[
    'metadata.check_payment_event_rpc()',
    'payments.dispatch_entity_event(jsonb)',
    'payments.build_entity_event(text, uuid, uuid)',
    'payments.transaction_entity_event()',
    'payments.refund_entity_event()',
    'payments.notify_refund_failed()'
  ] LOOP
    IF to_regprocedure(v_fn) IS NULL THEN
      RAISE EXCEPTION 'function % is missing', v_fn;
    END IF;
    IF has_function_privilege('public', v_fn, 'EXECUTE') THEN
      RAISE EXCEPTION 'PUBLIC can execute %', v_fn;
    END IF;
  END LOOP;

  IF (SELECT count(*) FROM pg_trigger
      WHERE NOT tgisinternal AND (
           (tgrelid = 'metadata.entities'::regclass AND tgname = 'check_payment_event_rpc')
        OR (tgrelid = 'payments.transactions'::regclass AND tgname = 'entity_event_on_status')
        OR (tgrelid = 'payments.refunds'::regclass AND tgname IN ('entity_event_on_insert', 'entity_event_on_status', 'refund_failed_notification', 'refund_failed_notification_on_insert')))) <> 6 THEN
    RAISE EXCEPTION 'Expected 6 payment event triggers';
  END IF;

  IF (SELECT count(*) FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'payment_transactions'
        AND column_name IN ('last_refund_failed', 'last_refund_error', 'entity_event_error')) <> 3 THEN
    RAISE EXCEPTION 'public.payment_transactions lacks the failed refund columns';
  END IF;

  IF NOT (SELECT reloptions @> ARRAY['security_barrier=true'] FROM pg_class
          WHERE oid = 'public.payment_transactions'::regclass) THEN
    RAISE EXCEPTION 'public.payment_transactions lost security_barrier';
  END IF;

  IF to_regclass('public.payment_event_failures') IS NULL THEN
    RAISE EXCEPTION 'public.payment_event_failures is missing';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM metadata.notification_templates WHERE name = 'payment_refund_failed') THEN
    RAISE EXCEPTION 'notification template payment_refund_failed is missing';
  END IF;
END $$;

ROLLBACK;
