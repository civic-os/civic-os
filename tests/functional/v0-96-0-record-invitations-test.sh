#!/bin/bash
# =============================================================================
# Functional Test: v0-96-0 record invitations and account creation (issue #225)
# =============================================================================
#   1. (rolled back) Invite: no account sends one email job and stores only the token's hash; a
#      verified account links at once (source invite) and sends nothing; an account that already
#      has a record and an ambiguous address are refused; an unverified account still gets an
#      email; a linked record and a record without an address are refused; a resend rotates the
#      token so the old link stops working.
#   2. (rolled back) Accept: the invitee links the record; accepting again is idempotent for the
#      same user and already_used for another; expired, canceled, failed, unknown and malformed
#      tokens; an accepter who already has a record; a record linked to the invitee at sign-in.
#   3. (rolled back) Cancel: an address change, a link by another path and a delete cancel open
#      invitations; an unrelated column change does not.
#   4. (rolled back) Access: staff need update on the table, a record they can see (42501,
#      P0002) and one their row policies let them edit (42501); accept needs a signed-in user; the view shows invitations to admins, the inviter
#      and staff with update, never the token hash; the worker callbacks refuse API roles.
#   5. (rolled back) Create account: requested queues a provisioning job carrying the record, the
#      worker callback links it (source provision); an existing account, a missing name and a
#      pending request are refused; a verified account links at once.
#   6. (rolled back) Configuration and helpers: name columns must exist and be text (22023);
#      is_bulk_import() reads the import header; a failed send marks the invitation failed.
#   7. (rolled back) Profile updated email: a staff write, an invite and a create account that
#      link a record notify the account once with the record's address and first name; a
#      sign-in, an accepted invitation, the provisioning callback and a write that sets the user
#      column itself notify no one.
#
# Usage:
#   ./tests/functional/v0-96-0-record-invitations-test.sh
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

CREATE TABLE public.ri_people (
  id BIGSERIAL PRIMARY KEY,
  first_name TEXT,
  last_name TEXT,
  email email_address,
  user_id UUID UNIQUE REFERENCES metadata.civic_os_users(id),
  phone_count INT NOT NULL DEFAULT 0
);
INSERT INTO metadata.entities (table_name) VALUES ('ri_people');
INSERT INTO metadata.user_profile_extensions
  (table_name, user_fk_column, link_email_column, link_first_name_column, link_last_name_column)
VALUES ('ri_people', 'user_id', 'email', 'first_name', 'last_name');
GRANT SELECT, UPDATE ON public.ri_people TO authenticated;

-- editor may update ri_people; user may not
INSERT INTO metadata.permissions (table_name, permission) VALUES ('ri_people', 'update')
ON CONFLICT (table_name, permission) DO NOTHING;
INSERT INTO metadata.permission_roles (permission_id, role_id)
SELECT p.id, r.id FROM metadata.permissions p, metadata.roles r
WHERE p.table_name = 'ri_people' AND p.permission = 'update' AND r.role_key = 'editor'
ON CONFLICT DO NOTHING;

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;
-- Signs a user in as the app does: claims, then refresh_current_user(). Leaves the claims set.
CREATE FUNCTION pg_temp.sign_in(p_sub uuid, p_email text, p_verified boolean, p_name text, p_roles text[] DEFAULT '{}')
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object(
    'sub', p_sub, 'email', p_email, 'email_verified', p_verified, 'name', p_name,
    'preferred_username', lower(replace(p_name, ' ', '.')),
    'realm_access', json_build_object('roles', to_json(p_roles))
  )::text, true);
  PERFORM public.refresh_current_user();
END $$;
CREATE FUNCTION pg_temp.as_claims(p_sub uuid, p_roles text[]) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', p_sub,
    'realm_access', json_build_object('roles', to_json(p_roles)))::text, true)::void;
$$;
-- A provisioned account: user rows, no verification stamp.
CREATE FUNCTION pg_temp.provision(p_id uuid, p_email text, p_name text) RETURNS void LANGUAGE sql AS $$
  INSERT INTO metadata.civic_os_users (id, display_name) VALUES (p_id, p_name);
  INSERT INTO metadata.civic_os_users_private (id, display_name, email) VALUES (p_id, p_name, p_email);
$$;
CREATE FUNCTION pg_temp.rid(p_email text) RETURNS text LANGUAGE sql AS $$
  SELECT id::text FROM public.ri_people WHERE email = p_email
$$;
CREATE FUNCTION pg_temp.invite(p_email text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.invite_record_person('ri_people', pg_temp.rid(p_email))
$$;
-- The token of the latest email job for a record, as the worker would read it.
CREATE FUNCTION pg_temp.token_for(p_email text) RETURNS text LANGUAGE sql AS $$
  SELECT j.args->'entity_data'->>'token'
  FROM metadata.record_invitations i JOIN metadata.river_job j ON j.id = i.job_id
  WHERE i.table_name = 'ri_people' AND i.record_id = pg_temp.rid(p_email)
$$;
-- record_linked notifications for an account
CREATE FUNCTION pg_temp.linked_mails(p_user uuid) RETURNS bigint LANGUAGE sql AS $$
  SELECT count(*) FROM metadata.notifications WHERE template_name = 'record_linked' AND user_id = p_user
$$;
CREATE FUNCTION pg_temp.inv_status(p_email text) RETURNS text LANGUAGE sql AS $$
  SELECT status FROM metadata.record_invitations WHERE table_name = 'ri_people' AND record_id = pg_temp.rid(p_email)
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text), pg_temp.as_claims(uuid, text[]),
  pg_temp.rid(text), pg_temp.invite(text) TO PUBLIC;

-- Admin inviter, signed in (invited_by references the user row)
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000ad', 'admin@ri.test', true, 'Ri Admin', ARRAY['admin']);

SQL

run_section() {  # $1 = label; SQL on stdin follows the fixture
  if { printf '%s\n' "$SETUP"; cat; } | psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null; then
    pass "$1"
  else
    fail "$1"
  fi
}

# Users (fixed ids so failures are readable)
#   ad Admin, e1 Staff editor, a8 plain user, a1 Ann, b1 Ben, c1 Cal, d1 Dee, f1 Fox, a4 Gil, a2/a3 twins, a5-a7 provisioned

# -----------------------------------------------------------------------------
echo -e "${BOLD}1. Invite (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "no account: one email job, hash stored, never the token" <<'SQL'
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Nina', 'Nobody', 'Nina@Example.test');
DO $$
DECLARE r jsonb; v_inv metadata.record_invitations; v_job metadata.river_job; v_token text;
BEGIN
  r := pg_temp.invite('Nina@Example.test');
  ASSERT r->>'status' = 'sent' AND (r->>'success')::boolean, 'sent: ' || r::text;
  ASSERT r->>'message' = 'Invitation sent.', 'message: ' || r::text;
  SELECT * INTO v_inv FROM metadata.record_invitations WHERE table_name = 'ri_people';
  ASSERT v_inv.email = 'nina@example.test', 'normalized email: ' || v_inv.email;
  ASSERT v_inv.send_count = 1 AND v_inv.invited_by = '00000000-0000-4000-8000-0000000000ad', 'count and inviter';
  ASSERT v_inv.expires_at BETWEEN now() + interval '13 days 23 hours' AND now() + interval '14 days 1 hour', 'default TTL 14 days';
  SELECT * INTO v_job FROM metadata.river_job WHERE id = v_inv.job_id;
  ASSERT v_job.kind = 'send_email' AND v_job.queue = 'notifications', 'job kind and queue';
  ASSERT v_job.args->>'template_name' = 'record_invitation', 'template';
  ASSERT v_job.args->'to'->>0 = 'Nina@Example.test', 'recipient is the record address as written: ' || (v_job.args->'to')::text;
  ASSERT v_job.args->'entity_data'->>'first_name' = 'Nina', 'first name for the email';
  ASSERT v_job.args->'entity_data'->>'email' = 'Nina@Example.test', 'invited address for the email, as written';
  ASSERT v_job.args->'entity_data'->>'inviter_name' = 'Ri A.', 'inviter name for the email (public short form)';
  v_token := v_job.args->'entity_data'->>'token';
  ASSERT v_token ~ '^[0-9a-f]{64}$', 'token shape';
  ASSERT v_inv.token_hash = sha256(convert_to(v_token, 'UTF8')), 'hash of the token';
  ASSERT position(v_token IN to_jsonb(v_inv)::text) = 0, 'token itself is not stored on the invitation';
  ASSERT (SELECT count(*) FROM metadata.river_job WHERE args->>'template_name' = 'record_invitation' AND created_at = now()) = 1, 'one job';
END $$;
-- a configured lifetime applies
UPDATE metadata.instance_config SET config_value = '3' WHERE config_key = 'record_invite_ttl_days';
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Ola', 'Other', 'ola@example.test');
DO $$
BEGIN
  PERFORM pg_temp.invite('ola@example.test');
  ASSERT (SELECT expires_at < now() + interval '3 days 1 hour' FROM metadata.record_invitations
          WHERE table_name = 'ri_people' AND record_id = pg_temp.rid('ola@example.test')), 'configured TTL';
END $$;
ROLLBACK;
SQL

run_section "verified account links at once; has a record, ambiguous, unverified" <<'SQL'
-- Ann: record first, then an account verified later (never signed in to trigger linking)
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Ann', 'A', 'ann@example.test');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000a1', 'ANN@example.test', 'Ann A');
UPDATE metadata.civic_os_users_private SET email_verified_at = now() WHERE id = '00000000-0000-4000-8000-0000000000a1';
-- Ben: verified account that already has a record, and a second record with his address
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000b1', 'ben@example.test', 'Ben B');
INSERT INTO public.ri_people (first_name, last_name, email, user_id) VALUES ('Ben', 'B', 'ben.old@example.test', '00000000-0000-4000-8000-0000000000b1');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Ben', 'B', 'ben@example.test');
UPDATE metadata.civic_os_users_private SET email_verified_at = now() WHERE id = '00000000-0000-4000-8000-0000000000b1';
-- twins: two verified accounts share one address
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Twin', 'T', 'twin@example.test');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000a2', 'twin@example.test', 'Twin One');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000a3', 'twin@example.test', 'Twin Two');
UPDATE metadata.civic_os_users_private SET email_verified_at = now()
WHERE id IN ('00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000a3');
-- Cal: unverified account
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Cal', 'C', 'cal@example.test');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000c1', 'cal@example.test', 'Cal C');
DO $$
DECLARE r jsonb;
BEGIN
  r := pg_temp.invite('ann@example.test');
  ASSERT r->>'status' = 'linked' AND (r->>'success')::boolean, 'Ann linked: ' || r::text;
  ASSERT (SELECT user_id FROM public.ri_people WHERE email = 'ann@example.test') = '00000000-0000-4000-8000-0000000000a1', 'Ann record';
  ASSERT EXISTS (SELECT 1 FROM metadata.record_links WHERE table_name = 'ri_people' AND record_id = pg_temp.rid('ann@example.test')
                 AND source = 'invite' AND actor_id = '00000000-0000-4000-8000-0000000000ad'), 'history source invite';
  ASSERT pg_temp.inv_status('ann@example.test') IS NULL, 'no invitation row for a link';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000a1') = 1, 'Ann told her profile was updated';

  r := pg_temp.invite('ben@example.test');
  ASSERT r->>'status' = 'account_has_record' AND NOT (r->>'success')::boolean, 'Ben: ' || r::text;

  r := pg_temp.invite('twin@example.test');
  ASSERT r->>'status' = 'ambiguous_account', 'twins: ' || r::text;

  r := pg_temp.invite('cal@example.test');
  ASSERT r->>'status' = 'sent', 'unverified Cal gets an email: ' || r::text;
  ASSERT (SELECT user_id FROM public.ri_people WHERE email = 'cal@example.test') IS NULL, 'Cal unlinked';

  ASSERT (SELECT count(*) FROM metadata.river_job WHERE args->>'template_name' = 'record_invitation' AND created_at = now()) = 1, 'only Cal was emailed';
END $$;
ROLLBACK;
SQL

run_section "linked and address-less records refused; resend rotates the token" <<'SQL'
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000d1', 'dee@example.test', 'Dee D');
INSERT INTO public.ri_people (first_name, last_name, email, user_id) VALUES ('Dee', 'D', 'dee.linked@example.test', '00000000-0000-4000-8000-0000000000d1');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('No', 'Mail', NULL);
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Fox', 'F', 'fox@example.test');
DO $$
DECLARE r jsonb; v_old text; v_new text; v_inv metadata.record_invitations;
BEGIN
  r := pg_temp.invite('dee.linked@example.test');
  ASSERT r->>'status' = 'already_linked', 'linked: ' || r::text;
  r := public.invite_record_person('ri_people', (SELECT id::text FROM public.ri_people WHERE first_name = 'No'));
  ASSERT r->>'status' = 'no_email', 'NULL email: ' || r::text;

  PERFORM pg_temp.invite('fox@example.test');
  v_old := pg_temp.token_for('fox@example.test');
  r := pg_temp.invite('fox@example.test');
  ASSERT r->>'status' = 'resent', 'resent: ' || r::text;
  v_new := pg_temp.token_for('fox@example.test');
  ASSERT v_old <> v_new, 'new token';
  SELECT * INTO v_inv FROM metadata.record_invitations WHERE table_name = 'ri_people' AND record_id = pg_temp.rid('fox@example.test');
  ASSERT v_inv.send_count = 2 AND v_inv.status = 'resent', 'count 2';
  ASSERT v_inv.token_hash = sha256(convert_to(v_new, 'UTF8')), 'hash follows the new token';
  ASSERT (SELECT count(*) FROM metadata.record_invitations WHERE table_name = 'ri_people') = 1, 'one invitation per record';

  PERFORM pg_temp.sign_in('00000000-0000-4000-8000-0000000000f1', 'someone.else@example.test', false, 'Fox F');
  r := public.accept_record_invitation(v_old);
  ASSERT r->>'status' = 'invalid', 'old token no longer works: ' || r::text;
  r := public.accept_record_invitation(v_new);
  ASSERT r->>'status' = 'accepted', 'new token works: ' || r::text;
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}2. Accept (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "accept links; idempotent for the invitee, already_used for others; bad tokens" <<'SQL'
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Gil', 'G', 'gil@example.test');
SELECT pg_temp.invite('gil@example.test');
DO $$
DECLARE r jsonb; v_token text := pg_temp.token_for('gil@example.test'); v_inv metadata.record_invitations;
BEGIN
  -- registers with another address: the token, not the address, proves the invitation
  PERFORM pg_temp.sign_in('00000000-0000-4000-8000-0000000000a4', 'gil.personal@example.test', false, 'Gil G');
  r := public.accept_record_invitation(v_token);
  ASSERT r->>'status' = 'accepted' AND (r->>'success')::boolean, 'accepted: ' || r::text;
  ASSERT r->>'table_name' = 'ri_people' AND r->>'record_id' = pg_temp.rid('gil@example.test'), 'names the record';
  ASSERT (SELECT user_id FROM public.ri_people WHERE email = 'gil@example.test') = '00000000-0000-4000-8000-0000000000a4', 'linked';
  SELECT * INTO v_inv FROM metadata.record_invitations WHERE table_name = 'ri_people';
  ASSERT v_inv.status = 'accepted' AND v_inv.accepted_by = '00000000-0000-4000-8000-0000000000a4' AND v_inv.accepted_at IS NOT NULL, 'marked accepted';
  ASSERT EXISTS (SELECT 1 FROM metadata.record_links WHERE source = 'invite' AND to_user_id = '00000000-0000-4000-8000-0000000000a4'), 'history';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000a4') = 0, 'accepting sends no profile updated email';

  r := public.accept_record_invitation(v_token);
  ASSERT r->>'status' = 'accepted' AND (r->>'success')::boolean, 'same user again: ' || r::text;

  PERFORM pg_temp.sign_in('00000000-0000-4000-8000-0000000000c1', 'cal@example.test', false, 'Cal C');
  r := public.accept_record_invitation(v_token);
  ASSERT r->>'status' = 'already_used' AND NOT (r->>'success')::boolean, 'other user: ' || r::text;

  r := public.accept_record_invitation(repeat('0', 64));
  ASSERT r->>'status' = 'invalid', 'unknown token';
  r := public.accept_record_invitation('not-a-token');
  ASSERT r->>'status' = 'invalid', 'malformed token';
  r := public.accept_record_invitation(upper(v_token));
  ASSERT r->>'status' = 'invalid', 'upper-case token';
  r := public.accept_record_invitation(NULL);
  ASSERT r->>'status' = 'invalid', 'NULL token';
END $$;
ROLLBACK;
SQL

run_section "expired; accepter has a record; linked to the invitee at sign-in" <<'SQL'
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Exp', 'E', 'exp@example.test');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Has', 'H', 'has@example.test');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Sig', 'S', 'sig@example.test');
SELECT pg_temp.invite('exp@example.test'), pg_temp.invite('has@example.test'), pg_temp.invite('sig@example.test');
UPDATE metadata.record_invitations SET expires_at = now() - interval '1 minute' WHERE table_name = 'ri_people' AND record_id = pg_temp.rid('exp@example.test');
DO $$
DECLARE r jsonb; v_exp text := pg_temp.token_for('exp@example.test'); v_has text := pg_temp.token_for('has@example.test');
  v_sig text := pg_temp.token_for('sig@example.test');
BEGIN
  ASSERT (SELECT status FROM public.record_invitations WHERE table_name = 'ri_people' AND record_id = pg_temp.rid('exp@example.test')) = 'expired', 'view shows expired';
  PERFORM pg_temp.sign_in('00000000-0000-4000-8000-0000000000a1', 'ann@example.test', false, 'Ann A');
  r := public.accept_record_invitation(v_exp);
  ASSERT r->>'status' = 'expired', 'expired: ' || r::text;

  -- Ann gets a record of her own, then tries to accept Has's invitation
  INSERT INTO public.ri_people (first_name, last_name, email, user_id) VALUES ('Ann', 'A', 'ann@example.test', '00000000-0000-4000-8000-0000000000a1');
  r := public.accept_record_invitation(v_has);
  ASSERT r->>'status' = 'account_has_record' AND NOT (r->>'success')::boolean, 'has a record: ' || r::text;
  ASSERT pg_temp.inv_status('has@example.test') = 'sent', 'invitation still open';

  -- Sig signs in with the verified address: linked at sign-in, which cancels the invitation; the
  -- link then still accepts for him
  PERFORM pg_temp.sign_in('00000000-0000-4000-8000-0000000000b1', 'sig@example.test', true, 'Sig S');
  ASSERT (SELECT user_id FROM public.ri_people WHERE email = 'sig@example.test') = '00000000-0000-4000-8000-0000000000b1', 'linked at sign-in';
  ASSERT pg_temp.inv_status('sig@example.test') = 'canceled', 'sign-in link canceled the invitation';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000b1') = 0, 'a sign-in link sends no profile updated email';
  r := public.accept_record_invitation(v_sig);
  ASSERT r->>'status' = 'accepted' AND (r->>'success')::boolean, 'accepted after sign-in link: ' || r::text;
  ASSERT pg_temp.inv_status('sig@example.test') = 'accepted', 'marked accepted';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}3. Cancel (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "address change, link by another path and delete cancel; other columns do not" <<'SQL'
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Chg', 'C', 'chg@example.test'),
  ('Lnk', 'L', 'lnk@example.test'), ('Del', 'D', 'del@example.test'), ('Oth', 'O', 'oth@example.test');
SELECT pg_temp.invite('chg@example.test'), pg_temp.invite('lnk@example.test'),
       pg_temp.invite('del@example.test'), pg_temp.invite('oth@example.test');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000d1', 'dee@example.test', 'Dee D');
DO $$
DECLARE r jsonb; v_chg text := pg_temp.token_for('chg@example.test'); v_lnk text := pg_temp.token_for('lnk@example.test');
  v_del text := pg_temp.token_for('del@example.test'); v_del_id text := pg_temp.rid('del@example.test');
BEGIN
  UPDATE public.ri_people SET phone_count = 3, first_name = 'Other' WHERE email = 'oth@example.test';
  UPDATE public.ri_people SET email = 'OTH@example.test' WHERE email = 'oth@example.test';
  ASSERT pg_temp.inv_status('OTH@example.test') = 'sent', 'unrelated and case-only changes keep it open';

  UPDATE public.ri_people SET email = 'chg2@example.test' WHERE email = 'chg@example.test';
  ASSERT pg_temp.inv_status('chg2@example.test') = 'canceled', 'address change cancels';

  UPDATE public.ri_people SET user_id = '00000000-0000-4000-8000-0000000000d1' WHERE email = 'lnk@example.test';
  ASSERT pg_temp.inv_status('lnk@example.test') = 'canceled', 'link cancels';

  DELETE FROM public.ri_people WHERE email = 'del@example.test';
  ASSERT (SELECT status FROM metadata.record_invitations WHERE table_name = 'ri_people' AND record_id = v_del_id) = 'canceled', 'delete cancels';

  PERFORM pg_temp.sign_in('00000000-0000-4000-8000-0000000000a4', 'gil@example.test', false, 'Gil G');
  r := public.accept_record_invitation(v_chg);
  ASSERT r->>'status' = 'canceled', 'changed: ' || r::text;
  r := public.accept_record_invitation(v_lnk);
  ASSERT r->>'status' = 'canceled', 'linked elsewhere: ' || r::text;
  r := public.accept_record_invitation(v_del);
  ASSERT r->>'status' = 'not_found', 'deleted: ' || r::text;
END $$;
-- clearing link_email_column drops the cancel trigger with the link triggers
UPDATE metadata.user_profile_extensions SET link_email_column = NULL WHERE table_name = 'ri_people';
DO $$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.ri_people'::regclass
                     AND tgname = 'zz_civic_os_record_invite_cancel'), 'cancel trigger removed';
END $$;
UPDATE metadata.user_profile_extensions SET link_email_column = 'email' WHERE table_name = 'ri_people';
DO $$
BEGIN
  ASSERT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.ri_people'::regclass
                 AND tgname = 'zz_civic_os_record_invite_cancel'), 'cancel trigger reinstalled';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}4. Access (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "staff permission, visibility and the view" <<'SQL'
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Vis', 'V', 'vis@example.test');
SELECT pg_temp.invite('vis@example.test');  -- by the admin
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000e1', 'staff@ri.test', true, 'Ri Staff', ARRAY['editor']);
SELECT pg_temp.sign_in('00000000-0000-4000-8000-0000000000a8', 'user@ri.test', true, 'Ri User', ARRAY['user']);
-- hide one record from authenticated through RLS
ALTER TABLE public.ri_people ENABLE ROW LEVEL SECURITY;
CREATE POLICY ri_people_read ON public.ri_people FOR SELECT TO authenticated USING (email IS DISTINCT FROM 'hidden@example.test');
-- staff may see but not edit one record
CREATE POLICY ri_people_edit ON public.ri_people FOR UPDATE TO authenticated USING (email IS DISTINCT FROM 'locked@example.test');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Hid', 'H', 'hidden@example.test'), ('Stf', 'S', 'stf@example.test'),
  ('Lck', 'L', 'locked@example.test');
CREATE TEMP TABLE ids AS SELECT email, id::text AS id FROM public.ri_people;
GRANT SELECT ON ids TO PUBLIC;

SET LOCAL ROLE authenticated;
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000a8', ARRAY['user']);
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.invite_record_person('ri_people', (SELECT id FROM ids WHERE email = 'stf@example.test'))$q$, '42501'), 'user without update';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.provision_record_person('ri_people', (SELECT id FROM ids WHERE email = 'stf@example.test'))$q$, '42501'), 'provision without update';
  ASSERT (SELECT count(*) FROM public.record_invitations WHERE table_name = 'ri_people') = 0, 'user sees no invitations';
END $$;

SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000e1', ARRAY['editor']);
DO $$
DECLARE r jsonb;
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.invite_record_person('ri_people', (SELECT id FROM ids WHERE email = 'hidden@example.test'))$q$, 'P0002'), 'record staff cannot see';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.invite_record_person('ri_people', '999999')$q$, 'P0002'), 'missing record';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.invite_record_person('ri_people', 'abc')$q$, 'P0002'), 'malformed id';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.invite_record_person('pg_class', '1')$q$, '22023'), 'not a linked extension';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.invite_record_person('ri_people', (SELECT id FROM ids WHERE email = 'locked@example.test'))$q$, '42501'), 'record the row policy keeps staff from editing';
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.provision_record_person('ri_people', (SELECT id FROM ids WHERE email = 'locked@example.test'))$q$, '42501'), 'provision a record staff cannot edit';
  r := public.invite_record_person('ri_people', (SELECT id FROM ids WHERE email = 'stf@example.test'));
  ASSERT r->>'status' = 'sent', 'staff invite: ' || r::text;
  ASSERT (SELECT count(*) FROM public.record_invitations WHERE table_name = 'ri_people') = 2, 'staff with update see both visible invitations';
  ASSERT (SELECT invited_by_name FROM public.record_invitations WHERE email = 'stf@example.test') = 'Ri S.', 'inviter name';
  ASSERT pg_temp.expect_sqlstate('SELECT token_hash FROM metadata.record_invitations', '42501'), 'hash not readable';
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.link_provisioned_record(1)', '42501'), 'worker callback refused';
  ASSERT pg_temp.expect_sqlstate($q$SELECT metadata.record_invitation_send_failed(1, 'x')$q$, '42501'), 'send-failed callback refused';
END $$;

SELECT set_config('request.jwt.claims', '{}', true);
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$SELECT public.accept_record_invitation(repeat('0', 64))$q$, '42501'), 'accept needs sign-in';
END $$;
RESET ROLE;
DO $$
BEGIN
  ASSERT NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public'
                     AND table_name = 'record_invitations' AND column_name = 'token_hash'), 'view has no hash';
END $$;
ROLLBACK;
SQL

run_section "worker callbacks refuse API roles under authenticator" <<'SQL'
SET LOCAL SESSION AUTHORIZATION authenticator;
SELECT set_config('request.jwt.claims', '{}', true);
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.link_provisioned_record(1)', '42501'), 'link_provisioned_record';
  ASSERT pg_temp.expect_sqlstate($q$SELECT metadata.record_invitation_send_failed(1, 'x')$q$, '42501'), 'record_invitation_send_failed';
END $$;
RESET SESSION AUTHORIZATION;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}5. Create account (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "requested, worker link, account_exists, no_name, pending, verified link" <<'SQL'
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Kim', 'K', 'Kim@Example.test');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Cal', 'C', 'cal@example.test');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000c1', 'CAL@example.test', 'Cal C');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Nol', ' ', 'nol@example.test'), (NULL, 'Nof', 'nof@example.test');
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Ver', 'V', 'ver@example.test');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000a1', 'ver@example.test', 'Ver V');
UPDATE metadata.civic_os_users_private SET email_verified_at = now() WHERE id = '00000000-0000-4000-8000-0000000000a1';
DO $$
DECLARE r jsonb; v_prov metadata.user_provisioning; v_kim text := pg_temp.rid('Kim@Example.test');
BEGIN
  r := public.provision_record_person('ri_people', v_kim);
  ASSERT r->>'status' = 'requested' AND (r->>'success')::boolean, 'requested: ' || r::text;
  SELECT * INTO v_prov FROM metadata.user_provisioning WHERE link_table = 'ri_people' AND link_record_id = v_kim;
  ASSERT v_prov.first_name = 'Kim' AND v_prov.last_name = 'K' AND v_prov.email = 'Kim@Example.test', 'names and address';
  ASSERT v_prov.initial_roles = ARRAY['user'] AND v_prov.send_welcome_email, 'user role only, welcome email';
  ASSERT v_prov.requested_by = '00000000-0000-4000-8000-0000000000ad', 'requested by';
  ASSERT EXISTS (SELECT 1 FROM metadata.river_job WHERE kind = 'provision_keycloak_user'
                 AND (args->>'provision_id')::bigint = v_prov.id), 'provisioning job';

  r := public.provision_record_person('ri_people', v_kim);
  ASSERT r->>'status' = 'provision_pending', 'pending: ' || r::text;

  -- before the account exists the callback does nothing
  ASSERT metadata.link_provisioned_record(v_prov.id) = 0, 'no account yet';
  -- the worker made the account
  PERFORM pg_temp.provision('00000000-0000-4000-8000-0000000000a5', 'Kim@Example.test', 'Kim K');
  UPDATE metadata.user_provisioning SET keycloak_user_id = '00000000-0000-4000-8000-0000000000a5', status = 'completed'
  WHERE id = v_prov.id;
  ASSERT metadata.link_provisioned_record(v_prov.id) = 1, 'linked by the callback';
  ASSERT (SELECT user_id FROM public.ri_people WHERE id::text = v_kim) = '00000000-0000-4000-8000-0000000000a5', 'Kim linked';
  ASSERT EXISTS (SELECT 1 FROM metadata.record_links WHERE table_name = 'ri_people' AND record_id = v_kim AND source = 'provision'), 'history source provision';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000a5') = 0, 'the callback sends no profile updated email';
  ASSERT metadata.link_provisioned_record(v_prov.id) = 0, 'second call is a no-op';
  ASSERT metadata.link_provisioned_record(-1) = 0, 'unknown request';

  r := public.provision_record_person('ri_people', pg_temp.rid('cal@example.test'));
  ASSERT r->>'status' = 'account_exists', 'unverified account exists: ' || r::text;
  r := public.provision_record_person('ri_people', pg_temp.rid('nol@example.test'));
  ASSERT r->>'status' = 'no_name', 'blank last name: ' || r::text;
  r := public.provision_record_person('ri_people', pg_temp.rid('nof@example.test'));
  ASSERT r->>'status' = 'no_name', 'missing first name: ' || r::text;
  r := public.provision_record_person('ri_people', pg_temp.rid('ver@example.test'));
  ASSERT r->>'status' = 'linked', 'verified account links: ' || r::text;
  ASSERT EXISTS (SELECT 1 FROM metadata.record_links WHERE table_name = 'ri_people' AND record_id = pg_temp.rid('ver@example.test') AND source = 'provision'), 'provision source';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000a1') = 1, 'Ver told the profile was updated';
  r := public.provision_record_person('ri_people', v_kim);
  ASSERT r->>'status' = 'already_linked', 'linked record: ' || r::text;
END $$;
ROLLBACK;
SQL

run_section "the callback skips a record changed while the account was made" <<'SQL'
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Moe', 'M', 'moe@example.test'), ('Taz', 'T', 'taz@example.test');
SELECT public.provision_record_person('ri_people', pg_temp.rid('moe@example.test')),
       public.provision_record_person('ri_people', pg_temp.rid('taz@example.test'));
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000a6', 'moe@example.test', 'Moe M');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000a7', 'taz@example.test', 'Taz T');
UPDATE metadata.user_provisioning p SET keycloak_user_id = u.id, status = 'completed'
FROM metadata.civic_os_users_private u WHERE lower(u.email::text) = lower(p.email::text);
UPDATE public.ri_people SET email = 'moe.new@example.test' WHERE email = 'moe@example.test';
-- Taz's account already got another record
INSERT INTO public.ri_people (first_name, last_name, email, user_id) VALUES ('Taz', 'T', 'taz.other@example.test', '00000000-0000-4000-8000-0000000000a7');
DO $$
BEGIN
  ASSERT metadata.link_provisioned_record((SELECT id FROM metadata.user_provisioning WHERE email = 'moe@example.test')) = 0, 'address changed';
  ASSERT metadata.link_provisioned_record((SELECT id FROM metadata.user_provisioning WHERE email = 'taz@example.test')) = 0, 'account has a record';
  ASSERT (SELECT count(*) FROM public.ri_people WHERE user_id IS NOT NULL) = 1, 'nothing linked';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}6. Configuration and helpers (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "name column checks, import header, failed send" <<'SQL'
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_first_name_column = 'nope' WHERE table_name = 'ri_people'$q$, '22023'), 'missing column';
  ASSERT pg_temp.expect_sqlstate($q$UPDATE metadata.user_profile_extensions SET link_last_name_column = 'phone_count' WHERE table_name = 'ri_people'$q$, '22023'), 'not text';
  ASSERT (SELECT link_first_name_column FROM public.user_profile_extensions WHERE table_name = 'ri_people') = 'first_name', 'view shows name columns';

  PERFORM set_config('request.headers', '{"x-civic-os-import": "1"}', true);
  ASSERT metadata.is_bulk_import(), 'import header';
  PERFORM set_config('request.headers', '{"x-civic-os-import": "0"}', true);
  ASSERT NOT metadata.is_bulk_import(), 'header 0';
  PERFORM set_config('request.headers', '', true);
  ASSERT NOT metadata.is_bulk_import(), 'no headers';
END $$;
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Bad', 'B', 'bad@example.test');
SELECT pg_temp.invite('bad@example.test');
DO $$
DECLARE r jsonb; v_job bigint; v_token text := pg_temp.token_for('bad@example.test');
BEGIN
  SELECT job_id INTO v_job FROM metadata.record_invitations WHERE table_name = 'ri_people';
  ASSERT metadata.record_invitation_send_failed(v_job, 'mailbox unavailable') = 1, 'marked';
  ASSERT pg_temp.inv_status('bad@example.test') = 'failed', 'failed';
  ASSERT (SELECT error FROM public.record_invitations WHERE table_name = 'ri_people') = 'mailbox unavailable', 'error shown';
  ASSERT metadata.record_invitation_send_failed(v_job, 'again') = 0, 'only open invitations';
  PERFORM pg_temp.sign_in('00000000-0000-4000-8000-0000000000a4', 'gil@example.test', false, 'Gil G');
  r := public.accept_record_invitation(v_token);
  ASSERT r->>'status' = 'invalid', 'failed token: ' || r::text;
  PERFORM set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-4000-8000-0000000000ad',
    'realm_access', json_build_object('roles', json_build_array('admin')))::text, true);
  -- a resend after a failure starts over
  r := pg_temp.invite('bad@example.test');
  ASSERT r->>'status' = 'sent', 'sent again after failure: ' || r::text;
  ASSERT (SELECT send_count FROM metadata.record_invitations WHERE table_name = 'ri_people') = 1 AND (SELECT error FROM metadata.record_invitations WHERE table_name = 'ri_people') IS NULL, 'reset';
END $$;
ROLLBACK;
SQL

# -----------------------------------------------------------------------------
echo -e "${BOLD}7. Profile updated email (rolled back)${NC}"
# -----------------------------------------------------------------------------
run_section "staff writes notify once with the record's address; direct user writes do not" <<'SQL'
-- Dee and Fox: verified accounts with no record
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000d1', 'dee@example.test', 'Dee D');
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000f1', 'fox@example.test', 'Fox F');
UPDATE metadata.civic_os_users_private SET email_verified_at = now()
WHERE id IN ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000f1');
DO $$
DECLARE v_n metadata.notifications;
BEGIN
  -- staff create a record with Dee's address, written differently
  INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Dee', 'D', 'Dee@Example.test');
  ASSERT (SELECT user_id FROM public.ri_people WHERE first_name = 'Dee') = '00000000-0000-4000-8000-0000000000d1', 'Dee linked on insert';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000d1') = 1, 'one email for Dee';
  SELECT * INTO v_n FROM metadata.notifications WHERE template_name = 'record_linked' AND user_id = '00000000-0000-4000-8000-0000000000d1';
  ASSERT v_n.entity_type = 'ri_people' AND v_n.entity_id = (SELECT id::text FROM public.ri_people WHERE first_name = 'Dee'), 'names the record';
  ASSERT v_n.entity_data->>'email' = 'Dee@Example.test', 'the record address as written: ' || v_n.entity_data::text;
  ASSERT v_n.entity_data->>'first_name' = 'Dee', 'first name';
  ASSERT v_n.channels = ARRAY['email'], 'email only';
  ASSERT EXISTS (SELECT 1 FROM metadata.river_job WHERE kind = 'send_notification'
                 AND args->>'notification_id' = v_n.id::text), 'delivery job queued';

  -- an unrelated edit of the linked record sends nothing more
  UPDATE public.ri_people SET last_name = 'Dee' WHERE first_name = 'Dee';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000d1') = 1, 'still one email for Dee';

  -- staff change an unlinked record's address to Fox's
  INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Fox', 'F', 'fox.old@example.test');
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000f1') = 0, 'no match yet';
  UPDATE public.ri_people SET email = 'fox@example.test' WHERE first_name = 'Fox';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000f1') = 1, 'address change links and notifies Fox';

  -- a write that sets the user column itself is the writer's choice, and sends nothing
  INSERT INTO public.ri_people (first_name, last_name, email, user_id)
  VALUES ('Own', 'O', 'own@example.test', '00000000-0000-4000-8000-0000000000ad');
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000ad') = 0, 'direct user write sends nothing';
END $$;
ROLLBACK;
SQL

run_section "without a first name column the email greets without a name" <<'SQL'
UPDATE metadata.user_profile_extensions SET link_first_name_column = NULL, link_last_name_column = NULL
WHERE table_name = 'ri_people';
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000d1', 'dee@example.test', 'Dee D');
UPDATE metadata.civic_os_users_private SET email_verified_at = now() WHERE id = '00000000-0000-4000-8000-0000000000d1';
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Dee', 'D', 'dee@example.test');
DO $$
BEGIN
  ASSERT (SELECT entity_data->>'first_name' FROM metadata.notifications
          WHERE template_name = 'record_linked' AND user_id = '00000000-0000-4000-8000-0000000000d1') = '', 'empty first name';
END $$;
ROLLBACK;
SQL

run_section "an instance without the template still links, and sends nothing" <<'SQL'
DELETE FROM metadata.notifications WHERE template_name = 'record_linked';
DELETE FROM metadata.notification_templates WHERE name = 'record_linked';
SELECT pg_temp.provision('00000000-0000-4000-8000-0000000000d1', 'dee@example.test', 'Dee D');
UPDATE metadata.civic_os_users_private SET email_verified_at = now() WHERE id = '00000000-0000-4000-8000-0000000000d1';
INSERT INTO public.ri_people (first_name, last_name, email) VALUES ('Dee', 'D', 'dee@example.test');
DO $$
BEGIN
  ASSERT (SELECT user_id FROM public.ri_people WHERE first_name = 'Dee') = '00000000-0000-4000-8000-0000000000d1', 'Dee linked';
  ASSERT pg_temp.linked_mails('00000000-0000-4000-8000-0000000000d1') = 0, 'no email without the template';
END $$;
ROLLBACK;
SQL

echo ""
echo -e "${BOLD}Results:${NC} ${GREEN}${PASS} passed${NC}, ${RED}${FAIL} failed${NC}"
[ "$FAIL" -eq 0 ]
