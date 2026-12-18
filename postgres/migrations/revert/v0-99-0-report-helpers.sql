-- Revert civic_os:v0-99-0-report-helpers from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Drops the helpers, the two reporting keys (and any values set for them) and the reporting group, and
-- restores the v0.88.0 instance_config_normalize(). Report VIEWs that call the helpers must be dropped
-- first: the DROP FUNCTION statements fail while a VIEW depends on them.

BEGIN;

DROP FUNCTION public.report_periods(TEXT, DATE, DATE);
DROP FUNCTION public.dimension_closure(TEXT);
DROP FUNCTION public.report_cell_suppressed(BIGINT);
DROP FUNCTION metadata.fiscal_year_start_month();
DROP FUNCTION metadata.report_min_cell_size();

DELETE FROM metadata.instance_config WHERE config_key IN ('report_min_cell_size', 'fiscal_year_start_month');
DELETE FROM metadata.instance_config_groups WHERE group_key = 'reporting';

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
  END IF;

  IF v_is_default THEN NEW.default_value := v_val; ELSE NEW.config_value := v_val; END IF;
  RETURN NEW;
END;
$$;


NOTIFY pgrst, 'reload schema';

COMMIT;
