-- Deploy civic_os:v0-89-1-guided-form-step-lock to pg
-- requires: v0-89-0-rrule-until-local
--
-- v0.89.1 -- lock_on_submit also locks step tables (issue #178).
--
-- lock_on_submit put its trigger on the parent table only. The owner policies add_guided_form_step()
-- creates on a step table (gf_child_insert, gf_child_update, gf_child_delete) checked that the caller
-- owns the parent and never looked at submitted_at, so the owner of a submitted form could still
-- insert, change and delete its step rows through the API.
--
--   1. metadata._guided_form_step_owner_policies(): one place that builds the three owner write
--      policies; with the lock they also require an unsubmitted parent.
--   2. add_guided_form_step() calls it, and first adds a hidden submitted_at to a parent that lacks
--      it (the rest of the v0.81.0 body is unchanged).
--   3. register_guided_form() adds that column for every new form: submit_guided_form() always
--      writes it, so a parent without it failed only when a user submitted.
--   4. Existing step tables of forms with lock_on_submit get the policies rebuilt. This migration adds
--      no columns to instance tables: a form whose parent lacks submitted_at gets a NOTICE instead.
--
-- The RBAC policies (gf_child_rbac_*) are unchanged: a role with update or delete on the parent can
-- still correct a submitted form. gf_child_select is unchanged. Policies on junction tables that hang
-- off a step table are the integrator's, as before (docs/INTEGRATOR_GUIDE.md, Guided Forms).

BEGIN;

-- ============================================================================
-- 1. The owner write policies, in one place
-- ============================================================================

CREATE OR REPLACE FUNCTION metadata._guided_form_step_owner_policies(
    p_step_table       NAME,
    p_parent_table     NAME,
    p_parent_fk_column NAME,
    p_ownership_column NAME,
    p_lock             BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
    -- EXISTS (the caller owns the parent [and the parent is unsubmitted])
    v_owner TEXT := format(
        'EXISTS (SELECT 1 FROM public.%I WHERE %I.id = %I.%I AND %I.%I = public.current_user_id()',
        p_parent_table, p_parent_table, p_step_table, p_parent_fk_column,
        p_parent_table, p_ownership_column
    );
BEGIN
    IF COALESCE(p_lock, FALSE) THEN
        v_owner := v_owner || format(' AND %I.submitted_at IS NULL', p_parent_table);
    END IF;
    v_owner := v_owner || ')';

    EXECUTE format('DROP POLICY IF EXISTS gf_child_insert ON public.%I', p_step_table);
    EXECUTE format('DROP POLICY IF EXISTS gf_child_update ON public.%I', p_step_table);
    EXECUTE format('DROP POLICY IF EXISTS gf_child_delete ON public.%I', p_step_table);
    EXECUTE format('CREATE POLICY gf_child_insert ON public.%I FOR INSERT TO authenticated WITH CHECK (%s)', p_step_table, v_owner);
    EXECUTE format('CREATE POLICY gf_child_update ON public.%I FOR UPDATE TO authenticated USING (%s)', p_step_table, v_owner);
    EXECUTE format('CREATE POLICY gf_child_delete ON public.%I FOR DELETE TO authenticated USING (%s)', p_step_table, v_owner);
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._guided_form_step_owner_policies(NAME, NAME, NAME, NAME, BOOLEAN) FROM PUBLIC;

COMMENT ON FUNCTION metadata._guided_form_step_owner_policies(NAME, NAME, NAME, NAME, BOOLEAN) IS
    'Internal: (re)creates the owner write policies gf_child_insert, gf_child_update and gf_child_delete on a '
    'guided form step table. With p_lock they also require the parent''s submitted_at to be NULL. '
    'Called by add_guided_form_step() and by migrations; not granted to API roles.';

-- ============================================================================
-- 2. add_guided_form_step() builds the owner write policies through the helper
-- ============================================================================

CREATE OR REPLACE FUNCTION public.add_guided_form_step(
    p_guided_form_key     NAME,
    p_step_key         NAME,
    p_display_name     VARCHAR(100),
    p_step_order       INT,
    p_step_table       NAME,
    p_parent_fk_column NAME,
    p_description      TEXT DEFAULT NULL,
    p_can_skip         BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
    v_guided_form      metadata.guided_forms%ROWTYPE;
    v_gf_col           NAME;
BEGIN
    -- Admin guard: only admins can add guided form steps
    IF NOT metadata._is_db_admin() THEN
        RAISE EXCEPTION 'Admin access required';
    END IF;

    SELECT * INTO v_guided_form FROM metadata.guided_forms WHERE guided_form_key = p_guided_form_key;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'message', format('Guided form %s not found', p_guided_form_key));
    END IF;

    -- Detect or create GF status column on step table. Do NOT rename.
    v_gf_col := public._gf_status_col(p_step_table);
    IF v_gf_col IS NULL THEN
        EXECUTE format(
            'ALTER TABLE public.%I ADD COLUMN status_id INTEGER REFERENCES metadata.statuses(id)',
            p_step_table
        );
        v_gf_col := 'status_id';
    END IF;
    EXECUTE format(
        'ALTER TABLE public.%I ALTER COLUMN %I SET DEFAULT public.get_initial_status(''guided_form'')',
        p_step_table, v_gf_col
    );
    EXECUTE format('CREATE INDEX IF NOT EXISTS idx_%I_gf_status_id ON public.%I (%I)', p_step_table, p_step_table, v_gf_col);

    INSERT INTO metadata.properties (table_name, column_name, show_on_list, show_on_create, show_on_edit, show_on_detail)
    VALUES (p_step_table, v_gf_col, false, false, false, false)
    ON CONFLICT (table_name, column_name) DO UPDATE
      SET show_on_list = false, show_on_create = false, show_on_edit = false, show_on_detail = false;

    INSERT INTO metadata.guided_form_steps (
        guided_form_key, step_key, display_name, description,
        step_table, parent_fk_column, step_order, can_skip
    ) VALUES (
        p_guided_form_key, p_step_key, p_display_name, p_description,
        p_step_table, p_parent_fk_column, p_step_order, p_can_skip
    );

    -- Upgrade FK constraint to ON DELETE CASCADE
    DECLARE
        v_fk_name TEXT;
    BEGIN
        SELECT conname INTO v_fk_name
        FROM pg_constraint
        WHERE conrelid = format('public.%I', p_step_table)::regclass
          AND confrelid = format('public.%I', v_guided_form.parent_table)::regclass
          AND contype = 'f';

        IF v_fk_name IS NOT NULL THEN
            EXECUTE format(
                'ALTER TABLE public.%I DROP CONSTRAINT %I',
                p_step_table, v_fk_name
            );
            EXECUTE format(
                'ALTER TABLE public.%I ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES public.%I(id) ON DELETE CASCADE',
                p_step_table, v_fk_name, p_parent_fk_column, v_guided_form.parent_table
            );
        END IF;
    END;

    -- Propagate guided_form_key, and hide the step table from the sidebar with a hidden menu node
    -- (an existing node keeps its sort_order and placement; only is_hidden is forced).
    INSERT INTO metadata.entities (table_name, display_name, guided_form_key)
    VALUES (p_step_table, p_display_name, p_guided_form_key)
    ON CONFLICT (table_name) DO UPDATE SET
        guided_form_key = p_guided_form_key;

    INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, sort_order, is_hidden)
    VALUES (
        p_step_table::TEXT, 'entity', p_step_table,
        (SELECT e.sort_order FROM metadata.entities e WHERE e.table_name = p_step_table),
        TRUE
    )
    ON CONFLICT (node_key) DO UPDATE SET is_hidden = TRUE
        WHERE metadata.menu_nodes.node_kind = 'entity';

    -- Heading keys share node_key with table names: a heading named like the step table must not be
    -- hidden in its place (the step table would stay visible), so refuse instead. The handler below turns
    -- this into success = false with the message, and the block's subtransaction undoes the step's DDL.
    IF EXISTS (SELECT 1 FROM metadata.menu_nodes
               WHERE node_key = p_step_table::TEXT AND node_kind <> 'entity') THEN
        RAISE EXCEPTION 'Menu key % is used by a heading; replace that heading with one under another key before adding % as a guided form step',
            p_step_table, p_step_table;
    END IF;

    -- Ensure CRUD permission entries exist for the step table.
    INSERT INTO metadata.permissions (table_name, permission)
    SELECT p_step_table, p::metadata.permission
    FROM unnest(ARRAY['create', 'read', 'update', 'delete']) AS p
    ON CONFLICT (table_name, permission) DO NOTHING;

    -- register_guided_form() adds the parent's submitted_at since v0.89.1. A form registered before
    -- that may lack it: add it here too, since submit_guided_form() needs it and the locked owner
    -- policies below name it (without it CREATE POLICY fails and the handler below undoes the step,
    -- RLS included). Hidden; an existing properties row is left as the integrator set it.
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                       WHERE table_schema = 'public' AND table_name = v_guided_form.parent_table
                         AND column_name = 'submitted_at') THEN
        EXECUTE format('ALTER TABLE public.%I ADD COLUMN submitted_at TIMESTAMPTZ', v_guided_form.parent_table);
        INSERT INTO metadata.properties (table_name, column_name, show_on_list, show_on_create, show_on_edit, show_on_detail)
        VALUES (v_guided_form.parent_table, 'submitted_at', false, false, false, false)
        ON CONFLICT (table_name, column_name) DO NOTHING;
    END IF;

    -- Auto-create RLS policies on step table (inherits parent ownership).
    IF v_guided_form.ownership_column IS NOT NULL THEN
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', p_step_table);

        -- === Tier 1: Ownership via parent FK ===
        EXECUTE format(
            'CREATE POLICY gf_child_select ON public.%I FOR SELECT TO authenticated '
            'USING (EXISTS (SELECT 1 FROM public.%I WHERE %I.id = %I.%I AND %I.%I = public.current_user_id()))',
            p_step_table, v_guided_form.parent_table,
            v_guided_form.parent_table, p_step_table, p_parent_fk_column,
            v_guided_form.parent_table, v_guided_form.ownership_column
        );
        -- Owner writes (insert, update, delete). With lock_on_submit they also require an unsubmitted
        -- parent, so a submitted form cannot change through its steps (issue #178).
        PERFORM metadata._guided_form_step_owner_policies(
            p_step_table, v_guided_form.parent_table, p_parent_fk_column,
            v_guided_form.ownership_column, v_guided_form.lock_on_submit
        );

        -- === Tier 2: RBAC per-operation blanket access (inherits parent table permissions) ===
        EXECUTE format(
            'CREATE POLICY gf_child_rbac_select ON public.%I FOR SELECT TO authenticated '
            'USING (public.has_permission(%L, ''read''))',
            p_step_table, v_guided_form.parent_table::TEXT
        );
        EXECUTE format(
            'CREATE POLICY gf_child_rbac_insert ON public.%I FOR INSERT TO authenticated '
            'WITH CHECK (public.has_permission(%L, ''update''))',
            p_step_table, v_guided_form.parent_table::TEXT
        );
        EXECUTE format(
            'CREATE POLICY gf_child_rbac_update ON public.%I FOR UPDATE TO authenticated '
            'USING (public.has_permission(%L, ''update''))',
            p_step_table, v_guided_form.parent_table::TEXT
        );
        EXECUTE format(
            'CREATE POLICY gf_child_rbac_delete ON public.%I FOR DELETE TO authenticated '
            'USING (public.has_permission(%L, ''delete''))',
            p_step_table, v_guided_form.parent_table::TEXT
        );
    END IF;

    RETURN jsonb_build_object('success', true, 'step_key', p_step_key);
EXCEPTION
    WHEN unique_violation THEN
        RETURN jsonb_build_object('success', false, 'message', format('Step %s already exists in guided form %s', p_step_key, p_guided_form_key));
    WHEN OTHERS THEN
        RETURN jsonb_build_object('success', false, 'message', SQLERRM);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.add_guided_form_step(NAME, NAME, VARCHAR, INT, NAME, NAME, TEXT, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.add_guided_form_step(NAME, NAME, VARCHAR, INT, NAME, NAME, TEXT, BOOLEAN) TO authenticated;

COMMENT ON FUNCTION public.add_guided_form_step(NAME, NAME, VARCHAR, INT, NAME, NAME, TEXT, BOOLEAN) IS
    'Add a step to a guided form definition with auto child RLS delegation. '
    'SECURITY DEFINER for RLS creation. '
    'v0.81.0: hides the step table with a hidden menu node (metadata.menu_nodes) instead of show_in_sidebar. '
    'v0.89.1: with lock_on_submit, the owner write policies also require an unsubmitted parent; '
    'adds a hidden submitted_at to a parent that lacks it.';

-- ============================================================================
-- 3. register_guided_form() adds submitted_at to the parent (v0.56.1 body otherwise)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.register_guided_form(
    p_guided_form_key            NAME,
    p_parent_table            NAME,
    p_description             TEXT DEFAULT NULL,
    p_on_submit_rpc           NAME DEFAULT NULL,
    p_parent_step_display_name VARCHAR(100) DEFAULT 'Application Details',
    p_review_intro_text       TEXT DEFAULT NULL,
    p_lock_on_submit          BOOLEAN DEFAULT FALSE,
    p_precondition_rpc        NAME DEFAULT NULL,
    p_ownership_column        NAME DEFAULT 'created_by'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
    v_pk_column TEXT;
    v_pk_type   TEXT;
    v_gf_col    NAME;
BEGIN
    -- Admin guard: only admins can register guided forms
    IF NOT metadata._is_db_admin() THEN
        RAISE EXCEPTION 'Admin access required';
    END IF;

    -- Validate parent table exists
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = p_parent_table
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', format('Parent table %s does not exist', p_parent_table));
    END IF;

    -- Detect or create GF status column. Do NOT rename — init scripts may still reference status_id.
    v_gf_col := public._gf_status_col(p_parent_table);
    IF v_gf_col IS NULL THEN
        -- Neither column exists; add status_id for backward compat with init script trigger DDL
        EXECUTE format(
            'ALTER TABLE public.%I ADD COLUMN status_id INTEGER REFERENCES metadata.statuses(id)',
            p_parent_table
        );
        v_gf_col := 'status_id';
    END IF;
    -- Ensure DEFAULT is set
    EXECUTE format(
        'ALTER TABLE public.%I ALTER COLUMN %I SET DEFAULT public.get_initial_status(''guided_form'')',
        p_parent_table, v_gf_col
    );
    -- Index for FK lookups and filtered queries
    EXECUTE format('CREATE INDEX IF NOT EXISTS idx_%I_gf_status_id ON public.%I (%I)', p_parent_table, p_parent_table, v_gf_col);

    INSERT INTO metadata.properties (table_name, column_name, display_name, sort_order,
        show_on_list, show_on_create, show_on_edit, show_on_detail, filterable, status_entity_type)
    VALUES (p_parent_table, v_gf_col, 'Form Status', -10,
        false, false, false, false, false, 'guided_form')
    ON CONFLICT (table_name, column_name) DO UPDATE
      SET status_entity_type = 'guided_form',
          show_on_list = false, show_on_detail = false,
          show_on_create = false, show_on_edit = false;

    -- Validate ownership column exists on parent table (if specified)
    IF p_ownership_column IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = p_parent_table AND column_name = p_ownership_column
        ) THEN
            RETURN jsonb_build_object('success', false, 'message', format('Parent table %s must have an ownership column %s (UUID)', p_parent_table, p_ownership_column));
        END IF;
    END IF;

    -- Validate parent table uses BIGINT PK
    SELECT kcu.column_name, c.data_type
    INTO v_pk_column, v_pk_type
    FROM information_schema.table_constraints tc
    JOIN information_schema.key_column_usage kcu ON tc.constraint_name = kcu.constraint_name
    JOIN information_schema.columns c ON c.table_name = tc.table_name AND c.column_name = kcu.column_name
    WHERE tc.table_schema = 'public' AND tc.table_name = p_parent_table
      AND tc.constraint_type = 'PRIMARY KEY'
    LIMIT 1;

    IF v_pk_column IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', format('Parent table %s must have a primary key', p_parent_table));
    END IF;

    IF v_pk_type NOT IN ('bigint', 'bigserial') THEN
        RETURN jsonb_build_object('success', false, 'message', format('Parent table %s PK must be bigint or bigserial, found %s', p_parent_table, v_pk_type));
    END IF;

    -- Every form needs submitted_at on the parent: submit_guided_form() sets it, and the lock trigger and
    -- the locked step policies read it (v0.89.1; before, a parent without it failed only at submit). Added
    -- after the checks above, so a refused registration adds nothing, and hidden like the status column.
    -- An existing column keeps whatever properties row the integrator gave it.
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_schema = 'public' AND table_name = p_parent_table AND column_name = 'submitted_at') THEN
        EXECUTE format('ALTER TABLE public.%I ADD COLUMN submitted_at TIMESTAMPTZ', p_parent_table);
        INSERT INTO metadata.properties (table_name, column_name, show_on_list, show_on_create, show_on_edit, show_on_detail)
        VALUES (p_parent_table, 'submitted_at', false, false, false, false)
        ON CONFLICT (table_name, column_name) DO NOTHING;
    END IF;

    -- Insert guided form definition
    INSERT INTO metadata.guided_forms (
        guided_form_key, description, parent_table,
        ownership_column, on_submit_rpc, review_intro_text,
        lock_on_submit, precondition_rpc
    ) VALUES (
        p_guided_form_key, p_description, p_parent_table,
        p_ownership_column, p_on_submit_rpc, p_review_intro_text,
        p_lock_on_submit, p_precondition_rpc
    );

    -- Auto-register step zero (__parent__)
    INSERT INTO metadata.guided_form_steps (
        guided_form_key, step_key, display_name, step_table,
        parent_fk_column, step_order, can_skip
    ) VALUES (
        p_guided_form_key, '__parent__', COALESCE(p_parent_step_display_name, 'Application Details'),
        p_parent_table, NULL, 0, FALSE
    );

    -- Update parent entity metadata
    UPDATE metadata.entities
       SET guided_form_key = p_guided_form_key
     WHERE table_name = p_parent_table;

    -- If lock_on_submit, create submitted-guided form lock trigger on parent
    IF p_lock_on_submit THEN
        EXECUTE format(
            'DROP TRIGGER IF EXISTS trg_block_submitted_update ON %I; '
            'CREATE TRIGGER trg_block_submitted_update '
            'BEFORE UPDATE ON %I FOR EACH ROW '
            'EXECUTE FUNCTION metadata.block_submitted_update();',
            p_parent_table, p_parent_table
        );
    END IF;

    -- Create condition-field lock trigger on parent
    EXECUTE format(
        'DROP TRIGGER IF EXISTS trg_guided_form_lock ON %I; '
        'CREATE TRIGGER trg_guided_form_lock '
        'BEFORE UPDATE ON %I FOR EACH ROW '
        'EXECUTE FUNCTION metadata.enforce_guided_form_lock();',
        p_parent_table, p_parent_table
    );

    -- Create cascade delete trigger to clean up progress rows
    EXECUTE format(
        'DROP TRIGGER IF EXISTS trg_cascade_gf_delete ON %I; '
        'CREATE TRIGGER trg_cascade_gf_delete '
        'BEFORE DELETE ON %I FOR EACH ROW '
        'EXECUTE FUNCTION metadata.cascade_guided_form_delete();',
        p_parent_table, p_parent_table
    );

    -- Ensure CRUD permission entries exist for the parent table.
    INSERT INTO metadata.permissions (table_name, permission)
    SELECT p_parent_table, p::metadata.permission
    FROM unnest(ARRAY['create', 'read', 'update', 'delete']) AS p
    ON CONFLICT (table_name, permission) DO NOTHING;

    -- Auto-create RLS policies on parent table when ownership is configured.
    IF p_ownership_column IS NOT NULL THEN
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', p_parent_table);

        -- === Tier 1: Ownership policies ===
        EXECUTE format(
            'CREATE POLICY gf_owner_select ON public.%I FOR SELECT TO authenticated USING (%I = public.current_user_id())',
            p_parent_table, p_ownership_column
        );
        EXECUTE format(
            'CREATE POLICY gf_owner_update ON public.%I FOR UPDATE TO authenticated USING (%I = public.current_user_id())',
            p_parent_table, p_ownership_column
        );
        EXECUTE format(
            'CREATE POLICY gf_owner_delete ON public.%I FOR DELETE TO authenticated USING (%I = public.current_user_id())',
            p_parent_table, p_ownership_column
        );
        EXECUTE format(
            'CREATE POLICY gf_insert ON public.%I FOR INSERT TO authenticated WITH CHECK (true)',
            p_parent_table
        );

        -- === Tier 2: RBAC per-operation blanket access ===
        EXECUTE format(
            'CREATE POLICY gf_rbac_select ON public.%I FOR SELECT TO authenticated USING (public.has_permission(%L, ''read''))',
            p_parent_table, p_parent_table::TEXT
        );
        EXECUTE format(
            'CREATE POLICY gf_rbac_update ON public.%I FOR UPDATE TO authenticated USING (public.has_permission(%L, ''update''))',
            p_parent_table, p_parent_table::TEXT
        );
        EXECUTE format(
            'CREATE POLICY gf_rbac_delete ON public.%I FOR DELETE TO authenticated USING (public.has_permission(%L, ''delete''))',
            p_parent_table, p_parent_table::TEXT
        );

        -- Hide ownership column from UI
        INSERT INTO metadata.properties (table_name, column_name, show_on_list, show_on_create, show_on_edit, show_on_detail)
        VALUES (p_parent_table, p_ownership_column, false, false, false, false)
        ON CONFLICT (table_name, column_name) DO UPDATE
          SET show_on_list = false, show_on_create = false, show_on_edit = false, show_on_detail = false;
    END IF;

    RETURN jsonb_build_object('success', true, 'guided_form_key', p_guided_form_key);
EXCEPTION
    WHEN unique_violation THEN
        RETURN jsonb_build_object('success', false, 'message', format('Guided form %s already exists', p_guided_form_key));
    WHEN OTHERS THEN
        RETURN jsonb_build_object('success', false, 'message', SQLERRM);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.register_guided_form(NAME, NAME, TEXT, NAME, VARCHAR, TEXT, BOOLEAN, NAME, NAME) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_guided_form(NAME, NAME, TEXT, NAME, VARCHAR, TEXT, BOOLEAN, NAME, NAME) TO authenticated;

COMMENT ON FUNCTION public.register_guided_form(NAME, NAME, TEXT, NAME, VARCHAR, TEXT, BOOLEAN, NAME, NAME) IS
    'Register a new guided form definition with auto step-zero and ownership RLS. '
    'SECURITY DEFINER for trigger/RLS creation. '
    'v0.56.1: use metadata._is_db_admin() for managed DB compatibility. '
    'v0.89.1: adds a hidden submitted_at to a parent that lacks it.';


-- ============================================================================
-- 4. Existing step tables of locked forms
-- ============================================================================

DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN
        SELECT g.guided_form_key, g.parent_table FROM metadata.guided_forms g
        WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns c
                          WHERE c.table_schema = 'public' AND c.table_name = g.parent_table AND c.column_name = 'submitted_at')
        ORDER BY g.guided_form_key
    LOOP
        RAISE NOTICE 'guided form %: parent % has no submitted_at column, so submit_guided_form() fails; add it with ALTER TABLE public.% ADD COLUMN submitted_at TIMESTAMPTZ',
            r.guided_form_key, r.parent_table, r.parent_table;
    END LOOP;
END $$;

DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN
        SELECT s.step_table, g.parent_table, s.parent_fk_column, g.ownership_column
        FROM metadata.guided_form_steps s
        JOIN metadata.guided_forms g ON g.guided_form_key = s.guided_form_key
        WHERE g.lock_on_submit
          AND g.ownership_column IS NOT NULL
          AND s.parent_fk_column IS NOT NULL
        ORDER BY s.step_table
    LOOP
        -- Only tables that still carry all three generated policies: an instance that replaced them
        -- has its own rules, which this migration leaves alone.
        -- A parent without submitted_at cannot carry the locked policies (and cannot be submitted);
        -- this migration does not add columns to instance tables, so it leaves that table alone.
        IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                       WHERE table_schema = 'public' AND table_name = r.parent_table
                         AND column_name = 'submitted_at') THEN
            RAISE NOTICE 'guided form step table %: parent % has no submitted_at column, left unchanged',
                r.step_table, r.parent_table;
        ELSIF (SELECT COUNT(*) FROM pg_policies
            WHERE schemaname = 'public' AND tablename = r.step_table
              AND policyname IN ('gf_child_insert', 'gf_child_update', 'gf_child_delete')) = 3 THEN
            PERFORM metadata._guided_form_step_owner_policies(
                r.step_table, r.parent_table, r.parent_fk_column, r.ownership_column, TRUE);
            RAISE NOTICE 'guided form step table %: owner write policies now require an unsubmitted parent', r.step_table;
        ELSE
            RAISE NOTICE 'guided form step table %: generated owner policies not found, left unchanged', r.step_table;
        END IF;
    END LOOP;
END $$;

COMMIT;
