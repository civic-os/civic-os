-- Verify civic_os:v0-92-0-series-wizard-translations

DO $$
BEGIN
  -- Existence only: an integrator may have customized the text, or a row may predate this change
  IF (SELECT COUNT(DISTINCT source_key) FROM metadata.translations
      WHERE source_type = 'ui'
        AND source_key IN ('action.next', 'series.series_info', 'series.series_info_short',
                           'series.template', 'series.template_short', 'series.schedule',
                           'series.schedule_short', 'series.preview', 'series.preview_short',
                           'series.entity_type', 'series.select_entity_type', 'series.no_recurring_entities',
                           'series.name', 'series.name_placeholder', 'series.description',
                           'series.description_placeholder', 'series.color', 'series.no_template_fields',
                           'series.template_intro', 'series.first_time_slot', 'series.recurrence_pattern',
                           'series.generating_preview', 'series.first_occurrence', 'series.duration',
                           'series.occurrences', 'series.upcoming_occurrences', 'series.more_occurrences',
                           'series.create', 'series.create_failed')) <> 29 THEN
    RAISE EXCEPTION 'Expected a translation row for each of the 29 wizard keys';
  END IF;
END $$;
