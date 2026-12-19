-- Deploy civic_os:v0-98-0-interface-keys to pg
-- requires: v0-97-0-file-delete-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Keys in interface declarations (v0.98.0, issue #234). An install script that relies on particular lookup
-- values (a status key, a category key, a dimension's external id) lists them on the column it reads, and
-- compare_interface() reports each one the instance lacks, so assert_interface() stops the install before
-- it writes anything. Only the listed keys are checked; extra live values are ignored. The check runs when
-- the comparison runs (install and upgrade): a value removed later is not caught, by design.
-- Design: docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md (Decision 10).
--
--   table column "keys": ["approved", "paid"]   looked up through the live column's foreign key:
--                                                metadata.statuses.status_key and metadata.categories.category_key
--                                                (scoped by the column's status or category type in
--                                                metadata.properties), a registered dimension's external_id
--                                                column, or "keys_column" for any other lookup table
--   dimension element "keys": [...]             looked up in the registry's external_id column
--   missing_key (error)                         a listed key has no row
--   inactive_key (info)                         a listed key's rows are all inactive (registered dimensions only);
--                                                present, since existing records keep it
--   keys_unresolved (error)                     the lookup cannot be made: no foreign key, no status or category
--                                                type, no key column, or no SELECT on the columns read
--
-- compare_interface() stays SECURITY INVOKER: a definer lookup would let any signed-in user probe values in
-- any table. Rows RLS hides from the caller read as missing; install scripts run as the deployment role.

BEGIN;

-- ============================================================================
-- 1. metadata._interface_keys_ok(): the shape of a "keys" value
-- ============================================================================

CREATE FUNCTION metadata._interface_keys_ok(p_keys JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog
AS $$
BEGIN
  -- sequential checks: SQL does not promise to evaluate OR operands in order
  IF p_keys IS NULL OR jsonb_typeof(p_keys) <> 'array' OR jsonb_array_length(p_keys) = 0 THEN
    RETURN false;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_keys) k WHERE jsonb_typeof(k) <> 'string') THEN
    RETURN false;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_keys) k WHERE btrim(k) = '') THEN
    RETURN false;
  END IF;
  RETURN (SELECT count(DISTINCT k) = count(*) FROM jsonb_array_elements_text(p_keys) k);
END;
$$;

COMMENT ON FUNCTION metadata._interface_keys_ok(JSONB) IS
    'True when a compare_interface() "keys" value is a non-empty array of distinct, non-blank strings. Internal to compare_interface(). Added in v0.98.0.';

REVOKE EXECUTE ON FUNCTION metadata._interface_keys_ok(JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._interface_keys_ok(JSONB) TO authenticated;

-- ============================================================================
-- 2. metadata._interface_key_rows(): look the keys up in their table
-- ============================================================================

CREATE FUNCTION metadata._interface_key_rows(
    p_element     TEXT,
    p_name        TEXT,
    p_source      TEXT,
    p_column      TEXT,
    p_keys        TEXT[],
    p_target      OID,
    p_key_column  TEXT,
    p_entity_type TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_rows JSONB := '[]'::jsonb;
  v_nsp TEXT;
  v_rel TEXT;
  v_table TEXT;
  v_kind TEXT;
  v_dim metadata.dimensions%ROWTYPE;
  v_key_column TEXT := p_key_column;
  v_scope_column TEXT;
  v_active_column TEXT;
  v_col TEXT;
  v_reason TEXT;
  v_key TEXT;
  v_count BIGINT;
  v_any_active BOOLEAN;
  v_where TEXT;
BEGIN
  SELECT n.nspname, c.relname INTO v_nsp, v_rel
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.oid = p_target;
  v_table := format('%I.%I', v_nsp, v_rel);
  v_kind := CASE WHEN v_nsp = 'metadata' AND v_rel = 'statuses'   THEN 'status'
                 WHEN v_nsp = 'metadata' AND v_rel = 'categories' THEN 'category' END;

  SELECT * INTO v_dim FROM metadata.dimensions d WHERE d.table_schema = v_nsp AND d.table_name = v_rel;
  IF FOUND THEN
    v_active_column := v_dim.active_column;
  END IF;

  IF v_key_column IS NULL THEN
    v_key_column := CASE v_kind WHEN 'status' THEN 'status_key' WHEN 'category' THEN 'category_key'
                                ELSE v_dim.external_id_column END;
  END IF;
  IF v_kind IS NOT NULL THEN
    v_scope_column := 'entity_type';
  END IF;

  -- the reason the lookup cannot be made, if any
  IF v_key_column IS NULL THEN
    v_reason := format('no keys_column, and %s is not metadata.statuses, metadata.categories or a dimension with an external_id column', v_table);
  ELSIF v_kind IS NOT NULL AND p_entity_type IS NULL THEN
    v_reason := format('metadata.properties names no %s type for this column', v_kind);
  ELSIF NOT has_schema_privilege(v_nsp, 'USAGE') THEN
    v_reason := format('no USAGE on schema %I', v_nsp);
  ELSE
    FOREACH v_col IN ARRAY array_remove(ARRAY[v_key_column, v_scope_column, v_active_column], NULL) LOOP
      IF NOT EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = p_target AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped
      ) THEN
        v_reason := format('%s has no column %s', v_table, v_col);
      ELSIF NOT has_column_privilege(p_target, v_col::name, 'SELECT') THEN
        v_reason := format('no SELECT on %s.%I', v_table, v_col);
      END IF;
      EXIT WHEN v_reason IS NOT NULL;
    END LOOP;
  END IF;

  IF v_reason IS NOT NULL THEN
    RETURN jsonb_build_array(jsonb_build_object('element', p_element, 'name', p_name, 'source', p_source,
      'column_name', p_column, 'difference', 'keys_unresolved', 'severity', 'error',
      'expected', 'keys ' || array_to_string(p_keys, ', '), 'actual', v_reason));
  END IF;

  v_where := format('%I::text = $1', v_key_column)
          || CASE WHEN v_scope_column IS NOT NULL THEN format(' AND %I = $2', v_scope_column) ELSE '' END;

  FOREACH v_key IN ARRAY p_keys LOOP
    EXECUTE format('SELECT count(*), bool_or(%s) FROM %s WHERE %s',
                   CASE WHEN v_active_column IS NULL THEN 'true' ELSE quote_ident(v_active_column) END, v_table, v_where)
      INTO v_count, v_any_active
      USING v_key, p_entity_type;

    IF v_count = 0 THEN
      v_rows := v_rows || jsonb_build_object('element', p_element, 'name', p_name, 'source', p_source,
        'column_name', p_column, 'difference', 'missing_key', 'severity', 'error', 'expected', v_key,
        'actual', format('no row in %s.%I', v_table, v_key_column)
                  || CASE WHEN v_kind IS NOT NULL THEN format(' for %s %s', v_kind, p_entity_type) ELSE '' END);
    ELSIF NOT v_any_active THEN
      v_rows := v_rows || jsonb_build_object('element', p_element, 'name', p_name, 'source', p_source,
        'column_name', p_column, 'difference', 'inactive_key', 'severity', 'info', 'expected', v_key,
        'actual', format('inactive in %s', v_table));
    END IF;
  END LOOP;

  RETURN v_rows;
END;
$$;

COMMENT ON FUNCTION metadata._interface_key_rows(TEXT, TEXT, TEXT, TEXT, TEXT[], OID, TEXT, TEXT) IS
    'Looks up the keys a compare_interface() declaration lists in their table (p_target) and returns missing_key, inactive_key or keys_unresolved rows. The key column is p_key_column, else status_key, category_key or the registered dimension''s external_id column; statuses and categories are scoped to p_entity_type. Invoker rights: rows the caller cannot see read as missing. Internal to compare_interface(). Added in v0.98.0.';

REVOKE EXECUTE ON FUNCTION metadata._interface_key_rows(TEXT, TEXT, TEXT, TEXT, TEXT[], OID, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._interface_key_rows(TEXT, TEXT, TEXT, TEXT, TEXT[], OID, TEXT, TEXT) TO authenticated;

-- ============================================================================
-- 3. public.compare_interface(): "keys" on table columns and dimension elements
-- ============================================================================

CREATE OR REPLACE FUNCTION public.compare_interface(p_declared JSONB)
RETURNS TABLE (
    template     TEXT,
    source       TEXT,
    element      TEXT,
    name         TEXT,
    column_name  TEXT,
    difference   TEXT,
    severity     TEXT,
    expected     TEXT,
    actual       TEXT
)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_template TEXT;
  v_el JSONB;
  v_idx INT := 0;
  v_kind TEXT;
  v_name TEXT;
  v_source TEXT;
  v_parts TEXT[];
  v_rel OID;
  v_relkind "char";
  v_col JSONB;
  v_colname TEXT;
  v_attnum SMALLINT;
  v_atttypid OID;
  v_atttypmod INT;
  v_attnotnull BOOLEAN;
  v_decl_type OID;
  v_decl_typmod INT;
  v_diff TEXT;
  v_ref TEXT;
  v_ref_parts TEXT[];
  v_ref_rel OID;
  v_ref_attnum SMALLINT;
  v_live_ref TEXT;
  v_declared_cols TEXT[];
  v_key TEXT;
  v_arg JSONB;
  v_arg_types TEXT[];
  v_sig TEXT;
  v_proc OID;
  v_returns TEXT;
  v_live_returns TEXT;
  v_rec RECORD;
  v_rows JSONB := '[]'::jsonb;
  v_allowed TEXT[];
  v_returns_differ BOOLEAN;
  v_dimrow metadata.dimensions%ROWTYPE;
  v_regcol TEXT;
  v_declcol TEXT;
  v_live_rel OID;
  v_modver TEXT;
  v_decl_parts INT[];
  v_inst_parts INT[];
  v_keys TEXT[];
  v_key_target OID;
  v_entity_type TEXT;
BEGIN
  -- ------------------------------------------------------------------
  -- Shape of the declaration
  -- ------------------------------------------------------------------
  IF p_declared IS NULL OR jsonb_typeof(p_declared) <> 'object' THEN
    RAISE EXCEPTION 'Interface declaration must be a JSON object' USING ERRCODE = '22023';
  END IF;
  FOR v_key IN SELECT jsonb_object_keys(p_declared) LOOP
    IF v_key NOT IN ('template', 'elements') THEN
      RAISE EXCEPTION 'Interface declaration: unknown key "%"', v_key USING ERRCODE = '22023';
    END IF;
  END LOOP;
  IF p_declared ? 'template' AND jsonb_typeof(p_declared->'template') NOT IN ('string', 'null') THEN
    RAISE EXCEPTION 'Interface declaration: "template" must be a string' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_declared->'elements') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Interface declaration: "elements" must be an array' USING ERRCODE = '22023';
  END IF;

  v_template := p_declared->>'template';

  FOR v_el IN SELECT e FROM jsonb_array_elements(p_declared->'elements') AS e LOOP
    v_idx := v_idx + 1;

    IF jsonb_typeof(v_el) <> 'object' THEN
      RAISE EXCEPTION 'Interface declaration: element % is not an object', v_idx USING ERRCODE = '22023';
    END IF;
    v_kind := v_el->>'element';
    IF v_kind IS NULL OR v_kind NOT IN ('table', 'dimension', 'module', 'rpc') THEN
      RAISE EXCEPTION 'Interface declaration: element % has unknown kind %', v_idx, coalesce(v_kind, '(none)')
        USING ERRCODE = '22023';
    END IF;
    -- (PL/pgSQL ends an IF condition at its first THEN, so a CASE is computed first)
    v_allowed := CASE v_kind
        WHEN 'table'     THEN ARRAY['element', 'name', 'source', 'columns', 'writes']
        WHEN 'dimension' THEN ARRAY['element', 'key', 'table', 'source', 'columns', 'keys']
        WHEN 'module'    THEN ARRAY['element', 'key', 'version', 'source']
        ELSE                  ARRAY['element', 'name', 'args', 'returns', 'source']
      END;
    FOR v_key IN SELECT jsonb_object_keys(v_el) LOOP
      IF NOT v_key = ANY (v_allowed) THEN
        RAISE EXCEPTION 'Interface declaration: % element % has unknown key "%"', v_kind, v_idx, v_key
          USING ERRCODE = '22023';
      END IF;
    END LOOP;
    IF v_el ? 'source' AND jsonb_typeof(v_el->'source') NOT IN ('string', 'null') THEN
      RAISE EXCEPTION 'Interface declaration: element % "source" must be a string', v_idx USING ERRCODE = '22023';
    END IF;
    v_source := v_el->>'source';

    -- ----------------------------------------------------------------
    -- table
    -- ----------------------------------------------------------------
    IF v_kind = 'table' THEN
      v_name := v_el->>'name';
      v_parts := CASE WHEN v_name IS NULL THEN NULL ELSE parse_ident(v_name) END;
      IF v_name IS NULL OR jsonb_typeof(v_el->'name') <> 'string' OR array_length(v_parts, 1) IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'Interface declaration: table element % needs a schema-qualified "name"', v_idx
          USING ERRCODE = '22023';
      END IF;
      IF v_el ? 'columns' AND jsonb_typeof(v_el->'columns') <> 'array' THEN
        RAISE EXCEPTION 'Interface declaration: table % "columns" must be an array', v_name USING ERRCODE = '22023';
      END IF;
      IF v_el ? 'writes' AND jsonb_typeof(v_el->'writes') <> 'boolean' THEN
        RAISE EXCEPTION 'Interface declaration: table % "writes" must be a boolean', v_name USING ERRCODE = '22023';
      END IF;

      -- validate every column first, so a malformed declaration raises whatever the instance holds
      v_declared_cols := ARRAY[]::TEXT[];
      FOR v_col IN SELECT c FROM jsonb_array_elements(coalesce(v_el->'columns', '[]'::jsonb)) AS c LOOP
        IF jsonb_typeof(v_col) <> 'object' OR jsonb_typeof(v_col->'name') IS DISTINCT FROM 'string' THEN
          RAISE EXCEPTION 'Interface declaration: table % has a column without a "name"', v_name USING ERRCODE = '22023';
        END IF;
        v_colname := v_col->>'name';
        FOR v_key IN SELECT jsonb_object_keys(v_col) LOOP
          IF v_key NOT IN ('name', 'type', 'nullable', 'references', 'keys', 'keys_column') THEN
            RAISE EXCEPTION 'Interface declaration: column %.% has unknown key "%"', v_name, v_colname, v_key
              USING ERRCODE = '22023';
          END IF;
        END LOOP;
        IF v_col ? 'type' AND (jsonb_typeof(v_col->'type') <> 'string' OR to_regtype(v_col->>'type') IS NULL) THEN
          RAISE EXCEPTION 'Interface declaration: column %.% has a type that does not resolve: %', v_name, v_colname, v_col->'type'
            USING ERRCODE = '22023';
        END IF;
        IF v_col ? 'nullable' AND jsonb_typeof(v_col->'nullable') <> 'boolean' THEN
          RAISE EXCEPTION 'Interface declaration: column %.% "nullable" must be a boolean', v_name, v_colname
            USING ERRCODE = '22023';
        END IF;
        IF v_col ? 'references' AND (jsonb_typeof(v_col->'references') <> 'string'
             OR array_length(parse_ident(v_col->>'references'), 1) IS DISTINCT FROM 3) THEN
          RAISE EXCEPTION 'Interface declaration: column %.% "references" must be schema.table.column', v_name, v_colname
            USING ERRCODE = '22023';
        END IF;
        IF v_col ? 'keys' AND NOT metadata._interface_keys_ok(v_col->'keys') THEN
          RAISE EXCEPTION 'Interface declaration: column %.% "keys" must be a non-empty array of distinct, non-blank strings', v_name, v_colname
            USING ERRCODE = '22023';
        END IF;
        IF v_col ? 'keys_column' AND (NOT v_col ? 'keys' OR jsonb_typeof(v_col->'keys_column') <> 'string'
             OR btrim(v_col->>'keys_column') = '') THEN
          RAISE EXCEPTION 'Interface declaration: column %.% "keys_column" must be a column name, and needs "keys"', v_name, v_colname
            USING ERRCODE = '22023';
        END IF;
        v_declared_cols := v_declared_cols || v_colname;
      END LOOP;

      SELECT c.oid, c.relkind INTO v_rel, v_relkind
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = v_parts[1] AND c.relname = v_parts[2];

      IF v_rel IS NULL THEN
        v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
          'difference', 'missing_table', 'severity', 'error', 'expected', 'table');
        CONTINUE;
      END IF;
      IF v_relkind NOT IN ('r', 'p') THEN
        v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
          'difference', 'kind_mismatch', 'severity', 'error', 'expected', 'table',
          'actual', CASE v_relkind WHEN 'v' THEN 'view' WHEN 'm' THEN 'materialized view'
                                   WHEN 'f' THEN 'foreign table' WHEN 'S' THEN 'sequence'
                                   WHEN 'c' THEN 'composite type' ELSE 'relation of kind ' || v_relkind::text END);
        v_rel := NULL;
        CONTINUE;
      END IF;

      FOR v_col IN SELECT c FROM jsonb_array_elements(coalesce(v_el->'columns', '[]'::jsonb)) AS c LOOP
        v_colname := v_col->>'name';

        SELECT a.attnum, a.atttypid, a.atttypmod, a.attnotnull
          INTO v_attnum, v_atttypid, v_atttypmod, v_attnotnull
        FROM pg_attribute a
        WHERE a.attrelid = v_rel AND a.attname = v_colname AND a.attnum > 0 AND NOT a.attisdropped;

        IF NOT FOUND THEN
          v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
            'column_name', v_colname, 'difference', 'missing_column', 'severity', 'error',
            'expected', CASE WHEN v_col ? 'type'
                             THEN format_type(to_regtype(v_col->>'type'), to_regtypemod(v_col->>'type'))
                             ELSE 'column' END);
          CONTINUE;
        END IF;

        IF v_col ? 'type' THEN
          v_decl_type := to_regtype(v_col->>'type');
          v_decl_typmod := to_regtypemod(v_col->>'type');
          v_diff := metadata._interface_type_difference(v_decl_type, v_decl_typmod, v_atttypid, v_atttypmod);
          IF v_diff IS NOT NULL THEN
            v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
              'column_name', v_colname, 'difference', v_diff,
              'severity', CASE WHEN v_diff = 'widened' THEN 'info' ELSE 'error' END,
              'expected', format_type(v_decl_type, v_decl_typmod),
              'actual', format_type(v_atttypid, v_atttypmod));
          END IF;
        END IF;

        IF v_col ? 'nullable' THEN
          IF (v_col->>'nullable')::boolean AND v_attnotnull THEN
            v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
              'column_name', v_colname, 'difference', 'now_required', 'severity', 'info',
              'expected', 'nullable', 'actual', 'not null');
          ELSIF NOT (v_col->>'nullable')::boolean AND NOT v_attnotnull THEN
            v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
              'column_name', v_colname, 'difference', 'nullability_mismatch', 'severity', 'error',
              'expected', 'not null', 'actual', 'nullable');
          END IF;
        END IF;

        IF v_col ? 'references' THEN
          v_ref := v_col->>'references';
          v_ref_parts := parse_ident(v_ref);
          v_ref_rel := NULL;
          v_ref_attnum := NULL;
          SELECT c.oid INTO v_ref_rel
          FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname = v_ref_parts[1] AND c.relname = v_ref_parts[2];
          IF v_ref_rel IS NOT NULL THEN
            SELECT a.attnum INTO v_ref_attnum
            FROM pg_attribute a
            WHERE a.attrelid = v_ref_rel AND a.attname = v_ref_parts[3] AND a.attnum > 0 AND NOT a.attisdropped;
          END IF;

          IF NOT EXISTS (
            SELECT 1 FROM pg_constraint k
            WHERE k.conrelid = v_rel AND k.contype = 'f' AND k.conkey = ARRAY[v_attnum]
              AND k.confrelid = v_ref_rel AND k.confkey = ARRAY[v_ref_attnum]
          ) THEN
            -- the column's single-column FK that points elsewhere, if any
            SELECT format('%s.%s.%s', fn.nspname, fc.relname, fa.attname) INTO v_live_ref
            FROM pg_constraint k
            JOIN pg_class fc ON fc.oid = k.confrelid
            JOIN pg_namespace fn ON fn.oid = fc.relnamespace
            JOIN pg_attribute fa ON fa.attrelid = k.confrelid AND fa.attnum = k.confkey[1]
            WHERE k.conrelid = v_rel AND k.contype = 'f' AND k.conkey = ARRAY[v_attnum]
            ORDER BY k.conname
            LIMIT 1;

            v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
              'column_name', v_colname,
              'difference', CASE WHEN v_live_ref IS NULL THEN 'missing_reference' ELSE 'reference_mismatch' END,
              'severity', 'error', 'expected', v_ref, 'actual', v_live_ref);
            v_live_ref := NULL;
          END IF;
        END IF;

        -- keys the script relies on, looked up through the column's live foreign key (v0.98.0)
        IF v_col ? 'keys' THEN
          v_keys := ARRAY(SELECT jsonb_array_elements_text(v_col->'keys'));
          v_key_target := NULL;
          v_entity_type := NULL;
          SELECT k.confrelid INTO v_key_target
          FROM pg_constraint k
          WHERE k.conrelid = v_rel AND k.contype = 'f' AND k.conkey = ARRAY[v_attnum]
          ORDER BY k.conname
          LIMIT 1;

          IF v_key_target IS NULL THEN
            v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
              'column_name', v_colname, 'difference', 'keys_unresolved', 'severity', 'error',
              'expected', 'keys ' || array_to_string(v_keys, ', '), 'actual', 'the column has no foreign key');
          ELSE
            -- Status and Category columns are scoped to their type; metadata.properties covers public tables
            IF v_key_target = to_regclass('metadata.statuses') THEN
              SELECT p.status_entity_type INTO v_entity_type FROM metadata.properties p
              WHERE v_parts[1] = 'public' AND p.table_name = v_parts[2] AND p.column_name = v_colname;
            ELSIF v_key_target = to_regclass('metadata.categories') THEN
              SELECT p.category_entity_type INTO v_entity_type FROM metadata.properties p
              WHERE v_parts[1] = 'public' AND p.table_name = v_parts[2] AND p.column_name = v_colname;
            END IF;
            v_rows := v_rows || metadata._interface_key_rows('table', v_name, v_source, v_colname, v_keys,
              v_key_target, v_col->>'keys_column', v_entity_type);
          END IF;
        END IF;
      END LOOP;

      -- a table the script writes: every undeclared column must accept an omitted value
      IF coalesce((v_el->>'writes')::boolean, false) THEN
        FOR v_rec IN
          SELECT a.attname::text AS attname, format_type(a.atttypid, a.atttypmod) AS typ
          FROM pg_attribute a
          WHERE a.attrelid = v_rel AND a.attnum > 0 AND NOT a.attisdropped
            AND NOT (a.attname::text = ANY (v_declared_cols))
            AND a.attnotnull AND NOT a.atthasdef AND a.attidentity = '' AND a.attgenerated = ''
        LOOP
          v_rows := v_rows || jsonb_build_object('element', 'table', 'name', v_name, 'source', v_source,
            'column_name', v_rec.attname, 'difference', 'missing_default', 'severity', 'error',
            'expected', 'nullable or a default', 'actual', v_rec.typ || ' not null, no default');
        END LOOP;
      END IF;

      v_rel := NULL;

    -- ----------------------------------------------------------------
    -- rpc
    -- ----------------------------------------------------------------
    ELSIF v_kind = 'rpc' THEN
      v_name := v_el->>'name';
      v_parts := CASE WHEN v_name IS NULL THEN NULL ELSE parse_ident(v_name) END;
      IF v_name IS NULL OR jsonb_typeof(v_el->'name') <> 'string' OR array_length(v_parts, 1) IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'Interface declaration: rpc element % needs a schema-qualified "name"', v_idx
          USING ERRCODE = '22023';
      END IF;
      IF jsonb_typeof(v_el->'args') IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Interface declaration: rpc % needs "args" (an array of types, possibly empty)', v_name
          USING ERRCODE = '22023';
      END IF;
      v_arg_types := ARRAY[]::TEXT[];
      FOR v_arg IN SELECT a FROM jsonb_array_elements(v_el->'args') AS a LOOP
        IF jsonb_typeof(v_arg) <> 'string' OR to_regtype(v_arg #>> '{}') IS NULL THEN
          RAISE EXCEPTION 'Interface declaration: rpc % has an argument type that does not resolve: %', v_name, v_arg
            USING ERRCODE = '22023';
        END IF;
        v_arg_types := v_arg_types || to_regtype(v_arg #>> '{}')::text;
      END LOOP;

      v_returns := NULL;
      IF v_el ? 'returns' THEN
        IF jsonb_typeof(v_el->'returns') <> 'string' THEN
          RAISE EXCEPTION 'Interface declaration: rpc % "returns" must be a string', v_name USING ERRCODE = '22023';
        END IF;
        v_returns := btrim(regexp_replace(v_el->>'returns', '\s+', ' ', 'g'));
        IF lower(v_returns) LIKE 'table(%' OR lower(v_returns) LIKE 'table (%' THEN
          v_returns := lower(regexp_replace(v_returns, '\s*([(),])\s*', '\1', 'g'));
        ELSIF lower(v_returns) LIKE 'setof %' THEN
          IF to_regtype(substr(v_returns, 7)) IS NULL THEN
            RAISE EXCEPTION 'Interface declaration: rpc % "returns" does not resolve: %', v_name, v_el->>'returns'
              USING ERRCODE = '22023';
          END IF;
          v_returns := 'SETOF ' || to_regtype(substr(v_returns, 7))::text;
        ELSE
          IF to_regtype(v_returns) IS NULL THEN
            RAISE EXCEPTION 'Interface declaration: rpc % "returns" does not resolve: %', v_name, v_el->>'returns'
              USING ERRCODE = '22023';
          END IF;
          v_returns := to_regtype(v_returns)::text;
        END IF;
      END IF;

      v_sig := format('%I.%I(%s)', v_parts[1], v_parts[2], array_to_string(v_arg_types, ','));
      v_proc := to_regprocedure(v_sig);

      IF v_proc IS NULL THEN
        v_rows := v_rows || jsonb_build_object('element', 'rpc', 'name', v_name, 'source', v_source,
          'difference', 'missing_rpc', 'severity', 'error',
          'expected', format('%s(%s)', v_name, array_to_string(v_arg_types, ', ')));
      ELSIF v_returns IS NOT NULL THEN
        v_live_returns := pg_get_function_result(v_proc);
        v_returns_differ := CASE WHEN v_returns LIKE 'table(%'
                THEN lower(regexp_replace(v_live_returns, '\s*([(),])\s*', '\1', 'g')) <> v_returns
                ELSE v_live_returns <> v_returns END;
        IF v_returns_differ THEN
          v_rows := v_rows || jsonb_build_object('element', 'rpc', 'name', v_name, 'source', v_source,
            'difference', 'type_mismatch', 'severity', 'error',
            'expected', v_el->>'returns', 'actual', v_live_returns);
        END IF;
      END IF;

    -- ----------------------------------------------------------------
    -- dimension
    -- ----------------------------------------------------------------
    ELSIF v_kind = 'dimension' THEN
      IF jsonb_typeof(v_el->'key') IS DISTINCT FROM 'string' OR btrim(v_el->>'key') = '' THEN
        RAISE EXCEPTION 'Interface declaration: dimension element % needs a "key"', v_idx USING ERRCODE = '22023';
      END IF;
      IF v_el ? 'table' AND (jsonb_typeof(v_el->'table') <> 'string'
           OR array_length(parse_ident(v_el->>'table'), 1) IS DISTINCT FROM 2) THEN
        RAISE EXCEPTION 'Interface declaration: dimension % "table" must be schema-qualified', v_el->>'key'
          USING ERRCODE = '22023';
      END IF;
      IF v_el ? 'columns' THEN
        IF jsonb_typeof(v_el->'columns') <> 'object' THEN
          RAISE EXCEPTION 'Interface declaration: dimension % "columns" must be an object of column roles', v_el->>'key'
            USING ERRCODE = '22023';
        END IF;
        FOR v_key IN SELECT jsonb_object_keys(v_el->'columns') LOOP
          IF v_key NOT IN ('key', 'label', 'parent', 'active', 'external_id', 'sort')
             OR jsonb_typeof(v_el->'columns'->v_key) <> 'string' THEN
            RAISE EXCEPTION 'Interface declaration: dimension % has an unknown or non-text column role "%"', v_el->>'key', v_key
              USING ERRCODE = '22023';
          END IF;
        END LOOP;
      END IF;
      IF v_el ? 'keys' AND NOT metadata._interface_keys_ok(v_el->'keys') THEN
        RAISE EXCEPTION 'Interface declaration: dimension % "keys" must be a non-empty array of distinct, non-blank strings', v_el->>'key'
          USING ERRCODE = '22023';
      END IF;

      SELECT * INTO v_dimrow FROM metadata.dimensions WHERE dimension_key = v_el->>'key';
      IF NOT FOUND THEN
        v_rows := v_rows || jsonb_build_object('element', 'dimension', 'name', v_el->>'key', 'source', v_source,
          'difference', 'missing_dimension', 'severity', 'error', 'expected', 'registered');
        CONTINUE;
      END IF;

      IF v_el ? 'table' THEN
        v_parts := parse_ident(v_el->>'table');
        IF v_parts[1] <> v_dimrow.table_schema OR v_parts[2] <> v_dimrow.table_name THEN
          v_rows := v_rows || jsonb_build_object('element', 'dimension', 'name', v_el->>'key', 'source', v_source,
            'difference', 'dimension_mismatch', 'severity', 'error',
            'expected', 'table ' || (v_el->>'table'),
            'actual', format('table %s.%s', v_dimrow.table_schema, v_dimrow.table_name));
        END IF;
      END IF;

      -- each declared column role names the same column as the registry, and that column exists
      v_live_rel := to_regclass(format('%I.%I', v_dimrow.table_schema, v_dimrow.table_name));
      FOR v_key IN SELECT jsonb_object_keys(coalesce(v_el->'columns', '{}'::jsonb)) ORDER BY 1 LOOP
        v_declcol := v_el->'columns'->>v_key;
        v_regcol := CASE v_key
            WHEN 'key'         THEN v_dimrow.key_column
            WHEN 'label'       THEN v_dimrow.label_column
            WHEN 'parent'      THEN v_dimrow.parent_column
            WHEN 'active'      THEN v_dimrow.active_column
            WHEN 'external_id' THEN v_dimrow.external_id_column
            ELSE                    v_dimrow.sort_column
          END;
        IF v_regcol IS DISTINCT FROM v_declcol THEN
          v_rows := v_rows || jsonb_build_object('element', 'dimension', 'name', v_el->>'key', 'source', v_source,
            'column_name', v_key, 'difference', 'dimension_mismatch', 'severity', 'error',
            'expected', 'column ' || v_declcol, 'actual', coalesce('column ' || v_regcol, 'no column'));
        ELSIF v_live_rel IS NULL OR NOT EXISTS (
          SELECT 1 FROM pg_attribute a
          WHERE a.attrelid = v_live_rel AND a.attname = v_regcol AND a.attnum > 0 AND NOT a.attisdropped
        ) THEN
          v_rows := v_rows || jsonb_build_object('element', 'dimension', 'name', v_el->>'key', 'source', v_source,
            'column_name', v_key, 'difference', 'dimension_mismatch', 'severity', 'error',
            'expected', 'column ' || v_declcol, 'actual', 'the registry names a column the table no longer has');
        END IF;
      END LOOP;

      -- external ids the script relies on (v0.98.0)
      IF v_el ? 'keys' THEN
        v_keys := ARRAY(SELECT jsonb_array_elements_text(v_el->'keys'));
        IF v_live_rel IS NULL OR v_dimrow.external_id_column IS NULL THEN
          v_rows := v_rows || jsonb_build_object('element', 'dimension', 'name', v_el->>'key', 'source', v_source,
            'column_name', 'external_id', 'difference', 'keys_unresolved', 'severity', 'error',
            'expected', 'keys ' || array_to_string(v_keys, ', '),
            'actual', CASE WHEN v_live_rel IS NULL THEN 'the registered table no longer exists'
                           ELSE 'the dimension has no external_id column' END);
        ELSE
          v_rows := v_rows || metadata._interface_key_rows('dimension', v_el->>'key', v_source, 'external_id', v_keys,
            v_live_rel, v_dimrow.external_id_column, NULL);
        END IF;
      END IF;

    -- ----------------------------------------------------------------
    -- module
    -- ----------------------------------------------------------------
    ELSE
      IF jsonb_typeof(v_el->'key') IS DISTINCT FROM 'string' OR btrim(v_el->>'key') = '' THEN
        RAISE EXCEPTION 'Interface declaration: module element % needs a "key"', v_idx USING ERRCODE = '22023';
      END IF;
      IF v_el ? 'version' AND (jsonb_typeof(v_el->'version') <> 'string'
           OR v_el->>'version' !~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$') THEN
        RAISE EXCEPTION 'Interface declaration: module % "version" must be MAJOR.MINOR', v_el->>'key'
          USING ERRCODE = '22023';
      END IF;

      SELECT m.version INTO v_modver FROM metadata.modules m WHERE m.module_key = v_el->>'key';
      IF NOT FOUND THEN
        v_rows := v_rows || jsonb_build_object('element', 'module', 'name', v_el->>'key', 'source', v_source,
          'difference', 'missing_module', 'severity', 'error', 'expected', coalesce(v_el->>'version', 'installed'));
      ELSIF v_el ? 'version' THEN
        -- same major, minor at least the declared one (templates raise the major on any breaking change)
        v_decl_parts := string_to_array(v_el->>'version', '.')::int[];
        v_inst_parts := string_to_array(split_part(split_part(v_modver, '+', 1), '-', 1), '.')::int[];
        IF v_inst_parts[1] <> v_decl_parts[1] OR v_inst_parts[2] < v_decl_parts[2] THEN
          v_rows := v_rows || jsonb_build_object('element', 'module', 'name', v_el->>'key', 'source', v_source,
            'difference', 'module_version_mismatch', 'severity', 'error',
            'expected', v_el->>'version', 'actual', v_modver);
        END IF;
      END IF;
    END IF;
  END LOOP;

  RETURN QUERY
  SELECT v_template, r->>'source', r->>'element', r->>'name', r->>'column_name', r->>'difference',
         r->>'severity', r->>'expected', r->>'actual'
  FROM jsonb_array_elements(v_rows) AS r
  ORDER BY r->>'element', r->>'name', r->>'column_name' NULLS FIRST, r->>'difference', r->>'expected';
END;
$$;

COMMENT ON FUNCTION public.compare_interface(JSONB) IS
    'Compares the tables, columns, functions, dimensions and modules an install script declares it uses with the live schema; returns one row per difference (severity error or info) and none when the instance matches. Raises 22023 on a malformed declaration. See docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md. Added in v0.84.0; dimension and module elements compared since v0.85.0, the dimension sort role since v0.86.0, keys on table columns and dimensions since v0.98.0.';

-- ============================================================================
-- 4. public.assert_interface(): wording for the key differences
-- ============================================================================

CREATE OR REPLACE FUNCTION public.assert_interface(p_declared JSONB)
RETURNS VOID
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_row RECORD;
  v_line TEXT;
  v_errors TEXT[] := ARRAY[]::TEXT[];
  v_template TEXT;
BEGIN
  FOR v_row IN SELECT * FROM public.compare_interface(p_declared) LOOP
    v_template := v_row.template;
    v_line := v_row.name || coalesce('.' || v_row.column_name, '') || ': ' ||
      CASE v_row.difference
        WHEN 'missing_table'           THEN 'table is missing'
        WHEN 'kind_mismatch'           THEN format('is a %s, required a table', v_row.actual)
        WHEN 'missing_column'          THEN 'column is missing'
        WHEN 'type_mismatch'           THEN format('type %s, required %s', v_row.actual, v_row.expected)
        WHEN 'widened'                 THEN format('type %s, declared %s (widened, accepted)', v_row.actual, v_row.expected)
        WHEN 'nullability_mismatch'    THEN 'nullable, required NOT NULL'
        WHEN 'now_required'            THEN 'NOT NULL, declared nullable (accepted)'
        WHEN 'missing_reference'       THEN format('no foreign key to %s', v_row.expected)
        WHEN 'reference_mismatch'      THEN format('foreign key to %s, required %s', v_row.actual, v_row.expected)
        WHEN 'missing_default'         THEN format('%s; the script inserts rows without this column', v_row.actual)
        WHEN 'missing_dimension'       THEN 'dimension is not registered'
        WHEN 'dimension_mismatch'      THEN format('%s, required %s', v_row.actual, v_row.expected)
        WHEN 'missing_module'          THEN format('module is not installed (required %s)', v_row.expected)
        WHEN 'module_version_mismatch' THEN format('version %s, required %s or a later %s.x', v_row.actual, v_row.expected, split_part(v_row.expected, '.', 1))
        WHEN 'missing_rpc'             THEN format('function %s is missing', v_row.expected)
        WHEN 'missing_core_feature'    THEN format('requires %s, which this core version does not have', v_row.expected)
        WHEN 'missing_key'             THEN format('key %s is missing (%s)', v_row.expected, v_row.actual)
        WHEN 'inactive_key'            THEN format('key %s is %s (accepted)', v_row.expected, v_row.actual)
        WHEN 'keys_unresolved'         THEN format('cannot check %s: %s', v_row.expected, v_row.actual)
        ELSE v_row.difference
      END ||
      coalesce(' (required by ' || v_row.source || ')', '');

    IF v_row.severity = 'info' THEN
      RAISE NOTICE 'interface check for %: %', coalesce(v_template, '(unnamed)'), v_line;
    ELSE
      v_errors := v_errors || v_line;
    END IF;
  END LOOP;

  IF cardinality(v_errors) > 0 THEN
    RAISE EXCEPTION 'interface check failed for %: % %',
        coalesce(v_template, '(unnamed)'), cardinality(v_errors),
        CASE WHEN cardinality(v_errors) = 1 THEN 'difference' ELSE 'differences' END
      USING ERRCODE = '55000', DETAIL = array_to_string(v_errors, E'\n');
  END IF;
END;
$$;

COMMENT ON FUNCTION public.assert_interface(JSONB) IS
    'Runs compare_interface(): prints info rows as NOTICEs and raises SQLSTATE 55000 (one DETAIL line per difference) if any row is an error. An install script calls it before any change. Added in v0.84.0; key differences worded since v0.98.0.';

NOTIFY pgrst, 'reload schema';

COMMIT;
