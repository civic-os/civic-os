-- Revert civic_os:v0-94-0-dimension-ancestors from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

BEGIN;

DROP FUNCTION public.dimension_ancestors(TEXT, BIGINT);

NOTIFY pgrst, 'reload schema';

COMMIT;
