-- Deploy civic_os:v0-94-0-dimension-ancestors to pg
-- requires: v0-94-0-dimension-fill-exemptions
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Adds public.dimension_ancestors(), the upward counterpart of dimension_subtree() (issue #229): a value and
-- each ancestor up to the root, nearest first, with its distance and its parent, so a report can roll a value
-- up its tree (one LATERAL call per row) and a client can show a value's path.
--
-- Rules, matching dimension_subtree():
--   - SECURITY INVOKER: RLS on the dimension table applies. The walk stops at the first parent the caller
--     cannot read; the last row's parent_id is then not NULL, which tells a caller the path was cut (design
--     decision D3). A complete path ends with parent_id NULL.
--   - Retired values are included: a retired parent is still where its children roll up to.
--   - A flat dimension returns the value alone at distance 0 with parent_id NULL. A missing value returns no
--     rows. An unknown dimension raises 22023.
--   - The CYCLE clause and a depth limit bound the walk even if the parent guard was dropped and a cycle exists.
-- Scalar only: a set-based variant waits until a measure engine needs it (design decision D4).
-- Design: docs/notes/IMPACT_REPORTING_DESIGN.md (Build amendments, 2026-12-17).

BEGIN;

CREATE FUNCTION public.dimension_ancestors(p_dimension_key TEXT, p_value_id BIGINT)
RETURNS TABLE (value_id BIGINT, distance INT, parent_id BIGINT)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_dim metadata.dimensions%ROWTYPE;
BEGIN
  SELECT * INTO v_dim FROM metadata.dimensions WHERE dimension_key = p_dimension_key;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dimension % is not registered', p_dimension_key USING ERRCODE = '22023';
  END IF;

  IF v_dim.parent_column IS NULL THEN
    RETURN QUERY EXECUTE format('SELECT %1$I::bigint, 0, NULL::bigint FROM %2$I.%3$I WHERE %1$I = $1',
                                v_dim.key_column, v_dim.table_schema, v_dim.table_name)
      USING p_value_id;
    RETURN;
  END IF;

  RETURN QUERY EXECUTE format(
    'WITH RECURSIVE up(k, depth, parent) AS ('
    '  SELECT t.%1$I::bigint, 0, t.%2$I::bigint FROM %3$I.%4$I t WHERE t.%1$I = $1'
    '  UNION ALL'
    '  SELECT t.%1$I::bigint, u.depth + 1, t.%2$I::bigint FROM %3$I.%4$I t JOIN up u ON t.%1$I = u.parent'
    '  WHERE u.depth < 10000'
    ') CYCLE k SET is_cycle USING path '
    'SELECT k, depth, parent FROM up WHERE NOT is_cycle ORDER BY depth',
    v_dim.key_column, v_dim.parent_column, v_dim.table_schema, v_dim.table_name)
    USING p_value_id;
END;
$$;

COMMENT ON FUNCTION public.dimension_ancestors(TEXT, BIGINT) IS
    'The given dimension value and its ancestors that the caller can read (RLS applies), nearest first: value_id, distance (0 for the value), parent_id. The walk stops at a parent the caller cannot read, so a last row with a non-NULL parent_id means the path was cut. Retired values are included. Bounded by the CYCLE clause and a depth limit. Added in v0.94.0.';

REVOKE EXECUTE ON FUNCTION public.dimension_ancestors(TEXT, BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dimension_ancestors(TEXT, BIGINT) TO web_anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
