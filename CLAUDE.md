# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

> **⚠️ MAINTENANCE GUIDELINES FOR THIS FILE**
>
> This file is an **index**, not a tutorial. When updating CLAUDE.md:
> - **DO NOT add code samples** (SQL, TypeScript, bash) - put them in `docs/` files instead
> - **DO** add brief descriptions of features with doc references
> - **DO** keep essential bash commands for development (npm scripts, docker commands)
> - **DO** keep critical warnings that prevent common mistakes (e.g., FK index requirement)
> - **EXCEPTION**: Angular patterns (Signals, OnPush) stay here as they're project-wide conventions
>
> Pattern to follow: `**Feature Name** (version): Brief description. See \`docs/path/FILE.md\` for details.`

## Project Overview

Civic OS is a meta-application framework that automatically generates CRUD (Create, Read, Update, Delete) views for any PostgreSQL database schema. The Angular frontend dynamically creates list, detail, create, and edit pages based on database metadata stored in custom PostgreSQL views.

**Key Concept**: Instead of manually building UI for each table, Civic OS reads database schema metadata from `schema_entities` and `schema_properties` views to automatically generate forms, tables, and validation.

**License**: This project is licensed under the GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later). Copyright (C) 2023-2026 Civic OS, L3C. See the LICENSE file for full terms.

## Architecture

### Core Data Flow
1. **Database Schema** → PostgreSQL metadata tables (`metadata.entities`, `metadata.properties`)
2. **Metadata Views** → `schema_entities` and `schema_properties` views aggregate database structure
3. **SchemaService** → Fetches metadata and determines property types (text, number, foreign key, etc.)
4. **DataService** → Performs CRUD operations via PostgREST API
5. **Dynamic Pages** → List/Detail/Create/Edit pages render based on schema metadata
6. **Smart Components** → `DisplayPropertyComponent` and `EditPropertyComponent` adapt to property types

### Key Services

**SchemaService** (`src/app/services/schema.service.ts`) - Fetches and caches entity and property metadata, determines property types from PostgreSQL data types (e.g., `int4` with `join_column` → `ForeignKeyName`), filters properties for different contexts (list, detail, create, edit), with deduplication to prevent redundant HTTP requests. See `docs/development/SCHEMA_SERVICE_ARCHITECTURE.md` for implementation details

**DataService** (`src/app/services/data.service.ts`) - Abstracts PostgREST API calls, builds query strings with select fields, ordering, and filters

**AuthService** (`src/app/services/auth.service.ts`) - Integrates with Keycloak for authentication via `keycloak-angular` library

### Property Type System

The `EntityPropertyType` enum maps PostgreSQL types to UI components:
- `ForeignKeyName`: Integer/UUID with `join_column` → Dropdown with related entity's display_name. Supports cascading dropdowns, search modals with state persistence, and server-side filtering. See `docs/INTEGRATOR_GUIDE.md` (FK sections) and `docs/notes/OPTIONS_SOURCE_RPC_DESIGN.md`.
- `User`: UUID with `join_table = 'civic_os_users'` → User display component with FK search modal. See `docs/development/PROPERTY_TYPE_REFERENCE.md` for architecture details.
- `Dimension` (v0.86.0): BIGINT FK into `public` whose target table and key column are in the dimensions registry (`schema_dimensions`, which clients load with the properties; core `dimensionFor()` / `getPropertyType(prop, dimensions)`, like system types are detected from `join_table`) → tree select (`TreeSelectComponent`, core `buildTree`/`flattenTree`); otherwise behaves like `ForeignKeyName`. See `docs/development/PROPERTY_TYPE_REFERENCE.md` (Dimension Type).
- Scalar and domain types (`Payment`, `Boolean`, `Money`, `GeoPoint`, `GeoPolygon`, `Color`, `Email`, `Telephone`, `TimeSlot`, `Markdown`, etc.) — see `docs/development/PROPERTY_TYPE_REFERENCE.md` for full mapping and UI details.

**Calendar Integration** (v0.9.0+): Enable via `show_calendar=true` and `calendar_property_name` in `metadata.entities`. Supports overlap prevention via GIST exclusion constraints. See `docs/development/CALENDAR_INTEGRATION.md` for details and `examples/community-center/` for working example.

**iCal Subscription Feeds** (v0.27.0+): Export calendar events as subscribable iCal feeds via PostgREST media type handlers. v0.71.0 adds byte-stable output, `ETag`/`304` conditional responses, RFC 5545 line folding, and `REFRESH-INTERVAL`. Always pass `updated_at` as `p_last_modified` / `p_feed_updated_at`. See `docs/INTEGRATOR_GUIDE.md` (iCal Calendar Feeds section) and `docs/notes/ICAL_FEED_DESIGN.md`.

**Status Type** (`Status`, v0.15.0+): Centralized workflow system using `metadata.statuses` table with `entity_type` discriminator. Features colored badges/dropdowns, `is_initial`/`is_terminal` states, allowed transitions (v0.33.0+), and `status_key` for programmatic references. See `docs/INTEGRATOR_GUIDE.md` (Status Type System section) and `docs/development/STATUS_TYPE_SYSTEM.md` for design.

**Category** (`Category`, v0.34.0+): Simple enum categorization using `metadata.categories` table with `entity_type` discriminator. No workflow semantics (unlike Status). Use for name/color/sort_order values; use a custom lookup table if categories need extended properties. See `docs/INTEGRATOR_GUIDE.md` (Category System section) and `examples/staff-portal/`.

**Entity Notes** (v0.16.0+): Polymorphic notes system any entity can opt into. Features permission-isolated notes (`{entity}:notes:read/create`), system notes for audit trails, Markdown formatting, and export support. Enable via `SELECT enable_entity_notes('entity_type')`. See `docs/INTEGRATOR_GUIDE.md` (Entity Notes System section) for complete guide.

**Static Text Blocks** (v0.17.0+): Display-only markdown content blocks interspersed with properties on Detail, Create, and Edit pages. See `docs/INTEGRATOR_GUIDE.md` (Static Text Blocks section) for usage guide.

**Video Embeds** (v0.50.0+): `@[video](url)` markdown syntax for embedding YouTube videos within Static Text Blocks and notes. Uses DOMPurify sanitization with privacy-enhanced nocookie domain for GDPR compliance. Supported in all markdown rendering contexts. The frontend image's CSP must name `https://www.youtube-nocookie.com` in `frame-src` (added in v0.88.0; before that the player was blocked in production). See `docs/INTEGRATOR_GUIDE.md` (Static Text Blocks section).

**Entity Action Buttons** (v0.18.0+): Metadata-driven action buttons on Detail pages that execute PostgreSQL RPC functions. Supports action parameters, filtered FK param dropdowns, photo gallery params, and dot-notation visibility/enabled conditions. **Maintenance note**: When adding a new `EntityPropertyType`, check if it should also be added as an action param type. See `docs/INTEGRATOR_GUIDE.md` (Entity Action Buttons section) and `docs/development/ENTITY_ACTIONS.md` for details.

**Recurring Time Slots** (v0.19.0+): RFC 5545 RRULE-compliant recurring schedules. Enable via `supports_recurring=true` in `metadata.entities`. Since v0.76.9, a "this and following" split saves the edited occurrence and moves the following occurrences to the new schedule in one transaction. Occurrences edited directly become exceptions, Status columns never propagate through templates, and the series edit RPCs require entity `update` permission. Since v0.86.3, a split writes the edited occurrence with the caller's rights (`split_series_from_date()` is SECURITY INVOKER over a definer `metadata._split_series_from_date()`), so RLS and column grants apply to it and a refusal rolls the split back (issue #57). Since v0.78.1, a "this and following" delete ends the series (`end_series_from_date`) and hard-deletes every record from that date on, and every series delete RPC requires entity `delete` permission. Since v0.89.0, bounded series expand to their end (at most `RECURRING_SERIES_MAX_DAYS`, default 730) and open-ended ones `RECURRING_SERIES_HORIZON_DAYS` ahead (default 180), and the consolidated worker's recurring sweep (`RECURRING_SWEEP_INTERVAL`, default 6h, `0` disables; `consolidated-worker recurring-sweep --dry-run`) queues the missing future dates of active series, never before today or onto a date with an instance row; before, every series stopped 90 days after creation. Previews expand through core's `expandRecurrence()` in the series zone (they used UTC and shifted an hour across DST), "ends on" writes `UNTIL=<date>T235959` with no `Z` (`untilFromEndDate()`, `modify_rrule_until()`; the app's old `T000000Z` dropped the end date), and the template editor leaves out Status columns, which template edits never change. Since v0.92.0 an entity can name a conflict check in `metadata.entities.recurring_conflict_rpc` (`public.<fn>(p_template jsonb, p_occurrences tstzrange[])` returning `occurrence_index`, `display_name`, `entity_type`, `entity_id`; a trigger checks the shape, `22023`; write it `SECURITY INVOKER`): the create wizard lists each date's overlapping records from it as a warning, never blocking (examples: community-center `25_`, mottpark `33_`). `preview_recurring_conflicts()` and the property-level recurring editor, which could not save, are gone (a deprecated `is_recurring` `RecurringTimeSlot` displays and edits as a `TimeSlot`), and the template tab warns when an unchecked `NOT NULL` column has no default. Since v0.92.1 templates store values in their API shapes (a `timestamptz` as a UTC instant read in the browser's zone; older wizard templates may hold local wall clock, repaired by re-saving the template tab), the wizard leaves blank fields out so column defaults apply and offers Status as a template field (the created records' status), a column with a default is optional in the wizard while metadata `required` rules apply (the template tab requires a checked `NOT NULL` field; unchecked leaves it out), a Boolean starts at its column default, the template tab validates checked fields before saving, and templates leave out ManyToMany, PhotoGallery and file columns (#216, #217); `update_series_template()` and `split_series_from_date()` take `p_remove_keys` so an unchecked field leaves the stored template (#219), and the dev Postgres image installs `tzdata-legacy` so legacy zone names such as `Asia/Calcutta` work (#220). On-demand expansion and `metadata.settings` were never built (issue #207). Making occurrence writes respect the instance's RLS instead of definer-rights checks is evaluated, not scheduled (issue #18). See `docs/notes/RECURRING_TIMESLOT_DESIGN.md` (RLS-Respecting Occurrence Writes) for architecture.

**Virtual Entities** (v0.28.0+): PostgreSQL VIEWs with INSTEAD OF triggers behave like regular CRUD entities (v0.76.10: FK inference follows view output columns, registered views only). See `docs/INTEGRATOR_GUIDE.md` (Virtual Entities section) for requirements and examples.

**System Introspection** (v0.23.0+): Auto-generated documentation for RPCs, triggers, and notification workflows. Register functions via `metadata.auto_register_function()`. See `docs/INTEGRATOR_GUIDE.md` (System Introspection section).

**Source Code Block Visualization** (v0.29.0+): Read-only Blockly-based visualization of PL/pgSQL functions and SQL views. Pages: Entity Code (`/system/entity-code/:tableName`), System Functions (`/system/functions`), System Policies (`/system/policies`). See `docs/notes/CODE_BLOCK_SYSTEM_DESIGN.md` for architecture and AST node mapping reference.

**Schema Decisions (ADR)** (v0.30.0+): Database-native architectural decision records via `metadata.schema_decisions` table. **Every schema change should include a `create_schema_decision()` call documenting the rationale.** Before modifying any entity's schema, **query existing decisions first**. See `docs/INTEGRATOR_GUIDE.md` (Schema Decisions section) for complete guide.

**File Storage Types** (`FileImage`, `FilePDF`, `File`): S3-based file storage with automatic thumbnail generation via consolidated worker. **File Administration** (v0.39.0+): Admin page at `/admin/files` for browsing all files. See `docs/development/FILE_STORAGE.md` for implementation guide and `docs/notes/ADMIN_PAGE_PITFALLS.md` for architecture patterns. **Staged uploads and file reconcile** (v0.87.0, issue #141): files attached on a Create page are uploaded before their record exists, keyed `{entity_type}/_new/{file_id}/…` with `entity_id = ''`, and saved with the record (before v0.87.0 such an upload was silently dropped). The consolidated worker's `FileReconcileCron` (`FILE_RECONCILE_INTERVAL`, default 5m, `0` disables) finds file columns from their foreign keys to `metadata.files(id)`, moves each referenced staged file to `{entity_type}/{entity_id}/{file_id}/` through the guarded `metadata.claim_file()`, deletes unreferenced staged files after `FILE_ORPHAN_TTL` (default 7 days), sweeps `_new/` leftovers and stale upload requests. It skips files with a live thumbnail job, and needs `s3:DeleteObject`. A save that hits a deleted staged file names the field to upload again (`error.attachment_expired`). **Deleted files** (v0.97.0, issue #165): a delete keeps the `metadata.files` row (`deleted_at`, `deleted_by`, a reason from category group `file_deleted_reason`: `deleted`, `unreferenced`, `retention`, `objects_purged_at`) and the reconcile tick deletes the objects, explicit deletes at once and automatic ones after `FILE_ORPHAN_TTL` (undo by clearing `deleted_at` before then). `delete_file_record()` (owner or admin, `42501` otherwise) marks `deleted`; the tick marks claimed files no foreign key holds (a replaced or cleared file, a deleted record's files) `unreferenced`, after deleting linked photo galleries no column holds (a deleted record's gallery; `metadata.delete_orphaned_galleries()`); retention jobs call `metadata.delete_file(id, reason)` from definer SQL (client-intake `35_`). `public.files` returns the reason and NULL URLs for a deleted file, the app shows a "Deleted" chip with the reason in a toggletip, `/admin/files` filters and deletes, and `consolidated-worker file-reconcile` runs one tick (`--dry-run` counts the galleries it would delete and the files it would mark and purge; run it before the first tick after upgrading, since every file replaced before v0.97.0 is marked at once). A variant of soft delete. See `docs/development/FILE_STORAGE.md` (Deleting Files) and `docs/notes/FILE_DELETE_DESIGN.md`. See `docs/development/FILE_STORAGE.md` (Staged Uploads and File Reconcile) and `docs/notes/FILE_RECONCILE_DESIGN.md` (Amendments after build). **Signed File URLs** (v0.88.0): files are private by default; only static assets (`metadata.file_is_public()`) are public. `public.files` returns `url`, `thumb_*_url` and `download_url`, SigV4-signed in SQL (`metadata.file_urls()`, `file_download_url()`) after RLS on `metadata.files` filters the rows; signing time rounds to 5 minutes and URLs last 20, so a URL is stable for 5 minutes and valid at least 15 after a read. Uploads are signed synchronously by `request_file_upload()`; `create_file_record()` accepts only an upload the database issued to the same user (a security fix: it trusted client keys) and returns the row with URLs. The s3_presign worker job is gone; `request_upload_url()`/`get_upload_url()` remain as shims for an old SPA. Clients never build S3 URLs: read the view columns (core `fileDisplayUrl()`), and fetch fresh URLs for downloads and new tabs (`FileAccessService`). Credentials are deployment-managed secret keys the worker publishes (Instance Configuration). After upgrading, run `consolidated-worker privatize-acls`. RustFS ignores ACLs, so example buckets allow anonymous GET on `static_assets/*` only. See `docs/development/FILE_STORAGE.md` (Signed URLs and Private Files) and `docs/notes/SIGNED_FILE_URLS_DESIGN.md` (Amendment: as built in v0.88.0).

**PhotoGallery** (`PhotoGallery`, v0.47.0+): Multi-image gallery as a column-level property type with drag-drop reorder, lightbox viewing, and per-column constraints via `metadata.photo_gallery_config`. **Gallery Administration** (v0.47.0+): Admin page at `/admin/galleries`. See `docs/notes/PHOTO_GALLERY_DESIGN.md` for architecture and `docs/INTEGRATOR_GUIDE.md` (PhotoGallery section) for setup.

**Guided Forms** (v0.48.0+): Multi-step form workflows with conditional skip/require, auto-save, review-and-submit, and lock-on-submit. Configure via `guided_form_key` on `metadata.entities` with steps in `metadata.guided_form_steps`. **Dual-Status Pattern** (v0.55.2+): Separate framework lifecycle column and business workflow column. Since v0.89.1 `lock_on_submit` also locks step tables: the owner write policies `add_guided_form_step()` creates require an unsubmitted parent (roles with `update` or `delete` on the parent are unaffected; junctions on a step table are the integrator's, issue #178), and `register_guided_form()` adds the parent's `submitted_at` (hidden) when missing, which every form needs to submit. Since v0.90.0 the setup functions (`register_guided_form()`, `add_guided_form_step()`, `add_guided_form_step_condition()`, `rebuild_guided_form_triggers()`, `grant_guided_form_permissions()`) raise on failure (`42501`, `42P01`, `22023`, `23505`) instead of returning `success = false`, so an install script with `ON_ERROR_STOP` stops at a refused call, which changes nothing (earlier statements stay unless the script is one transaction); duplicates raise too, and `rebuild_guided_form_triggers()` admits only admins and the deployment role. See `docs/notes/GUIDED_FORM_SYSTEM_DESIGN.md` for architecture and `docs/INTEGRATOR_GUIDE.md` (Guided Forms section) for setup.

**Anonymous Public Submit** (planned): Unauthenticated form submission for civic intake (service requests, volunteer signups, permit applications). Single `submit_public_form()` SECURITY DEFINER wrapper with three integrator tiers (metadata-only, validation hook, custom submit). Built-in anti-abuse: honeypot, timing, rate limiting, ALTCHA proof-of-work (verified in SQL via `pgcrypto`). See `docs/notes/ANONYMOUS_PUBLIC_SUBMIT_DESIGN.md` for architecture.

**Accounting Attribution** (directional draft, not scheduled or settled): Core-managed `accounting` schema on the payments-module pattern that tags operational records with program and funding-source dimensions, and records every create/update/delete of a budget-tied record as an immutable, single-leg attribution event (commitment or actual journal, reversal and correction links, period lock on export) via `metadata.posting_rules`, values non-money quantities through a rate layer (rate on the record, time-versioned rate schedules with funding-source overrides, percent-of-rule), then exports coded transactions to an external accounting system (CSV first, API sync via worker later). A subledger with ledger discipline; explicitly not the general ledger. See `docs/notes/ACCOUNTING_ATTRIBUTION_DESIGN.md` for architecture and non-goals.

**Impact Reporting** (directional design; the dimensions and module registries (v0.85.0) and the `Dimension` property type (v0.86.0) are built, issue #135, with build amendments recorded 2026-11-19 and 2026-11-20; amended 2026-12-18, issue #298: report helpers and a keyed report registry replace the measure engine, and both are built in v0.99.0 with the stat card widget that reads the registry; report packs and report definitions are not scheduled): Cross-cutting reporting for the Woven module line. Core supplies a `metadata.dimensions` registry (owners create and register their own lookup tables, such as Woven `programs`; every FK to a registered table is a reporting axis), set-based helpers that report VIEWs call (`dimension_closure()`, `report_periods()` with a fiscal year, `report_cell_suppressed()` over `report_min_cell_size`), a keyed report registry (`register_report_view()`, `schema_report_views`) that records each VIEW's measures, axes, additivity and whether it runs as invoker or owner, and holds the stat card's defaults (widgets name report, measure and axis keys, never a VIEW or a column, so a VIEW changes without editing dashboards; packs and integrators write the VIEWs, core generates none), a minimal `metadata.modules` registry with `module_installed()`, and report definitions delivered through dashboards, Excel and document templates. Per-module and module-pair report packs are instance content installed by deployment automation, never core migrations. Registration is admin JWT or the deployment role (`_is_db_admin()`, no DDL), refuses a missing VIEW or column and a grain column it could not pin (`22023`), reads `runs_as` from the VIEW (an owner VIEW still needs its allowlist line), and a re-registration that drops a key a stat card names succeeds with a `NOTICE`; the registry is readable by anonymous callers, and a `reports` row in `schema_cache_versions` refreshes it. The neighborhood-hub example registers `tool_borrowers` (`50_neh_lending_report.sql`). See `docs/INTEGRATOR_GUIDE.md` (Reports) and `docs/notes/IMPACT_REPORTING_DESIGN.md` (Build amendments, 2026-12-18).

**Module Install Support** (v0.84.0, v0.85.0, v0.86.1, v0.98.0, v0.102.0, issues #135, #234, #301): Core support for scripts that install instance content onto instances organizations have changed. `compare_interface(jsonb)` / `assert_interface(jsonb)` check only the tables, columns, RPCs, dimensions and modules a script declares it uses against `pg_catalog` and the registries (read-safe widenings pass as `info` rows and NOTICEs; errors raise `55000`; a malformed declaration raises `22023`). `set_domain_version()` and `create_schema_decision()` accept the deployment role (no JWT) through `metadata._is_db_admin()`, sharing one internal writer `metadata._set_domain_version()` with `bump_domain_version()` (row-locked, still requires a linked schema decision). Since v0.85.0: `metadata.modules` (`register_module()`, `module_installed()`, `pack:` and `bridge:` keys) and `metadata.dimensions` (`register_dimension()` checks a BIGINT key and a required boolean active column, and installs a delete/truncate guard, the parent-cycle guard and a `BEFORE INSERT` default-fill trigger on every referencing FK column; re-register after adding referencing tables; `set_dimension_default()`, `register_dimension(p_sort_column)` (v0.86.0: sibling order, `sort_order` by convention), `dimension_subtree()`, `schema_dimensions`). Since v0.86.1, `register_module(p_interface)` stores the declaration a script asserted (`metadata.modules.interface`, for later drift warnings; install scripts, not deployment automation, register their own module), and `schema_dimensions.missing_columns` names registry columns a table no longer has, which clients treat as unregistered (re-register after a rename). Since v0.94.0 (issues #228, #229), `set_dimension_fill_exempt()` exempts one nullable FK column from its dimension's default fill (no trigger, kept across re-registration, settable before registration, `NOT NULL` refused with `22023`; `schema_dimensions.fill_exempt_columns`, core `isFillExempt()`, and forms leave the field empty and visible), and `dimension_ancestors()` returns a value and its ancestors nearest first (`value_id`, `distance`, `parent_id`; invoker rights, so a non-NULL last `parent_id` means RLS cut the path). Since v0.98.0 (issue #234), a declared table column may list `keys` (Status and Category keys scoped by the column's type in `metadata.properties`, a dimension's `external_id`, or `keys_column` for any other lookup, found through the column's live FK) and a dimension element `keys` (its `external_id`): a missing key is a `missing_key` error, a key only inactive dimension rows hold an `inactive_key` info row, a lookup that cannot be made (no FK, no type, no key column, no `USAGE` or `SELECT`) a `keys_unresolved` error; lookups run as the caller, so RLS-hidden rows read as missing, and a value deleted after install is caught only at the next run. Since v0.102.0 (issue #301), a `report` element names a registered report by key (`view`, `runs_as`, `measures`, `axes`, `columns` optional), checked against `metadata.report_views` and the live VIEW: `missing_report`, `report_mismatch` (VIEW gone, registered to another VIEW than `view`, or a listed measure's or axis's column gone), `runs_as_mismatch` (an error both ways), `missing_measure`, `missing_axis`, and VIEW columns as table columns; NEH's `51_neh_funder_summary.sql` is the worked reader. Over the API (admin JWT) `register_dimension()` is limited to `public` tables; `metadata._is_deployer()` (no JWT, superuser or CREATEROLE) lifts that. Tests of `_is_db_admin()` functions must run as `authenticator` (`SET LOCAL SESSION AUTHORIZATION`), since `postgres` with `SET ROLE` passes the guard, and must set `request.jwt.claims` to `'{}'`, never `''`. See `docs/INTEGRATOR_GUIDE.md` (Scripting Instance Changes, Dimensions) and `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`.

**Tree List View** (directional design, not scheduled): The List page's table rendered as an ARIA tree grid for entities with a self-referencing FK, enabled only explicitly by the integrator through `show_tree` and `tree_parent_property_name` on `metadata.entities` (never by default or auto-detection), with a Table / Tree toggle, expand and collapse, sibling order, dimmed inactive rows, and filters that keep matching rows' ancestors visible. No pagination: each sibling group shows its first `tree_sibling_limit` children (default 4) plus "Show N more", `tree_initial_depth` levels start expanded (default 2), and focus (`focus=<id>`, with an ancestor breadcrumb) re-roots the view on one node. Loading is two ordinary list requests: a skeleton (key, parent, sort columns) from which core builds the tree, then the full select only for visible ids, cached and chunked; filters run as a separate match-id request and never touch the skeleton. Read-only in Phase 1: the parent is edited through the ordinary FK dropdown or search modal, and a generalized parent-cycle guard (`enable_tree_parent_guard()`, built in v0.85.0 ahead of the rest of the view; error `23514` named `tree_parent_cycle`, mapped through `constraint_messages`) rejects cycles server-side; the drag and Move-dialog editor is deferred. Storage stays an adjacency list with a B-tree index on the parent column. The skeleton is capped at 1,000 rows, else the flat table is shown, until Phase 2 pages the skeleton. Tree code lives in core's `tree` module (`buildTree`, `flattenTree`, built in v0.86.0 for the `Dimension` tree select), and `recordList` gains the view. See `docs/notes/TREE_LIST_VIEW_DESIGN.md`.

**Frontend SDK** (Phase 1 built, Phase 2 foundation and page facades built): `@civic-os/core` (Apache-2.0, framework-agnostic) is the sole interpreter of the metadata contract, consumed by the generic app and the MCP server; `@civic-os/cli` provides `civic-os gen types`. Core offers presence-checked entity, property and action handles (getters return `X | undefined`), a typed query `with` API (`compileWith`, `defineQuery`), per-instance generated types (Row/Insert/Embedded/Relations), and a typed client (`bootstrapTypedSchema`) that checks the generated schema hash once at bootstrap under a block, warn or verify policy; the instance's minimum client version always blocks. Phase 2's foundation adds a snapshot store and clock port, a form model (`createFormStore` over a `FormBackend` port, validation as data), and render plans (`resolvePlan`) with presentation overlays that may hide, reorder, rename and group but never add semantics; without an overlay a plan equals today's renderables. The app binds them in `src/app/sdk/` (`storeToSignal`, `switchingStore`, `formGroupBackend`, `CLOCK`, `entityResolver` with component input binding, `FACADE_DEPS`, `list-url`). Since v0.78.0, three headless facades in `packages/core/src/facades/` (`recordList`, `recordViewer`, `recordEditor` in create and edit modes) hold the page behavior, and the List, Detail, Create and Edit pages run on them: a page builds a facade per entity and record, reads its snapshot as a signal and maps each result to its modals and navigation. Generated files export a `defineQuery` bound to their `Database`. Every core export needs a verified `@consumer` tag, enforced in CI. The React and Angular libraries are not built. Phase 4 (planned, after the libraries) keeps the harnesses that test the product, adds MCP coverage and an app coverage floor, and retires the migration-only harnesses; see `docs/development/TEST_HARNESS_LIFECYCLE.md`. See `docs/development/SDK_PACKAGES.md` for the developer guide, `docs/development/ANGULAR.md` for the bindings and pages on facades, and `docs/notes/FRONTEND_SDK_DESIGN.md` for architecture, the Phase 1 and Phase 2 amendments and phasing.

**Domain Version** (v0.77.0): Single-row record of the instance's own schema version (semver), exposed with the framework version, a `min_client_domain_version` floor and a role-independent schema contract hash through the `schema_domain_version` view. `set_domain_version()` (admin JWT, or the deployment role since v0.84.0) requires an existing schema decision (ADR) that is not linked to another version, and stamps that decision with the version. The About modal shows the domain version and the framework version (labelled "Database core version" since v0.77.2: it is the newest core migration, so it trails the app version after a frontend-only patch), read on each open. Typed clients refuse an instance whose floor is above the version they were generated for. See `docs/INTEGRATOR_GUIDE.md` (Domain Version section).

**Instance Configuration** (v0.79.0): Key/value store `metadata.instance_config` for instance-wide settings, with per-row `is_public` (anonymous reads), a `default_value` for integrator keys (framework keys default through ENV only), `get_config()` for SQL and clients via `/rpc/get_config` (value, else default), `set_instance_config()` for writes (a `BEFORE UPDATE` trigger type-checks every update of `config_value`, through the RPC or not) and the admin page `/admin/config`. The ten framework values (`app_title`, theme, locales, SMS, Matomo flag, map defaults, Stripe publishable key) resolve DB → ENV → default in `ConfigService` and reach open browsers on the next navigation via `schema_cache_versions`; the migrations container seeds them from ENV into NULL rows only. Notification templates read any key as `{{.Config.<key>}}` (worker snapshot, 60 s cache; DB, then `default_value`, with no frontend ENV fallback except `app_title` → `APP_TITLE`). Since v0.80.2 the `public.instance_config` view returns group and key labels and descriptions through `metadata.t()` (source types `instance_config` and `instance_config_group`). Since v0.81.1 `get_translation_defaults()` lists them, so `/admin/translations` shows them under Configuration, with English defaults and Missing entries. Never store secrets in ordinary keys: every signed-in user reads every key. **Secret keys** (v0.88.0): `is_secret` rows hidden from every API surface and from `get_config()` and the worker's `.Config`, read only by owner-run definer code (`metadata.s3_signing_config()`, `metadata.get_instance_secret()`); the consolidated worker publishes the S3 signing values at startup through `metadata.publish_deployment_config()`, and `/admin/config` shows their status read-only; see `docs/notes/INSTANCE_SETUP_DESIGN.md` (Secret Keys). See `docs/INTEGRATOR_GUIDE.md` (Instance Configuration) and `docs/notes/INSTANCE_SETUP_DESIGN.md` (Part 1).

**Configurable Menu** (v0.81.0, v0.81.2, v0.83.0, v0.103.0): The sidebar is a tree in `metadata.menu_nodes` (headings and entity links, up to three levels, `is_hidden` hides a subtree, translated labels through source type `menu_node`), and it replaces `metadata.entities.show_in_sidebar`, which was dropped along with `p_show_in_sidebar` and `EntityPresentation.showInSidebar`. Entities without a node still show, after the root nodes, by entity `sort_order`, which keeps its role as the default entity order (Detail related sections, MCP `list_entities`). Core's `buildMenu` and `validateMenuTree` hold the rules, `schema_menu_nodes` is the client view, `save_menu_tree()` replaces the whole tree, and a `menu` row in `schema_cache_versions` refreshes only the menu. Admins arrange it at `/admin/menu`. Since v0.81.2, RLS on `metadata.menu_nodes` returns each caller only the nodes their sidebar shows (`menu_visible_tree()`, stubs for hidden entities they can read; admins, menu editors and translators read all), `metadata.menu_nodes:update` (or `is_admin()`) gates the editor and the invoker `save_menu_tree(p_nodes, p_expected_version)`, and a stale version is rejected with `PT409` (HTTP 409; NULL skips the check). Core exports `MAX_MENU_DEPTH`, `MENU_HEADING_KEY` and `menuPlacementAllowed`. Since v0.83.0 dashboards join the menu (`metadata.menu_nodes.dashboard_id`, one place per dashboard): a `dashboard` node (key `dashboard:<id>`, a leaf wherever an entity node may sit) links to one, and a heading may open one with its title (link plus chevron). Both show only to callers that `dashboard_visible()` admits (the first per-caller filter on leaves; a linked heading the caller cannot follow stays a plain heading); `schema_menu_nodes` returns `dashboard_display_name`, NULL when the caller cannot see it. Deleting a dashboard deletes its node or clears the link, changes to a placed dashboard's title, visibility or roles move the menu version, and the app refetches the menu on impersonation, login and logout. Placement is neither access nor selector listing. Since v0.103.0 a node can name the roles that see it (`metadata.menu_node_roles` plus `limit_to_roles`; `set_menu_node_roles()` in SQL, **Visible to** and **Preview as** at `/admin/menu`): a node naming none follows its parent, own roles only narrow, a denied node takes its branch, admins see all, deleting a node's last role leaves it to admins, and `save_menu_tree()` keeps stored roles when `visible_to_roles` is left out. Navigation, never access control (#81, #128). A failed menu load shows Home and a retry notice, never a flat entity list. MCP ignores the menu. Install SQL that wrote the dropped column must upsert a hidden node instead. Every example ships a layout script; see `docs/EXAMPLES.md` (Menu Layouts). See `docs/INTEGRATOR_GUIDE.md` (Menu Configuration) and `docs/notes/MENU_CONFIGURATION_DESIGN.md`.

**Turning Entities Off** (v0.100.0, issue #196): `metadata.entities.is_enabled` (default true), set only through `set_entity_enabled(p_table_name, p_enabled)` (admin JWT or the deployment role; `upsert_entity_metadata()` never writes it, so re-run installs keep the organization's choice). An off entity leaves `schema_entities` (and so `schema_properties`, the menu, MCP and inverse relationships) for everyone but admins and the deployment role, and `has_permission()` returns false for it, its `:notes` and its guided-form step tables unless the caller is admin (no admin bypass: admins still need the grant). Core writes no policy or DDL: the RPC warns (`required_reference`, `view_not_enforced`, `no_row_security`, and `ungated_policy` per permissive policy that never calls `has_permission()`, such as an owner insert policy, which keeps admitting rows) and refuses only a registered dimension (`22023`). Definer code (notifications, payment handlers, iCal, scheduled jobs, the recurring sweep) keeps running; anonymous endpoints check `metadata.entity_enabled()` themselves. `schema_contract_hash()` runs with `civic_os.all_entities = 'on'`, so the hash and generated types include off entities. Admins see an **Off** badge in the sidebar and an Enabled toggle on `/entity-management`; others get one "not available" state on List, Detail, Create and Edit (same as an unknown entity), plain-text FK and M:M values, and an unavailable widget state; MCP marks off entities "(turned off)" for admins; off profile extensions are never required. Known gaps: an FK embed into an off entity follows the target's RLS (null where its read policy calls `has_permission()`, the row where it has no RLS), and `schema_entity_actions` still lists its actions. See `docs/INTEGRATOR_GUIDE.md` (Turning Entities Off) and `docs/notes/ENTITY_ENABLED_DESIGN.md`.

**EHR Outbound Sync** (research and directional design, not scheduled): One-way delivery of instance records into an Electronic Health Record system. Federal rules mandate that certified EHRs support reading data out, not writing in, so every inbound channel depends on a receiving partner agreeing to it. Proposed shape is a transactional outbox of canonical FHIR R4 JSON built in SQL, doubling as the disclosure log, with pluggable transports at the edge (FHIR REST, HL7 v2 via an integration engine, Direct, SFTP). Patient matching, consent, and clinical responsibility are the real cost, not the data format. See `docs/notes/EHR_OUTBOUND_SYNC_DESIGN.md`.

**Payment Type** (`Payment`, v0.13.0+): Stripe-based payment processing via UUID FK to `payments.transactions`. Enable on any entity via `payment_initiation_rpc` in `metadata.entities`. Frontend auto-displays payment badges on List pages and "Pay Now" button on Detail pages. Since v0.90.1 the payment worker sends reserved `civic_os_` metadata keys (transaction, entity, instance via `PAYMENT_INSTANCE_KEY`, a record Detail link built from `SITE_URL`, base and fee cents, refund id) with every PaymentIntent and Refund, built deterministically so the Stripe idempotency keys stay valid on retry; see `docs/INTEGRATOR_GUIDE.md` (Stripe Metadata) and `docs/notes/STRIPE_METADATA_DESIGN.md` (Phase 1 built; integrator keys and stored provider data are later phases). **Payment Events** (v0.93.0): an entity names a handler in `metadata.entities.payment_event_rpc` (`public.<fn>(p_event jsonb)`, set only by the deployment role, `42501` otherwise), which core calls in a subtransaction on `payment_succeeded`, `payment_failed`, `payment_canceled`, `refund_succeeded` and `refund_failed`; a handler error never blocks the payment, is logged and listed in `payment_event_failures`, and stays until a later handled event of the same kind supersedes it (payment events for the payment, refund events for that refund) or an admin dismisses it after a repair by hand (`dismiss_payment_event_failure()`); resolved errors keep their history, listed per payment on `/admin/payments` (Handler errors). Handlers replace hand-written triggers on `payments.transactions` and `payments.refunds` (Mott Park: `34_mpra_payment_event_handler.sql`). `payment_transactions` adds `last_refund_failed`, `last_refund_error` (`payment_refunds:read`) and `entity_event_error` (`payment_transactions:read`); the badge shows a translated "Refund failed" marker with details in a help toggletip on Detail and Edit pages, `/admin/payments` filters on it, MCP appends "refund failed", and the refund's initiator gets the `payment_refund_failed` email. See `docs/INTEGRATOR_GUIDE.md` (Payment Events) and `docs/notes/PAYMENT_EVENTS_DESIGN.md`. See `docs/INTEGRATOR_GUIDE.md` (Payment System section) for complete workflow and `examples/community-center/` for working example.

**Payment Provider Metadata** (directional design, not scheduled): Today Stripe receives only an amount, a currency and a description, and Civic OS stores only the PaymentIntent id and a status. Outbound, every PaymentIntent and Refund would carry reserved `civic_os_*` keys (transaction, entity type and id, instance, base and fee cents), so payout reports join back to records. Integrator keys come from a validated `outbound_metadata` snapshot passed through `create_and_link_payment(p_metadata)`. Inbound, provider-neutral columns (processor fee, net amount, deposit ref, payment method, environment, receipt) plus `payments.disputes` and refunds made in the processor's dashboard would be filled by a neutral webhook event layer that each provider adapter feeds. Stripe metadata identifies a payment; the Accounting Attribution ledger classifies it. See `docs/notes/STRIPE_METADATA_DESIGN.md`.

**Consolidated Worker Architecture**: File storage, thumbnail generation, notification delivery, and user/role provisioning run in a single Go + River microservice with at-least-once delivery, automatic retries, and zero additional infrastructure beyond PostgreSQL. **Payment processing** runs in a separate, optional `payment-worker` service (Stripe webhooks, payment state machine). See `docs/development/GO_MICROSERVICES_GUIDE.md` for complete architecture, `docs/development/FILE_STORAGE.md` for usage guide, and `docs/development/PAYMENT_PROCESSING.md` for payment worker details.

**Geography (GeoPoint / GeoPolygon) Types**: Require a paired `<column_name>_text` computed field returning `ST_AsText()`. Maps auto-switch light/dark tiles based on DaisyUI theme. GeoPolygon (v0.49.0+) adds interactive polygon drawing and multi-polygon display. Map markers carry semantics matching what they do (v0.81.1: display is a named image, edit is mouse-only with the coordinate inputs as the keyboard path, list markers are buttons named by `aria-label`; v0.90.1: marker and cluster names follow a live language switch, and the GeoPoint picker adds "Use map center" with a focus crosshair as its keyboard path, and shows "Use my location" failures inline in a translated `role="alert"` region instead of `alert()`), see `docs/development/ACCESSIBILITY_WCAG.md` (Map Markers). See `docs/development/PROPERTY_TYPE_REFERENCE.md` for computed field pattern and `docs/notes/GEO_POLYGON_DESIGN.md` for polygon architecture.

**DateTime vs DateTimeLocal - Timezone Handling**: `DateTime` (`timestamp`) stores wall-clock time with no conversion; `DateTimeLocal` (`timestamptz`) converts between user's local timezone and UTC. **CRITICAL**: The transformation logic in core's `transformValueForControl()` and `transformValuesForApi()` (`packages/core/src/transform/`), which `recordEditor` calls in create and edit modes, handles these conversions — modifying this code can cause data integrity issues. Recurring series `dtstart` is wall-clock time in the series timezone; `buildSplitSchedule()` in `packages/core/src/transform/series-schedule.ts`, called by `recordEditor`'s `saveWithScope('this_and_future')`, converts for series splits (v0.76.7 fix) — never send a UTC ISO string to a `timestamp` parameter. See `docs/development/DATETIME_HANDLING.md` for details.

**Many-to-Many Relationships**: Auto-detected from junction tables. **CRITICAL**: Junction tables MUST use composite primary keys (NOT surrogate IDs). Supports filtered options (`options_source_rpc`, v0.44.0), search modals (`fk_search_modal`, v0.45.0+), inline positioning (`show_inline`, v0.46.0), and rich junctions with extra columns (v0.51.0+). See `docs/notes/MANY_TO_MANY_DESIGN.md` for implementation details and `docs/INTEGRATOR_GUIDE.md` (M:M sections) for configuration.

**Full-Text Search + Substring Search** (v0.55.2+): Dual search modes via `fulltext_search_column` (tsvector FTS) and `substring_search_column` (ILIKE trigram). Both can be combined for hybrid search. See `docs/INTEGRATOR_GUIDE.md` (Full-Text Search section) and `docs/notes/HYBRID_SEARCH_DESIGN.md` for architecture.

**Phone Search Tokens** (v0.50.1): `phone_search_tokens(phone_number)` pre-computes searchable phone fragments for GIN-indexed tsvector lookup. The `civic_os_users` VIEW uses this automatically. See `docs/INTEGRATOR_GUIDE.md` (Full-Text Search > Phone Number Search section).

**Excel Import/Export**: Bulk data operations on List pages with FK name resolution and validation. **Custom Import Mode** (v0.31.0+) for non-entity imports. **M:M Import** (v0.60.0): Pure junction M:M properties import via comma-separated values with two-phase insert (main rows first, then junction records). Rich junctions and parent-hop M:M excluded. See `docs/development/IMPORT_EXPORT.md` and `docs/INTEGRATOR_GUIDE.md` for specification.

**Multi-Language (i18n)** (v0.57.0+): Framework UI strings and instance metadata render in the user's preferred language, with RTL layout support (v0.64.0). **Admin Translation Management** (v0.62.0+): Page at `/admin/translations` for browsing/editing translations with coverage reports. Since v0.81.1, every translation write (deletes included) moves the `translations` row of `schema_cache_versions`, and open browsers drop every translated cache on their next navigation. Since v0.81.3 the page's own text is translated into the six core locales (keys `admin_translations.*`), and its Excel files keep English column headers so a file exported in one language imports in any other. Since v0.82.2, `metadata.current_locale()` returns one normalized tag (first `Accept-Language` range, every `en-*` as `en`, `es-mx` as `es-MX`), so regional-English browsers take `t()`'s English short-circuit instead of a lookup per string, `t()` compares under `COLLATE "default"` so lookups from `information_schema`-fed views (`"C"` collation) use the translations index (non-English `schema_properties` about 3.1 s → 0.6 s), and the app's locale interceptor, core's `SchemaClient` and the MCP server send `Accept-Language` on every PostgREST request, `en` included, so the browser's language never picks metadata translations under an English UI. See `docs/notes/I18N_DESIGN.md` (Locale Normalization) for architecture and `docs/INTEGRATOR_GUIDE.md` (Multi-Language section) for setup.

**User Profile Extensions** (v0.65.0+): Metadata-driven system for registering tables as user profile extensions via `metadata.user_profile_extensions`. Self-service "My Profile" page (`/profile`) with collapsible sections for core info, notification prefs, and extension data. Profile completion guard blocks navigation when required extensions are missing. Admin integration shows extension status in User Management edit modal. See `docs/notes/USER_PROFILE_EXTENSION_DESIGN.md` for architecture and `docs/INTEGRATOR_GUIDE.md` (User Profile Extensions section) for setup.

**Derived Roles** (v0.101.0, issue #305): Marker roles computed per request in `check_jwt()` from the caller's linked profile extension record, optionally only while its Status column holds given keys. Registered with `add_profile_extension_role()` (admin JWT or deployment role) into `metadata.profile_extension_roles`; `metadata.roles.is_derived`. Never stored in `user_roles`, never synced to Keycloak, never in the token, not assignable or delegable, hidden while impersonating; `get_user_roles()` includes them. Intended for landing dashboards and menus: RLS stays the access control. `schema_cache_versions` gains a per-caller `roles` fingerprint row and its `version` column is text (compare for equality only); the app reloads roles, permissions, menu and dashboards on the next navigation, and the MCP server refreshes its per-user schema. **Permission cache rows** (v0.101.1): the `roles` row hashes all the caller's roles with each role's `updated_at`, which statement-level triggers on `metadata.permission_roles` and `metadata.permissions` (`metadata.touch_roles_for_grants()`) move on every grant change, so grants and revokes reach the holders' open sessions and nobody else's; the `entities` row follows `metadata.entities` only (before, a grant refetched for everyone and a revoke for no one). See `docs/development/SCHEMA_CACHE_VERSIONING.md`, `docs/INTEGRATOR_GUIDE.md` (Derived Roles) and `docs/notes/USER_PROFILE_EXTENSION_DESIGN.md` (Amendment: Derived Roles).

**Record Linking by Verified Email** (v0.95.0, issue #227): Naming a profile extension's email column (an `email_address`, or a domain over it) in `metadata.user_profile_extensions.link_email_column` links its unlinked records to the account with the same verified address (`lower(trim())`, never NULL or empty, never moving a linked record, never a second record per account, ambiguous addresses not linked), at sign-in (`refresh_current_user()` → `metadata.link_records_for_user()`, errors become `WARNING`s) and when a record is saved (per-table `zz_civic_os_record_link_check`/`zz_civic_os_record_link` triggers and a partial unique index on the address). Every link goes through `metadata._set_record_user()`, an ordinary `UPDATE`, so instance triggers fire. `civic_os_users_private.email_verified_at` is stamped from the token's `email_verified` claim on each sign-in, which also syncs a verified address (it was written on first sign-in only); it depends on the realm's Verify email and providers' Trust Email. Saves that would leave two unlinked records with one address, or give an account a second record, are refused with named check errors (`record_link_duplicate_email`, `record_link_account_has_record`). Admins unlink and move links (`unlink_profile_record()`, `move_profile_record()`, from `/profile/:id`), and review `record_link_problems` and `record_link_history` (admin-only views) in User Management; refusals carry `record_link_*` hints the app translates. The profile completion guard waits for the sign-in refresh (`AuthService.userRefreshed`, 5 s fail-open). The linked user column must be nullable and `UNIQUE`. client-intake enables it on `clients.email`. Invitations and account creation from a record follow (v0.96.0, next entry). See `docs/INTEGRATOR_GUIDE.md` (Linking Records by Verified Email), `docs/AUTHENTICATION.md` (Step 5d) and `docs/notes/RECORD_LINKING_DESIGN.md`.

**Record Invitations** (v0.96.0, issue #225): Staff with `update` on a linked table invite the person on a record to sign in, or create their account, without user management rights. `invite_record_person(p_table, p_record_id)` and `provision_record_person()` are `SECURITY INVOKER` (RLS picks the reachable records) over definer halves in `metadata`, called from entity actions or triggers; outcomes return `{success, status, message}` with translated messages, and only permission (`42501`), a hidden record (`P0002`) and an unlinked table (`22023`) raise. An invitation emails a single-use link (template `record_invitation`, SHA-256 of the token in `metadata.record_invitations`, `record_invite_ttl_days` default 14) to `/invite/:token`, where one Continue button opens Keycloak's sign-in page (social providers, password, register) and `accept_record_invitation()` links the record to whoever accepts, without comparing addresses; an address change, another link or a delete cancels it, and `public.record_invitations` shows state (never the token) to admins, the inviter and editors who can read the record. The create path needs `link_first_name_column`/`link_last_name_column` on the extension, provisions a plain `user` account, and the worker calls `metadata.link_provisioned_record()` once it exists; a verified account with the address and no record links at once on either path. Links staff make (a record write that links, or an invite or create that links at once) email the account "Your profile has been updated" (template `record_linked`, naming the record's address and linking to `/profile`, `metadata._record_link_notify()`); sign-in, accept and the provisioning callback send nothing, and a missing template sends nothing. The email worker marks failed sends through `metadata.record_invitation_send_failed()`. The List page import sends `X-Civic-OS-Import: 1` (core `bulkInsert`), which triggers check with `metadata.is_bulk_import()` to skip inviting imported rows. client-intake adds Invite to Sign In and Create Account actions. See `docs/INTEGRATOR_GUIDE.md` (Inviting a Person from Their Record) and `docs/notes/RECORD_LINKING_DESIGN.md` (Part 2, Amendment).

**PWA Support** (v0.69.0+): Optional thin PWA via `PWA_ENABLED` Docker env var (default: false). App shell caching only (no API data caching). Features offline banner, install prompt (first-visit + Settings), and auto-update toast. Dynamic `<meta name="theme-color">` syncs with DaisyUI theme via ThemeService. See `docs/notes/PWA_DESIGN.md` for architecture.

**Maintenance Mode** (v0.76.0+): Two modes (`readonly`, `full`) toggled via `MAINTENANCE_MODE` env var. Enforced at API level in `check_jwt()` via PostgREST GUC. Frontend detects via response headers (instant) and `/maintenance.json` polling (30s for idle users). MCP server detects via 503+PT503 responses and returns LLM-friendly tool error messages. Admin bypass via `is_admin()`. Workers pause when maintenance is active. See `docs/notes/MAINTENANCE_MODE_DESIGN.md` for architecture and `docs/INTEGRATOR_GUIDE.md` (Maintenance Mode section) for operator guide.

## Custom Dashboards

**Status**: Phase 2 complete, plus calendar widgets and chart widgets (grouped bar, v0.61.0). Since v0.77.1, grid columns use `minmax(0, 1fr)` and widget cells `min-width: 0`, so a wide widget (nav row, table) shrinks or scrolls inside its card instead of pushing the layout past a phone screen, and the `dashboard_navigation` widget takes a `size` config. Since v0.99.0 the `stat_card` widget is built (below).

**Role Visibility** (v0.80.3): `metadata.dashboard_roles` rows only grant; `is_public = false` is the only restriction (`show` lets a role see a non-public dashboard, `default` also sets its landing dashboard). One rule, `metadata.dashboard_visible()` (admin, creator, `is_public`, or a row for one of the caller's `get_user_roles()` roles), serves `get_dashboards()`, `get_dashboard()`, `get_user_default_dashboard()` (which ends with a first-visible fallback) and RLS on dashboards and widgets. `set_dashboard_roles()` is admin only and writes defaults through the deprecated `dashboard_role_defaults`, which is synced one way into the new table. The selector refetches and the dashboard page reloads on impersonation and login changes. See `docs/INTEGRATOR_GUIDE.md` (Dashboard System) and `docs/notes/DASHBOARD_DESIGN.md`.

**Unlisted Dashboards** (v0.82.0): `metadata.dashboards.show_in_selector = false` leaves a dashboard out of the selector without changing who can open it (direct link, navigation widgets, landing). `get_dashboards()` still returns it with the flag and the selector filters, so the button can name it. Landing tiers 1-3 may return one; the tier 4 fallback prefers listed dashboards. The selector names the open dashboard from the router state (it sits outside the routed outlet), so a dashboard reached by link is named and checked. Not access control: use `is_public` and `dashboard_roles`. StoryMap lists only chapter 1. Every `metadata.dashboards` column except `description`, `created_by` and `dashboard_key` is `NOT NULL`, matching core's `Dashboard` type. See `docs/INTEGRATOR_GUIDE.md` (Unlisted dashboards) and `docs/notes/DASHBOARD_DESIGN.md` (Amendment).

**Dashboard Keys** (v0.104.0, issue #318): `metadata.dashboards.dashboard_key` (unique, nullable, `^[a-z][a-z0-9_]*$`, at most 63 characters, write-once: `22023` on change or clear) is how install scripts find a dashboard, since ids differ per instance and admins rename dashboards. Upsert on the key and replace the widgets; new widget ids drop translated widget titles. Routes, `menu_nodes` and `dashboard_roles` still store ids, the app never shows the key, and deleting a dashboard frees its key with no record kept, so a re-run recreates it. Every example ships a `*_dashboard_keys.sql`. See `docs/INTEGRATOR_GUIDE.md` (Dashboard keys) and `docs/notes/DASHBOARD_DESIGN.md` (Amendment: Dashboard Keys).

The home page (`/`) displays configurable dashboards with extensible widget types. Dashboard selector in navbar switches between available dashboards.

**Configuration**: Create dashboards via SQL INSERT into `metadata.dashboards` and `metadata.dashboard_widgets`. Requires `created_by = current_user_id()` for ownership. Widget types use registry pattern. See `docs/development/DASHBOARD_WIDGETS.md` for complete widget type reference, filter operators, and troubleshooting. See `docs/INTEGRATOR_GUIDE.md` for SQL examples and `docs/notes/DASHBOARD_DESIGN.md` for architecture.

**Key Filters** (v0.80.0): `filtered_list`, `map`, `chart` and `calendar` widgets filter a Status or Category column by key (`<column>.status_key`, `<column>.category_key`; `eq`, `neq`, `not.eq`, `in`, `not.in`), resolved to ids through core's cached values, which `schema_cache_versions` invalidates. Widget effects start their load in `untracked()` and cancel it on re-run or destroy, so each widget sends one request per load (Development Patterns section). See `docs/development/DASHBOARD_WIDGETS.md` and `docs/notes/DASHBOARD_DESIGN.md`.

**Widget Empty States and "See more"** (v0.80.2): `filtered_list` widgets say "Nothing to show" when empty (or an integrator `config.emptyMessage`, translated by `translate_widget_config()` and, since v0.81.3, listed with its English default at `/admin/translations`), fetch `limit + 1` rows and show a translated "See more" link to the list page (resolved filters as ids; sort only when `orderBy` is a list column, since the list ignores any other) when the extra row exists; `config.showSeeMore: false` opts out. A filter the URL cannot carry (an `in` item with a reserved character) hides the link rather than open a wider list. Every widget's generic load-failure and empty string is translated. See `docs/development/DASHBOARD_WIDGETS.md` (Empty State and "See more") and `docs/notes/DASHBOARD_DESIGN.md` (Amendment).

**Stat Card** (v0.99.0, issue #279): `stat_card` shows one number from a registered report (`config.report`, with optional `measure`, `bucket`, `period`, `comparison`, `pins` and `label` overrides of the registry's defaults): the value with its unit and period name, and a comparison badge colored by the measure's `trend`. Core plans it (`planStatCard`, `statCardQuery`, `pickStatCardCells`, `compareStatCardCells`, `formatReportValue`): one `rpc/report_periods` call and one VIEW read pinning every grain column, refreshed by `refresh_interval_seconds`. A `money`-format measure is read as `<column>::numeric` (a PostgreSQL `money` column arrives as text) and shown in US dollars unless `unit_label` is another ISO 4217 code or a plain label (since v0.102.1, issue #313). A report, measure or column the registry no longer has shows a translated "no longer in this report" state, a suppressed cell "Too few to show", and a dropped pin key is ignored with a console warning. Not built: the link to a List page, threshold colors and the chart widget's `report` key. See `docs/development/DASHBOARD_WIDGETS.md` (StatCardWidgetConfig) and `docs/notes/DASHBOARD_DESIGN.md` (Amendment: stat card).

**Widget Config Validation** (research and directional design, not scheduled): Enforce a schema on `metadata.dashboard_widgets.config` so misspelled or misplaced keys stop failing silently. Proposed shape is one JSON Schema per widget type in `@civic-os/core`, a PL/pgSQL subset validator behind a warn-then-enforce trigger, an issues view for existing instances, and no rewriting of stored configs. See `docs/notes/WIDGET_CONFIG_VALIDATION_DESIGN.md`.

## Development Commands

**Daily Development:**
```bash
npm start                          # Start dev server (http://localhost:4200)
npm run watch                      # Build in watch mode
```

**Testing:**
```bash
npm run test:headless              # Run once and exit (RECOMMENDED - use this!)
npm test -- --no-watch             # Run all tests without watch mode
npm test -- --no-watch --include='**/schema.service.spec.ts'  # Run specific file
```

**CRITICAL**: Always use `--no-watch` or `npm run test:headless` when running tests as Claude Code. Watch mode keeps the process running indefinitely, which blocks the tool and wastes resources. The `test:headless` script is specifically configured to run once and exit cleanly.

**EFFICIENT DEBUGGING**: When debugging test failures, save output to a file for quick searching:
```bash
npm run test:headless 2>&1 | tee /tmp/test-output.txt  # Run tests, save output
grep "FAILED" /tmp/test-output.txt                      # Find all failures
grep -B 5 -A 10 "FAILED" /tmp/test-output.txt          # Get failure context
```
This avoids re-running the full test suite (30+ seconds) when investigating multiple failures.

See `docs/development/TESTING.md` for comprehensive testing guidelines, best practices, and troubleshooting.

**Functional tests** (`tests/functional/`): Bash scripts that test migrations, RLS policies, and PostgREST integration against a live database. Key rules: never modify schema in test scripts (use migrations), create dummy files for uploads, and clean up FK references before deleting records. See `docs/notes/ADMIN_PAGE_PITFALLS.md` (Functional Testing section).

**Full-stack run** (`.github/workflows/nightly.yml`, nightly and on PRs): integrity suites plus the full-stack functional tests on pothole and community-center, `--compare` on four examples, the async leak probe and the raw golden capture check (`capture-all.sh --check`) on all 8 examples, on every PR (docs-only PRs skip the stack jobs; a new push cancels the run in progress) and every night; failing nights land in one `nightly-failure` issue. Core's coverage thresholds (97/95/99/98) fail `test:packages`. See `docs/development/TESTING.md` (Full-stack run, Coverage Guidelines).

**⚠️ MANDATORY**: Run `npm run test:headless` before staging/committing — see Git Commit Guidelines below.

**Building:**
```bash
npm run build                      # Production build
```

**SDK packages** (`packages/core`, `packages/cli`): `build:packages`, `test:packages`, `check:packages`, `check:dogfood`, `api:report` / `api:check`, `test:sdk-consumer`, `golden:codegen` / `golden:codegen:check`. See `docs/development/SDK_PACKAGES.md` for what each runs.

**Code Generation:**
```bash
ng generate component components/component-name
ng generate service services/service-name
ng generate component pages/page-name --type=page  # Use "page" suffix by convention
```

**Mock Data Generation:**
```bash
npm run generate pothole              # Generate for Pot Hole example
npm run generate pothole -- --sql     # SQL file only
npm run generate community-center     # Generate for Community Center example
```

Validation-aware (respects `metadata.validations`). Each example has its own `mock-data-config.json`. Generate AFTER `docker-compose up`, one example at a time. See `docs/EXAMPLES.md` for example comparison.

## Database Setup

Docker Compose runs PostgreSQL 17 with PostGIS 3.7 and PostgREST locally with Keycloak authentication. The development environment uses **Sqitch migrations** (same as production) to set up the core Civic OS schema, ensuring dev/prod parity.

**Migration Flow**: On first `docker-compose up`, the Postgres container runs Sqitch migrations then example-specific init scripts automatically. See `postgres/migrations/README.md` for architecture details.

**Important**: Schema changes should be made via migrations (see Database Migrations section below). To apply new migrations, recreate the database (`docker-compose down -v && docker-compose up -d`) or run migrations manually via the migrations container.

**PostgREST + Keycloak JWK**: PostgREST uses a custom Docker image (`docker/postgrest/Dockerfile`) that automatically fetches Keycloak's JWKS on startup — no manual steps needed. PostgREST depends on `keycloak: service_healthy` so the signing keys are available when the entrypoint runs. Just `docker compose up -d --build`.

**PostgreSQL Image** (v0.91.0): `docker/dev-postgres` and CI build on `postgis/postgis:17-3.7` (PostgreSQL 17.12, Debian 13) and `docker-compose.prod.yml` uses `17-3.7-alpine`, for the CVE-2026-6460 fix; the `17-3.5` tags are frozen at 17.5. An existing volume keeps working but needs `postgis.postgis_extensions_upgrade()` in each database and, on the Debian image only (glibc 2.31 → 2.41), `REINDEX DATABASE` plus `REFRESH COLLATION VERSION` in each connectable database. Managed databases get the binaries from the provider but not the extension update. See `docs/notes/CVE_2026_6460_RESPONSE.md` (Upgrading an Existing Database).

**PostGIS**: Installed in dedicated `postgis` schema (not `public`) to keep the public schema clean. Functions accessible via `search_path`. Use schema-qualified references: `postgis.geography(Point, 4326)` and `postgis.ST_AsText()`.

## Database Migrations

Civic OS uses **Sqitch** for versioned database schema migrations in both development and production, ensuring dev/prod parity. Migrations use `vX-Y-Z-note` naming and include deploy/revert/verify scripts.

**Quick Commands:**

```bash
# Create new migration scaffolding
sqitch add v0-66-0-add_feature --requires v0-65-1-auth-route-translations -n "Add feature X"

# Test locally
sqitch deploy dev --verify
sqitch revert dev --to @HEAD^  # Rollback
sqitch deploy dev --verify      # Re-deploy

# Deploy to production (using versioned container)
./scripts/migrate-production.sh latest $DATABASE_URL
```

Use templates in `postgres/migrations/templates/` as starting points for common operations (`add_metadata_table`, `add_rpc_function`, `add_domain`, `modify_metadata_view`). **Migrations change schema shape, never instance content** — never UPDATE/replace dashboard widgets, display names, translations, or other metadata rows that integrators customize per deployment. See `postgres/migrations/README.md` for comprehensive documentation and the "Instance-Specific Data Is Off-Limits" policy.

**View Security** (v0.76.9+): Public VIEWs over RLS-protected tables must set `security_invoker = true` (views are owned by a superuser, so otherwise they ignore RLS on the base table). `CREATE OR REPLACE VIEW` and `DROP` + `CREATE` reset view options, so re-creating a view must repeat `WITH (security_invoker = true)`. Where the base schema is unreachable by API roles (`payment_transactions`, `payment_refunds`), the view filters per caller in its own body with `security_barrier`. CI runs `tests/functional/view-security-guard-test.sh` (allowlist of deliberate definer views) and `tests/functional/v0-76-9-view-rls-test.sh`. Since v0.80.1, the nightly also runs the guard against each example database, with that example's `view-security-allowlist.txt`, so example report views must be invoker too. See `docs/development/PERMISSIONS_MODEL.md` (Anti-Patterns).

**Function Security** (v0.76.5+): All non-anonymous functions have PUBLIC EXECUTE revoked; `ALTER DEFAULT PRIVILEGES` prevents regression. New migrations must `REVOKE EXECUTE ... FROM PUBLIC` (not `FROM web_anon`, which is a no-op). SECURITY DEFINER functions must include in-body authorization guards. See `docs/notes/SECURITY_DEFINER_AUDIT_2026-10.md` for the full audit, `docs/INTEGRATOR_GUIDE.md` (Securing RPC Functions) for the integrator rules, and `postgres/migrations/templates/add_rpc_function.sql` for the corrected template.

**Database Privileges** (v0.91.0): Core revokes `TEMPORARY` on the Civic OS database from `PUBLIC` (CVE-2026-6460 hardening; the fix, PostgreSQL 17.12, is the image change above), so only the owner and superusers create temporary objects. The deploy fails with a hint when the deploying role cannot revoke it, and prints a notice naming other databases where `PUBLIC` still holds it, for the operator to revoke. Never grant `TEMPORARY` back to `PUBLIC`, an API role or a read-only role. CI runs `tests/functional/v0-91-0-revoke-public-temp-test.sh`. See `docs/notes/CVE_2026_6460_RESPONSE.md`.

**Future Direction**: Declarative schema management deferred to v1.0 milestone. See `docs/notes/DECLARATIVE_SCHEMA_MANAGEMENT.md`.

## Production Deployment & Containerization

Civic OS provides production-ready Docker containers (frontend, postgrest, migrations) with runtime configuration via environment variables. Containers are versioned and multi-architecture (amd64, arm64), automatically built and published to GitHub Container Registry.

**Runtime Configuration**: Use semantic helper functions (`getPostgrestUrl()`, `getKeycloakConfig()`, etc.) from `src/app/config/runtime.ts`. **CRITICAL**: Never import `environment.postgrestUrl` directly - helpers enable runtime configuration in production. Since v0.80.1, `docker/frontend/docker-entrypoint.sh` escapes every value for its sink (JS, JSON, HTML, sed) and refuses CSP URLs with unsafe characters; `tests/functional/frontend-entrypoint-test.sh` covers it under GNU and busybox.

See `docs/deployment/PRODUCTION.md` for complete deployment guide, `docker/README.md` for container documentation, and `docker-compose.prod.yml` for deployment example. For single-VPS deployments (DigitalOcean, etc.), see `infrastructure/vps/README.md` for Caddy + docker-rollout setup with zero-downtime updates.

**LLM Release Notes**: GitHub Releases are generated by Claude Sonnet 5.5 through DigitalOcean serverless inference (`/v1/messages`, Anthropic Messages format, `DO_INFERENCE_KEY` model access key). The workflow collects doc diffs, migration SQL, source diffs, and commit subjects as context, and falls back to a commit list with a `::warning::` when the key is missing or the call does not end in `end_turn`. See `docs/development/RELEASE_NOTES_SETUP.md` for setup.

## MCP Server

**MCP Server**: Semantic API adapter over PostgREST for LLM integration via Model Context Protocol. Provides 12 tools and 2 resources with display-name resolution, comprehensive error handling, and JWT auth + RLS. See `tools/mcp-server/README.md` for setup and `docs/notes/MCP_SERVER_DESIGN.md` for architecture.

**Transport** (v0.72.1+): Supports stdio (default for CLI) and HTTP Streamable (default in Docker via `MCP_TRANSPORT=http`). Per-request auth with self-contained OAuth discovery via `KEYCLOAK_URL`/`KEYCLOAK_REALM` env vars. Deploy behind Caddy with `handle_path /_/mcp/*`. See `docs/AUTHENTICATION.md` (Step 9) for full OAuth setup and `docs/notes/MCP_OAUTH_COMPATIBILITY_GUIDE.md` for spec compliance.

**Instance Context**: `MCP_SERVER_INSTRUCTIONS` env var (or `--instructions` CLI flag) prepends deployer-defined context before the generic usage instructions sent to LLM clients. Also prepended to the `civicos://schema/overview` resource. See `docs/notes/MCP_SERVER_DESIGN.md` (Instance Context section).

**Key modules**: `postgrest-client.ts` (typed HTTP client), `schema-cache.ts` (version-based refresh), `name-resolver.ts` (display name → identifier), `select-builder.ts` (PostgREST FK embedding), `http.ts` (HTTP server, Bearer extraction, OAuth metadata). Bun-based Docker container at `docker/mcp-server/Dockerfile` (~97 MB image, ~30 MB RAM).

**Action Condition Evaluation**: Dot-notation visibility/enabled conditions on actions (e.g., `status_id.status_key`). See `docs/notes/MCP_SERVER_DESIGN.md` (Action Condition Evaluation section).

**Name Resolution Paths**: Status/Category use entity_type-scoped lookups; FK columns use async PostgREST queries. See `docs/notes/MCP_SERVER_DESIGN.md` (Name Resolution Paths section).

**Instance Management MCP** (design, not scheduled): Structured, validated operations for configuring metadata, evolving schema, and scaffolding logic in an instance, layered by risk with no LLM inside the server; complements the data MCP server. See `docs/notes/INSTANCE_MANAGEMENT_MCP_DESIGN.md`.

**Development**: `cd tools/mcp-server && npm install && npm run build && npm test` (vitest). Core is `file:`-linked and its own dependencies are never installed through the link, so run `npm ci -w packages/core` at the root first, and declare each core runtime dependency (`rrule`, v0.89.0) in the MCP manifest with core's range (`check:docker-workspaces` enforces it). Full-stack integration tests: `cd tools/mcp-server/tests/integration && ./run-tests.sh --ci` (real PostgreSQL + PostgREST + Keycloak).

## PostgREST Integration

All API calls use PostgREST conventions (select, filter, order, embed). `SchemaService.propertyToSelectString()` builds PostgREST-compatible select strings for foreign keys and user references. See `docs/INTEGRATOR_GUIDE.md` for query patterns.

**PostgREST Version** (v0.73.0+): PostgREST v16.2. Upgraded from custom Docker image (`docker/postgrest/Dockerfile`). Admin server healthchecks on port 3001 in all production compose files. See `docs/development/POSTGREST_UPGRADE_RUNBOOK.md` for the upgrade verification procedure and `tests/functional/postgrest-api-regression-test.sh` for the API regression test.

**API Testing with JWTs**: Get real tokens from the example Keycloak via the password grant (test users `testuser`/`testeditor`/`testmanager`/`testadmin`) to test RLS policies and permissions; PostgREST validates Keycloak's JWKS, so self-signed tokens are rejected. See `docs/development/TESTING.md` (PostgREST API Testing section) for the recipe.

## Built-in PostgreSQL Functions

Civic OS provides helper functions for JWT data extraction (`current_user_id()`, `current_user_email()`), RBAC checks (`has_permission()`, `is_admin()`), programmatic metadata configuration (`upsert_entity_metadata()`, `set_role_permission()`), and causal binding registration (`add_status_transition()`, `add_property_change_trigger()`). See `docs/INTEGRATOR_GUIDE.md` for complete function reference with parameters and examples.

## Authentication & RBAC

**Keycloak Authentication**: See `docs/AUTHENTICATION.md` for complete setup instructions. Local dev: `http://localhost:8082` (admin/admin), realm `civic-os-dev`, client `civic-os-dev-client`. Test users: `testuser`, `testeditor`, `testmanager`, `testadmin` (password = username). All example docker-compose files include a pre-configured Keycloak service.

**Session Safety Net** (v0.90.2): `authErrorInterceptor` sends a signed-in user to log in again on a PostgREST 401 (expired token after sleep, or a request sent without one), but not on a `42501` for a request that carried a token: PostgREST sends permission refusals as 401 because Keycloak tokens carry no `role` claim (`check_jwt()` sets the role), and core shows them as a permission error (issue #211). See `docs/AUTHENTICATION.md` (How Civic OS Handles This).

**Custom Login Theme** (v0.75.0+): Social-first login layout via custom Keycloak theme (`civic-os`). Shows social login buttons prominently with email/password below. Hides password form when `loginWithEmailAllowed` is off. See `docs/AUTHENTICATION.md` (Custom Login Theme section). Theme files in `docker/keycloak/themes/civic-os/`.

**Permissions Model** (v0.48.0+): Three-layer access control (database GRANTs → RBAC → RLS ownership). Database-driven RBAC via `metadata.roles`, `metadata.permissions`, and `metadata.permission_roles` with `role_key`-based lookups. Sidebar visibility is controlled by the menu tree (`metadata.menu_nodes`, v0.81.0), not `read` permission. Frontend does NOT gate data rendering on `entity.select` — RLS alone controls row visibility. `has_permission()` has no admin bypass and admin never inherits from `user` (revoking from `user` also strips admin unless admin holds it directly; the Permissions page warns), so management surfaces always admit `is_admin()` (v0.80.2). See `docs/development/PERMISSIONS_MODEL.md` for complete architecture and anti-patterns.

**Default Roles** (by `role_key`): `anonymous` (unauthenticated), `user` (authenticated), `editor` (create/edit), `manager` (manage records), `admin` (full access + permissions UI)

**Admin Features** (require `admin` role):
- **Permissions Page** (`/permissions`) - Role-based permissions and role delegation (v0.31.0+)
- **User Management** (`/admin/users`) - User provisioning, role assignment, bulk import (v0.31.0+). See `docs/INTEGRATOR_GUIDE.md` (User Provisioning section).
- **Entities** (`/entity-management`) / **Properties** (`/property-management`) - Customize display names, ordering, column config
- **Menu** (`/admin/menu`, v0.81.0) - Arrange the sidebar tree: headings, nesting, hiding, labels
- **Schema Editor** (`/schema-editor`) - Visual ERD with auto-layout and relationship inspection
- **File Admin** (`/admin/files`, v0.39.0+) / **Gallery Admin** (`/admin/galleries`, v0.47.0+)
- **Status Admin** (`/admin/statuses`, v0.40.0+) / **Category Admin** (`/admin/categories`, v0.40.0+)
- **Translation Admin** (`/admin/translations`, v0.62.0+) - Visible when `supportedLocales` has 2+ entries
- **Role Impersonation** (Settings modal) - Test RLS as different roles. `refresh_current_user()` excluded to prevent role sync poisoning (v0.41.2 fix). See `docs/AUTHENTICATION.md` (Role Impersonation section).

**Role Delegation** (v0.31.0+): Admin-configurable matrix controlling which roles can assign/revoke which other roles. Configured via "Role Delegation" tab on Permissions page. Uses `metadata.role_can_manage` table. The `anonymous` role is excluded from delegation (framework-only permission role). See `docs/INTEGRATOR_GUIDE.md` (Role Delegation section) for details.

**Admin Page Architecture**: Admin pages use read-only VIEWs + RPCs (not INSTEAD OF triggers). **Before building a new admin page**, read `docs/notes/ADMIN_PAGE_PITFALLS.md` for common mistakes.

**Keycloak Service Account** (v0.31.0+): The consolidated worker uses a `civic-os-service-account` client (client credentials flow) for Keycloak API access. This enables user provisioning (creating Keycloak users) and role sync (creating/deleting realm roles). See `docs/AUTHENTICATION.md` (Step 8) for setup.

**Troubleshooting RBAC**: See `docs/TROUBLESHOOTING.md` for debugging JWT roles and permissions issues.

## Common Patterns

### Instance Design Checklists

Two checklists for reviewing new instance designs, derived from NEH post-design corrections. Use `/design-review` skill to scan a design doc against both checklists automatically.

- `docs/INSTANCE_DESIGN_UX_CHECKLIST.md` — Interface/flow concerns (workflows, field visibility, dropdowns, entity groups)
- `docs/INSTANCE_DESIGN_SCHEMA_CHECKLIST.md` — Schema/SQL concerns (entity architecture, column design, triggers, scaling, permissions)

### Adding a New Entity to the UI

Create table → grant permissions (`web_anon` for public, `authenticated` for CRUD) → navigate to `/view/your_table_name`. Optionally customize via `metadata.entities`/`metadata.properties`. See `docs/INTEGRATOR_GUIDE.md` for full walkthrough.

**IMPORTANT: Create indexes on all foreign key columns** — PostgreSQL does NOT auto-index FKs, and inverse relationships on Detail pages require them to avoid full table scans.

### Custom Property Display

Override property metadata in `metadata.properties` to customize UI: `display_name`, `sort_order`, `column_width` (1=half, 2=full), `sortable`, `filterable`, `show_on_list/create/edit/detail`. Use Properties Management page (`/property-management`) or SQL. Equal `sort_order` values order by column name (v0.77.3, core's `compareBySortOrder`; never sort properties locally). See `docs/INTEGRATOR_GUIDE.md` for examples and `docs/development/SCHEMA_SERVICE_ARCHITECTURE.md` (Property Order).

### Handling New Property Types
1. Add new type to `EntityPropertyType` enum
2. Update `SchemaService.getPropertyType()` to detect the type
3. Add rendering logic to `DisplayPropertyComponent`
4. Add input control to `EditPropertyComponent`
5. **Update Schema Assistant prompts**: If the new type should be available to LLM-generated schemas, add it to `tools/schema-assistant/prompts/system.md` (Custom Domains / type list) and update few-shot examples if relevant

### Metadata Tables Reference

Key tables: `metadata.entities`, `metadata.properties`, `metadata.validations`, `metadata.constraint_messages`, `metadata.roles`, `metadata.permissions`, `metadata.dashboards`, `metadata.dashboard_widgets`, `metadata.status_transitions`, `metadata.property_change_triggers`. See `docs/INTEGRATOR_GUIDE.md` for complete field descriptions and configuration patterns.

**LLM Schema Assistant**: CLI tool that generates Civic OS schema SQL from natural language using LLM providers (Anthropic, OpenAI, OpenRouter). Includes safety validator (whitelist/blacklist/review-tier), context assembly from PostgREST schema state, and cost tracking. See `docs/notes/LLM_SCHEMA_ASSISTANT_DESIGN.md` for full architecture and `tools/schema-assistant/` for implementation. **Maintenance note**: When modifying metadata table structures, the Integrator Guide, or adding new property types, the Schema Assistant's system prompt (`tools/schema-assistant/prompts/system.md`) and few-shot examples (`tools/schema-assistant/prompts/examples/`) must be updated to match.

**Deterministic Schema SDK** (planned): Research found 65% of schema operations (32/49) are fully parameterizable — structured inputs produce guaranteed-correct SQL without LLM involvement. The Migration-First SDK will generate complete deploy/revert SQL migration scripts from TypeScript, shifting the LLM's role from SQL generator to parameter extractor. See `docs/notes/DETERMINISTIC_SCHEMA_SDK_DESIGN.md` for architecture and phased plan.

### Creating Records with Pre-filled Fields (Query Param Pattern)

CreatePage supports pre-filling form fields via query parameters (e.g., `/create/appointments?resource_id=5`). Use `DetailPage.navigateToCreateRelated()` to link from Detail pages. The page passes its query params to `recordEditor` as the create `prefill` option, which applies them after form build, only to empty fields, through the form store.

### Form Validation

Civic OS provides **dual enforcement** validation: frontend via `metadata.validations` for UX and backend CHECK constraints for security. `SchemaService.getFormValidatorsForProperty()` maps rules to Angular validators; `ErrorService.parseToHuman()` translates constraint errors to friendly messages (since v0.85.0 the `constraint_messages` view translates them through `metadata.t()`, source type `constraint_message`, and triggers can raise named check errors the same way). See `docs/INTEGRATOR_GUIDE.md` (Validation System section) for supported types and SQL patterns. Future: `docs/development/ADVANCED_VALIDATION.md`.

### Notification System

**Notification System** (v0.11.0+ email, v0.35.0+ SMS): Multi-channel notifications via database templates and River-based Go worker. See `docs/development/NOTIFICATIONS.md` for architecture and `docs/INTEGRATOR_GUIDE.md` (Notification System section) for SQL examples.

### Application Analytics

**Application Analytics** (v0.26.0+): Matomo integration via `AnalyticsService`. HTTP error tracking interceptor, auth events, CRUD operation tracking, and list page view tracking with filter/search context. See `docs/development/ANALYTICS_TRACKING.md` for event conventions and implementation guide.

### Visual Diagramming with JointJS

**Reference Implementation**: Schema Editor (`/schema-editor`). Use this pattern when building visual editors or workflow designers. See `docs/development/JOINTJS_INTEGRATION.md` for integration guide and `docs/notes/SCHEMA_EDITOR_DESIGN.md` for design details.

## Angular 22 Critical Patterns

**IMPORTANT**: Use Signals for reactive component state and `OnPush` change detection on all components. These ensure proper change detection with zoneless architecture and `@if`/`@for` control flow.

See `docs/development/ANGULAR.md` for code examples, the OnPush + async pipe pattern, and reference implementations.

**Multi-phase data loading**: For pages that load data in stages, use multiple `effect()` instances where each reads signals written by the prior effect. Do NOT chain imperative method calls. See `docs/notes/ADMIN_PAGE_PITFALLS.md` for the pattern.

## Styling

- **Tailwind CSS** for utility classes
- **DaisyUI 5** component library — all 35 built-in themes enabled. Default: `corporate`. Configurable per deployment via `DEFAULT_THEME` Docker env var. Users choose their theme in Settings > Colors.
- Theme constants in `src/app/constants/themes.ts` — recommended list, auto-detection, label helper
- `ThemeService` toggles `theme-light`/`theme-dark` CSS classes on `<html>` for scalable light/dark selectors (used by Prism.js in `src/styles.css`)
- Global styles in `src/styles.css`

**IMPORTANT: This project uses DaisyUI 5, not DaisyUI 4.** Many class names changed between versions. See `docs/development/ANGULAR.md` (DaisyUI 5 Migration section) for the full v4→v5 mapping table. Always verify class names against the [DaisyUI 5 documentation](https://daisyui.com/components/).

**CRITICAL: `not-prose` for sensitive components.** All CRUD pages wrap content in `<div class="prose">`. Tailwind Typography applies styles to bare HTML elements (`img`, `video`, `table`, `hr`, headings, etc.) — any component that dynamically creates these elements (maps, diagrams, rich editors, canvas libraries) **must** add `not-prose` to its outermost wrapper div. Without it, elements like Leaflet tile `<img>` tags get `margin: 2em 0` which causes subtle visual bugs. See `docs/notes/MAP_SHIFT_INVESTIGATION.md` for the full story.

**CRITICAL: Always use CSS logical properties for direction.** Never use physical direction classes (`ml-`, `mr-`, `pl-`, `pr-`, `left-`, `right-`, `text-left`, `text-right`). Always use logical equivalents (`ms-`, `me-`, `ps-`, `pe-`, `start-`, `end-`, `text-start`, `text-end`). Same applies in component CSS files (`margin-inline-start` not `margin-left`, etc.). This ensures RTL languages render correctly. See `docs/development/ANGULAR.md` (RTL Support section) for the complete mapping table.

## TypeScript Configuration

- Strict mode enabled
- `experimentalDecorators: true` for Angular decorators
- Target: ES2022
- Module resolution: bundler

## Documentation Conventions

When creating new documentation files, follow this structure:

- **Root level** (reserved): `README.md`, `CLAUDE.md`, `LICENSE` only
- **`docs/`** — User-facing documentation (setup guides, troubleshooting)
- **`docs/development/`** — Developer-specific guides (Angular, testing, etc.)
- **`docs/notes/`** — Historical notes, bug postmortems, research, design docs
- **Never** create markdown files in the root directory (except README.md and CLAUDE.md)

**Docs over auto-memory — always.** Auto-memory only lives on one machine and is invisible to contributors. `docs/` files are checked into Git, portable, and permanent. Heavily favor `docs/` for anything of lasting value. Auto-memory is only for quick operational reminders (commands, env quirks).

**Documentation is a feature.** Every feature ships with documentation updates targeting three audiences:
1. **`CLAUDE.md`** — AI-readable index so Claude Code understands the feature in future sessions
2. **`docs/INTEGRATOR_GUIDE.md`** — Human integrators: SQL configuration, examples, behavior
3. **`docs/notes/<FEATURE>_DESIGN.md`** — Future contributors: architecture, decisions, tradeoffs

Keep all three fresh with every feature. Stale docs are worse than no docs.

**Roadmap lists capabilities; GitHub issues track work.** `docs/ROADMAP.md` names what Civic OS does or will do, at the level an integrator would recognize, with the version that shipped it; tasks, bugs, edge cases and follow-ups go in GitHub issues only. A planned capability links its design doc and tracking issue. See the "How to Read and Edit This Page" section of `docs/ROADMAP.md`.

**i18n is a feature requirement.** Any feature adding user-visible strings must ship with translations. See `docs/notes/I18N_DESIGN.md` (New Feature i18n Checklist) for the required steps.

**Accessibility is a feature requirement.** New user-facing features must pass the ESLint `@angular-eslint/template` a11y rules (`npm run lint`, enforced in CI via `.github/workflows/accessibility.yml`) — no bare `(click)` on non-interactive elements, use native `<button>`/`<a routerLink>`, associate labels, add translated `aria-label`s (via the translate pipe under the `a11y.` key prefix), and mark decorative icons `aria-hidden`. Keyboard- and screen-reader-verify any new interactive UI. **Badge contrast**: All DaisyUI badges with semantic color variants (`badge-primary`, `badge-success`, etc.) **must** use the `appContrastText` directive (`src/app/directives/contrast-text.directive.ts`) for WCAG AA text contrast across all 35 themes. See `docs/development/ACCESSIBILITY_WCAG.md` (Badge Text Contrast section) and `docs/notes/ACCESSIBILITY_AUDIT_2026-07.md`. **Help next to titles and labels** (v0.86.4): use `HelpToggletipComponent` (a button that shows the description in the page, plus a hover preview on fine pointers), never a hover-only `tooltip`; see `docs/development/ACCESSIBILITY_WCAG.md` (Help Toggletips). See `docs/development/ACCESSIBILITY_AUDIT_RUNBOOK.md` for the automated scanning procedure using IBM Equal Access.

**⚠️ MANDATORY: Comprehensive E2E Verification**

You **MUST** verify all 5 layers (unit tests → Docker migrations → SQL verification → curl/PostgREST → Playwright browser) after ALL code changes, before declaring work complete. Do not skip layers. Do not stop after unit tests. A green PR check on the exact commit verifies the layers its jobs exercise, so run locally only what CI does not (E2E_VERIFICATION.md, What CI Verifies on Every Pull Request). See `docs/development/E2E_VERIFICATION.md` for detailed commands and verification queries.

## AI Agent Delegation

When delegating subtasks to background agents, **prefer a lower-cost model (e.g. Sonnet) whenever it won't sacrifice real quality**. Well-specified implementation work — tasks with a detailed written spec, mechanical sweeps, translation authoring, test scaffolding — belongs on the cheaper tier. Reserve the top-tier model for ambiguous requirements, architecture decisions, and gnarly debugging. When in doubt, write a more detailed task spec and delegate down rather than delegating up.

## Git Commit Guidelines

- **ALWAYS run `npm run test:headless` before staging/committing** - failing tests break CI/CD
- Use concise summary-style commit messages that describe the overall change
- Avoid bulleted lists of individual changes - summarize the purpose instead
- Keep commit messages clean and professional
- NEVER include promotional content or advertisements
- NEVER include attribution like "Generated with Claude Code" or "Co-Authored-By: Claude"
- Focus on the technical changes and their purpose
- **Never commit SQL data dumps** (e.g., `*_dump.sql`, seed data exports) — they bloat the repo and may contain PII. Data stays outside version control.
- **Version tagging**: Before creating a git tag (`git tag vX.Y.Z`), verify that `package.json` `version` matches the tag version. CI will reject tags where the versions don't match. Bump `package.json` and commit before tagging.
- **Copyright years**: Update `Copyright (C) 2023-YYYY` to the current year in files you substantively modify. Do not do bulk sweeps across untouched files.
