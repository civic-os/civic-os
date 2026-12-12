-- Verify civic_os:v0-90-0-guided-form-setup-errors on pg

BEGIN;

-- none of the five setup functions catches errors or returns success = false any more
SELECT 1 / (CASE WHEN COUNT(*) = 5 THEN 1 ELSE 0 END)
FROM pg_proc
WHERE oid IN (
    'public.register_guided_form(name,name,text,name,varchar,text,boolean,name,name)'::regprocedure,
    'public.add_guided_form_step(name,name,varchar,int,name,name,text,boolean)'::regprocedure,
    'public.add_guided_form_step_condition(name,name,text,name,text,text)'::regprocedure,
    'public.rebuild_guided_form_triggers()'::regprocedure,
    'public.grant_guided_form_permissions(name,integer,text[])'::regprocedure
)
  AND prosrc !~* 'EXCEPTION\s+WHEN'
  AND prosrc !~* '''success''\s*,\s*false';

-- rebuild_guided_form_triggers() admits only DB admins
SELECT 1 / (CASE WHEN prosrc LIKE '%metadata._is_db_admin()%' THEN 1 ELSE 0 END)
FROM pg_proc WHERE oid = 'public.rebuild_guided_form_triggers()'::regprocedure;

-- grants intact: authenticated may call each, PUBLIC (web_anon) may not
SELECT 1 / (CASE WHEN has_function_privilege('authenticated', f, 'EXECUTE')
                  AND NOT has_function_privilege('web_anon', f, 'EXECUTE') THEN 1 ELSE 0 END)
FROM unnest(ARRAY[
    'public.register_guided_form(name,name,text,name,varchar,text,boolean,name,name)',
    'public.add_guided_form_step(name,name,varchar,int,name,name,text,boolean)',
    'public.add_guided_form_step_condition(name,name,text,name,text,text)',
    'public.rebuild_guided_form_triggers()',
    'public.grant_guided_form_permissions(name,integer,text[])'
]) AS f;

ROLLBACK;
