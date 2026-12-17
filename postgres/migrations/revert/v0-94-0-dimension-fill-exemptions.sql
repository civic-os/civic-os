-- Revert civic_os:v0-94-0-dimension-fill-exemptions from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Restores the v0.86.0 register_dimension() and the v0.86.1 schema_dimensions, then drops the setter, the
-- internal trigger helpers and the exemptions table. Fill triggers dropped by an exemption are not put back here:
-- re-register each dimension (register_dimension()) to restore them.

BEGIN;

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
    )::NAME[] AS missing_columns
FROM metadata.dimensions d
ORDER BY d.sort_order, d.dimension_key;

COMMENT ON VIEW public.schema_dimensions IS
    'Registered dimensions for clients: table, column roles, default value, hide_when_single, sort column, and missing_columns (registry columns the table no longer has; clients treat such a dimension as unregistered). Added in v0.85.0; missing_columns since v0.86.1.';

GRANT SELECT ON public.schema_dimensions TO web_anon, authenticated;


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
  v_trigger NAME;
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
    SELECT n.nspname AS ref_schema, c.relname AS ref_table, a.attname AS ref_column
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
    v_trigger := left('dimension_default_' || v_ref.ref_column, 63);
    EXECUTE format(
      'CREATE OR REPLACE TRIGGER %I BEFORE INSERT ON %I.%I '
      'FOR EACH ROW EXECUTE FUNCTION metadata.dimension_default_fill(%L, %L)',
      v_trigger, v_ref.ref_schema, v_ref.ref_table, p_dimension_key, v_ref.ref_column);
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
    'Registers (or re-registers) a lookup table as a dimension: checks the BIGINT key, the boolean active column and the parent FK; installs the delete guard, the parent-cycle guard and a default-fill trigger on every referencing FK column; upserts the registry row (a NULL default keeps the current one). p_sort_column (v0.86.0) orders siblings; when omitted, a sort_order column is used if the table has one. Admin JWT or the deployment role; over the API only public tables. Added in v0.85.0; p_sort_column in v0.86.0.';

REVOKE EXECUTE ON FUNCTION public.register_dimension(TEXT, TEXT, NAME, NAME, NAME, NAME, NAME, NAME, NAME, BIGINT, BOOLEAN, INTEGER, NAME) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_dimension(TEXT, TEXT, NAME, NAME, NAME, NAME, NAME, NAME, NAME, BIGINT, BOOLEAN, INTEGER, NAME) TO authenticated;

DROP FUNCTION public.set_dimension_fill_exempt(TEXT, NAME, NAME, NAME, BOOLEAN);
DROP FUNCTION metadata._drop_dimension_fill(TEXT, NAME, NAME, NAME);
DROP FUNCTION metadata._install_dimension_fill(TEXT, NAME, NAME, NAME);
DROP TABLE metadata.dimension_fill_exemptions;

NOTIFY pgrst, 'reload schema';

COMMIT;
