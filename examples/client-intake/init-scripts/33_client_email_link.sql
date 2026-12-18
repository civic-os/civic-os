-- ============================================================================
-- Client Intake example: link client records to accounts by verified email
-- 33: Record Linking (metadata.user_profile_extensions.link_email_column, v0.95.0+)
-- ============================================================================
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Staff create a client record for a walk-in, with the client's email address
-- and no account (auto_set_client_user_id() leaves user_id empty for staff).
-- Naming clients.email as the link column lets core attach that record to the
-- client's account by verified address:
--
--   - at sign-in, when the client signs up later with the same address;
--   - when staff save the record, if the client already has a verified account.
--
-- Core refuses a save that would leave two unlinked clients with one address,
-- or a second record for an account that already has one, with a translated
-- message on the form. Admins review, unlink and move links from User
-- Management. See docs/INTEGRATOR_GUIDE.md (Linking Records by Verified Email).
--
-- Prerequisites met by script 20: clients.user_id is nullable and UNIQUE, and
-- clients has a single-column primary key.
-- ============================================================================

BEGIN;

UPDATE metadata.user_profile_extensions
SET link_email_column = 'email'
WHERE table_name = 'clients';

-- Direct INSERT (not RPC) because init scripts run without JWT context.
INSERT INTO metadata.schema_decisions (title, decision, entity_types)
VALUES (
  'Link client records to accounts by verified email',
  'Staff record walk-in clients before the client has an account. Without a link, '
  'the profile completion guard asks a client who later signs up to create a second '
  'client record. Setting link_email_column = email on the clients profile extension '
  'makes core link the staff-created record to the account whose verified address '
  'matches, at sign-in or when staff save the record. Clients sharing one household '
  'address must leave the address off the dependants, since core refuses two unlinked '
  'records with the same address.',
  ARRAY['clients']::NAME[]
);

NOTIFY pgrst, 'reload schema';

COMMIT;
