-- ============================================================================
-- Neighborhood Hub example: tool lending impact report
-- 50: Report registry and stat cards (v0.99.0+)
-- ============================================================================
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- How many people borrowed tools, by month, quarter and fiscal year, overall and
-- per tool category, and the dashboard that shows it:
--
--   public.report_tool_borrowers   invoker VIEW, one row per bucket and category
--                                  plus one all-categories row per bucket
--   report tool_borrowers          registered with register_report_view()
--   "NEH Lending Impact"           dashboard with four stat cards, under the
--                                  Tool Lending heading (sort 60)
--
-- A reservation counts once it was served: its workflow status is approved,
-- checked out, returned or completed. Pending, denied and canceled requests do
-- not count. It counts in the bucket of its reserved_date.
--
-- Borrowers are distinct people, so they do not add up across categories or
-- buckets (non_additive): the all-categories row counts each borrower once, and
-- a borrower of a power drill and a shovel counts once under Power Tools, once
-- under Hand Tools and once in the total. Categories roll up to their ancestors
-- through dimension_closure(), so Hand Tools includes Digging & Soil and Shovels.
-- A borrower count from 1 to 4 is suppressed (NULL, borrowers_suppressed true),
-- so a small category cannot single out a neighbor; reservations are not people
-- and are never suppressed. Every bucket from January 2024 to today has a
-- row for every category and for all categories, so a month with no lending
-- reads 0 rather than no data.
--
-- The VIEW is security_invoker: each caller counts only the reservations RLS lets
-- them read. Staff and admins read all of them; a borrower would see their own.
--
-- Safe to re-run.
--
-- Requires: 10 (dashboards), 45 (dashboard visibility), 46 (menu layout),
--           48 (tool_category dimension), core v0.99.0 (report registry)
-- ============================================================================

BEGIN;

-- ============================================================================
-- REPORT VIEW
-- ============================================================================

CREATE OR REPLACE VIEW public.report_tool_borrowers
WITH (security_invoker = true) AS
WITH served AS (
  -- One row per reserved tool type on a served reservation
  SELECT r.id AS reservation_id, r.borrower_id, r.reserved_date, tt.category_id
  FROM public.tool_reservations r
  JOIN metadata.statuses s ON s.id = r.workflow_status_id
  JOIN public.tool_reservation_tools rt ON rt.tool_reservation_id = r.id
  JOIN public.tool_reservation_tool_items i ON i.tool_reservation_tools_id = rt.id
  JOIN public.tool_types tt ON tt.id = i.tool_type_id
  WHERE s.status_key IN ('approved', 'checked_out', 'returned', 'completed')
),
buckets AS (
  SELECT * FROM public.report_periods('month', DATE '2024-01-01', CURRENT_DATE)
  UNION ALL
  SELECT * FROM public.report_periods('quarter', DATE '2024-01-01', CURRENT_DATE)
  UNION ALL
  SELECT * FROM public.report_periods('fiscal_year', DATE '2024-01-01', CURRENT_DATE)
),
counts AS (
  -- Every bucket, all categories
  SELECT b.bucket_kind, b.bucket_start, NULL::BIGINT AS category_id, TRUE AS all_categories,
         COUNT(DISTINCT sv.borrower_id) AS borrower_count,
         COUNT(DISTINCT sv.reservation_id) AS reservation_count
  FROM buckets b
  LEFT JOIN served sv ON sv.reserved_date >= b.bucket_start AND sv.reserved_date < b.bucket_end
  GROUP BY b.bucket_kind, b.bucket_start
  UNION ALL
  -- Every bucket and category: a category counts its own tools and its descendants'
  SELECT b.bucket_kind, b.bucket_start, tc.id, FALSE,
         COUNT(DISTINCT sv.borrower_id),
         COUNT(DISTINCT sv.reservation_id)
  FROM buckets b
  CROSS JOIN public.tool_categories tc
  LEFT JOIN (served sv JOIN public.dimension_closure('tool_category') c ON c.descendant_id = sv.category_id)
    ON c.ancestor_id = tc.id AND sv.reserved_date >= b.bucket_start AND sv.reserved_date < b.bucket_end
  GROUP BY b.bucket_kind, b.bucket_start, tc.id
)
SELECT bucket_kind,
       bucket_start,
       category_id,
       all_categories,
       CASE WHEN public.report_cell_suppressed(borrower_count) THEN NULL ELSE borrower_count END AS borrowers,
       public.report_cell_suppressed(borrower_count) AS borrowers_suppressed,
       reservation_count AS reservations
FROM counts;

COMMENT ON VIEW public.report_tool_borrowers IS
  'Tool lending report: distinct borrowers (suppressed below the minimum cell size) and served reservations, by month, quarter and fiscal year, per tool category (rolled up to ancestors) and for all categories. Registered as report tool_borrowers.';

GRANT SELECT ON public.report_tool_borrowers TO web_anon, authenticated;

-- ============================================================================
-- REGISTRATION
-- ============================================================================

SELECT public.register_report_view($j${
  "report_key": "tool_borrowers",
  "view_name": "report_tool_borrowers",
  "display_name": "Tool borrowers",
  "description": "People who borrowed tools, and served reservations, by period and tool category",
  "grain_columns": ["bucket_kind", "bucket_start", "category_id", "all_categories"],
  "period_column": "bucket_start",
  "bucket_kind_column": "bucket_kind",
  "default_bucket_kind": "month",
  "default_comparison": "prior_period",
  "measures": [
    {"measure_key": "borrowers", "column_name": "borrowers", "display_name": "Borrowers",
     "additivity": "non_additive", "suppressed_column": "borrowers_suppressed",
     "trend": "up_is_good", "unit_label": "people"},
    {"measure_key": "reservations", "column_name": "reservations", "display_name": "Reservations",
     "additivity": "additive", "trend": "up_is_good", "unit_label": "reservations"}
  ],
  "axes": [
    {"axis_key": "category", "column_name": "category_id", "display_name": "Tool category",
     "dimension_key": "tool_category", "all_values_column": "all_categories"}
  ]
}$j$::jsonb);

-- ============================================================================
-- DASHBOARD
-- ============================================================================

DELETE FROM metadata.dashboard_widgets WHERE dashboard_id IN (
  SELECT id FROM metadata.dashboards WHERE display_name = 'NEH Lending Impact'
);

INSERT INTO metadata.dashboards (display_name, description, sort_order, is_public)
SELECT 'NEH Lending Impact', 'How many neighbors the tool library serves', 40, FALSE
WHERE NOT EXISTS (SELECT 1 FROM metadata.dashboards WHERE display_name = 'NEH Lending Impact');

-- Stat cards name the report, measure and axis by key. The Hand Tools card pins
-- the category axis to that category's id, which differs per instance.
INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, config, sort_order, refresh_interval_seconds)
SELECT d.id, 'stat_card', w.config, w.sort_order, 300
FROM metadata.dashboards d
CROSS JOIN (VALUES
  (jsonb_build_object(
     'report', 'tool_borrowers', 'measure', 'borrowers',
     'bucket', 'month', 'comparison', 'prior_period',
     'label', 'Borrowers this month'), 10),
  (jsonb_build_object(
     'report', 'tool_borrowers', 'measure', 'borrowers',
     'bucket', 'fiscal_year', 'comparison', 'prior_year',
     'label', 'Borrowers this fiscal year'), 20),
  (jsonb_build_object(
     'report', 'tool_borrowers', 'measure', 'borrowers',
     'bucket', 'quarter', 'comparison', 'prior_period',
     'pins', jsonb_build_object('category',
        (SELECT id FROM public.tool_categories WHERE display_name = 'Hand Tools' AND parent_id IS NULL)),
     'label', 'Hand tool borrowers this quarter'), 30),
  (jsonb_build_object(
     'report', 'tool_borrowers', 'measure', 'reservations',
     'bucket', 'month', 'comparison', 'prior_year',
     'label', 'Reservations this month'), 40)
) AS w(config, sort_order)
WHERE d.display_name = 'NEH Lending Impact';

-- Staff and admins see it; it is not public
INSERT INTO metadata.dashboard_roles (dashboard_id, role_id, mode)
SELECT d.id, r.id, 'show'
FROM metadata.dashboards d
JOIN metadata.roles r ON r.role_key IN ('neh_staff', 'neh_admin')
WHERE d.display_name = 'NEH Lending Impact'
ON CONFLICT (dashboard_id, role_id, mode) DO NOTHING;

-- In the menu, under Tool Lending, after NEH Admin (script 47)
INSERT INTO metadata.menu_nodes (node_key, node_kind, dashboard_id, parent_node_key, sort_order)
SELECT 'dashboard:' || d.id, 'dashboard', d.id, 'tool_lending', 60
FROM metadata.dashboards d
WHERE d.display_name = 'NEH Lending Impact'
ON CONFLICT (node_key) DO UPDATE SET
  parent_node_key = EXCLUDED.parent_node_key,
  sort_order = EXCLUDED.sort_order;

-- ============================================================================
-- SCHEMA DECISION
-- ============================================================================

INSERT INTO metadata.schema_decisions (title, decision, rationale, entity_types)
SELECT
  'Report tool borrowers through the report registry',
  'A security_invoker VIEW, report_tool_borrowers, counts distinct borrowers and served '
  'reservations per month, quarter and fiscal year, per tool category rolled up to its '
  'ancestors and for all categories. It is registered as report tool_borrowers, and the NEH '
  'Lending Impact dashboard shows it in stat cards.',
  'Funders ask how many neighbors the tool library serves, not how many tools it lends, so the '
  'measure is distinct people, which cannot be summed across categories or months: the VIEW '
  'counts each total itself. Counts of one to four borrowers are suppressed so a small category '
  'cannot identify a neighbor. Registering the VIEW lets dashboards name the report and measure '
  'by key instead of repeating the query, and an invoker VIEW keeps reservation RLS in force.',
  ARRAY['tool_reservations', 'tool_types', 'tool_categories']::NAME[]
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions WHERE title = 'Report tool borrowers through the report registry'
);

NOTIFY pgrst, 'reload schema';

COMMIT;
