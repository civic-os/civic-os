-- Revert civic_os:v0-89-0-recurring-translations

BEGIN;

DELETE FROM metadata.translations
WHERE source_type = 'ui'
  AND source_key IN ('error.recurrence_rule_unreadable')
  AND locale IN ('en', 'es', 'ar', 'fr', 'de', 'ps');

COMMIT;
