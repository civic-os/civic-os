-- Deploy civic_os:v0-99-0-report-helpers to pg
-- requires: v0-98-0-interface-keys
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Helpers for hand-written report VIEWs (issue #298, phase 1 of the report registry):
--   1. Config group reporting with two integrator keys, report_min_cell_size (default 5) and
--      fiscal_year_start_month (default 1), checked by instance_config_normalize().
--   2. metadata.report_min_cell_size() and metadata.fiscal_year_start_month(): the value, else the
--      default, else 5 or 1. Definer, so a report VIEW run by any caller reads them.
--   3. public.report_cell_suppressed(p_cell_size): true for a count above 0 and below the minimum. A
--      threshold of 1 turns suppression off. The threshold is not secret: a caller who can run a report
--      can infer it.
--   4. public.dimension_closure(p_dimension_key): every (descendant, ancestor, depth) pair of a dimension,
--      the value itself at depth 0, retired values included. Runs as the caller, so a parent hidden by RLS
--      cuts the path. Bounded by a CYCLE clause and a depth limit, like dimension_subtree().
--   5. public.report_periods(p_bucket_kind, p_from, p_to): the half-open [bucket_start, bucket_end) buckets
--      of a kind (month, quarter, year, fiscal_year) that intersect [p_from, p_to].
-- Design: docs/notes/IMPACT_REPORTING_DESIGN.md (Amendment 2026-12-18: helpers and a report registry).

BEGIN;

-- ============================================================================
-- 1. CONFIG GROUP AND KEYS
-- ============================================================================

CREATE OR REPLACE FUNCTION metadata.instance_config_normalize()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_trim CONSTANT TEXT := E' \t\r\n';
  v_is_default CONSTANT BOOLEAN := TG_ARGV[0] = 'default_value';
  v_val TEXT := CASE WHEN v_is_default THEN NEW.default_value ELSE NEW.config_value END;
  v_key TEXT := NEW.config_key || CASE WHEN v_is_default THEN ' default' ELSE '' END;
  v_item TEXT;
  v_items TEXT[] := ARRAY[]::TEXT[];
BEGIN
  IF v_val IS NULL OR btrim(v_val, v_trim) = '' THEN
    IF v_is_default THEN NEW.default_value := NULL; ELSE NEW.config_value := NULL; END IF;
    RETURN NEW;
  END IF;

  IF NEW.config_type IN ('string', 'theme') THEN
    NULL;  -- stored as given
  ELSIF NEW.config_type = 'integer' THEN
    v_val := btrim(v_val, v_trim);
    IF v_val !~ '^-?[0-9]+$' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be a whole number', v_key);
    END IF;
    BEGIN
      PERFORM v_val::integer;
    EXCEPTION WHEN numeric_value_out_of_range THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = format('%s must be a whole number within the integer range', v_key);
    END;
  ELSIF NEW.config_type = 'number' THEN
    -- plain decimal only: numeric would also accept 0x10, 1_000 and 1e400, which JavaScript reads differently
    v_val := btrim(v_val, v_trim);
    IF v_val !~ '^-?[0-9]+(\.[0-9]+)?$' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = format('%s must be a plain number such as 42 or -83.04', v_key);
    END IF;
    BEGIN
      PERFORM v_val::numeric::double precision;  -- out of double range would read as Infinity in JavaScript
    EXCEPTION WHEN numeric_value_out_of_range THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s is too large', v_key);
    END;
  ELSIF NEW.config_type = 'boolean' THEN
    v_val := lower(btrim(v_val, v_trim));
    IF v_val NOT IN ('true', 'false') THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be true or false', v_key);
    END IF;
  ELSIF NEW.config_type = 'json' THEN
    BEGIN
      PERFORM v_val::jsonb;
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be valid JSON', v_key);
    END;
  ELSIF NEW.config_type = 'locale' THEN
    v_val := btrim(v_val, v_trim);
    IF v_val !~ '^[a-z]{2,3}(-[A-Z]{2})?$' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = format('%s must be a language code such as en or pt-BR', v_key);
    END IF;
  ELSIF NEW.config_type = 'locale_list' THEN
    FOREACH v_item IN ARRAY string_to_array(v_val, ',')
    LOOP
      v_item := btrim(v_item, v_trim);
      IF v_item !~ '^[a-z]{2,3}(-[A-Z]{2})?$' THEN
        RAISE EXCEPTION USING ERRCODE = 'check_violation',
          MESSAGE = format('%s must be comma-separated language codes such as en,es', v_key);
      END IF;
      v_items := v_items || v_item;
    END LOOP;
    v_val := array_to_string(v_items, ',');
  END IF;

  -- Framework keys with a narrower rule than their type. The Stripe row is public, so a secret
  -- key pasted there would reach anonymous callers. (Framework keys have no default_value.)
  IF v_key = 'stripe_publishable_key' THEN
    v_val := btrim(v_val, v_trim);
    IF v_val !~ '^pk_(test|live)_[A-Za-z0-9]+$' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = format('%s must be a publishable key starting with pk_test_ or pk_live_ (never a secret key)', v_key);
    END IF;
  ELSIF v_key = 'map_default_lat' AND abs(v_val::numeric) > 90 THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be between -90 and 90', v_key);
  ELSIF v_key = 'map_default_lng' AND abs(v_val::numeric) > 180 THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be between -180 and 180', v_key);
  ELSIF v_key = 'map_default_zoom' AND v_val::integer NOT BETWEEN 0 AND 22 THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be between 0 and 22', v_key);
  -- S3 keys read by the in-database URL signer (v0.88.0). Local MinIO and RustFS accept keys such as
  -- minioadmin, so the key id has no AWS-shaped pattern.
  ELSIF v_key = 's3_public_endpoint' THEN
    v_val := rtrim(btrim(v_val, v_trim), '/');
    IF v_val !~ '^https?://[^/\s]+(/\S*)?$' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = format('%s must be an http or https URL such as https://nyc3.digitaloceanspaces.com', v_key);
    END IF;
  ELSIF v_key = 's3_region' THEN
    v_val := btrim(v_val, v_trim);
    IF v_val !~ '^[a-z0-9-]+$' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be a region such as us-east-1', v_key);
    END IF;
  ELSIF v_key = 's3_bucket' THEN
    v_val := btrim(v_val, v_trim);
    IF v_val !~ '^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be a valid S3 bucket name', v_key);
    END IF;
  ELSIF v_key IN ('s3_access_key_id', 's3_secret_access_key') THEN
    IF v_val ~ '\s' THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must not contain whitespace', v_key);
    END IF;
  -- Reporting keys (v0.99.0). They have defaults, so match config_key: v_key carries ' default' when the
  -- default is checked.
  ELSIF NEW.config_key = 'report_min_cell_size' AND NEW.config_type = 'integer' AND v_val::integer < 1 THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation',
      MESSAGE = format('%s must be 1 or more (1 turns suppression off)', v_key);
  ELSIF NEW.config_key = 'fiscal_year_start_month' AND NEW.config_type = 'integer'
        AND v_val::integer NOT BETWEEN 1 AND 12 THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = format('%s must be a month from 1 to 12', v_key);
  END IF;

  IF v_is_default THEN NEW.default_value := v_val; ELSE NEW.config_value := v_val; END IF;
  RETURN NEW;
END;
$$;


INSERT INTO metadata.instance_config_groups (group_key, display_name, description, icon, sort_order) VALUES
  ('reporting', 'Reporting', 'Small-cell suppression and the fiscal year used by reports', 'bar_chart', 60)
ON CONFLICT (group_key) DO NOTHING;

INSERT INTO metadata.instance_config
  (config_key, config_value, default_value, config_type, display_name, description, group_key, sort_order, is_public)
VALUES
  ('report_min_cell_size', NULL, '5', 'integer', 'Smallest count shown in reports',
   'Report counts above 0 and below this number are hidden, so small groups of people cannot be identified. 1 shows every count.',
   'reporting', 10, false),
  ('fiscal_year_start_month', NULL, '1', 'integer', 'Fiscal year start month',
   'The month (1 to 12) the fiscal year starts in. Reports grouped by fiscal year use it; 1 means the calendar year.',
   'reporting', 20, false)
ON CONFLICT (config_key) DO NOTHING;

-- ============================================================================
-- 2. CONFIG READERS
-- ============================================================================

CREATE FUNCTION metadata.report_min_cell_size()
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
  SELECT coalesce((SELECT coalesce(c.config_value, c.default_value)::integer
                   FROM metadata.instance_config c WHERE c.config_key = 'report_min_cell_size'), 5)
$$;

COMMENT ON FUNCTION metadata.report_min_cell_size() IS
    'The report_min_cell_size config value, else its default, else 5. Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION metadata.report_min_cell_size() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata.report_min_cell_size() TO web_anon, authenticated;

CREATE FUNCTION metadata.fiscal_year_start_month()
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = metadata, pg_catalog
AS $$
  SELECT coalesce((SELECT coalesce(c.config_value, c.default_value)::integer
                   FROM metadata.instance_config c WHERE c.config_key = 'fiscal_year_start_month'), 1)
$$;

COMMENT ON FUNCTION metadata.fiscal_year_start_month() IS
    'The fiscal_year_start_month config value, else its default, else 1 (the calendar year). Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION metadata.fiscal_year_start_month() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata.fiscal_year_start_month() TO web_anon, authenticated;

-- ============================================================================
-- 3. public.report_cell_suppressed()
-- ============================================================================

CREATE FUNCTION public.report_cell_suppressed(p_cell_size BIGINT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
  SELECT coalesce(p_cell_size > 0 AND p_cell_size < metadata.report_min_cell_size(), false)
$$;

COMMENT ON FUNCTION public.report_cell_suppressed(BIGINT) IS
    'True when a report cell counting p_cell_size people must be hidden: above 0 and below report_min_cell_size. NULL and 0 are never suppressed. A report VIEW returns the cell as NULL with an is_suppressed flag and keeps the row. Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION public.report_cell_suppressed(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.report_cell_suppressed(BIGINT) TO web_anon, authenticated;

-- ============================================================================
-- 4. public.dimension_closure()
-- ============================================================================
-- Each row walks up from itself, one parent at a time. The join to the parent row runs under the caller's
-- RLS, so a hidden parent ends that row's walk; a hidden row has no pairs at all.

CREATE FUNCTION public.dimension_closure(p_dimension_key TEXT)
RETURNS TABLE (descendant_id BIGINT, ancestor_id BIGINT, depth INT)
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
    RETURN QUERY EXECUTE format('SELECT t.%1$I::bigint, t.%1$I::bigint, 0 FROM %2$I.%3$I t',
                                v_dim.key_column, v_dim.table_schema, v_dim.table_name);
    RETURN;
  END IF;

  RETURN QUERY EXECUTE format(
    'WITH RECURSIVE c(descendant_id, ancestor_id, next_id, depth) AS ('
    '  SELECT t.%1$I::bigint, t.%1$I::bigint, t.%2$I::bigint, 0 FROM %3$I.%4$I t'
    '  UNION ALL'
    '  SELECT c.descendant_id, p.%1$I::bigint, p.%2$I::bigint, c.depth + 1'
    '  FROM c JOIN %3$I.%4$I p ON p.%1$I = c.next_id WHERE c.depth < 10000'
    ') CYCLE ancestor_id SET is_cycle USING path '
    'SELECT descendant_id, ancestor_id, depth FROM c WHERE NOT is_cycle',
    v_dim.key_column, v_dim.parent_column, v_dim.table_schema, v_dim.table_name);
END;
$$;

COMMENT ON FUNCTION public.dimension_closure(TEXT) IS
    'Every (descendant_id, ancestor_id, depth) pair of a registered dimension that the caller can read: each value with itself at depth 0 and each ancestor above it, retired values included. A parent hidden by RLS cuts the path. Join a fact''s dimension column to descendant_id and group by ancestor_id to count each record once at every level. Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION public.dimension_closure(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dimension_closure(TEXT) TO web_anon, authenticated;

-- ============================================================================
-- 5. public.report_periods()
-- ============================================================================

CREATE FUNCTION public.report_periods(p_bucket_kind TEXT, p_from DATE, p_to DATE)
RETURNS TABLE (bucket_kind TEXT, bucket_start DATE, bucket_end DATE)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_step INTERVAL;
  v_first DATE;
  v_month INTEGER;
BEGIN
  IF p_bucket_kind IS NULL OR p_from IS NULL OR p_to IS NULL THEN
    RAISE EXCEPTION 'report_periods needs a bucket kind, a from date and a to date' USING ERRCODE = '22023';
  END IF;
  IF p_from > p_to THEN
    RAISE EXCEPTION 'report_periods: % is after %', p_from, p_to USING ERRCODE = '22023';
  END IF;
  IF p_to >= p_from + INTERVAL '100 years' THEN
    RAISE EXCEPTION 'report_periods covers at most 100 years' USING ERRCODE = '22023';
  END IF;

  CASE p_bucket_kind
    WHEN 'month' THEN
      v_step := INTERVAL '1 month';
      v_first := date_trunc('month', p_from)::date;
    WHEN 'quarter' THEN
      v_step := INTERVAL '3 months';
      v_first := date_trunc('quarter', p_from)::date;
    WHEN 'year' THEN
      v_step := INTERVAL '1 year';
      v_first := date_trunc('year', p_from)::date;
    WHEN 'fiscal_year' THEN
      v_step := INTERVAL '1 year';
      v_month := metadata.fiscal_year_start_month();
      v_first := make_date(extract(year FROM p_from)::int
                           - CASE WHEN extract(month FROM p_from)::int < v_month THEN 1 ELSE 0 END,
                           v_month, 1);
    ELSE
      RAISE EXCEPTION 'Unknown bucket kind %: use month, quarter, year or fiscal_year', p_bucket_kind
        USING ERRCODE = '22023';
  END CASE;

  RETURN QUERY
    SELECT p_bucket_kind, s::date, (s + v_step)::date
    FROM generate_series(v_first::timestamp, p_to::timestamp, v_step) s;
END;
$$;

COMMENT ON FUNCTION public.report_periods(TEXT, DATE, DATE) IS
    'The buckets of a kind (month, quarter, year, fiscal_year) that intersect [p_from, p_to], each half-open [bucket_start, bucket_end). Fiscal years start in fiscal_year_start_month. Join a dated event with date >= bucket_start AND date < bucket_end. Added in v0.99.0.';

REVOKE EXECUTE ON FUNCTION public.report_periods(TEXT, DATE, DATE) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.report_periods(TEXT, DATE, DATE) TO web_anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
