-- Verify civic_os:v0-89-1-guided-form-step-lock on pg

BEGIN;

-- the helper exists, runs with the caller's rights, pins its search_path and is not callable by API roles
SELECT 1 / (CASE WHEN NOT prosecdef AND proconfig IS NOT NULL THEN 1 ELSE 0 END) FROM pg_proc
WHERE oid = 'metadata._guided_form_step_owner_policies(name,name,name,name,boolean)'::regprocedure;
SELECT 1 / (CASE WHEN has_function_privilege('authenticated', 'metadata._guided_form_step_owner_policies(name,name,name,name,boolean)', 'EXECUTE') THEN 0 ELSE 1 END);
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'metadata._guided_form_step_owner_policies(name,name,name,name,boolean)', 'EXECUTE') THEN 0 ELSE 1 END);

-- add_guided_form_step() builds its owner write policies through it, and keeps its grants
SELECT 1 / (CASE WHEN prosrc LIKE '%_guided_form_step_owner_policies(%' AND prosrc NOT LIKE '%CREATE POLICY gf_child_insert%' THEN 1 ELSE 0 END)
FROM pg_proc WHERE oid = 'public.add_guided_form_step(name,name,varchar,int,name,name,text,boolean)'::regprocedure;
SELECT 1 / (CASE WHEN has_function_privilege('authenticated', 'public.add_guided_form_step(name,name,varchar,int,name,name,text,boolean)', 'EXECUTE') THEN 1 ELSE 0 END);
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'public.add_guided_form_step(name,name,varchar,int,name,name,text,boolean)', 'EXECUTE') THEN 0 ELSE 1 END);

-- register_guided_form() adds the parent's submitted_at, and keeps its grants
SELECT 1 / (CASE WHEN prosrc LIKE '%ADD COLUMN submitted_at TIMESTAMPTZ%' THEN 1 ELSE 0 END)
FROM pg_proc WHERE oid = 'public.register_guided_form(name,name,text,name,varchar,text,boolean,name,name)'::regprocedure;
SELECT 1 / (CASE WHEN has_function_privilege('web_anon', 'public.register_guided_form(name,name,text,name,varchar,text,boolean,name,name)', 'EXECUTE') THEN 0 ELSE 1 END);

-- no step table of a locked form is left with the three generated owner policies and no submitted_at check
-- (a parent without submitted_at cannot carry the check; the deploy skips it with a NOTICE)
SELECT 1 / (CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END)
FROM metadata.guided_form_steps s
JOIN metadata.guided_forms g ON g.guided_form_key = s.guided_form_key
WHERE g.lock_on_submit AND g.ownership_column IS NOT NULL AND s.parent_fk_column IS NOT NULL
  AND EXISTS (SELECT 1 FROM information_schema.columns c
              WHERE c.table_schema = 'public' AND c.table_name = g.parent_table AND c.column_name = 'submitted_at')
  AND (SELECT COUNT(*) FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = s.step_table
         AND p.policyname IN ('gf_child_insert', 'gf_child_update', 'gf_child_delete')) = 3
  AND EXISTS (SELECT 1 FROM pg_policies p
              WHERE p.schemaname = 'public' AND p.tablename = s.step_table
                AND p.policyname IN ('gf_child_insert', 'gf_child_update', 'gf_child_delete')
                AND COALESCE(p.qual, p.with_check) NOT LIKE '%submitted_at IS NULL%');

ROLLBACK;
