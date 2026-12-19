# Troubleshooting Guide

## Role-Based Access Control Issues

### Problem: "Admin access required" message even though user has admin role in Keycloak

**Symptoms:**
- Keycloak JWT contains the `admin` role (visible in browser DevTools)
- Frontend `AuthService.isAdmin()` returns `true` (Permissions menu item shows)
- Backend `is_admin()` RPC returns `false` (Permissions page shows error)

**Root Cause:**
The PostgreSQL `get_user_roles()` function cannot extract roles from the JWT claims because Keycloak stores roles in a nested JSON structure that differs from the expected format.

**Solution:**

1. **Apply the updated database functions** by re-running the SQL scripts:
   ```bash
   cd example
   docker-compose down -v  # WARNING: This deletes all data
   docker-compose up -d
   ```

   Or manually apply just the updated function:
   ```sql
   -- Connect to your database and run the updated get_user_roles() function
   -- from postgres/migrations/deploy/v0-4-0-baseline.sql
   ```

2. **Use the Debug Panel** to diagnose the issue:
   - Navigate to `/permissions` page
   - Click "Show Debug Info" button
   - Compare the three pieces of information:
     - **Frontend Roles**: What Angular extracted from Keycloak JWT
     - **Backend Roles**: What PostgreSQL extracted from JWT claims
     - **Full JWT Claims**: The complete JWT payload sent to PostgreSQL

3. **Common JWT claim structures:**

   **Keycloak realm roles** (most common):
   ```json
   {
     "realm_access": {
       "roles": ["admin", "user"]
     }
   }
   ```

   **Keycloak client roles**:
   ```json
   {
     "resource_access": {
       "myclient": {
         "roles": ["admin", "user"]
       }
     }
   }
   ```

   **Custom roles claim**:
   ```json
   {
     "roles": ["admin", "user"]
   }
   ```

4. **If backend roles are empty**, check:
   - PostgREST is receiving the JWT (check `docker-compose logs postgrest`)
   - JWT is being parsed correctly (look at "Full JWT Claims" in debug panel)
   - The claim path in `get_user_roles()` matches your Keycloak configuration

5. **Update get_user_roles() if needed**:
   If your Keycloak uses a different claim structure, modify the function in `postgres/migrations/deploy/v0-4-0-baseline.sql` to match. The updated function already tries three common patterns in order:
   - `realm_access.roles`
   - `resource_access.myclient.roles`
   - `roles`

### Problem: Permissions page loads but shows no tables

**Possible Causes:**
- No tables exist in the public schema
- User doesn't have SELECT permission on `schema_entities` view
- PostgREST connection issue

**Debug Steps:**
1. Check browser console for errors
2. Check Network tab for failed API calls
3. Verify tables exist: `docker exec -it example-postgres-1 psql -U postgres -d civic_os -c "SELECT * FROM schema_entities;"`

### Problem: Cannot toggle permissions (checkboxes don't save)

**Possible Causes:**
- User is not actually admin (backend check fails)
- Permission doesn't exist in `metadata.permissions` table
- Database constraint violation

**Debug Steps:**
1. Check browser console for error responses
2. Verify admin status with debug panel
3. Check database logs: `docker-compose logs postgres`
4. Manually verify permissions exist: `SELECT * FROM metadata.permissions WHERE table_name = 'YourTable';`

## Virtual Entity (VIEW) Issues

### Problem: A view column shows a raw id instead of a link or dropdown

**Cause 1: the view is not registered.** A VIEW without a `metadata.entities` row gets no FK inference (`schema_view_relations_func()` returns no rows for it). **Fix**: register it with `upsert_entity_metadata(...)` or an `INSERT INTO metadata.entities`; clients pick it up at the next schema refresh.

**Cause 2: the column is not a direct column reference.** FKs are inferred only for a column the view outputs directly from a base table (an alias of that column is fine). An expression, `COALESCE(...)`, a cast, a UNION, or a column read through another view has no inferred FK. **Fix**: output the FK column directly and uncast (an alias is fine). If the view needs the value in another type, add the cast as an additional column. **Why**: PostgREST's automatic detection can embed a relationship through a view only for a column the view outputs directly (or through a chain of such views, which this function does not follow yet), so a `metadata.properties` `join_table`/`join_column` override cannot turn a casted, computed or UNION column into a link, without a PostgREST computed relationship, which Civic OS does not support yet. **Symptom under v0.41.0**: the name match inferred an FK for a same-named cast column and the list or detail request that embedded it failed with `PGRST200` (HTTP 400).

**Debug**: `SELECT * FROM schema_view_relations_func() WHERE view_name = 'my_view';` shows what was inferred. A `WARNING ... cannot read the rewrite rule of view` in the database log means that view fell back to the older name matching; report the view definition. See `docs/INTEGRATOR_GUIDE.md` (Virtual Entities, FK Handling).

## Database Connection Issues

### Problem: "Failed to load roles" or "Failed to load permissions"

**Possible Causes:**
- PostgREST not running or misconfigured
- Database connection failed
- JWT authentication failed

**Debug Steps:**
1. Check PostgREST is running: `docker-compose ps`
2. Check PostgREST logs: `docker-compose logs postgrest`
3. Test PostgREST directly: `curl http://localhost:3000/`
4. Verify JWT token in Network tab (should be in Authorization header)

## User Provisioning Issues (v0.31.0+)

### Problem: User provisioning stuck on "processing" or "pending"

**Possible Causes:**
- Consolidated worker not running or not connected to Keycloak
- Keycloak service account misconfigured (missing `manage-users` role)
- Worker environment variables not set

**Debug Steps:**
1. Check worker is running: `docker-compose ps consolidated-worker`
2. Check worker logs: `docker-compose logs consolidated-worker | grep -i "provision\|keycloak"`
3. Check job queue: `SELECT kind, state, errors FROM metadata.river_job WHERE kind = 'provision_keycloak_user' ORDER BY id DESC LIMIT 5;`
4. Verify service account credentials: `docker-compose exec consolidated-worker env | grep KEYCLOAK`

### Problem: User provisioning fails with "role not found" error

**Cause:** The `initial_roles` array contains a `role_key` that doesn't exist in `metadata.roles`.

**Fix:** Verify role keys match exactly: `SELECT role_key, display_name FROM metadata.roles ORDER BY 1;`

### Problem: Role changes not syncing to Keycloak

**Possible Causes:**
- `sync_keycloak_role` jobs failing in the worker
- Service account lacks `manage-realm` permission in Keycloak
- Keycloak 26.8+ and the service account client lacks the `kc-admin-api` client scope (jobs fail with `fetch roles returned 401` or `create role returned 401`)

**Debug Steps:**
1. Check role sync jobs: `SELECT kind, args, state, errors FROM metadata.river_job WHERE kind = 'sync_keycloak_role' ORDER BY id DESC LIMIT 5;`
2. Verify service account roles in Keycloak admin console: Clients → civic-os-service-account → Service account roles → should have `manage-users`, `view-users`, `view-realm`, `manage-realm`
3. On Keycloak 26.8+, verify Clients → civic-os-service-account → Client scopes lists `kc-admin-api` as Default; see [AUTHENTICATION.md](AUTHENTICATION.md) (Step 8)

### Problem: "Your role cannot assign the X role" error

**Cause:** Role delegation rules prevent the current user from assigning the requested role. Only admins can assign any role; other roles are limited by the `metadata.role_can_manage` delegation matrix.

**Fix:** An admin must configure delegation on the Permissions page → Role Delegation tab to allow the user's role to manage the target role.

## Keycloak Configuration Issues

### Problem: Roles not appearing in JWT

See [AUTHENTICATION.md](./AUTHENTICATION.md#step-3-create-roles) for step-by-step instructions on:
- Creating realm roles
- Assigning roles to users
- Configuring client scopes and mappers
- Verifying JWT token contents
