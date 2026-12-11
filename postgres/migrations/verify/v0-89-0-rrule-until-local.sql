-- Verify civic_os:v0-89-0-rrule-until-local

DO $$
DECLARE
    v_out TEXT := metadata.modify_rrule_until('FREQ=WEEKLY;BYDAY=TU;COUNT=10', DATE '2027-04-20');
BEGIN
    IF v_out IS DISTINCT FROM 'FREQ=WEEKLY;BYDAY=TU;UNTIL=20270420T235959' THEN
        RAISE EXCEPTION 'modify_rrule_until wrote %, expected FREQ=WEEKLY;BYDAY=TU;UNTIL=20270420T235959', v_out;
    END IF;
    IF has_function_privilege('web_anon', 'metadata.modify_rrule_until(text, date)', 'EXECUTE') THEN
        RAISE EXCEPTION 'web_anon must not execute metadata.modify_rrule_until';
    END IF;
END $$;
