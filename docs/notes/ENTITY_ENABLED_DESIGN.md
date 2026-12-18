# Turning an Entity Off

**Status**: built in v0.100.0 (issue #196).
**Decided with the maintainer (2026-12-18)**: design B of the issue, the flag plus the permission check. Core writes no policy or DDL on the organization's table and warns instead; definer code keeps running; an inbound `NOT NULL` foreign key warns and does not refuse; only admins and the deployment role see an off entity.

Integrator usage: `docs/INTEGRATOR_GUIDE.md` (Turning Entities Off).

## Problem

A table in `public` is an entity as soon as it exists and the caller has a grant. Before v0.100.0 the only switch was a menu node's `is_hidden`, which removed the sidebar link and nothing else. The Woven module line needs a real switch for three cases: optional entities a template ships turned off, testing a module before staff see it, and retiring a module while keeping its records. Woven installs are re-runnable and never undo an organization's change, so the switch has to be a setting the organization controls, not a schema change.

## Design

### The flag and where it is read

`metadata.entities.is_enabled BOOLEAN NOT NULL DEFAULT true`. Everything reads it through one helper:

- `metadata.entity_enabled(name)` takes a permission name, not only a table name: `<entity>:notes` follows its entity (`split_part(name, ':', 1)`), a guided-form step table follows its form's parent (`guided_form_steps` → `guided_forms.parent_table`), and a name with no `metadata.entities` row counts as enabled, so framework tables (`metadata.*`, `civic_os_users_private`) and unregistered tables are never affected. SQL, `STABLE`, `SECURITY DEFINER`, so callers need no read on `metadata.entities`.
- `metadata.has_permission(table, perm)` checks the grant first, then returns `entity_enabled(table) OR 'admin' = ANY(roles)`. It is not an admin bypass: an admin still needs the permission itself. The flag only stops taking it away from them. Because the grant check comes first, the extra lookup runs only for callers who hold the permission.
- `public.schema_entities` filters on `entity_enabled(...) OR metadata.sees_off_entities()` and returns `is_enabled` as its last column. `schema_properties`, the menu, inverse relationships, junction detection, the entity resolver and MCP all read `schema_entities`, so one filter takes the entity out of all of them.
- `public.user_profile_extensions` leaves out an off extension for non-admins and ANDs `is_required` with the flag, so the profile completion guard never sends anyone to a form they cannot open.

### Who sees an off entity

`metadata.sees_off_entities()` is true for admins (through `is_admin()`, so impersonation applies), the deployment role (`_is_deployer()`), and a session that set `civic_os.all_entities = 'on'`. There is no per-role setting: per-role visibility stays with RBAC and #128.

The GUC exists for one caller. `schema_contract_hash()` hashes `schema_entities`, and the hash must be the same for every role and across a toggle, or turning an entity off would make every typed client refuse the instance. The function is declared `SET civic_os.all_entities = 'on'`, which scopes the setting to the call. PostgREST cannot set a GUC from a request, and `has_permission()` never reads it, so it widens only the listing, never access.

Generated types follow the hash: `civic-os gen types --url` already asks for an admin token, which sees off entities.

### Writing the flag

`public.set_entity_enabled(p_table_name, p_enabled) RETURNS jsonb`, `SECURITY DEFINER`, guarded by `metadata._is_db_admin()` (admin JWT or the deployment role, like `set_domain_version()`), so install scripts call it the same way the admin page does. It upserts only `is_enabled`; `upsert_entity_metadata()` never writes it, so re-running install SQL cannot turn an entity back on.

Turning off returns warnings rather than refusing, because only the organization knows whether a gap matters:

- `required_reference`: an enabled `public` table holds a `NOT NULL` foreign key into it. Non-admins cannot pick a value, so they cannot create those records.
- `view_not_enforced`: a view; core cannot see what its base tables or triggers check.
- `no_row_security`: no RLS, so the grant admits every role over the API.
- `no_permission_policy`: RLS is on but no policy's `USING` or `WITH CHECK` mentions `has_permission`.

The one refusal is a registered dimension (`22023`, from a `BEFORE` trigger, so a direct `UPDATE` is refused too). Records in other entities reference it as a reporting axis and its default-fill triggers write it into them; with the dimension off, non-admins could neither read nor pick the value those forms carry. A dimension already has its own off switch per value (the required active column), so deactivate its values instead.

### Cache versions

A flag change moves `metadata.entities.updated_at`, which moves the `entities` row of `schema_cache_versions`. Two triggers stamp the menu version too (`menu_nodes_stamp_version()`), since the per-caller menu filter depends on `schema_entities`. `schema_cache_versions` was recreated so the `profile_extensions` version also takes the newest `updated_at` of the extension tables' entity rows.

### App, core and MCP

- Core: `SchemaEntityTable.is_enabled?`, `EntityHandle.isEnabled`, and `MenuEntry.enabled?: false` from `buildMenu`. An off entity keeps its menu node, so turning it back on restores its place.
- Sidebar: an **Off** badge next to an off entity, which only admins see.
- `/entity-management`: an **Enabled** toggle per entity, which calls the RPC and shows the outcome and its warnings under the toggle in a live region; the dimension refusal has its own message.
- List, Detail, Create and Edit show one "not available" state for an entity that is off, unknown or not readable, so a page never tells a user that an entity they cannot see exists.
- Foreign-key and many-to-many values that point at an entity missing from the caller's schema render as plain text rather than links to a page that would show "not available".
- Dashboard widgets over a missing entity show the unavailable state inside the widget instead of an error.
- MCP: `list_entities` and `describe_entity` append "(turned off)" for admins, with a note that other users cannot see it.

## Decisions and tradeoffs

**No `RESTRICTIVE` policy, no DDL.** Design B's gap is a table whose policies never call `has_permission()` (ownership-only, or no RLS). Installing a restrictive policy would close it, but it changes the organization's table, needs RLS on it, and an install would have to reason about a policy core wrote. Woven's rule is that installs never block or rewrite a modification. The RPC names the gap in its warnings and the guide shows the one-line policy change; an organization that needs owners shut out adds `AND metadata.entity_enabled('<table>')` itself.

**Definer code keeps running.** Notification triggers, payment event handlers, scheduled jobs, the recurring sweep and iCal feeds do not ask the caller's permission. Stopping them would mean a check in every framework path, and some (a payment that succeeds after the entity is turned off) must keep running. Anonymous endpoints that should stop call `metadata.entity_enabled()` themselves.

**Warn on a required reference.** Refusing would block retiring a module whose tables reference each other, and an admin can still create the records.

**Same message for off and unknown.** A distinct "turned off" message would confirm to a non-admin that the entity exists and what it is called.

**A view counts.** A registered view is an entity and can be turned off; the app and MCP stop offering it, but its base tables decide what the API returns, hence `view_not_enforced`.

## Known gaps

- **Embeds.** An FK embed into an off entity (`reservations?select=*,resource_id(*)`) returns `null` under RLS, which looks the same as a null foreign key. The app renders the column as text when the target entity is missing, but the value is gone, not hidden. Showing the stored id would need a second select of the raw column.
- **Actions.** `schema_entity_actions` still lists actions on an off entity. The app never reaches them, since every page is unavailable, but MCP `list_actions` with a known table name would show them; executing one runs the RPC, which is only blocked if it checks `has_permission()`.
- **Policies without `has_permission()`** and **views**: as above, warned, not enforced.
- **Module-level switch.** Design C (a flag on `metadata.modules` plus an ownership map) is left to the module lifecycle design that `IMPACT_REPORTING_DESIGN.md` defers. It would call `set_entity_enabled()` for each entity a module owns.

## Testing

- `tests/functional/v0-100-0-entity-enabled-test.sh`: the helpers, `has_permission()` per role, `schema_entities` and the hash per role, profile extensions, cache versions, every RPC error and warning, `upsert_entity_metadata()` and `save_menu_tree()` keeping the flag and node, and grants. Runs in `test.yml` on a bare database and nightly on community-center.
- Core, app and MCP unit tests for the handle, menu, badge, toggle, unavailable states, plain-text links, widget state and "(turned off)" suffix.
