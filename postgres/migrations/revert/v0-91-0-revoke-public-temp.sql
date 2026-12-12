-- Revert civic_os:v0-91-0-revoke-public-temp
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

-- Restores PostgreSQL's default: PUBLIC holds TEMPORARY on the database. The ACL stays explicit rather than
-- NULL, which grants the same privileges as the default.

BEGIN;

DO $$
BEGIN
    EXECUTE format('GRANT TEMPORARY ON DATABASE %I TO PUBLIC', current_database());

    -- A role without grant option on the database gets a WARNING, not an error; fail as deploy does.
    IF NOT has_database_privilege('public', current_database(), 'TEMPORARY') THEN
        RAISE EXCEPTION 'PUBLIC still lacks TEMPORARY on database %: role % could not grant it', current_database(), current_user
            USING HINT = format('Connect as the database owner (%s) or a superuser and run: GRANT TEMPORARY ON DATABASE %I TO PUBLIC; then revert again.',
                                (SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = current_database()),
                                current_database());
    END IF;
END $$;

COMMIT;
