# Schema Cache Versioning System

## Overview

The schema cache versioning system enables automatic detection and refresh of frontend schema caches when database metadata changes, **without requiring a page refresh**. This provides a seamless experience for administrators making schema configuration changes.

## Architecture

### Cache Rows

The `schema_cache_versions` view returns one row per cache. Every `version` is text, compared for equality only (since v0.101.0): never parse it as a date or order two versions.

| `cache_name` | Moves when | Scope |
|---|---|---|
| `entities` | `metadata.entities` changes (display names, sort order, descriptions, entity options) | Everyone |
| `properties` | `metadata.properties`, `metadata.validations` or `metadata.dimensions` (v0.86.0) changes | Everyone |
| `constraint_messages` | `metadata.constraint_messages` changes | Everyone |
| `introspection` | Registered RPCs, triggers, their entity effects or notification triggers change | Everyone |
| `categories` | `metadata.categories` or `metadata.category_groups` changes | Everyone |
| `translations` | Any translation is written or deleted (`metadata.translations_version`, v0.81.1) | Everyone |
| `profile_extensions` | `metadata.user_profile_extensions` or an extension table's `metadata.entities` row (v0.100.0) changes | Everyone |
| `instance_config` | `metadata.instance_config` changes (v0.79.0) | Everyone |
| `statuses` | `metadata.statuses` or `metadata.status_types` changes | Everyone |
| `menu` | The menu tree, or a placed dashboard's title, visibility or roles, changes (`metadata.menu_version`, v0.81.0) | Everyone |
| `reports` | The report registry changes (`metadata.reports_version`, v0.99.0) | Everyone |
| `roles` | The caller gains or loses a role (derived roles included, v0.101.0), or a grant of one of their roles changes (v0.101.1) | **Per caller** |

### The `roles` Row and Permission Freshness (v0.101.1)

Permissions are per caller, so their version is too. The `roles` row is the md5 of each role `get_user_roles()` returns for the caller (JWT roles, derived roles, or the impersonated set) paired with that role's `metadata.roles.updated_at`. Statement-level triggers on `metadata.permission_roles` (insert, update, delete, truncate) and on updates of `metadata.permissions` call `metadata.touch_roles_for_grants()`, which sets `updated_at` on every role whose grants the statement changed. So:

- A grant or a revoke moves the row only for holders of the role it changed. Callers without that role keep their version and refetch nothing.
- A revoke is seen: it deletes a `permission_roles` row, which leaves no `updated_at` of its own behind, but the touch on the role does.
- A bulk grant touches each role once.
- The touch changes only `updated_at`, so the Keycloak role sync (INSERT and DELETE on `metadata.roles`) queues nothing.

Before v0.101.1 the `entities` row also folded in the latest `updated_at` of `permissions`, `roles` and `permission_roles`: a grant moved it for everyone and a revoke moved it for no one, so open browsers and MCP sessions kept a revoked permission until a reload. The `entities` row now follows `metadata.entities` only.

What each client does when `roles` moves:

- **App**: `schemaVersionGuard` treats it like an `entities` change: it refreshes the entities (permission flags) and reloads roles, permissions, menu and dashboards through `RoleRefreshService`.
- **Core** (`SchemaClient.applyVersions()`): returns `rolesNeedsRefresh` and invalidates the entities and the menu nodes. A first `roles` version, or a response without one, invalidates nothing.
- **MCP server**: the shared cache reads the version with the server's own identity, and each session reads its user's `roles` row with the user's token; a session rebuilds its per-user schema only when its own row moved.

### Components

#### Database Layer

- `updated_at` columns and `set_updated_at()` triggers on the metadata tables (baseline migration, `postgres/migrations/deploy/v0-4-0-baseline.sql`), plus version tables (`translations_version`, `menu_version`, `reports_version`) for caches whose changes include deletes
- `schema_cache_versions`: a definer view (allowlisted in `tests/functional/view-security-guard-test.sh`) granted to `web_anon` and `authenticated`. Re-creating it resets its grants, so a migration that replaces it must repeat the `GRANT SELECT`. Last re-created in `v0-101-1-permission-cache-rows`.

**View Output** (as `testeditor`):
```sql
SELECT * FROM schema_cache_versions;

     cache_name      |             version
---------------------+----------------------------------
 entities            | 2026-12-19 14:02:11.481203+00
 properties          | 2026-12-19 14:02:11.481203+00
 ...
 reports             | 2026-12-19 14:02:11.481203+00
 roles               | 3f0c2b7d9a1e4c58b6d2e07f1a9c3b45
```

#### Frontend Layer

**`VersionService`** (`src/app/services/version.service.ts`)
- Fetches current versions from `schema_cache_versions` view
- Compares database versions with locally cached versions
- Returns flags indicating which caches need refresh
- Provides `init()`, `checkForUpdates()`, and `reset()` methods

**`SchemaService` Updates** (`src/app/services/schema.service.ts`)
- New `refreshEntitiesCache()` - Refreshes only entities cache
- New `refreshPropertiesCache()` - Clears and refreshes only properties cache
- Existing `refreshCache()` - Refreshes both caches (backwards compatible)

**`schemaVersionGuard`** (`src/app/guards/schema-version.guard.ts`)
- Navigation guard that runs before each route activation
- Checks for version updates via `VersionService`
- Selectively refreshes only changed caches
- Logs updates to console for debugging

**App Initialization** (`src/app/app.component.ts`)
- Initializes `VersionService` on app startup
- Establishes baseline versions for comparison

**Route Configuration** (`src/app/app.routes.ts`)
- Applies `schemaVersionGuard` to all routes
- Ensures version check happens on every navigation

## How It Works

### Initialization Flow

1. App starts → `VersionService.init()` fetches baseline versions
2. User navigates → Guard checks for version changes
3. If no changes → Allow navigation immediately
4. If changes detected → Refresh affected cache(s), then allow navigation

### Update Detection Flow

```
Admin updates metadata
  ↓
Database trigger updates `updated_at` column
  ↓
`schema_cache_versions` view reflects new max timestamp
  ↓
User navigates to new route
  ↓
Guard calls `VersionService.checkForUpdates()`
  ↓
Compares DB versions with local cached versions
  ↓
If entities changed → `SchemaService.refreshEntitiesCache()`
If properties changed → `SchemaService.refreshPropertiesCache()`
  ↓
Navigation proceeds (cache refresh happens in background)
```

## Benefits

### Performance
- **Reduced network traffic**: Only refresh changed cache (not both)
- **Efficient polling**: Only checks on navigation (not timer-based)
- **Lightweight queries**: Single view query returns one row per cache

### User Experience
- **No page refresh needed**: Changes appear on next navigation
- **Transparent operation**: Users don't see intrusive notifications
- **Instant updates**: Admins see their changes take effect immediately

### Developer Experience
- **Simple integration**: Just add guard to routes
- **Console logging**: Debug messages show when refreshes occur
- **Type-safe**: TypeScript interfaces for all version data

## Example Scenarios

### Scenario 1: Admin updates entity display name
```
1. Admin visits /entity-management
2. Changes "Issues" → "Support Tickets"
3. Navigates to /view/Issue
4. Guard detects entities cache change
5. Console: "[SchemaVersion] Entities cache updated, refreshing..."
6. List page loads with new name "Support Tickets"
```

### Scenario 2: Admin updates property visibility
```
1. Admin visits /property-management
2. Hides "created_at" column from list view
3. Navigates to /view/Issue
4. Guard detects properties cache change
5. Console: "[SchemaVersion] Properties cache updated, refreshing..."
6. List page loads without "created_at" column
```

### Scenario 3: Admin updates both
```
1. Admin updates entity AND property metadata
2. Navigates to any route
3. Guard refreshes BOTH caches
4. Console logs both refresh messages
5. Page loads with all changes applied
```

## Testing

### Database-Level Test

```sql
-- Check initial versions
SELECT * FROM schema_cache_versions;

-- Update entity metadata
UPDATE metadata.entities SET display_name = 'New Name' WHERE table_name = 'Issue';

-- Verify version changed
SELECT * FROM schema_cache_versions WHERE cache_name = 'entities';
```

### Frontend Test

1. Open browser console
2. Navigate to any page
3. Update metadata via admin pages
4. Navigate to another page
5. Check console for refresh messages:
   - `[SchemaVersion] Entities cache updated, refreshing...`
   - `[SchemaVersion] Properties cache updated, refreshing...`

### Verification

The system is working correctly if:
- ✅ Versions in database update when metadata changes
- ✅ Console logs appear on navigation after metadata changes
- ✅ UI reflects changes without page refresh
- ✅ No errors in browser console or network tab

## Maintenance

### Adding New Metadata Tables

If you add new metadata tables that affect schema cache:

1. **Add `updated_at` column:**
   ```sql
   ALTER TABLE metadata.new_table
     ADD COLUMN updated_at TIMESTAMPTZ DEFAULT NOW();
   ```

2. **Add trigger:**
   ```sql
   CREATE TRIGGER set_updated_at_trigger
     BEFORE INSERT OR UPDATE ON metadata.new_table
     FOR EACH ROW
     EXECUTE FUNCTION public.set_updated_at();
   ```

3. **Update view** (`schema_cache_versions`):
   ```sql
   -- Add to appropriate cache (entities or properties)
   GREATEST(
     ...,
     (SELECT COALESCE(MAX(updated_at), '1970-01-01'::timestamptz)
      FROM metadata.new_table)
   )
   ```
   Replacing the view resets its grants: repeat `GRANT SELECT ON public.schema_cache_versions TO web_anon, authenticated;`. A table whose rows are deleted as part of normal use needs a version table (like `metadata.menu_version`) instead, since a delete leaves no `updated_at` behind.

4. **Per-role data is not a global row.** If the new table changes what a role may do, do not fold it into `entities`: touch `metadata.roles.updated_at` for the affected roles (as `metadata.touch_roles_for_grants()` does for grants), so the per-caller `roles` row moves for their holders only.

### Debugging Tips

**Version not updating?**
- Check if trigger exists: `\d+ metadata.table_name`
- Verify row was actually updated: `SELECT * FROM metadata.table_name;`
- Check view definition: `\d+ schema_cache_versions`

**Cache not refreshing?**
- Check browser console for guard messages
- Verify guard is applied to route
- Check `VersionService.getCurrentVersions()` in console

**Performance concerns?**
- Monitor query time: `EXPLAIN ANALYZE SELECT * FROM schema_cache_versions;`
- Check for slow MAX() queries on large tables
- Consider materialized view if tables grow very large

## Future Enhancements

Possible improvements (not currently implemented):

1. **Per-table granularity**: Track versions per entity table instead of cache-wide
2. **WebSocket push**: Real-time updates instead of polling on navigation
3. **Visual indicator**: Small badge showing "Schema updated" instead of silent refresh
4. **LocalStorage persistence**: Survive page refresh without re-fetching baseline
5. **Conditional refresh**: Only refresh if user has been idle (avoid mid-edit disruption)

## Related Documentation

- See `CLAUDE.md` for overall schema metadata architecture
- See `AUTHENTICATION.md` for RBAC system that affects entities cache
- See form validation docs for how properties cache affects UI

## License

Copyright (C) 2023-2026 Civic OS, L3C. Licensed under AGPL-3.0-or-later.
