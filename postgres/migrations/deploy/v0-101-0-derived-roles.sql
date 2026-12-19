-- Deploy civic_os:v0-101-0-derived-roles to pg
-- requires: v0-100-0-entity-enabled-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Derived roles (issue #305): a linked profile extension record, optionally in given statuses,
-- gives its user a marker role on every request. Core computes the role in check_jwt() and never
-- stores it: it is not in metadata.user_roles, Keycloak never hears of it, and it ends with the
-- record's state. get_user_roles() appends it (not under impersonation), so has_permission(),
-- dashboard_visible(), landing and the menu treat it like a stored role. Access to data stays
-- with row-level security on the record.
--
--   1. metadata.roles.is_derived, fixed when the role is created
--   2. metadata.profile_extension_roles: one rule per derived role
--   3. metadata._extension_user_column(), metadata._derived_role_keys()
--   4. public.add_profile_extension_role()
--   5. check_jwt() stores the caller's derived keys in civic_os.derived_roles
--   6. get_user_roles() appends them
--   7. Guards: Keycloak sync, user_roles, role delegation, get_roles(), get_manageable_roles()
--   8. Landing tie-break in get_user_default_dashboard(); 8b. Permissions page translations
--   9. schema_cache_versions: version becomes text, new per-caller roles row

BEGIN;

-- ============================================================================
-- 1. metadata.roles.is_derived
-- ============================================================================

ALTER TABLE metadata.roles ADD COLUMN is_derived BOOLEAN NOT NULL DEFAULT false;

COMMENT ON COLUMN metadata.roles.is_derived IS
  'A derived role is computed per request from a profile extension rule (metadata.profile_extension_roles), '
  'never stored in metadata.user_roles and never synced to Keycloak. Fixed when the role is created. '
  'Added in v0.101.0.';

CREATE OR REPLACE FUNCTION metadata.roles_derived_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.is_derived IS DISTINCT FROM OLD.is_derived THEN
      RAISE EXCEPTION 'Role "%" cannot change between stored and derived', OLD.role_key
        USING ERRCODE = '22023', HINT = 'Create a new role instead.';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.is_derived AND NEW.role_key IN ('anonymous', 'user', 'admin', 'editor', 'manager') THEN
    RAISE EXCEPTION 'Built-in role "%" cannot be derived', NEW.role_key USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION metadata.roles_derived_check() IS
  'BEFORE INSERT OR UPDATE trigger on metadata.roles: a built-in role is never derived, and is_derived '
  'never changes after the role is created. Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION metadata.roles_derived_check() FROM PUBLIC;

-- Runs after trg_roles_set_key (alphabetical order among BEFORE triggers), so role_key is set.
CREATE TRIGGER trg_roles_zz_derived_check
  BEFORE INSERT OR UPDATE ON metadata.roles
  FOR EACH ROW EXECUTE FUNCTION metadata.roles_derived_check();

-- ============================================================================
-- 2. metadata.profile_extension_roles
-- ============================================================================

CREATE TABLE metadata.profile_extension_roles (
  id            SERIAL PRIMARY KEY,
  extension_id  INT NOT NULL REFERENCES metadata.user_profile_extensions(id) ON DELETE CASCADE,
  role_id       SMALLINT NOT NULL UNIQUE REFERENCES metadata.roles(id) ON DELETE CASCADE,
  status_column NAME,
  status_keys   TEXT[],
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT profile_extension_roles_status_pair
    CHECK ((status_column IS NULL) = (status_keys IS NULL)),
  CONSTRAINT profile_extension_roles_status_keys_nonempty
    CHECK (status_keys IS NULL OR cardinality(status_keys) > 0)
);

CREATE INDEX idx_profile_extension_roles_extension_id ON metadata.profile_extension_roles(extension_id);

COMMENT ON TABLE metadata.profile_extension_roles IS
  'Derived role rules: a user whose linked record in the extension table exists (and, when status_keys '
  'is set, whose status_column holds one of those status keys) has the role for that request. One rule '
  'per role. Write with public.add_profile_extension_role(). Added in v0.101.0.';

ALTER TABLE metadata.profile_extension_roles ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Admins read derived role rules" ON metadata.profile_extension_roles
  FOR SELECT TO authenticated USING (public.is_admin());
CREATE POLICY "Admins insert derived role rules" ON metadata.profile_extension_roles
  FOR INSERT TO authenticated WITH CHECK (public.is_admin());
CREATE POLICY "Admins update derived role rules" ON metadata.profile_extension_roles
  FOR UPDATE TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY "Admins delete derived role rules" ON metadata.profile_extension_roles
  FOR DELETE TO authenticated USING (public.is_admin());

GRANT SELECT, INSERT, UPDATE, DELETE ON metadata.profile_extension_roles TO authenticated;
GRANT USAGE ON SEQUENCE metadata.profile_extension_roles_id_seq TO authenticated;

CREATE TRIGGER set_updated_at_trigger
  BEFORE UPDATE ON metadata.profile_extension_roles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============================================================================
-- 3. Helpers
-- ============================================================================

-- The extension table's user column: user_fk_column when set, else the one foreign key column to
-- metadata.civic_os_users that is unique on its own (created_by and similar columns are not).
CREATE OR REPLACE FUNCTION metadata._extension_user_column(p_table_name NAME)
RETURNS NAME
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_rel REGCLASS;
  v_col NAME;
BEGIN
  v_rel := to_regclass(format('public.%I', p_table_name));
  IF v_rel IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT x.user_fk_column INTO v_col
  FROM metadata.user_profile_extensions x
  WHERE x.table_name = p_table_name;

  IF v_col IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM pg_attribute a
               WHERE a.attrelid = v_rel AND a.attname = v_col AND a.attnum > 0 AND NOT a.attisdropped) THEN
      RETURN v_col;
    END IF;
    RETURN NULL;
  END IF;

  SELECT min(a.attname) INTO v_col
  FROM pg_constraint c
  JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
  WHERE c.conrelid = v_rel
    AND c.contype = 'f'
    AND c.confrelid = 'metadata.civic_os_users'::regclass
    AND cardinality(c.conkey) = 1
    AND EXISTS (
      SELECT 1 FROM pg_index i
      WHERE i.indrelid = v_rel AND i.indisunique AND i.indnatts = 1
        AND i.indkey[0] = a.attnum AND i.indpred IS NULL AND i.indexprs IS NULL);

  RETURN v_col;
END;
$$;

COMMENT ON FUNCTION metadata._extension_user_column(NAME) IS
  'The user column of a profile extension table: user_fk_column, else its single-column unique foreign '
  'key to metadata.civic_os_users. NULL when there is none. Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION metadata._extension_user_column(NAME) FROM PUBLIC;

-- The derived role keys of one user, sorted and distinct. Rules on extensions whose entity is
-- turned off (v0.100.0) or whose user column cannot be found give nothing.
CREATE OR REPLACE FUNCTION metadata._derived_role_keys(p_user_id UUID)
RETURNS TEXT[]
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_sub TEXT;
  v_rule RECORD;
  v_has BOOLEAN;
  v_keys TEXT[] := ARRAY[]::TEXT[];
BEGIN
  IF p_user_id IS NULL THEN
    RETURN v_keys;
  END IF;

  -- Callers learn their own derived roles; reading another user's needs an admin or the deployment role.
  v_sub := current_setting('request.jwt.claims', true)::json->>'sub';
  IF v_sub IS DISTINCT FROM p_user_id::text AND NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Only an admin or the deployment role may read another user''s derived roles'
      USING ERRCODE = '42501';
  END IF;

  FOR v_rule IN
    SELECT r.role_key, x.table_name, metadata._extension_user_column(x.table_name) AS user_column,
           per.status_column, per.status_keys
    FROM metadata.profile_extension_roles per
    JOIN metadata.user_profile_extensions x ON x.id = per.extension_id
    JOIN metadata.roles r ON r.id = per.role_id
    WHERE r.is_derived
      AND metadata.entity_enabled(x.table_name::text)
  LOOP
    CONTINUE WHEN v_rule.user_column IS NULL OR v_rule.role_key = ANY(v_keys);
    -- A renamed or dropped status column gives no role: this runs in check_jwt() on every request,
    -- and an error here would refuse every authenticated request until the rule is fixed.
    CONTINUE WHEN v_rule.status_column IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM pg_attribute a
      WHERE a.attrelid = to_regclass(format('public.%I', v_rule.table_name))
        AND a.attname = v_rule.status_column AND a.attnum > 0 AND NOT a.attisdropped);

    IF v_rule.status_keys IS NULL THEN
      EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I t WHERE t.%I = $1)',
                     v_rule.table_name, v_rule.user_column)
        INTO v_has USING p_user_id;
    ELSE
      EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I t JOIN metadata.statuses s ON s.id = t.%I '
                     'WHERE t.%I = $1 AND s.status_key = ANY($2))',
                     v_rule.table_name, v_rule.status_column, v_rule.user_column)
        INTO v_has USING p_user_id, v_rule.status_keys;
    END IF;

    IF v_has THEN
      v_keys := v_keys || v_rule.role_key::text;
    END IF;
  END LOOP;

  RETURN ARRAY(SELECT DISTINCT k FROM unnest(v_keys) k ORDER BY k);
END;
$$;

COMMENT ON FUNCTION metadata._derived_role_keys(UUID) IS
  'The derived role keys a user holds now, sorted: one per profile extension rule whose linked record '
  'exists (in one of its status keys when set). Callers read their own; others need _is_db_admin(). '
  'check_jwt() stores the result for each request. Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION metadata._derived_role_keys(UUID) FROM PUBLIC;
-- check_jwt() is not a definer function and calls it after SET LOCAL ROLE authenticated.
GRANT EXECUTE ON FUNCTION metadata._derived_role_keys(UUID) TO authenticated;

-- Whether this request is an admin impersonating roles (the x-impersonate-roles header).
CREATE OR REPLACE FUNCTION metadata._impersonating()
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_header TEXT;
BEGIN
  BEGIN
    v_header := current_setting('request.headers', true)::json->>'x-impersonate-roles';
  EXCEPTION WHEN OTHERS THEN
    RETURN false;
  END;
  IF v_header IS NULL OR v_header = '' THEN
    RETURN false;
  END IF;
  RETURN 'admin' = ANY(metadata.get_real_user_roles());
END;
$$;

COMMENT ON FUNCTION metadata._impersonating() IS
  'True when an admin token sends a non-empty x-impersonate-roles header, the case in which '
  'get_user_roles() returns the impersonated roles. Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION metadata._impersonating() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION metadata._impersonating() TO web_anon, authenticated;

-- Config check for rules.
CREATE OR REPLACE FUNCTION metadata.profile_extension_roles_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_table NAME;
  v_status_type TEXT;
  v_missing TEXT[];
BEGIN
  SELECT x.table_name INTO v_table FROM metadata.user_profile_extensions x WHERE x.id = NEW.extension_id;

  IF NOT EXISTS (SELECT 1 FROM metadata.roles r WHERE r.id = NEW.role_id AND r.is_derived) THEN
    RAISE EXCEPTION 'Role % is not a derived role', NEW.role_id
      USING ERRCODE = '22023', HINT = 'Create it with public.add_profile_extension_role().';
  END IF;

  IF metadata._extension_user_column(v_table) IS NULL THEN
    RAISE EXCEPTION 'Profile extension % has no user column', v_table
      USING ERRCODE = '22023',
            HINT = 'Set user_fk_column, or give the table one unique foreign key to metadata.civic_os_users.';
  END IF;

  IF NEW.status_column IS NOT NULL THEN
    SELECT p.status_entity_type INTO v_status_type
    FROM metadata.properties p
    WHERE p.table_name = v_table AND p.column_name = NEW.status_column;

    IF v_status_type IS NULL THEN
      RAISE EXCEPTION 'Column %.% is not a Status column', v_table, NEW.status_column
        USING ERRCODE = '22023', HINT = 'Name a column with status_entity_type set in metadata.properties.';
    END IF;

    SELECT array_agg(k ORDER BY k) INTO v_missing
    FROM unnest(NEW.status_keys) k
    WHERE NOT EXISTS (SELECT 1 FROM metadata.statuses s
                      WHERE s.entity_type = v_status_type AND s.status_key = k);

    IF v_missing IS NOT NULL THEN
      RAISE EXCEPTION 'Status type % has no status keys %', v_status_type, array_to_string(v_missing, ', ')
        USING ERRCODE = '22023';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION metadata.profile_extension_roles_check() IS
  'BEFORE INSERT OR UPDATE trigger on metadata.profile_extension_roles: the role is derived, the '
  'extension has a user column, and status_column is a Status column whose type has every status key. '
  'Raises 22023. Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION metadata.profile_extension_roles_check() FROM PUBLIC;

CREATE TRIGGER profile_extension_roles_check
  BEFORE INSERT OR UPDATE ON metadata.profile_extension_roles
  FOR EACH ROW EXECUTE FUNCTION metadata.profile_extension_roles_check();

-- ============================================================================
-- 4. public.add_profile_extension_role()
-- ============================================================================

CREATE OR REPLACE FUNCTION public.add_profile_extension_role(
  p_table_name    NAME,
  p_role_key      TEXT,
  p_display_name  TEXT DEFAULT NULL,
  p_status_column NAME DEFAULT NULL,
  p_status_keys   TEXT[] DEFAULT NULL
)
RETURNS SMALLINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_extension_id INT;
  v_role_id SMALLINT;
  v_is_derived BOOLEAN;
BEGIN
  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Only an admin or the deployment role may add a derived role'
      USING ERRCODE = '42501';
  END IF;

  SELECT x.id INTO v_extension_id FROM metadata.user_profile_extensions x WHERE x.table_name = p_table_name;
  IF v_extension_id IS NULL THEN
    RAISE EXCEPTION 'Table % is not a profile extension', p_table_name
      USING ERRCODE = '42P01', HINT = 'Register it in metadata.user_profile_extensions first.';
  END IF;

  IF p_role_key IS NULL OR btrim(p_role_key) = '' OR p_role_key <> lower(p_role_key)
     OR p_role_key !~ '^[a-z0-9_]+$' THEN
    RAISE EXCEPTION 'Role key "%" must be lower case letters, digits and underscores', p_role_key
      USING ERRCODE = '22023';
  END IF;

  IF (p_status_column IS NULL) <> (p_status_keys IS NULL) THEN
    RAISE EXCEPTION 'Give both p_status_column and p_status_keys, or neither' USING ERRCODE = '22023';
  END IF;

  SELECT r.id, r.is_derived INTO v_role_id, v_is_derived FROM metadata.roles r WHERE r.role_key = p_role_key;

  IF v_role_id IS NULL THEN
    -- roles_derived_check refuses the built-in keys.
    INSERT INTO metadata.roles (display_name, role_key, is_derived)
    VALUES (COALESCE(NULLIF(btrim(p_display_name), ''), initcap(replace(p_role_key, '_', ' '))), p_role_key, true)
    RETURNING id INTO v_role_id;
  ELSIF NOT v_is_derived THEN
    RAISE EXCEPTION 'Role "%" exists and is a stored role', p_role_key
      USING ERRCODE = '22023', HINT = 'A derived role needs a key of its own.';
  ELSIF NULLIF(btrim(p_display_name), '') IS NOT NULL THEN
    UPDATE metadata.roles SET display_name = btrim(p_display_name) WHERE id = v_role_id;
  END IF;

  INSERT INTO metadata.profile_extension_roles (extension_id, role_id, status_column, status_keys)
  VALUES (v_extension_id, v_role_id, p_status_column, p_status_keys)
  ON CONFLICT (role_id) DO UPDATE
    SET extension_id = EXCLUDED.extension_id,
        status_column = EXCLUDED.status_column,
        status_keys = EXCLUDED.status_keys;

  RETURN v_role_id;
END;
$$;

COMMENT ON FUNCTION public.add_profile_extension_role(NAME, TEXT, TEXT, NAME, TEXT[]) IS
  'Create or update a derived role: users whose linked record in the profile extension table exists '
  '(and, with p_status_column and p_status_keys, is in one of those statuses) hold the role on every '
  'request. Creates the role (is_derived) or reuses a derived role of that key, and upserts its one rule. '
  'Admin JWT or the deployment role (42501); 42P01 when the table is not an extension; 22023 for a '
  'stored or built-in role key and for config errors. Returns the role id. Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION public.add_profile_extension_role(NAME, TEXT, TEXT, NAME, TEXT[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.add_profile_extension_role(NAME, TEXT, TEXT, NAME, TEXT[]) TO authenticated;

-- ============================================================================
-- 5. check_jwt(): store the caller's derived role keys
-- ============================================================================
-- Copied from v0.76.0 with the derived keys added after the role is set. The keys are computed
-- before the maintenance early return so every request has them, and left empty when an admin
-- impersonates, so the impersonated role set stays exact.

CREATE OR REPLACE FUNCTION metadata.check_jwt()
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_mode TEXT;
  v_method TEXT;
  v_path TEXT;
  v_sub TEXT;
  v_derived TEXT := '';
BEGIN
  -- Step 1: Set role based on JWT (existing behavior)
  v_sub := current_setting('request.jwt.claims', true)::json->>'sub';
  IF v_sub IS NOT NULL THEN
    EXECUTE 'SET LOCAL ROLE authenticated';
  ELSE
    EXECUTE 'SET LOCAL ROLE web_anon';
  END IF;

  -- Step 1b: Derived roles (v0.101.0), read by get_user_roles() and schema_cache_versions
  IF v_sub ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     AND NOT metadata._impersonating() THEN
    v_derived := array_to_string(metadata._derived_role_keys(v_sub::uuid), ',');
  END IF;
  PERFORM set_config('civic_os.derived_roles', COALESCE(v_derived, ''), true);

  -- Step 2: Check maintenance mode
  v_mode := coalesce(nullif(current_setting('app.settings.maintenance_mode', true), ''), 'off');

  IF v_mode = 'off' THEN
    RETURN;
  END IF;

  -- Step 3: Admin bypass — let admins through with a header flag
  IF metadata.is_admin() THEN
    PERFORM set_config(
      'response.headers',
      '[{"X-Maintenance-Mode": "' || v_mode || '-admin"}, {"Access-Control-Expose-Headers": "X-Maintenance-Mode"}]',
      true
    );
    RETURN;
  END IF;

  -- Step 4: Full maintenance — block everything
  IF v_mode = 'full' THEN
    RAISE EXCEPTION 'System is undergoing maintenance'
      USING ERRCODE = 'PT503';
  END IF;

  -- Step 5: Read-only maintenance — block write methods
  IF v_mode = 'readonly' THEN
    PERFORM set_config(
      'response.headers',
      '[{"X-Maintenance-Mode": "readonly"}, {"Access-Control-Expose-Headers": "X-Maintenance-Mode"}]',
      true
    );

    v_method := upper(coalesce(current_setting('request.method', true), 'GET'));
    v_path := coalesce(current_setting('request.path', true), '');

    -- Block write methods on table endpoints.
    -- Allow POST to /rpc/* paths: PostgREST RPCs always use POST even for
    -- read-only functions (get_dashboards, get_translations, etc.).
    -- Write RPCs are still protected by their own SECURITY DEFINER/RLS logic.
    IF v_method IN ('POST', 'PATCH', 'PUT', 'DELETE') THEN
      IF v_method = 'POST' AND v_path LIKE '/rpc/%' THEN
        -- Allow RPC calls through in readonly mode
        NULL;
      ELSE
        RAISE EXCEPTION 'System is in read-only maintenance mode'
          USING ERRCODE = 'PT503';
      END IF;
    END IF;
  END IF;
END;
$$;

-- ============================================================================
-- 6. get_user_roles(): append the derived keys
-- ============================================================================
-- Copied from v0.41.2. Derived keys are appended only to the real roles, never to an
-- impersonated set.

CREATE OR REPLACE FUNCTION metadata.get_user_roles()
RETURNS TEXT[]
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
AS $$
DECLARE
  jwt_claims JSON;
  jwt_sub TEXT;
  roles_array TEXT[];
  request_headers JSON;
  impersonate_header TEXT;
  derived_setting TEXT;
BEGIN
  -- Get full JWT claims as JSON
  BEGIN
    jwt_claims := current_setting('request.jwt.claims', true)::JSON;
  EXCEPTION WHEN OTHERS THEN
    RETURN ARRAY['anonymous'];
  END;

  IF jwt_claims IS NULL THEN
    RETURN ARRAY['anonymous'];
  END IF;

  -- Extract sub from JSON claims
  jwt_sub := jwt_claims->>'sub';

  IF jwt_sub IS NULL OR jwt_sub = '' THEN
    RETURN ARRAY['anonymous'];
  END IF;

  -- Get real roles from JWT (removed dead client-specific fallback in v0.41.2)
  BEGIN
    IF jwt_claims->'realm_access'->'roles' IS NOT NULL THEN
      SELECT ARRAY(SELECT json_array_elements_text(jwt_claims->'realm_access'->'roles'))
      INTO roles_array;
    ELSIF jwt_claims->'roles' IS NOT NULL THEN
      SELECT ARRAY(SELECT json_array_elements_text(jwt_claims->'roles'))
      INTO roles_array;
    ELSE
      roles_array := ARRAY[]::TEXT[];
    END IF;
  EXCEPTION WHEN OTHERS THEN
    roles_array := ARRAY[]::TEXT[];
  END;

  -- Check for impersonation header (only if real user is admin)
  IF 'admin' = ANY(roles_array) THEN
    BEGIN
      request_headers := current_setting('request.headers', true)::JSON;
      -- PostgREST lowercases header names
      impersonate_header := request_headers->>'x-impersonate-roles';

      IF impersonate_header IS NOT NULL AND impersonate_header != '' THEN
        -- Parse comma-separated roles and return them
        SELECT ARRAY(
          SELECT trim(unnest(string_to_array(impersonate_header, ',')))
        ) INTO roles_array;

        RETURN roles_array;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      -- Header not present or invalid JSON, continue with real roles
      NULL;
    END;
  END IF;

  -- Derived roles (v0.101.0): computed by check_jwt() for this request
  derived_setting := current_setting('civic_os.derived_roles', true);
  IF derived_setting IS NOT NULL AND derived_setting <> '' THEN
    SELECT roles_array || ARRAY(
      SELECT d FROM unnest(string_to_array(derived_setting, ',')) d WHERE NOT d = ANY(roles_array)
    ) INTO roles_array;
  END IF;

  -- Return real roles
  RETURN roles_array;
END;
$$;

-- ============================================================================
-- 7. Guards
-- ============================================================================

-- 7a. Keycloak never hears of a derived role (copied from v0.36.0).
CREATE OR REPLACE FUNCTION metadata.trg_roles_sync_keycloak()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- Skip built-in roles — these exist in Keycloak realm config already
    IF NEW.role_key IN ('anonymous', 'user', 'admin', 'editor', 'manager') THEN
      RETURN NEW;
    END IF;

    -- Derived roles are computed per request and never exist in Keycloak (v0.101.0)
    IF NEW.is_derived THEN
      RETURN NEW;
    END IF;

    INSERT INTO metadata.river_job (kind, args, queue, priority, max_attempts, scheduled_at, state)
    VALUES (
      'sync_keycloak_role',
      jsonb_build_object(
        'role_name', NEW.role_key,
        'description', COALESCE(NEW.description, ''),
        'action', 'create'
      ),
      'user_provisioning',
      1,
      5,
      NOW(),
      'available'
    );

    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    IF OLD.is_derived THEN
      RETURN OLD;
    END IF;

    INSERT INTO metadata.river_job (kind, args, queue, priority, max_attempts, scheduled_at, state)
    VALUES (
      'sync_keycloak_role',
      jsonb_build_object(
        'role_name', OLD.role_key,
        'description', '',
        'action', 'delete'
      ),
      'user_provisioning',
      1,
      5,
      NOW(),
      'available'
    );

    RETURN OLD;
  END IF;

  RETURN NULL;
END;
$$;

-- 7b. A derived role is never stored for a user (assign_user_role() and refresh_current_user()
-- both write through this table).
CREATE OR REPLACE FUNCTION metadata.user_roles_derived_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_key TEXT;
BEGIN
  SELECT r.role_key INTO v_key FROM metadata.roles r WHERE r.id = NEW.role_id AND r.is_derived;
  IF v_key IS NOT NULL THEN
    RAISE EXCEPTION 'Role "%" is derived from profile records and cannot be assigned', v_key
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION metadata.user_roles_derived_check() IS
  'BEFORE INSERT OR UPDATE trigger on metadata.user_roles: refuses a derived role (22023). Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION metadata.user_roles_derived_check() FROM PUBLIC;

CREATE TRIGGER user_roles_derived_check
  BEFORE INSERT OR UPDATE ON metadata.user_roles
  FOR EACH ROW EXECUTE FUNCTION metadata.user_roles_derived_check();

-- 7c. Role delegation never names a derived role as the role managed.
CREATE OR REPLACE FUNCTION metadata.role_can_manage_derived_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_key TEXT;
BEGIN
  SELECT r.role_key INTO v_key FROM metadata.roles r WHERE r.id = NEW.managed_role_id AND r.is_derived;
  IF v_key IS NOT NULL THEN
    RAISE EXCEPTION 'Role "%" is derived from profile records and cannot be delegated', v_key
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION metadata.role_can_manage_derived_check() IS
  'BEFORE INSERT OR UPDATE trigger on metadata.role_can_manage: a derived role cannot be the managed '
  'role (22023). Added in v0.101.0.';

REVOKE EXECUTE ON FUNCTION metadata.role_can_manage_derived_check() FROM PUBLIC;

CREATE TRIGGER role_can_manage_derived_check
  BEFORE INSERT OR UPDATE ON metadata.role_can_manage
  FOR EACH ROW EXECUTE FUNCTION metadata.role_can_manage_derived_check();

-- 7d. get_manageable_roles() leaves derived roles out (copied from its live definition).
CREATE OR REPLACE FUNCTION public.get_manageable_roles()
RETURNS TABLE(role_id SMALLINT, display_name TEXT, description TEXT, role_key TEXT)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = metadata, public
AS $$
DECLARE
    v_user_roles TEXT[];
BEGIN
    IF is_admin() THEN
        RETURN QUERY
        SELECT r.id, r.display_name::TEXT, r.description::TEXT, r.role_key::TEXT
        FROM metadata.roles r
        WHERE NOT metadata.is_keycloak_system_role(r.display_name)
          AND r.role_key != 'anonymous'
          AND NOT r.is_derived
        ORDER BY r.display_name;
        RETURN;
    END IF;

    v_user_roles := get_user_roles();

    RETURN QUERY
    SELECT DISTINCT r.id, r.display_name::TEXT, r.description::TEXT, r.role_key::TEXT
    FROM metadata.role_can_manage rcm
    JOIN metadata.roles mr ON mr.id = rcm.manager_role_id
    JOIN metadata.roles r ON r.id = rcm.managed_role_id
    WHERE mr.role_key = ANY(v_user_roles)
      AND r.role_key != 'anonymous'
      AND NOT r.is_derived
    ORDER BY r.display_name;
END;
$$;

-- 7e. get_roles() returns is_derived; the return type changes, so DROP and CREATE.
DROP FUNCTION public.get_roles();

CREATE FUNCTION public.get_roles()
RETURNS TABLE(id SMALLINT, display_name TEXT, description TEXT, role_key TEXT, is_derived BOOLEAN)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin access required';
  END IF;

  RETURN QUERY
  SELECT r.id, r.display_name, r.description, r.role_key::TEXT, r.is_derived
  FROM metadata.roles r
  WHERE NOT metadata.is_keycloak_system_role(r.display_name)
  ORDER BY r.id;
END;
$$;

COMMENT ON FUNCTION public.get_roles() IS
  'All roles for the Permissions page (admin only), with is_derived since v0.101.0.';

REVOKE EXECUTE ON FUNCTION public.get_roles() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_roles() TO authenticated;

-- ============================================================================
-- 8. Landing tie-break
-- ============================================================================
-- Copied from v0.82.0. At equal priority a stored role other than user wins, then a derived role,
-- then user: staff land by their working role, a client by the derived role, others by user.

CREATE OR REPLACE FUNCTION public.get_user_default_dashboard()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata
AS $$
DECLARE
  v_user_id UUID;
  v_dashboard_id INT;
  v_roles TEXT[];
BEGIN
  v_user_id := public.current_user_id();
  v_roles := public.get_user_roles();

  -- Tier 1: user preference, unless the user can no longer see that dashboard
  IF v_user_id IS NOT NULL THEN
    SELECT default_dashboard_id INTO v_dashboard_id
    FROM metadata.user_dashboard_preferences
    WHERE user_id = v_user_id;

    IF v_dashboard_id IS NOT NULL AND metadata.can_see_dashboard(v_dashboard_id) THEN
      RETURN v_dashboard_id;
    END IF;
  END IF;

  -- Tier 2: role default (highest priority among the caller's roles; anonymous callers use the anonymous role).
  -- At equal priority: a stored role other than user, then a derived role, then user (v0.101.0).
  SELECT dr.dashboard_id INTO v_dashboard_id
  FROM metadata.dashboard_roles dr
  JOIN metadata.roles r ON r.id = dr.role_id
  WHERE dr.mode = 'default'
    AND r.role_key = ANY(v_roles)
    AND metadata.can_see_dashboard(dr.dashboard_id)
  ORDER BY dr.priority DESC,
           CASE WHEN NOT r.is_derived AND r.role_key <> 'user' THEN 0
                WHEN r.is_derived THEN 1
                ELSE 2 END,
           dr.dashboard_id
  LIMIT 1;

  IF v_dashboard_id IS NOT NULL THEN
    RETURN v_dashboard_id;
  END IF;

  -- Tier 3: system default, if the caller can see it (tiers 2 and 3 check too, like tier 1)
  SELECT d.id INTO v_dashboard_id
  FROM metadata.dashboards d
  WHERE d.is_default = TRUE
    AND d.is_public = TRUE
    AND metadata.dashboard_visible(d.id, d.is_public, d.created_by)
  LIMIT 1;

  IF v_dashboard_id IS NOT NULL THEN
    RETURN v_dashboard_id;
  END IF;

  -- Tier 4: nothing above applied, so the first dashboard the caller can see. Listed dashboards come
  -- first, so a user is not dropped onto a drill-down page; an unlisted one is still better than none.
  SELECT d.id INTO v_dashboard_id
  FROM metadata.dashboards d
  WHERE metadata.dashboard_visible(d.id, d.is_public, d.created_by)
  ORDER BY d.show_in_selector DESC, d.sort_order, d.id
  LIMIT 1;

  RETURN v_dashboard_id;
END;
$$;

-- ============================================================================
-- 8b. Translations for the derived role marker on the Permissions page (ui strings only)
-- ============================================================================

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('ui', 'permissions.derived_badge', 'en', 'Derived'),
('ui', 'permissions.derived_badge', 'es', 'Derivado'),
('ui', 'permissions.derived_badge', 'ar', 'مشتق'),
('ui', 'permissions.derived_badge', 'fr', 'Dérivé'),
('ui', 'permissions.derived_badge', 'de', 'Abgeleitet'),
('ui', 'permissions.derived_badge', 'ps', 'مشتق'),
('ui', 'permissions.derived_hint', 'en', 'Profile records give this role, so it cannot be assigned to users or delegated.'),
('ui', 'permissions.derived_hint', 'es', 'Los registros de perfil otorgan este rol, por lo que no se puede asignar a usuarios ni delegar.'),
('ui', 'permissions.derived_hint', 'ar', 'تمنح سجلات الملف الشخصي هذا الدور، لذا لا يمكن إسناده إلى المستخدمين أو تفويضه.'),
('ui', 'permissions.derived_hint', 'fr', 'Les fiches de profil donnent ce rôle : il ne peut donc être ni attribué aux utilisateurs ni délégué.'),
('ui', 'permissions.derived_hint', 'de', 'Profildatensätze vergeben diese Rolle, daher kann sie weder Benutzern zugewiesen noch delegiert werden.'),
('ui', 'permissions.derived_hint', 'ps', 'د پروفایل ریکارډونه دا رول ورکوي، نو کاروونکو ته نه ورکول کیږي او نه سپارل کیږي.')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

-- ============================================================================
-- 9. schema_cache_versions: text versions and a per-caller roles row
-- ============================================================================
-- The roles row is the md5 of the derived keys check_jwt() stored for this request (md5('') when
-- there are none or when an admin impersonates), so open browsers and the MCP server reload roles
-- and permissions when a record's status move adds or ends a derived role. Every version is
-- compared for equality only, so the column becomes text. Re-created from v0.100.0 with DROP and
-- CREATE (a column type cannot change in place); it stays a definer view (allowlisted) and its
-- grants are repeated.

DROP VIEW public.schema_cache_versions;

CREATE VIEW public.schema_cache_versions AS
SELECT 'entities'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(entities.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities), ( SELECT COALESCE(max(permissions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permissions), ( SELECT COALESCE(max(roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.roles), ( SELECT COALESCE(max(permission_roles.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.permission_roles))::text AS version
UNION ALL
 SELECT 'properties'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(properties.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.properties), ( SELECT COALESCE(max(validations.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.validations), ( SELECT COALESCE(max(dimensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.dimensions))::text AS version
UNION ALL
 SELECT 'constraint_messages'::text AS cache_name,
    ( SELECT COALESCE(max(constraint_messages.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.constraint_messages)::text AS version
UNION ALL
 SELECT 'introspection'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(rpc_functions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_functions), ( SELECT COALESCE(max(database_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.database_triggers), ( SELECT COALESCE(max(rpc_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.rpc_entity_effects), ( SELECT COALESCE(max(trigger_entity_effects.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.trigger_entity_effects), ( SELECT COALESCE(max(notification_triggers.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.notification_triggers))::text AS version
UNION ALL
 SELECT 'categories'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(categories.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.categories), ( SELECT COALESCE(max(category_groups.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.category_groups))::text AS version
UNION ALL
 SELECT 'translations'::text AS cache_name,
    ( SELECT COALESCE(max(translations_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.translations_version)::text AS version
UNION ALL
 SELECT 'profile_extensions'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(user_profile_extensions.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.user_profile_extensions), ( SELECT COALESCE(max(e.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.entities e JOIN metadata.user_profile_extensions x ON x.table_name = e.table_name))::text AS version
UNION ALL
 SELECT 'instance_config'::text AS cache_name,
    ( SELECT COALESCE(max(instance_config.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.instance_config)::text AS version
UNION ALL
 SELECT 'statuses'::text AS cache_name,
    GREATEST(( SELECT COALESCE(max(statuses.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.statuses), ( SELECT COALESCE(max(status_types.updated_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.status_types))::text AS version
UNION ALL
 SELECT 'menu'::text AS cache_name,
    ( SELECT COALESCE(max(menu_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.menu_version)::text AS version
UNION ALL
 SELECT 'reports'::text AS cache_name,
    ( SELECT COALESCE(max(reports_version.changed_at), '1970-01-01 00:00:00+00'::timestamp with time zone) AS "coalesce"
           FROM metadata.reports_version)::text AS version
UNION ALL
 SELECT 'roles'::text AS cache_name,
    md5(COALESCE(current_setting('civic_os.derived_roles', true), '')) AS version;

COMMENT ON VIEW public.schema_cache_versions IS
    'Cache versions for frontend cache invalidation, compared for equality only (text since v0.101.0). '
    'Includes entities, properties, constraint_messages, introspection, categories, translations, '
    'profile_extensions, instance_config, statuses, menu, reports and roles. The properties version also '
    'follows metadata.dimensions since v0.86.0, and the profile_extensions version follows the '
    'metadata.entities rows of extension tables since v0.100.0. The roles row (v0.101.0) is per caller: '
    'the md5 of the derived role keys check_jwt() computed for this request.';

GRANT SELECT ON public.schema_cache_versions TO web_anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
