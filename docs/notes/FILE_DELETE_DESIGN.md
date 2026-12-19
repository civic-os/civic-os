# File Delete: Soft-Deleted Files and Purged Objects

**Status**: built in v0.97.0 (issue #165).
**Decided with the maintainer (2026-12-18)**: a deleted file keeps its `metadata.files` row as the record of what was there, who deleted it, when and why. The consolidated worker deletes its S3 objects (the original and the thumbnails) and stamps the row. This replaces the tombstone table issue #165 proposed. It is a variant of soft delete; see `SOFT_DELETE_DESIGN.md` (Relationship to Existing Patterns).

## Problem

Before v0.97.0 a file's objects outlived every way of removing it:

- `delete_file_record()` (v0.39.0) hard deleted the row, failed with `23503` on a referenced file, and had no caller.
- Replacing or clearing a file on an Edit page, and deleting a record, left the old row and its objects.
- The v0.87.0 reconcile job cleaned only staged files that were never claimed (`FILE_RECONCILE_DESIGN.md`, Decision 3).

Private objects (v0.88.0) are unreadable without a row, but they still take space and, for regulated records, they are still held. Organizations also need time-based cleanup: a retention policy that removes evidence some period after a consent ends, while the record that the evidence supported stays.

## Design

### Shape: timestamps and a reason category

`metadata.files` gains four columns:

| Column | Set by | Meaning |
|---|---|---|
| `deleted_at` | delete, sweep, job | the file is deleted; NULL means live |
| `deleted_by` | `delete_file_record()` | who deleted it; NULL for the sweep and for jobs |
| `deleted_reason_id` | every delete | a row of the `file_deleted_reason` category group |
| `objects_purged_at` | worker | every object is gone |

Checks hold `deleted_at` and the reason together (both or neither), and `objects_purged_at` only on a deleted row. A trigger checks the reason row belongs to `file_deleted_reason`; the FK is `ON DELETE RESTRICT`. A partial index covers deleted, unpurged rows.

Reasons are a core-seeded Category group, translated through `metadata.t('category', …)` like any category, not a PostgreSQL enum and not a CHECK. Integrators may add reasons; behavior keys off the immutable `category_key`:

| Key | Who sets it | Objects deleted | Restores itself |
|---|---|---|---|
| `deleted` | `delete_file_record()` (owner or admin) | next tick | no |
| `unreferenced` | the reconcile sweep | after `FILE_ORPHAN_TTL` | yes, when a foreign key holds it again |
| `retention` | an integrator job through `metadata.delete_file()` | after `FILE_ORPHAN_TTL` | no |
| an integrator's key | the same | after `FILE_ORPHAN_TTL` | no |

There is no default reason: a caller must say why. Until issue #243 (system category groups) lands, an admin can delete an unused core reason row; `delete_file()` then raises `22023`, naming the missing key.

### Deleting

- **`public.delete_file_record(p_file_id)`** (definer) marks the file `deleted` with `deleted_by = current_user_id()`. Only the uploader (`created_by`) or `is_admin()` may; anyone else, and an unknown file, gets `42501`, so the call does not reveal which files exist. A second call keeps the first time, person and reason. Deleting a file a record still references is allowed: the record keeps a valid foreign key and shows the file as deleted.
- **`metadata.delete_file(p_file_id, p_reason_key)`** is the same for integrator SQL. It is not exposed through PostgREST and closed to `PUBLIC`. It refuses a NULL reason, `unreferenced` (the sweep's own) and an unknown key with `22023`, and returns `false` when the file was already deleted. `deleted_by` stays NULL.

### Reading

`public.files` (re-created `WITH (security_invoker = true)`) adds `deleted_at`, `deleted_reason_key`, `deleted_reason`, `deleted_reason_description` (translated) and `objects_purged_at`, and returns NULL for every URL column of a deleted file, so a deleted file is unreadable from the moment it is deleted, before its objects go. Deleted rows stay visible under the existing RLS. `get_file_storage_stats()` counts only files whose objects are kept.

Core's `FileReference` carries the new fields, both file embeds in `schema/select.ts` select them, `fileDisplayUrl()` returns null for a deleted file, and `isFileDeleted()` is the one test. The app shows the file name with a "Deleted" badge (`FileDeletedChipComponent`, `appContrastText`) and a help toggletip with the reason, its description and the date in the user's locale. An Edit page shows the chip and still accepts a new upload. `/admin/files` adds Delete (with a confirmation) for live files and Status and Deletion reason filters (`?deleted=active|deleted`, `?reason=<key>`; a reason implies deleted files), and leaves deleted files out of selection and download.

### Automatic cleanup: the owner-column check

Each reconcile tick calls `metadata.mark_unreferenced_files(p_limit)` (500), which marks `unreferenced` a file only when all of these hold:

- it is live and claimed (`entity_id <> ''`), and more than 24 hours old, so an Edit upload not yet saved is never a candidate;
- it has a `property_name`, and its `(entity_type, property_name)` names a file column (a foreign key to `metadata.files`) or a PhotoGallery column, so action-parameter uploads, static assets and legacy rows are reached only by explicit deletes;
- that column (for a gallery, `photo_gallery_files`) no longer holds it, and **no** foreign key column to `metadata.files`, in any schema, holds it (`_file_reference_columns(false)`): a file another record or a gallery points at is never marked;
- it has no live thumbnail job (`_file_thumbnail_job_live()`).

This covers a replaced or cleared file on an Edit page and the files of a deleted record, without a trigger on any instance table.

**Galleries of deleted records.** A gallery holds its images through `photo_gallery_files`, so a deleted record's gallery would keep them forever. Just before the mark, the tick calls `metadata.delete_orphaned_galleries(p_limit)` (500), which deletes a gallery only when all of these hold:

- it is linked (`entity_id` set; drafts are `cleanup_draft_galleries()`'s) and unchanged for a day (`updated_at`, which image adds and removes move);
- its `(entity_type, property_name)` names a public PhotoGallery column (a foreign key to `metadata.photo_galleries`);
- **no** foreign key column to `metadata.photo_galleries`, in any schema, holds it, apart from `photo_gallery_files`, its own image rows.

Its image rows cascade, and the mark that follows in the same tick finds the images held by nothing and marks them `unreferenced`, so they are purged after the grace like any other automatic delete. The gallery row itself is gone at once: a record put back inside the grace (by restoring a database row, say) gets its images back only by hand, which is accepted, since nothing in the app reattaches a gallery.

### Purging

`metadata.files_to_purge(p_grace, p_limit)` first restores `unreferenced` files that a foreign key holds again (a record put the file back inside the grace), then returns deleted, unpurged rows under `FOR UPDATE SKIP LOCKED`: reason `deleted` at once, every other reason once `deleted_at` is older than the grace. The grace is the worker's `FILE_ORPHAN_TTL` (default 7 days, at least 1 hour, `22023` below that). Files with a live thumbnail job wait.

The worker deletes each key (a missing object counts as deleted; RustFS and S3 answer 204, some stores `NoSuchKey`) and calls `metadata.mark_file_purged(id, original_key)` only when every delete succeeded. The keys stay on the row for audit. A failed delete is retried next tick.

The thumbnail worker returns without generating for a file already deleted. Its final UPDATE is guarded by `objects_purged_at IS NULL`, not `deleted_at IS NULL`, so a file deleted while its job runs still records its thumbnail keys, and the purge (which waited for the job) deletes them.

`consolidated-worker file-reconcile` runs one tick with the worker's settings (claim, orphans, galleries, mark, purge, `_new/` sweep, stale uploads), prints its counts and exits 1 when a step failed. `FILE_RECONCILE_INTERVAL=0` stops the ticker and with it every automatic mark and purge.

**The upgrade backlog.** Before v0.97.0 a replaced or cleared file was kept forever, so the first tick after the upgrade marks every such file the instance ever had, and their objects go after the grace. That is the intended end state (the issue asked for it), but an instance whose file column has no foreign key to `metadata.files(id)` would lose files it still uses, since the tick sees only foreign keys. `consolidated-worker file-reconcile --dry-run` counts the galleries a tick would delete, the files it would mark (every candidate, not one batch) and the deleted files whose objects are due now, in a transaction it rolls back, so an operator can deploy with `FILE_RECONCILE_INTERVAL=0`, look at the count, and then turn the tick on (`docs/deployment/PRODUCTION.md`, Upgrading to v0.97.0). The grace is the second safety net: a mark is undone by clearing `deleted_at` before the purge.

**Galleries.** A deleted gallery image keeps its junction row, so it stays in the gallery until someone removes it. Gallery embeds select the deleted fields; the Detail page and the lightbox leave a deleted image out, since it has no URL, and the gallery editor lists it so it can be removed. MCP formats a deleted file as `name (deleted: reason)`.

### Retention jobs

A retention policy is integrator SQL: a scheduled job (`metadata.scheduled_jobs`) that picks the files a policy has expired and calls `metadata.delete_file(id, 'retention')` (or the integrator's own reason key). The grace is the undo window: until the worker purges, an operator who finds a bad run clears `deleted_at` and `deleted_reason_id` on the affected rows and the files are live again; the next run marks them again unless the policy or the data changed. After the purge nothing brings the objects back.

client-intake ships the pattern (`init-scripts/35_consent_evidence_retention.sql`): an `instance_config` key `consent_evidence_retention_days` (integer, default 365, set at `/admin/config`), `run_consent_evidence_retention()` that deletes the evidence of consents revoked or expired longer ago than the period (`COALESCE(revoked_date, expires_date)`), and a daily scheduled job. The consent rows are untouched and keep pointing at the deleted file, which their Detail page shows as deleted with the reason. A per-entity retention registry in core is out of scope.

## Alternatives

- **A tombstone table** (the issue's proposal): rows deleted from `metadata.files` with their keys copied to a queue table. Rejected: entity foreign keys would need `ON DELETE SET NULL` or would block the delete, the record of what was there would be lost, and every reader would need a second table to explain an empty file column.
- **A PostgreSQL enum or CHECK for the reason**: rejected for translations and integrator reasons; a category group gives both, with names and colors admins can edit.
- **Per-table triggers that mark files when a column changes**: rejected for the same reason as in `FILE_RECONCILE_DESIGN.md`: every instance table would need setup, and a missed table would leak silently. The sweep reads foreign keys from `pg_constraint`.
- **Purging every reason at once**: rejected; the grace protects against a wrong automatic rule or job, which is the data-integrity risk of this change.

## Scope out

- Undoing an explicit delete after its purge.
- Deleting a static asset's file when the asset is deleted.

## Testing

- `tests/functional/v0-97-0-file-delete-sql-test.sh` (PR CI, bare database, rolled back): RPC rights and idempotence, view URLs, candidate rules, the grace per reason, restore only for `unreferenced`, the live-job skip.
- `tests/functional/v0-97-0-file-delete-test.sh` (nightly, pothole, real worker and RustFS): explicit delete and purge, replace, clear and record delete, restore inside the grace, files with no property name.
- `tests/functional/v0-97-0-file-retention-test.sh` (nightly compare job, client-intake, `FILE_RECONCILE_INTERVAL=0` so the test drives each tick with `consolidated-worker file-reconcile`): the retention job's choices, idempotence, the undo window, the purge, a shorter period from `/admin/config`, `delete_file()` refusals, the admin filter and the translated reason.
- Go unit tests cover the mark and purge steps over fakes; core and app specs cover the chip, the embeds and the admin page.

## Rollback

`sqitch revert` to `v0-96-0-record-invitation-translations` restores the v0.88.0 view and the hard-delete RPC. Marked rows become ordinary rows again; objects already purged cannot be recovered, so their URLs return 404.
