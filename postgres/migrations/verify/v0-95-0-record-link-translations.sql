-- Verify civic_os:v0-95-0-record-link-translations on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- both messages in the six core locales
SELECT 1 / (CASE WHEN COUNT(*) = 12 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE source_type = 'constraint_message'
  AND source_key IN ('record_link_duplicate_email', 'record_link_account_has_record')
  AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps');

-- the ui strings in the six core locales
SELECT 1 / (CASE WHEN COUNT(*) = 300 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE source_type = 'ui'
  AND (source_key LIKE 'record\_links.%' OR source_key LIKE 'a11y.record\_links.%')
  AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps');

ROLLBACK;
