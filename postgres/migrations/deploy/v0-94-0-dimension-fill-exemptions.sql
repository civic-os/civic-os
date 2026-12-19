-- Deploy civic_os:v0-94-0-dimension-fill-exemptions to pg
-- requires: v0-93-0-payment-badge-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Lets one FK column opt out of a dimension's default fill (issue #228). register_dimension() puts a BEFORE
-- INSERT fill trigger on every referencing FK column, which is wrong for a column that means "assigned to this
-- site, or to nobody": a site-scoped task that is also person-assigned must stay empty there. Dropping the
-- trigger by hand does not last, since every re-registration installs it again. An exemption does.
--
--   metadata.dimension_fill_exemptions  (dimension, schema, table, column) the fill skips; no FK to the
--                                       registry, so an install script may exempt before it registers
--   public.set_dimension_fill_exempt()  adds or removes an exemption and drops or restores the trigger at once
--   public.register_dimension()         skips exempt columns (drops a fill trigger an earlier registration
--                                       installed); an exempt column that is NOT NULL keeps the fill, NOTICE
--   public.schema_dimensions            adds fill_exempt_columns, so clients preselect no default there
--
-- A column DEFAULT still applies to an exempt column: the exemption removes only the dimension's fill.
-- Exempting a NOT NULL column is refused (22023): its inserts would fail without the fill (design decision D1).
-- Design: docs/notes/IMPACT_REPORTING_DESIGN.md (Build amendments, 2026-12-17).

BEGIN;

-- ============================================================================
-- 1. metadata.dimension_fill_exemptions
-- ============================================================================

CREATE TABLE metadata.dimension_fill_exemptions (
    dimension_key TEXT NOT NULL,
    table_schema  NAME NOT NULL,
    table_name    NAME NOT NULL,
    column_name   NAME NOT NULL,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    PRIMARY KEY (dimension_key, table_schema, table_name, column_name),
    CONSTRAINT dimension_fill_exemptions_key_format CHECK (dimension_key ~ '^[a-z][a-z0-9_]*$')
);

COMMENT ON TABLE metadata.dimension_fill_exemptions IS
    'FK columns the default fill of a dimension skips: register_dimension() installs no fill trigger on them. No FK to metadata.dimensions, so an exemption may precede registration. Written only by set_dimension_fill_exempt(). Added in v0.94.0.';

ALTER TABLE metadata.dimension_fill_exemptions ENABLE ROW LEVEL SECURITY;

-- Everyone reads it (table and column names, no data; schema_dimensions is security_invoker); writes only through
-- the definer RPC.
CREATE POLICY dimension_fill_exemptions_select ON metadata.dimension_fill_exemptions FOR SELECT USING (true);
GRANT SELECT ON metadata.dimension_fill_exemptions TO web_anon, authenticated;

-- ============================================================================
-- 2. Internal: install and drop one fill trigger
-- ============================================================================
-- Called by the definer RPCs below, so they run as the function owner. The drop removes only a trigger that runs
-- metadata.dimension_default_fill() for this dimension, never an integrator's trigger of the same name.

CREATE FUNCTION metadata._install_dimension_fill(p_dimension_key TEXT, p_schema NAME, p_table NAME, p_column NAME)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog
AS $$
BEGIN
  EXECUTE format(
    'CREATE OR REPLACE TRIGGER %I BEFORE INSERT ON %I.%I '
    'FOR EACH ROW EXECUTE FUNCTION metadata.dimension_default_fill(%L, %L)',
    left('dimension_default_' || p_column, 63), p_schema, p_table, p_dimension_key, p_column);
END;
$$;

COMMENT ON FUNCTION metadata._install_dimension_fill(TEXT, NAME, NAME, NAME) IS
    'Installs (or replaces) the dimension default-fill trigger on one FK column. Internal to register_dimension() and set_dimension_fill_exempt(). Added in v0.94.0.';

REVOKE EXECUTE ON FUNCTION metadata._install_dimension_fill(TEXT, NAME, NAME, NAME) FROM PUBLIC;

CREATE FUNCTION metadata._drop_dimension_fill(p_dimension_key TEXT, p_schema NAME, p_table NAME, p_column NAME)
RETURNS BOOLEAN
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog
AS $$
DECLARE
  v_trigger NAME := left('dimension_default_' || p_column, 63);
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_trigger t
    JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = p_schema AND c.relname = p_table AND t.tgname = v_trigger AND NOT t.tgisinternal
      AND t.tgfoid = 'metadata.dimension_default_fill()'::regprocedure
      AND t.tgnargs = 2
      AND (string_to_array(encode(t.tgargs, 'escape'), '\000'))[1] = p_dimension_key
  ) THEN
    RETURN false;
  END IF;
  EXECUTE format('DROP TRIGGER %I ON %I.%I', v_trigger, p_schema, p_table);
  RETURN true;
END;
$$;

COMMENT ON FUNCTION metadata._drop_dimension_fill(TEXT, NAME, NAME, NAME) IS
    'Drops the dimension default-fill trigger on one FK column when it fills this dimension; true when it dropped one. Leaves any other trigger of that name alone. Internal to register_dimension() and set_dimension_fill_exempt(). Added in v0.94.0.';

REVOKE EXECUTE ON FUNCTION metadata._drop_dimension_fill(TEXT, NAME, NAME, NAME) FROM PUBLIC;

-- ============================================================================
-- 3. public.register_dimension(): skip exempt columns
-- ============================================================================
-- Same signature and checks as v0.86.0; only the fill loop changes.

CREATE OR REPLACE FUNCTION public.register_dimension(
    p_dimension_key TEXT,
    p_display_name TEXT,
    p_table_schema NAME,
    p_table_name NAME,
    p_key_column NAME DEFAULT 'id',
    p_label_column NAME DEFAULT 'display_name',
    p_parent_column NAME DEFAULT NULL,
    p_active_column NAME DEFAULT 'is_active',
    p_external_id_column NAME DEFAULT NULL,
    p_default_value_id BIGINT DEFAULT NULL,
    p_hide_when_single BOOLEAN DEFAULT TRUE,
    p_sort_order INTEGER DEFAULT 0,
    p_sort_column NAME DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = metadata, public
AS $$
DECLARE
  v_deployer BOOLEAN;
  v_rel OID;
  v_qualified TEXT;
  v_key_attnum SMALLINT;
  v_parent_attnum SMALLINT;
  v_existing metadata.dimensions%ROWTYPE;
  v_ref RECORD;
  v_sort_column NAME := p_sort_column;
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Admin access required' USING ERRCODE = '42501';
  END IF;
  v_deployer := metadata._is_deployer();

  -- ------------------------------------------------------------------
  -- Input and table
  -- ------------------------------------------------------------------
  IF p_dimension_key IS NULL OR p_dimension_key !~ '^[a-z][a-z0-9_]*$' THEN
    RAISE EXCEPTION 'Invalid dimension key %: lowercase letters, digits and underscores', p_dimension_key
      USING ERRCODE = '22023';
  END IF;
  IF p_display_name IS NULL OR btrim(p_display_name) = '' THEN
    RAISE EXCEPTION 'A dimension display name is required' USING ERRCODE = '22023';
  END IF;
  IF p_table_schema IS NULL OR p_table_name IS NULL OR p_key_column IS NULL OR p_label_column IS NULL
     OR p_active_column IS NULL THEN
    RAISE EXCEPTION 'Table schema, table name, key column, label column and active column are required'
      USING ERRCODE = '22023';
  END IF;

  IF NOT v_deployer AND p_table_schema <> 'public' THEN
    RAISE EXCEPTION 'Over the API, only tables in public can be registered as dimensions (got %.%)', p_table_schema, p_table_name
      USING ERRCODE = '42501',
            HINT = 'Register tables in other schemas from an install script run by the deployment role.';
  END IF;

  SELECT c.oid INTO v_rel
  FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = p_table_schema AND c.relname = p_table_name AND c.relkind IN ('r', 'p');
  IF v_rel IS NULL THEN
    RAISE EXCEPTION '%.% is not a base table', p_table_schema, p_table_name USING ERRCODE = '22023';
  END IF;
  v_qualified := format('%I.%I', p_table_schema, p_table_name);

  -- key: BIGINT, unique on its own
  SELECT a.attnum INTO v_key_attnum
  FROM pg_catalog.pg_attribute a
  WHERE a.attrelid = v_rel AND a.attname = p_key_column AND NOT a.attisdropped AND a.attnum > 0
    AND a.atttypid = 'int8'::regtype;
  IF v_key_attnum IS NULL THEN
    RAISE EXCEPTION 'Key column %.% must exist and be BIGINT', v_qualified, p_key_column
      USING ERRCODE = '22023',
            HINT = 'Dimension tables use the instance convention id BIGSERIAL PRIMARY KEY, so one BIGINT column can hold a value from any dimension.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_index i
    WHERE i.indrelid = v_rel AND i.indisunique AND i.indnkeyatts = 1 AND i.indkey[0] = v_key_attnum
      AND i.indpred IS NULL
  ) THEN
    RAISE EXCEPTION 'Key column %.% must be the primary key or unique on its own', v_qualified, p_key_column
      USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_rel AND a.attname = p_label_column
                   AND NOT a.attisdropped AND a.attnum > 0) THEN
    RAISE EXCEPTION 'Label column %.% does not exist', v_qualified, p_label_column USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_rel AND a.attname = p_active_column
                   AND NOT a.attisdropped AND a.attnum > 0 AND a.atttypid = 'bool'::regtype) THEN
    RAISE EXCEPTION 'Active column %.% must exist and be BOOLEAN', v_qualified, p_active_column
      USING ERRCODE = '22023',
            HINT = 'Rows of a registered table are retired through the active column, never deleted.';
  END IF;

  IF p_external_id_column IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_rel AND a.attname = p_external_id_column
         AND NOT a.attisdropped AND a.attnum > 0) THEN
    RAISE EXCEPTION 'External id column %.% does not exist', v_qualified, p_external_id_column USING ERRCODE = '22023';
  END IF;

  -- sibling order (v0.86.0): the given column, else a sort_order column by convention (Tree List View design,
  -- Sibling order) when the table has one, else none (clients order by label)
  IF v_sort_column IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_rel AND a.attname = v_sort_column
                     AND NOT a.attisdropped AND a.attnum > 0) THEN
      RAISE EXCEPTION 'Sort column %.% does not exist', v_qualified, v_sort_column USING ERRCODE = '22023';
    END IF;
  ELSIF EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_rel AND a.attname = 'sort_order'
                  AND NOT a.attisdropped AND a.attnum > 0) THEN
    v_sort_column := 'sort_order';
  END IF;

  -- parent: a single-column FK from the table to its own key
  IF p_parent_column IS NOT NULL THEN
    SELECT a.attnum INTO v_parent_attnum
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_rel AND a.attname = p_parent_column AND NOT a.attisdropped AND a.attnum > 0;
    IF v_parent_attnum IS NULL OR NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_constraint k
      WHERE k.conrelid = v_rel AND k.confrelid = v_rel AND k.contype = 'f'
        AND k.conkey = ARRAY[v_parent_attnum] AND k.confkey = ARRAY[v_key_attnum]
    ) THEN
      RAISE EXCEPTION 'Parent column %.% must be a foreign key to %.%', v_qualified, p_parent_column, v_qualified, p_key_column
        USING ERRCODE = '22023';
    END IF;
  END IF;

  -- ------------------------------------------------------------------
  -- Registry conflicts and default
  -- ------------------------------------------------------------------
  SELECT * INTO v_existing FROM metadata.dimensions WHERE dimension_key = p_dimension_key;
  IF FOUND AND (v_existing.table_schema <> p_table_schema OR v_existing.table_name <> p_table_name) THEN
    RAISE EXCEPTION 'Dimension % is registered for %.%', p_dimension_key, v_existing.table_schema, v_existing.table_name
      USING ERRCODE = '23505';
  END IF;
  IF EXISTS (SELECT 1 FROM metadata.dimensions
             WHERE table_schema = p_table_schema AND table_name = p_table_name AND dimension_key <> p_dimension_key) THEN
    RAISE EXCEPTION '%.% is already registered as dimension %', p_table_schema, p_table_name,
        (SELECT dimension_key FROM metadata.dimensions WHERE table_schema = p_table_schema AND table_name = p_table_name)
      USING ERRCODE = '23505';
  END IF;

  IF p_default_value_id IS NOT NULL THEN
    CASE metadata._dimension_value_state(p_table_schema, p_table_name, p_key_column, p_active_column, p_default_value_id)
      WHEN 'missing' THEN
        RAISE EXCEPTION 'Default value % does not exist in %', p_default_value_id, v_qualified USING ERRCODE = '23503';
      WHEN 'inactive' THEN
        RAISE EXCEPTION 'Default value % in % is retired (% is false)', p_default_value_id, v_qualified, p_active_column
          USING ERRCODE = '22023';
      ELSE NULL;
    END CASE;
  END IF;

  -- ------------------------------------------------------------------
  -- Guards on the dimension table
  -- ------------------------------------------------------------------
  IF p_parent_column IS NOT NULL THEN
    PERFORM metadata._install_tree_parent_guard(v_rel::regclass, p_key_column, p_parent_column);
  ELSE
    -- drop a guard left from an earlier hierarchical registration; checked first so a flat registration is quiet
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t WHERE t.tgrelid = v_rel AND t.tgname = 'tree_parent_guard') THEN
      EXECUTE format('DROP TRIGGER tree_parent_guard ON %s', v_qualified);
    END IF;
  END IF;

  EXECUTE format(
    'CREATE OR REPLACE TRIGGER dimension_delete_guard BEFORE DELETE ON %s '
    'FOR EACH ROW EXECUTE FUNCTION metadata.dimension_delete_guard(%L, %L)',
    v_qualified, p_dimension_key, p_active_column);
  EXECUTE format(
    'CREATE OR REPLACE TRIGGER dimension_truncate_guard BEFORE TRUNCATE ON %s '
    'FOR EACH STATEMENT EXECUTE FUNCTION metadata.dimension_delete_guard(%L, %L)',
    v_qualified, p_dimension_key, p_active_column);

  -- ------------------------------------------------------------------
  -- Fill triggers on every referencing column (the table's own parent FK excluded)
  -- ------------------------------------------------------------------
  FOR v_ref IN
    SELECT n.nspname AS ref_schema, c.relname AS ref_table, a.attname AS ref_column, a.attnotnull AS ref_notnull
    FROM pg_catalog.pg_constraint k
    JOIN pg_catalog.pg_class c ON c.oid = k.conrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_catalog.pg_attribute a ON a.attrelid = k.conrelid AND a.attnum = k.conkey[1]
    WHERE k.contype = 'f' AND k.confrelid = v_rel AND k.confkey = ARRAY[v_key_attnum]
      AND cardinality(k.conkey) = 1 AND k.conrelid <> v_rel
      AND c.relkind IN ('r', 'p')
    ORDER BY n.nspname, c.relname, a.attname
  LOOP
    IF NOT v_deployer AND v_ref.ref_schema <> 'public' THEN
      RAISE NOTICE 'dimension %: no default fill on %.%.% (outside public); register from an install script to add it',
        p_dimension_key, v_ref.ref_schema, v_ref.ref_table, v_ref.ref_column;
      CONTINUE;
    END IF;
    -- a column exempted with set_dimension_fill_exempt() (v0.94.0) gets no fill trigger, and loses one an earlier
    -- registration installed; one made NOT NULL since keeps it, since without the default its inserts would fail
    IF EXISTS (SELECT 1 FROM metadata.dimension_fill_exemptions e
               WHERE e.dimension_key = p_dimension_key AND e.table_schema = v_ref.ref_schema
                 AND e.table_name = v_ref.ref_table AND e.column_name = v_ref.ref_column) THEN
      IF v_ref.ref_notnull THEN
        RAISE NOTICE 'dimension %: %.%.% is exempt from the default fill but NOT NULL, so it keeps the fill; clear the exemption or drop NOT NULL',
          p_dimension_key, v_ref.ref_schema, v_ref.ref_table, v_ref.ref_column;
        PERFORM metadata._install_dimension_fill(p_dimension_key, v_ref.ref_schema, v_ref.ref_table, v_ref.ref_column);
      ELSE
        PERFORM metadata._drop_dimension_fill(p_dimension_key, v_ref.ref_schema, v_ref.ref_table, v_ref.ref_column);
      END IF;
    ELSE
      PERFORM metadata._install_dimension_fill(p_dimension_key, v_ref.ref_schema, v_ref.ref_table, v_ref.ref_column);
    END IF;
    -- the column becomes the Dimension type, whose tree select ignores the FK dropdown settings (v0.86.0)
    IF v_ref.ref_schema = 'public' AND EXISTS (
         SELECT 1 FROM metadata.properties mp
         WHERE mp.table_name = v_ref.ref_table AND mp.column_name = v_ref.ref_column
           AND (coalesce(mp.fk_search_modal, false) OR mp.options_source_rpc IS NOT NULL
                OR coalesce(cardinality(mp.depends_on_columns), 0) > 0)) THEN
      RAISE NOTICE 'dimension %: %.% now shows a tree select, which ignores its fk_search_modal, options_source_rpc and depends_on_columns settings',
        p_dimension_key, v_ref.ref_table, v_ref.ref_column;
    END IF;
  END LOOP;

  -- ------------------------------------------------------------------
  -- The registry row
  -- ------------------------------------------------------------------
  INSERT INTO metadata.dimensions (
    dimension_key, display_name, table_schema, table_name, key_column, label_column, parent_column,
    active_column, external_id_column, default_value_id, hide_when_single, sort_order, sort_column)
  VALUES (
    p_dimension_key, p_display_name, p_table_schema, p_table_name, p_key_column, p_label_column, p_parent_column,
    p_active_column, p_external_id_column, p_default_value_id, coalesce(p_hide_when_single, true), coalesce(p_sort_order, 0),
    v_sort_column)
  ON CONFLICT (dimension_key) DO UPDATE SET
    display_name       = EXCLUDED.display_name,
    key_column         = EXCLUDED.key_column,
    label_column       = EXCLUDED.label_column,
    parent_column      = EXCLUDED.parent_column,
    active_column      = EXCLUDED.active_column,
    external_id_column = EXCLUDED.external_id_column,
    default_value_id   = coalesce(EXCLUDED.default_value_id, metadata.dimensions.default_value_id),
    hide_when_single   = EXCLUDED.hide_when_single,
    sort_order         = EXCLUDED.sort_order,
    sort_column        = EXCLUDED.sort_column,
    updated_at         = NOW();
END;
$$;

COMMENT ON FUNCTION public.register_dimension(TEXT, TEXT, NAME, NAME, NAME, NAME, NAME, NAME, NAME, BIGINT, BOOLEAN, INTEGER, NAME) IS
    'Registers (or re-registers) a lookup table as a dimension: checks the BIGINT key, the boolean active column and the parent FK; installs the delete guard, the parent-cycle guard and a default-fill trigger on every referencing FK column that is not exempt (set_dimension_fill_exempt(), v0.94.0); upserts the registry row (a NULL default keeps the current one). p_sort_column (v0.86.0) orders siblings; when omitted, a sort_order column is used if the table has one. Admin JWT or the deployment role; over the API only public tables. Added in v0.85.0; p_sort_column in v0.86.0; fill exemptions in v0.94.0.';

REVOKE EXECUTE ON FUNCTION public.register_dimension(TEXT, TEXT, NAME, NAME, NAME, NAME, NAME, NAME, NAME, BIGINT, BOOLEAN, INTEGER, NAME) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_dimension(TEXT, TEXT, NAME, NAME, NAME, NAME, NAME, NAME, NAME, BIGINT, BOOLEAN, INTEGER, NAME) TO authenticated;

-- ============================================================================
-- 4. public.set_dimension_fill_exempt()
-- ============================================================================
-- Exempting stores the row and, when the dimension is registered, drops the column's fill trigger. Clearing it
-- removes the row and, when the dimension is registered, puts the trigger back. Either way it touches the
-- registry row's updated_at, which moves the properties cache version, so open browsers refetch.
-- Generates DDL as the owner, so it is narrowed like register_dimension(): over the API only public tables.
-- SQLSTATEs: 42501 not admin, or a table outside public over the API; 22023 malformed input, a missing table or
-- column, a NOT NULL column, a column that does not reference the registered dimension, or a column of the
-- dimension's own table (its parent column is never filled, so there is nothing to exempt or restore).

CREATE FUNCTION public.set_dimension_fill_exempt(
    p_dimension_key TEXT,
    p_table_schema NAME,
    p_table_name NAME,
    p_column_name NAME,
    p_exempt BOOLEAN DEFAULT TRUE
)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = metadata, public
AS $$
DECLARE
  v_dim metadata.dimensions%ROWTYPE;
  v_rel OID;
  v_dim_rel OID;
  v_attnum SMALLINT;
  v_notnull BOOLEAN;
  v_references BOOLEAN := false;
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Admin access required' USING ERRCODE = '42501';
  END IF;

  IF p_dimension_key IS NULL OR p_dimension_key !~ '^[a-z][a-z0-9_]*$' THEN
    RAISE EXCEPTION 'Invalid dimension key %: lowercase letters, digits and underscores', p_dimension_key
      USING ERRCODE = '22023';
  END IF;
  IF p_table_schema IS NULL OR p_table_name IS NULL OR p_column_name IS NULL OR p_exempt IS NULL THEN
    RAISE EXCEPTION 'Table schema, table name, column name and exempt are required' USING ERRCODE = '22023';
  END IF;

  IF p_table_schema <> 'public' AND NOT metadata._is_deployer() THEN
    RAISE EXCEPTION 'Over the API, only columns of tables in public can be exempted (got %.%)', p_table_schema, p_table_name
      USING ERRCODE = '42501',
            HINT = 'Exempt columns of tables in other schemas from an install script run by the deployment role.';
  END IF;

  SELECT * INTO v_dim FROM metadata.dimensions WHERE dimension_key = p_dimension_key FOR UPDATE;

  SELECT c.oid INTO v_rel
  FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = p_table_schema AND c.relname = p_table_name AND c.relkind IN ('r', 'p');
  IF v_rel IS NOT NULL THEN
    SELECT a.attnum, a.attnotnull INTO v_attnum, v_notnull
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_rel AND a.attname = p_column_name AND a.attnum > 0 AND NOT a.attisdropped;
  END IF;

  IF v_dim.dimension_key IS NOT NULL THEN
    v_dim_rel := to_regclass(format('%I.%I', v_dim.table_schema, v_dim.table_name));
  END IF;

  -- like register_dimension(), the dimension table's own parent column is never a fill target
  IF v_dim.dimension_key IS NOT NULL AND v_attnum IS NOT NULL AND v_rel <> v_dim_rel THEN
    v_references := EXISTS (
      SELECT 1
      FROM pg_catalog.pg_constraint k
      JOIN pg_catalog.pg_attribute ka ON ka.attrelid = k.confrelid AND ka.attnum = k.confkey[1]
      WHERE k.contype = 'f' AND k.conrelid = v_rel AND k.conkey = ARRAY[v_attnum] AND cardinality(k.confkey) = 1
        AND k.confrelid = v_dim_rel
        AND ka.attname = v_dim.key_column);
  END IF;

  IF p_exempt THEN
    IF v_attnum IS NULL THEN
      RAISE EXCEPTION 'Column %.%.% does not exist in a base table', p_table_schema, p_table_name, p_column_name
        USING ERRCODE = '22023';
    END IF;
    IF v_notnull THEN
      RAISE EXCEPTION 'Column %.%.% is NOT NULL, so it cannot go without the default fill', p_table_schema, p_table_name, p_column_name
        USING ERRCODE = '22023',
              HINT = 'Drop NOT NULL first, or keep the fill: an insert without a value would fail.';
    END IF;
    IF v_rel = v_dim_rel THEN
      RAISE EXCEPTION 'Column %.%.% is on the table of dimension % itself, whose parent column is never filled',
          p_table_schema, p_table_name, p_column_name, p_dimension_key
        USING ERRCODE = '22023';
    END IF;
    IF v_dim.dimension_key IS NOT NULL AND NOT v_references THEN
      RAISE EXCEPTION 'Column %.%.% is not a foreign key to dimension % (%.%.%)', p_table_schema, p_table_name, p_column_name,
          p_dimension_key, v_dim.table_schema, v_dim.table_name, v_dim.key_column
        USING ERRCODE = '22023';
    END IF;

    INSERT INTO metadata.dimension_fill_exemptions (dimension_key, table_schema, table_name, column_name)
    VALUES (p_dimension_key, p_table_schema, p_table_name, p_column_name)
    ON CONFLICT (dimension_key, table_schema, table_name, column_name) DO UPDATE SET updated_at = NOW();

    IF v_dim.dimension_key IS NOT NULL THEN
      PERFORM metadata._drop_dimension_fill(p_dimension_key, p_table_schema, p_table_name, p_column_name);
    END IF;
  ELSE
    DELETE FROM metadata.dimension_fill_exemptions
    WHERE dimension_key = p_dimension_key AND table_schema = p_table_schema
      AND table_name = p_table_name AND column_name = p_column_name;

    -- the fill comes back only where register_dimension() would put it
    IF v_references THEN
      PERFORM metadata._install_dimension_fill(p_dimension_key, p_table_schema, p_table_name, p_column_name);
    END IF;
  END IF;

  IF v_dim.dimension_key IS NOT NULL THEN
    UPDATE metadata.dimensions SET updated_at = NOW() WHERE dimension_key = p_dimension_key;
  END IF;
END;
$$;

COMMENT ON FUNCTION public.set_dimension_fill_exempt(TEXT, NAME, NAME, NAME, BOOLEAN) IS
    'Exempts one FK column from a dimension''s default fill (p_exempt true, the default) or clears the exemption (false), and drops or restores its fill trigger when the dimension is registered. Refuses a NOT NULL column. Survives re-registration. Admin JWT or the deployment role; over the API only public tables. Added in v0.94.0.';

REVOKE EXECUTE ON FUNCTION public.set_dimension_fill_exempt(TEXT, NAME, NAME, NAME, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_dimension_fill_exempt(TEXT, NAME, NAME, NAME, BOOLEAN) TO authenticated;

-- ============================================================================
-- 5. public.schema_dimensions: fill_exempt_columns
-- ============================================================================

DROP VIEW public.schema_dimensions;

CREATE VIEW public.schema_dimensions
WITH (security_invoker = true) AS
SELECT
    d.dimension_key,
    d.display_name,
    d.table_schema,
    d.table_name,
    d.key_column,
    d.label_column,
    d.parent_column,
    d.active_column,
    d.external_id_column,
    d.default_value_id,
    d.hide_when_single,
    d.sort_order,
    d.sort_column,
    ARRAY(
      SELECT r.col
      FROM unnest(ARRAY[d.key_column, d.label_column, d.parent_column, d.active_column, d.external_id_column,
                        d.sort_column]) WITH ORDINALITY AS r(col, n)
      WHERE r.col IS NOT NULL
        AND NOT EXISTS (
          SELECT 1 FROM pg_catalog.pg_attribute a
          WHERE a.attrelid = to_regclass(format('%I.%I', d.table_schema, d.table_name))
            AND a.attname = r.col AND a.attnum > 0 AND NOT a.attisdropped)
      ORDER BY r.n
    )::NAME[] AS missing_columns,
    ARRAY(
      SELECT e.table_schema || '.' || e.table_name || '.' || e.column_name
      FROM metadata.dimension_fill_exemptions e
      WHERE e.dimension_key = d.dimension_key
      ORDER BY 1
    )::TEXT[] AS fill_exempt_columns
FROM metadata.dimensions d
ORDER BY d.sort_order, d.dimension_key;

COMMENT ON VIEW public.schema_dimensions IS
    'Registered dimensions for clients: table, column roles, default value, hide_when_single, sort column, and missing_columns (registry columns the table no longer has; clients treat such a dimension as unregistered), and fill_exempt_columns (schema.table.column names the default fill skips; clients preselect no default there). Added in v0.85.0; missing_columns since v0.86.1; fill_exempt_columns since v0.94.0.';

GRANT SELECT ON public.schema_dimensions TO web_anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
