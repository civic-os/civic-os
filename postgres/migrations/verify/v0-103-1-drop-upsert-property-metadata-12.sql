-- Verify civic_os:v0-103-1-drop-upsert-property-metadata-12
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

DO $$
BEGIN
  IF to_regprocedure(
    'public.upsert_property_metadata(name, name, text, text, integer, integer, boolean, boolean, boolean, boolean, boolean, boolean)'
  ) IS NOT NULL THEN
    RAISE EXCEPTION 'the 12-parameter upsert_property_metadata() still exists';
  END IF;

  IF to_regprocedure(
    'public.upsert_property_metadata(name, name, text, text, integer, integer, boolean, boolean, boolean, boolean, boolean, boolean, boolean, name, name)'
  ) IS NULL THEN
    RAISE EXCEPTION 'the 15-parameter upsert_property_metadata() is missing';
  END IF;
END $$;
