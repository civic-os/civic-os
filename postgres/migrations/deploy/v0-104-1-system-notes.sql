-- Deploy civic_os:v0-104-1-system-notes
-- Requires: v0-104-0-dashboard-key
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- v0.104.1 -- Refuse system notes written directly over the API (issue #322).
--
-- create_entity_note() skipped the notes permission for note_type 'system', on
-- the assumption that only triggers and actions send it. Nothing checked that,
-- so any signed-in user could write a system note on any record over the API,
-- edit the text of one written under their name, or turn an ordinary note into
-- one. A system note is now written only by code the integrator installed:
--
--   1. metadata._create_entity_note() holds the previous body; no API role can
--      execute it.
--   2. metadata.create_trigger_system_note() lets a trigger that runs with the
--      caller's rights still write a system note.
--   3. public.create_entity_note() runs with the caller's rights, so
--      current_user tells a direct call (authenticated) from one made inside a
--      SECURITY DEFINER function, a migration or a worker (the owner).
--   4. Restrictive policies and column grants hold the same rule for writes to
--      the table and to the public.entity_notes view: nobody edits a system
--      note, and only an admin deletes one.
--   5. A notice names functions the integrator should check. It never fails
--      the deploy.

BEGIN;

-- ============================================================================
-- 1. INTERNAL WRITER (body unchanged from v0.76.5)
-- ============================================================================

CREATE FUNCTION metadata._create_entity_note(
  p_entity_type name,
  p_entity_id text,
  p_content text,
  p_note_type character varying DEFAULT 'note'::character varying,
  p_is_internal boolean DEFAULT true,
  p_author_id uuid DEFAULT NULL::uuid
) RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'metadata', 'public'
AS $function$
DECLARE
    v_note_id BIGINT;
    v_author UUID;
    v_is_db_admin BOOLEAN := metadata._is_db_admin();
BEGIN
    v_author := COALESCE(p_author_id, current_user_id());

    -- DB admins (migrations, workers) bypass auth -- they have no JWT context
    IF NOT v_is_db_admin THEN
        IF v_author IS NULL THEN
            RAISE EXCEPTION 'Authentication required'
                USING HINT = 'Must be logged in to create notes';
        END IF;

        -- System notes (from triggers like add_status_change_note) skip the
        -- permission check -- the user already proved they can update the entity
        -- row, and the note is machine-generated, not user-initiated.
        IF p_note_type != 'system' THEN
            IF NOT has_permission(p_entity_type || ':notes', 'create') THEN
                RAISE EXCEPTION 'Permission denied'
                    USING HINT = format('Requires %s:notes:create permission', p_entity_type);
            END IF;
        END IF;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM metadata.entities
        WHERE table_name = p_entity_type AND enable_notes = TRUE
    ) THEN
        RAISE EXCEPTION 'Notes are not enabled for entity type: %', p_entity_type;
    END IF;

    IF TRIM(p_content) = '' THEN
        RAISE EXCEPTION 'Note content cannot be empty';
    END IF;

    -- Only admins can impersonate other authors (skip for db-admin sessions
    -- which have no current_user_id to compare against)
    IF NOT v_is_db_admin
        AND p_author_id IS NOT NULL
        AND p_author_id != current_user_id()
    THEN
        IF NOT is_admin() THEN
            RAISE EXCEPTION 'Permission denied'
                USING HINT = 'Only admins can set custom authors';
        END IF;
    END IF;

    INSERT INTO metadata.entity_notes (
        entity_type, entity_id, author_id, content, note_type, is_internal
    ) VALUES (
        p_entity_type, p_entity_id, v_author, p_content, p_note_type, p_is_internal
    )
    RETURNING id INTO v_note_id;

    RETURN v_note_id;
END;
$function$;

REVOKE ALL ON FUNCTION metadata._create_entity_note(name, text, text, varchar, boolean, uuid) FROM PUBLIC;

COMMENT ON FUNCTION metadata._create_entity_note(name, text, text, varchar, boolean, uuid) IS
  'Internal: writes a note of any type. Reached through public.create_entity_note(). Never grant it to an API role (v0.104.1).';


-- ============================================================================
-- 2. SYSTEM NOTES FROM A TRIGGER THAT RUNS WITH THE CALLER'S RIGHTS
-- ============================================================================
-- authenticated can execute this, so it checks for itself that a trigger is
-- running. PostgREST does not expose the metadata schema. The internal writer
-- still refuses another person's name unless the caller is an admin.

CREATE FUNCTION metadata.create_trigger_system_note(
  p_entity_type name,
  p_entity_id text,
  p_content text,
  p_is_internal boolean,
  p_author_id uuid
) RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'metadata', 'public'
AS $function$
BEGIN
    IF pg_trigger_depth() = 0 THEN
        RAISE EXCEPTION 'System notes cannot be written directly'
            USING ERRCODE = '42501',
                  HINT = 'This function only runs inside a trigger';
    END IF;

    RETURN metadata._create_entity_note(
        p_entity_type, p_entity_id, p_content, 'system', p_is_internal, p_author_id
    );
END;
$function$;

REVOKE ALL ON FUNCTION metadata.create_trigger_system_note(name, text, text, boolean, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata.create_trigger_system_note(name, text, text, boolean, uuid) TO authenticated;

COMMENT ON FUNCTION metadata.create_trigger_system_note(name, text, text, boolean, uuid) IS
  'Internal: lets public.create_entity_note() write a system note from a trigger that runs with the caller''s rights. Refused outside a trigger (v0.104.1).';


-- ============================================================================
-- 3. PUBLIC FUNCTION
-- ============================================================================
-- Same signature and defaults, so CREATE OR REPLACE keeps the grants.

CREATE OR REPLACE FUNCTION public.create_entity_note(
  p_entity_type name,
  p_entity_id text,
  p_content text,
  p_note_type character varying DEFAULT 'note'::character varying,
  p_is_internal boolean DEFAULT true,
  p_author_id uuid DEFAULT NULL::uuid
) RETURNS bigint
 LANGUAGE plpgsql
 SECURITY INVOKER
 SET search_path TO 'metadata', 'public'
AS $function$
DECLARE
    v_note_id BIGINT;
BEGIN
    -- Called by a SECURITY DEFINER function, a migration or a worker. A role
    -- without EXECUTE on the internal writer is refused there.
    IF current_user NOT IN ('authenticated', 'web_anon') THEN
        RETURN metadata._create_entity_note(
            p_entity_type, p_entity_id, p_content, p_note_type, p_is_internal, p_author_id
        );
    END IF;

    -- From here on the caller's own rights apply: a direct API call, or a
    -- function or trigger that is not SECURITY DEFINER.
    IF p_note_type = 'system' AND pg_trigger_depth() > 0 THEN
        RETURN metadata.create_trigger_system_note(
            p_entity_type, p_entity_id, p_content, p_is_internal, p_author_id
        );
    END IF;

    IF p_note_type IS DISTINCT FROM 'note' THEN
        RAISE EXCEPTION 'System notes cannot be written directly'
            USING ERRCODE = '42501',
                  HINT = 'Write system notes from a trigger, or from a SECURITY DEFINER function that checks its caller';
    END IF;

    IF current_user_id() IS NULL THEN
        RAISE EXCEPTION 'Authentication required'
            USING HINT = 'Must be logged in to create notes';
    END IF;

    -- has_permission() does not admit admins by itself.
    IF NOT (has_permission(p_entity_type || ':notes', 'create') OR is_admin()) THEN
        RAISE EXCEPTION 'Permission denied'
            USING HINT = format('Requires %s:notes:create permission', p_entity_type);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM metadata.entities
        WHERE table_name = p_entity_type AND enable_notes = TRUE
    ) THEN
        RAISE EXCEPTION 'Notes are not enabled for entity type: %', p_entity_type;
    END IF;

    IF TRIM(p_content) = '' THEN
        RAISE EXCEPTION 'Note content cannot be empty';
    END IF;

    IF p_author_id IS NOT NULL AND p_author_id != current_user_id() THEN
        RAISE EXCEPTION 'Permission denied'
            USING HINT = 'A note is written under the name of the person who creates it';
    END IF;

    -- No RETURNING: it needs the select policy, which would refuse a role that
    -- holds notes:create without notes:read.
    v_note_id := nextval('metadata.entity_notes_id_seq');

    INSERT INTO metadata.entity_notes (
        id, entity_type, entity_id, author_id, content, note_type, is_internal
    ) VALUES (
        v_note_id, p_entity_type, p_entity_id, current_user_id(), p_content, 'note', p_is_internal
    );

    RETURN v_note_id;
END;
$function$;

COMMENT ON FUNCTION public.create_entity_note(name, text, text, varchar, boolean, uuid) IS
  'Create a note on any entity and return its ID. Notes must be enabled for the entity type. note_type ''system'' is accepted only from a trigger, or from a SECURITY DEFINER function, a migration or a worker (v0.104.1).';


-- ============================================================================
-- 4. ROW POLICIES AND COLUMN GRANTS
-- ============================================================================
-- Restrictive policies are ANDed with the existing permissive ones. The owner,
-- and so every SECURITY DEFINER writer, bypasses them.

CREATE POLICY entity_notes_no_direct_system_insert ON metadata.entity_notes
    AS RESTRICTIVE FOR INSERT TO authenticated
    WITH CHECK (note_type = 'note' AND author_id = current_user_id());

CREATE POLICY entity_notes_no_system_update ON metadata.entity_notes
    AS RESTRICTIVE FOR UPDATE TO authenticated
    USING (note_type = 'note');

CREATE POLICY entity_notes_system_delete_admin ON metadata.entity_notes
    AS RESTRICTIVE FOR DELETE TO authenticated
    USING (note_type = 'note' OR is_admin());

-- A note keeps its record, author and type. updated_at is set by a trigger, but
-- clients may send it.
REVOKE UPDATE ON metadata.entity_notes FROM authenticated;
REVOKE UPDATE ON public.entity_notes FROM authenticated;
GRANT UPDATE (content, is_internal, updated_at) ON metadata.entity_notes TO authenticated;
GRANT UPDATE (content, is_internal, updated_at) ON public.entity_notes TO authenticated;


-- ============================================================================
-- 5. NAME FUNCTIONS TO CHECK
-- ============================================================================
-- A text search, so it can name a function that is fine (a payment event
-- handler runs as the owner although it is not SECURITY DEFINER) and miss one
-- that builds its SQL at run time.

DO $$
DECLARE
  v_internal CONSTANT regprocedure := 'metadata._create_entity_note(name, text, text, varchar, boolean, uuid)'::regprocedure;
  r RECORD;
BEGIN
  FOR r IN
    WITH candidates AS (
      SELECT p.oid::regprocedure AS func, p.prosecdef, p.proowner,
             p.prorettype = 'trigger'::regtype AS is_trigger,
             COALESCE(pg_get_function_sqlbody(p.oid), p.prosrc) AS body
      FROM pg_proc p
      WHERE p.prokind IN ('f', 'p')
        AND p.oid NOT IN (
          v_internal,
          'metadata.create_trigger_system_note(name, text, text, boolean, uuid)'::regprocedure,
          'public.create_entity_note(name, text, text, varchar, boolean, uuid)'::regprocedure
        )
    )
    SELECT func,
           CASE
             WHEN NOT prosecdef AND body ~* 'insert\s+into\s+((metadata|public)\.)?entity_notes\M'
               THEN 'inserts into entity_notes with the caller''s rights; call create_entity_note() instead'
             WHEN NOT prosecdef AND NOT is_trigger
                  AND body ~* '\mcreate_entity_note\s*\(' AND body ~ '''system'''
               THEN 'writes a system note with the caller''s rights; if users call it, make it SECURITY DEFINER with a permission check'
             WHEN prosecdef AND body ~* '\mcreate_entity_note\s*\('
                  AND NOT has_function_privilege(proowner, v_internal, 'EXECUTE')
               THEN 'its owner cannot write notes; grant that role EXECUTE on metadata._create_entity_note()'
           END AS reason
    FROM candidates
    ORDER BY func::text
  LOOP
    IF r.reason IS NOT NULL THEN
      RAISE NOTICE 'check function %: %', r.func, r.reason;
    END IF;
  END LOOP;
END;
$$;

COMMIT;
