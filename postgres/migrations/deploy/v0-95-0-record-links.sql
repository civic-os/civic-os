-- Deploy civic_os:v0-95-0-record-links to pg
-- requires: v0-94-0-dimension-ancestors
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Link a person's profile extension record to their account by verified email (issue #227).
--
--   1. metadata.civic_os_users_private.email_verified_at, cleared by a trigger when the address
--      changes unless the same write stamps it, and public.current_user_email_verified().
--   2. metadata.user_profile_extensions.link_email_column: naming the record's email column turns
--      linking on for that table. A config trigger checks the table and installs, per table, a
--      BEFORE check trigger, an AFTER link trigger and a partial unique index on the normalized
--      address of unlinked records; clearing the column or deleting the row drops them.
--   3. metadata.record_links (history), metadata.record_link_problems (ambiguous matches and users
--      who already have a record), metadata.record_link_blocks (unlinked pairs never relinked),
--      admin-only, with the public.record_link_history and public.record_link_problems views.
--   4. metadata.link_records_for_user(), called at the end of public.refresh_current_user() in a
--      subtransaction, so a linking failure is a WARNING and never blocks sign-in.
--   5. Admin RPCs unlink_profile_record(), move_profile_record(), dismiss_record_link_problem().
--   6. Named check errors record_link_duplicate_email and record_link_account_has_record.
--
-- See docs/notes/RECORD_LINKING_DESIGN.md.

BEGIN;

-- ============================================================================
-- 1. VERIFIED ADDRESS ON THE ACCOUNT
-- ============================================================================

ALTER TABLE metadata.civic_os_users_private
  ADD COLUMN email_verified_at TIMESTAMPTZ;

COMMENT ON COLUMN metadata.civic_os_users_private.email_verified_at IS
  'When the identity provider last reported this address as verified (the email_verified token
   claim at sign-in). NULL when it never did, or after the address changed without a verified
   sign-in. Only verified addresses link records (v0.95.0).';

-- One verified account per address is the common case; the index serves both link directions.
CREATE INDEX civic_os_users_private_verified_email
  ON metadata.civic_os_users_private (lower(btrim(email::text)))
  WHERE email_verified_at IS NOT NULL;

CREATE OR REPLACE FUNCTION metadata.clear_email_verified_on_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  -- An address change makes the stamp stale, unless the same write stamps the new address
  -- (refresh_current_user() storing an address the token reports as verified).
  IF lower(btrim(NEW.email::text)) IS DISTINCT FROM lower(btrim(OLD.email::text))
     AND NEW.email_verified_at IS NOT DISTINCT FROM OLD.email_verified_at THEN
    NEW.email_verified_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.clear_email_verified_on_change() FROM PUBLIC;

CREATE TRIGGER clear_email_verified_on_change
  BEFORE UPDATE OF email ON metadata.civic_os_users_private
  FOR EACH ROW EXECUTE FUNCTION metadata.clear_email_verified_on_change();

CREATE OR REPLACE FUNCTION public.current_user_email_verified()
RETURNS BOOLEAN
LANGUAGE sql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
  -- Keycloak sends a JSON boolean; accept a "true" string from other providers too.
  SELECT COALESCE(lower(current_setting('request.jwt.claims', true)::json->>'email_verified') IN ('true', 't'), false);
$$;

REVOKE EXECUTE ON FUNCTION public.current_user_email_verified() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.current_user_email_verified() TO authenticated;

COMMENT ON FUNCTION public.current_user_email_verified() IS
  'True when the request token''s email_verified claim is true (v0.95.0).';


-- ============================================================================
-- 2. HISTORY, PROBLEMS AND BLOCKS
-- ============================================================================

CREATE TABLE metadata.record_links (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name NAME NOT NULL,
  record_id TEXT NOT NULL,
  from_user_id UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  to_user_id UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  source TEXT NOT NULL CONSTRAINT record_links_source_check
    CHECK (source IN ('sign_in', 'record_write', 'admin_unlink', 'admin_move', 'manual')),
  actor_id UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX record_links_record ON metadata.record_links (table_name, record_id);
CREATE INDEX record_links_from_user ON metadata.record_links (from_user_id);
CREATE INDEX record_links_to_user ON metadata.record_links (to_user_id);
CREATE INDEX record_links_actor ON metadata.record_links (actor_id);
CREATE INDEX record_links_created ON metadata.record_links (created_at DESC);

COMMENT ON TABLE metadata.record_links IS
  'Every change of the user column of a linked profile extension record: from and to user, the
   source (sign_in and record_write are automatic links, admin_unlink and admin_move the admin
   RPCs, manual any other write) and the actor. Written by the link trigger only (v0.95.0).';

CREATE TABLE metadata.record_link_problems (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  kind TEXT NOT NULL CONSTRAINT record_link_problems_kind_check
    CHECK (kind IN ('ambiguous_account', 'account_has_record')),
  table_name NAME NOT NULL,
  email_normalized TEXT NOT NULL,
  record_id TEXT,
  user_id UUID REFERENCES metadata.civic_os_users(id) ON DELETE CASCADE,
  occurrences INT NOT NULL DEFAULT 1,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  dismissed_at TIMESTAMPTZ,
  dismissed_by UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  resolved_at TIMESTAMPTZ
);

-- One open row per table, address and kind; a repeat raises occurrences instead.
CREATE UNIQUE INDEX record_link_problems_open
  ON metadata.record_link_problems (table_name, email_normalized, kind)
  WHERE dismissed_at IS NULL AND resolved_at IS NULL;
CREATE INDEX record_link_problems_record ON metadata.record_link_problems (table_name, record_id);
CREATE INDEX record_link_problems_user ON metadata.record_link_problems (user_id);
CREATE INDEX record_link_problems_dismissed_by ON metadata.record_link_problems (dismissed_by);

COMMENT ON TABLE metadata.record_link_problems IS
  'Matches linking left alone: ambiguous_account (two or more verified accounts share the
   address) and account_has_record (the account already has a record in the table). Resolved
   when the record is linked; an admin may dismiss one (v0.95.0).';

CREATE TABLE metadata.record_link_blocks (
  table_name NAME NOT NULL,
  record_id TEXT NOT NULL,
  user_id UUID NOT NULL REFERENCES metadata.civic_os_users(id) ON DELETE CASCADE,
  created_by UUID REFERENCES metadata.civic_os_users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (table_name, record_id, user_id)
);

CREATE INDEX record_link_blocks_user ON metadata.record_link_blocks (user_id);
CREATE INDEX record_link_blocks_created_by ON metadata.record_link_blocks (created_by);

COMMENT ON TABLE metadata.record_link_blocks IS
  'A record and an account that linking never pairs again, added whenever a record is unlinked
   from that account; move_profile_record() to the account removes it (v0.95.0).';

ALTER TABLE metadata.record_links ENABLE ROW LEVEL SECURITY;
ALTER TABLE metadata.record_link_problems ENABLE ROW LEVEL SECURITY;
ALTER TABLE metadata.record_link_blocks ENABLE ROW LEVEL SECURITY;

CREATE POLICY record_links_admin_read ON metadata.record_links
  FOR SELECT TO authenticated USING (metadata.is_admin());
CREATE POLICY record_link_problems_admin_read ON metadata.record_link_problems
  FOR SELECT TO authenticated USING (metadata.is_admin());
CREATE POLICY record_link_blocks_admin_read ON metadata.record_link_blocks
  FOR SELECT TO authenticated USING (metadata.is_admin());

-- Read only over the API: definer code writes them.
GRANT SELECT ON metadata.record_links, metadata.record_link_problems, metadata.record_link_blocks
  TO authenticated;


-- ============================================================================
-- 3. CONFIGURATION: user_profile_extensions.link_email_column
-- ============================================================================

ALTER TABLE metadata.user_profile_extensions
  ADD COLUMN link_email_column NAME;

COMMENT ON COLUMN metadata.user_profile_extensions.link_email_column IS
  'The record''s email column, an email_address (or a domain over it). Set, it links an unlinked record to the account with the same
   verified address, at sign-in and when the record is written. Requires user_fk_column, a
   nullable user column with a single-column UNIQUE constraint, a single-column primary key, and
   no two unlinked records with the same address. Only admins and the deployment role set it
   (v0.95.0).';

-- The table's single-column primary key, NULL when it has none or a composite one.
CREATE OR REPLACE FUNCTION metadata._record_pk_column(p_table NAME)
RETURNS NAME
LANGUAGE sql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
  SELECT a.attname
  FROM pg_index i
  JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = i.indkey[0]
  WHERE i.indrelid = to_regclass(format('public.%I', p_table))
    AND i.indisprimary
    AND i.indnatts = 1;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_pk_column(NAME) FROM PUBLIC;

-- That key's type, for casting a record id given as text so the primary key index applies.
CREATE OR REPLACE FUNCTION metadata._record_pk_type(p_table NAME)
RETURNS TEXT
LANGUAGE sql STABLE
SET search_path = metadata, public, pg_catalog
AS $$
  SELECT format_type(a.atttypid, a.atttypmod)
  FROM pg_attribute a
  WHERE a.attrelid = to_regclass(format('public.%I', p_table))
    AND a.attname = metadata._record_pk_column(p_table);
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_pk_type(NAME) FROM PUBLIC;

-- The installed objects' names: triggers sort after instance triggers (zz_), since PostgreSQL
-- fires same-timing triggers in name order and the check must see the row the instance's own
-- BEFORE triggers produced (client-intake fills user_id for a self-registration).
CREATE OR REPLACE FUNCTION metadata._record_link_index_name(p_table NAME)
RETURNS NAME
LANGUAGE sql IMMUTABLE
SET search_path = metadata, public, pg_catalog
AS $$
  -- Names longer than 42 characters keep a hash of the whole name, so two long names that share
  -- a prefix never share an index.
  SELECT CASE WHEN length(p_table::text) <= 42 THEN p_table::text
              ELSE left(p_table::text, 33) || '_' || left(md5(p_table::text), 8) END
         || '_record_link_email';
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_link_index_name(NAME) FROM PUBLIC;

CREATE OR REPLACE FUNCTION metadata._record_link_drop_objects(p_table NAME)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  IF to_regclass(format('public.%I', p_table)) IS NULL THEN
    RETURN;
  END IF;
  EXECUTE format('DROP TRIGGER IF EXISTS zz_civic_os_record_link_check ON public.%I', p_table);
  EXECUTE format('DROP TRIGGER IF EXISTS zz_civic_os_record_link ON public.%I', p_table);
  EXECUTE format('DROP INDEX IF EXISTS public.%I', metadata._record_link_index_name(p_table));
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_link_drop_objects(NAME) FROM PUBLIC;

CREATE OR REPLACE FUNCTION metadata.user_profile_extensions_link_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER  -- counts duplicates across every row, past the caller's RLS; gated by _is_db_admin()
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_rel REGCLASS;
  v_type OID;
  v_typname NAME;
  v_attnotnull BOOLEAN;
  v_user_attnum SMALLINT;
  v_user_type OID;
  v_pk NAME;
  v_dupes BIGINT;
BEGIN
  IF TG_OP = 'UPDATE'
     AND NEW.link_email_column IS NOT DISTINCT FROM OLD.link_email_column
     AND NEW.user_fk_column IS NOT DISTINCT FROM OLD.user_fk_column
     AND NEW.table_name IS NOT DISTINCT FROM OLD.table_name THEN
    RETURN NEW;
  END IF;

  IF NEW.link_email_column IS NULL THEN
    -- Turning linking off is the same privilege as turning it on.
    IF TG_OP = 'UPDATE' AND OLD.link_email_column IS NOT NULL AND NOT metadata._is_db_admin() THEN
      RAISE EXCEPTION 'Only an admin or the deployment role may change link_email_column'
        USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;

  IF NOT metadata._is_db_admin() THEN
    RAISE EXCEPTION 'Only an admin or the deployment role may set link_email_column'
      USING ERRCODE = '42501';
  END IF;

  v_rel := to_regclass(format('public.%I', NEW.table_name));
  IF v_rel IS NULL THEN
    RAISE EXCEPTION 'Table public.% does not exist', NEW.table_name USING ERRCODE = '22023';
  END IF;

  -- The email column: the email_address domain, or a domain over it. Its CHECK refuses
  -- malformed, blank and space-padded addresses when the record is written, so every
  -- address linking reads (and invitations mail) is well formed.
  SELECT a.atttypid INTO v_type
  FROM pg_attribute a
  WHERE a.attrelid = v_rel AND a.attname = NEW.link_email_column AND a.attnum > 0 AND NOT a.attisdropped;
  IF v_type IS NULL THEN
    RAISE EXCEPTION 'Column %.% does not exist', NEW.table_name, NEW.link_email_column
      USING ERRCODE = '22023', HINT = 'Name the record''s email column in link_email_column.';
  END IF;
  v_typname := format_type(v_type, NULL);
  WHILE v_type <> 'public.email_address'::regtype AND (SELECT typtype FROM pg_type WHERE oid = v_type) = 'd' LOOP
    v_type := (SELECT typbasetype FROM pg_type WHERE oid = v_type);
  END LOOP;
  IF v_type <> 'public.email_address'::regtype THEN
    RAISE EXCEPTION 'Column %.% is %, not email_address', NEW.table_name, NEW.link_email_column, v_typname
      USING ERRCODE = '22023',
            HINT = format('Change its type: ALTER TABLE public.%I ALTER COLUMN %I TYPE email_address;',
                          NEW.table_name, NEW.link_email_column);
  END IF;

  -- The user column: named, UUID, nullable, unique on its own.
  IF NEW.user_fk_column IS NULL THEN
    RAISE EXCEPTION 'Linking %.% needs user_fk_column', NEW.table_name, NEW.link_email_column
      USING ERRCODE = '22023', HINT = 'Name the column that references metadata.civic_os_users in user_fk_column.';
  END IF;
  SELECT a.attnum, a.atttypid, a.attnotnull INTO v_user_attnum, v_user_type, v_attnotnull
  FROM pg_attribute a
  WHERE a.attrelid = v_rel AND a.attname = NEW.user_fk_column AND a.attnum > 0 AND NOT a.attisdropped;
  IF v_user_attnum IS NULL THEN
    RAISE EXCEPTION 'Column %.% does not exist', NEW.table_name, NEW.user_fk_column USING ERRCODE = '22023';
  END IF;
  IF v_user_type <> 'uuid'::regtype THEN
    RAISE EXCEPTION 'Column %.% is not a UUID', NEW.table_name, NEW.user_fk_column USING ERRCODE = '22023';
  END IF;
  IF v_attnotnull THEN
    RAISE EXCEPTION 'Column %.% is NOT NULL, so no record can wait unlinked', NEW.table_name, NEW.user_fk_column
      USING ERRCODE = '22023', HINT = 'Drop NOT NULL from the user column.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_index i
    WHERE i.indrelid = v_rel AND i.indisunique AND i.indnatts = 1
      AND i.indkey[0] = v_user_attnum AND i.indpred IS NULL AND i.indexprs IS NULL
  ) THEN
    RAISE EXCEPTION 'Column %.% has no single-column UNIQUE constraint', NEW.table_name, NEW.user_fk_column
      USING ERRCODE = '22023', HINT = 'An account has at most one record: add UNIQUE (' || NEW.user_fk_column || ').';
  END IF;

  v_pk := metadata._record_pk_column(NEW.table_name);
  IF v_pk IS NULL THEN
    RAISE EXCEPTION 'Table public.% needs a single-column primary key', NEW.table_name USING ERRCODE = '22023';
  END IF;

  EXECUTE format(
    'SELECT count(*) FROM (SELECT 1 FROM public.%I WHERE %I IS NULL AND lower(btrim(%I::text)) <> '''''
    || ' GROUP BY lower(btrim(%I::text)) HAVING count(*) > 1) d',
    NEW.table_name, NEW.user_fk_column, NEW.link_email_column, NEW.link_email_column)
  INTO v_dupes;
  IF v_dupes > 0 THEN
    RAISE EXCEPTION 'Unlinked records in % share an address (shared addresses: %)', NEW.table_name, v_dupes
      USING ERRCODE = '22023',
            HINT = 'Merge or correct those records, or link them by hand, then set link_email_column again.';
  END IF;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.user_profile_extensions_link_check() FROM PUBLIC;

CREATE TRIGGER user_profile_extensions_link_check
  BEFORE INSERT OR UPDATE ON metadata.user_profile_extensions
  FOR EACH ROW EXECUTE FUNCTION metadata.user_profile_extensions_link_check();

CREATE OR REPLACE FUNCTION metadata.user_profile_extensions_link_install()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_pk NAME;
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') AND OLD.link_email_column IS NOT NULL THEN
    IF TG_OP = 'DELETE'
       OR NEW.link_email_column IS DISTINCT FROM OLD.link_email_column
       OR NEW.user_fk_column IS DISTINCT FROM OLD.user_fk_column
       OR NEW.table_name IS DISTINCT FROM OLD.table_name THEN
      PERFORM metadata._record_link_drop_objects(OLD.table_name);
    ELSE
      RETURN NULL;  -- nothing that shapes the objects changed
    END IF;
  END IF;

  IF TG_OP = 'DELETE' OR NEW.link_email_column IS NULL THEN
    RETURN NULL;
  END IF;

  v_pk := metadata._record_pk_column(NEW.table_name);

  EXECUTE format(
    'CREATE UNIQUE INDEX IF NOT EXISTS %I ON public.%I (lower(btrim(%I::text))) WHERE %I IS NULL AND btrim(%I::text) <> ''''',
    metadata._record_link_index_name(NEW.table_name), NEW.table_name, NEW.link_email_column, NEW.user_fk_column,
    NEW.link_email_column);
  EXECUTE format(
    'CREATE OR REPLACE TRIGGER zz_civic_os_record_link_check BEFORE INSERT OR UPDATE OF %I, %I ON public.%I'
    || ' FOR EACH ROW EXECUTE FUNCTION metadata.record_link_check(%L, %L, %L)',
    NEW.link_email_column, NEW.user_fk_column, NEW.table_name,
    NEW.link_email_column, NEW.user_fk_column, v_pk);
  EXECUTE format(
    'CREATE OR REPLACE TRIGGER zz_civic_os_record_link AFTER INSERT OR UPDATE OF %I, %I ON public.%I'
    || ' FOR EACH ROW EXECUTE FUNCTION metadata.record_link_trigger(%L, %L, %L)',
    NEW.link_email_column, NEW.user_fk_column, NEW.table_name,
    NEW.link_email_column, NEW.user_fk_column, v_pk);

  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.user_profile_extensions_link_install() FROM PUBLIC;


-- ============================================================================
-- 4. LINKING
-- ============================================================================

CREATE OR REPLACE FUNCTION metadata._record_link_problem(
  p_kind TEXT, p_table NAME, p_email TEXT, p_record_id TEXT, p_user_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  -- An admin dismissed this exact case: do not raise it again on every sign-in.
  IF EXISTS (
    SELECT 1 FROM metadata.record_link_problems
    WHERE kind = p_kind AND table_name = p_table AND email_normalized = p_email
      AND record_id IS NOT DISTINCT FROM p_record_id AND user_id IS NOT DISTINCT FROM p_user_id
      AND dismissed_at IS NOT NULL
  ) THEN
    RETURN;
  END IF;

  INSERT INTO metadata.record_link_problems (kind, table_name, email_normalized, record_id, user_id)
  VALUES (p_kind, p_table, p_email, p_record_id, p_user_id)
  ON CONFLICT (table_name, email_normalized, kind) WHERE dismissed_at IS NULL AND resolved_at IS NULL
  DO UPDATE SET occurrences = metadata.record_link_problems.occurrences + 1,
                last_seen_at = now(),
                record_id = EXCLUDED.record_id,
                user_id = EXCLUDED.user_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_link_problem(TEXT, NAME, TEXT, TEXT, UUID) FROM PUBLIC;

-- Set a record's user column, recording the change with p_source through the link trigger.
-- p_only_unlinked refuses to move a record that names a user (automatic links); the admin RPCs
-- pass false. Returns the number of rows changed (0 or 1).
CREATE OR REPLACE FUNCTION metadata._set_record_user(
  p_table NAME, p_record_id TEXT, p_user_id UUID, p_source TEXT, p_only_unlinked BOOLEAN
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_user_col NAME;
  v_pk NAME;
  v_pk_type TEXT;
  v_rows INT;
BEGIN
  SELECT e.user_fk_column INTO v_user_col
  FROM metadata.user_profile_extensions e
  WHERE e.table_name = p_table AND e.link_email_column IS NOT NULL;
  IF v_user_col IS NULL THEN
    RAISE EXCEPTION 'public.% is not a linked profile extension', p_table
      USING ERRCODE = '22023', HINT = 'record_link_table_not_linked';
  END IF;

  v_pk := metadata._record_pk_column(p_table);
  v_pk_type := metadata._record_pk_type(p_table);

  PERFORM set_config('civic_os.link_source', p_source, true);
  EXECUTE format(
    'UPDATE public.%I SET %I = $1 WHERE %I = CAST($2 AS %s)'
    || CASE WHEN p_only_unlinked THEN format(' AND %I IS NULL', v_user_col) ELSE '' END,
    p_table, v_user_col, v_pk, v_pk_type)
  USING p_user_id, p_record_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  PERFORM set_config('civic_os.link_source', '', true);

  RETURN v_rows;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata._set_record_user(NAME, TEXT, UUID, TEXT, BOOLEAN) FROM PUBLIC;

-- Verified accounts with an address, leaving out accounts blocked for the record.
CREATE OR REPLACE FUNCTION metadata._record_link_candidates(p_table NAME, p_record_id TEXT, p_email TEXT)
RETURNS SETOF UUID
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
  SELECT p.id
  FROM metadata.civic_os_users_private p
  WHERE lower(btrim(p.email::text)) = p_email
    AND p.email_verified_at IS NOT NULL
    AND NOT EXISTS (
      SELECT 1 FROM metadata.record_link_blocks b
      WHERE b.table_name = p_table AND b.record_id = p_record_id AND b.user_id = p.id
    );
$$;

REVOKE EXECUTE ON FUNCTION metadata._record_link_candidates(NAME, TEXT, TEXT) FROM PUBLIC;

-- BEFORE INSERT OR UPDATE OF <email>, <user> on a linked table. Arguments: email column, user
-- column, primary key column. Refuses, with named check errors, a write that would leave two
-- unlinked records with one address, or give an account that has a record a second one.
CREATE OR REPLACE FUNCTION metadata.record_link_check()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_new JSONB := to_jsonb(NEW);
  v_old JSONB;
  v_email_col TEXT := TG_ARGV[0];
  v_user_col TEXT := TG_ARGV[1];
  v_pk_col TEXT := TG_ARGV[2];
  v_email TEXT;
  v_record_id TEXT;
  v_users UUID[];
  v_taken BOOLEAN;
BEGIN
  -- A record that names a user is not waiting for a link.
  IF v_new->>v_user_col IS NOT NULL THEN
    RETURN NEW;
  END IF;

  v_email := NULLIF(lower(btrim(v_new->>v_email_col)), '');
  IF v_email IS NULL THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    v_old := to_jsonb(OLD);
    -- Unchanged address on a record that stays unlinked: an unrelated edit.
    -- An unlink (user set to NULL) is checked like a new unlinked record.
    IF v_old->>v_user_col IS NULL AND NULLIF(lower(btrim(v_old->>v_email_col)), '') IS NOT DISTINCT FROM v_email THEN
      RETURN NEW;
    END IF;
  END IF;

  v_record_id := v_new->>v_pk_col;

  -- Serialize writers of one address in one table, so two concurrent inserts cannot both pass.
  PERFORM pg_advisory_xact_lock(hashtextextended(TG_TABLE_NAME || ':' || v_email, 0));

  EXECUTE format(
    'SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I IS NULL AND btrim(%I::text) <> '''''
    || ' AND lower(btrim(%I::text)) = $1 AND %I::text IS DISTINCT FROM $2)',
    TG_TABLE_NAME, v_user_col, v_email_col, v_email_col, v_pk_col)
  INTO v_taken USING v_email, v_record_id;
  IF v_taken THEN
    RAISE EXCEPTION 'new row for relation "%" violates check constraint "record_link_duplicate_email"', TG_TABLE_NAME
      USING ERRCODE = '23514', CONSTRAINT = 'record_link_duplicate_email',
            SCHEMA = TG_TABLE_SCHEMA, TABLE = TG_TABLE_NAME, COLUMN = v_email_col,
            DETAIL = 'Another record that is not linked to an account already uses this email address.';
  END IF;

  -- An unlink is never followed by an automatic link, so whether a matching account already has
  -- a record does not matter to it.
  IF TG_OP = 'UPDATE' AND v_old->>v_user_col IS NOT NULL THEN
    RETURN NEW;
  END IF;

  v_users := ARRAY(SELECT metadata._record_link_candidates(TG_TABLE_NAME, v_record_id, v_email));
  IF cardinality(v_users) = 1 THEN
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1 AND %I::text IS DISTINCT FROM $2)',
                   TG_TABLE_NAME, v_user_col, v_pk_col)
    INTO v_taken USING v_users[1], v_record_id;
    IF v_taken THEN
      RAISE EXCEPTION 'new row for relation "%" violates check constraint "record_link_account_has_record"', TG_TABLE_NAME
        USING ERRCODE = '23514', CONSTRAINT = 'record_link_account_has_record',
              SCHEMA = TG_TABLE_SCHEMA, TABLE = TG_TABLE_NAME, COLUMN = v_email_col,
              DETAIL = 'An account with this email address already has a record here.';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.record_link_check() FROM PUBLIC;

-- AFTER INSERT OR UPDATE OF <email>, <user> on a linked table. Records changes of the user
-- column, blocks an unlinked account from being linked again, and links a record whose address
-- belongs to exactly one verified account that has no record here.
CREATE OR REPLACE FUNCTION metadata.record_link_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_new JSONB := to_jsonb(NEW);
  v_old JSONB;
  v_email_col TEXT := TG_ARGV[0];
  v_user_col TEXT := TG_ARGV[1];
  v_pk_col TEXT := TG_ARGV[2];
  v_record_id TEXT := v_new->>v_pk_col;
  v_old_user UUID;
  v_new_user UUID := (v_new->>v_user_col)::uuid;
  v_source TEXT;
  v_actor UUID := metadata.current_user_id();
  v_email TEXT;
  v_users UUID[];
  v_taken BOOLEAN;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    v_old := to_jsonb(OLD);
    v_old_user := (v_old->>v_user_col)::uuid;

    IF v_old_user IS DISTINCT FROM v_new_user THEN
      v_source := COALESCE(NULLIF(current_setting('civic_os.link_source', true), ''), 'manual');
      INSERT INTO metadata.record_links (table_name, record_id, from_user_id, to_user_id, source, actor_id)
      VALUES (TG_TABLE_NAME, v_record_id, v_old_user, v_new_user, v_source, v_actor);

      IF v_old_user IS NOT NULL THEN
        INSERT INTO metadata.record_link_blocks (table_name, record_id, user_id, created_by)
        VALUES (TG_TABLE_NAME, v_record_id, v_old_user, v_actor)
        ON CONFLICT DO NOTHING;
      END IF;

      IF v_new_user IS NOT NULL THEN
        UPDATE metadata.record_link_problems
        SET resolved_at = now()
        WHERE table_name = TG_TABLE_NAME AND record_id = v_record_id
          AND resolved_at IS NULL AND dismissed_at IS NULL;
      END IF;
    END IF;

    -- Only a record that was and stays unlinked, with a new address, is matched here; an unlink
    -- is never followed by an automatic link.
    IF v_new_user IS NOT NULL OR v_old_user IS NOT NULL
       OR NULLIF(lower(btrim(v_old->>v_email_col)), '') IS NOT DISTINCT FROM NULLIF(lower(btrim(v_new->>v_email_col)), '') THEN
      RETURN NULL;
    END IF;
  ELSIF v_new_user IS NOT NULL THEN
    RETURN NULL;
  END IF;

  v_email := NULLIF(lower(btrim(v_new->>v_email_col)), '');
  IF v_email IS NULL THEN
    RETURN NULL;
  END IF;

  v_users := ARRAY(SELECT metadata._record_link_candidates(TG_TABLE_NAME, v_record_id, v_email));
  IF cardinality(v_users) = 0 THEN
    RETURN NULL;
  ELSIF cardinality(v_users) > 1 THEN
    PERFORM metadata._record_link_problem('ambiguous_account', TG_TABLE_NAME, v_email, v_record_id, NULL);
    RETURN NULL;
  END IF;

  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1)', TG_TABLE_NAME, v_user_col)
  INTO v_taken USING v_users[1];
  IF v_taken THEN
    -- The check trigger refuses this; reached only when the account linked in between.
    PERFORM metadata._record_link_problem('account_has_record', TG_TABLE_NAME, v_email, v_record_id, v_users[1]);
    RETURN NULL;
  END IF;

  PERFORM metadata._set_record_user(TG_TABLE_NAME, v_record_id, v_users[1], 'record_write', true);
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.record_link_trigger() FROM PUBLIC;

CREATE TRIGGER user_profile_extensions_link_install
  AFTER INSERT OR UPDATE OR DELETE ON metadata.user_profile_extensions
  FOR EACH ROW EXECUTE FUNCTION metadata.user_profile_extensions_link_install();

-- Link the unlinked records that carry a user's verified address, in every linked table.
-- Returns the number of records linked. Called by refresh_current_user() at sign-in.
CREATE OR REPLACE FUNCTION metadata.link_records_for_user(p_user_id UUID)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_email TEXT;
  v_ext RECORD;
  v_pk NAME;
  v_record_id TEXT;
  v_taken BOOLEAN;
  v_users UUID[];
  v_linked INT := 0;
BEGIN
  SELECT NULLIF(lower(btrim(p.email::text)), '') INTO v_email
  FROM metadata.civic_os_users_private p
  WHERE p.id = p_user_id AND p.email_verified_at IS NOT NULL;
  IF v_email IS NULL THEN
    RETURN 0;
  END IF;

  FOR v_ext IN
    SELECT e.table_name, e.link_email_column, e.user_fk_column
    FROM metadata.user_profile_extensions e
    WHERE e.link_email_column IS NOT NULL AND e.user_fk_column IS NOT NULL
      AND to_regclass(format('public.%I', e.table_name)) IS NOT NULL
    ORDER BY e.sort_order, e.table_name
  LOOP
    v_pk := metadata._record_pk_column(v_ext.table_name);

    -- The partial unique index allows one unlinked record per address; the btrim test matches its
    -- predicate so the planner can use it.
    EXECUTE format(
      'SELECT t.%I::text FROM public.%I t WHERE t.%I IS NULL AND btrim(t.%I::text) <> '''''
      || ' AND lower(btrim(t.%I::text)) = $1'
      || ' AND NOT EXISTS (SELECT 1 FROM metadata.record_link_blocks b'
      || ' WHERE b.table_name = $2 AND b.record_id = t.%I::text AND b.user_id = $3)',
      v_pk, v_ext.table_name, v_ext.user_fk_column, v_ext.link_email_column, v_ext.link_email_column, v_pk)
    INTO v_record_id USING v_email, v_ext.table_name, p_user_id;
    CONTINUE WHEN v_record_id IS NULL;

    -- Ambiguity first, as in record_link_trigger().
    v_users := ARRAY(SELECT metadata._record_link_candidates(v_ext.table_name, v_record_id, v_email));
    IF cardinality(v_users) > 1 THEN
      PERFORM metadata._record_link_problem('ambiguous_account', v_ext.table_name, v_email, v_record_id, NULL);
      CONTINUE;
    END IF;

    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1)', v_ext.table_name, v_ext.user_fk_column)
    INTO v_taken USING p_user_id;
    IF v_taken THEN
      PERFORM metadata._record_link_problem('account_has_record', v_ext.table_name, v_email, v_record_id, p_user_id);
      CONTINUE;
    END IF;

    v_linked := v_linked + metadata._set_record_user(v_ext.table_name, v_record_id, p_user_id, 'sign_in', true);
  END LOOP;

  RETURN v_linked;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.link_records_for_user(UUID) FROM PUBLIC;

COMMENT ON FUNCTION metadata.link_records_for_user(UUID) IS
  'Links the unlinked profile extension records that carry the user''s verified address, in
   every table with link_email_column set; leaves ambiguous matches and users who already have
   a record to record_link_problems. Returns the number linked (v0.95.0).';


-- ============================================================================
-- 5. SIGN-IN: STAMP THE VERIFIED ADDRESS, THEN LINK
-- ============================================================================
-- Redefines the v0.74.0 function. Unchanged: the insert-only user rows, last_login_at, and the
-- first-login role bootstrap. New: the stored address follows a verified token (D2), the
-- verification stamp follows the token, and linking runs on every sign-in, in a subtransaction
-- whose failure is a WARNING.

CREATE OR REPLACE FUNCTION public.refresh_current_user()
RETURNS metadata.civic_os_users AS $$
DECLARE
  v_user_id UUID;
  v_display_name TEXT;
  v_email TEXT;
  v_email_verified BOOLEAN;
  v_first_name TEXT;
  v_last_name TEXT;
  v_user_roles TEXT[];
  v_role_name TEXT;
  v_role_id SMALLINT;
  v_filtered_roles TEXT[] := '{}';
  v_result metadata.civic_os_users;
  v_rows_inserted INT;
BEGIN
  v_user_id := public.current_user_id();
  v_display_name := public.current_user_name();
  v_email := public.current_user_email();
  v_email_verified := public.current_user_email_verified() AND NULLIF(btrim(v_email), '') IS NOT NULL;

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'No authenticated user found in JWT';
  END IF;

  IF v_display_name IS NULL OR v_display_name = '' THEN
    RAISE EXCEPTION 'No display name found in JWT (name or preferred_username claim required)';
  END IF;

  -- Read first_name/last_name from JWT given_name/family_name claims (OIDC standard)
  -- Fall back to last-space split of display_name for non-OIDC providers
  v_first_name := public.current_user_first_name();
  v_last_name := public.current_user_last_name();

  IF v_first_name IS NULL THEN
    -- Fallback: parse from display_name (supports non-Keycloak providers)
    -- "John Michael Doe" → first="John Michael", last="Doe"
    -- "SingleName" → first="SingleName", last=NULL
    IF position(' ' IN TRIM(v_display_name)) > 0 THEN
      v_last_name := split_part(TRIM(v_display_name), ' ',
                       array_length(string_to_array(TRIM(v_display_name), ' '), 1));
      v_first_name := TRIM(LEFT(TRIM(v_display_name),
                       length(TRIM(v_display_name)) - length(v_last_name) - 1));
    ELSE
      v_first_name := TRIM(v_display_name);
      v_last_name := NULL;
    END IF;
  END IF;

  -- Insert-only user record (no update on conflict).
  -- First login: creates the record. Subsequent logins: no-op.
  -- After first login, profile data is managed by:
  --   Users: /profile page → update_own_profile() RPC
  --   Admins: User Management → update_user_info() RPC
  INSERT INTO metadata.civic_os_users (id, display_name, created_at, updated_at)
  VALUES (v_user_id, public.format_public_display_name(v_display_name), NOW(), NOW())
  ON CONFLICT (id) DO NOTHING;

  -- Track whether this is a genuinely new user (not just zero roles).
  -- ROW_COUNT from INSERT ... ON CONFLICT DO NOTHING: 1 = new user, 0 = existing.
  -- Checking civic_os_users (not user_roles) is deliberate: an admin could revoke
  -- ALL roles, making the user look "new" if we checked user_roles, and
  -- re-bootstrapping from JWT would undo the admin's revocation.
  GET DIAGNOSTICS v_rows_inserted = ROW_COUNT;

  -- Insert-only private user record (same rationale as above), except for the address:
  -- since v0.95.0 a verified token's address is stored and stamped, and an unverified
  -- token reporting a different address clears the stamp (the account no longer vouches
  -- for the stored address). An unverified token never changes the stored address.
  -- NOTE: phone is intentionally excluded — database is the authority for phone,
  -- not JWT claims. Phone is managed via profile page and admin UI (since v0.65.0).
  INSERT INTO metadata.civic_os_users_private
    (id, display_name, email, email_verified_at, first_name, last_name, last_login_at, created_at, updated_at)
  VALUES (v_user_id, v_display_name, v_email, CASE WHEN v_email_verified THEN NOW() END,
          v_first_name, v_last_name, NOW(), NOW(), NOW())
  ON CONFLICT (id) DO UPDATE
    SET last_login_at = NOW(),
        email = CASE WHEN v_email_verified THEN EXCLUDED.email
                     ELSE metadata.civic_os_users_private.email END,
        email_verified_at = CASE
          WHEN v_email_verified THEN
            CASE WHEN lower(btrim(metadata.civic_os_users_private.email::text)) = lower(btrim(EXCLUDED.email::text))
                 THEN COALESCE(metadata.civic_os_users_private.email_verified_at, NOW())
                 ELSE NOW() END
          WHEN lower(btrim(metadata.civic_os_users_private.email::text)) IS DISTINCT FROM lower(btrim(EXCLUDED.email::text))
            THEN NULL
          ELSE metadata.civic_os_users_private.email_verified_at
        END;

  -- Existing user: skip all role sync. Civic OS admin manages roles after first login.
  IF v_rows_inserted > 0 THEN
    -- === FIRST LOGIN ONLY: Bootstrap roles from JWT ===

    -- Use get_real_user_roles() to ignore impersonation header (v0.41.2 fix)
    v_user_roles := public.get_real_user_roles();

    -- Phase 1: Build filtered roles array (skip system roles, auto-create unknown)
    FOREACH v_role_name IN ARRAY v_user_roles
    LOOP
      IF metadata.is_keycloak_system_role(v_role_name) THEN
        CONTINUE;
      END IF;

      -- Lookup role_id by role_key (JWT role names match role_key)
      SELECT id INTO v_role_id
      FROM metadata.roles
      WHERE role_key = v_role_name;

      -- If role doesn't exist, auto-create it from JWT claim.
      -- Explicitly set role_key = display_name to match the Keycloak role name
      -- (bypasses trigger's snake_case transformation for JWT-sourced roles).
      IF v_role_id IS NULL THEN
        INSERT INTO metadata.roles (display_name, role_key)
        VALUES (v_role_name, v_role_name)
        RETURNING id INTO v_role_id;

        RAISE NOTICE 'Auto-created role "%" from JWT', v_role_name;
      END IF;

      v_filtered_roles := array_append(v_filtered_roles, v_role_name);
    END LOOP;

    -- Phase 2 (DELETE) removed entirely — this was the cascade bug.
    -- Roles are only removed by admin action (revoke_user_role RPC),
    -- which correctly syncs to Keycloak via trigger + worker.

    -- Phase 3: Insert roles from JWT (first login only; triggers fire assign jobs)
    INSERT INTO metadata.user_roles (user_id, role_id, synced_at)
    SELECT v_user_id, r.id, NOW()
    FROM metadata.roles r
    WHERE r.role_key = ANY(v_filtered_roles)
      AND NOT EXISTS (
        SELECT 1 FROM metadata.user_roles ur
        WHERE ur.user_id = v_user_id AND ur.role_id = r.id
      );
  END IF;

  -- Every sign-in: link records that carry the verified address (v0.95.0). A failure here,
  -- in an instance trigger say, rolls back only the linking and never blocks sign-in.
  BEGIN
    PERFORM metadata.link_records_for_user(v_user_id);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Record linking failed for user %: % (%)', v_user_id, SQLERRM, SQLSTATE;
  END;

  SELECT * INTO v_result
  FROM metadata.civic_os_users
  WHERE id = v_user_id;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

REVOKE EXECUTE ON FUNCTION public.refresh_current_user() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.refresh_current_user() TO authenticated;

COMMENT ON FUNCTION public.refresh_current_user() IS
    'First-login bootstrapper: creates user record and syncs roles from JWT on
     first login only. Subsequent logins update last_login_at and, since v0.95.0,
     store a verified token''s address with email_verified_at, then link profile
     extension records that carry it (metadata.link_records_for_user(), whose
     failure is a warning). Civic OS is the sole authority for other user data and
     roles after initial bootstrap. Users update their own profile via /profile
     page (update_own_profile RPC), admins via User Management (update_user_info
     RPC). Role changes flow one way: Civic OS DB → Keycloak via trigger + worker
     pipeline. Phone excluded from JWT sync since v0.65.0. Fixed in v0.74.0 to
     eliminate the role sync cascade bug (see docs/notes/ROLE_SYNC_CASCADE_BUG.md).
     Preserves v0.41.2 fix: uses get_real_user_roles() to prevent impersonation
     poisoning.';


-- ============================================================================
-- 6. ADMIN RPCS
-- ============================================================================

CREATE OR REPLACE FUNCTION public.unlink_profile_record(p_table NAME, p_record_id TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_user_col NAME;
  v_user UUID;
BEGIN
  IF NOT metadata.is_admin() THEN
    RAISE EXCEPTION 'Only admins may unlink a profile record' USING ERRCODE = '42501';
  END IF;

  SELECT e.user_fk_column INTO v_user_col
  FROM metadata.user_profile_extensions e
  WHERE e.table_name = p_table AND e.link_email_column IS NOT NULL;
  IF v_user_col IS NULL THEN
    RAISE EXCEPTION 'public.% is not a linked profile extension', p_table
      USING ERRCODE = '22023', HINT = 'record_link_table_not_linked';
  END IF;

  EXECUTE format('SELECT %I FROM public.%I WHERE %I = CAST($1 AS %s)',
                 v_user_col, p_table, metadata._record_pk_column(p_table), metadata._record_pk_type(p_table))
  INTO v_user USING p_record_id;
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Record % of % is not linked to an account', p_record_id, p_table
      USING ERRCODE = '22023', HINT = 'record_link_not_linked';
  END IF;

  -- The link trigger records the change and blocks the account from being linked again.
  PERFORM metadata._set_record_user(p_table, p_record_id, NULL, 'admin_unlink', false);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.unlink_profile_record(NAME, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.unlink_profile_record(NAME, TEXT) TO authenticated;

COMMENT ON FUNCTION public.unlink_profile_record(NAME, TEXT) IS
  'Admin only: clears the account of a linked profile extension record, records it in
   record_links and keeps linking from pairing them again (v0.95.0).';

CREATE OR REPLACE FUNCTION public.move_profile_record(p_table NAME, p_record_id TEXT, p_user_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
DECLARE
  v_user_col NAME;
  v_taken BOOLEAN;
  v_rows INT;
BEGIN
  IF NOT metadata.is_admin() THEN
    RAISE EXCEPTION 'Only admins may move a profile record' USING ERRCODE = '42501';
  END IF;

  SELECT e.user_fk_column INTO v_user_col
  FROM metadata.user_profile_extensions e
  WHERE e.table_name = p_table AND e.link_email_column IS NOT NULL;
  IF v_user_col IS NULL THEN
    RAISE EXCEPTION 'public.% is not a linked profile extension', p_table
      USING ERRCODE = '22023', HINT = 'record_link_table_not_linked';
  END IF;
  IF p_user_id IS NULL OR NOT EXISTS (SELECT 1 FROM metadata.civic_os_users WHERE id = p_user_id) THEN
    RAISE EXCEPTION 'No such account' USING ERRCODE = '22023', HINT = 'record_link_no_account';
  END IF;

  EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE %I = $1 AND %I <> CAST($2 AS %s))',
                 p_table, v_user_col, metadata._record_pk_column(p_table), metadata._record_pk_type(p_table))
  INTO v_taken USING p_user_id, p_record_id;
  IF v_taken THEN
    RAISE EXCEPTION 'That account already has a record in %', p_table
      USING ERRCODE = '22023', HINT = 'record_link_account_taken';
  END IF;

  DELETE FROM metadata.record_link_blocks
  WHERE table_name = p_table AND record_id = p_record_id AND user_id = p_user_id;

  v_rows := metadata._set_record_user(p_table, p_record_id, p_user_id, 'admin_move', false);
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'Record % of % does not exist', p_record_id, p_table
      USING ERRCODE = '22023', HINT = 'record_link_no_record';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.move_profile_record(NAME, TEXT, UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.move_profile_record(NAME, TEXT, UUID) TO authenticated;

COMMENT ON FUNCTION public.move_profile_record(NAME, TEXT, UUID) IS
  'Admin only: links a profile extension record to another account (one without a record in the
   table), recorded in record_links (v0.95.0).';

CREATE OR REPLACE FUNCTION public.dismiss_record_link_problem(p_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public, pg_catalog
AS $$
BEGIN
  IF NOT metadata.is_admin() THEN
    RAISE EXCEPTION 'Only admins may dismiss a record link problem' USING ERRCODE = '42501';
  END IF;

  UPDATE metadata.record_link_problems
  SET dismissed_at = now(), dismissed_by = metadata.current_user_id()
  WHERE id = p_id AND dismissed_at IS NULL AND resolved_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No open record link problem %', p_id
      USING ERRCODE = '22023', HINT = 'record_link_problem_closed';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.dismiss_record_link_problem(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dismiss_record_link_problem(BIGINT) TO authenticated;


-- ============================================================================
-- 7. VIEWS
-- ============================================================================

DROP VIEW IF EXISTS public.user_profile_extensions;

CREATE VIEW public.user_profile_extensions AS
SELECT
  e.table_name,
  e.sort_order,
  e.is_required AND NOT (e.exempt_roles && metadata.get_user_roles()::NAME[]) AS is_required,
  metadata.t('entity', e.table_name::TEXT || '.display_name',
    COALESCE(e.display_name, ent.display_name, e.table_name::TEXT)) AS display_name,
  metadata.t('entity', e.table_name::TEXT || '.description',
    e.description) AS description,
  e.user_fk_column,
  COALESCE(e.user_fk_constraint,
    e.table_name || '_' || e.user_fk_column || '_fkey') AS user_fk_constraint,
  e.exempt_roles,
  e.link_email_column
FROM metadata.user_profile_extensions e
LEFT JOIN metadata.entities ent ON ent.table_name = e.table_name
ORDER BY e.sort_order, e.table_name;

ALTER VIEW public.user_profile_extensions SET (security_invoker = true);
GRANT SELECT ON public.user_profile_extensions TO web_anon, authenticated;

CREATE VIEW public.record_link_history WITH (security_invoker = true) AS
SELECT
  l.id,
  l.table_name,
  metadata.t('entity', l.table_name::TEXT || '.display_name',
    COALESCE(e.display_name, ent.display_name, l.table_name::TEXT)) AS table_display_name,
  l.record_id,
  l.from_user_id,
  fu.display_name AS from_display_name,
  l.to_user_id,
  tu.display_name AS to_display_name,
  l.source,
  l.actor_id,
  au.display_name AS actor_display_name,
  l.created_at
FROM metadata.record_links l
LEFT JOIN metadata.user_profile_extensions e ON e.table_name = l.table_name
LEFT JOIN metadata.entities ent ON ent.table_name = l.table_name
LEFT JOIN metadata.civic_os_users fu ON fu.id = l.from_user_id
LEFT JOIN metadata.civic_os_users tu ON tu.id = l.to_user_id
LEFT JOIN metadata.civic_os_users au ON au.id = l.actor_id;

GRANT SELECT ON public.record_link_history TO authenticated;

CREATE VIEW public.record_link_problems WITH (security_invoker = true) AS
SELECT
  p.id,
  p.kind,
  p.table_name,
  metadata.t('entity', p.table_name::TEXT || '.display_name',
    COALESCE(e.display_name, ent.display_name, p.table_name::TEXT)) AS table_display_name,
  p.email_normalized AS email,
  p.record_id,
  p.user_id,
  u.display_name AS user_display_name,
  p.occurrences,
  p.created_at,
  p.last_seen_at,
  CASE WHEN p.resolved_at IS NOT NULL THEN 'resolved'
       WHEN p.dismissed_at IS NOT NULL THEN 'dismissed'
       ELSE 'open' END AS status,
  p.dismissed_at,
  p.dismissed_by,
  p.resolved_at
FROM metadata.record_link_problems p
LEFT JOIN metadata.user_profile_extensions e ON e.table_name = p.table_name
LEFT JOIN metadata.entities ent ON ent.table_name = p.table_name
LEFT JOIN metadata.civic_os_users u ON u.id = p.user_id;

GRANT SELECT ON public.record_link_problems TO authenticated;


-- ============================================================================
-- 8. NAMED CHECK ERRORS
-- ============================================================================

INSERT INTO metadata.constraint_messages (constraint_name, table_name, column_name, error_message) VALUES
  ('record_link_duplicate_email', '*', NULL,
   'Another record that is not linked to an account already uses this email address.'),
  ('record_link_account_has_record', '*', NULL,
   'An account with this email address already has a record here.')
ON CONFLICT (constraint_name) DO NOTHING;

COMMIT;
