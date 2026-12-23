-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- 36_mpra_payments_report.sql
-- Mott Park: payments collected, as a registered report and a stat card (Civic OS v0.99.0+)
--
-- Creates the VIEW report_payments_collected, registers it as report payments_collected, and adds
-- one stat card to the Reservation Management dashboard. One row per month, quarter and fiscal
-- year, with a row for every period, so a period with no payments reads $0.00:
--   collected        everything paid in the period, refundable security deposits included
--   fees_collected   the same without refundable payment types: the facility and cleaning fees
--
-- What counts: payments marked Paid or Refunded, by payment_date, at paid_amount. The amounts are
-- gross. A refund does not lower them, because reservation_payments records that a payment was
-- refunded but not how much; the refunded amounts are in payment_refunds.
--
-- The Stripe handler and the manual recording RPCs set payment_date and paid_amount. The Edit page
-- lets staff mark a payment Paid without them, so a trigger fills whichever is empty (today, and
-- the amount due); otherwise the report would miss the payment. Rows already Paid without a date
-- or an amount are not changed, because the day they were paid is unknown: they stay out of the
-- report until someone fills them in.
--
-- Both measures stay in PostgreSQL's money type, which PostgREST returns as text ("$1,234.50").
-- A measure registered with format "money" is read as numeric and shown in US dollars unless
-- unit_label names another currency, so none is given here. The app must be v0.102.1 or later
-- (issue #313), which reads the column as numeric; without it the card cannot show the text value.
--
-- The VIEW runs as invoker: row level security on reservation_payments applies, so the totals
-- cover every payment only for roles with reservation_payments:read (editor, manager, admin).
-- Anyone else would sum just the payments on their own reservations.
--
-- Safe to re-run: an existing payments_collected card on the dashboard is left as it is.
-- Requires: 01_ (reservation_payments), 02_ (dashboard), Civic OS v0.99.0 (report registry).

BEGIN;

-- ============================================================================
-- PAYMENT DATE AND AMOUNT
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fill_reservation_payment_paid_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, metadata, pg_temp
AS $$
BEGIN
  IF NEW.status_id = get_status_id('reservation_payment', 'paid') THEN
    NEW.payment_date := COALESCE(NEW.payment_date, (now() AT TIME ZONE 'America/Detroit')::DATE);
    NEW.paid_amount := COALESCE(NEW.paid_amount, NEW.amount);
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.fill_reservation_payment_paid_fields() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_reservation_payments_fill_paid ON public.reservation_payments;
CREATE TRIGGER trg_reservation_payments_fill_paid
  BEFORE INSERT OR UPDATE OF status_id ON public.reservation_payments
  FOR EACH ROW EXECUTE FUNCTION public.fill_reservation_payment_paid_fields();

-- ============================================================================
-- VIEW
-- ============================================================================

CREATE OR REPLACE VIEW public.report_payments_collected
WITH (security_invoker = true) AS
WITH paid AS (
  SELECT p.payment_date, p.paid_amount, t.is_refundable
  FROM public.reservation_payments p
  JOIN public.reservation_payment_types t ON t.id = p.payment_type_id
  JOIN metadata.statuses s ON s.id = p.status_id
  WHERE s.status_key IN ('paid', 'refunded')
    AND p.payment_date IS NOT NULL
    AND p.paid_amount IS NOT NULL
),
buckets AS (
  SELECT * FROM public.report_periods('month', DATE '2024-01-01', CURRENT_DATE)
  UNION ALL
  SELECT * FROM public.report_periods('quarter', DATE '2024-01-01', CURRENT_DATE)
  UNION ALL
  SELECT * FROM public.report_periods('fiscal_year', DATE '2024-01-01', CURRENT_DATE)
)
SELECT b.bucket_kind,
       b.bucket_start,
       COALESCE(SUM(p.paid_amount), 0::money) AS collected,
       COALESCE(SUM(p.paid_amount) FILTER (WHERE NOT p.is_refundable), 0::money) AS fees_collected
FROM buckets b
LEFT JOIN paid p ON p.payment_date >= b.bucket_start AND p.payment_date < b.bucket_end
GROUP BY b.bucket_kind, b.bucket_start;

COMMENT ON VIEW public.report_payments_collected IS
  'Reservation payments collected (gross of refunds), by month, quarter and fiscal year, with and without refundable deposits. Registered as report payments_collected.';

-- Signed-in roles only, like reservation_payments itself
GRANT SELECT ON public.report_payments_collected TO authenticated;

-- ============================================================================
-- REGISTRATION
-- ============================================================================

SELECT public.register_report_view($j${
  "report_key": "payments_collected",
  "view_name": "report_payments_collected",
  "display_name": "Payments collected",
  "description": "Reservation payments collected by period, before refunds",
  "grain_columns": ["bucket_kind", "bucket_start"],
  "period_column": "bucket_start",
  "bucket_kind_column": "bucket_kind",
  "default_bucket_kind": "month",
  "default_comparison": "prior_period",
  "measures": [
    {"measure_key": "collected", "column_name": "collected", "display_name": "Payments collected",
     "additivity": "additive", "trend": "up_is_good", "format": "money"},
    {"measure_key": "fees_collected", "column_name": "fees_collected", "display_name": "Fees collected",
     "additivity": "additive", "trend": "up_is_good", "format": "money"}
  ],
  "axes": []
}$j$::jsonb);

-- ============================================================================
-- DASHBOARD
-- ============================================================================

-- After the dashboard's own widgets
INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, config, sort_order, refresh_interval_seconds)
SELECT d.id,
       'stat_card',
       jsonb_build_object(
         'report', 'payments_collected', 'measure', 'collected',
         'bucket', 'month', 'comparison', 'prior_period',
         'label', 'Payments collected this month'),
       (SELECT COALESCE(MAX(w.sort_order), 0) + 1 FROM metadata.dashboard_widgets w WHERE w.dashboard_id = d.id),
       300
FROM metadata.dashboards d
WHERE d.display_name = 'Reservation Management'
  AND NOT EXISTS (
    SELECT 1 FROM metadata.dashboard_widgets w
    WHERE w.dashboard_id = d.id
      AND w.widget_type = 'stat_card'
      AND w.config ->> 'report' = 'payments_collected'
  );

-- ============================================================================
-- SCHEMA DECISION
-- ============================================================================

INSERT INTO metadata.schema_decisions (title, decision, rationale, entity_types)
SELECT
  'Report payments collected through the report registry',
  'A security_invoker VIEW, report_payments_collected, sums paid_amount by payment_date for Paid '
  'and Refunded payments per month, quarter and fiscal year, with a second measure that leaves '
  'out refundable payment types. It is registered as report payments_collected, and the '
  'Reservation Management dashboard shows this month in a stat card. A trigger fills an empty '
  'payment_date (today) and paid_amount (the amount due) when a payment becomes Paid.',
  'Managers want to see what came in without exporting payments. The amounts are gross because '
  'reservation_payments records that a payment was refunded, not how much, so a net figure would '
  'be wrong for partial refunds. Security deposits are held rather than earned, so fees have '
  'their own measure. The measures keep the money type of the columns they sum, and an invoker '
  'VIEW keeps payment RLS in force. The Edit page can mark a payment Paid without a date or an '
  'amount, which the report cannot place in a month, so they are stored at that moment: a date '
  'derived later, from updated_at, would move with every edit.',
  ARRAY['reservation_payments', 'reservation_payment_types']::NAME[]
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions WHERE title = 'Report payments collected through the report registry'
);

NOTIFY pgrst, 'reload schema';

COMMIT;
