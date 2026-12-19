-- Verify civic_os:v0-99-0-report-translations on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- the 14 ui keys in the six core locales
SELECT 1 / (CASE WHEN COUNT(*) = 84 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE source_type = 'ui'
  AND source_key IN ('dashboard.stat_card.error', 'dashboard.stat_card.missing', 'dashboard.stat_card.suppressed', 'dashboard.stat_card.empty', 'dashboard.stat_card.compared_to', 'dashboard.stat_card.period_quarter', 'dashboard.stat_card.period_fiscal_year', 'dashboard.stat_card.period_fiscal_years', 'a11y.stat_card.change_up', 'a11y.stat_card.change_down', 'a11y.stat_card.change_flat', 'admin_translations.source_type.report_view', 'admin_translations.source_type.report_view_measure', 'admin_translations.source_type.report_view_axis')
  AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps');

-- the reporting group and its keys in the five other locales
SELECT 1 / (CASE WHEN COUNT(*) = 30 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE (source_type = 'instance_config_group' AND source_key IN ('reporting.display_name', 'reporting.description'))
   OR (source_type = 'instance_config' AND source_key IN ('report_min_cell_size.display_name', 'report_min_cell_size.description', 'fiscal_year_start_month.display_name', 'fiscal_year_start_month.description'));

ROLLBACK;
