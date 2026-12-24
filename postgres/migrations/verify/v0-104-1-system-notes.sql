-- Verify civic_os:v0-104-1-system-notes

DO $$
DECLARE
  v_public   CONSTANT regprocedure := 'public.create_entity_note(name, text, text, varchar, boolean, uuid)'::regprocedure;
  v_internal CONSTANT regprocedure := 'metadata._create_entity_note(name, text, text, varchar, boolean, uuid)'::regprocedure;
  v_trigger  CONSTANT regprocedure := 'metadata.create_trigger_system_note(name, text, text, boolean, uuid)'::regprocedure;
BEGIN
  IF (SELECT prosecdef FROM pg_proc WHERE oid = v_public) THEN
    RAISE EXCEPTION 'public.create_entity_note() must run with the caller''s rights';
  END IF;
  IF NOT (SELECT bool_and(prosecdef) FROM pg_proc WHERE oid IN (v_internal, v_trigger)) THEN
    RAISE EXCEPTION 'the internal note functions must be SECURITY DEFINER';
  END IF;

  IF has_function_privilege('authenticated', v_internal, 'EXECUTE')
     OR has_function_privilege('web_anon', v_internal, 'EXECUTE') THEN
    RAISE EXCEPTION 'an API role can execute metadata._create_entity_note()';
  END IF;
  IF NOT has_function_privilege('authenticated', v_trigger, 'EXECUTE')
     OR NOT has_function_privilege('authenticated', v_public, 'EXECUTE')
     OR has_function_privilege('web_anon', v_trigger, 'EXECUTE')
     OR has_function_privilege('web_anon', v_public, 'EXECUTE') THEN
    RAISE EXCEPTION 'EXECUTE on the note functions is not limited to authenticated';
  END IF;

  IF (SELECT count(*) FROM pg_policy
      WHERE polrelid = 'metadata.entity_notes'::regclass AND NOT polpermissive
        AND (polname, polcmd) IN (
          ('entity_notes_no_direct_system_insert', 'a'),
          ('entity_notes_no_system_update', 'w'),
          ('entity_notes_system_delete_admin', 'd')
        )) <> 3 THEN
    RAISE EXCEPTION 'a restrictive policy on metadata.entity_notes is missing';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(ARRAY['metadata.entity_notes', 'public.entity_notes']) AS t(rel),
         unnest(ARRAY['entity_type', 'entity_id', 'author_id', 'note_type']) AS c(col)
    WHERE has_column_privilege('authenticated', rel, col, 'UPDATE')
  ) OR EXISTS (
    SELECT 1
    FROM unnest(ARRAY['metadata.entity_notes', 'public.entity_notes']) AS t(rel),
         unnest(ARRAY['content', 'is_internal', 'updated_at']) AS c(col)
    WHERE NOT has_column_privilege('authenticated', rel, col, 'UPDATE')
  ) THEN
    RAISE EXCEPTION 'authenticated must hold UPDATE on content, is_internal and updated_at only';
  END IF;
END;
$$;
