-- Verify civic_os:v0-101-0-derived-roles on pg

BEGIN;

DO $$
DECLARE
  v_fn TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'metadata' AND table_name = 'roles'
                   AND column_name = 'is_derived' AND is_nullable = 'NO') THEN
    RAISE EXCEPTION 'metadata.roles.is_derived is missing or nullable';
  END IF;

  IF to_regclass('metadata.profile_extension_roles') IS NULL THEN
    RAISE EXCEPTION 'metadata.profile_extension_roles is missing';
  END IF;

  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'metadata.profile_extension_roles'::regclass) THEN
    RAISE EXCEPTION 'metadata.profile_extension_roles must have row level security';
  END IF;

  FOREACH v_fn IN ARRAY ARRAY['metadata._derived_role_keys(uuid)', 'metadata._impersonating()'] LOOP
    IF to_regprocedure(v_fn) IS NULL
       OR has_function_privilege('public', v_fn, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_fn, 'EXECUTE') THEN
      RAISE EXCEPTION '% must exist, executable by authenticated and not PUBLIC', v_fn;
    END IF;
  END LOOP;

  FOREACH v_fn IN ARRAY ARRAY['metadata._extension_user_column(name)', 'metadata.profile_extension_roles_check()',
                              'metadata.roles_derived_check()', 'metadata.user_roles_derived_check()',
                              'metadata.role_can_manage_derived_check()'] LOOP
    IF to_regprocedure(v_fn) IS NULL OR has_function_privilege('public', v_fn, 'EXECUTE') THEN
      RAISE EXCEPTION '% must exist and not be executable by PUBLIC', v_fn;
    END IF;
  END LOOP;

  v_fn := 'public.add_profile_extension_role(name, text, text, name, text[])';
  IF to_regprocedure(v_fn) IS NULL
     OR has_function_privilege('public', v_fn, 'EXECUTE')
     OR NOT has_function_privilege('authenticated', v_fn, 'EXECUTE') THEN
    RAISE EXCEPTION '% must exist, executable by authenticated and not PUBLIC', v_fn;
  END IF;

  IF to_regprocedure('metadata.check_jwt()') IS NULL
     OR position('civic_os.derived_roles' IN pg_get_functiondef('metadata.check_jwt()'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'metadata.check_jwt() must store civic_os.derived_roles';
  END IF;

  IF position('civic_os.derived_roles' IN pg_get_functiondef('metadata.get_user_roles()'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'metadata.get_user_roles() must read civic_os.derived_roles';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_proc p
                     WHERE p.oid = 'public.get_roles()'::regprocedure
                       AND 'is_derived' = ANY(p.proargnames)) THEN
    RAISE EXCEPTION 'public.get_roles() must return is_derived';
  END IF;

  IF (SELECT data_type FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'schema_cache_versions' AND column_name = 'version') <> 'text' THEN
    RAISE EXCEPTION 'public.schema_cache_versions.version must be text';
  END IF;

  IF (SELECT count(DISTINCT locale) FROM metadata.translations
      WHERE source_type = 'ui' AND source_key = 'permissions.derived_hint') < 6 THEN
    RAISE EXCEPTION 'permissions.derived_hint is not translated into the six core locales';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.schema_cache_versions WHERE cache_name = 'roles') THEN
    RAISE EXCEPTION 'public.schema_cache_versions has no roles row';
  END IF;

  IF NOT has_table_privilege('web_anon', 'public.schema_cache_versions', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.schema_cache_versions', 'SELECT') THEN
    RAISE EXCEPTION 'public.schema_cache_versions must be readable by web_anon and authenticated';
  END IF;
END;
$$;

ROLLBACK;
