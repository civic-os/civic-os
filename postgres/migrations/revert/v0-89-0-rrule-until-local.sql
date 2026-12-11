-- Revert civic_os:v0-89-0-rrule-until-local
--
-- Restores the v0.19.0 body, which writes UNTIL=<D>T235959Z. Rules written
-- without Z in the meantime keep expanding the same: both rrule libraries read
-- the two forms alike.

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
    v_until_str := to_char(p_until, 'YYYYMMDD') || 'T235959Z';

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
    'Modifies an RRULE string to set UNTIL clause. Removes existing COUNT/UNTIL.
     Added in v0.19.0.';

-- The v0.19.0 ACL (PUBLIC EXECUTE)
GRANT EXECUTE ON FUNCTION metadata.modify_rrule_until(TEXT, DATE) TO PUBLIC;

COMMIT;
