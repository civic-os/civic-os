# Record Linking: Attach a Person's Record to Their Account (Design)

**Status:** #227 (link by verified email) built in v0.95.0. #225 (invite or create an account from a record) designed here, built in v0.96.0.

**Issues:** civic-os/civic-os#227, civic-os/civic-os#225

## Problem

Instances record a person before that person has an account: a walk-in client, a volunteer, a new hire. Staff fill in a profile extension record (`clients`, `volunteers`) with the person's name and address, and leave its user column empty. When the person later signs up, nothing connects the account to the record. The profile completion guard then asks them to fill in a second record, and staff end up with duplicates.

There are two ways to close the gap, and they share one write path:

1. **Match by verified email (#227).** When a record's address equals a user's verified address, link them. This works with no staff action and no message sent, and it is as strong as the identity provider's email verification.
2. **Bring the person in from the record (#225).** A role that may edit the record invites the person (an email with a one-time link) or creates their account. The link is made through the token or the new account's id, not by matching.

Both paths write through `metadata._set_record_user()`, which records every link in one history.

## Terms

- **Extension table:** a table registered in `metadata.user_profile_extensions`, with a nullable user column (a FK to `civic_os_users`) that holds at most one record per user.
- **Link:** setting that user column on a record that had none.
- **Verified address:** `civic_os_users_private.email` with `email_verified_at` set. Core sets that stamp only from a token whose `email_verified` claim is true.

## Part 1: Link by verified email (#227, v0.95.0)

### Configuration

Linking is configured on the extension itself (decision D1): `metadata.user_profile_extensions.link_email_column NAME`. Naming the column turns linking on for that table, and clearing it turns linking off. There is no global switch and no second matching field (D3). A table whose records are too sensitive to link on an address alone leaves the column empty and uses #225's invitations, where the person proves they hold the inbox.

A `BEFORE INSERT OR UPDATE` trigger on the config row checks the setting and raises `22023` when:

- the column is missing or is not an `email_address` (or a domain over it). An earlier draft accepted any text-like column; requiring the domain means its check has refused malformed, blank and space-padded addresses before linking reads one, so the addresses linking matches and invitations mail are well formed. An integrator with a text column changes its type, which surfaces the rows that would not pass. Like the other checks, this one runs when the setting is written, not when the column is altered later;
- the user column is `NOT NULL` (an unlinked record could not exist);
- the user column has no single-column `UNIQUE` constraint or index (one record per user is the rule linking relies on);
- the primary key is not a single column (the history stores the record id as text);
- the table already holds two unlinked records with the same normalized address (the error gives the count, so the integrator can clean up first).

An `AFTER` trigger on the config row installs, per table:

- `zz_civic_os_record_link_check`, a `BEFORE INSERT OR UPDATE OF <email>, <user col>` row trigger running `metadata.record_link_check()`, which raises the named errors below;
- `zz_civic_os_record_link`, an `AFTER INSERT OR UPDATE OF <email>, <user col>` row trigger running `metadata.record_link_trigger()`, which links and records history;
- `<table>_record_link_email`, a partial unique index on `lower(trim(<email>)) WHERE <user col> IS NULL`, which serves matching and backs the duplicate rule. A table name over 42 characters becomes its first 33 characters, an underscore and 8 hex characters of its MD5 (`metadata._record_link_index_name()`), so the name fits in 63 bytes and long names sharing a prefix do not collide.

The `zz_` prefix makes both triggers fire after the table's own triggers of the same timing (PostgreSQL fires them by name), so the check sees the user column an instance trigger such as client-intake's `auto_set_client_user_id()` already set. Clearing the column, or deleting the config row, drops all three. Only an admin JWT or the deployment role (`metadata._is_db_admin()`) may set the column. The RLS on `user_profile_extensions` already limits writes to admins, and the trigger also checks for the deployment role, which has no JWT.

This follows `register_dimension()`, which installs guards on instance tables from a registry row. The difference is that the config row is the switch, so a script that registers an extension can opt in with one `UPDATE`.

### Verified status

`civic_os_users_private.email` was written once, on first sign-in, and nothing tracked whether it was verified. v0.95.0 adds `email_verified_at timestamptz` and makes `refresh_current_user()` maintain it on every call (D2):

| Token `email_verified` | Token address vs stored | Effect |
|---|---|---|
| true | different | store the token address, stamp `email_verified_at` |
| true | same | stamp `email_verified_at` |
| false or missing | different | clear `email_verified_at` (the stored address is not touched) |
| false or missing | same | nothing |

A `BEFORE UPDATE OF email` trigger on `civic_os_users_private` clears the stamp whenever the address changes and the same write does not set it. So the provisioning worker or an admin edit can't carry an old verification over to a new address.

Accounts created through User Management are verified in Keycloak (`emailVerified: true`), but they carry no stamp in the database until their owner signs in. Direction 2 therefore never links a record to an account nobody has used yet. A mistyped address at provisioning time can't hand a record to an inbox that never confirmed anything.

The stamp is only as good as the realm. A realm with `verifyEmail` off and no social login marks nothing as verified, so nothing links. Social providers vouch for their own addresses, and Keycloak's `Trust Email` setting on a provider decides whether that reaches the token. The Integrator Guide lists both prerequisites.

### Two directions, one matcher

Addresses compare as `lower(trim(address))`. A NULL or empty address never matches. Only users with `email_verified_at` match. A record that already names a user is never moved by matching. A (record, user) pair that an admin unlinked is skipped from then on (`metadata.record_link_blocks`).

**Direction 1, at sign-in:** `metadata.link_records_for_user(p_user_id)` runs at the end of `refresh_current_user()` for a user with a verified address. For each extension table with a link column, it links the one unlinked record with that address. It skips the table when:

- the user already has a record in it (they made their own while unverified); this adds a problem row;
- an unlink blocked the pair.

The call runs in a subtransaction and turns any error into a `WARNING`. Sign-in never fails because of linking. #225's token acceptance calls the same function.

**Direction 2, at record write:** the per-table trigger runs after an insert, or after an update that changes the address. For an unlinked record it looks up verified users with that address:

- one user, with no record in the table: link;
- one user who already has a record: refused (see below);
- two or more verified users with the address: no link, and a problem row (Keycloak allows duplicate emails only when the realm says so, so this is rare);
- none: nothing; direction 1 links later.

### Instant feedback through check errors (D4)

The person saving a record learns about a conflict at once, as a translated error on the form, not as an email to an admin later. The trigger raises named check errors (`23514`, `CONSTRAINT = <name>`) with `constraint_messages` rows (`table_name = '*'`), translated through `metadata.t()`. The form's existing error path shows them.

- `record_link_duplicate_email`: another unlinked record in this table has the same address. *Message:* "Another record that is not linked to an account already uses this email address." The `BEFORE` trigger takes a transaction advisory lock on (table, normalized address) before it looks, so two concurrent saves of the same address are serialized and the second gets this message. A unique violation from the backstop index would only show core's generic unique message, because `humanizeError()` looks up configured messages for check and exclusion errors only.
- `record_link_account_has_record`: the address belongs to a verified account that already has a record in this table. *Message:* "An account with this email address already has a record here." The message names no account or record. Staff are told only that one exists, which they could learn by trying to invite the address anyway.

Both checks run in the `BEFORE` trigger, so the row is never written. Refusing is better than quietly not linking. The second record would otherwise sit unlinked forever: direction 1 skips a table where the user already has a record, so it would never be linked.

### The write path

`metadata._set_record_user(p_table, p_record_id, p_user_id, p_source, p_only_unlinked)` is the only function that writes a link:

```
UPDATE <table> SET <user col> = $user WHERE <pk> = $id AND <user col> IS NULL
```

It runs as an ordinary `UPDATE`, so the instance's own triggers on the table still fire (audit, status changes, notifications). It sets the GUC `civic_os.link_source` for the statement, so the link trigger records the source it was given instead of `manual`. It returns whether a row changed. Unlink and move write through the same function with `p_only_unlinked = false`, so it may clear or replace the user column, and it records `admin_unlink` or `admin_move`.

The link trigger also records changes it didn't cause. When staff set or clear the user column by hand on the Edit page, the history shows source `manual` with the editor as actor. Every way the column changes leaves one history row.

### History, problems and blocks

| Table | Purpose |
|---|---|
| `metadata.record_links` | one row per change of a linked user column: table, record id (text), from user, to user, source (`sign_in`, `record_write`, `admin_unlink`, `admin_move`, `manual`; #225 adds `invite` and `provision`), actor, time |
| `metadata.record_link_problems` | cases matching could not settle: kind (`account_has_record`, `ambiguous_account`), table, normalized address, record id, user id; one open row per (table, address, kind); `dismissed_at`/`dismissed_by`, `resolved_at` |
| `metadata.record_link_blocks` | (table, record id, user id) pairs an admin unlinked; matching skips them |

Each table has RLS that admits only `is_admin()` reads, and none is writable over the API. The `public.record_link_history` and `public.record_link_problems` views are `security_invoker`, so a non-admin reads no rows. History rows carry account ids and record ids, never the address. Problem rows carry the address, which admins see in User Management anyway.

A problem resolves itself when the record links later, for example after an admin moves it. An admin dismisses the rest after dealing with them by hand (`dismiss_record_link_problem()`), which follows v0.93.0's payment handler errors.

### Admin RPCs

All are `SECURITY DEFINER` with a fixed `search_path`, admin only (`42501` otherwise), and `REVOKE EXECUTE … FROM PUBLIC`:

- `unlink_profile_record(p_table, p_record_id)`: clears the user column, records `admin_unlink` and blocks the pair. An unlink reverses the link but not what the person already saw.
- `move_profile_record(p_table, p_record_id, p_user_id)`: links the record to another user. That user must not already have a record in the table. It records `admin_move` and drops any block for the new pair.
- `dismiss_record_link_problem(p_id)`.

### Frontend

- `AuthService` exposes when the sign-in refresh has returned. `profileCompletionGuard` waits for it (failing open after 5 seconds) before it asks for missing extensions, so a user whose record was just linked is not asked to create another.
- The profile page (`/profile/:id`, reached from User Management) shows Unlink and Move on each linked extension when an admin views another user. Move opens the user search modal. Both ask for confirmation.
- User Management gains a Record links section: open problems (dismiss, open the record) and recent history.

### What staff see

A staff user who saves a client sees the user column fill in when the record links (the account's public display name, which every signed-in user may read). They see the two refusals above. They see no history, no problems and no addresses of accounts.

### Risks and limits

- **Wrong-person links.** The rule trusts the identity provider's verification. A shared or recycled inbox would link a stranger, who would then read the record through any `user_col = current_user_id()` policy. Mitigations: sensitive tables leave linking off and use invitations; admins can unlink and the history shows who saw what when.
- **Address typos by staff.** A typo matches nobody, or matches the wrong verified person. The second is the same risk as above, limited to people with accounts on the instance.
- **One address per household.** Families sharing one address are refused as duplicates at write time. Staff leave the address off the dependants, or the instance leaves linking off.
- **Uniqueness is partial on purpose.** Core refuses duplicates among unlinked records only (plus a record whose address belongs to a verified account that already has one). A linked record's address is contact data; the user column's `UNIQUE` keeps one record per account. So an unlinked record may reuse the address of a record linked to an account with another address (an invitation accepted from a different account), and may later link to the account that owns that address. Instances that want one address per person add a full unique index on `lower(btrim(email))` themselves; core does not, because its violation can only show the generic unique message and it would refuse records staff legitimately keep after such an invitation.

## Part 2: Invite or create from a record (#225, v0.96.0)

A role that may edit a record can bring the person on it into the system, without holding user management permissions.

### Entry points

Two public functions, each `SECURITY INVOKER` over a definer in `metadata`, so the caller's RLS decides which records they reach (the pattern of `split_series_from_date()`):

- `invite_record_person(p_table NAME, p_record_id TEXT) RETURNS jsonb`
- `provision_record_person(p_table NAME, p_record_id TEXT) RETURNS jsonb`

The invoker half reads the record as the caller (so a record they can't see is "not found"). It requires `has_permission(p_table, 'update')` or `is_admin()`, then hands the table, id, address and name to the definer half. Permission comes from the record's own entity, not from `civic_os_users_private`. An integrator calls them from an entity action RPC, or from a trigger.

The table must be an extension with `link_email_column` set. Its address and display name are read from the record (first and last name columns are optional config on the extension: `link_first_name_column`, `link_last_name_column`).

### Outcomes by the address's state

| Address | Invite | Create |
|---|---|---|
| a verified user with no record here | links now (source `invite`), sends nothing | links now, creates nothing |
| a verified user who has a record here | refused, `record_link_account_has_record` | same |
| an account that is not verified | sends the invitation (accepting proves the inbox) | refused: an account exists; invite instead |
| no account | sends the invitation | queues a provisioning request that links on completion |
| the record is already linked | refused (`22023`) | same |

### Invitation tokens

`metadata.record_invitations` holds one live invitation per record: table, record id, address, status, `token_hash` (SHA-256 of a 32-byte random token; the token itself is only in the email), `expires_at` (14 days, from config key `record_invite_ttl_days`), `send_count`, `last_sent_at`, `invited_by`, `accepted_by`, error, times.

The email (template `record_invitation`, through the notification system) links to `{SITE_URL}/invite/<token>`. The page there signs the person in, or sends them to register, and then calls `accept_record_invitation(p_token)`. That function links the record to `current_user_id()` through `_set_record_user(…, 'invite', true)` if the record is still unlinked and the user has no record in the table. It does not compare addresses: holding the token proves the inbox, so a person who signs up with a different address still gets their record.

The token is single use. Inviting again resends to the same row with a fresh token (status `resent`) and invalidates the old one. Statuses: `sent`, `resent`, `accepted`, `expired` (set when read after `expires_at`), `failed` (delivery failed), `canceled` (the record was linked another way or deleted).

### Create path

`provision_record_person()` inserts a `metadata.user_provisioning` row with roles `{user}` (no added roles) and `link_table`/`link_record_id` set, and queues the existing `provision_keycloak_user` job. After the worker writes the user rows, it calls `metadata.link_provisioned_record(provision_id)`. That links the record by id (source `provision`), with the same one-per-user check. Keycloak already marks provisioned accounts verified, and the database stamps `email_verified_at` at their first sign-in (Part 1).

The caller needs neither `civic_os_users_private:create` nor role delegation rights. They can create only a plain `user` account, and only for a record they may edit.

### Registration turned off

An invitation needs self-registration in the realm. When an instance has it off, its actions call the create path instead, which sends Keycloak's set-password email through the existing welcome flow. Core does not detect the realm setting. The integrator picks the path per action, and the Integrator Guide says which to choose.

### Who sees invitation state

`public.record_invitations` (security invoker, RLS) returns rows to admins, to the inviter, and to anyone with `update` on the invitation's table who can read the record. It exposes status, times, the inviter and the send count, never the token hash. Instances show it with a related list or a status column on their own view.

### Bulk imports

Core never invites by itself. An instance trigger that invites on insert should skip bulk imports, which it can detect with `metadata.is_bulk_import()`. That function reads the `X-Civic-OS-Import` request header, which the List page import sends from v0.96.0 on. An integrator who wants imported rows invited calls the function from a separate, explicit action.

### SMS

Email only in v0.96.0. An SMS channel would reuse the notification system's SMS path when the record has a phone column and the instance has SMS configured. It is left for later because a link in an SMS to an unverified number proves less than an email to a verified inbox.

## Decisions

- **D1:** link configuration lives on `user_profile_extensions`. Naming the email column is the only switch.
- **D2:** `email_verified_at` is stamped at sign-in from the token, and the address is synced from a verified token.
- **D3:** no stricter mode (staff confirmation, a second field). A sensitive table leaves linking off and uses invitations.
- **D4:** conflicts are refused at record write as named check errors, shown to the person saving. Only the cases that arise at sign-in reach the admin problem list.
- **One design, two PRs:** #227 ships first. #225 builds on its write path and history.

## Alternatives considered

- **Link on any address match, verified or not.** Rejected. Anyone could register with a client's address and read the client's record.
- **Staff confirmation queue for every match.** Rejected for now (D3). It turns a zero-touch path into a chore, and invitations already cover the cautious case.
- **Email an admin about conflicts.** Rejected (D4). The person who typed the address is the one who can fix it, and they're on the form now.
- **Match in the frontend after sign-in.** Rejected. Unlinked records are invisible to their owner under RLS, and other clients (MCP) would not link.
- **A separate registry table for linking.** Rejected (D1). The extension row already names the table and user column, and one more column keeps setup to one `UPDATE`.

## Amendment: Part 2 as built in v0.96.0

Part 2 above is the design. The build departs from it as follows.

- **The caller must be able to edit the record.** After the guard, the invoker half locks the record as the caller (`metadata._record_invite_lock()`, `SELECT … FOR UPDATE`). That needs the caller's `UPDATE` privilege and passes the row through the table's `UPDATE` policies, so a role with `update` permission whose row policy keeps it from editing this record gets `42501`. The column privilege on the user column is not checked: core writes that column, never the caller. Locking the record first also orders the locks as record writes and their cancel trigger take them.
- **Accept locks the record before the invitation.** It finds the invitation without a lock, locks the record, then locks the invitation and checks its status again, so it cannot deadlock against a record write whose cancel trigger updates the same invitation.
- **Create does not link an unverified account.** When the provisioning job finds an account with the address already in Keycloak and its email is not verified, the worker leaves the record unlinked (someone may have registered the address without owning it); it links at sign-in once the address is verified. An account the job creates is verified, and links at once.
- **Refusals return, not raise.** Only a missing permission (`42501`), a record the caller can't see (`P0002`) and a table without `link_email_column` (`22023`) raise. Every other outcome, an already linked record included, returns `{success, status, message}` with a message translated through `metadata.t()` (source type `ui`, keys `record_invitations.result.<status>`), so an entity action shows it as is. The statuses are `sent`, `resent`, `linked`, `requested`, `already_linked`, `no_email`, `no_name`, `account_exists`, `account_has_record`, `ambiguous_account` (two accounts share the address, which Part 2's table did not cover) and `provision_pending` (a create already in flight for the record).
- **`expired` is derived, not stored.** The table's status CHECK allows `sent`, `resent`, `accepted`, `failed` and `canceled`. `public.record_invitations` reports `expired` for a `sent` or `resent` row past `expires_at`, and accept refuses it, so no job has to sweep statuses.
- **Accepting is idempotent for the invitee.** Opening the link again returns success to the user who accepted it and `already_used` to anyone else. Accept also succeeds when the record is already linked to the invitee (linked another way in between), and `token_hash` stays on the row so a second open still finds it.
- **`link_provisioned_record(p_provision_id)`** takes only the provisioning id: the table and record id are on the `metadata.user_provisioning` row, which the worker already holds.
- **Two triggers on `user_profile_extensions`.** `user_profile_extensions_name_check` validates the name columns; `user_profile_extensions_invite_install` installs the cancel trigger on the table (an address change, a link or a delete cancels a live invitation).
- **`metadata.is_bulk_import()`** lives in `metadata`, not `public`, so PostgREST does not list it as an RPC.
- **`inviter_name`** in the email is the inviter's `civic_os_users.display_name`, the public short form (`Ri A.`), never their full name or address.
- **The invited address in the email.** The email names the record's address (`email`, as written) and recommends signing in with an account that uses it, because people often hold accounts under several addresses; accept still links whoever opens the link, so another account the person already uses works too. Requiring the match was rejected: it would lock out a person whose existing account uses another address until staff changed the record.
- **One Continue, not Sign in and Create an account.** The signed-out invite page has a single Continue to Keycloak's sign-in page (`loginWithRedirect`), which lists the instance's social providers first, then password sign-in and a link to register. Most people accept with a Google or Microsoft account, which is a sign-in even when it creates the account, so a separate Create an account button (Keycloak's registration form) steered them away from the path they would use.
- **Send failures.** The email worker marks an invitation `failed` (with the error) through `metadata.record_invitation_send_failed()` when the template is missing, rendering fails, SMTP refuses permanently, or the last retry of a transient error fails.
- **The invite route** sits outside `profileCompletionGuard`, so a new user who must complete their profile accepts first and then completes the linked record instead of a blank one. Analytics leaves out `/invite/` page views, which carry the token, and events sent from the page (the sign-in event) report `/invite/:token` instead of the address.
- **A profile updated email for links staff make.** The table above says an invite or create that links at once sends nothing. As built, every link staff make sends the account one email, template `record_linked` ("Your <app> profile has been updated"), naming the record's address and linking to `/profile`: a record write that links (an insert or an address change matching a verified account) and an invite or create that returns `linked`. `metadata._record_link_notify()` sends it from `_record_invite_link_now()` and from `record_link_trigger()`'s write-time link. Links the person makes (sign-in, accept) send nothing, since they caused them and see the result; so does the provisioning callback, which follows Keycloak's set-password email, and a write that sets the user column itself, which is the writer's choice. Without the email, a person whose account a staff member linked learned of it only by chance. There is no opt-out switch: an instance edits the wording, and a missing template sends nothing rather than failing the write (`create_notification()` raises on a missing template).
- **The token in the job.** The send job's arguments hold the plaintext token until River prunes the finished job. `metadata.river_job` is not exposed through the API, but database roles granted it can read live tokens; Part 2's "the token itself is only in the email" holds for the invitation table only.
