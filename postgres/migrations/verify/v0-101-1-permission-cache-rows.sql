-- Verify civic_os:v0-101-1-permission-cache-rows on pg

BEGIN;

DO $$
DECLARE
  v_trigger TEXT;
  v_before TEXT;
  v_after TEXT;
BEGIN
  IF to_regprocedure('metadata.touch_roles_for_grants()') IS NULL
     OR has_function_privilege('public', 'metadata.touch_roles_for_grants()', 'EXECUTE') THEN
    RAISE EXCEPTION 'metadata.touch_roles_for_grants() must exist and not be executable by PUBLIC';
  END IF;

  FOREACH v_trigger IN ARRAY ARRAY['trg_permission_roles_touch_roles_insert', 'trg_permission_roles_touch_roles_update',
                                   'trg_permission_roles_touch_roles_delete', 'trg_permission_roles_touch_roles_truncate',
                                   'trg_permissions_touch_roles_update'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = v_trigger AND NOT tgisinternal) THEN
      RAISE EXCEPTION 'trigger % is missing', v_trigger;
    END IF;
  END LOOP;

  IF (SELECT count(*) FROM public.schema_cache_versions WHERE cache_name IN ('entities', 'roles')) <> 2 THEN
    RAISE EXCEPTION 'public.schema_cache_versions must have an entities row and a roles row';
  END IF;

  IF position('permission' IN pg_get_viewdef('public.schema_cache_versions'::regclass)) > 0 THEN
    RAISE EXCEPTION 'the entities row of public.schema_cache_versions must not read permissions';
  END IF;

  -- A revoke moves the roles row of a holder (rolled back with the verify transaction)
  PERFORM set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-000000000001","realm_access":{"roles":["user"]}}', true);
  PERFORM set_config('civic_os.derived_roles', '', true);
  SELECT version INTO v_before FROM public.schema_cache_versions WHERE cache_name = 'roles';
  UPDATE metadata.roles SET updated_at = updated_at - interval '1 second' WHERE role_key = 'user';
  SELECT version INTO v_after FROM public.schema_cache_versions WHERE cache_name = 'roles';
  IF v_before = v_after THEN
    RAISE EXCEPTION 'the roles row must follow the caller''s roles'' updated_at';
  END IF;

  IF NOT has_table_privilege('web_anon', 'public.schema_cache_versions', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.schema_cache_versions', 'SELECT') THEN
    RAISE EXCEPTION 'public.schema_cache_versions must be readable by web_anon and authenticated';
  END IF;
END;
$$;

ROLLBACK;
