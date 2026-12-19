-- Verify civic_os:v0-92-0-recurring-conflict-rpc

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'metadata' AND table_name = 'entities'
                   AND column_name = 'recurring_conflict_rpc') THEN
    RAISE EXCEPTION 'metadata.entities.recurring_conflict_rpc is missing';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_trigger
                 WHERE tgrelid = 'metadata.entities'::regclass
                   AND tgname = 'check_recurring_conflict_rpc' AND NOT tgisinternal) THEN
    RAISE EXCEPTION 'trigger check_recurring_conflict_rpc on metadata.entities is missing';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'schema_entities'
                   AND column_name = 'recurring_conflict_rpc') THEN
    RAISE EXCEPTION 'public.schema_entities.recurring_conflict_rpc is missing';
  END IF;

  IF to_regprocedure('public.preview_recurring_conflicts(name, name, text, name, timestamptz[])') IS NOT NULL THEN
    RAISE EXCEPTION 'preview_recurring_conflicts() should have been dropped';
  END IF;

  -- Existence only: an integrator may have customized the text, or deleted a locale's row to fall
  -- back to English, so each key needs a row, not all six (the functional test checks all 54).
  IF (SELECT COUNT(DISTINCT source_key) FROM metadata.translations
      WHERE source_type = 'ui'
        AND source_key IN ('series.conflicts_checking', 'series.conflicts_summary', 'series.conflicts_none',
                           'series.conflicts_failed', 'series.conflicts_overlaps', 'series.preview_skip_note', 'series.preview_limit_note',
                           'series.template_help', 'series.template_required_warning',
                         'a11y.opens_new_tab')
        AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps')) <> 10 THEN
    RAISE EXCEPTION 'Expected a translation row for each of the 10 v0.92.0 keys';
  END IF;
END $$;

ROLLBACK;
