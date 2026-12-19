-- Verify civic_os:v0-90-1-map-picker-translations

DO $$
BEGIN
  -- Existence only: an integrator may have customized the text
  IF (SELECT COUNT(*) FROM metadata.translations
      WHERE source_type = 'ui'
        AND source_key IN ('a11y.use_map_center', 'a11y.map_location_set', 'a11y.location_map', 'a11y.map_keyboard_instructions',
                           'a11y.location_unavailable', 'a11y.location_unsupported')
        AND locale IN ('en', 'es', 'fr', 'de', 'ar', 'ps')) <> 36 THEN
    RAISE EXCEPTION 'Expected 6 keys x 6 locales (36 rows)';
  END IF;
END $$;
