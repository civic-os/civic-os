-- Verify civic_os:v0-97-0-file-delete-translations on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- the 13 keys in the six core locales
SELECT 1 / (CASE WHEN COUNT(*) = 78 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE source_type = 'ui'
  AND source_key IN ('file.deleted', 'file.deleted_on', 'file.delete_title', 'file.delete_confirm', 'file.delete_failed', 'file.delete_forbidden', 'file.filter_status', 'file.filter_status_all', 'file.filter_status_active', 'file.filter_status_deleted', 'file.filter_reason', 'file.filter_reason_any', 'a11y.delete_file')
  AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps');

ROLLBACK;
