-- Verify civic_os:v0-91-0-revoke-public-temp
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

-- Checks only what deploy changed. Whether PUBLIC holds CONNECT is the operator's or the provider's
-- choice (managed databases may revoke it), so it is left to the functional test.
DO $$
BEGIN
  IF has_database_privilege('public', current_database(), 'TEMPORARY') THEN
    RAISE EXCEPTION 'PUBLIC must not hold TEMPORARY on database %', current_database();
  END IF;
END $$;
