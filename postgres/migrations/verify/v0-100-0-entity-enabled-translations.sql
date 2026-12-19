-- Verify civic_os:v0-100-0-entity-enabled-translations on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

SELECT 1 / (CASE WHEN COUNT(*) = 90 THEN 1 ELSE 0 END)
FROM metadata.translations
WHERE source_type = 'ui'
  AND source_key IN (
  'nav.entity_off',
  'entity_management.enabled',
  'a11y.enabled_for',
  'entity_management.enabled_help',
  'entity_management.turned_on',
  'entity_management.turned_off',
  'entity_management.toggle_failed',
  'entity_management.dimension_refused',
  'entity_management.warning_required_reference',
  'entity_management.warning_view_not_enforced',
  'entity_management.warning_no_row_security',
  'entity_management.warning_ungated_policy',
  'entity.unavailable_title',
  'entity.unavailable_message',
  'entity.widget_unavailable_message'
  )
  AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps');

ROLLBACK;
