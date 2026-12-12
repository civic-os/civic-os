# CVE-2026-6460 Response: Revoke TEMPORARY from PUBLIC

> **Status**: Implemented in v0.91.0: the images move to PostgreSQL 17.12 (the fix) and `v0-91-0-revoke-public-temp` revokes `TEMPORARY` from `PUBLIC` (the hardening).
> **Author**: Daniel Kurin
> **Date**: 2026-11-14, amended 2026-12-12 (image upgrade)
> **Severity**: CVSS 3.1 8.8 (AV:N/AC:L/PR:L/UI:N/S:U/C:H/I:H/A:H), CWE-843

## Summary

CVE-2026-6460 is a type confusion in PostgreSQL that lets a role that can create objects run arbitrary code as the operating system user that runs the server. Creating temporary objects is enough. It is fixed in PostgreSQL 18.7, 17.12, 16.16, 15.20 and 14.25 (released 2026-11-12). The advisory names no workaround.

PostgreSQL grants `TEMPORARY` on every new database to `PUBLIC`, so every role that can log in meets the prerequisite, including roles meant to be read-only.

## Exposure in Civic OS

| Path | Exposed? | Why |
|------|----------|-----|
| Anonymous and signed-in users through PostgREST | No | PostgREST runs fixed, parameterized queries. No endpoint lets a client run DDL or `CREATE TEMP TABLE`, and core RPCs never create temporary tables. |
| `authenticator` (PostgREST's login role) | Yes, if its password leaks | It logs in directly and holds `TEMPORARY` through `PUBLIC`. |
| `civic_os_mcp_readonly` and other read-only login roles | Yes | The documented recipes grant only `SELECT`, but the role still holds `TEMPORARY` through `PUBLIC`. Anyone with the connection string, including an LLM agent driven by untrusted input, can create temporary tables. |
| Other databases in the cluster (`postgres`, and `template_postgis` where it exists) | Yes | Every login role can connect to them and holds `TEMPORARY` there by default. A revoke in the Civic OS database alone does not close these. |
| `CREATE` on schema `public` | No | PostgreSQL 15+ no longer grants it to `PUBLIC`, and Civic OS runs 17. |

Before v0.91.0 the local stack, CI and `docker-compose.prod.yml` ran `postgis/postgis:17-3.5`, which is frozen at PostgreSQL 17.5 and is affected.

## The Fix: Upgrade PostgreSQL

Run PostgreSQL 17.12 or later. The `postgis/postgis` 17-3.5 tags stopped being rebuilt before 17.12 shipped and will not get the fix, so v0.91.0 moves every image to PostGIS 3.7:

| Tag | PostgreSQL | PostGIS | OS | Used by |
|-----|------------|---------|----|---------|
| `17-3.5` (before v0.91.0) | 17.5 | 3.5.2 | Debian 11, glibc 2.31 | `docker/dev-postgres`, CI |
| `17-3.5-alpine` (before v0.91.0) | 17.11 | 3.5.7 | Alpine, musl | `docker-compose.prod.yml` |
| `17-3.7` | 17.12 | 3.7.0 | Debian 13, glibc 2.41 | `docker/dev-postgres`, CI |
| `17-3.7-alpine` | 17.12 | 3.7.0 | Alpine, musl | `docker-compose.prod.yml` |

All four are published for amd64 only. Check the running version with `SELECT version();`.

A new database needs nothing more. An existing data directory keeps working on the new image (a minor upgrade keeps the on-disk format), but it needs the steps below.

## Upgrading an Existing Database

The new image changes two things the data directory does not follow on its own:

- **PostGIS 3.5 to 3.7.** The new binaries run against the 3.5 catalog and spatial queries keep working, so a skipped update fails silently until a function that changed between versions is called.
- **glibc 2.31 to 2.41 (Debian image only).** Text indexes built under the old collation rules can return wrong results or miss rows. PostgreSQL warns `database "<db>" has a collation version mismatch` on every connection until the indexes are rebuilt. The Alpine images use musl, which records no collation version, so they need no reindex.

Steps:

1. **Snapshot** the volume or take a `pg_dump`. Plan a maintenance window: `REINDEX DATABASE` locks each table while it rebuilds its indexes.
2. **Pull and restart** on the new image. For the examples, `docker compose build --pull postgres && docker compose up -d postgres`; for a compose file that names the image, `docker compose pull postgres && docker compose up -d postgres`.
3. **Update PostGIS** in each database that has it, as a superuser:

   ```sql
   SELECT postgis.postgis_extensions_upgrade();   -- schema-qualified: Civic OS installs PostGIS in "postgis"
   SELECT postgis.postgis_full_version();         -- no "need upgrade" or "procs from" warnings
   ```

4. **Debian image only: reindex.** List the databases whose recorded collation version differs from the library's:

   ```sql
   SELECT datname, datcollversion, pg_database_collation_actual_version(oid) AS actual
     FROM pg_database
    WHERE datallowconn
      AND datcollversion IS DISTINCT FROM pg_database_collation_actual_version(oid);
   ```

   Connected to each one in turn (`civic_os_db`, `postgres`, `template1`, and `template_postgis` if listed):

   ```sql
   REINDEX DATABASE civic_os_db;                       -- the name of the database you are connected to
   ALTER DATABASE civic_os_db REFRESH COLLATION VERSION;
   ```

   `template0` accepts no connections and records no version; leave it. Rerun the query: it should return no rows.

**Managed databases.** The provider applies the minor update and replaces the PostGIS binaries, but does not run step 3: `SELECT extversion FROM pg_extension WHERE extname = 'postgis'` stays at the version installed first. Compare it with `postgis.postgis_lib_version()` and with `default_version` in `pg_available_extensions`, and run `postgis_extensions_upgrade()` in each database on a fork or a staging copy first: it moves to `default_version`, which can be newer than the loaded library (in December 2026 a DigitalOcean PostgreSQL 17.12 cluster reported library 3.5.7, catalog 3.5.0 and 3.6.4 available). The provider handles collation on its own image.

**Rehearsal (2026-12-12).** On the pothole example with generated data, a volume created on `17-3.5` and started on the new image showed the mismatch warning, PostGIS 3.7.0 binaries over a 3.5.2 catalog, and working spatial queries. After the steps, `postgis_full_version()` was clean, all three connectable databases recorded collation 2.41 (`REINDEX` took 2 s on `civic_os_db`), `amcheck`'s `bt_index_check(index, true)` passed on all 260 B-tree indexes, and PostgREST served anonymous and signed-in reads, sorted text and geography columns included. On Alpine, `17-3.5-alpine` (17.11, PostGIS 3.5.7) to `17-3.7-alpine` needed only step 3.

## The Hardening: v0.91.0

The migration `v0-91-0-revoke-public-temp` revokes `TEMPORARY` on the Civic OS database from `PUBLIC`:

- `CONNECT` is untouched.
- The database owner keeps `TEMPORARY` (implicit in its ACL entry), and superusers bypass the check, so migrations that use temporary tables still deploy.
- A role an integrator granted `TEMPORARY` to explicitly keeps it.
- No API role needs `TEMPORARY`, so the API behaves the same.

It stays useful after the upgrade as least privilege: the next bug of this class will need the same privilege.

**Who can deploy it.** Only the database owner, a member of the owner role or a superuser can revoke `PUBLIC`'s default grant. Anyone else gets a `WARNING`, not an error, so the migration checks the result and fails with a hint naming the owner and the command. If the owner runs `REVOKE TEMPORARY ON DATABASE <db> FROM PUBLIC;` first, the migration does nothing and the deployment can rerun. On DigitalOcean managed databases `doadmin` owns the database, so the deploy succeeds as is.

**Other databases.** Database privileges are per database, and a migration changes only its own. The deploy raises a `NOTICE` naming every other database where `PUBLIC` still holds `CONNECT` and `TEMPORARY`. Close them as a superuser:

```sql
REVOKE TEMPORARY ON DATABASE postgres, template_postgis FROM PUBLIC;
```

Name the databases the notice lists. The `postgis/postgis` image's own init script creates `template_postgis`, so it exists only where that script ran; the example and production compose files replace it with their own init scripts. Managed providers may not let you change their maintenance database; there, the upgrade is the fix. DigitalOcean-created databases already lack `PUBLIC`'s `TEMPORARY`, so the migration does nothing there.

**Revert.** The revert grants `TEMPORARY` back to `PUBLIC`. The ACL stays explicit (`=Tc/owner`) rather than NULL, with the same privileges as the default.

**Test scripts.** A functional test that switches to an API role (`SET ROLE authenticated`, `SET SESSION AUTHORIZATION authenticator`) can no longer create `pg_temp` helper functions or temporary tables after the switch. Create them as the superuser before switching, and grant `EXECUTE` on the helpers to `PUBLIC`. As `SECURITY INVOKER` functions they still run with the caller's privileges. `tests/functional/v0-76-9-view-rls-test.sh` was changed this way.

## Read-Only Login Roles

A role with only `SELECT` grants is not read-only at the database level while `PUBLIC` holds `TEMPORARY`. After v0.91.0 and the revoke above, a read-only role cannot create temporary objects in any database. Do not grant `TEMPORARY` to such roles. The recipes in `docs/INTEGRATOR_GUIDE.md` (Database Role for MCP) and `infrastructure/vps/README.md` (step 10) say so.

## Verification

`tests/functional/v0-91-0-revoke-public-temp-test.sh` checks, against a migrated database:

- `PUBLIC` lacks `TEMPORARY` and keeps `CONNECT`;
- `web_anon`, `authenticated`, `authenticator` and a role built from the read-only recipe cannot create a temporary table;
- a read-only role can still read;
- the owner keeps `TEMPORARY`, and an explicit grant still works.

On a throwaway `postgis/postgis:17-3.5` cluster (v0.86.4 development, before the migration was renumbered for v0.91.0):

- Deploy to HEAD as a superuser passes the test 8/8. After a revert to the previous migration the five exposure cases fail, so the test is not vacuous.
- Deploy as a non-superuser owner (the managed-database case) passes 8/8.
- Deploy as a role that does not own the database fails with the hint.
- A deploy after the owner revoked first succeeds without changes.

Repeated for v0.91.0 on the pothole example on `17-3.7`: 8/8 after deploy, the same five failures after a revert, and a redeploy with `--verify`. The verify script checks only `TEMPORARY`: an earlier draft also required `PUBLIC` to hold `CONNECT`, which would fail the deploy on a database where the operator or provider revoked it.

## Related

- `docs/notes/SECURITY_DEFINER_AUDIT_2026-10.md`: the same `PUBLIC` default problem for function `EXECUTE`.
- `docs/development/PERMISSIONS_MODEL.md` (Layer 1): database-level privileges.
