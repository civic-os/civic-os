-- Deploy civic_os:v0-88-2-guided-form-step-lock to pg
-- requires: v0-88-0-signed-file-urls-translations
--
-- v0.88.2 -- lock_on_submit also locks step tables (issue #178).
--
-- lock_on_submit put its trigger on the parent table only. The owner policies add_guided_form_step()
-- creates on a step table (gf_child_insert, gf_child_update, gf_child_delete) checked that the caller
-- owns the parent and never looked at submitted_at, so the owner of a submitted form could still
-- insert, change and delete its step rows through the API.
--
--   1. metadata._guided_form_step_owner_policies(): one place that builds the three owner write
--      policies; with the lock they also require an unsubmitted parent.
--   2. add_guided_form_step() calls it (the rest of the v0.81.0 body is unchanged).
--   3. Existing step tables of forms with lock_on_submit get the policies rebuilt.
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
    'v0.88.2: with lock_on_submit, the owner write policies also require an unsubmitted parent.';

-- ============================================================================
-- 3. Existing step tables of locked forms
-- ============================================================================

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
        IF (SELECT COUNT(*) FROM pg_policies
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
