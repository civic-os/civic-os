-- Revert civic_os:v0-95-0-record-link-translations from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

DELETE FROM metadata.translations
WHERE source_type = 'constraint_message'
  AND source_key IN ('record_link_duplicate_email', 'record_link_account_has_record');

COMMIT;
