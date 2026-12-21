-- ============================================================================
-- Neighborhood Hub example: funder summary report pack
-- 51: A report that reads another report, installed behind an interface check (v0.102.0+)
-- ============================================================================
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- The yearly figures a funder asks for, built on the tool_borrowers report (script 50)
-- instead of on the lending tables:
--
--   public.report_lending_fiscal_summary   invoker VIEW over report_tool_borrowers: one row
--                                          per fiscal year, all categories, with borrowers,
--                                          reservations and reservations per borrower
--   report lending_fiscal_summary          registered with register_report_view()
--   "NEH Lending Impact"                   one more stat card (sort 50)
--   module pack:neh_funder_summary         registered last, with the declaration it asserted
--
-- It installs the way a report pack does on an instance its organization has changed:
-- assert_interface() first names the report by its registry key, the VIEW the SQL below
-- reads, that the VIEW runs with the caller's rights, the measures and axis it relies on
-- and the columns and types it reads. If any of that differs, the script stops with
-- 55000 before it changes anything. Older cores stop it too: they raise 22023 for the
-- report element they do not know.
--
-- Reservations per borrower is suppressed whenever borrowers is: with the reservations
-- count beside it, the ratio would give the borrower count back.
--
-- Safe to re-run: the decision and the domain version bump run only on the first install
-- of this version. Re-running script 50 removes this script's stat card; run this one
-- again after it.
--
-- Requires: 50 (tool_borrowers report), core v0.102.0 (report interface elements)
-- ============================================================================

BEGIN;

-- ============================================================================
-- INTERFACE CHECK
-- ============================================================================
-- The declaration is held in a transaction-local setting so the same text goes to
-- assert_interface() and, at the end, register_module(). (A temporary table would
-- need TEMPORARY on the database, which core revokes from PUBLIC since v0.91.0.)

SELECT set_config('neh_funder_summary.interface', $json${
  "template": "neh_funder_summary@1.0.0",
  "elements": [
    { "element": "report", "key": "tool_borrowers", "source": "report_lending_fiscal_summary",
      "view": "report_tool_borrowers", "runs_as": "invoker",
      "measures": ["borrowers", "reservations"], "axes": ["category"],
      "columns": [
        { "name": "bucket_kind",          "type": "text" },
        { "name": "bucket_start",         "type": "date" },
        { "name": "all_categories",       "type": "boolean" },
        { "name": "borrowers",            "type": "bigint" },
        { "name": "borrowers_suppressed", "type": "boolean" },
        { "name": "reservations",         "type": "bigint" } ] },
    { "element": "rpc", "name": "public.register_report_view", "args": ["jsonb"] } ] }
$json$, true);

SELECT public.assert_interface(current_setting('neh_funder_summary.interface')::jsonb);

-- ============================================================================
-- REPORT VIEW
-- ============================================================================

CREATE OR REPLACE VIEW public.report_lending_fiscal_summary
WITH (security_invoker = true) AS
SELECT b.bucket_kind,
       b.bucket_start,
       b.borrowers,
       b.borrowers_suppressed,
       b.reservations,
       CASE WHEN b.borrowers > 0 THEN round(b.reservations::numeric / b.borrowers, 2) END
         AS reservations_per_borrower
FROM public.report_tool_borrowers b
WHERE b.bucket_kind = 'fiscal_year' AND b.all_categories;

COMMENT ON VIEW public.report_lending_fiscal_summary IS
  'Funder summary: borrowers, served reservations and reservations per borrower by fiscal year, all tool categories, read from report tool_borrowers. Registered as report lending_fiscal_summary.';

GRANT SELECT ON public.report_lending_fiscal_summary TO web_anon, authenticated;

-- ============================================================================
-- REGISTRATION
-- ============================================================================

SELECT public.register_report_view($j${
  "report_key": "lending_fiscal_summary",
  "view_name": "report_lending_fiscal_summary",
  "pack_key": "pack:neh_funder_summary",
  "display_name": "Lending fiscal summary",
  "description": "Borrowers, reservations and reservations per borrower by fiscal year",
  "grain_columns": ["bucket_kind", "bucket_start"],
  "period_column": "bucket_start",
  "bucket_kind_column": "bucket_kind",
  "default_bucket_kind": "fiscal_year",
  "default_comparison": "prior_year",
  "measures": [
    {"measure_key": "borrowers", "column_name": "borrowers", "display_name": "Borrowers",
     "additivity": "non_additive", "suppressed_column": "borrowers_suppressed",
     "trend": "up_is_good", "unit_label": "people"},
    {"measure_key": "reservations", "column_name": "reservations", "display_name": "Reservations",
     "additivity": "additive", "trend": "up_is_good", "unit_label": "reservations"},
    {"measure_key": "reservations_per_borrower", "column_name": "reservations_per_borrower",
     "display_name": "Reservations per borrower", "additivity": "non_additive",
     "suppressed_column": "borrowers_suppressed", "trend": "neutral"}
  ]
}$j$::jsonb);

-- ============================================================================
-- DASHBOARD
-- ============================================================================

DELETE FROM metadata.dashboard_widgets
WHERE widget_type = 'stat_card' AND config ->> 'report' = 'lending_fiscal_summary'
  AND dashboard_id IN (SELECT id FROM metadata.dashboards WHERE display_name = 'NEH Lending Impact');

INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, config, sort_order, refresh_interval_seconds)
SELECT d.id, 'stat_card',
       jsonb_build_object(
         'report', 'lending_fiscal_summary', 'measure', 'reservations_per_borrower',
         'bucket', 'fiscal_year', 'comparison', 'prior_year',
         'label', 'Reservations per borrower this fiscal year'),
       50, 300
FROM metadata.dashboards d
WHERE d.display_name = 'NEH Lending Impact';

-- ============================================================================
-- SCHEMA DECISION, DOMAIN VERSION AND MODULE
-- ============================================================================

DO $$
DECLARE
  v_decision INT;
BEGIN
  IF EXISTS (SELECT 1 FROM metadata.modules
             WHERE module_key = 'pack:neh_funder_summary' AND version = '1.0.0') THEN
    RETURN;
  END IF;
  v_decision := public.create_schema_decision(
    p_title        := 'Install the funder summary report pack',
    p_decision     := 'A security_invoker VIEW, report_lending_fiscal_summary, reads report '
                      'tool_borrowers for its fiscal-year, all-categories rows and adds '
                      'reservations per borrower. It is registered as report lending_fiscal_summary '
                      'and shown on the NEH Lending Impact dashboard.',
    p_rationale    := 'Funders ask for yearly totals and how often each neighbor borrows. Reading the '
                      'registered report keeps one definition of a served reservation and of a '
                      'borrower, with its suppression. The install asserts the report by key, its '
                      'VIEW, rights, measures, axis and columns, so a changed report stops it.',
    p_entity_types := ARRAY['tool_reservations']::NAME[],
    p_migration_id := 'neh_funder_summary@1.0.0');
  PERFORM public.bump_domain_version('minor', 'neh_funder_summary@1.0.0', v_decision);
END $$;

SELECT public.register_module('pack:neh_funder_summary', 'Funder summary', '1.0.0',
                              current_setting('neh_funder_summary.interface')::jsonb);

NOTIFY pgrst, 'reload schema';

COMMIT;
