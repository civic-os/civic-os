-- Verify civic_os:v0-100-0-entity-enabled on pg

BEGIN;

DO $$
DECLARE
  v_fn TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'metadata' AND table_name = 'entities'
                   AND column_name = 'is_enabled' AND is_nullable = 'NO') THEN
    RAISE EXCEPTION 'metadata.entities.is_enabled is missing or nullable';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'schema_entities'
                   AND column_name = 'is_enabled') THEN
    RAISE EXCEPTION 'public.schema_entities.is_enabled is missing';
  END IF;

  FOREACH v_fn IN ARRAY ARRAY['metadata.entity_enabled(text)', 'metadata.sees_off_entities()'] LOOP
    IF to_regprocedure(v_fn) IS NULL
       OR has_function_privilege('public', v_fn, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR NOT has_function_privilege('web_anon', v_fn, 'EXECUTE') THEN
      RAISE EXCEPTION '% must exist, executable by web_anon and authenticated and not PUBLIC', v_fn;
    END IF;
  END LOOP;

  IF to_regprocedure('public.set_entity_enabled(name, boolean)') IS NULL
     OR has_function_privilege('public', 'public.set_entity_enabled(name, boolean)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.set_entity_enabled(name, boolean)', 'EXECUTE') THEN
    RAISE EXCEPTION 'public.set_entity_enabled(name, boolean) must exist, executable by authenticated and not PUBLIC';
  END IF;

  IF to_regprocedure('metadata.check_entity_enabled()') IS NULL
     OR has_function_privilege('public', 'metadata.check_entity_enabled()', 'EXECUTE') THEN
    RAISE EXCEPTION 'metadata.check_entity_enabled() must exist and not be executable by PUBLIC';
  END IF;

  IF (SELECT count(*) FROM pg_trigger
      WHERE tgrelid = 'metadata.entities'::regclass
        AND tgname IN ('check_entity_enabled', 'entity_enabled_stamp_menu', 'entity_enabled_stamp_menu_insert')) <> 3 THEN
    RAISE EXCEPTION 'metadata.entities is missing an is_enabled trigger';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_proc
                 WHERE oid = 'metadata.schema_contract_hash()'::regprocedure
                   AND prosrc LIKE '%set_config(''civic_os.all_entities'', ''on'', true)%') THEN
    RAISE EXCEPTION 'metadata.schema_contract_hash() must set civic_os.all_entities';
  END IF;

  IF NOT (SELECT 'security_invoker=true' = ANY(reloptions) FROM pg_class
          WHERE oid = 'public.user_profile_extensions'::regclass) THEN
    RAISE EXCEPTION 'public.user_profile_extensions must stay security_invoker';
  END IF;

  IF position('entity_enabled' IN pg_get_functiondef('metadata.has_permission(text, text)'::regprocedure)) = 0 THEN
    RAISE EXCEPTION 'metadata.has_permission() does not check entity_enabled()';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.schema_cache_versions WHERE cache_name = 'reports') THEN
    RAISE EXCEPTION 'public.schema_cache_versions: the reports row (v0.99.0) must stay';
  END IF;
  IF pg_get_viewdef('public.schema_cache_versions'::regclass) NOT LIKE '%JOIN metadata.user_profile_extensions%' THEN
    RAISE EXCEPTION 'public.schema_cache_versions: profile_extensions must follow the metadata.entities rows of extension tables';
  END IF;
END $$;

ROLLBACK;
