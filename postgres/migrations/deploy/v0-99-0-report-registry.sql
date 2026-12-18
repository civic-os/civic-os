-- Deploy civic_os:v0-99-0-report-registry
-- Requires: v0-99-0-report-helpers
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later

-- v0.99.0 -- The report registry (issue #298). Design: docs/notes/IMPACT_REPORTING_DESIGN.md, Amendment
-- (2026-12-18).
--
-- Report VIEWs are ordinary SQL that packs and integrators write and own. The registry maps stable keys to
-- the VIEW and columns that are current, so a VIEW can be renamed, split or rewritten without editing the
-- widgets that read it: widgets name a report key and measure and axis keys, never a VIEW or a column.
--
--   metadata.report_views, report_view_measures, report_view_axes   the registry, written only through
--                                                                     register_report_view()
--   public.register_report_view(jsonb)                                replaces one report's rows; no DDL
--   public.unregister_report_view(text)                               deletes one report
--   public.schema_report_views                                        the client view, labels translated
--   metadata.reports_version                                          stamped by every registry write
--   public.schema_cache_versions                                      gains a 'reports' row
--   metadata.translate_widget_config()                                translates a stat card's config.label
--   public.get_translation_defaults()                                 lists the registry labels and the
--                                                                     stat card label
--
-- Registration creates no DDL, so the guard is metadata._is_db_admin() (an admin JWT or the deployment role),
-- unlike register_dimension(), which installs triggers. A re-registration or an unregistration that leaves a
-- stat card naming a key that no longer exists still succeeds, with a NOTICE naming the dashboard and widget.
--
-- Framework migration: no schema decision (ADR) is recorded.

BEGIN;

-- ============================================================================
-- 1. TABLES
-- ============================================================================

CREATE TABLE metadata.report_views (
    report_key TEXT PRIMARY KEY CHECK (report_key ~ '^[a-z][a-z0-9_]*$' AND length(report_key) <= 63),
    view_name NAME NOT NULL,
    pack_key TEXT,
    display_name TEXT NOT NULL CHECK (btrim(display_name) <> ''),
    description TEXT,
    grain_columns NAME[] NOT NULL,
    period_column NAME NOT NULL,
    bucket_kind_column NAME,
    runs_as TEXT NOT NULL CHECK (runs_as IN ('invoker', 'owner')),
    runs_as_reason TEXT,
    default_measure_key TEXT NOT NULL,
    default_bucket_kind TEXT NOT NULL CHECK (default_bucket_kind IN ('month', 'quarter', 'year', 'fiscal_year')),
    default_period TEXT NOT NULL DEFAULT 'current' CHECK (default_period IN ('current', 'previous', 'last_complete')),
    default_comparison TEXT NOT NULL DEFAULT 'none' CHECK (default_comparison IN ('none', 'prior_period', 'prior_year')),
    sort_order INT NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE metadata.report_views IS
    'Report registry: one row per report, mapping a stable report_key to the current VIEW in public, the columns that make a row unique (grain_columns), its period and bucket-kind columns, and the stat card defaults. runs_as is read from the VIEW''s security_invoker option at registration. Written only by register_report_view(). Added in v0.99.0.';

CREATE TABLE metadata.report_view_measures (
    report_key TEXT NOT NULL REFERENCES metadata.report_views(report_key) ON DELETE CASCADE,
    measure_key TEXT NOT NULL CHECK (measure_key ~ '^[a-z][a-z0-9_]*$' AND length(measure_key) <= 63),
    column_name NAME NOT NULL,
    display_name TEXT NOT NULL CHECK (btrim(display_name) <> ''),
    unit_label TEXT,
    format TEXT NOT NULL DEFAULT 'number' CHECK (format IN ('number', 'money', 'percent', 'hours')),
    additivity TEXT NOT NULL CHECK (additivity IN ('additive', 'snapshot', 'non_additive')),
    cell_size_column NAME,
    suppressed_column NAME,
    trend TEXT NOT NULL DEFAULT 'neutral' CHECK (trend IN ('up_is_good', 'down_is_good', 'neutral')),
    sort_order INT NOT NULL DEFAULT 0,
    PRIMARY KEY (report_key, measure_key)
);

COMMENT ON TABLE metadata.report_view_measures IS
    'Report registry: the measures of each report. column_name is the VIEW column; additivity tells charts and exports whether totals may be summed (additive across axes and periods, snapshot across axes only, non_additive never); suppressed_column is the VIEW''s boolean small-cell flag; trend colors the stat card''s comparison. Added in v0.99.0.';

CREATE TABLE metadata.report_view_axes (
    report_key TEXT NOT NULL REFERENCES metadata.report_views(report_key) ON DELETE CASCADE,
    axis_key TEXT NOT NULL CHECK (axis_key ~ '^[a-z][a-z0-9_]*$' AND length(axis_key) <= 63),
    column_name NAME NOT NULL,
    display_name TEXT NOT NULL CHECK (btrim(display_name) <> ''),
    dimension_key TEXT,
    is_demographic BOOLEAN NOT NULL DEFAULT FALSE,
    rollup TEXT NOT NULL CHECK (rollup IN ('includes_descendants', 'leaf')),
    all_values_column NAME,
    default_pin TEXT,
    sort_order INT NOT NULL DEFAULT 0,
    PRIMARY KEY (report_key, axis_key)
);

COMMENT ON TABLE metadata.report_view_axes IS
    'Report registry: the breakdown axes of each report. dimension_key names a registered dimension (NULL for a plain breakdown); rollup is includes_descendants when a parent''s row counts its subtree; all_values_column is the VIEW''s boolean marking the all-values row (a NULL axis value is not enough on a fill-exempt axis); default_pin is the value a stat card pins when the widget does not (NULL: the all-values row). Added in v0.99.0.';

-- Reads are open: a public dashboard's stat card reads the registry before the report. Writes go through
-- register_report_view() only, so the API roles get no write grants.
ALTER TABLE metadata.report_views ENABLE ROW LEVEL SECURITY;
ALTER TABLE metadata.report_view_measures ENABLE ROW LEVEL SECURITY;
ALTER TABLE metadata.report_view_axes ENABLE ROW LEVEL SECURITY;

CREATE POLICY report_views_select ON metadata.report_views FOR SELECT TO web_anon, authenticated USING (TRUE);
CREATE POLICY report_view_measures_select ON metadata.report_view_measures FOR SELECT TO web_anon, authenticated USING (TRUE);
CREATE POLICY report_view_axes_select ON metadata.report_view_axes FOR SELECT TO web_anon, authenticated USING (TRUE);

GRANT SELECT ON metadata.report_views, metadata.report_view_measures, metadata.report_view_axes TO web_anon, authenticated;

-- ============================================================================
-- 2. CACHE VERSION STAMP
-- ============================================================================
-- A singleton stamp rather than MAX(updated_at): unregistering deletes rows, which MAX(updated_at) cannot
-- see (the v0.81.1 translations_version pattern). The registry has no write grants, so a statement that
-- changes no row cannot come from an API caller, and the triggers stamp without reading transition tables.

CREATE TABLE metadata.reports_version (
    singleton BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK (singleton),
    changed_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

INSERT INTO metadata.reports_version (singleton, changed_at) VALUES (TRUE, clock_timestamp());

COMMENT ON TABLE metadata.reports_version IS
    'Single row: when the report registry last changed. Read by schema_cache_versions as the reports version. Added in v0.99.0.';

CREATE FUNCTION metadata.reports_stamp_version()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
BEGIN
  INSERT INTO metadata.reports_version (singleton, changed_at) VALUES (TRUE, clock_timestamp())
  ON CONFLICT (singleton) DO UPDATE SET changed_at = EXCLUDED.changed_at;
  RETURN NULL;
END;
$$;

COMMENT ON FUNCTION metadata.reports_stamp_version() IS
    'Statement-level AFTER trigger of the three report registry tables: stamps metadata.reports_version. Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION metadata.reports_stamp_version() FROM PUBLIC;

CREATE TRIGGER report_views_stamp_version
    AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON metadata.report_views
    FOR EACH STATEMENT EXECUTE FUNCTION metadata.reports_stamp_version();

CREATE TRIGGER report_view_measures_stamp_version
    AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON metadata.report_view_measures
    FOR EACH STATEMENT EXECUTE FUNCTION metadata.reports_stamp_version();

CREATE TRIGGER report_view_axes_stamp_version
    AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON metadata.report_view_axes
    FOR EACH STATEMENT EXECUTE FUNCTION metadata.reports_stamp_version();

-- ============================================================================
-- 3. REGISTRATION
-- ============================================================================

-- Shared by register and unregister: one NOTICE per stat card widget that names p_report_key and, when
-- p_measure_keys / p_axis_keys are given, uses a measure or pin key outside them. NULL arrays: every widget
-- naming the report (unregister).
CREATE FUNCTION metadata._report_widget_notices(p_report_key TEXT, p_measure_keys TEXT[], p_axis_keys TEXT[])
RETURNS VOID
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
DECLARE
  v_w RECORD;
  v_pin TEXT;
BEGIN
  FOR v_w IN
    SELECT w.id, w.config, d.id AS dashboard_id, d.display_name AS dashboard_name
    FROM metadata.dashboard_widgets w
    JOIN metadata.dashboards d ON d.id = w.dashboard_id
    WHERE w.widget_type = 'stat_card' AND w.config ->> 'report' = p_report_key
    ORDER BY d.id, w.id
  LOOP
    IF p_measure_keys IS NULL THEN
      RAISE NOTICE 'Report "%" is unregistered, but dashboard "%" (id %) widget % still names it',
        p_report_key, v_w.dashboard_name, v_w.dashboard_id, v_w.id;
      CONTINUE;
    END IF;
    IF jsonb_typeof(v_w.config -> 'measure') = 'string'
       AND NOT (v_w.config ->> 'measure') = ANY (p_measure_keys) THEN
      RAISE NOTICE 'Report "%" no longer has measure "%", which dashboard "%" (id %) widget % names',
        p_report_key, v_w.config ->> 'measure', v_w.dashboard_name, v_w.dashboard_id, v_w.id;
    END IF;
    IF jsonb_typeof(v_w.config -> 'pins') = 'object' THEN
      FOR v_pin IN SELECT jsonb_object_keys(v_w.config -> 'pins') ORDER BY 1 LOOP
        IF NOT v_pin = ANY (p_axis_keys) THEN
          RAISE NOTICE 'Report "%" no longer has axis "%", which dashboard "%" (id %) widget % pins',
            p_report_key, v_pin, v_w.dashboard_name, v_w.dashboard_id, v_w.id;
        END IF;
      END LOOP;
    END IF;
  END LOOP;
END;
$$;

COMMENT ON FUNCTION metadata._report_widget_notices(TEXT, TEXT[], TEXT[]) IS
    'Raises a NOTICE for each stat card widget naming the report that uses a measure or pin key outside the given keys (NULL keys: every widget naming the report). Called by register_report_view() and unregister_report_view(). Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION metadata._report_widget_notices(TEXT, TEXT[], TEXT[]) FROM PUBLIC;

CREATE FUNCTION public.register_report_view(p_report JSONB)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  c_top_keys CONSTANT TEXT[] := ARRAY['report_key', 'view_name', 'pack_key', 'display_name', 'description',
    'grain_columns', 'period_column', 'bucket_kind_column', 'runs_as_reason', 'default_measure_key',
    'default_bucket_kind', 'default_period', 'default_comparison', 'sort_order', 'measures', 'axes'];
  c_measure_keys CONSTANT TEXT[] := ARRAY['measure_key', 'column_name', 'display_name', 'unit_label', 'format',
    'additivity', 'cell_size_column', 'suppressed_column', 'trend', 'sort_order'];
  c_axis_keys CONSTANT TEXT[] := ARRAY['axis_key', 'column_name', 'display_name', 'dimension_key',
    'is_demographic', 'rollup', 'all_values_column', 'default_pin', 'sort_order'];
  c_key_pattern CONSTANT TEXT := '^[a-z][a-z0-9_]*$';
  v_key TEXT;
  v_view_name TEXT;
  v_rel OID;
  v_runs_as TEXT;
  v_display TEXT;
  v_grain NAME[];
  v_period NAME;
  v_bucket_col NAME;
  v_default_measure TEXT;
  v_default_bucket TEXT;
  v_default_period TEXT;
  v_default_comparison TEXT;
  v_measures JSONB;
  v_axes JSONB;
  v_m JSONB;
  v_a JSONB;
  v_i INT;
  v_k TEXT;
  v_col TEXT;
  v_val TEXT;
  v_measure_keys TEXT[] := ARRAY[]::TEXT[];
  v_axis_keys TEXT[] := ARRAY[]::TEXT[];
  v_covered NAME[];
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Only an admin or the deployment role can register a report view'
      USING ERRCODE = '42501';
  END IF;

  IF p_report IS NULL OR jsonb_typeof(p_report) <> 'object' THEN
    RAISE EXCEPTION 'register_report_view() takes a JSON object' USING ERRCODE = '22023';
  END IF;
  FOR v_k IN SELECT jsonb_object_keys(p_report) LOOP
    IF NOT v_k = ANY (c_top_keys) THEN
      RAISE EXCEPTION 'Unknown report field "%"', v_k USING ERRCODE = '22023';
    END IF;
  END LOOP;

  -- Keys
  v_key := p_report ->> 'report_key';
  IF v_key IS NULL OR v_key !~ c_key_pattern OR length(v_key) > 63 THEN
    RAISE EXCEPTION 'report_key must be lowercase letters, digits and underscores, starting with a letter (got %)',
      coalesce(quote_literal(v_key), 'NULL') USING ERRCODE = '22023';
  END IF;
  v_display := p_report ->> 'display_name';
  IF v_display IS NULL OR btrim(v_display) = '' THEN
    RAISE EXCEPTION 'Report "%": display_name is required', v_key USING ERRCODE = '22023';
  END IF;

  -- The VIEW, and runs_as from its security_invoker option
  v_view_name := p_report ->> 'view_name';
  IF v_view_name IS NULL THEN
    RAISE EXCEPTION 'Report "%": view_name is required', v_key USING ERRCODE = '22023';
  END IF;
  SELECT c.oid,
         CASE WHEN EXISTS (
           SELECT 1 FROM unnest(c.reloptions) o
           WHERE lower(o) IN ('security_invoker=true', 'security_invoker=on', 'security_invoker=1',
                              'security_invoker=yes'))
         THEN 'invoker' ELSE 'owner' END
    INTO v_rel, v_runs_as
  FROM pg_class c
  WHERE c.relnamespace = 'public'::regnamespace AND c.relname = v_view_name AND c.relkind = 'v';
  IF v_rel IS NULL THEN
    RAISE EXCEPTION 'Report "%": view_name "%" is not a VIEW in public', v_key, v_view_name
      USING ERRCODE = '22023';
  END IF;

  -- Column roles. Each named column must exist in the VIEW.
  IF jsonb_typeof(p_report -> 'grain_columns') <> 'array' OR jsonb_array_length(p_report -> 'grain_columns') = 0 THEN
    RAISE EXCEPTION 'Report "%": grain_columns must be a non-empty array of column names', v_key
      USING ERRCODE = '22023';
  END IF;
  SELECT array_agg(x::NAME ORDER BY n) INTO v_grain
  FROM jsonb_array_elements_text(p_report -> 'grain_columns') WITH ORDINALITY AS t(x, n);
  v_period := p_report ->> 'period_column';
  IF v_period IS NULL THEN
    RAISE EXCEPTION 'Report "%": period_column is required', v_key USING ERRCODE = '22023';
  END IF;
  v_bucket_col := p_report ->> 'bucket_kind_column';

  FOR v_col IN
    SELECT unnest(v_grain) UNION ALL SELECT v_period UNION ALL SELECT v_bucket_col
  LOOP
    IF v_col IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM pg_attribute a
      WHERE a.attrelid = v_rel AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped
    ) THEN
      RAISE EXCEPTION 'Report "%": VIEW "%" has no column "%"', v_key, v_view_name, v_col
        USING ERRCODE = '22023';
    END IF;
  END LOOP;

  -- Defaults
  v_default_bucket := p_report ->> 'default_bucket_kind';
  IF v_default_bucket IS NULL OR v_default_bucket NOT IN ('month', 'quarter', 'year', 'fiscal_year') THEN
    RAISE EXCEPTION 'Report "%": default_bucket_kind must be month, quarter, year or fiscal_year', v_key
      USING ERRCODE = '22023';
  END IF;
  v_default_period := coalesce(p_report ->> 'default_period', 'current');
  IF v_default_period NOT IN ('current', 'previous', 'last_complete') THEN
    RAISE EXCEPTION 'Report "%": default_period must be current, previous or last_complete', v_key
      USING ERRCODE = '22023';
  END IF;
  v_default_comparison := coalesce(p_report ->> 'default_comparison', 'none');
  IF v_default_comparison NOT IN ('none', 'prior_period', 'prior_year') THEN
    RAISE EXCEPTION 'Report "%": default_comparison must be none, prior_period or prior_year', v_key
      USING ERRCODE = '22023';
  END IF;

  -- Measures
  v_measures := p_report -> 'measures';
  IF v_measures IS NULL OR jsonb_typeof(v_measures) <> 'array' OR jsonb_array_length(v_measures) = 0 THEN
    RAISE EXCEPTION 'Report "%": measures must be a non-empty array', v_key USING ERRCODE = '22023';
  END IF;
  FOR v_i IN 0 .. jsonb_array_length(v_measures) - 1 LOOP
    v_m := v_measures -> v_i;
    IF jsonb_typeof(v_m) <> 'object' THEN
      RAISE EXCEPTION 'Report "%": each measure must be an object', v_key USING ERRCODE = '22023';
    END IF;
    FOR v_k IN SELECT jsonb_object_keys(v_m) LOOP
      IF NOT v_k = ANY (c_measure_keys) THEN
        RAISE EXCEPTION 'Report "%": unknown measure field "%"', v_key, v_k USING ERRCODE = '22023';
      END IF;
    END LOOP;
    v_val := v_m ->> 'measure_key';
    IF v_val IS NULL OR v_val !~ c_key_pattern OR length(v_val) > 63 THEN
      RAISE EXCEPTION 'Report "%": measure_key must be lowercase letters, digits and underscores, starting with a letter (got %)',
        v_key, coalesce(quote_literal(v_val), 'NULL') USING ERRCODE = '22023';
    END IF;
    IF v_val = ANY (v_measure_keys) THEN
      RAISE EXCEPTION 'Report "%": measure "%" is listed twice', v_key, v_val USING ERRCODE = '22023';
    END IF;
    v_measure_keys := v_measure_keys || v_val;
    IF coalesce(btrim(v_m ->> 'display_name'), '') = '' THEN
      RAISE EXCEPTION 'Report "%": measure "%" needs a display_name', v_key, v_val USING ERRCODE = '22023';
    END IF;
    IF coalesce(v_m ->> 'format', 'number') NOT IN ('number', 'money', 'percent', 'hours') THEN
      RAISE EXCEPTION 'Report "%": measure "%" format must be number, money, percent or hours', v_key, v_val
        USING ERRCODE = '22023';
    END IF;
    IF (v_m ->> 'additivity') IS NULL OR (v_m ->> 'additivity') NOT IN ('additive', 'snapshot', 'non_additive') THEN
      RAISE EXCEPTION 'Report "%": measure "%" additivity must be additive, snapshot or non_additive', v_key, v_val
        USING ERRCODE = '22023';
    END IF;
    IF coalesce(v_m ->> 'trend', 'neutral') NOT IN ('up_is_good', 'down_is_good', 'neutral') THEN
      RAISE EXCEPTION 'Report "%": measure "%" trend must be up_is_good, down_is_good or neutral', v_key, v_val
        USING ERRCODE = '22023';
    END IF;
    IF (v_m ->> 'column_name') IS NULL THEN
      RAISE EXCEPTION 'Report "%": measure "%" needs a column_name', v_key, v_val USING ERRCODE = '22023';
    END IF;
    FOR v_col IN SELECT v_m ->> 'column_name' UNION ALL SELECT v_m ->> 'cell_size_column' LOOP
      IF v_col IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = v_rel AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped
      ) THEN
        RAISE EXCEPTION 'Report "%": VIEW "%" has no column "%" (measure "%")', v_key, v_view_name, v_col, v_val
          USING ERRCODE = '22023';
      END IF;
    END LOOP;
    v_col := v_m ->> 'suppressed_column';
    IF v_col IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM pg_attribute a
      WHERE a.attrelid = v_rel AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped
        AND a.atttypid = 'boolean'::regtype
    ) THEN
      RAISE EXCEPTION 'Report "%": VIEW "%" has no boolean column "%" (measure "%" suppressed_column)',
        v_key, v_view_name, v_col, v_val USING ERRCODE = '22023';
    END IF;
  END LOOP;

  v_default_measure := coalesce(p_report ->> 'default_measure_key', v_measure_keys[1]);
  IF NOT v_default_measure = ANY (v_measure_keys) THEN
    RAISE EXCEPTION 'Report "%": default_measure_key "%" is not one of its measures', v_key, v_default_measure
      USING ERRCODE = '22023';
  END IF;

  -- Axes
  v_axes := coalesce(p_report -> 'axes', '[]'::JSONB);
  IF jsonb_typeof(v_axes) <> 'array' THEN
    RAISE EXCEPTION 'Report "%": axes must be an array', v_key USING ERRCODE = '22023';
  END IF;
  v_covered := ARRAY[v_period]::NAME[] || CASE WHEN v_bucket_col IS NULL THEN ARRAY[]::NAME[] ELSE ARRAY[v_bucket_col] END;
  FOR v_i IN 0 .. jsonb_array_length(v_axes) - 1 LOOP
    v_a := v_axes -> v_i;
    IF jsonb_typeof(v_a) <> 'object' THEN
      RAISE EXCEPTION 'Report "%": each axis must be an object', v_key USING ERRCODE = '22023';
    END IF;
    FOR v_k IN SELECT jsonb_object_keys(v_a) LOOP
      IF NOT v_k = ANY (c_axis_keys) THEN
        RAISE EXCEPTION 'Report "%": unknown axis field "%"', v_key, v_k USING ERRCODE = '22023';
      END IF;
    END LOOP;
    v_val := v_a ->> 'axis_key';
    IF v_val IS NULL OR v_val !~ c_key_pattern OR length(v_val) > 63 THEN
      RAISE EXCEPTION 'Report "%": axis_key must be lowercase letters, digits and underscores, starting with a letter (got %)',
        v_key, coalesce(quote_literal(v_val), 'NULL') USING ERRCODE = '22023';
    END IF;
    IF v_val = ANY (v_axis_keys) THEN
      RAISE EXCEPTION 'Report "%": axis "%" is listed twice', v_key, v_val USING ERRCODE = '22023';
    END IF;
    v_axis_keys := v_axis_keys || v_val;
    IF coalesce(btrim(v_a ->> 'display_name'), '') = '' THEN
      RAISE EXCEPTION 'Report "%": axis "%" needs a display_name', v_key, v_val USING ERRCODE = '22023';
    END IF;
    IF (v_a ->> 'rollup') IS NOT NULL AND (v_a ->> 'rollup') NOT IN ('includes_descendants', 'leaf') THEN
      RAISE EXCEPTION 'Report "%": axis "%" rollup must be includes_descendants or leaf', v_key, v_val
        USING ERRCODE = '22023';
    END IF;
    IF (v_a ->> 'dimension_key') IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM metadata.dimensions d WHERE d.dimension_key = v_a ->> 'dimension_key') THEN
      RAISE EXCEPTION 'Report "%": axis "%" names dimension "%", which is not registered', v_key, v_val,
        v_a ->> 'dimension_key' USING ERRCODE = '22023';
    END IF;
    IF (v_a ->> 'column_name') IS NULL THEN
      RAISE EXCEPTION 'Report "%": axis "%" needs a column_name', v_key, v_val USING ERRCODE = '22023';
    END IF;
    v_col := v_a ->> 'column_name';
    IF NOT EXISTS (
      SELECT 1 FROM pg_attribute a
      WHERE a.attrelid = v_rel AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped
    ) THEN
      RAISE EXCEPTION 'Report "%": VIEW "%" has no column "%" (axis "%")', v_key, v_view_name, v_col, v_val
        USING ERRCODE = '22023';
    END IF;
    v_covered := v_covered || v_col::NAME;
    v_col := v_a ->> 'all_values_column';
    IF v_col IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid = v_rel AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped
          AND a.atttypid = 'boolean'::regtype
      ) THEN
        RAISE EXCEPTION 'Report "%": VIEW "%" has no boolean column "%" (axis "%" all_values_column)',
          v_key, v_view_name, v_col, v_val USING ERRCODE = '22023';
      END IF;
      v_covered := v_covered || v_col::NAME;
    END IF;
  END LOOP;

  -- Every grain column must have a role, so a stat card can pin each one and read exactly one row, and the
  -- period column must be part of the grain.
  FOR v_col IN SELECT unnest(v_grain) LOOP
    IF NOT v_col::NAME = ANY (v_covered) THEN
      RAISE EXCEPTION 'Report "%": grain column "%" is not the period column, the bucket kind column, an axis column or an axis''s all_values_column',
        v_key, v_col USING ERRCODE = '22023';
    END IF;
  END LOOP;
  IF NOT v_period = ANY (v_grain) THEN
    RAISE EXCEPTION 'Report "%": the period column "%" must be one of grain_columns', v_key, v_period
      USING ERRCODE = '22023';
  END IF;
  IF v_bucket_col IS NOT NULL AND NOT v_bucket_col = ANY (v_grain) THEN
    RAISE EXCEPTION 'Report "%": the bucket kind column "%" must be one of grain_columns', v_key, v_bucket_col
      USING ERRCODE = '22023';
  END IF;

  -- Warn about stat cards the new key set leaves behind, then replace the report's rows.
  PERFORM metadata._report_widget_notices(v_key, v_measure_keys, v_axis_keys);

  INSERT INTO metadata.report_views (
    report_key, view_name, pack_key, display_name, description, grain_columns, period_column,
    bucket_kind_column, runs_as, runs_as_reason, default_measure_key, default_bucket_kind, default_period,
    default_comparison, sort_order, updated_at)
  VALUES (
    v_key, v_view_name, p_report ->> 'pack_key', v_display, p_report ->> 'description', v_grain, v_period,
    v_bucket_col, v_runs_as, p_report ->> 'runs_as_reason', v_default_measure, v_default_bucket,
    v_default_period, v_default_comparison, coalesce((p_report ->> 'sort_order')::INT, 0), NOW())
  ON CONFLICT (report_key) DO UPDATE SET
    view_name = EXCLUDED.view_name, pack_key = EXCLUDED.pack_key, display_name = EXCLUDED.display_name,
    description = EXCLUDED.description, grain_columns = EXCLUDED.grain_columns,
    period_column = EXCLUDED.period_column, bucket_kind_column = EXCLUDED.bucket_kind_column,
    runs_as = EXCLUDED.runs_as, runs_as_reason = EXCLUDED.runs_as_reason,
    default_measure_key = EXCLUDED.default_measure_key, default_bucket_kind = EXCLUDED.default_bucket_kind,
    default_period = EXCLUDED.default_period, default_comparison = EXCLUDED.default_comparison,
    sort_order = EXCLUDED.sort_order, updated_at = NOW();

  DELETE FROM metadata.report_view_measures WHERE report_key = v_key;
  DELETE FROM metadata.report_view_axes WHERE report_key = v_key;

  INSERT INTO metadata.report_view_measures (
    report_key, measure_key, column_name, display_name, unit_label, format, additivity, cell_size_column,
    suppressed_column, trend, sort_order)
  SELECT v_key, m ->> 'measure_key', m ->> 'column_name', m ->> 'display_name', m ->> 'unit_label',
         coalesce(m ->> 'format', 'number'), m ->> 'additivity', m ->> 'cell_size_column',
         m ->> 'suppressed_column', coalesce(m ->> 'trend', 'neutral'),
         coalesce((m ->> 'sort_order')::INT, n::INT * 10)
  FROM jsonb_array_elements(v_measures) WITH ORDINALITY AS t(m, n);

  INSERT INTO metadata.report_view_axes (
    report_key, axis_key, column_name, display_name, dimension_key, is_demographic, rollup,
    all_values_column, default_pin, sort_order)
  SELECT v_key, a ->> 'axis_key', a ->> 'column_name', a ->> 'display_name', a ->> 'dimension_key',
         coalesce((a ->> 'is_demographic')::BOOLEAN, FALSE),
         coalesce(a ->> 'rollup', CASE WHEN a ->> 'dimension_key' IS NULL THEN 'leaf' ELSE 'includes_descendants' END),
         a ->> 'all_values_column', a ->> 'default_pin',
         coalesce((a ->> 'sort_order')::INT, n::INT * 10)
  FROM jsonb_array_elements(v_axes) WITH ORDINALITY AS t(a, n);
END;
$$;

COMMENT ON FUNCTION public.register_report_view(JSONB) IS
    'Registers or replaces one report in the report registry: its VIEW, grain, period and bucket-kind columns, defaults, measures and axes, given as one JSON object. Checks that the VIEW and every named column exist and reads runs_as from the VIEW''s security_invoker option; creates no DDL. Raises a NOTICE for each stat card that names a measure or pin key the new registration drops. Admin JWT or the deployment role. Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION public.register_report_view(JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_report_view(JSONB) TO authenticated;

CREATE FUNCTION public.unregister_report_view(p_report_key TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Only an admin or the deployment role can unregister a report view'
      USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM metadata.report_views WHERE report_key = p_report_key) THEN
    RAISE EXCEPTION 'Report "%" is not registered', p_report_key USING ERRCODE = '22023';
  END IF;
  PERFORM metadata._report_widget_notices(p_report_key, NULL, NULL);
  DELETE FROM metadata.report_views WHERE report_key = p_report_key;
END;
$$;

COMMENT ON FUNCTION public.unregister_report_view(TEXT) IS
    'Removes one report from the report registry (its measures and axes cascade). The VIEW itself is left alone. Raises a NOTICE for each stat card that still names the report. Admin JWT or the deployment role. Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION public.unregister_report_view(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.unregister_report_view(TEXT) TO authenticated;

-- ============================================================================
-- 4. CLIENT VIEW
-- ============================================================================
-- Labels go through metadata.t() under source types report_view (<report>.display_name, .description),
-- report_view_measure (<report>.<measure>.display_name, .unit_label) and report_view_axis
-- (<report>.<axis>.display_name). missing_columns names registered columns the VIEW no longer has (a VIEW
-- changed outside registration, or dropped); clients treat measures and axes that use one as missing.

CREATE VIEW public.schema_report_views
WITH (security_invoker = true) AS
SELECT
    r.report_key,
    r.view_name,
    r.pack_key,
    metadata.t('report_view', r.report_key || '.display_name', r.display_name) AS display_name,
    CASE WHEN r.description IS NOT NULL
         THEN metadata.t('report_view', r.report_key || '.description', r.description) END AS description,
    r.grain_columns,
    r.period_column,
    r.bucket_kind_column,
    r.runs_as,
    r.default_measure_key,
    r.default_bucket_kind,
    r.default_period,
    r.default_comparison,
    r.sort_order,
    coalesce((
      SELECT jsonb_agg(jsonb_build_object(
               'measure_key', m.measure_key,
               'column_name', m.column_name,
               'display_name', metadata.t('report_view_measure', r.report_key || '.' || m.measure_key || '.display_name', m.display_name),
               'unit_label', CASE WHEN m.unit_label IS NOT NULL
                                  THEN metadata.t('report_view_measure', r.report_key || '.' || m.measure_key || '.unit_label', m.unit_label) END,
               'format', m.format,
               'additivity', m.additivity,
               'cell_size_column', m.cell_size_column,
               'suppressed_column', m.suppressed_column,
               'trend', m.trend,
               'sort_order', m.sort_order)
             ORDER BY m.sort_order, m.measure_key)
      FROM metadata.report_view_measures m
      WHERE m.report_key = r.report_key), '[]'::JSONB) AS measures,
    coalesce((
      SELECT jsonb_agg(jsonb_build_object(
               'axis_key', a.axis_key,
               'column_name', a.column_name,
               'display_name', metadata.t('report_view_axis', r.report_key || '.' || a.axis_key || '.display_name', a.display_name),
               'dimension_key', a.dimension_key,
               'is_demographic', a.is_demographic,
               'rollup', a.rollup,
               'all_values_column', a.all_values_column,
               'default_pin', a.default_pin,
               'sort_order', a.sort_order)
             ORDER BY a.sort_order, a.axis_key)
      FROM metadata.report_view_axes a
      WHERE a.report_key = r.report_key), '[]'::JSONB) AS axes,
    ARRAY(
      SELECT DISTINCT col
      FROM (
        SELECT unnest(r.grain_columns) AS col
        UNION ALL SELECT r.period_column
        UNION ALL SELECT r.bucket_kind_column
        UNION ALL SELECT unnest(ARRAY[m.column_name, m.cell_size_column, m.suppressed_column])
          FROM metadata.report_view_measures m WHERE m.report_key = r.report_key
        UNION ALL SELECT unnest(ARRAY[a.column_name, a.all_values_column])
          FROM metadata.report_view_axes a WHERE a.report_key = r.report_key
      ) cols
      WHERE col IS NOT NULL
        AND NOT EXISTS (
          SELECT 1 FROM pg_catalog.pg_attribute att
          WHERE att.attrelid = to_regclass(format('public.%I', r.view_name))
            AND att.attname = col AND att.attnum > 0 AND NOT att.attisdropped)
      ORDER BY col
    )::NAME[] AS missing_columns
FROM metadata.report_views r
ORDER BY r.sort_order, r.report_key;

COMMENT ON VIEW public.schema_report_views IS
    'The report registry for clients: one row per report with its VIEW, grain, period and bucket-kind columns, defaults, measures and axes (JSON arrays, labels translated through metadata.t()), and missing_columns (registered columns the VIEW no longer has). Added in v0.99.0.';

GRANT SELECT ON public.schema_report_views TO web_anon, authenticated;

-- ============================================================================
-- 5. schema_cache_versions: a 'reports' row
-- ============================================================================
-- v0.86.0 body plus the reports row. CREATE OR REPLACE keeps the view's owner, grants and options (it stays
-- a definer view, allowlisted in tests/functional/view-security-guard-test.sh).

CREATE OR REPLACE VIEW public.schema_cache_versions AS
SELECT 'entities'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(entities.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities), ( SELECT COALESCE(max(permissions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permissions), ( SELECT COALESCE(max(roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.roles), ( SELECT COALESCE(max(permission_roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permission_roles)) AS version
UNION ALL
 SELECT 'properties'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(properties.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.properties), ( SELECT COALESCE(max(validations.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.validations), ( SELECT COALESCE(max(dimensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.dimensions)) AS version
UNION ALL
 SELECT 'constraint_messages'::text AS cache_name,
    ( SELECT COALESCE(max(constraint_messages.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.constraint_messages) AS version
UNION ALL
 SELECT 'introspection'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(rpc_functions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_functions), ( SELECT COALESCE(max(database_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.database_triggers), ( SELECT COALESCE(max(rpc_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_entity_effects), ( SELECT COALESCE(max(trigger_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.trigger_entity_effects), ( SELECT COALESCE(max(notification_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.notification_triggers)) AS version
UNION ALL
 SELECT 'categories'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(categories.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.categories), ( SELECT COALESCE(max(category_groups.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.category_groups)) AS version
UNION ALL
 SELECT 'translations'::text AS cache_name,
    ( SELECT COALESCE(max(translations_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.translations_version) AS version
UNION ALL
 SELECT 'profile_extensions'::text AS cache_name,
    ( SELECT COALESCE(max(user_profile_extensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.user_profile_extensions) AS version
UNION ALL
 SELECT 'instance_config'::text AS cache_name,
    ( SELECT COALESCE(max(instance_config.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.instance_config) AS version
UNION ALL
 SELECT 'statuses'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(statuses.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.statuses), ( SELECT COALESCE(max(status_types.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.status_types)) AS version
UNION ALL
 SELECT 'menu'::text AS cache_name,
    ( SELECT COALESCE(max(menu_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.menu_version) AS version
UNION ALL
 SELECT 'reports'::text AS cache_name,
    ( SELECT COALESCE(max(reports_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.reports_version) AS version;


-- ============================================================================
-- 6. WIDGET CONFIG TRANSLATION: stat_card label
-- ============================================================================
-- v0.80.2 body plus a stat_card branch. Same signature, so the grants stay.

CREATE OR REPLACE FUNCTION metadata.translate_widget_config(
  p_widget_type TEXT,
  p_dashboard_id INT,
  p_widget_id INT,
  p_config JSONB
) RETURNS JSONB AS $$
DECLARE
  v_locale TEXT;
  v_key_prefix TEXT;
  v_result JSONB;
  v_buttons JSONB;
  v_chips JSONB;
  v_i INT;
BEGIN
  v_locale := metadata.current_locale();

  -- Short-circuit for English (zero overhead)
  IF v_locale = 'en' OR v_locale IS NULL THEN
    RETURN p_config;
  END IF;

  -- Null config returns null
  IF p_config IS NULL THEN
    RETURN NULL;
  END IF;

  v_key_prefix := 'dashboard.' || p_dashboard_id || '.widget.' || p_widget_id;
  v_result := p_config;

  CASE p_widget_type
    WHEN 'markdown' THEN
      IF v_result ? 'content' THEN
        v_result := jsonb_set(v_result, '{content}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.content',
            v_result->>'content')));
      END IF;

    WHEN 'nav_buttons' THEN
      -- header and description
      IF v_result ? 'header' THEN
        v_result := jsonb_set(v_result, '{header}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.header',
            v_result->>'header')));
      END IF;
      IF v_result ? 'description' THEN
        v_result := jsonb_set(v_result, '{description}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.description',
            v_result->>'description')));
      END IF;
      -- buttons[].text
      IF v_result ? 'buttons' AND jsonb_array_length(v_result->'buttons') > 0 THEN
        v_buttons := v_result->'buttons';
        FOR v_i IN 0..jsonb_array_length(v_buttons) - 1 LOOP
          IF v_buttons->v_i ? 'text' THEN
            v_buttons := jsonb_set(v_buttons, ARRAY[v_i::text, 'text'],
              to_jsonb(metadata.t('widget_config',
                v_key_prefix || '.buttons.' || v_i || '.text',
                v_buttons->v_i->>'text')));
          END IF;
        END LOOP;
        v_result := jsonb_set(v_result, '{buttons}', v_buttons);
      END IF;

    WHEN 'dashboard_navigation' THEN
      -- backward.text
      IF v_result #> '{backward,text}' IS NOT NULL THEN
        v_result := jsonb_set(v_result, '{backward,text}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.backward.text',
            v_result #>> '{backward,text}')));
      END IF;
      -- forward.text
      IF v_result #> '{forward,text}' IS NOT NULL THEN
        v_result := jsonb_set(v_result, '{forward,text}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.forward.text',
            v_result #>> '{forward,text}')));
      END IF;
      -- chips[].text
      IF v_result ? 'chips' AND jsonb_array_length(v_result->'chips') > 0 THEN
        v_chips := v_result->'chips';
        FOR v_i IN 0..jsonb_array_length(v_chips) - 1 LOOP
          IF v_chips->v_i ? 'text' THEN
            v_chips := jsonb_set(v_chips, ARRAY[v_i::text, 'text'],
              to_jsonb(metadata.t('widget_config',
                v_key_prefix || '.chips.' || v_i || '.text',
                v_chips->v_i->>'text')));
          END IF;
        END LOOP;
        v_result := jsonb_set(v_result, '{chips}', v_chips);
      END IF;

    WHEN 'filtered_list' THEN
      -- emptyMessage: the integrator's text for an empty list. Guarded on a string so a JSON null leaves
      -- the config alone (jsonb_set with a SQL NULL value would null the whole config).
      IF jsonb_typeof(v_result -> 'emptyMessage') = 'string' THEN
        v_result := jsonb_set(v_result, '{emptyMessage}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.emptyMessage',
            v_result->>'emptyMessage')));
      END IF;

    WHEN 'stat_card' THEN
      -- label: the integrator's card title in place of the measure's registered name. A string only.
      IF jsonb_typeof(v_result -> 'label') = 'string' THEN
        v_result := jsonb_set(v_result, '{label}',
          to_jsonb(metadata.t('widget_config', v_key_prefix || '.label',
            v_result->>'label')));
      END IF;

    ELSE
      -- Other widget types (map, calendar, chart): no translatable config text
      NULL;
  END CASE;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql STABLE;

COMMENT ON FUNCTION metadata.translate_widget_config(TEXT, INT, INT, JSONB) IS
  'Translates text fields in widget config JSONB based on widget type (markdown, nav_buttons, dashboard_navigation, filtered_list, stat_card). Uses metadata.t() with source_type=widget_config.';

-- ============================================================================
-- 7. TRANSLATION DEFAULTS: the registry labels and the stat card label
-- ============================================================================
-- v0.81.3 body plus the new branches; same signature, attributes and grants.

CREATE OR REPLACE FUNCTION public.get_translation_defaults()
RETURNS TABLE(source_type TEXT, source_key TEXT, default_text TEXT)
AS $$
BEGIN
  -- Force English locale so VIEWs (schema_entities, schema_properties, statuses,
  -- categories) return untranslated default text via metadata.t() short-circuit.
  -- Uses request.headers JSON blob (PostgREST 13+ format) that current_locale() reads.
  -- This is transaction-local and does not affect other concurrent requests.
  PERFORM set_config('request.headers', '{"accept-language":"en"}', true);

  RETURN QUERY
  -- UI strings from translations table
  SELECT t.source_type::TEXT, t.source_key, t.translated_text
  FROM metadata.translations t
  WHERE t.locale = 'en'

  UNION ALL

  -- Entity display names (from VIEW to include auto-detected entities)
  SELECT 'entity'::TEXT, se.table_name || '.display_name', se.display_name
  FROM public.schema_entities se

  UNION ALL

  -- Entity descriptions
  SELECT 'entity'::TEXT, se.table_name || '.description', se.description
  FROM public.schema_entities se
  WHERE se.description IS NOT NULL

  UNION ALL

  -- Property display names (from VIEW to include auto-detected properties)
  SELECT 'property'::TEXT, sp.table_name || '.' || sp.column_name || '.display_name',
    sp.display_name
  FROM public.schema_properties sp

  UNION ALL

  -- Property descriptions
  SELECT 'property'::TEXT, sp.table_name || '.' || sp.column_name || '.description',
    sp.description
  FROM public.schema_properties sp
  WHERE sp.description IS NOT NULL

  UNION ALL

  -- Status display names (from VIEW for translated defaults)
  SELECT 'status'::TEXT, s.entity_type || '.' || s.status_key || '.display_name',
    s.display_name
  FROM public.statuses s

  UNION ALL

  -- Status descriptions
  SELECT 'status'::TEXT, s.entity_type || '.' || s.status_key || '.description',
    s.description
  FROM public.statuses s
  WHERE s.description IS NOT NULL

  UNION ALL

  -- Category display names (from VIEW for translated defaults)
  SELECT 'category'::TEXT, c.entity_type || '.' || c.category_key || '.display_name',
    c.display_name
  FROM public.categories c

  UNION ALL

  -- Category descriptions
  SELECT 'category'::TEXT, c.entity_type || '.' || c.category_key || '.description',
    c.description
  FROM public.categories c
  WHERE c.description IS NOT NULL

  UNION ALL

  -- Entity action display names
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.display_name',
    ea.display_name
  FROM metadata.entity_actions ea

  UNION ALL

  -- Entity action descriptions
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.description',
    ea.description
  FROM metadata.entity_actions ea
  WHERE ea.description IS NOT NULL

  UNION ALL

  -- Entity action confirmation messages
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.confirmation_message',
    ea.confirmation_message
  FROM metadata.entity_actions ea
  WHERE ea.confirmation_message IS NOT NULL

  UNION ALL

  -- Entity action disabled tooltips
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.disabled_tooltip',
    ea.disabled_tooltip
  FROM metadata.entity_actions ea
  WHERE ea.disabled_tooltip IS NOT NULL

  UNION ALL

  -- Entity action success messages
  SELECT 'action'::TEXT, ea.table_name::TEXT || '.' || ea.action_name || '.success_message',
    ea.default_success_message
  FROM metadata.entity_actions ea
  WHERE ea.default_success_message IS NOT NULL

  UNION ALL

  -- Action param display names (JOIN to resolve table_name + action_name)
  SELECT 'action_param'::TEXT,
    ea.table_name::TEXT || '.' || ea.action_name || '.' || p.param_name || '.display_name',
    p.display_name
  FROM metadata.entity_action_params p
  JOIN metadata.entity_actions ea ON ea.id = p.entity_action_id

  UNION ALL

  -- Action param placeholders
  SELECT 'action_param'::TEXT,
    ea.table_name::TEXT || '.' || ea.action_name || '.' || p.param_name || '.placeholder',
    p.placeholder
  FROM metadata.entity_action_params p
  JOIN metadata.entity_actions ea ON ea.id = p.entity_action_id
  WHERE p.placeholder IS NOT NULL

  UNION ALL

  -- Guided form step display names
  SELECT 'guided_form_step'::TEXT,
    gfs.guided_form_key::TEXT || '.' || gfs.step_key::TEXT || '.display_name',
    gfs.display_name
  FROM metadata.guided_form_steps gfs

  UNION ALL

  -- Guided form step descriptions
  SELECT 'guided_form_step'::TEXT,
    gfs.guided_form_key::TEXT || '.' || gfs.step_key::TEXT || '.description',
    gfs.description
  FROM metadata.guided_form_steps gfs
  WHERE gfs.description IS NOT NULL

  UNION ALL

  -- Static text content
  SELECT 'static_text'::TEXT, st.table_name::TEXT || '.' || st.id::TEXT, st.content
  FROM metadata.static_text st

  UNION ALL

  -- Dashboard display names
  SELECT 'dashboard'::TEXT, 'dashboard.' || d.id::TEXT || '.display_name',
    d.display_name::TEXT
  FROM metadata.dashboards d

  UNION ALL

  -- Dashboard descriptions
  SELECT 'dashboard'::TEXT, 'dashboard.' || d.id::TEXT || '.description',
    d.description
  FROM metadata.dashboards d
  WHERE d.description IS NOT NULL

  UNION ALL

  -- Dashboard widget titles
  SELECT 'dashboard'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.title',
    w.title
  FROM metadata.dashboard_widgets w
  WHERE w.title IS NOT NULL

  UNION ALL

  -- Widget config: markdown content
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.content',
    w.config->>'content'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'markdown' AND w.config ? 'content'

  UNION ALL

  -- Widget config: nav_buttons header
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.header',
    w.config->>'header'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'nav_buttons' AND w.config ? 'header'

  UNION ALL

  -- Widget config: nav_buttons description
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.description',
    w.config->>'description'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'nav_buttons' AND w.config ? 'description'

  UNION ALL

  -- Widget config: nav_buttons button text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.buttons.' || (idx - 1)::TEXT || '.text',
    btn->>'text'
  FROM metadata.dashboard_widgets w,
    jsonb_array_elements(w.config->'buttons') WITH ORDINALITY AS t(btn, idx)
  WHERE w.widget_type = 'nav_buttons' AND w.config ? 'buttons' AND btn ? 'text'

  UNION ALL

  -- Widget config: dashboard_navigation backward text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.backward.text',
    w.config #>> '{backward,text}'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'dashboard_navigation' AND w.config #> '{backward,text}' IS NOT NULL

  UNION ALL

  -- Widget config: dashboard_navigation forward text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.forward.text',
    w.config #>> '{forward,text}'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'dashboard_navigation' AND w.config #> '{forward,text}' IS NOT NULL

  UNION ALL

  -- Widget config: dashboard_navigation chips text
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.chips.' || (idx - 1)::TEXT || '.text',
    chip->>'text'
  FROM metadata.dashboard_widgets w,
    jsonb_array_elements(w.config->'chips') WITH ORDINALITY AS t(chip, idx)
  WHERE w.widget_type = 'dashboard_navigation' AND w.config ? 'chips' AND chip ? 'text'

  UNION ALL

  -- Widget config: filtered_list empty message. A string only, as translate_widget_config() checks, so a
  -- JSON null yields no row.
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.emptyMessage',
    w.config->>'emptyMessage'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'filtered_list' AND jsonb_typeof(w.config -> 'emptyMessage') = 'string'

  UNION ALL

  -- Widget config: stat_card label (v0.99.0). A string only, as translate_widget_config() checks.
  SELECT 'widget_config'::TEXT,
    'dashboard.' || w.dashboard_id::TEXT || '.widget.' || w.id::TEXT || '.label',
    w.config->>'label'
  FROM metadata.dashboard_widgets w
  WHERE w.widget_type = 'stat_card' AND jsonb_typeof(w.config -> 'label') = 'string'

  UNION ALL

  -- Menu node labels (headings, and entity nodes that override the entity name)
  SELECT 'menu_node'::TEXT, n.node_key || '.display_name', n.display_name
  FROM metadata.menu_nodes n
  WHERE n.display_name IS NOT NULL

  UNION ALL

  -- Instance config key labels (RLS on metadata.instance_config: anonymous callers see public keys only)
  SELECT 'instance_config'::TEXT, ic.config_key || '.display_name', ic.display_name
  FROM metadata.instance_config ic

  UNION ALL

  -- Instance config key descriptions
  SELECT 'instance_config'::TEXT, ic.config_key || '.description', ic.description
  FROM metadata.instance_config ic
  WHERE ic.description IS NOT NULL

  UNION ALL

  -- Instance config group labels
  SELECT 'instance_config_group'::TEXT, icg.group_key || '.display_name', icg.display_name
  FROM metadata.instance_config_groups icg

  UNION ALL

  -- Instance config group descriptions
  SELECT 'instance_config_group'::TEXT, icg.group_key || '.description', icg.description
  FROM metadata.instance_config_groups icg
  WHERE icg.description IS NOT NULL

  UNION ALL

  -- Report registry labels (v0.99.0), read from the tables so the English text is the registered text
  SELECT 'report_view'::TEXT, rv.report_key || '.display_name', rv.display_name
  FROM metadata.report_views rv

  UNION ALL

  SELECT 'report_view'::TEXT, rv.report_key || '.description', rv.description
  FROM metadata.report_views rv
  WHERE rv.description IS NOT NULL

  UNION ALL

  SELECT 'report_view_measure'::TEXT, m.report_key || '.' || m.measure_key || '.display_name', m.display_name
  FROM metadata.report_view_measures m

  UNION ALL

  SELECT 'report_view_measure'::TEXT, m.report_key || '.' || m.measure_key || '.unit_label', m.unit_label
  FROM metadata.report_view_measures m
  WHERE m.unit_label IS NOT NULL

  UNION ALL

  SELECT 'report_view_axis'::TEXT, a.report_key || '.' || a.axis_key || '.display_name', a.display_name
  FROM metadata.report_view_axes a
  ;
END;
$$ LANGUAGE plpgsql STABLE;

COMMENT ON FUNCTION public.get_translation_defaults() IS
  'Returns English default text for all translatable keys. UI strings from metadata.translations, instance metadata from source tables. Used by Translation Admin page.';

GRANT EXECUTE ON FUNCTION public.get_translation_defaults() TO web_anon, authenticated;

COMMIT;
