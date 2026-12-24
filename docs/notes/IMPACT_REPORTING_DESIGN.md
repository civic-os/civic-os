# Impact Reporting Design

**Status**: Directional design. The dimensions and module registries (v0.85.0) and the `Dimension` property type (v0.86.0) are built, in issue #135; fill exemptions and `dimension_ancestors()` (v0.94.0, issues #228 and #229) are built. *Amended 2026-12-18:* core report helpers and a keyed report registry replace the measure engine (issue #298, replacing #235); the helpers, the registry and the stat card widget that reads it (issue #279) are built in v0.99.0 (Build amendments, 2026-12-18), and interface checks name registered reports since v0.102.0 (issue #301); report packs and the rest are not scheduled.
**Date**: 2026-11-02
**Audience**: Civic OS contributors building the Woven module line; integrators who will install report packs.

## Summary

Impact Reporting is a capability over the other Woven modules, not a module with its own data. Almost every customer will install it, and what they need from it is assembly work: the same counts cut by program, period, geography and funder, delivered as a live dashboard, a spreadsheet, or a document a funder will accept.

This design answers three questions:

| Question | Answer |
|---|---|
| Can reporting be generalized to respond to whatever entities the public schema holds? | Partly. Civic OS can generalize the **mechanics** by registration, the same way it generalizes CRUD by metadata: dimensions are registered lookup tables and every FK to one is a reporting axis; periods, aggregation and delivery are generic. It cannot infer **meaning** (that `households.size` is "people served") from a schema, so measures are declared, not discovered. A discovery helper can suggest candidates. |
| Should reports be designed per module and installed selectively? | Yes. Each module ships a **report pack**: measure registrations, VIEWs, dashboard widgets and document templates. Packs are instance content installed by deployment automation, not core migrations. |
| Can the planned pair-install cross-module pattern apply to reporting? | Yes, with the same mechanism. A pair pack declares the modules it requires and installs only when all are present. Cost per unit of service (People Served + Money and Grants) is the first one. |

The recommendation is a **registered-measure engine in core plus per-module and pair report packs in the Woven deployment line**. The engine is platform work; the packs are the "included changes" tier. The engine also resolves two existing gaps: the blocked stat-card widget and the funder report the accounting design defers.

*Amended 2026-12-18:* core no longer generates report VIEWs. Packs and integrators write them, using core helpers for dimension closure, periods and suppression, and register them in a keyed report registry. That registry is what the stat card and chart read, and it holds their defaults. See Amendment (2026-12-18) under Design.

## Problem

Listening sessions put Impact Reporting first in both priority votes and "fix first" votes, but the detail behind the votes was never "we lack a report." It was:

- Two funders want the same participant data cut differently: one by a city, one by a county.
- Grant tracking and demographics live in spreadsheets reconstructed at report time.
- A dashboard of a few headline counts (households served, pounds distributed, volunteer hours) would be enough for the board.
- Scheduled, on-demand and funder-specific reports; year-over-year comparison; de-identified exports for an evaluator.
- Fundraising by month against a target, shown red or green.

The dominant failure mode across all sessions was data living "in two places at once." Reporting that requires a second entry of the same data reproduces the problem it is meant to solve. The design constraint that follows: **every report reads the records created when the work happened, and nothing else.**

### What funders actually ask for

Funder reports across government and foundation sources use the logic-model vocabulary: inputs, activities, **outputs** (counts of things done), **outcomes** (changes observed), and performance measures with targets and variance commentary. Federal awards require performance to be measured and reported against the award's objectives (2 CFR 200.301). Standard outcome libraries exist (the Urban Institute common outcome framework, the EEA Core Indicators Library, Independent Sector's Charting Impact) but none is a de facto standard for small US nonprofits; each funder supplies its own template.

The practical consequence: a small organization's report is a **table of outputs by program and period**, a **demographic breakdown** of the people behind the outputs, sometimes an **outcome indicator** measured at two points in time, and a narrative. The first two are mechanical once the data exists. The third needs its own data model. The narrative is a human's job.

## Prior art inside Civic OS

| Capability | State | Role in this design |
|---|---|---|
| Dashboards and chart widget (v0.61.0) | Built. Chart reads a pre-aggregated VIEW (`isSummaryView`), with `labelColumn`, `valueColumns`, `filters`, `orderBy`, `limit`. | Delivery surface for live reporting. Measure VIEWs are built to its contract so Phase 1 needs no widget changes. |
| Stat card widget | Blocked: PostgREST has no GET aggregation; a `widget_aggregate()` RPC was proposed. | A registered measure materializes a one-row VIEW, which unblocks it without a generic aggregation RPC. *Amended 2026-12-18:* the card reads a registered report VIEW through registry keys (#279, #298). |
| Chart widgets over `security_invoker` VIEWs | Proven in instance configuration (`docs/notes/HHAP_SIZING_COMPARISON.md`). | Every report VIEW is `security_invoker`; RLS decides what a viewer's report contains. *Amended 2026-12-18:* a registered VIEW may also run as its owner; the registry records which. |
| De-identified VIEWs | Designed for one instance (deterministic research key, PII stripped, small-cell suppression). | Generalized as a report-pack output type in Phase 3. |
| Accounting Attribution | Directional design. Owns `accounting.programs`, `accounting.funding_sources`, rate layer, and a deferred funder report "operational counts joined with cost by funding source." | The funder report is a pair pack over the measure engine. `accounting.programs` is replaced by registered dimension slots (see Dimensions). |
| Document Templates | Designed. DOCX placeholders, loops and conditionals, PDF via Gotenberg, triggered by action or status transition. | Delivery surface for funder-format reports. A report definition is the context the template renders. |
| Excel export | Built, with FK name resolution. | Delivery surface for row-level and tabular exports. |
| Instance config store | Built, v0.79.0 (`metadata.instance_config`, `get_config()`, integrator keys with `default_value`). | Organization name, fiscal year start, default program and the small-cell suppression threshold come from here. |
| Domain Version | Built, v0.77.0 (`set_domain_version()`, admin only, requires a linked schema decision). | Install scripts raise it; the path for scripts without a JWT is in `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`. |
| Module install primitives | **None exist.** Instances are deployed by running pre-defined scripts. | This design proposes the minimum registry it needs; see Module registry. Interface checks and versioning for install scripts are in `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`. |

## Design

### Layers

```
┌──────────────────────────────────────────────────────────────────┐
│ Delivery        dashboards · stat cards · Excel · DOCX/PDF · feed │
├──────────────────────────────────────────────────────────────────┤
│ Report packs    per module · per module pair · per customer       │   Woven deployment line
│                 (report VIEWs, registrations, widgets, templates) │   ("included changes")
├──────────────────────────────────────────────────────────────────┤
│ Report helpers  dimension closure · periods · suppression         │   Civic OS core
│ and registry    metadata.report_views: keys, stat card defaults   │   (platform work)
├──────────────────────────────────────────────────────────────────┤
│ Dimensions      metadata.dimensions registry (core) · tables      │   core registry,
│                 registered by their owners: program · site ·      │   Woven tables
│                 funding source · department · ward                │
├──────────────────────────────────────────────────────────────────┤
│ Modules         People Served · Staff and Time · Volunteers ·     │   Woven
│                 Money and Grants · Events                         │
└──────────────────────────────────────────────────────────────────┘
```

The engine never knows what a module is. It knows entities, columns, FKs to registered dimensions, and date columns. Packs are the only place where "enrollments count as people served" is stated. *Amended 2026-12-18:* the same holds for the helpers and registry that replace the engine; a pack states it in its own VIEW's SQL.

### Dimensions

A **dimension** is a lookup table that reports are cut by: program, site, department, ward, cohort, funding source. Core does not know any of these names. It knows a registry:

```sql
CREATE TABLE metadata.dimensions (
    dimension_key      TEXT PRIMARY KEY,          -- 'program', 'site', 'funding_source'
    display_name       TEXT NOT NULL,
    table_schema       NAME NOT NULL,             -- wherever the owner put it: public, woven, accounting
    table_name         NAME NOT NULL,
    key_column         NAME NOT NULL DEFAULT 'id', -- must be BIGINT; register_dimension() refuses any other type
    label_column       NAME NOT NULL DEFAULT 'display_name',
    parent_column      NAME,                      -- NULL for a flat dimension
    active_column      NAME NOT NULL,             -- rows are retired, never deleted (amendment 2026-11-19)
    external_id_column NAME,                      -- e.g. the QuickBooks Class id; accounting reads it
    default_value_id   BIGINT,                    -- the row new records point at when the user chooses nothing
    hide_when_single   BOOLEAN NOT NULL DEFAULT TRUE, -- one active row: no dropdown, every report still has the axis
    sort_order         INTEGER NOT NULL DEFAULT 0
);
CREATE FUNCTION public.register_dimension(p_key TEXT, p_schema NAME, p_table NAME, ...) RETURNS VOID; -- admin JWT or deployment role (see Permissions)
```

Registration is the only contract. The owner of a dimension creates its table wherever it likes, registers it, and populates it. Woven's People Served module creates `programs` (in `public`, because Woven owns the public schema of its instances, or in a `woven` schema if the module line later wants one) and registers it as `program`. A city instance registers `departments` and `wards`. Nothing in core changes between the two.

**Key type.** Every registered table has a `BIGINT` key, following the instance convention (`id BIGSERIAL PRIMARY KEY` in `docs/INTEGRATOR_GUIDE.md`). One key type is what lets a single column hold a value from any dimension: `default_value_id`, the accounting slots below, `dimension_subtree()` arguments and report definition filters. `register_dimension()` checks the type of `key_column` and refuses to register a table whose key is not `BIGINT`. (Decided 2026-11-05; see Decisions.)

What registration gives the engine:

- **Axes from FKs.** Every FK from any entity to a registered dimension table is a reporting axis, read from `schema_properties` with no per-measure configuration. A measure's entity with FKs to `programs` and `sites` is cut by both.
- **Hierarchy.** `dimension_subtree(p_key TEXT, p_value_id BIGINT) RETURNS SETOF BIGINT` walks `parent_column` down with a recursive CTE built by dynamic SQL, and `dimension_ancestors()` walks it up (v0.94.0, Build amendments 2026-12-17). No `ltree`: trees are small and the extension question goes away.
- **Rollup columns.** Generated VIEWs carry the value and its ancestors (`program_id`, `program_l1_id`, `program_l2_id`) so a widget groups at any level with an ordinary `filters` entry.
- **Defaults and ergonomics.** `default_value_id` is filled into an empty FK by a server-side trigger on each referencing table, so the Create page, import, MCP and SQL inserts all get it (amendment 2026-11-19, below); `hide_when_single` hides the dropdown for a one-program organization. Woven seeds a **General** program on install.
- **A `Dimension` property type.** A FK whose target is a registered dimension renders as a hierarchical dropdown instead of a flat `ForeignKeyName` list. One generic type, keyed on the registry, replaces a Program-specific one. Clients detect it from the FK target against `schema_dimensions`, as they detect system types from `join_table` (v0.86.0).
- **Delete guard.** `register_dimension()` installs a BEFORE DELETE trigger on the table that refuses to remove any row (amendment 2026-11-19; first designed to refuse only rows still referenced by accounting slots, see below). Rows are retired through `active_column`, not deleted.
- **Parent-cycle guard.** On a hierarchical dimension, `register_dimension()` also installs a trigger that refuses to make a row its own ancestor, so every tree stays walkable. See Parent-cycle guard below.

#### Parent-cycle guard

*Amendment 2026-11-05; generalized the same day by `docs/notes/TREE_LIST_VIEW_DESIGN.md` (Editing and cycle protection), so one guard serves registered dimensions and any other tree table.* Nothing in a self-referencing FK stops `A.parent = B` and `B.parent = A`. A cycle makes `dimension_subtree()` and the rollup columns loop or return wrong ancestors, and the error appears far from the edit that caused it. The registry prevents cycles on every registered tree:

- **Installed by registration.** When `parent_column` is not NULL, `register_dimension()` creates (or replaces) the row trigger `tree_parent_guard` on the table: `BEFORE INSERT OR UPDATE ... FOR EACH ROW EXECUTE FUNCTION metadata.tree_parent_guard('<key_column>', '<parent_column>')`, with the registry's column names as trigger arguments. Re-registering is idempotent and refreshes the arguments, so re-registration after a column rename repairs the guard. When a registration sets `parent_column` to NULL, the trigger is dropped. Non-dimension trees install the same trigger through `enable_tree_parent_guard()` (Tree List View design).
- **No column list.** The trigger fires on every insert and update, not `UPDATE OF <parent_column>`. A trigger with a column list depends on that column, so `ALTER TABLE ... DROP COLUMN parent_id` would fail without `CASCADE`, and organizations must stay free to flatten a tree. The function reads the values through `to_jsonb(NEW)` and `to_jsonb(OLD)`. It returns at once when the parent column is no longer in the row (dropped or renamed), when the new parent is NULL, or when an update leaves the parent unchanged. A PL/pgSQL function records no dependency on the columns it reads, so dropping or renaming the column always succeeds. A rename therefore turns the guard off silently until the table is re-registered; for dimensions, the interface check reports the stale registry row at the next install (`docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`).
- **The check.** A new parent equal to the row's own key is refused. On insert that is the only check, because a new row has no descendants. On update the function walks ancestors from the new parent with a recursive query built by `format()` with `%I` identifiers, using the `CYCLE` clause and a depth limit so that an existing cycle cannot make the walk loop, and refuses the change if it reaches the row's key. The error is `check_violation` raised `USING CONSTRAINT = 'tree_parent_cycle'`: the existing `ErrorService` path looks the name up in `metadata.constraint_messages` and shows its translated text, and clients recognize the error by the name rather than by message text. No framework function translates raised messages today, so the message does not interpolate row labels.
- **Concurrency.** Two transactions could each pass the check (one setting A under B, the other B under A) and commit a cycle together. Before walking, the function takes `pg_advisory_xact_lock()` on a key derived from the table's OID, so parent changes within one table run one at a time. The lock is taken only when an update changes the parent, and trees are small and rarely re-parented, so the lock costs little. At `READ COMMITTED` (the API's isolation), each statement in the trigger function takes a new snapshot, so the second transaction's walk sees the first one's change once it holds the lock. A writer at `REPEATABLE READ` or `SERIALIZABLE` keeps its transaction snapshot and could still commit a cycle; the defensive reads below bound the damage, and scripts that re-parent in bulk should run at `READ COMMITTED`.
- **Existing data.** `register_dimension()` refuses to register a hierarchical table that already contains a cycle, and names the rows.
- **Defensive reads.** `dimension_subtree()` and the rollup-column generation also use the `CYCLE` clause, so a cycle introduced after someone drops the trigger yields a bounded result instead of an endless query.

Like the delete guard, this protects row data, not schema. It never refuses a change to columns, tables or metadata, and an instance owner may drop the trigger.

#### Build amendments (2026-11-19)

*Decided while planning issue #135, before any code.* Each changes or fills in the design above:

- **Defaults are filled by the server.** The MCP server and Excel import do not run the Create page's code, so a default applied only there would leave their records without a program. `register_dimension()` therefore installs a `BEFORE INSERT` row trigger, `dimension_default_fill`, on every table with a FK column to the registered table. It fills only on insert, only a FK left NULL, never a value the caller set, and never on update. Like the parent-cycle guard it reads the row through `to_jsonb(NEW)` and takes the column name as a trigger argument with no column list, so dropping or renaming the FK column still succeeds. *Refined in v0.86.0:* the Create form preselects the default when that row is active, because a required (`NOT NULL`) dimension column would otherwise fail client-side validation before the server could fill it; the user also sees the value that will be used. The trigger remains the rule for every other path (import, MCP, SQL).
- **Re-registration picks up new referencing tables.** `register_dimension()` is idempotent and looks for referencing FK columns on every call, installing the fill trigger on new ones. An install script that adds a table with a FK to a registered dimension re-registers the dimension afterwards. There is no event trigger (they need a superuser and are refused on some managed databases).
- **A retired default is skipped, not cleared.** The fill trigger skips a default whose `active_column` is false; the registry keeps `default_value_id`, so reactivating the row restores the default.
- **The default can be changed after install.** `set_dimension_default(p_key TEXT, p_value_id BIGINT)`, guarded by `metadata._is_db_admin()`, sets or clears it. It refuses a row that does not exist or is inactive. It generates no DDL, so the admin JWT path needs no narrowing. An admin page control is deferred.
- **Registered rows are never deleted.** The delete guard refuses every `DELETE` on a registered table, not only rows referenced by accounting slots, which do not exist yet. A row added by mistake is retired. An instance owner may still drop the trigger.
- **An active column is required.** Since no row can be deleted, `register_dimension()` refuses a table without `active_column`.
- **API scope until accounting exists.** Over the API, `register_dimension()` accepts only base tables in `public` that `schema_entities` lists, and installs the fill trigger only on referencing tables that `schema_entities` lists; referencing tables in other schemas get it only when the deployment role registers. Framework schemas (`accounting`) join the allowed list when they exist. *As built (v0.85.0):* the API path accepts any base table in `public` and installs fill triggers on any referencing base table in `public`, whether or not `schema_entities` lists it.
- **No derived column; detection from the FK target.** *Superseded 2026-11-20, before release:* the first build added `schema_properties.dimension_key` and hashed it. That broke the pattern core already follows for system types (File, User, Payment), which are recognized from a foreign key's target table alone. Clients now load `schema_dimensions` with the properties and type a BIGINT FK into `public` whose target table and key column match a registry row as `Dimension` (core `dimensionFor()`, `getPropertyType(prop, dimensions)`). `schema_properties` and the contract hash are unchanged, so typed clients need no regeneration (codegen output is the same for a Dimension and a ForeignKeyName). The properties cache version follows `metadata.dimensions`, so a registration reaches open browsers on their next navigation.
- **Sibling order is the integrator's.** *Added 2026-11-20 (v0.86.0).* `metadata.dimensions.sort_column` names the column that orders a dimension's rows within each parent, set by `register_dimension(p_sort_column)`; when omitted, a `sort_order` column is used by convention (the Tree List View rule). It follows the latest registration, like every setting but the default. Clients ask PostgREST for `order=<sort_column>,<label>,<key>`, so the tree select and the planned tree list order siblings the same way. Adding the parameter changes `register_dimension()`'s signature (v0.86.0 drops and re-creates it); that is acceptable because no instance runs v0.85.0, and install scripts written from now on declare the 13-argument signature in `assert_interface()`.
- **Errors users can read.** *Built in v0.85.0.* The delete guard and the parent-cycle guard raise SQLSTATE `23514` with a message in PostgreSQL's check-violation form, naming `dimension_row_delete` and `tree_parent_cycle`, because the frontend finds a constraint name only in that text (PostgREST does not pass `CONSTRAINT` through). Both names have `metadata.constraint_messages` rows (`table_name = '*'`), and the `constraint_messages` view now translates every message through `metadata.t()` (source type `constraint_message`), so these two ship in the six core locales.
- **Type precedence and one-row dimensions.** A column configured as Status or Category stays that type even when it references a registered table. `hide_when_single` hides the control on Create and Edit when the dimension has exactly one active row (the server fills it); Detail and List still show the value. *As built (v0.86.0):* the form sets the hidden field to that row itself, since the server fills only a registered default, and keeps the field visible when the record already holds a different value.

#### Build amendments (2026-12-17)

*Issues #228 and #229, built in v0.94.0.*

- **A column may opt out of the default fill.** Some foreign keys to a dimension mean "unassigned" when empty: a staff task assigned to a person or a role, with an optional site, or a secondary program. The fill trigger made such a column impossible, and dropping the trigger by hand lasted only until the next registration. `metadata.dimension_fill_exemptions` (dimension key, schema, table, column) records the opt-out, and `set_dimension_fill_exempt(p_dimension_key, p_table_schema, p_table_name, p_column_name, p_exempt DEFAULT true)` writes it, with `register_dimension()`'s guard (`_is_db_admin()`, `public` only over the API, since it runs DDL as the definer). The registration loop skips an exempt column and drops a fill trigger already there, but only one that calls `metadata.dimension_default_fill`, so a hand-made trigger with the same name survives. Clearing an exemption re-installs the fill only where registration would; elsewhere the next registration does.
- **No foreign key from the exemption to the registry.** A module that owns a column may need to exempt it before the module that owns the dimension registers it, or the dimension may be re-registered later. Keying on names, as the registry itself does, lets the exemption exist first and outlive any registration.
- **NOT NULL columns are refused** (`22023`): an insert that left the column out would fail. A column made `NOT NULL` after its exemption keeps its fill, and `register_dimension()` raises a `NOTICE` instead of an error, so a stale mark left by another module never breaks an install. (Decision 15.)
- **Read back through `schema_dimensions.fill_exempt_columns`** (`schema.table.column`, sorted, `'{}'` when none). Clients need it to leave the field empty: the Create and Edit forms skip both the default preselect and `hide_when_single` for an exempt column (core `isFillExempt()`), so the field starts empty, stays visible and offers None. A write moves `metadata.dimensions.updated_at`, which the properties cache version already follows, so open browsers pick it up on their next navigation.
- **No interface element yet.** `compare_interface()` does not check exemptions (decision 16). An install script that depends on one calls the setter, which is idempotent, instead of asserting it.
- **Reports must show the empty group on purpose.** The measure engine, when built, treats NULL on an exempt axis as its own group (labeled, for example, "Unassigned"), never drops it through an inner join, and leaves it out of rollup levels, since an empty value has no ancestors. *Amended 2026-12-18:* with no engine, a report VIEW does this itself: a `LEFT JOIN` to `dimension_closure()`, with the all-values row marked by the axis's `all_values_column`, because NULL already means Unassigned there.
- **`dimension_ancestors(p_dimension_key TEXT, p_value_id BIGINT) RETURNS TABLE (value_id BIGINT, distance INT, parent_id BIGINT)`** is the upward counterpart of `dimension_subtree()`, for rollup until generated VIEWs carry rollup columns and for clients that show a value's path. Same rules: `SECURITY INVOKER`, retired values included, `CYCLE` plus a depth limit, `22023` for an unknown key, no rows for a missing value, the value alone for a flat dimension. It returns `parent_id` because RLS can hide an ancestor: the walk then stops, and a last row whose `parent_id` is not NULL tells the caller the path was cut rather than complete (decision 17).
- **Scalar only.** One call costs about 1.3 ms, mostly planning the recursive query, so report SQL rolls up the distinct values it uses and joins the result back. A set-based variant (`dimension_ancestors(key, BIGINT[])`) waits for the measure engine, which will know its access pattern (decision 18). *Superseded 2026-12-18:* the set-based form is `dimension_closure()` (decision 21).
- **Found while planning:** the staff-portal example registers `sites` with a default, and its `staff_tasks.assigned_to_site_id` was filled too, so a task assigned to a person also got Site A, and its routing trigger, which checks the site before the role, sent a task assigned to a role to everyone at Site A instead. The example now exempts the column (`22_staff_task_assigned_site_unfilled.sql`).

The dimensions this design expects Woven to register:

| Dimension | Owner | Table | Hierarchical |
|---|---|---|---|
| `program` | People Served (seeded with General) | `programs` | yes |
| `site` | People Served, when an organization has more than one location | `sites` | optional (region → site) |
| `funding_source` | Money and Grants | `accounting.funding_sources` | no |

Funding sources keep their accounting table because they carry budgets and periods; registering the same table as a dimension is additive and lets "people served by funder" be the same generated VIEW as "people served by program." (*Amended 2026-12-18:* a pack VIEW with one more axis, or a second registered report, rather than a generated VIEW.)

**Period** is not a dimension. Every measure names the date column that places a row in time, and the engine buckets by month, quarter, calendar year and fiscal year (fiscal year start from `get_config('fiscal_year_start_month')`). Award periods are arbitrary date ranges, which are filters on the bucketed VIEW, not a bucket of their own. *Amended 2026-12-18:* `report_periods()` does the bucketing, and a pack's VIEW chooses how a row falls into a bucket: by a date, by range overlap, or as a snapshot at the bucket's end.

**Geography** ("families in one city versus the whole county") is not a dimension either. It comes from the address on the person or household record, normalized by People Served into city, county and ZIP columns, which the engine treats as breakdown columns.

#### What this means for the accounting design

The accounting design fixed its dimensions as FK columns (`account_id`, `program_id`, `funding_source_id`) on purpose: embeds, RLS predicates, budget SQL and type detection all stay simple. With registered dimensions, the program slot cannot hold a hard FK to a table chosen at install time. The proposed shape keeps fixed slots and swaps the FK for a registry key plus a validation trigger:

```sql
-- accounting.entries, accounting.funding_source_budget_lines, metadata.posting_rules
dimension_1_key       TEXT REFERENCES metadata.dimensions(dimension_key),
dimension_1_value_id  BIGINT,      -- validated against the registered table by trigger
dimension_2_key       TEXT REFERENCES metadata.dimensions(dimension_key),
dimension_2_value_id  BIGINT
```

Two slots cover program plus site. `account_id` and `funding_source_id` stay as they are: accounts are a mirror of the external chart and funding sources carry budgets, so both remain accounting-owned FKs. Posting rules replace `program_ref` with a slot reference that uses the same `path:` grammar. The QuickBooks Class export reads `external_id_column` through the registry.

This is a deliberate trade: referential integrity by trigger and delete guard instead of by FK. Civic OS already makes it for polymorphic references (entity notes point at `(source_entity, source_id)`; accounting entries point at domain rows the same way), so the architecture carries this cost already. What it buys is that Money and Grants never names "program" and works unchanged for a city that posts by department.

**Future direction, not part of this design (noted 2026-11-03).** The Accounting Attribution design and the Woven Money and Grants module describe the same thing from two sides and should converge into one design. Once dimensions are registered rather than owned, the main reason for a separate `accounting` schema (owning the dimension tables and hiding them from `public`) weakens, and it is worth researching whether the accounting tables can live in `public` as ordinary entities with bridge VIEWs only where RLS needs them. That research is its own task.

#### Placement alternatives considered

PostgREST exposes only `public`, the metadata VIEWs describe `public` only, and no client sends a schema per request. A table outside `public` reaches the UI through a bridge VIEW, the pattern `payments`, `accounting` and `metadata` already use; widening the PostgREST schema path would be per-request `Accept-Profile` headers through every client and is not on the table. Within that constraint:

| Option | Verdict |
|---|---|
| **Registry (`metadata.dimensions`), table wherever its owner puts it** | **Chosen 2026-11-03.** Axes derive from FKs; vocabulary stays out of core; placement becomes the owner's call. |
| Fixed `metadata.programs` with a `public.programs` bridge VIEW | The Status and Category precedent, and it keeps hard FKs in accounting. Rejected because "program" is a nonprofit word, cities and statewide programs cut by other things, and a fixed table cannot give an instance two hierarchies. |
| `woven.programs` with a `join_schema = 'woven'` type branch in core | Puts Woven vocabulary in core and core cannot FK to a schema only Woven installs. The registry removes the need. |
| `accounting.programs` as designed | Inverts the layering: people verticals would depend on the money module for their program axis. |

A `woven` schema may still earn its place for tables shared **between Woven modules but not general to Civic OS** (a `persons` table shared by People Served, Volunteers and Staff and Time). That decision belongs to the People Served design and carries the bridge-VIEW cost; nothing in this design needs it.

### Amendment (2026-12-18): helpers and a report registry instead of the measure engine

*Decided 2026-12-18, after reviewing the design against the Woven module designs. Replaces the measure engine (Measure registry below, decision 2) and the parts of Small-cell suppression, Permissions and Phasing that depend on it. Tracked in issue #298, which replaces #235.*

**Why the engine goes.** A registered measure is one aggregate over one entity, placed in a period by one date column. That fits hours, spending and request counts, but most of the measures Woven's funders ask for first have a different shape:

| Measure | Shape the engine cannot express |
|---|---|
| People served in a quarter | Enrollments are date ranges; a person counts in every period their range overlaps, not only the one their start date falls in. |
| Active cases at period end | A snapshot at each bucket's end, which never sums over time. |
| Days enrolled | The length of each range's intersection with the bucket. |
| Budget against spending, cost per person served | A ratio of two measures, often from two modules (a bridge). |
| Valued volunteer hours | Hours times a rate that changes over time. |
| Money and Grants totals a role cannot list rows for | Aggregates over rows the viewer cannot read, which a `security_invoker` VIEW cannot return. |

Packs would hand-write these anyway. Otherwise the registry would grow, one column at a time, into a query compiler that needs a core release for each new shape. Regenerating VIEWs after an organization changes its schema was the engine's other benefit, but it adds little: deployment automation re-applies every pack on every deploy (decision 8).

**What core supplies instead.** Report VIEWs are ordinary SQL that packs and integrators write and own. Core supplies the parts that are hard to get right and the same everywhere:

- **Dimension closure.** `dimension_closure(p_dimension_key TEXT) RETURNS TABLE (descendant_id BIGINT, ancestor_id BIGINT, depth INT)`. It returns one row per value and each of its ancestors, the value itself at depth 0. Like `dimension_ancestors()` it is `SECURITY INVOKER`, so a parent hidden by RLS cuts the path (decision 17). It includes retired values and refuses an unknown key with `22023`. Report SQL joins it and groups by `ancestor_id`, so `COUNT(DISTINCT person_id)` is unduplicated at every rollup level by construction. This answers decision 18 (decision 21).
- **Periods.** `report_periods(p_bucket_kind TEXT, p_from DATE, p_to DATE) RETURNS TABLE (bucket_kind TEXT, bucket_start DATE, bucket_end DATE)`, with a half-open `[bucket_start, bucket_end)`. It takes `month`, `quarter`, `year` and `fiscal_year`; the fiscal year starts at the integrator config key `fiscal_year_start_month` (whole number 1 to 12, default 1, in the `reporting` group, seeded by the same migration as `report_min_cell_size`). Each measure shape is then a plain join condition:
  - a dated event: `date >= bucket_start AND date < bucket_end`
  - a range in the period: `daterange(start_date, end_date, '[]') && daterange(bucket_start, bucket_end)`
  - active at period end: `start_date < bucket_end AND (end_date IS NULL OR end_date >= bucket_end)`

  Per-grant years stay open question 3.
- **Suppression.** The `report_min_cell_size` key and `metadata.report_min_cell_size()` stay exactly as decision 6 designed them. `report_cell_suppressed(p_cell_size BIGINT) RETURNS BOOLEAN` compares a cell's distinct-person count with the threshold. A report VIEW returns `NULL` and `is_suppressed = true` for such a cell, keeping the row, as Small-cell suppression describes.

A pack VIEW for people served, by program and quarter:

```sql
CREATE VIEW public.report_people_served WITH (security_invoker = true) AS
SELECT p.bucket_kind, p.bucket_start,
       c.ancestor_id AS program_id,
       COUNT(DISTINCT e.person_id) AS people_served
FROM report_periods('quarter', DATE '2024-01-01', CURRENT_DATE) p
JOIN enrollments e
  ON daterange(e.start_date, e.end_date, '[]') && daterange(p.bucket_start, p.bucket_end)
JOIN dimension_closure('program') c ON c.descendant_id = e.program_id
GROUP BY GROUPING SETS ((p.bucket_kind, p.bucket_start, c.ancestor_id), (p.bucket_kind, p.bucket_start));
```

The all-programs row comes from the second grouping set, so its `program_id` is NULL. A NULL there is ambiguous on a fill-exempt axis, where NULL also means Unassigned. That is why the registry names a marker column for the all-values row (below), which a real pack VIEW adds with `GROUPING(c.ancestor_id) = 1`.

**Functions inside a definer VIEW still run as the caller.** PostgreSQL checks the tables a non-invoker VIEW reads with its owner's rights, but a function it calls runs as the querying user. So `dimension_closure()` returns what the viewer can read, even in a VIEW that runs as its owner. Dimension tables are normally readable by every signed-in role. A pack that hides dimension rows and still wants a full rollup in an owner VIEW joins the dimension table itself.

**The report registry.** The registry's purpose is to let a VIEW change without editing the widgets that read it. Widgets name keys, never a VIEW or its columns. The registry maps those keys to the VIEW and columns that are current, so a pack can do any of these and re-register without touching a dashboard:
- rename a VIEW
- split it in two
- move a measure to another column
- replace a hand-written VIEW with a generated one

For each report the registry also holds the stat card's defaults. Pack authors set them for their packs, and integrators for their own VIEWs. An instance can change a default, and every card without an override follows.

Three tables, all written only through the registration function:

- **`metadata.report_views`**, one row per report:
  - `report_key` (primary key), `view_name` (a VIEW in `public`), and `pack_key` (NULL for an integrator's own).
  - `display_name` and `description`, translated through `metadata.t()` under source type `report_view`.
  - `grain_columns TEXT[]`: the columns that make a row unique. The stat card's query pins every one of them, so it returns exactly one row.
  - `period_column` and `bucket_kind_column`.
  - `runs_as` (`invoker` or `owner`) and an optional `runs_as_reason`.
  - Defaults: `default_measure_key`, `default_bucket_kind`, `default_period` (`current`, `previous` or `last_complete`), `default_comparison` (`none`, `prior_period` or `prior_year`), and `sort_order`.
- **`metadata.report_view_measures`**, keyed `(report_key, measure_key)`:
  - `column_name`, `display_name` (source type `report_view_measure`), `unit_label` and `format` (`number`, `money`, `percent` or `hours`).
  - `additivity`, which tells charts and exports whether a total may be computed by summing:
    - `additive` sums across axes and periods;
    - `snapshot` sums across axis values but never across periods;
    - `non_additive` (unduplicated counts, ratios) never sums.
  - `cell_size_column` and `suppressed_column` when the VIEW suppresses cells.
  - `trend` (`up_is_good`, `down_is_good` or `neutral`) for the card's comparison arrow, and `sort_order`.
- **`metadata.report_view_axes`**, keyed `(report_key, axis_key)`:
  - `column_name`, `display_name` (source type `report_view_axis`), and `dimension_key` (NULL for a plain breakdown such as county or age band).
  - `is_demographic`.
  - `rollup`: `includes_descendants` when a parent's row counts its subtree, or `leaf`.
  - `all_values_column`: a boolean column true on the all-values row. A NULL axis value is not enough, because on a fill-exempt axis NULL means Unassigned (Build amendments, 2026-12-17).
  - `default_pin`: the value the stat card pins when the widget does not; NULL means the all-values row.

**Registration.** `register_report_view(p_report JSONB)` takes the whole report: its row, its measures and its axes. It replaces the stored rows, so pack scripts call it on every deployment, like `register_dimension()`.
- It refuses, with `22023`, a VIEW that does not exist and a named column the VIEW lacks.
- It reads `runs_as` from the VIEW's `security_invoker` option, so the record cannot disagree with the VIEW. An owner VIEW is accepted and nothing else is checked (decision 20). Such a VIEW still needs a line in the instance's view-security allowlist, which the guard test reads; the registry does not replace that file.
- It creates no DDL, so the guard is `metadata._is_db_admin()`, and an admin JWT is safe on this path (decision 9's `row_filter` concern does not arise).
- A re-registration that drops a measure or axis key that a widget config still names succeeds. It raises a `NOTICE` naming each dashboard and widget that uses the key (decision 23).
- `unregister_report_view(p_report_key)` does the same for every widget that names the report.

**Client view.** `schema_report_views` returns one row per report, with its measures and axes as JSON arrays and labels translated. Like `schema_dimensions.missing_columns`, it has a `missing_columns` field naming registered columns that the VIEW no longer has: a VIEW changed outside registration. Clients treat those measures and axes as missing. Registration and translations move a `reports` row in `schema_cache_versions`, so open browsers pick up a change on their next navigation.

**Widgets.**
- The stat card (#279) is configured as `{ "report": "people_served" }`. Overrides are optional: `measure`, `bucket`, `period`, `comparison`, `pins` (axis key to value) and `label`. From the registry and the overrides, the card builds one PostgREST query against the current VIEW (two with a comparison), pinning every grain column.
- When a named report, measure or axis key no longer exists, the card shows a translated "This measure is no longer in this report" state instead of a load error. A dropped pin key is ignored, with a console warning.
- The chart widget may name a `report` instead of an `entityKey` to get the same indirection. That is optional in phase 1.

**What changes for packs.**
- A pack script creates its VIEWs (`DROP VIEW`, then `CREATE VIEW`, repeating `WITH (security_invoker = true)` unless the VIEW is meant to run as its owner) and registers each one.
- Woven may generate those VIEWs from a pack spec when it writes the pack. That generator belongs to the authoring tools, not to core, and it changes nothing at run time.
- A bridge pack's VIEW reads both modules' published tables, never another pack's VIEWs, so either pack can reshape its VIEWs without breaking the bridge. *Amended 2026-12-21 (#301, v0.102.0):* a pack may read another pack's *registered report*, by declaring it as a `report` element in its interface check (key, optionally the VIEW and the rights it runs with, the measures, axes and columns it reads); the owning pack can still reshape everything the declaration leaves out, and a change to what it lists stops the reader's next install instead of breaking it silently. A total that the reader's callers may see without the rows behind it is the case this serves: the report runs as its owner, and the reader declares `runs_as: owner`. Unregistered pack VIEWs stay off limits. See `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md` (Decision 11).
- Pack versions and the domain version work as decision 8 describes.

**Effect on the rest of this design.**
- *Measure registry*: superseded, including `register_report_measure()`, the generated `_by_period` and `_breakdown` VIEWs, `row_filter` and `suggest_report_measures()`. Its rules for unduplicated counts, and the threat model and thresholds of Small-cell suppression, still describe what report VIEWs must do. Core now supplies helpers for them rather than generating the VIEWs.
- *Small-cell suppression*: what it protects changes. A viewer of an owner VIEW sees aggregates over rows they cannot list, so for those VIEWs suppression protects live dashboards too, not only output that leaves the instance. Complementary suppression stays open question 4.
- *Report definitions* (phase 2) reference `(report_key, measure_key)` pairs instead of `measure_keys`. Their own key becomes `definition_key`, so `report_key` names one thing only.
- *Outcomes* stay deferred (decision 4). An outcome measure is a report VIEW over the indicator tables when they exist.
- *Money and Grants* totals for roles that cannot list the rows may be an owner report VIEW instead of a template-level totals table. Woven decides which.

#### Build amendments (2026-12-18)

*Issues #298 and #279, built in v0.99.0 (migrations `v0-99-0-report-helpers`, `v0-99-0-report-registry` and `v0-99-0-report-translations`).*

- **`report_periods()` checks its range.** It raises `22023` for a NULL argument, `p_from` after `p_to`, a span over 100 years or an unknown kind, and returns every bucket that intersects `[p_from, p_to]`, so the bucket holding `p_from` comes back even when `p_from` falls inside it. `year` and `fiscal_year` are separate kinds even when the fiscal year starts in January, so a card's period name follows the kind it asked for.
- **`report_cell_suppressed()` never suppresses 0 or NULL.** An empty cell names nobody, and suppressing zeros would hide that a program served no one. `fiscal_year_start_month` and `report_min_cell_size` are not public keys; the `instance_config` update trigger checks both ranges.
- **Every grain column must be accounted for.** Registration refuses (`22023`) a grain column that is not the period column, the bucket kind column, an axis column or an axis's `all_values_column`. The stat card pins every grain column but the period column, so a grain column the registry could not pin would return several rows per bucket and the card would show one at random.
- **A suppressed column must be boolean**, and so must an `all_values_column`; registration checks the VIEW's column types, not only their names. Unknown fields at any level are refused, so a misspelled `all_value_column` fails at install instead of being dropped.
- **One read per card, not two.** The design read the shown bucket and, with a comparison, the compared one. The card asks `rpc/report_periods` for three years of buckets of its kind, then reads the VIEW once with `period_column=in.(…)` over all of them, and core picks the cells. This also makes `last_complete` exact: the newest bucket that ended by today and has a row.
- **Core owns the card's rules.** `planStatCard()`, `statCardWindow()`, `statCardQuery()`, `pickStatCardCells()` and `compareStatCardCells()` in `packages/core/src/reports/`, and `formatReportValue()` / `formatReportChange()` for the measure formats, so the MCP server or another client shows the same number. A `money` measure is read as `numeric`, so its column may be `numeric` or PostgreSQL `money`. It is shown in US dollars when it has no `unit_label`, as record pages show money, in the named currency when the label is an ISO 4217 code, and as a plain number before any other label (amended 2026-12-22, v0.102.1, issue #313; before, no label meant no symbol).
- **The registry is readable by everyone, including anonymous callers**, because a public dashboard's card reads it before the report. It holds labels and column names, nothing about the data; the report VIEW's own RLS still decides what each caller counts.
- **A `reports_version` singleton, not `MAX(updated_at)`**, feeds the `reports` row of `schema_cache_versions`: unregistering deletes rows, which a maximum cannot see. Label translations move the `translations` row as before, and the app drops its report cache on either row.
- **Not built in phase 1:** the chart widget's `report` key, the card's link to a filtered List page (a report row has no List page, and mapping a bucket and pins back to an entity's filters is not designed), and threshold colors on the value. Only the change badge is colored, by `trend`.
- **Example.** The neighborhood-hub example registers `tool_borrowers` (`init-scripts/50_neh_lending_report.sql`): distinct borrowers (non-additive, suppressed below 5) and served reservations (additive) by month, quarter and fiscal year, per tool category rolled up through `dimension_closure()`, with an all-categories row, and a four-card "NEH Lending Impact" dashboard. The mottpark example registers `payments_collected` (`init-scripts/36_mpra_payments_report.sql`), whose two measures are PostgreSQL `money` columns with no `unit_label`.
- **Reading a report from another script** (v0.102.0, #301). The neighborhood-hub example's `init-scripts/51_neh_funder_summary.sql` reads `tool_borrowers` through its own invoker VIEW, after `assert_interface()` checks a `report` element for it, registers the result as `lending_fiscal_summary` and adds a fifth card.

### Measure registry

*Superseded 2026-12-18 by the amendment above; kept for its reasoning on unduplicated counts and suppression.*

The generalizing device is a metadata table. A measure is a declared aggregate over one entity:

```sql
CREATE TABLE metadata.report_measures (
    measure_key        TEXT PRIMARY KEY,          -- 'people_served', 'volunteer_hours'
    display_name       TEXT NOT NULL,
    description        TEXT,
    pack_key           TEXT NOT NULL,             -- which report pack owns it
    entity_name        TEXT NOT NULL,             -- public table or view
    aggregate          TEXT NOT NULL CHECK (aggregate IN ('count','count_distinct','sum','avg','min','max')),
    value_column       TEXT,                      -- NULL for count; the distinct key for count_distinct
    date_column        TEXT NOT NULL,             -- places the row in a period
    dimension_keys     TEXT[],                     -- NULL = every registered dimension the entity has an FK to
    row_filter         TEXT,                      -- optional SQL predicate, e.g. "voided_at IS NULL"
    breakdown_columns  TEXT[] NOT NULL DEFAULT '{}', -- e.g. '{city,county,age_band}'
    demographic_columns TEXT[] NOT NULL DEFAULT '{}', -- subset of breakdown_columns that describe people; suppressed below the threshold
    subject_column     TEXT,                      -- person or household key whose distinct count sizes a cell; defaults to value_column when is_unduplicated
    unit_label         TEXT,                      -- 'people', 'hours', 'pounds', 'USD'
    is_unduplicated    BOOLEAN NOT NULL DEFAULT FALSE, -- count_distinct over a person key
    sort_order         INTEGER NOT NULL DEFAULT 0
);
```

Registering a measure through `register_report_measure(...)` generates two `security_invoker` VIEWs from the row:

| VIEW | Grain | Consumer |
|---|---|---|
| `report_<measure_key>_by_period` | one row per (dimension values and their ancestors, bucket kind, bucket start) | chart widget, stat card (filtered to one bucket), Excel |
| `report_<measure_key>_breakdown` | one row per (dimension values, bucket, breakdown column, breakdown value) | demographic and geographic tables |

The engine finds the measure's axes by reading `schema_properties` for FKs from `entity_name` to registered dimension tables; `dimension_keys` narrows that set when an entity has more FKs than a report should cut by. A hop (a time entry that reaches program through its case) is not an axis in Phase 1; the pack registers a VIEW that joins the hop as the measure's entity, and the accounting design's `path:` grammar can replace that later. Generating VIEWs, rather than answering through a generic RPC, matches the chart widget contract that exists today and keeps RLS enforcement where it already is. A generic `report_measure_values()` RPC for ad hoc periods and filter sets is a later addition, not a Phase 1 requirement.

**Unduplicated counts** are the one sector-specific rule the engine must understand. "People served" is a count of distinct persons in a period, and the number for a parent dimension value is **not** the sum of its children, because one person can be in two programs. A measure flagged `is_unduplicated` is computed by `COUNT(DISTINCT value_column)` at every rollup level independently, and the chart widget documentation must say that these columns do not sum. This is the single most common error in hand-built nonprofit reports and the engine should make it impossible.

**Small-cell suppression.** *Amendment 2026-11-05; answers open question 4.* A breakdown cell that describes very few people can identify them ("the one person aged 75+ in this program"). The engine suppresses such cells in the generated breakdown VIEW, never in the widget, so every delivery surface (dashboard, Excel, document) inherits it.

- **What it protects.** Report VIEWs are `security_invoker`, so a viewer only ever aggregates rows they could list. A staff member who sees a suppressed cell can usually list the people in it, and an anonymous viewer aggregates only rows `web_anon` can read (none, unless the base table is public, in which case the rows themselves are public). Suppression therefore protects **output that leaves the instance**: documents rendered for funders, Excel files sent to evaluators, and the de-identified exports. That is the threat model the rules below are judged against; on live dashboards suppression is consistency, not protection.

- **Which cells.** Only breakdowns by a column listed in `demographic_columns`. Packs mark age band, race, ethnicity, household size and similar columns; geography and non-person breakdowns are suppressed only if a pack lists them. `register_report_measure()` refuses a `demographic_columns` entry that is not in `breakdown_columns`.
- **Cell size.** A cell's size is the number of distinct people in it: `COUNT(DISTINCT subject_column)`, where `subject_column` defaults to `value_column` for unduplicated measures. The rule applies to every aggregate. Hours by age band are suppressed when the band holds too few people, whatever the hours. `register_report_measure()` refuses a measure that has demographic columns but no subject: not unduplicated and no `subject_column`. Size is evaluated at each rollup level independently, like unduplicated counts.
- **Output.** The breakdown VIEW gains `is_suppressed BOOLEAN`. A suppressed cell keeps its row, with `value` and the cell size NULL, so a table shows "suppressed" rather than an absent row that reads as zero. Empty cells have no row, as before.
- **Threshold.** The integrator config key `report_min_cell_size` (`config_type` `integer`, `default_value` `'5'`, `is_public` false) in a new `reporting` config group. The measure engine migration seeds both with `ON CONFLICT DO NOTHING`, which is shape, not instance content. A cell is suppressed when its size is below the value. The `instance_config_normalize()` trigger gains a key-specific rule, as the map keys have: a whole number of 1 or more. Setting 1 turns suppression off, and the key's description on `/admin/config` says so. Label and description ship with translations under the `instance_config` and `instance_config_group` source types.
- **Read at query time.** Generated VIEWs call `metadata.report_min_cell_size()`, a `STABLE SECURITY DEFINER` function that returns the key's value, else its default, else 5 if the row is missing. Because the VIEW calls it rather than embedding the value, a changed setting applies to the next query without regenerating any VIEW. (STABLE permits but does not guarantee a single evaluation per query; the lookup is a primary-key read either way.) The VIEWs do not call `get_config()` directly because it runs with the caller's rights and returns NULL on this private key for a caller who cannot read it, such as a worker or export role without a signed-in user's grants. The fallback to 5 means a missing or unreadable setting leaves suppression on.
- **De-identified exports** (Phase 3) read the same function, so one setting governs every report surface.

Suppression is primary only: each cell is judged alone. A suppressed value can be recovered by subtraction wherever the same people are counted at two grains, which for additive measures (sums and plain counts) happens in several places: the other cells against the period total in `report_<measure_key>_by_period`; a quarter against its months (every bucket kind is computed); a parent dimension value against its other children (rollup columns); and two report-definition `range` periods that differ by a day. Unduplicated counts resist subtraction because distinct counts do not add, but they are not immune when one person sits in one cell only. See open question 4.

**Row filters** are SQL text evaluated at VIEW generation, not at query time, and are restricted to the registering admin. They cover voided readings, withdrawn enrollments and test records without a second mechanism.

**Schema-responsive discovery.** The engine cannot know what an entity means, but it can list what is countable. A `suggest_report_measures()` function scans `schema_properties` for tables with an FK to any registered dimension and at least one date column and proposes a count measure per table and a sum measure per numeric column, named from display names. An admin accepts or ignores each suggestion from a Measures admin page. This is how a customer's "included change" (a new entity added for one organization) becomes reportable without anyone writing SQL, and it is as far as responding to the public schema can go honestly.

### Report packs

A report pack is a set of SQL statements installed with a module: measure registrations, any supporting VIEWs the measures read, a dashboard with widgets over the generated VIEWs (*amended 2026-12-18:* the pack's own report VIEWs and their registrations, with widgets that name registry keys), document templates, and translations for all of their labels. Packs are **instance content**, so they live in the Woven deployment line and are applied by deployment automation, never by core migrations (the "Instance-Specific Data Is Off-Limits" rule in `postgres/migrations/README.md`).

Each pack is an idempotent SQL script with an `install_report_pack('<pack_key>')` entry point that upserts its rows and re-creates its VIEWs, so re-running after a module upgrade is safe. Re-creating means `DROP VIEW` and `CREATE VIEW ... WITH (security_invoker = true)` (or without it, for a VIEW meant to run as its owner, decision 20), not `CREATE OR REPLACE VIEW`, which refuses to change a column's type after an organization widens a source column.

**Packs and the domain version.** *Decided 2026-11-06 (decision 8).* Install scripts record a schema decision and raise the domain version (`docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`), and a pack creates VIEWs, so it changes the schema too. Applying every pack on every deployment must not raise the version each time. Each pack therefore registers itself in `metadata.modules` with its own version (`module_key` `pack:<pack_key>`), records a decision and bumps the domain version only when it is absent or its registered version is older, and otherwise re-creates its VIEWs and upserts its rows without a decision.

**Per-module packs (first cut):**

| Pack | Requires | Headline measures | Breakdowns |
|---|---|---|---|
| `people_served` | People Served | people served (unduplicated), households served (unduplicated), enrollments, units of service by service type, active cases at period end | city, county, ZIP, age band, household size, any demographic Category the module defines |
| `staff_time` | Staff and Time | staff hours by activity, FTE by program, hours per case | staff role, site |
| `volunteers` | Volunteers | volunteer hours, active volunteers (unduplicated), shifts filled vs. offered | site, activity type |
| `money_grants` | Money and Grants | funds received by month vs. target, grant balance by funding source, days to award deadline | funding source kind, funder |
| `events` | Events and Fundraising | attendance, registrations vs. capacity, revenue per event | event type |

**Pair packs:**

| Pack | Requires | What it adds |
|---|---|---|
| `people_served+money_grants` | both | cost per unit of service, cost per person served, people served by funding source. This is the accounting design's deferred funder report. |
| `staff_time+money_grants` | both | effort by grant, salary allocation by program for time-and-effort certification. |
| `volunteers+money_grants` | both | valued volunteer hours as in-kind match, using the accounting rate layer. |
| `people_served+volunteers` | both | volunteer hours per person served. |
| `people_served+events` | both | event participation by enrolled person; new participants reached through events. |

A pair pack is installed only when every module it requires is present. It registers measures whose `entity_name` is a VIEW the pack itself creates over both modules' tables. Nothing in a pair pack is reachable from either module alone, which keeps a single-module instance free of dangling references.

**Customer packs** are the organization-specific layer: a measure registered against an included-change entity, a funder's report definition, a dashboard tailored to their board. They are written the same way and live in the customer's deployment folder.

### Report definitions and delivery

The pack supplies measures; the organization supplies the cuts funders want. A **report definition** is the saved combination:

```sql
CREATE TABLE metadata.report_definitions (
    report_key          TEXT PRIMARY KEY,
    display_name        TEXT NOT NULL,
    measure_keys        TEXT[] NOT NULL,
    dimension_filters   JSONB NOT NULL DEFAULT '{}',           -- {"program": 12, "site": 3}: BIGINT ids; a program id selects its subtree
    bucket              TEXT NOT NULL CHECK (bucket IN ('month','quarter','year','fiscal_year','range')),
    period_start        DATE,                                  -- for 'range'
    period_end          DATE,
    breakdown_filters   JSONB NOT NULL DEFAULT '{}',           -- {"county": ["Genesee"]}
    compare_prior       BOOLEAN NOT NULL DEFAULT FALSE,        -- adds the same period one year earlier
    document_template_id BIGINT REFERENCES metadata.document_templates(id) -- optional DOCX/PDF rendering
);
```

Delivery surfaces, all existing or designed elsewhere:

- **Dashboard**: a definition can be opened as a generated dashboard page (one widget per measure, filtered to the definition). Live, interactive, role-gated by RLS.
- **Excel**: the definition's rows exported with the existing export path. This is the "on demand" report.
- **Document**: the definition is the context object for a document template; the template owns the funder's layout and narrative placeholders. Rendered on demand from a button, or on a schedule by the worker. This is the "scheduled and funder-specific" report.
- **Year over year**: `compare_prior` adds a second series to every measure; nothing else changes.
- **De-identified row export**: a pack output type, not a measure. The pattern (stable research key, PII columns stripped, small-cell suppression on breakdowns) is generalized from the instance work that designed it, gated to a dedicated role, and delivered by Excel export.

**Targets.** Several asks were "actual against goal, red or green." A nullable `target` on a report definition line (`metadata.report_definition_targets(report_key, measure_key, bucket_start, target NUMERIC)`) lets the stat card color itself; the engine does not otherwise care about targets.

### Outcomes

Outputs are what the engine computes. **Outcomes** (a change in a person's situation between two points in time) need their own data: an indicator definition, a measurement per person per date, and a scoring rule. That is a data model for People Served to own (indicator, measurement, optional survey), not a reporting concern; once the rows exist they are ordinary measures (`avg` of score, `count_distinct` of persons who improved) with `row_filter` on the measurement kind. The reporting engine stays agnostic.

Recommendation: Phase 1 of Impact Reporting ships outputs and demographics. Outcome indicators are a People Served sub-module scheduled on customer demand, and the outcomes report pack is a pair pack over People Served and that sub-module.

### Module registry

No module-install primitive exists today, and this design needs exactly one thing from it: a way to ask "is module X present?" so a pair pack can decide whether to install. The smallest shape:

```sql
CREATE TABLE metadata.modules (
    module_key    TEXT PRIMARY KEY,     -- 'people_served'
    display_name  TEXT NOT NULL,
    version       TEXT NOT NULL,        -- the module's own semver, distinct from the instance domain version
    installed_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE FUNCTION public.register_module(p_module_key TEXT, p_display_name TEXT, p_version TEXT) RETURNS VOID ...; -- admin only
CREATE FUNCTION public.module_installed(p_module_key TEXT) RETURNS BOOLEAN ...;                               -- STABLE, any role
```

Each Woven module's install script ends with `register_module(...)`. Each report pack begins with a guard on `module_installed()` for every module it requires and exits quietly otherwise. Deployment automation applies packs after modules in a fixed order, and because packs are idempotent, it can simply apply all known packs on every deployment and let the guards decide. The cross-module behavior Dan already plans for module pairs can use the same registry and the same guard, so the registry is shared infrastructure, not reporting-specific.

The registry lives in core because `module_installed()` must be callable from instance SQL on every instance. It is two functions and a table, and it does not attempt dependency resolution, uninstall or versioned upgrade; those are decisions for a later module-system design once more than one customer runs more than one module.

What install scripts need besides the registry (a check of the elements they depend on against the live schema, and a way to record a schema decision and raise the domain version without a JWT) is designed in `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`. That note's interface comparison reads `metadata.modules.version` for its `module` elements.

### Permissions

- Report VIEWs are `security_invoker`. A viewer's dashboard shows aggregates of rows they could list. There is no separate "reporting" permission in Phase 1. *Amended 2026-12-18:* a registered VIEW may run as its owner, to show totals over rows a role cannot list. `schema_report_views.runs_as` records it, and the instance's view-security allowlist names it (decision 20).
- Breakdown VIEWs over small populations can re-identify people. Packs mark demographic breakdown columns, and the generated VIEW suppresses cells below the instance's `report_min_cell_size` (default 5), not the widget (*amended 2026-12-18:* the pack's VIEW, through `report_cell_suppressed()`). See Small-cell suppression under Measure registry.
- De-identified exports are a dedicated entity with their own `read` permission, granted to an analyst role.
- `register_dimension()`, `register_report_measure()` (*amended 2026-12-18:* `register_report_view()`) and `register_module()` are called by install scripts that run as the deployment role without a JWT. Their in-body guard is `metadata._is_db_admin()`, not `is_admin()`. See `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`. Report-definition writes are admin-only RPCs guarded by `is_admin()`. Both follow the function security rules.
- **DDL from definer functions.** *Decided 2026-11-06 (decision 9).* `_is_db_admin()` also admits an admin JWT over PostgREST (its first branch is `is_admin()`), and an application admin cannot otherwise run DDL. Two registry functions generate DDL as the function owner, so each limits what that path can reach:
  - *Moot since 2026-12-18:* `register_report_view()` generates no DDL, so this limit has nothing left to guard. `register_report_measure()` concatenates `row_filter` SQL text into a VIEW definition. A non-NULL `row_filter` is accepted only from a session without a JWT that `_is_db_admin()` admits (a superuser or `CREATEROLE` login, through a `metadata._is_deployer()` helper with no `is_admin()` branch). Admins accepting suggestions on the Measures page send no filter. Without this, an application admin could inject DDL that runs as the owner.
  - `register_dimension()` installs triggers on the table it is given. Over the API it accepts only a base table that `schema_entities` lists or a table in a schema the framework owns for this purpose (`accounting`); identifiers are quoted with `%I` and only the fixed delete and parent guards are installed. *As built (v0.85.0): any base table in `public`; see Build amendments (API scope).*

### What the frontend needs

*Amended 2026-12-18:* phase 1 needs the stat card (#279) reading `schema_report_views`, with its translated missing-key state. The Measures page and suggestions below are superseded by a **Report views** admin page, which lists registered reports with their pack, `runs_as`, missing columns and the widgets that use each key.

Phase 1 needs no new widget types. Phase 2 needs:

- A **Measures** admin page: list registered measures, accept or dismiss suggestions, preview a measure's VIEW.
- A **Reports** page: list report definitions, run one (dashboard view, Excel, document), edit period and filters. This is a candidate Custom Page rather than a new page type.
- Stat card widget over a one-row VIEW, with optional target coloring.
- Chart widget documentation on non-additive (unduplicated) measures.

## Decisions

| # | Decision | Recommendation | Alternative and trade-off |
|---|---|---|---|
| 1 | How reports know what to cut by | A `metadata.dimensions` registry; owners create and register their own tables; axes derive from FKs. **Decided 2026-11-03.** | A fixed core `metadata.programs` table bridged to `public`: keeps hard FKs but bakes one nonprofit word into core and allows one hierarchy per instance. |
| 1a | Accounting dimension slots | Two `(dimension_key, value_id)` slots validated by trigger, with a delete guard on registered tables; `account_id` and `funding_source_id` stay hard FKs. Proposed; amends the accounting design. | Keep `accounting.programs` with a hard FK: simpler SQL, but Money and Grants then owns the program vocabulary and the people verticals depend on it. |
| 1b | Key type of registered dimension tables | `BIGINT`, checked by `register_dimension()`; `default_value_id`, the accounting slots and report filters are `BIGINT`. Follows the instance convention for `public` tables, so `programs`, `sites` and `accounting.funding_sources` need no exception. The accounting design's dimension tables change to match. **Decided 2026-11-05.** | `UUID`: ids cannot be enumerated and can be generated before insert, but the instance convention and the integrator examples use `BIGINT`, and a registry that accepted both would need a type column and two value columns per slot. |
| 2 | Phase 1 data access | Generate `security_invoker` VIEWs per measure. **Accepted 2026-11-03; superseded 2026-12-18 by decision 19.** | A generic `report_measure_values()` RPC. More flexible for ad hoc periods, but needs a new widget data source and reimplements RLS in the RPC. Add later. |
| 3 | Where packs live | Woven deployment line, applied by automation. **Accepted 2026-11-02.** | Core migrations. Violates the instance-content rule and ties every instance to Woven's module vocabulary. |
| 4 | Outcomes in Phase 1 | No; outputs and demographics only. **Open**: not yet decided. | Ship indicator and measurement tables now. Doubles the People Served schema before a customer has asked for outcome tracking in the product. |
| 5 | Module registry scope | Table plus two functions, no dependency resolution | A full module system. Premature with zero modules installed anywhere. |
| 6 | Small-cell suppression threshold | Integrator config key `report_min_cell_size`, default 5, minimum 1 (1 turns suppression off), read at query time through a definer helper that falls back to 5. Cell size is the distinct count of `subject_column`. **Decided 2026-11-05.** | Fixed at 5: simpler, but some funders and evaluators require a higher threshold. A floor of 5 would stop an organization from weakening suppression, at the cost of exact small counts on staff-only instances. |
| 7 | Hierarchy integrity | `register_dimension()` installs the generalized `tree_parent_guard` trigger (column names as trigger arguments, `USING CONSTRAINT = 'tree_parent_cycle'`), with no column list so the parent column can still be dropped, serialized per table by an advisory lock. The same trigger serves non-dimension trees (Tree List View design). **Decided 2026-11-05.** | A `CHECK` or exclusion constraint cannot see ancestors. An `ltree` path column would need maintenance triggers and the extension this design avoided. |
| 8 | Pack versions | Packs register in `metadata.modules` as `pack:<pack_key>` with their own version, and record a decision and raise the domain version only when absent or older; otherwise they re-create VIEWs and upsert rows silently. **Decided 2026-11-06.** | A separate pack registry: `module_installed()` never sees packs, but a second table with the same shape and a second version check for interface `module` elements. |
| 9 | DDL from definer functions | *The `row_filter` half is moot since 2026-12-18 (decision 19).* `register_report_measure()` accepts a non-NULL `row_filter` only from a deployer session (`metadata._is_deployer()`); `register_dimension()` over the API installs its fixed guards only on listed `public` tables or framework schemas. **Decided 2026-11-06.** | `_is_db_admin()` alone: simpler, but an application admin could inject DDL that runs as the function owner. |
| 10 | Where `default_value_id` is filled | A `BEFORE INSERT` trigger on each referencing table, installed and refreshed by `register_dimension()`; a retired default is skipped. **Decided 2026-11-19.** | The Create page only: no DDL on referencing tables, but import, MCP and SQL inserts get no default. A column `DEFAULT`: simple, but static, so it ignores later default changes and retirements. |
| 11 | Deleting dimension rows | Refused for every row; rows are retired through a required `active_column`. **Decided 2026-11-19.** | Refuse only rows referenced by accounting slots: allows cleanup of mistakes, but protects nothing until accounting exists. |
| 12 | Changing the default | `set_dimension_default()` RPC; admin UI deferred. **Decided 2026-11-19.** | Re-run `register_dimension()` with a new default: works, but couples a data change to a registration that also installs triggers. |
| 13 | How clients recognize a Dimension | From the FK target against the registry (`schema_dimensions`), like system types; no column on `schema_properties`, no contract hash change. **Decided 2026-11-20**, superseding a `dimension_key` column in the hash (2026-11-19). | A derived `schema_properties.dimension_key`: one fewer request, but a derived column the other FK-target types do not need, and a one-time hash change on every instance. |
| 14 | Sibling order of dimension rows | `register_dimension(p_sort_column)`, a `sort_order` column by convention, else label; requested from PostgREST. **Decided 2026-11-20.** | A separate `set_dimension_sort_column()` setter: keeps the v0.85.0 signature, but adds a function where a registration parameter is the natural place while v0.85.0 is deployed nowhere. Alphabetical only: no setting, but the tree select and the tree list would disagree. |
| 15 | Exempting a `NOT NULL` column | Refused by `set_dimension_fill_exempt()`; a column made `NOT NULL` later keeps its fill with a `NOTICE`. **Decided 2026-12-17.** | Allow it and let inserts fail: honors the mark, but turns a missing value into an error far from its cause. |
| 16 | Exemptions in `compare_interface()` | Not now; install scripts call the idempotent setter. **Decided 2026-12-17.** | A new interface element: lets a script detect an exemption removed by hand, at the cost of a new element kind before any module needs it. |
| 17 | `dimension_ancestors()` under RLS | Returns `parent_id`, so a cut path is visible. **Decided 2026-12-17.** | A `SECURITY DEFINER` walk: always complete, but reveals ancestors the caller cannot read. Value ids only: simpler, but a cut path looks complete. |
| 18 | Set-based ancestors | Scalar only, with the cost documented. **Decided 2026-12-17; superseded 2026-12-18 by decision 21.** | An array variant now: fewer calls for report SQL, but its shape should follow the measure engine, which is not built. |
| 19 | How report VIEWs are made | Packs and integrators write them, with core helpers for dimension closure, periods and suppression, and register them; core generates no VIEW. **Decided 2026-12-18**, superseding decision 2. | The measure engine: one declaration per measure and VIEWs regenerated by core, but it cannot express range, snapshot, ratio or rate measures without growing into a query compiler. No core support at all: least core work, but every pack re-implements rollup, periods and suppression, and widgets bind to VIEW and column names. |
| 20 | Owner (definer) report VIEWs | Allowed. Registration records `runs_as` from the VIEW and checks nothing; the instance's view-security allowlist still names the VIEW. **Decided 2026-12-18.** | Invoker only: one rule, but totals over rows a role cannot list (Money and Grants) would need a separate totals table. Require a reason or an allowlist entry at registration: more friction for the same outcome, since the guard test already enforces the allowlist. |
| 21 | Set-based rollup | `dimension_closure(key)` returning (descendant, ancestor, depth), `SECURITY INVOKER`. **Decided 2026-12-18**, superseding decision 18. | An array form of `dimension_ancestors()`: same data, but report SQL joins a closure more naturally than it unnests arrays. |
| 22 | What widgets name | Registry keys (`report`, `measure`, axis keys for `pins`), never a VIEW or a column. The registry holds the stat card's defaults (measure, bucket, period, comparison, pins), set by pack authors or integrators; a widget config holds only overrides. **Decided 2026-12-18.** | VIEW and column names in the widget config, as the chart widget takes today: no registry, but every VIEW change means editing each dashboard that uses it. |
| 23 | A re-registration drops a key a widget uses | Succeed, and raise a `NOTICE` naming each dashboard and widget; the widget shows a translated "no longer in this report" state. **Decided 2026-12-18.** | Refuse the registration: no broken card, but a pack upgrade would then fail on any instance whose dashboards use the old key, blocking the deploy. |

## Phasing

| Phase | Scope | Depends on |
|---|---|---|
| 1 | `metadata.dimensions`, `register_dimension()` with delete and parent-cycle guards, `dimension_subtree()` and the `Dimension` property type; Woven `programs` table registered as `program`; `metadata.modules` and guards; interface comparison and the install path for domain version (`docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`); ~~`metadata.report_measures` with VIEW generation~~ (*amended 2026-12-18, #298:* `dimension_closure()`, `report_periods()`, `report_cell_suppressed()`, the report registry with stat card defaults, `schema_report_views`, and the stat card widget (#279)) and small-cell suppression (`report_min_cell_size`); `people_served` and `volunteers` packs; dashboards over registered report VIEWs; Excel export of report VIEWs | People Served module schema; chart widget (built); instance config store (built); Domain Version (built) |
| 2 | Report definitions; stat card targets (*amended 2026-12-18:* the card itself moves to phase 1); Report views and Reports admin pages (~~Measures page~~, ~~`suggest_report_measures()`~~, superseded 2026-12-18); `money_grants` pack and the first pair pack (cost per unit of service) | Accounting Attribution Phase 1; Instance config store |
| 3 | Document-template delivery and scheduled rendering; de-identified export pattern; `staff_time` and remaining pair packs | Document Template system; Staff and Time module |
| 4 | Outcome indicators sub-module and its pair pack; generic measure RPC for ad hoc queries | Customer demand |

## Non-goals

- A query builder or pivot UI. Funders want fixed cuts; organizations want them saved, not rebuilt.
- Cross-instance aggregation. One instance per customer is the Woven model; a funder consolidating across grantees is a federation question.
- Replacing the narrative. Templates leave narrative placeholders for a human.
- A standard outcome taxonomy. None is dominant for small US nonprofits; packs seed measures, not a library of indicators.

## Open questions

1. Does the accounting design accept replacing `accounting.programs` and `program_id` with two registry-validated dimension slots, with the QuickBooks Class mapping read through `external_id_column`?
2. Which demographic columns does People Served normalize (city, county, ZIP are certain; age band, household size, race and ethnicity categories need the module's data design)?
3. Fiscal year: an instance config key, or a per-dimension-value column for organizations whose grants run on the funder's year? *2026-12-18:* `report_periods()` reads a new instance key, `fiscal_year_start_month`. Per-grant years remain open, and a report definition's `range` covers them meanwhile.
4. ~~Small-cell suppression threshold: fixed at 5, or a config key?~~ Answered 2026-11-05: config key `report_min_cell_size`, default 5 (decision 6). Still open: should the engine add complementary suppression, and how far? Within one breakdown group (dimension value, bucket, breakdown column) the usual fix also suppresses the next-smallest cell. That does not close subtraction across bucket kinds, rollup levels or overlapping `range` periods (see Small-cell suppression). Since suppression protects output that leaves the instance, a narrower answer may be enough: apply complementary suppression and a single bucket kind only in document and export renderings, and leave live dashboards primary-only.
5. How many accounting slots: two fixed, or a slot count read from the registry at migration time?
6. Should the accounting module and Money and Grants converge into one design, and with registered dimensions, can accounting move into `public` instead of its own schema? (Future research, outside this design.)
7. ~~Should `register_module()` be called by the deployment automation rather than by each module's script, so the automation is the single source of truth for what is installed?~~ Answered 2026-11-20: each install script registers its own module as its last step, in the same transaction as the install, so the registry never names a module whose install failed partway, and installs run by hand or by example init scripts register without the automation. The automation reads `metadata.modules` as the record of what is installed. Since v0.86.1 the script also passes the interface it declared (`register_module(..., p_interface)`; Module Install Support decision 7).
8. ~~Should packs share `metadata.modules` under a `pack:` prefix, or get their own registry table?~~ Answered 2026-11-06: shared registry with the `pack:` prefix (decision 8).

## References

- `docs/notes/DASHBOARD_DESIGN.md`, `docs/development/DASHBOARD_WIDGETS.md`: chart widget contract and the stat-card blocker.
- `docs/notes/ACCOUNTING_ATTRIBUTION_DESIGN.md`: dimensions, rate layer and the deferred funder report.
- `docs/notes/DOCUMENT_TEMPLATE_DESIGN.md`: DOCX and PDF delivery.
- `docs/notes/CUSTOM_PAGES_DESIGN.md`: candidate home for the Reports page.
- `docs/notes/INSTANCE_SETUP_DESIGN.md`: instance config store.
- `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`: interface comparison for install scripts; domain version and schema decisions without a JWT.
- `docs/notes/HHAP_SIZING_COMPARISON.md`: de-identified VIEWs and chart-over-`security_invoker` precedent.
- Sector sources: [2 CFR 200.301 performance measurement summary](https://dof.ca.gov/media/docs/budget/state-fiscal-recovery-fund/Outcomes-and-Outputs-Presentation.pdf), [Urban Institute common outcome framework](https://betterevaluation.org/sites/default/files/411404-Building-a-Common-Outcome-Framework-To-Measure-Nonprofit-Performance.PDF), [EEA Core Indicators Library](https://core-indicators.eeagrants.org/), [Kauffman Foundation outputs and outcomes guide](https://search.issuelab.org/resource/kauffman-foundation-grant-application-guide-developing-expected-outputs-and-outcomes), [AmeriCorps performance measure reporting, 45 CFR 2522.620](https://www.law.cornell.edu/cfr/text/45/2522.620).
