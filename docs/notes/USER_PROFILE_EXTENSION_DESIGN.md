# User Profile Extension System — Design Notes

> Added in v0.65.0, refactored in v0.65.2, record linking added in v0.95.0, derived roles added in v0.101.0

## Problem

Civic OS users are limited to built-in `civic_os_users` fields (name, email, phone) bootstrapped from Keycloak on first login (v0.74.0+: Civic OS is the sole authority after initial bootstrap). Real-world instances need richer profiles — a toolshed app needs "borrower" info, a volunteer platform needs skills/availability. These are app-level 1:1 extensions of the user entity with no framework coupling today.

## Solution

A metadata-driven system that lets integrators register any table as a "user profile extension", then surfaces those extensions in a self-service profile page with an optional completion guard.

### Architecture (v0.65.2+)

```
metadata.user_profile_extensions (config table)
    │
    ├── public.user_profile_extensions VIEW (i18n, computed FK constraint)
    │   ├── ProfileService.fetchExtensionMetadata()
    │   └── schema_cache_versions → VersionService cache invalidation
    │
    ├── PostgREST resource embedding (has_record check)
    │   ├── Profile Page (loads config + record status via single query)
    │   └── Profile Completion Guard (checks required + has_record)
    │
    └── update_own_profile() RPC
        └── Profile Page (self-service name/phone editing)
```

### Extension Table Convention

Extension tables MUST have:
1. A `UUID` FK column referencing `metadata.civic_os_users(id)`
2. A `UNIQUE` constraint on that FK column (enforcing 0-or-1 per user)

The `user_fk_column` in the config table tells the framework which column is the FK. The `user_fk_constraint` (computed by the VIEW as `{table_name}_{user_fk_column}_fkey` by default) provides the PostgREST embedding hint for disambiguation.

### Key Decisions

**Why VIEW + PostgREST embedding instead of RPCs? (v0.65.2)** — The original v0.65.0 RPCs (`get_user_profile_extensions`, `get_user_profile_extensions_admin`) mixed metadata with data queries and used SECURITY DEFINER, bypassing RLS for `has_record` checks. The v0.65.2 refactor separates concerns: metadata from a VIEW (cacheable, translatable), existence checks via PostgREST resource embedding (RLS-enforced). This follows the standard Civic OS pattern where metadata flows through VIEWs and data flows through PostgREST.

**Why computed FK constraint name?** — PostgREST resource embedding needs a constraint name to disambiguate when a table has multiple FKs to the same parent (e.g., `user_id` + `created_by` both referencing `civic_os_users`). The VIEW computes `COALESCE(user_fk_constraint, table_name || '_' || user_fk_column || '_fkey')` — convention-based default with explicit override for non-standard names.

**Why i18n via `metadata.t()` in the VIEW?** — Extension display names and descriptions are now translatable without requiring integrators to add translation entries manually. The VIEW wraps both fields with `metadata.t()` using the `entity` source type, consistent with how entity display names are translated elsewhere.

**Why `SECURITY DEFINER` for `update_own_profile()`?** — Users need to update both `metadata.civic_os_users` (public) and `metadata.civic_os_users_private` (private) tables. Rather than granting direct UPDATE on these tables (which would require complex RLS), the SECURITY DEFINER function validates identity via `current_user_id()` and only modifies the calling user's own records.

**Why signal-based caching in ProfileService?** — The profile completion guard runs on every navigation. Without caching, this would fire API calls per route change. A 60-second TTL cache in a signal balances freshness with performance. Cache is invalidated explicitly when users create/edit extension records, or when `schema_cache_versions` detects a `profile_extensions` version bump.

**Why `canActivateChild` wrapper route?** — Adding `profileCompletionGuard` to every individual route would be error-prone and noisy. A single wrapper parent route with `canActivateChild` protects all child routes. The `/profile` route sits outside the wrapper to prevent redirect loops.

**Why fail-open on guard errors?** — If the API fails (network error, PostgREST down), blocking navigation would lock users out entirely. Since security enforcement happens at the RLS layer (not the UI guard), failing open is the safe default.

### Amendment: Record Linking (v0.95.0)

Extensions gain `link_email_column`. Naming the record's email column links unlinked records to accounts with the same verified address, at sign-in and when a record is saved, and installs per-table triggers and a partial unique index. Two consequences for this system:

- **The guard waits for the sign-in refresh.** `refresh_current_user()` now links records, so a guard check that ran before it returned would ask a just-linked user to create a second record. `AuthService.userRefreshed` turns true when the refresh returns (or fails), the guard waits for it (failing open after 5 seconds), and `ProfileService` drops its cache at that moment.
- **The user column must be nullable** on a linked table, since a staff-created record has no account yet. Tables with `NOT NULL` user columns, such as the borrower example above, cannot opt in.

Admins unlink and move linked records from the profile page (`/profile/:id`) and review problems and history in User Management. See `docs/notes/RECORD_LINKING_DESIGN.md` for the design.

### Security Model

- **Config table**: `SELECT` for all (needed for profile page + guard); `INSERT/UPDATE/DELETE` admin-only via RLS
- **Self-service RPC**: No permission check — `current_user_id()` from JWT ensures users only modify their own records
- **Extension data (has_record)**: PostgREST resource embedding respects per-table RLS — each extension table's policies determine visibility
- **Admin viewing other user**: Same `getProfileExtensions(userId)` call — RLS determines what the admin can see per extension table

### Files

| Purpose | File |
|---------|------|
| Migration v0.65.0 (deploy) | `postgres/migrations/deploy/v0-65-0-user-profile-extensions.sql` |
| Migration v0.65.2 (deploy) | `postgres/migrations/deploy/v0-65-2-profile-i18n-fixes.sql` |
| Migration v0.65.2 (revert) | `postgres/migrations/revert/v0-65-2-profile-i18n-fixes.sql` |
| Migration v0.65.2 (verify) | `postgres/migrations/verify/v0-65-2-profile-i18n-fixes.sql` |
| Frontend service | `src/app/services/profile.service.ts` |
| Profile page | `src/app/pages/profile/profile.page.ts` |
| Completion guard | `src/app/guards/profile-completion.guard.ts` |
| Cache versioning | `src/app/services/version.service.ts` |
| i18n keys | `src/app/i18n/en.translations.ts` (profile.\* namespace) |

### Rollback

- **Migration revert**: Restores v0.65.0 RPCs, drops `user_fk_constraint` column and `set_updated_at` trigger, restores pass-through VIEW, removes `profile_extensions` from `schema_cache_versions`, recreates dependent payment VIEWs (CASCADE).
- **Frontend**: Remove `profileCompletionGuard` from parent route wrapper, remove `/profile` route, remove menu item, delete new files.
- **No breaking changes** to existing behavior — feature is entirely opt-in.

---

## Amendment: Derived Roles (v0.101.0)

Issue #305. A linked extension record, optionally in given statuses, gives its user a marker role on every request.

### Problem

A person's relationship to an instance (an active client, an accepted volunteer) is a fact about their record, yet landing dashboards, menu and permissions key on roles. Granting a stored role by hand needs staff to grant and revoke it as records change, and an install script that ships its own dashboard cannot know whether another script set a landing page first.

### Design

- **Rule**: `metadata.profile_extension_roles` holds one rule per role (`extension_id`, `role_id` UNIQUE, nullable `status_column` and `status_keys`, set together or not at all). `metadata.roles.is_derived` is fixed at creation. `public.add_profile_extension_role()` creates or reuses the role and upserts the rule; a config trigger checks the extension has a user column, the column is a Status FK and every key exists for its status type (`22023`).
- **Computation**: `check_jwt()` runs before every request. When `sub` is set it calls `metadata._derived_role_keys()`, one `EXISTS` per rule on the user column (unique, so indexed), joined to `metadata.statuses` when keys are set, and stores the sorted keys in the transaction-local setting `civic_os.derived_roles`. The call comes before the maintenance early return, so every request has the keys, and maintenance branches are unchanged.
- **Consumption**: `get_user_roles()` appends the keys to the token (or impersonated) roles, except under impersonation, so an impersonated set is exact. Every consumer already reads `get_user_roles()` (`is_admin`, `has_permission`, `get_current_user_permissions`, dashboards and landing), so nothing else changed. `get_real_user_roles()` is untouched, so first-login bootstrap never stores a derived role. Landing tier 2 breaks equal-priority ties: a stored role other than `user`, then a derived role, then `user`.
- **Guards**: Keycloak sync triggers skip derived roles; a `BEFORE INSERT` trigger on `user_roles` and `assign_user_role()` refuse them; `role_can_manage` writes, `get_manageable_roles()` and delegation omit them; built-in keys and existing stored roles are refused. `get_roles()` returns `is_derived` for the Permissions page badge (with `permissions.derived_*` translations).
- **Freshness** (as built in v0.101.0; v0.101.1 widened the row, see the amendment below): `schema_cache_versions` gains a per-caller `roles` row, the md5 of the derived keys stored for the request (md5 of the empty string when there are none or when impersonating). `version` became `text` because a fingerprint is not a timestamp; clients compare versions for equality only. The app's `schemaVersionGuard` and `VersionService` reload roles, permissions, entity flags, menu and dashboards through one `RoleRefreshService` when it changes (seeded by the first value, seen on the next navigation). The MCP server's `ensureFreshForUser` reads the caller's `roles` row with the per-user client and reloads the per-user schema; the first per-user load waits for the sign-in `refresh_current_user`, so a record linked at sign-in counts. The app orders its own sign-in loads after that refresh for the same reason.

### Why computed, not stored

A stored role needs a writer for every state change of the record (triggers on arbitrary instance tables, ordering against Keycloak sync jobs, repair after a failed job) and goes stale when the writer fails. Computing from the record on each request makes the record the single source of truth: the role cannot outlive the state that grants it, nothing reaches Keycloak, and `user_roles` stays the list of assignments people made. The cost is one indexed `EXISTS` per rule per request.

### Rejected alternatives

- **A role that carries access.** Letting the derived role replace row-level security would make every record holder a reader of everything the role grants. RLS on the record stays the access control; a derived role may hold permissions like any role, but its intended use is landing and presentation.
- **A stored, synced role** (triggers writing `user_roles` and Keycloak jobs): staleness, install-order dependence and a Keycloak role per marker.
- **A JWT or response header carrying the keys**: the token cannot change mid-session, and a header costs every client a new channel to read and cache. The `schema_cache_versions` row reuses the freshness path clients already poll on navigation.
- **Rules on any table or any predicate**: profile extensions only (the user link and its Status column are known), status only; wider sources are not built.
- **Pairing the fingerprint in a separate column**: unnecessary once versions became opaque text.

### Files

| Purpose | File |
|---------|------|
| Migration | `postgres/migrations/deploy/v0-101-0-derived-roles.sql` |
| Functional test | `tests/functional/v0-101-0-derived-roles-test.sh` |
| Example | `examples/client-intake/init-scripts/36_client_derived_role.sql` |
| Role refresh | `src/app/services/role-refresh.service.ts` |
| MCP freshness | `tools/mcp-server/src/schema-cache.ts` (`ensureFreshForUser`) |

## Amendment: Permission Cache Rows (v0.101.1)

### Problem

Until v0.101.1 the `entities` row of `schema_cache_versions` also took the latest `updated_at` of `metadata.permissions`, `metadata.roles` and `metadata.permission_roles`. A grant moved it for every caller, so every open browser and MCP session refetched entities after any grant; a revoke deletes a `permission_roles` row and leaves no `updated_at` behind, so it moved for no one and a revoked permission stayed in open sessions until a reload. The v0.101.0 `roles` row covered derived roles only.

### Design

- **A grant change is a change to its role.** Statement-level triggers with transition tables on `metadata.permission_roles` (insert, update, delete, truncate) and on updates of `metadata.permissions` call `metadata.touch_roles_for_grants()`, which sets `metadata.roles.updated_at` for each role the statement changed (truncate touches every role). SECURITY INVOKER: only the deployment role and its definer functions write grants. The Keycloak role sync fires on role INSERT and DELETE only, so a touch queues nothing.
- **The `roles` row covers every role.** It is the md5 of `role_key:epoch(updated_at)` over the distinct `get_user_roles()` of the caller, which already includes derived roles and honors impersonation. It moves when the caller's set of roles changes or when a grant of one of their roles changes, and only for that caller; other callers refetch nothing. Epoch seconds keep it independent of `TimeZone` and `DateStyle`.
- **`entities` follows `metadata.entities` only.** Its permission flags are per caller and now invalidate through `roles`.
- **Clients.** Core's `applyVersions()` reports `rolesNeedsRefresh` and invalidates the entities and menu nodes; the app's guard treats it like an entities change (entities plus `RoleRefreshService`); the MCP server's shared check refreshes entities on it, and each session rebuilds its per-user schema only when its own `roles` row moves.

### Rejected alternatives

- **A per-caller hash of the grants themselves** (every `permission_roles` row of the caller's roles): correct, but it scans grants on every navigation; grants grow with entities times roles, while touching a role costs one indexed update per write.
- **A hash column on `metadata.roles`**: a second derived value to keep consistent; `updated_at` already exists and is what the row reads.
- **Keeping permissions in the `entities` row**: a revoke still moves nothing, and a grant still refetches for everyone.

### Files

| Purpose | File |
|---------|------|
| Migration | `postgres/migrations/deploy/v0-101-1-permission-cache-rows.sql` |
| SQL test | `tests/functional/v0-101-1-permission-cache-rows-test.sh` |
| Full-stack test (PostgREST) | `tests/functional/v0-101-1-permission-cache-fullstack-test.sh` |
| Browser test | `tests/e2e/permission-cache.spec.ts` |
| MCP test | `tools/mcp-server/tests/integration/mcp-permission-cache-tests.mjs` |
| Cache rows reference | `docs/development/SCHEMA_CACHE_VERSIONING.md` |
