-- Revert civic_os:v0-104-1-system-notes

BEGIN;

DROP POLICY entity_notes_no_direct_system_insert ON metadata.entity_notes;
DROP POLICY entity_notes_no_system_update ON metadata.entity_notes;
DROP POLICY entity_notes_system_delete_admin ON metadata.entity_notes;

REVOKE UPDATE (content, is_internal, updated_at) ON metadata.entity_notes FROM authenticated;
REVOKE UPDATE (content, is_internal, updated_at) ON public.entity_notes FROM authenticated;
GRANT UPDATE ON metadata.entity_notes TO authenticated;
GRANT UPDATE ON public.entity_notes TO authenticated;

-- The function as of v0.76.5
CREATE OR REPLACE FUNCTION public.create_entity_note(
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

COMMENT ON FUNCTION public.create_entity_note(name, text, text, varchar, boolean, uuid) IS
    'Create a note on any entity. Use note_type=''system'' for trigger-generated notes.
     Returns the new note ID. Validates that notes are enabled for the entity type.';

DROP FUNCTION metadata.create_trigger_system_note(name, text, text, boolean, uuid);
DROP FUNCTION metadata._create_entity_note(name, text, text, varchar, boolean, uuid);

COMMIT;
