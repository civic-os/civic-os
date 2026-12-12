-- Verify civic_os:v0-89-0-recurring-translations
--
-- Row existence only: integrators may edit the text in /admin/translations.

DO $$
BEGIN
  IF (SELECT count(*) FROM metadata.translations
      WHERE source_type = 'ui'
        AND source_key IN ('error.recurrence_rule_unreadable', 'series.template_status_note', 'a11y.include_in_template')
        AND locale IN ('en', 'es', 'ar', 'fr', 'de', 'ps')) <> 18 THEN
    RAISE EXCEPTION 'Expected error.recurrence_rule_unreadable, series.template_status_note and a11y.include_in_template for en/es/ar/fr/de/ps';
  END IF;
END $$;
