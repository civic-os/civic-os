-- Deploy civic_os:v0-103-1-drop-upsert-property-metadata-12
-- Requires: v0-103-0-menu-roles-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- v0.103.1 -- Drop the leftover 12-parameter upsert_property_metadata() (issue #317).
--
-- v0.4.0 created a 12-parameter version. v0.19.0 added p_is_recurring with
-- CREATE OR REPLACE, which made a second function instead of replacing it, and
-- v0.28.0 dropped only that 13-parameter version when it created the current
-- 15-parameter one. A call that passes the 12 original arguments matched both
-- and failed with "function upsert_property_metadata(...) is not unique".
-- With the old version gone, such a call resolves to the 15-parameter version,
-- whose last three parameters default to NULL.

BEGIN;

DROP FUNCTION IF EXISTS public.upsert_property_metadata(
  NAME, NAME, TEXT, TEXT, INT, INT, BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN
);

NOTIFY pgrst, 'reload schema';

COMMIT;
