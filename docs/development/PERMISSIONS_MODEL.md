/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 */

# Civic OS Permissions Model

This document describes the three-layer access control architecture used throughout Civic OS. Every feature that involves data access — from CRUD pages to guided forms to admin tools — must follow these principles.

## The Three Layers

Civic OS uses three independent layers of access control. Each serves a distinct purpose.

### Layer 1: Database GRANTs (Table Access)

PostgreSQL `GRANT` statements control which database roles can access tables at all. Civic OS uses two database roles:

| Role | Purpose | Typical Grants |
|------|---------|---------------|
| `web_anon` | Unauthenticated users | `SELECT` on public data (entities, properties, statuses) |
| `authenticated` | Logged-in users | `SELECT, INSERT, UPDATE, DELETE` on application tables |

GRANTs are binary: either the role can access the table or it can't. They don't distinguish between individual users or their application-level roles.

**Database-level privileges.** PostgreSQL grants `CONNECT` and `TEMPORARY` on every new database to `PUBLIC`. Since v0.91.0, core revokes `TEMPORARY` from `PUBLIC` on the Civic OS database (CVE-2026-6460 hardening): no API role creates temporary objects, the owner keeps the privilege for migrations, and a login role meant to be read-only must not be able to create objects of any kind. Don't grant `TEMPORARY` back to `PUBLIC` or to an API or read-only role. See `docs/notes/CVE_2026_6460_RESPONSE.md`.

### Layer 2: RBAC (Blanket Access for Roles)

RBAC permissions are stored in `metadata.permissions` and `metadata.permission_roles`. The `has_permission(table, operation)` function checks whether the current user's JWT roles have been granted a specific permission.

**Key principle: RBAC is always blanket access.** Granting a permission to a role means everyone with that role gets that access to ALL rows, not specific rows. RBAC answers the question: "Does this role have this type of access to this table?"

| Permission | Meaning | Typical Roles |
|------------|---------|---------------|
| `read` | **Blanket SELECT.** Can see ALL rows in the table. Used in RLS as `has_permission(table, 'read')` for SELECT policies. | `user`, `editor`, `manager`, `admin` |
| `create` | **Blanket INSERT.** Can create new records. Frontend shows "Create" button. | `user`, `editor`, `manager`, `admin` |
| `update` | **Blanket UPDATE.** Can edit ANY row. Also bypasses lock triggers. | `editor`, `manager`, `admin` |
| `delete` | **Blanket DELETE.** Can delete ANY row. | `admin` |

**Turned-off entities** (v0.100.0): `has_permission()` returns false for an entity whose `metadata.entities.is_enabled` is false (and for its `:notes` and guided-form step tables) unless the caller is admin. It still checks the grant first, so this is not an admin bypass. Only Layer 2 sees the flag: an ownership policy (Layer 3) that does not call `has_permission()` keeps admitting a record's owner. See `docs/notes/ENTITY_ENABLED_DESIGN.md`.

**Users without RBAC permissions are not locked out.** Ownership RLS policies (Layer 3) give users control over records they created — they can see, edit, and delete their own records without any RBAC grants beyond what's needed for the frontend to render.

**Sidebar visibility** is controlled independently by the menu tree (`metadata.menu_nodes`, since v0.81.0; `is_hidden` hides a node and its subtree, and since v0.103.0 a node can name the roles that see it), not by `read` permission.

### Layer 3: RLS (Row-Level Security)

PostgreSQL Row Level Security policies control which specific rows each user can access. Civic OS uses two tiers of RLS policies:

**Tier 1: Ownership policies** — Give users control over records they created:
```sql
-- User can see their own records
CREATE POLICY owner_select FOR SELECT USING (created_by = current_user_id());
-- User can edit their own records
CREATE POLICY owner_update FOR UPDATE USING (created_by = current_user_id());
-- User can delete their own records
CREATE POLICY owner_delete FOR DELETE USING (created_by = current_user_id());
```

**Tier 2: RBAC policies** — Give elevated roles blanket access to all rows:
```sql
-- Users with 'read' permission can see all rows
CREATE POLICY rbac_select FOR SELECT USING (has_permission(table, 'read'));
-- Users with 'update' permission can edit all rows
CREATE POLICY rbac_update FOR UPDATE USING (has_permission(table, 'update'));
-- Users with 'delete' permission can delete all rows
CREATE POLICY rbac_delete FOR DELETE USING (has_permission(table, 'delete'));
```

PostgreSQL ORs all permissive policies of the same command type. So a user who owns a record AND has `read` permission gets SELECT access through both paths — either is sufficient.

## How the Layers Work Together

### Example: Building Use Request (Guided Form)

**GRANTs:**
```sql
GRANT ALL ON building_use_requests TO authenticated;
```

**RBAC:**
```
user role:  read, create
admin role: read, create, update, delete
```

**RLS:**
```
gf_owner_select:  created_by = current_user_id()     -- see own
gf_owner_update:  created_by = current_user_id()     -- edit own
gf_owner_delete:  created_by = current_user_id()     -- delete own
gf_insert:        true                                -- anyone can start
gf_rbac_select:   has_permission(table, 'read')      -- blanket browse
gf_rbac_update:   has_permission(table, 'update')    -- blanket edit
gf_rbac_delete:   has_permission(table, 'delete')    -- blanket delete
```

**Result for each role:**

| User Action | `user` role | `admin` role |
|-------------|-------------|--------------|
| See entity in sidebar | Yes (menu node not hidden or limited to other roles) | Yes (menu node not hidden or limited to other roles) |
| See list page data table | Yes (always renders) | Yes (always renders) |
| Which rows visible | All (RBAC SELECT via `read`) | All (RBAC SELECT via `read`) |
| Create new record | Yes (`create` + INSERT policy) | Yes |
| Edit own record | Yes (ownership UPDATE) | Yes |
| Edit others' records | No | Yes (RBAC UPDATE via `update`) |
| Delete own record | Yes (ownership DELETE) | Yes |
| Delete others' records | No | Yes (RBAC DELETE via `delete`) |
| Bypass lock triggers | No | Yes (`update` permission) |

### Example: Private Guided Form (No `read` for Users)

For guided forms where users should only see their own records, simply omit `read` from the user role:

**RBAC:**
```
user role:  create
admin role: read, create, update, delete
```

**Result:** Users can start new forms (`create`) and see/edit their own records (ownership RLS), but they cannot browse other users' records. Admins see everything via `read`.

### Example: Public Entity (No Ownership)

For entities without ownership restrictions (e.g., a public issues table):

**RBAC:**
```
user role:  read
editor role: read, create, update
admin role: read, create, update, delete
```

No RLS needed — all authenticated users see all rows (via database GRANTs). RBAC controls which operations the frontend enables.

## Common Patterns

### "Read Own Only" (Private Data, No Browse)

Users see only their own records. Managers/admins see all.

```
user:    create               → creates new, sees/edits own via ownership RLS
manager: read, create, update → sees ALL rows, edits any
admin:   read, create, update, delete → full access
```

RLS: ownership policies (Tier 1) + RBAC per-operation policies (Tier 2).

### "Read All, Edit Own" (Semi-Public Data)

All users can browse all records, but only edit their own.

```
user:    read, create          → sees all rows (via blanket read RLS), edits own
manager: read, create, update  → sees all, edits any
```

RLS: ownership UPDATE/DELETE + blanket SELECT using `read`, blanket UPDATE using `update`.

### "Fully Public" (Open Data)

All authenticated users have full read access. Editing restricted by role.

```
user:    read
editor:  read, create, update
admin:   read, create, update, delete
```

No RLS needed. Database GRANTs + RBAC frontend checks are sufficient.

## Anti-Patterns

### Don't use `is_admin()` as a RLS bypass on public tables

Admin can intentionally revoke permissions to prevent accidental modifications. Using `is_admin()` bypasses that intention. Instead, use per-operation `has_permission()` checks so that admins can fine-tune their own access.

**Exception:** `is_admin()` is acceptable on `metadata.*` tables (framework-level data that admins should always access).

### Don't assume admin inherits from `user`

`has_permission()` has no admin bypass and roles do not inherit from one another. It returns true only when one of the caller's roles holds the permission in `metadata.permission_roles`. A permission that admin holds only because it was granted to `user` is lost by admins the moment it is revoked from `user`, with no error, only empty results (for example, notes reads after tightening `user`). When you revoke a permission from `user`, grant it to `admin` explicitly if admins should keep it. The Permissions page warns before a revoke from `user` that admin does not hold directly.

**Escape-valve rule:** framework management surfaces always admit `is_admin()` (`OR is_admin()`), so a permissions mistake can never lock every admin out of the screens used to repair it. The role RPCs have always done this; since v0.80.2 User Management does too (the user provisioning, user info and notification preference RPCs, the `user_roles` manager policy and the frontend access gate), and since v0.81.2 the menu editor (`metadata.can_manage_menu()`: `is_admin()` or `metadata.menu_nodes:update`, used by the `metadata.menu_nodes` write policies, `save_menu_tree()` and the `/admin/menu` gate). Operational entities do not get the bypass, so admins can still revoke their own access there.

### Don't grant `update` to general users for ownership scenarios

If users should only edit their own records, don't grant `update` to the `user` role. The `update` permission means "can edit ANY row" — it's blanket access for managers/admins. Instead, let ownership RLS handle user self-service.

### Don't expose a table through a public VIEW without `security_invoker`

A VIEW runs with its owner's rights by default, and Civic OS views are owned by a superuser (`BYPASSRLS`), so a public VIEW over a table with RLS ignores every policy on that table, for reads and for the writes granted through the view. Create such views with `WITH (security_invoker = true)` so the caller's own privileges and RLS apply.

**`CREATE OR REPLACE VIEW` (and `DROP` + `CREATE`) resets view options.** Re-creating a view without the `WITH` clause drops `security_invoker` even when an earlier migration set it with `ALTER VIEW`. `v0-76-9-restore-view-security-invoker` restores it on `notification_preferences`, `entity_notes` and `civic_os_users` for this reason. CI runs `tests/functional/view-security-guard-test.sh`, which fails when a public view over an RLS-protected table lacks the option and is not on its documented allowlist, and `tests/functional/v0-76-9-view-rls-test.sh`, which checks read and write behavior per view as the API roles. The nightly run applies the same guard to each example database after its init scripts (`examples/<name>/view-security-allowlist.txt` adds deliberate definer views to the core allowlist), because integrators copy examples as templates.

**When `security_invoker` is not an option** (the base schema is intentionally unreachable by API roles, as with `payments.*`), the view must filter per caller in its own body with the same predicates as the base-table policies and use `security_barrier = true`; see `public.payment_transactions` / `payment_refunds`. Keep those predicates in sync with the policies.

**Exception:** a definer view is acceptable only as a deliberate gate over data the base policy already shows to everyone (e.g. `statuses`, `categories`, `static_text`). List it in the guard's allowlist with the reason. Per-caller `CASE` masking inside a definer view is not a substitute for RLS.

### Don't let a parameter decide whether a check applies

A `SECURITY DEFINER` function that skips its permission check for one value of a parameter has no check, because the caller chooses the value. `create_entity_note()` skipped the notes permission for `p_note_type = 'system'` until v0.104.1, on the assumption that only triggers send it, and any signed-in user could send it too (issue #322).

Decide from something the caller cannot choose. That function now runs `SECURITY INVOKER` and reads `current_user`: `authenticated` for a direct call, the owner inside a `SECURITY DEFINER` function, a migration or a worker. Where code that runs with the caller's rights must be let through, `pg_trigger_depth() > 0` proves that a trigger is running, which an API caller cannot create. See `docs/development/ENTITY_NOTES.md` (Who may write which note).

### Don't confuse sidebar visibility with RBAC permissions

Sidebar visibility is controlled by the menu tree in `metadata.menu_nodes` (`is_hidden`; entities without a node show at the root). RBAC permissions control data access, not navigation. The one link between them (v0.81.2): RLS on `metadata.menu_nodes` returns each caller only the nodes their sidebar shows, so an entity node whose table the caller cannot read in `schema_entities` is withheld along with its label; holders of `metadata.menu_nodes:update` or `metadata.translations:update` and admins read the whole tree. A table can be visible in the sidebar without granting any RBAC permissions (users would see only their own records via ownership RLS).

Roles on a menu node (v0.103.0, `metadata.menu_node_roles`) decide who sees a link, nothing more. Naming a role grants it nothing, and leaving a role out does not stop it from opening the page by URL or reading the table through the API. Set permissions and policies first, then use menu roles to keep the sidebar short.

## Derived Roles as a Role Source (v0.101.0)

Layer 2 reads `get_user_roles()`, which returns the token's roles and, since v0.101.0, any derived roles: marker roles core computes per request in `check_jwt()` from the caller's linked profile extension record (optionally only while its Status column holds given keys). They are never stored in `metadata.user_roles` or synced to Keycloak, cannot be assigned or delegated, and are hidden while an admin impersonates, so the impersonated set is exact. A derived role may hold permissions like any role, but treat it as a landing and menu selector: a marker anyone with a record holds should not carry broad access, and Layer 3 (RLS on the record) stays what limits rows. Because the role is not in the JWT, only code that reads `get_user_roles()` (`has_permission()`, `is_admin()`, dashboards) sees it. See `docs/INTEGRATOR_GUIDE.md` (Derived Roles) and `docs/notes/USER_PROFILE_EXTENSION_DESIGN.md` (Amendment: Derived Roles).

## Permission Changes Reach Open Sessions (v0.101.1)

A client loads the caller's permissions once and keeps them until the caller's `roles` row in `schema_cache_versions` moves. That row hashes each of the caller's roles with its `metadata.roles.updated_at`, and triggers on `metadata.permission_roles` and `metadata.permissions` touch `updated_at` for every role whose grants a write changed. So a grant or a revoke reaches the holders of that role on their next navigation (app) or tool call (MCP), and nobody else refetches. Write grants however you like (`set_role_permission()`, the Permissions page, plain SQL): the triggers see them all. A change of the caller's role set (assignment, derived role, impersonation) moves the row too. See `docs/development/SCHEMA_CACHE_VERSIONING.md` (The `roles` Row and Permission Freshness).

## Implementation Details

### `has_permission()` Function

Extracts roles from the JWT token and checks against `metadata.permission_roles`:

```sql
-- Returns TRUE if any of the user's roles has the specified permission
SELECT has_permission('building_use_requests', 'update');
```

### `current_user_id()` Function

Extracts the user's UUID from the JWT token for ownership checks:

```sql
-- Returns the UUID of the current authenticated user
SELECT current_user_id();
```

### SECURITY DEFINER vs INVOKER

- **SECURITY INVOKER** (default): Function runs with the caller's permissions. RLS applies naturally. Use for all operational functions.
- **SECURITY DEFINER**: Function runs with the owner's permissions, bypassing RLS. Use ONLY for DDL operations (creating RLS policies, triggers, altering tables).

### Guided Form Auto-RLS

`register_guided_form()` and `add_guided_form_step()` auto-create ownership + RBAC RLS policies on parent and child tables when `ownership_column` is set.

**Parent table policies** (created by `register_guided_form()`):
- **Tier 1 — Ownership**: `gf_owner_select`, `gf_owner_update`, `gf_owner_delete` use `ownership_column = current_user_id()`. `gf_insert` allows any authenticated user to start a new form.
- **Tier 2 — RBAC**: `gf_rbac_select`, `gf_rbac_update`, `gf_rbac_delete` use `has_permission(parent_table, 'read'/'update'/'delete')` for blanket role-based access.

**Child step table policies** (created by `add_guided_form_step()`):
- **Tier 1 — Ownership delegation**: `gf_child_select`, `gf_child_insert`, `gf_child_update`, `gf_child_delete` delegate ownership checks to the parent table via an `EXISTS` subquery on the parent FK.
- **Tier 2 — RBAC inheritance**: `gf_child_rbac_select`, `gf_child_rbac_insert`, `gf_child_rbac_update`, `gf_child_rbac_delete` check the **parent table's** permission entries (not the step table's). This means you only need to assign RBAC permissions on the parent entity.

**Key design principle**: Step tables do NOT have their own permission entries in `metadata.permissions`. They inherit all access control from the parent. This simplifies permission management — integrators only configure RBAC on the parent table via `grant_guided_form_permissions()` or the Permissions UI.

See `docs/notes/GUIDED_FORM_SYSTEM_DESIGN.md` for the complete policy matrix.

### Frontend Data Rendering

The list and detail pages always render data tables for authenticated users. They do **not** gate on `entity.select` (`has_permission(table, 'read')`). RLS alone determines which rows appear:

- User with `read` → sees all rows (blanket SELECT)
- User without `read` but with ownership → sees own rows only
- User without `read` and no ownership → empty table
- Unauthenticated user → "Sign in to view data" prompt

UI gating that does use permissions (sidebar admin links, admin pages) reads `AuthService.permission(table, permission)`, a tracked signal per pair that changes when the permissions load, refresh or clear. `hasPermission()` is the untracked snapshot for effects; inside a `computed()` it would never update (issue #148). See `docs/development/ANGULAR.md` (Signals for Reactive State).

## Related Documentation

- `docs/AUTHENTICATION.md` — Keycloak setup, role configuration, JWT structure
- `docs/notes/GUIDED_FORM_SYSTEM_DESIGN.md` — Guided form RLS policy details
- `docs/INTEGRATOR_GUIDE.md` — Configuring permissions for new entities
