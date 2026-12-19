-- Verify civic_os:v0-96-0-record-invitation-translations on pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

-- the invitation result messages (11 keys) and the landing page strings (16 keys)
-- in the six core locales
SELECT 1 / (CASE WHEN COUNT(*) = 162 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE source_type = 'ui'
  AND (source_key LIKE 'record\_invitations.result.%' OR source_key LIKE 'invite.%')
  AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps');

-- the invitation lifetime label and description
SELECT 1 / (CASE WHEN COUNT(*) = 10 THEN 1 ELSE 0 END) FROM metadata.translations
WHERE source_type = 'instance_config'
  AND source_key IN ('record_invite_ttl_days.display_name', 'record_invite_ttl_days.description')
  AND locale IN ('es', 'fr', 'de', 'ar', 'ps');

ROLLBACK;
