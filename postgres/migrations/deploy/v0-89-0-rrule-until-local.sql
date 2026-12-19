-- Deploy civic_os:v0-89-0-rrule-until-local
-- Requires: v0-89-0-recurring-translations
--
-- v0.89.0 -- metadata.modify_rrule_until() writes UNTIL as the end of the given
-- day in the series' local time, with no Z: UNTIL=<D>T235959.
--
-- dtstart is stored zone-less and the worker expands rules in wall-clock time,
-- so UNTIL is read as a wall-clock value too (rrule-go and rrule.js read the Z
-- and no-Z forms alike). Dropping the Z makes the stored rule say what the
-- worker does: it ends at the end of day D where the series is. The app's "ends
-- on" field writes the same form (core untilFromEndDate()).
--
-- RFC 5545 asks for a UTC UNTIL when DTSTART has a zone; Civic OS never exports
-- the rule (iCal feeds export occurrences), so this is an internal convention.
--
-- Shape only: rules already stored keep their text and their meaning. No rows
-- are written.
--
-- SECURITY: the function was created in v0.19.0, before the v0.76.5 default
-- privileges, and kept PUBLIC EXECUTE (CREATE OR REPLACE keeps the ACL). It is
-- a pure string helper, and web_anon has no USAGE on metadata, so nothing was
-- exposed; it is revoked here because its only callers are the definer
-- functions end_series_from_date() and metadata._split_series_from_date().

BEGIN;

CREATE OR REPLACE FUNCTION metadata.modify_rrule_until(p_rrule TEXT, p_until DATE)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_result TEXT;
    v_until_str TEXT;
BEGIN
    -- End of day p_until in the series' wall-clock time (no Z)
    v_until_str := to_char(p_until, 'YYYYMMDD') || 'T235959';

    -- Remove existing UNTIL or COUNT (can't have both)
    v_result := regexp_replace(p_rrule, ';?(UNTIL|COUNT)=[^;]+', '', 'g');

    -- Add new UNTIL
    v_result := v_result || ';UNTIL=' || v_until_str;

    -- Clean up any leading/trailing/duplicate semicolons
    v_result := regexp_replace(v_result, '^;|;$', '', 'g');
    v_result := regexp_replace(v_result, ';;+', ';', 'g');

    RETURN v_result;
END;
$$;

COMMENT ON FUNCTION metadata.modify_rrule_until(TEXT, DATE) IS
    'Modifies an RRULE string to set UNTIL to the end of p_until in the series'' local time
     (UNTIL=YYYYMMDDT235959, no Z). Removes existing COUNT/UNTIL.
     Added in v0.19.0; local UNTIL since v0.89.0.';

REVOKE EXECUTE ON FUNCTION metadata.modify_rrule_until(TEXT, DATE) FROM PUBLIC;

COMMIT;
