#!/bin/bash
# =============================================================================
# Functional Test: v0-95-0 record links by verified email (issue #227)
# =============================================================================
#   1. (rolled back) Configuration: link_email_column refusals (22023), the index and triggers it
#      installs, and their removal when the column is cleared or the extension deleted; long
#      table names sharing a prefix get separate indexes.
#   2. (rolled back) Sign-in: a verified address links an unlinked record, ignoring case;
#      an unverified address links nothing and leaves the stored address; a later unverified token
#      or an address change clears the stamp; NULL addresses never match or collide, and the
#      email_address domain refuses blank and space-padded ones; a
#      provisioned user who never signed in is not matched; an address two verified accounts share
#      is reported as ambiguous, not as an account that already has a record.
#   3. (rolled back) Record writes: an insert or address change links to the one verified account;
#      a duplicate unlinked address and an account that has a record raise named 23514 errors; a
#      linked record is never moved; an ambiguous address and an account that already has a record
#      leave one problem row whose occurrences grow; dismissed problems stay dismissed.
#   4. (rolled back) Admin: unlink sticks and blocks relinking (also when another verified account
#      with the address has a record), move links and clears the block,
#      both are in record_link_history with the actor; non-admins see empty views and get 42501;
#      instance triggers fire on a link; a failure inside linking leaves sign-in working.
#   5. (committed, cleaned up) Concurrency: two sessions inserting one unlinked address leave one row.
#
# Usage:
#   ./tests/functional/v0-95-0-record-links-test.sh
#
# Environment overrides (the psql user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'
PASS=0; FAIL=0
pass() { echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1)); }
fail() { echo -e "  ${RED}FAIL${NC} $1"; FAIL=$((FAIL + 1)); }

# Shared fixture, prepended to each rolled-back section: helpers, users and a linked table.
read -r -d '' SETUP <<'SQL'
BEGIN;
SELECT set_config('request.jwt.claims', '{}', true);

CREATE TABLE public.rl_clients (
  id BIGSERIAL PRIMARY KEY,
  name TEXT NOT NULL,
  email email_address,
  user_id UUID UNIQUE REFERENCES metadata.civic_os_users(id),
  phone_count INT NOT NULL DEFAULT 0
);
INSERT INTO metadata.entities (table_name) VALUES ('rl_clients');
INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column, link_email_column)
VALUES ('rl_clients', 'user_id', 'email');
GRANT SELECT ON public.rl_clients TO authenticated;

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;
-- true when p_sql raises 23514 naming p_constraint
CREATE FUNCTION pg_temp.expect_check(p_sql text, p_constraint text) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE v_c text;
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS v_c = CONSTRAINT_NAME;
  RETURN v_c = p_constraint;
END $$;
-- Signs a user in as the app does: claims, then refresh_current_user(). Leaves the claims set.
CREATE FUNCTION pg_temp.sign_in(p_sub uuid, p_email text, p_verified boolean, p_name text, p_admin boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', p_sub, 'email', p_email, 'email_verified', p_verified, 'name', p_name,
    'preferred_username', lower(replace(p_name, ' ', '.')),
    'realm_access', json_build_object('roles', CASE WHEN p_admin THEN json_build_array('admin') ELSE json_build_array() END)
  )::text, true);
  PERFORM public.refresh_current_user();
END $$;
CREATE FUNCTION pg_temp.as_claims(p_sub uuid, p_admin boolean) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', p_sub,
    'realm_access', json_build_object('roles', CASE WHEN p_admin THEN json_build_array('admin') ELSE json_build_array() END))::text, true)::void;
$$;
CREATE FUNCTION pg_temp.user_of(p_name text) RETURNS uuid LANGUAGE sql AS $$
  SELECT user_id FROM public.rl_clients WHERE name = p_name
$$;
-- A provisioned account: user rows, no verification stamp.
CREATE FUNCTION pg_temp.provision(p_id uuid, p_email text, p_name text) RETURNS void LANGUAGE sql AS $$
  INSERT INTO metadata.civic_os_users (id, display_name) VALUES (p_id, p_name);
  INSERT INTO metadata.civic_os_users_private (id, display_name, email) VALUES (p_id, p_name, p_email);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text), pg_temp.expect_check(text, text),
  pg_temp.as_claims(uuid, boolean) TO PUBLIC;

SQL

run_section() {  # $1 = label; SQL on stdin follows the fixture
  if { printf '%s\n' "$SETUP"; cat; } | psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null; then
    pass "$1"
  else
    fail "$1"
  fi
}

# Users (fixed ids so failures are readable)
#   a1 Amina, a2 Amina Two, b1 Bo, c1 Cy, d1 Di, e1 Ed, f1 Fay, 91 Gus, 81 Hal, 71/72 Ivy twins, 61/62 Jo twins, ad Admin

# -----------------------------------------------------------------------------
echo -e "${BOLD}1. Configuration (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "link_email_column refusals, installed objects and their removal" <<'SQL'
CREATE TABLE public.rl_bad (
  id BIGSERIAL PRIMARY KEY,
  email email_address,
  email_text TEXT,
  n INT,
  user_big BIGINT,
  user_req UUID NOT NULL,
  user_free UUID
);
INSERT INTO metadata.entities (table_name) VALUES ('rl_bad'), ('rl_missing');
INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column) VALUES ('rl_bad', 'user_free');

DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column, link_email_column)
    VALUES ('rl_missing', 'user_id', 'email')$q$, '22023'), 'missing table';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'nope' WHERE table_name = 'rl_bad'$q$, '22023'), 'missing column';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'n' WHERE table_name = 'rl_bad'$q$, '22023'), 'not text';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'email_text' WHERE table_name = 'rl_bad'$q$, '22023'), 'text, not email_address';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'email', user_fk_column = NULL WHERE table_name = 'rl_bad'$q$, '22023'), 'no user column';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'email', user_fk_column = 'user_big' WHERE table_name = 'rl_bad'$q$, '22023'), 'user column not uuid';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'email', user_fk_column = 'user_req' WHERE table_name = 'rl_bad'$q$, '22023'), 'user column NOT NULL';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'email' WHERE table_name = 'rl_bad'$q$, '22023'), 'user column not unique';
END $$;

-- Duplicate unlinked addresses (ignoring case) refuse; NULL ones do not count.
ALTER TABLE public.rl_bad ADD CONSTRAINT rl_bad_user_free_key UNIQUE (user_free);
INSERT INTO public.rl_bad (email, user_req) VALUES ('x@example.test', gen_random_uuid()), ('X@Example.test', gen_random_uuid()),
  (NULL, gen_random_uuid()), (NULL, gen_random_uuid());
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_email_column = 'email' WHERE table_name = 'rl_bad'$q$, '22023'), 'duplicate unlinked addresses';
END $$;
DELETE FROM public.rl_bad WHERE email = 'x@example.test';
ALTER TABLE public.rl_bad ALTER COLUMN user_req DROP NOT NULL;
UPDATE metadata.user_profile_extensions SET link_email_column = 'email' WHERE table_name = 'rl_bad';

-- Installed: index, both link triggers and the invitation cancel trigger (v0.96.0), sorted after instance triggers.
DO $$
DECLARE v_triggers text[];
BEGIN
  ASSERT to_regclass('public.rl_bad_record_link_email') IS NOT NULL, 'index installed';
  ASSERT to_regclass('public.rl_clients_record_link_email') IS NOT NULL, 'fixture index installed';
  SELECT array_agg(tgname::text ORDER BY tgname) INTO v_triggers FROM pg_trigger
  WHERE tgrelid = 'public.rl_bad'::regclass AND NOT tgisinternal;
  ASSERT v_triggers = ARRAY['zz_civic_os_record_invite_cancel', 'zz_civic_os_record_link', 'zz_civic_os_record_link_check'], 'triggers: ' || v_triggers::text;
END $$;

-- Cleared: objects gone. Set again, then deleted: gone.
UPDATE metadata.user_profile_extensions SET link_email_column = NULL WHERE table_name = 'rl_bad';
DO $$
BEGIN
  ASSERT to_regclass('public.rl_bad_record_link_email') IS NULL, 'index dropped on clear';
  ASSERT NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.rl_bad'::regclass AND tgname LIKE 'zz_civic_os_record_link%'), 'triggers dropped on clear';
END $$;
UPDATE metadata.user_profile_extensions SET link_email_column = 'email' WHERE table_name = 'rl_bad';
DELETE FROM metadata.user_profile_extensions WHERE table_name = 'rl_bad';
DO $$
BEGIN
  ASSERT to_regclass('public.rl_bad_record_link_email') IS NULL, 'index dropped on delete';
  ASSERT NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.rl_bad'::regclass AND tgname LIKE 'zz_civic_os_record_link%'), 'triggers dropped on delete';
END $$;

-- Long table names that share a prefix get an index each, and clearing one keeps the other's.
CREATE TABLE public.rl_long_name_padding_padding_padding_padding_one (id BIGSERIAL PRIMARY KEY, email email_address, user_id UUID UNIQUE);
CREATE TABLE public.rl_long_name_padding_padding_padding_padding_two (id BIGSERIAL PRIMARY KEY, email email_address, user_id UUID UNIQUE);
INSERT INTO metadata.entities (table_name) VALUES
  ('rl_long_name_padding_padding_padding_padding_one'), ('rl_long_name_padding_padding_padding_padding_two');
INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column, link_email_column) VALUES
  ('rl_long_name_padding_padding_padding_padding_one', 'user_id', 'email'),
  ('rl_long_name_padding_padding_padding_padding_two', 'user_id', 'email');
UPDATE metadata.user_profile_extensions SET link_email_column = NULL
WHERE table_name = 'rl_long_name_padding_padding_padding_padding_one';
DO $$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM pg_index WHERE indrelid = 'public.rl_long_name_padding_padding_padding_padding_one'::regclass
                     AND NOT indisprimary AND indexrelid::regclass::text LIKE '%record_link_email'), 'cleared long table kept its index';
  ASSERT EXISTS (SELECT 1 FROM pg_index WHERE indrelid = 'public.rl_long_name_padding_padding_padding_padding_two'::regclass
                 AND indexrelid::regclass::text LIKE '%record_link_email'), 'second long table lost its index';
END $$;

-- A non-admin API caller cannot turn linking off (RLS leaves the row unchanged).
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000b1', false);
UPDATE metadata.user_profile_extensions SET link_email_column = NULL WHERE table_name = 'rl_clients';
RESET ROLE;
DO $$
BEGIN
  ASSERT (SELECT link_email_column FROM metadata.user_profile_extensions WHERE table_name = 'rl_clients') = 'email', 'non-admin changed config';
  ASSERT (SELECT link_email_column FROM public.user_profile_extensions WHERE table_name = 'rl_clients') = 'email', 'view exposes link_email_column';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}2. Sign-in (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "verified sign-in links; unverified, NULL and provisioned addresses do not" <<'SQL'
INSERT INTO public.rl_clients (name, email) VALUES
  ('Amina', 'Amina@Example.TEST'),
  ('Bo', 'bo@example.test'),
  ('Null1', NULL), ('Null2', NULL),
  ('Gus', 'gus@example.test');

-- D-1: case ignored
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000a1', 'amina@example.test', true, 'Amina Haddad');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Amina') = '00000000-0000-4000-8000-0000000000a1', 'Amina not linked';
  ASSERT (SELECT email_verified_at FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000a1') IS NOT NULL, 'Amina not stamped';
  ASSERT (SELECT count(*) FROM metadata.record_links WHERE table_name = 'rl_clients' AND source = 'sign_in'
          AND to_user_id = '00000000-0000-4000-8000-0000000000a1' AND from_user_id IS NULL
          AND actor_id = '00000000-0000-4000-8000-0000000000a1') = 1, 'sign_in history row';
END $$;

-- D-2: unverified links nothing; the stored address does not follow an unverified token
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000b1', 'bo@example.test', false, 'Bo Li');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Bo') IS NULL, 'Bo linked while unverified';
  ASSERT (SELECT email_verified_at FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000b1') IS NULL, 'Bo stamped while unverified';
END $$;
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000b1', 'bo@example.test', true, 'Bo Li');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Bo') = '00000000-0000-4000-8000-0000000000b1', 'Bo not linked once verified';
END $$;
-- a later unverified token with another address: address kept, stamp cleared
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000b1', 'bo.new@example.test', false, 'Bo Li');
DO $$
BEGIN
  ASSERT (SELECT email FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000b1') = 'bo@example.test', 'unverified address stored';
  ASSERT (SELECT email_verified_at FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000b1') IS NULL, 'stamp kept for a different unverified address';
  ASSERT pg_temp.user_of('Bo') = '00000000-0000-4000-8000-0000000000b1', 'Bo unlinked by a stamp change';
END $$;
-- a verified token with a new address stores it; any other address change clears the stamp
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000b1', 'bo.new@example.test', true, 'Bo Li');
DO $$
BEGIN
  ASSERT (SELECT email FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000b1') = 'bo.new@example.test', 'verified address not stored';
  ASSERT (SELECT email_verified_at FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000b1') IS NOT NULL, 'verified address not stamped';
END $$;
UPDATE metadata.civic_os_users_private SET email = 'bo.third@example.test' WHERE id = '00000000-0000-4000-8000-0000000000b1';
DO $$
BEGIN
  ASSERT (SELECT email_verified_at FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000b1') IS NULL, 'address change kept the stamp';
END $$;

-- D-3: NULL never matches (and two coexist unlinked); the domain refuses blank and padded addresses
DO $$
BEGIN
  ASSERT (SELECT count(*) FROM public.rl_clients WHERE name IN ('Null1','Null2') AND user_id IS NULL) = 2, 'NULL addresses linked';
  ASSERT pg_temp.expect_sqlstate($q$INSERT INTO public.rl_clients (name, email) VALUES ('Blank', '')$q$, '23514'), 'blank address stored';
  ASSERT pg_temp.expect_sqlstate($q$INSERT INTO public.rl_clients (name, email) VALUES ('Padded', ' pad@example.test ')$q$, '23514'), 'padded address stored';
  ASSERT metadata.link_records_for_user('00000000-0000-4000-8000-0000000000a1') = 0, 'relinking returned a count';
END $$;

-- D-8: a provisioned account with no stamp is not matched, by sign-in linking or by a write
SELECT pg_temp.provision('00000000-0000-4000-8000-000000000091', 'gus@example.test', 'Gus');
DO $$
BEGIN
  ASSERT metadata.link_records_for_user('00000000-0000-4000-8000-000000000091') = 0, 'unverified provisioned user linked';
  ASSERT pg_temp.user_of('Gus') IS NULL, 'Gus linked';
END $$;
UPDATE public.rl_clients SET email = 'GUS@example.test' WHERE name = 'Gus';
DO $$
BEGIN
  ASSERT pg_temp.user_of('Gus') IS NULL, 'Gus linked by an address change';
END $$;

-- D-4: sign-in reports an address two verified accounts share as ambiguous, before asking whether
-- the account signing in already has a record
SELECT pg_temp.sign_in('00000000-0000-4000-8000-000000000061', 'jo@example.test', true, 'Jo One');
INSERT INTO public.rl_clients (name, email, user_id) VALUES ('Jo', 'jo.own@example.test', '00000000-0000-4000-8000-000000000061');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-000000000062', 'jo@example.test', true, 'Jo Two');
INSERT INTO public.rl_clients (name, email) VALUES ('Jo Spare', 'jo@example.test');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-000000000061', 'jo@example.test', true, 'Jo One');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Jo Spare') IS NULL, 'ambiguous record linked at sign-in';
  ASSERT (SELECT occurrences FROM metadata.record_link_problems WHERE kind = 'ambiguous_account' AND email_normalized = 'jo@example.test') = 2, 'sign-in did not report the ambiguity';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.record_link_problems WHERE kind = 'account_has_record' AND email_normalized = 'jo@example.test'), 'sign-in reported account_has_record for an ambiguous address';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}3. Record writes, named errors and problems (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "writes link to one verified account; duplicates and taken accounts refuse; problems dedupe" <<'SQL'
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000c1', 'cy@example.test', true, 'Cy Ode');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000e1', 'ed@example.test', true, 'Ed Ma');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000d1', 'di@example.test', 'Di');
SELECT set_config('request.jwt.claims', '{}', true);

-- D-7: insert links to a verified account; not to an unverified one; an address change links
INSERT INTO public.rl_clients (name, email) VALUES ('Cy', 'CY@example.test'), ('Di', 'di@example.test'), ('Ed', 'typo@example.test');
UPDATE public.rl_clients SET email = 'Ed@Example.test' WHERE name = 'Ed';
DO $$
BEGIN
  ASSERT pg_temp.user_of('Cy') = '00000000-0000-4000-8000-0000000000c1', 'Cy not linked on insert';
  ASSERT pg_temp.user_of('Di') IS NULL, 'Di linked while unverified';
  ASSERT pg_temp.user_of('Ed') = '00000000-0000-4000-8000-0000000000e1', 'Ed not linked on address change';
  ASSERT (SELECT count(*) FROM metadata.record_links WHERE table_name = 'rl_clients' AND source = 'record_write') = 2, 'record_write history';
END $$;

-- D-4: a second unlinked record with an address refuses, by name
DO $$
BEGIN
  ASSERT pg_temp.expect_check($q$INSERT INTO public.rl_clients (name, email) VALUES ('Di 2', 'DI@example.test')$q$, 'record_link_duplicate_email'), 'duplicate insert';
  ASSERT pg_temp.expect_check($q$UPDATE public.rl_clients SET email = 'di@example.test' WHERE name = 'Cy' AND false$q$, 'record_link_duplicate_email') = false, 'no-op update raised';
END $$;
INSERT INTO public.rl_clients (name, email) VALUES ('Other', 'other@example.test');
DO $$
BEGIN
  ASSERT pg_temp.expect_check($q$UPDATE public.rl_clients SET email = 'Di@example.test' WHERE name = 'Other'$q$, 'record_link_duplicate_email'), 'duplicate update';
  -- unrelated edits of an unlinked record pass
  UPDATE public.rl_clients SET phone_count = phone_count + 1 WHERE name = 'Di';
  ASSERT (SELECT constraint_name FROM metadata.constraint_messages WHERE constraint_name = 'record_link_duplicate_email') IS NOT NULL, 'message row';
END $$;

-- D-5: an account that has a record cannot get a second one by a write
DO $$
BEGIN
  ASSERT pg_temp.expect_check($q$INSERT INTO public.rl_clients (name, email) VALUES ('Cy 2', 'cy@example.test')$q$, 'record_link_account_has_record'), 'second record for Cy';
END $$;

-- D-5 at sign-in: Fay's record was entered before she verified, and she was given another one by hand
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000f1', 'fay@example.test', 'Fay');
INSERT INTO public.rl_clients (name, email) VALUES ('Fay', 'fay@example.test');
INSERT INTO public.rl_clients (name, email, user_id) VALUES ('Fay by hand', 'fay.work@example.test', '00000000-0000-4000-8000-0000000000f1');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000f1', 'fay@example.test', true, 'Fay Ng');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000f1', 'fay@example.test', true, 'Fay Ng');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Fay') IS NULL, 'Fay given a second record';
  ASSERT (SELECT count(*) FROM metadata.record_link_problems WHERE kind = 'account_has_record' AND email_normalized = 'fay@example.test') = 1, 'one problem row';
  ASSERT (SELECT occurrences FROM metadata.record_link_problems WHERE kind = 'account_has_record' AND email_normalized = 'fay@example.test') = 2, 'occurrences grew';
END $$;

-- D-6: a linked record is never moved, at sign-in or by an address change
SELECT pg_temp.provision('00000000-0000-4000-8000-000000000081', 'hal@example.test', 'Hal');
INSERT INTO public.rl_clients (name, email, user_id) VALUES ('Linked to Hal', 'gus@example.test', '00000000-0000-4000-8000-000000000081');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-000000000091', 'gus@example.test', true, 'Gus Ro');
UPDATE public.rl_clients SET email = 'GUS@example.test' WHERE name = 'Linked to Hal';
DO $$
BEGIN
  ASSERT pg_temp.user_of('Linked to Hal') = '00000000-0000-4000-8000-000000000081', 'linked record moved';
END $$;

-- Ambiguous: two verified accounts share an address; the record waits, with one problem
SELECT pg_temp.sign_in('00000000-0000-4000-8000-000000000071', 'ivy@example.test', true, 'Ivy One');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-000000000072', 'ivy@example.test', true, 'Ivy Two');
SELECT set_config('request.jwt.claims', '{}', true);
INSERT INTO public.rl_clients (name, email) VALUES ('Ivy', 'ivy@example.test');
SELECT metadata.link_records_for_user('00000000-0000-4000-8000-000000000071');
DO $$
DECLARE v_id bigint;
BEGIN
  ASSERT pg_temp.user_of('Ivy') IS NULL, 'ambiguous record linked';
  SELECT id INTO v_id FROM metadata.record_link_problems WHERE kind = 'ambiguous_account' AND email_normalized = 'ivy@example.test';
  ASSERT v_id IS NOT NULL, 'no ambiguous problem';
  ASSERT (SELECT occurrences FROM metadata.record_link_problems WHERE id = v_id) = 2, 'ambiguous occurrences';
  -- dismissed: the same case is not raised again
  PERFORM pg_temp.as_claims('00000000-0000-4000-8000-000000000071', true);
  PERFORM public.dismiss_record_link_problem(v_id);
  PERFORM metadata.link_records_for_user('00000000-0000-4000-8000-000000000072');
  ASSERT (SELECT count(*) FROM metadata.record_link_problems WHERE kind = 'ambiguous_account' AND email_normalized = 'ivy@example.test') = 1, 'dismissed problem reopened';
  ASSERT (SELECT status FROM public.record_link_problems WHERE id = v_id) = 'dismissed', 'status not dismissed';
  ASSERT pg_temp.expect_sqlstate(format('SELECT public.dismiss_record_link_problem(%s)', v_id), '22023'), 'second dismiss';
END $$;

-- A link resolves the record's open problems
SELECT set_config('request.jwt.claims', '{}', true);
UPDATE metadata.civic_os_users_private SET email = 'ivy2@example.test' WHERE id = '00000000-0000-4000-8000-000000000072';
UPDATE metadata.record_link_problems SET dismissed_at = NULL, dismissed_by = NULL WHERE kind = 'ambiguous_account';
SELECT metadata.link_records_for_user('00000000-0000-4000-8000-000000000071');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Ivy') = '00000000-0000-4000-8000-000000000071', 'Ivy not linked once unambiguous';
  ASSERT (SELECT resolved_at FROM metadata.record_link_problems WHERE kind = 'ambiguous_account' AND email_normalized = 'ivy@example.test') IS NOT NULL, 'problem not resolved';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}4. Admin unlink and move, access, instance triggers, failures (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "unlink sticks, move links, history names the actor, non-admins refused, triggers fire" <<'SQL'
CREATE TABLE public.rl_fired (record_id BIGINT, user_id UUID);
CREATE FUNCTION public.rl_after_update() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.user_id IS DISTINCT FROM OLD.user_id THEN
    INSERT INTO public.rl_fired VALUES (NEW.id, NEW.user_id);
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER rl_after_update AFTER UPDATE ON public.rl_clients FOR EACH ROW EXECUTE FUNCTION public.rl_after_update();
CREATE FUNCTION public.rl_boom() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.name = 'Boom' AND NEW.user_id IS NOT NULL THEN
    RAISE EXCEPTION 'instance trigger refused';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER rl_boom BEFORE UPDATE ON public.rl_clients FOR EACH ROW EXECUTE FUNCTION public.rl_boom();

SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000ad', 'admin@example.test', true, 'Ada Admin', true);
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000c1', 'cy@example.test', true, 'Cy Ode');
INSERT INTO public.rl_clients (name, email) VALUES ('Amina', 'amina@example.test'), ('Boom', 'boom@example.test');
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000a1', 'amina@example.test', true, 'Amina Haddad');

-- D-11: the instance AFTER trigger saw the link
DO $$
BEGIN
  ASSERT pg_temp.user_of('Amina') = '00000000-0000-4000-8000-0000000000a1', 'Amina not linked';
  ASSERT (SELECT count(*) FROM public.rl_fired WHERE user_id = '00000000-0000-4000-8000-0000000000a1') = 1, 'instance trigger did not fire';
END $$;

-- D-14: an instance trigger that raises inside linking leaves sign-in working and the record unlinked
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000b0', 'boom@example.test', true, 'Bea Oom');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Boom') IS NULL, 'Boom linked despite the failure';
  ASSERT (SELECT last_login_at FROM metadata.civic_os_users_private WHERE id = '00000000-0000-4000-8000-0000000000b0') IS NOT NULL, 'sign-in rolled back';
END $$;

-- D-10: non-admins: empty views, 42501 from every RPC
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000c1', false);
DO $$
DECLARE v_id text := (SELECT id::text FROM public.rl_clients WHERE name = 'Amina');
BEGIN
  ASSERT (SELECT count(*) FROM public.record_link_history) = 0, 'non-admin reads history';
  ASSERT (SELECT count(*) FROM public.record_link_problems) = 0, 'non-admin reads problems';
  ASSERT pg_temp.expect_sqlstate(format($q$SELECT public.unlink_profile_record('rl_clients', %L)$q$, v_id), '42501'), 'unlink';
  ASSERT pg_temp.expect_sqlstate(format($q$SELECT public.move_profile_record('rl_clients', %L, '00000000-0000-4000-8000-0000000000c1')$q$, v_id), '42501'), 'move';
  ASSERT pg_temp.expect_sqlstate('SELECT public.dismiss_record_link_problem(1)', '42501'), 'dismiss';
END $$;

-- D-9: admin unlink and move
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000ad', true);
DO $$
DECLARE v_id text := (SELECT id::text FROM public.rl_clients WHERE name = 'Amina');
BEGIN
  ASSERT (SELECT count(*) FROM public.record_link_history) >= 1, 'admin cannot read history';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.unlink_profile_record('rl_nope', '1')$q$, '22023'), 'unlink unknown table';
  PERFORM public.unlink_profile_record('rl_clients', v_id);
  ASSERT pg_temp.expect_sqlstate(format($q$SELECT public.unlink_profile_record('rl_clients', %L)$q$, v_id), '22023'), 'unlink an unlinked record';
END $$;
RESET ROLE;
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000a1', 'amina@example.test', true, 'Amina Haddad');
DO $$
BEGIN
  ASSERT pg_temp.user_of('Amina') IS NULL, 'unlink did not stick';
  ASSERT EXISTS (SELECT 1 FROM metadata.record_link_blocks WHERE table_name = 'rl_clients'
                 AND user_id = '00000000-0000-4000-8000-0000000000a1' AND created_by = '00000000-0000-4000-8000-0000000000ad'), 'no block';
  ASSERT (SELECT count(*) FROM public.record_link_history WHERE source = 'admin_unlink'
          AND from_user_id = '00000000-0000-4000-8000-0000000000a1' AND actor_display_name IS NOT NULL
          AND actor_id = '00000000-0000-4000-8000-0000000000ad') = 1, 'unlink history';
END $$;
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000ad', true);
DO $$
DECLARE v_id text := (SELECT id::text FROM public.rl_clients WHERE name = 'Amina');
BEGIN
  ASSERT pg_temp.expect_sqlstate(format($q$SELECT public.move_profile_record('rl_clients', %L, gen_random_uuid())$q$, v_id), '22023'), 'move to no account';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.move_profile_record('rl_clients', '999999', '00000000-0000-4000-8000-0000000000a1')$q$, '22023'), 'move a missing record';
  PERFORM public.move_profile_record('rl_clients', v_id, '00000000-0000-4000-8000-0000000000a1');
END $$;
RESET ROLE;
DO $$
BEGIN
  ASSERT pg_temp.user_of('Amina') = '00000000-0000-4000-8000-0000000000a1', 'move did not link';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.record_link_blocks WHERE user_id = '00000000-0000-4000-8000-0000000000a1'), 'block kept';
  ASSERT (SELECT count(*) FROM metadata.record_links WHERE source = 'admin_move'
          AND to_user_id = '00000000-0000-4000-8000-0000000000a1' AND actor_id = '00000000-0000-4000-8000-0000000000ad') = 1, 'move history';
  -- an account that has a record cannot receive another by a move
  INSERT INTO public.rl_clients (name, email) VALUES ('Spare', NULL);
  PERFORM pg_temp.as_claims('00000000-0000-4000-8000-0000000000ad', true);
  ASSERT pg_temp.expect_sqlstate(format($q$SELECT public.move_profile_record('rl_clients', %L, '00000000-0000-4000-8000-0000000000a1')$q$,
    (SELECT id FROM public.rl_clients WHERE name = 'Spare')), '22023'), 'move to an account with a record';
END $$;
-- An unlink is not refused because another verified account with the address has a record.
UPDATE metadata.civic_os_users_private SET email = 'amina.new@example.test'
WHERE id = '00000000-0000-4000-8000-0000000000a1';
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000a2', 'amina@example.test', true, 'Amina Two');
INSERT INTO public.rl_clients (name, email, user_id) VALUES ('Amina Two', 'two@example.test', '00000000-0000-4000-8000-0000000000a2');
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000ad', true);
SELECT public.unlink_profile_record('rl_clients', (SELECT id::text FROM public.rl_clients WHERE name = 'Amina'));
DO $$
BEGIN
  ASSERT pg_temp.user_of('Amina') IS NULL, 'unlink refused or reverted';
  ASSERT pg_temp.user_of('Amina Two') = '00000000-0000-4000-8000-0000000000a2', 'other record moved';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}5. Concurrent inserts of one address (committed, cleaned up)${NC}"
# -----------------------------------------------------------------------------
cleanup() {
  psql "$DATABASE_URL" -q -o /dev/null <<'SQL' 2>/dev/null
DELETE FROM metadata.user_profile_extensions WHERE table_name = 'rl_race';
DELETE FROM metadata.entities WHERE table_name = 'rl_race';
DELETE FROM metadata.record_links WHERE table_name = 'rl_race';
DELETE FROM metadata.record_link_problems WHERE table_name = 'rl_race';
DROP TABLE IF EXISTS public.rl_race;
SQL
}
cleanup
trap cleanup EXIT
if psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null <<'SQL'
CREATE TABLE public.rl_race (id BIGSERIAL PRIMARY KEY, email email_address, user_id UUID UNIQUE REFERENCES metadata.civic_os_users(id));
INSERT INTO metadata.entities (table_name) VALUES ('rl_race');
INSERT INTO metadata.user_profile_extensions (table_name, user_fk_column, link_email_column) VALUES ('rl_race', 'user_id', 'email');
SQL
then
  # A holds the address lock until it commits; B starts while A waits.
  psql "$DATABASE_URL" -q -o /dev/null -c "BEGIN; INSERT INTO public.rl_race (email) VALUES ('race@example.test'); SELECT pg_sleep(2); COMMIT;" &
  A_PID=$!
  sleep 0.5
  B_OUT=$(psql "$DATABASE_URL" -q -o /dev/null -c "INSERT INTO public.rl_race (email) VALUES ('RACE@example.test');" 2>&1)
  wait $A_PID
  ROWS=$(psql "$DATABASE_URL" -Atc "SELECT count(*) FROM public.rl_race")
  if [ "$ROWS" = "1" ] && echo "$B_OUT" | grep -q "record_link_duplicate_email"; then
    pass "one row left; the second writer got record_link_duplicate_email"
  else
    fail "concurrent inserts: rows=$ROWS, second writer: $B_OUT"
  fi
else
  fail "concurrency fixture"
fi

echo
echo -e "${BOLD}Results:${NC} ${GREEN}${PASS} passed${NC}, ${RED}${FAIL} failed${NC}"
[ "$FAIL" -eq 0 ]
