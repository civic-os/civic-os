-- Verify civic_os:v0-89-0-recurring-translations
--
-- Row existence only: integrators may edit the text in /admin/translations.

DO $$
BEGIN
  IF (SELECT count(*) FROM metadata.translations
      WHERE source_type = 'ui'
        AND source_key IN ('error.recurrence_rule_unreadable', 'series.template_status_note')
        AND locale IN ('en', 'es', 'ar', 'fr', 'de', 'ps')) <> 12 THEN
    RAISE EXCEPTION 'Expected error.recurrence_rule_unreadable and series.template_status_note for en/es/ar/fr/de/ps';
  END IF;
END $$;
