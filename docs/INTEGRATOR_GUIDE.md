# Civic OS Integrator Guide

This guide is for system administrators and integrators setting up and configuring Civic OS instances. If you're a developer building applications **on top of** Civic OS, see `CLAUDE.md` for quick-reference documentation.

**Audience**:
- System administrators deploying Civic OS
- Integrators configuring metadata for custom domains
- Database administrators managing schema and permissions
- DevOps engineers setting up CI/CD pipelines

**Related Documentation**:
- `CLAUDE.md` - Developer quick-reference for building Civic OS apps
- `docs/deployment/PRODUCTION.md` - Production deployment and containerization
- `postgres/migrations/README.md` - Sqitch migrations and schema management
- `docs/AUTHENTICATION.md` - Keycloak setup and RBAC configuration
- `docs/notes/LLM_SCHEMA_ASSISTANT_DESIGN.md` - LLM Schema Assistant architecture

> **⚠️ Schema Assistant Dependency**: This guide is the source of truth for the LLM Schema Assistant's system prompt (`tools/schema-assistant/prompts/system.md`). When adding new patterns, metadata tables, or configuration options here, also update the Schema Assistant's condensed prompt and few-shot examples so the LLM can generate correct SQL for new features.

---

## Table of Contents

- [Metadata Architecture](#metadata-architecture)
- [Built-in PostgreSQL Functions](#built-in-postgresql-functions)
- [Feature Configuration](#feature-configuration)
- [Database Patterns](#database-patterns)
- [Production Considerations](#production-considerations)
- [MCP Server](#mcp-server-v010)

---

## Metadata Architecture

Civic OS uses a metadata-driven architecture where database tables in the `metadata` schema control UI behavior, validation rules, and permissions. Understanding this architecture is essential for configuring instances.

### Entity & Property Configuration

**`metadata.entities`** - Controls how tables are displayed and behave in the UI

Key fields:
- `table_name` (PK) - PostgreSQL table name (from `public` schema)
- `display_name` - Friendly name shown in menu and page titles
- `description` - Optional description shown on List pages
- `sort_order` - Default entity order (lower numbers first): Detail related sections, the MCP entity list, and entities with no sidebar menu node. Sidebar placement, nesting and visibility live in `metadata.menu_nodes` (see [Menu Configuration](#menu-configuration-v0810)); `show_in_sidebar` was removed in v0.81.0
- `search_fields` - TEXT[] array of columns for full-text search
- `show_map` - BOOLEAN - Enable map visualization on List page
- `map_property_name` - Column name with geography data (requires `show_map=true`)
- `show_calendar` - BOOLEAN - Enable calendar visualization on List page
- `calendar_property_name` - Column name with time_slot data (requires `show_calendar=true`)
- `calendar_color_property` - Optional hex_color column for event colors
**Configuration Methods**:
1. Entity Management page UI (`/entity-management`) - Admin-only visual editor
2. SQL INSERT/UPDATE statements - Seed scripts or migrations
3. RPC function: `upsert_entity_metadata()` - Programmatic configuration

**Example**: Configure entity for calendar view
```sql
INSERT INTO metadata.entities (
  table_name,
  display_name,
  description,
  sort_order,
  search_fields,
  show_map,
  map_property_name,
  show_calendar,
  calendar_property_name,
  calendar_color_property
) VALUES (
  'reservations',
  'Reservations',
  'Resource booking system',
  10,
  ARRAY['purpose', 'notes'],  -- Full-text search columns
  FALSE, NULL,                  -- Map disabled
  TRUE, 'time_slot', 'color'   -- Calendar enabled
);
```

**Accessibility note**: Calendar events are keyboard-focusable and activatable (Tab to an event, then Enter/Space to open it) via FullCalendar's `eventInteractive` option. FullCalendar has no keyboard path for drag-selecting a time range to create a new event, so keyboard and screen-reader users create and edit time slots through the standard datetime inputs on the Create/Edit pages — the calendar is an equivalent visualization of records that remain fully reachable via the List and Detail pages.

---

**`metadata.properties`** - Controls how individual columns are displayed and behave

Key fields:
- `table_name`, `column_name` (Composite PK) - Identifies the property
- `display_name` - Custom label (default: column_name with underscores removed)
- `description` - Optional help text shown in forms
- `sort_order` - Field ordering in forms/tables (lower numbers first). A column without a value falls back to its position in the table, so a value you set can tie another column's position. Ties order by column name (since v0.77.3), so set `sort_order` on every column whose order matters.
- `column_width` - Form field width: 1 (half) or 2 (full, default)
- `sortable` - BOOLEAN - Enable column sorting on List pages
- `filterable` - BOOLEAN - Show property in filter bar (supports: ForeignKeyName, Dimension, User, Status, Category, DateTime, DateTimeLocal, Date, Boolean, Money, IntegerNumber)
- `show_on_list` - BOOLEAN - Display in List page table (default: true)
- `show_on_create` - BOOLEAN - Display in Create form (default: true)
- `show_on_edit` - BOOLEAN - Display in Edit form (default: true)
- `show_on_detail` - BOOLEAN - Display in Detail page (default: true)
- `options_source_rpc` - NAME - Custom RPC function name for FK/M:M option loading (v0.44.0). When set, the framework calls this RPC instead of querying the related table. See [Options Source RPC](#options-source-rpc-v0440) section below.
- `depends_on_columns` - NAME[] - Array of form field column names that trigger a re-fetch of `options_source_rpc` when their values change (v0.44.0). Enables cascading dropdowns.
- `fk_search_modal` - BOOLEAN - When true, renders FK fields as a searchable modal instead of a `<select>` dropdown (v0.45.0). For FK fields, requires `join_table` to be set. Also works on M:M synthetic columns (`_m2m`) to enable split-panel multi-select modal. See [FK Search Modal](#fk-search-modal-v0450) and [M:M Search Modal](#mm-search-modal-v0460) sections.
- `show_inline` - BOOLEAN - When true, M:M relationships render inline in the property grid instead of the bottom card (v0.46.0). Only valid on synthetic M:M columns (`_m2m`). Enables buffered save on Edit/Create pages. See [Inline M:M Positioning](#inline-mm-positioning-v0460) section.
- `options_filter_column` - TEXT - Name of a PostgREST computed boolean column function (v0.53.0). When set with `fk_search_modal=true`, the modal appends `?{column}=is.true` as a server-side filter instead of fetching all IDs via `options_source_rpc`. Scales to any dataset size. See [Computed Column Filters](#computed-column-filters-v0530) section.

**Configuration Methods**:
1. Property Management page UI (`/property-management`) - Admin-only visual editor
2. SQL INSERT/UPDATE statements with `ON CONFLICT` for idempotency
3. RPC function: `upsert_property_metadata()` - Programmatic configuration

**Example**: Configure property visibility and filtering
```sql
-- Enable filtering on status dropdown
INSERT INTO metadata.properties (table_name, column_name, filterable)
VALUES ('issues', 'status_id', TRUE)
ON CONFLICT (table_name, column_name) DO UPDATE SET filterable = TRUE;

-- Hide system fields from create/edit forms (keep on detail)
UPDATE metadata.properties
SET show_on_create = FALSE, show_on_edit = FALSE
WHERE column_name IN ('created_at', 'updated_at');

-- Set custom label and half-width display
INSERT INTO metadata.properties (table_name, column_name, display_name, column_width)
VALUES ('issues', 'severity', 'Severity Level', 1)
ON CONFLICT (table_name, column_name) DO UPDATE
  SET display_name = EXCLUDED.display_name, column_width = EXCLUDED.column_width;
```

---

### Common Metadata Pitfalls

**`metadata.properties` is override-only - always INSERT, never UPDATE**

The `schema_properties` VIEW joins `information_schema.columns` with `metadata.properties` via LEFT JOIN. Rows in `metadata.properties` don't exist until you create them - they're overrides, not a complete registry. A plain `UPDATE` will silently affect zero rows.

```sql
-- WRONG - will match 0 rows if no override exists yet
UPDATE metadata.properties SET filterable = TRUE
WHERE table_name = 'issues' AND column_name = 'status_id';

-- CORRECT - creates the override row, or updates it if it exists
INSERT INTO metadata.properties (table_name, column_name, filterable)
VALUES ('issues', 'status_id', TRUE)
ON CONFLICT (table_name, column_name) DO UPDATE SET filterable = EXCLUDED.filterable;
```

**`public.civic_os_users` is a VIEW - use `metadata.civic_os_users` for foreign keys**

The user table lives in the `metadata` schema. The `public.civic_os_users` object is a VIEW (for PostgREST access) and cannot be referenced in foreign key constraints:

```sql
-- WRONG - "is not a table"
user_id UUID REFERENCES civic_os_users(id)

-- CORRECT
user_id UUID REFERENCES metadata.civic_os_users(id)
```

**PostGIS `spatial_ref_sys` table leaks into the API**

PostGIS grants `PUBLIC` read access to `spatial_ref_sys`, which means PostgREST exposes it as an entity. Hide it in your permissions script:

```sql
REVOKE ALL ON spatial_ref_sys FROM PUBLIC, web_anon, authenticated;
```

**Two-layer permission system**

Both layers must be configured for access to work:

1. **PostgreSQL role grants** (`GRANT ... TO authenticated`) - the floor that PostgREST enforces
2. **RBAC metadata** (`metadata.permissions` + `metadata.permission_roles`) - the fine-grained ceiling that RLS policies enforce per-role

If a user gets "permission denied", check the PG grants first. If they can query via SQL but the UI blocks them, check the RBAC metadata.

**A Boolean's checkbox starts at a literal default only**

A checkbox always sends a value, so a Create form can never leave a Boolean to its column default. Since v0.92.1 the checkbox starts checked when the column default is `true` (before, it always started unchecked and saved `false`). An expression default (`DEFAULT is_weekend(now())`) cannot be evaluated in the browser, so that checkbox starts unchecked and saves `false`: set the value in a `BEFORE INSERT` trigger instead if it must come from the database.

---

### Validation System

**`metadata.validations`** - Defines frontend validation rules applied before API submission

Supported validation types:
- `required` - Field must have a value
- `min` / `max` - Numeric range validation (for IntegerNumber, Money)
- `minLength` / `maxLength` - String length validation (for TextShort, TextLong)
- `pattern` - Regex pattern validation (for all text types)
- `fileType` - MIME type validation (for File properties only)
- `maxFileSize` - Size limit in bytes (for File properties only)

Fields:
- `table_name`, `column_name` - Identifies the property
- `validation_type` - One of the types above
- `validation_value` - The constraint value (e.g., "10" for min, "^\\d{5}$" for zip code pattern)
- `error_message` - User-friendly error message shown when validation fails
- `sort_order` - Order of validation checks (lower numbers first)

**Important**: Validation rules are **frontend-only** and can be bypassed. Always add corresponding database constraints (CHECK, NOT NULL, UNIQUE) for security.

**Example**: Add validation rules with backend enforcement
```sql
-- 1. Backend enforcement (CHECK constraint)
ALTER TABLE products
  ADD CONSTRAINT price_positive CHECK (price > 0),
  ADD CONSTRAINT price_max CHECK (price <= 1000000);

-- 2. Frontend validation (immediate UX feedback)
INSERT INTO metadata.validations (table_name, column_name, validation_type, validation_value, error_message, sort_order)
VALUES
  ('products', 'price', 'min', '0.01', 'Price must be greater than zero', 1),
  ('products', 'price', 'max', '1000000', 'Price cannot exceed $1,000,000', 2);

-- 3. Friendly error mapping (for when frontend is bypassed)
INSERT INTO metadata.constraint_messages (constraint_name, table_name, column_name, error_message)
VALUES
  ('price_positive', 'products', 'price', 'Price must be greater than zero'),
  ('price_max', 'products', 'price', 'Price cannot exceed $1,000,000');
```

**Pattern Validation Examples**:
```sql
-- US ZIP code
INSERT INTO metadata.validations (table_name, column_name, validation_type, validation_value, error_message)
VALUES ('addresses', 'zip_code', 'pattern', '^\d{5}(-\d{4})?$', 'ZIP code must be 5 or 9 digits');

-- Username (alphanumeric, 3-20 chars)
INSERT INTO metadata.validations (table_name, column_name, validation_type, validation_value, error_message)
VALUES ('users', 'username', 'pattern', '^[a-zA-Z0-9_]{3,20}$', 'Username must be 3-20 alphanumeric characters');
```

---

### Avoid Dynamic Values in CHECK Constraints

**WARNING**: Do NOT use `CURRENT_DATE`, `NOW()`, or `CURRENT_TIMESTAMP` in CHECK constraints.

CHECK constraints are evaluated on **every INSERT and UPDATE**. If you use dynamic values:
- A row that was valid when created may become invalid later
- ANY update to the row (even unrelated columns) will fail once the constraint condition changes

**Bad Example**:
```sql
-- This blocks ALL updates once the event is < 10 days away!
ALTER TABLE reservations
  ADD CONSTRAINT min_advance_booking
  CHECK (event_date >= CURRENT_DATE + INTERVAL '10 days');
```

**Good Example**:
```sql
-- Use created_at to validate against submission time (immutable)
ALTER TABLE reservations
  ADD CONSTRAINT min_advance_booking
  CHECK (event_date >= created_at::DATE + INTERVAL '10 days');
```

**Alternative Approaches** for time-based validations that should only apply at creation:
1. **Use `created_at`** as the reference point (recommended - simple and declarative)
2. **Use a trigger** with `TG_OP = 'INSERT'` check (more flexible but more code)
3. **Validate in an RPC function** instead of a constraint (for complex business logic)

---

**`metadata.constraint_messages`** - Maps database constraint names to user-friendly error messages

When database constraints are violated (CHECK, UNIQUE, FOREIGN KEY, EXCLUSION), PostgreSQL returns cryptic error messages like `"23514: new row violates check constraint"`. This table maps constraint names to friendly messages that users see in the UI.

**How It Works** (Implemented in v0.9.0):
1. Frontend preloads constraint messages at startup via `public.constraint_messages` view
2. Messages are cached in `SchemaService` alongside entities and properties
3. When a constraint error occurs, `ErrorService` extracts the constraint name from the PostgreSQL error
4. The cached message is looked up and displayed to the user
5. Cache is refreshed on navigation when `schema_cache_versions` detects changes
6. Since v0.85.0 the view translates `error_message` through `metadata.t()` (source type `constraint_message`, key = the constraint name), so a message can be translated at `/admin/translations` under **Error messages**. Rows without a translation show the stored English text.

A trigger can raise a friendly error the same way a CHECK constraint does: raise SQLSTATE `23514` with a message in PostgreSQL's own form, `... violates check constraint "<name>"`, and add a `constraint_messages` row for `<name>`. The frontend finds the name in that text. The framework guards `tree_parent_cycle` and `dimension_row_delete` (v0.85.0) work this way, with `table_name = '*'` because they apply to any table.

**Supported Error Codes**:
- `23514` - CHECK constraint violations
- `23P01` - Exclusion constraint violations (e.g., overlapping time slots)
- `23505` - UNIQUE constraint violations (future support)
- `23503` - FOREIGN KEY violations (future support)

Fields:
- `constraint_name` (PK) - PostgreSQL constraint name
- `table_name` - Table where constraint is defined
- `column_name` - Column involved (NULL for multi-column constraints)
- `error_message` - User-friendly message shown in UI

**Example**: Map constraints to friendly errors
```sql
-- CHECK constraints
INSERT INTO metadata.constraint_messages (constraint_name, table_name, column_name, error_message)
VALUES
  ('age_minimum', 'users', 'age', 'You must be at least 18 years old'),
  ('valid_email_domain', 'users', 'email', 'Email must be from an authorized domain');

-- UNIQUE constraints (currently falls back to generic "Record must be unique")
INSERT INTO metadata.constraint_messages (constraint_name, table_name, column_name, error_message)
VALUES
  ('users_email_key', 'users', 'email', 'An account with this email address already exists'),
  ('issues_ticket_number_key', 'issues', 'ticket_number', 'This ticket number is already in use');

-- FOREIGN KEY constraints (currently falls back to generic error)
INSERT INTO metadata.constraint_messages (constraint_name, table_name, column_name, error_message)
VALUES
  ('issues_assigned_to_fkey', 'issues', 'assigned_to', 'Cannot delete user: they have assigned issues');

-- EXCLUSION constraints (v0.9.0+, used for TimeSlot overlap prevention)
INSERT INTO metadata.constraint_messages (constraint_name, table_name, column_name, error_message)
VALUES
  ('no_overlapping_reservations', 'reservations', 'time_slot',
   'This time slot is already booked. Please select a different time or check the calendar for availability.');
```

**Finding Constraint Names**: Query `pg_constraint` to find constraint names in your database:
```sql
SELECT conname, conrelid::regclass AS table_name, contype
FROM pg_constraint
WHERE conrelid::regclass::text = 'your_table_name';
-- contype: 'c' = CHECK, 'u' = UNIQUE, 'f' = FOREIGN KEY, 'x' = EXCLUSION
```

---

### RBAC System

**`metadata.roles`** - Defines authorization roles

Fields:
- `id` (SERIAL PK) - Unique role identifier
- `role_key` (VARCHAR, UNIQUE, immutable) - Programmatic identifier used in JWT matching, SQL lookups, and permission checks. Auto-generated from `display_name` on INSERT (snake_case). Cannot be changed after creation.
- `display_name` - Human-readable label shown in UI. Can be freely renamed without breaking RBAC.
- `description` - Optional description of role's purpose

**Default Roles** (created in baseline migration):
- `anonymous` - Unauthenticated users
- `user` - Authenticated users (basic access)
- `editor` - Can create and edit records
- `admin` - Full access including admin pages

#### Anonymous Access Patterns

The `web_anon` PostgreSQL role controls what unauthenticated users can see. Two patterns are available:

| Pattern | Use Case | Anonymous Experience |
|---------|----------|---------------------|
| **Grant SELECT to `web_anon`** | Public data (events, locations, reports) | Can browse list/detail pages |
| **No grants to `web_anon`** | Sensitive data (payments, private records) | "Sign in to view" prompt |

**Recommendation**: Grant `web_anon` SELECT on most tables for public browsing. Withhold for:
- Payment/financial tables
- Private user information
- Draft/unpublished content

**Example - Public table:**
```sql
GRANT SELECT ON public.events TO web_anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.events TO authenticated;
```

**Example - Sensitive table (no anonymous access):**
```sql
-- No web_anon grant = table invisible to anonymous users
GRANT SELECT, INSERT, UPDATE, DELETE ON public.payments TO authenticated;
```

**Why this matters**: When `web_anon` has no privileges on a table, PostgreSQL's `information_schema` doesn't expose the table at all. This means:
1. The table won't appear in `schema_entities` for anonymous users
2. Attackers can't even enumerate that the table exists
3. This provides stronger security than RLS-based blocking alone

---

**Creating Custom Roles**:
```sql
-- Via SQL (role_key auto-generated as 'moderator' from display_name)
INSERT INTO metadata.roles (display_name, description)
VALUES ('Moderator', 'Can review and approve submissions');

-- Via RPC (returns role_key for programmatic use)
SELECT create_role('Content Moderator', 'Can review and approve submissions');
-- Returns: { success: true, role_id: 5, role_key: 'content_moderator' }
```

**Helper function**: Look up a role ID by its stable key:
```sql
SELECT get_role_id('moderator');  -- Returns the role's SMALLINT id
```

---

**`metadata.permissions`** - Defines available permissions for tables

Fields:
- `id` (SERIAL PK) - Unique permission identifier
- `table_name` - PostgreSQL table name
- `permission` - Enum, lowercase: 'create', 'read', 'update', 'delete'

**Permissions are automatically created** when tables are discovered by the schema service. You rarely need to manually insert into this table.

---

**`metadata.permission_roles`** - Junction table mapping roles to permissions

Fields:
- `role_id` (FK to roles) - Role being granted permission
- `permission_id` (FK to permissions) - Permission being granted

A row grants the permission; there is no deny row. Revoking deletes the row.

**Configuration Methods**:
1. Permissions page UI (`/permissions`) - Admin-only matrix editor
2. RPC function: `set_role_permission(role_id, table_name, permission, enabled)` - Programmatic configuration

**Example**: Grant permissions to custom role
```sql
-- Grant moderator role read and update on issues table
-- Use get_role_id() helper or role_key for stable lookups
SELECT set_role_permission(
  get_role_id('moderator'),
  'issues',
  'read',
  TRUE
);

SELECT set_role_permission(
  get_role_id('moderator'),
  'issues',
  'update',
  TRUE
);
```

**Keycloak Integration**: Roles must be configured in Keycloak and included in JWT tokens. See `docs/AUTHENTICATION.md` for setup instructions.

---

### File Storage System

**`metadata.files`** - Tracks uploaded files stored in S3-compatible storage (RustFS for development, AWS S3 for production)

Fields:
- `id` (UUID PK) - Unique file identifier (referenced by entity FKs)
- `original_filename` - User's original filename
- `s3_key` - S3 object key (path in bucket: `{entity_type}/{entity_id}/{file_id}/original.{ext}`)
- `mime_type` - Content type (e.g., 'image/jpeg', 'application/pdf')
- `size_bytes` - File size for quota enforcement
- `thumbnail_status` - Enum: 'pending', 'processing', 'completed', 'failed', 'not_applicable'
- `entity_table`, `entity_id` - Back-reference to owning entity
- `created_by` (UUID FK) - User who uploaded the file
- `deleted_at`, `deleted_by`, `deleted_reason_id`, `objects_purged_at` (v0.97.0) - Soft-delete state; see Deleting Files and Retention Jobs below

**File Storage Architecture** (v0.10.0+):

Civic OS provides a complete file upload workflow; the database signs uploads and file URLs, and the consolidated worker processes thumbnails:

1. **Upload signing** (v0.88.0, in the database): the frontend calls `request_file_upload()`, which returns a presigned PUT synchronously, then `create_file_record()`, which accepts only an upload the database issued to the same user. Before v0.88.0 a worker job signed uploads and the frontend polled for the URL.

2. **Thumbnail Worker**: Processes uploaded images and PDFs asynchronously
   - Listens for file creation events via PostgreSQL NOTIFY
   - Generates 3 thumbnail sizes for images (150x150, 400x400, 800x800) using libvips
   - Extracts first page of PDFs as thumbnail (400x400) using pdftoppm
   - White background letterboxing preserves aspect ratio
   - Stores thumbnails in S3: `{entity_type}/{entity_id}/{file_id}/thumb-{size}.jpg`

3. **Property Types**: `FileImage`, `FilePDF`, `File` detected from validation metadata
   - UI automatically shows thumbnails, lightbox viewers, and download links
   - Validation enforced via `fileType` and `maxFileSize` in `metadata.validations`

**Deployment Requirements**:
- S3-compatible storage (RustFS, MinIO, AWS S3, DigitalOcean Spaces)
- Consolidated Worker container (thumbnail generation, file reconcile, notifications; publishes the S3 settings the database signs with)
- PostgreSQL with River tables (`metadata.river_job`, `metadata.river_leader`)
- Environment variables: `S3_ENDPOINT`, `S3_BUCKET`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `DB_MAX_CONNS`

**Files attached on Create pages** (v0.87.0): a file chosen before the record exists is uploaded at once and staged under `{entity_type}/_new/{file_id}/`; the record saves its id like any other column. The consolidated worker's file reconcile job then moves it to `{entity_type}/{entity_id}/{file_id}/` and deletes staged files no record references after `FILE_ORPHAN_TTL` (default 7 days). It finds file columns from their foreign keys to `metadata.files(id)`, so a new file column needs nothing beyond that foreign key (and its index). Configure it with `FILE_RECONCILE_INTERVAL` (default `5m`, `0` disables) and `FILE_ORPHAN_TTL` on the worker. On AWS the worker's IAM policy needs `s3:DeleteObject` (new in v0.87.0). See `docs/development/FILE_STORAGE.md` (Staged Uploads and File Reconcile).

**Implementation Guide**: See `docs/development/FILE_STORAGE.md` for complete setup instructions including adding file properties to your schema, validation configuration, and deployment examples.

**Signed File URLs and Private Files** (v0.88.0): files are private by default. `public.files` returns `url`, `thumb_small_url`, `thumb_medium_url`, `thumb_large_url` and `download_url`, signed in SQL for private files after RLS on `metadata.files` has filtered the rows, so a caller who cannot see a file gets no URL, and URLs expire (valid at least 15 minutes after they are read; a file keeps the same URL for 5 minutes, so browsers cache it). `download_url` downloads under the file's name. Only static assets are public (`is_public`, direct URLs and `public-read` objects), because emails and dashboards need stable addresses. To show a file to anonymous visitors, grant `read` on its entity to the `anonymous` role: they then get signed URLs for the rows RLS lets them read. Who gets a file's URL follows the `metadata.files` policy: admins, the uploader, every role holding `read` on the file's entity, and anyone RLS lets see the owning record. Holding `read` on an entity therefore shows **all** of its files, even where row RLS narrows the records to their owners; for owner-only records such as ID documents, grant `read` only to staff and let owners reach their own files through record RLS (the neighborhood-hub example does this for `borrowers`). Never build a URL from the `s3_*` key columns in custom SQL, templates or apps; read the view's URL columns. The worker publishes its S3 settings at startup (`/admin/config`, File storage); until then URLs are NULL and uploads fail with a translated "File storage is not set up yet". After upgrading, run `consolidated-worker privatize-acls` to make older objects private. See `docs/development/FILE_STORAGE.md` (Signed URLs and Private Files) and `docs/notes/SIGNED_FILE_URLS_DESIGN.md`.

#### Deleting Files and Retention Jobs (v0.97.0)

A deleted file keeps its `metadata.files` row as the record of what was there, who deleted it, when and why; the consolidated worker deletes its objects (the original and the thumbnails). Records that still reference it keep a valid foreign key, and the app shows the file's name with a "Deleted" chip and the reason. `public.files` adds `deleted_at`, `deleted_reason_key`, `deleted_reason`, `deleted_reason_description` and `objects_purged_at`, and returns NULL URLs for a deleted file.

Reasons are the core category group `file_deleted_reason`, translated like any category:

| Key | Set by | Objects deleted |
|---|---|---|
| `deleted` | `delete_file_record(p_file_id)`: the uploader or an admin (`42501` otherwise); `/admin/files` has a Delete button | at the worker's next tick |
| `unreferenced` | the worker, for a file replaced or cleared on an Edit page, or whose record was deleted | after `FILE_ORPHAN_TTL` (default 7 days); restored if a record references it again first |
| `retention` | your SQL, through `metadata.delete_file()` | after `FILE_ORPHAN_TTL` |

You may add reason keys to the group; they behave like `retention`. Do not delete or re-key the three core rows (issue #243 will protect them).

**Record delete, replace and clear.** Nothing to set up. The worker marks a file `unreferenced` when it was uploaded for a file or PhotoGallery column (`property_name`), is more than a day old, and no foreign key to `metadata.files` anywhere holds it. Files uploaded through action parameters, static assets and files without a `property_name` are never swept: delete them explicitly. Gallery rows outlive a deleted record, so their files are not swept yet.

**Retention jobs.** For time-based cleanup, write a scheduled job (Scheduled Jobs System) whose function calls `metadata.delete_file(file_id, 'retention')`:

- `delete_file()` is not exposed through PostgREST and is closed to `PUBLIC`: call it from a `SECURITY DEFINER` function with a fixed `search_path`, and revoke `EXECUTE` on that function from `PUBLIC`.
- The reason is required. `NULL`, `unreferenced` and unknown keys raise `22023`; an unknown file raises `P0002`. It returns `false` for a file already deleted, so a job can run any number of times.
- Keep the period in an `instance_config` key (Instance Configuration) so operators change it at `/admin/config`.
- The record that held the file is untouched. Clear its column yourself only if the record should stop showing the deleted file.
- To undo a bad run, clear `deleted_at` and `deleted_reason_id` on the affected rows before `FILE_ORPHAN_TTL` passes. After the purge the objects are gone.

client-intake ships a working job: `init-scripts/35_consent_evidence_retention.sql` deletes the evidence of consents revoked or expired more than `consent_evidence_retention_days` (default 365) ago. See `docs/development/FILE_STORAGE.md` (Deleting Files) and `docs/notes/FILE_DELETE_DESIGN.md`.

---

### User System

**`metadata.civic_os_users`** (PUBLIC view) - User profile data visible to all authenticated users

Fields:
- `id` (UUID PK) - User identifier (from Keycloak 'sub' claim on first login)
- `display_name` - User's display name (bootstrapped from Keycloak on first login; managed in Civic OS thereafter)

This is a **view** combining data from `metadata.civic_os_users` (public profile) and `metadata.civic_os_users_private` (private contact info).

**`metadata.civic_os_users_private`** (PRIVATE table) - Sensitive user data with row-level security

Fields:
- `user_id` (UUID PK FK) - References civic_os_users.id
- `full_name` - Full legal name (bootstrapped from Keycloak on first login)
- `email` - Email address (bootstrapped from Keycloak on first login)
- `phone` - Phone number (managed in Civic OS only; not synced from Keycloak since v0.65.0)

**Privacy Model**:
- Private fields are NULL in `civic_os_users` view unless:
  - User is viewing their own record (`user_id = current_user_id()`), OR
  - User has `civic_os_users_private:read` permission

**Data Sync** (v0.74.0+): User data is bootstrapped from Keycloak JWT on **first login only** via `refresh_current_user()` RPC. After initial creation, Civic OS is the sole authority — users update profiles via the `/profile` page (`update_own_profile()` RPC), admins via User Management (`update_user_info()` RPC). Both paths sync changes back to Keycloak via the trigger + worker pipeline. Roles are also first-login-only; admin role assignment/revocation flows one way: Civic OS → Keycloak.

### User Provisioning (v0.31.0+)

Admin and manager users can create new user accounts directly from the Civic OS UI. The system provisions users asynchronously via a Go worker that creates the Keycloak account, assigns roles, and syncs profile data back to Civic OS.

**`metadata.user_provisioning`** - Tracks user creation requests through their lifecycle

Key fields:
- `id` (SERIAL PK) - Provisioning request identifier
- `email` - New user's email address (unique among active requests)
- `first_name`, `last_name` - User's name
- `phone` - Optional phone number
- `initial_roles` - NAME[] array of roles to assign (validated against `metadata.roles`)
- `status` - Lifecycle state: `pending` → `processing` → `completed` or `failed`
- `error_message` - Error details when status is `failed`
- `keycloak_user_id` - UUID assigned by Keycloak after successful creation
- `send_welcome_email` - BOOLEAN - Whether Keycloak sends a set-password email
- `requested_by` - UUID FK to the admin/manager who initiated the request

**Status Lifecycle**:
| Status | Meaning |
|--------|---------|
| `pending` | Request created, waiting for worker to pick up |
| `processing` | Worker is creating Keycloak user and syncing data |
| `completed` | User successfully created in Keycloak and synced to Civic OS |
| `failed` | Worker encountered an error (see `error_message`). Can be retried by setting status back to `pending` |

**`public.managed_users`** (VIEW) - Read-only UNION view combining active users from `civic_os_users` with pending/failed provisioning records. Provides PostgREST-native filtering and pagination for the User Management page. Columns: `id`, `display_name`, `full_name`, `email`, `phone`, `roles`, `status`, `error_message`, `created_at`, `provision_id`. Excluded from `schema_entities` to avoid sidebar/ERD pollution.

**Mutation RPCs** (follow the admin page pattern: VIEW for reads, RPCs for mutations):
- `create_provisioned_user(p_email, p_first_name, p_last_name, p_phone, p_initial_roles, p_send_welcome_email)` - Create a provisioning request. Validates roles and delegation, returns `{success, provision_id}` or `{success, error}`
- `retry_user_provisioning(p_provision_id BIGINT)` - Retry a failed provisioning request. Resets to pending and re-enqueues River job
- `bulk_provision_users(p_users JSON)` - Bulk create provisioning requests. Accepts JSON array, returns `{success, created_count, error_count, errors}`

**Role Management RPCs**:
- `assign_user_role(p_user_id UUID, p_role_name TEXT)` - Assign a role to an existing user (respects delegation)
- `revoke_user_role(p_user_id UUID, p_role_name TEXT)` - Remove a role from a user (respects delegation)
- `get_manageable_roles()` - Returns roles the current user can assign (admins see all non-system roles; managers see delegated roles only)
- `can_manage_role(p_role_name TEXT)` - Check if current user can assign a specific role

**Worker Processing** (consolidated worker):
1. Worker picks up `provision_keycloak_user` job from River queue
2. Creates user in Keycloak via Admin REST API (using service account credentials)
3. Assigns requested roles in Keycloak
4. Optionally triggers welcome email (Keycloak "execute actions" API)
5. Syncs user to `civic_os_users` and `civic_os_users_private` tables
6. Updates provisioning record with `status = 'completed'` and `keycloak_user_id`

**Admin access** (v0.80.2): the user management RPCs, the `user_roles` manager policy and the User Management page admit `is_admin()` as well as `civic_os_users_private` permissions, so admins keep access even if those grants are revoked. `has_permission()` itself has no admin bypass and admin does not inherit from `user`: when you revoke a permission from `user`, grant it to `admin` explicitly if admins should keep it (the Permissions page warns first). See `docs/development/PERMISSIONS_MODEL.md` (Anti-Patterns).

**UI**: User Management page at `/admin/users` (admin-only). Features search, status filter, role filter, create modal with role selection, edit user info, retry for failed provisioning, and bulk import from Excel.

**Bulk Import** (v0.31.0+): The "Import Users" button opens an Excel import wizard that validates and submits users via the `bulk_provision_users` RPC. Features:
- Excel template download with Available Roles reference sheet
- Client-side validation for email format, phone (10-digit), and boolean fields
- Comma-separated role names (e.g., `user, editor`) parsed into arrays
- Partial success handling - shows which users were created and which failed with per-row errors
- Defaults: roles → `['user']`, send_welcome_email → `true` when not specified

Uses the `CustomImportConfig` abstraction from the Import/Export system (see `docs/development/IMPORT_EXPORT.md` for developer details).

### Role Delegation (v0.31.0+)

Controls which roles can assign or revoke which other roles. This enables non-admin users (e.g., managers) to manage user roles within their authorized scope.

**`metadata.role_can_manage`** - Junction table defining delegation relationships

Fields:
- `manager_role_id` (SMALLINT FK) - The role that can manage
- `managed_role_id` (SMALLINT FK) - The role being managed
- Composite PK on `(manager_role_id, managed_role_id)`

**Default Seed Data** (created in v0.31.0 migration):
- `admin` can manage: `user`, `editor` (and any custom roles)
- `manager` can manage: `user`, `editor`

**Important**: The `anonymous` role is excluded from role delegation entirely. It exists only for table-level permissions (controlling what unauthenticated users can see) and should never be assigned to or managed by users.

**Key RPCs**:
- `set_role_can_manage(p_manager_role_id, p_managed_role_id, p_enabled)` - Admin-only. Enable or disable a delegation relationship
- `get_role_can_manage(p_manager_role_id)` - Returns which roles a given role can manage

**Role Lifecycle**:
- `create_role(display_name, description)` - Creates a role, auto-generates `role_key` (snake_case from display_name), and enqueues a `sync_keycloak_role` job to create it in Keycloak. Returns `{ success, role_id, role_key }`.
- `delete_role(role_id)` - Deletes a custom role (built-in roles with `role_key` in `admin`, `user`, `anonymous` are protected via both RPC check and database trigger) and enqueues a Keycloak sync job to remove it. User assignments CASCADE automatically. Returns `{ success, message, affected_users }` where `affected_users` is the count of users who had this role.
- `get_role_id(role_key)` - Returns role's SMALLINT id by its stable key
- `metadata.get_users_by_role(role_keys[])` - Returns user IDs for all users holding any of the given roles. Internal helper (not exposed via PostgREST API) - call from SECURITY DEFINER functions.
- `metadata.send_notification_to_role(role_keys[], template, entity_type, entity_id, entity_data, channels)` - Sends a notification to every user holding any of the given roles. Returns count. Internal helper - call from SECURITY DEFINER functions.

**UI**: "Role Delegation" tab on the Permissions page (`/permissions`). Shows a checkbox matrix where admins configure which roles can manage which. The "Delete Selected Role" button allows removing custom roles.

---

### Dashboard System

**Status**: Phase 2 - Filtered list and map widgets complete, management UI in progress

**`metadata.dashboards`** - Dashboard definitions

Fields:
- `id` (SERIAL PK) - Unique dashboard identifier
- `dashboard_key` (TEXT, unique, nullable, v0.104.0) - Stable name for scripts, the same on every instance: a lowercase letter, then lowercase letters, digits and underscores, at most 63 characters. Write-once: a dashboard without a key can be given one, and a key that is set cannot be changed or cleared (`22023`). See Dashboard keys below
- `display_name` - Dashboard name shown in selector
- `description` - Optional description
- `is_default` (BOOLEAN, default `false`) - System default dashboard (at most one may be true)
- `is_public` (BOOLEAN, default `true`) - Visible to all users (false = visible to the creator, admins and roles granted through `dashboard_roles`)
- `created_by` (UUID FK, nullable) - Dashboard owner
- `sort_order` (INT, default `0`) - Ordering in dashboard selector (lower numbers first)
- `show_title` (BOOLEAN, default `true`) - Show the dashboard's name and description above its widgets
- `show_in_selector` (BOOLEAN, default `true`, v0.82.0) - `false` leaves the dashboard out of the dashboard selector while it stays reachable (see Unlisted dashboards below)
- `created_at`, `updated_at` (TIMESTAMPTZ) - Set by triggers

Every column except `description`, `created_by` and `dashboard_key` is `NOT NULL` (v0.82.0); omit a column to take its default rather than writing `NULL`. The v0.82.0 migration replaced existing NULLs with what the framework already read them as: `is_public` and `is_default` became `false` (a NULL `is_public` was already private), and a NULL `sort_order` became one past the largest `sort_order` + 10, which keeps those dashboards last.

**`metadata.widget_types`** - Registry of available widget types

Pre-populated types:
- `markdown` - Static content with markdown formatting (Phase 1, ✅ implemented)
- `filtered_list` - Dynamic entity lists with filters (Phase 2, ✅ implemented)
- `map` - Interactive maps with filtered geographic data (Phase 2, ✅ implemented)
- `calendar` - Interactive calendar for time_slot entities (Phase 2, ✅ implemented)
- `dashboard_navigation` - Sequential prev/next navigation for storymaps (Phase 2, ✅ implemented). Optional `size` (`xs` default, `sm`, `md`, `lg`) sizes every button and chip together (v0.77.1+)
- `nav_buttons` - Flexible navigation buttons with icons and styles (Phase 2, ✅ implemented)
- `stat_card` - One number from a registered report, with its unit, period and a comparison badge (v0.99.0, ✅ implemented). See Reports under Scripting Instance Changes and `docs/development/DASHBOARD_WIDGETS.md` (StatCardWidgetConfig)
- `query_result` - Results from database views or RPCs (Phase 5, planned)

**`metadata.dashboard_widgets`** - Widget configurations using hybrid storage pattern

Fields:
- `id` (SERIAL PK) - Unique widget identifier
- `dashboard_id` (FK) - Parent dashboard
- `widget_type` (FK) - Type from widget_types table
- `title` - Widget title displayed in card header
- `sort_order` - Position on dashboard (lower numbers first)
- `entity_key` - Optional table name for filtered_list and map widgets
- `refresh_interval_seconds` - Optional auto-refresh interval (NULL = no refresh, deferred to Phase 3)
- `width` - Widget width in DaisyUI grid units (1 = half-width, 2 = full-width)
- `height` - Widget height in DaisyUI grid units (1-3)
- `config` (JSONB) - Widget-specific configuration

**Hybrid Storage Pattern**: Common fields (entity_key, title, refresh_interval, width, height) are typed columns for efficient queries. Widget-specific settings (e.g., markdown content, filter expressions, map options) are stored in JSONB `config` field for flexibility.

**Filtering by Status or Category key**: `filters[].column` accepts `<column>.status_key` or `<column>.category_key` on `filtered_list`, `map`, `chart` and `calendar` widgets, so the config holds a stable key and not an environment-specific id. Allowed operators are `eq`, `neq`, `not.eq`, `in` and `not.in`; `in` and `not.in` take an array of keys. A filter that cannot be resolved shows an error on the widget and sends no data request. See `docs/development/DASHBOARD_WIDGETS.md` (Filtering by Status or Category Key).

**Dashboard visibility by role** (v0.80.3): `metadata.dashboard_roles(dashboard_id, role_id, mode, priority)` decides who sees a dashboard that is not public. One rule, `metadata.dashboard_visible()`, serves `get_dashboards()`, `get_dashboard()`, `get_user_default_dashboard()` and RLS on `metadata.dashboards` and `metadata.dashboard_widgets`, so the selector, a direct URL and a PostgREST query agree. A user sees a dashboard when any of these holds:
- the user is an admin (`is_admin()`; admins see every dashboard, including other people's private ones);
- the user created it (`created_by` is the real signed-in user id);
- `is_public` is true;
- the user holds a role with a `dashboard_roles` row for it, in either mode.

A direct link to a dashboard the caller may not see (or one that does not exist; the page does not tell them apart, so ids do not leak) shows "This dashboard isn't available" with a link to the home dashboard, and a Log In button for anonymous visitors, not a load failure (v0.86.4).

Rows only grant; **`is_public = false` is the only restriction switch**. Modes: `show` lets a role see the dashboard; `default` also makes it that role's landing dashboard. They are separate rows (primary key `dashboard_id, role_id, mode`), so a role can hold both on one dashboard; a default grants visibility too, so a role with a default needs no show row. `priority` orders defaults when a user holds several roles (higher wins). A role has at most one default dashboard. Roles are matched on `role_key` against `get_user_roles()`, which reads the JWT roles, honors role impersonation, and returns `anonymous` for signed-out visitors.

Common patterns:

| Who sees it | `is_public` | Rows |
|-------------|-------------|------|
| Everyone | `true` | none needed |
| Some roles only | `false` | a row per role (admins and the creator always see it) |
| Signed-in users only | `false` | a `user` row |
| Signed-out visitors only | `false` | an `anonymous` row |

`user` is not a framework role: it comes from the Keycloak realm's default roles, which put it in every signed-in user's JWT. A realm without it makes a `user` row match nobody.

```sql
-- Staff dashboard for two roles; admins still see it
UPDATE metadata.dashboards SET is_public = FALSE WHERE dashboard_key = 'staff_home';
SELECT public.set_dashboard_roles(id, ARRAY['staff', 'manager'])                      -- mode 'show'
  FROM metadata.dashboards WHERE dashboard_key = 'staff_home';
-- Make it the landing dashboard of the staff role (priority breaks ties between roles)
SELECT public.set_dashboard_roles(id, ARRAY['staff'], 'default', 90)
  FROM metadata.dashboards WHERE dashboard_key = 'staff_home';
-- Clear one mode (NULL or an empty array)
SELECT public.set_dashboard_roles(id, NULL, 'show')
  FROM metadata.dashboards WHERE dashboard_key = 'staff_home';
```

`set_dashboard_roles(dashboard_id, role_keys, mode DEFAULT 'show', priority DEFAULT 0)` is admin only and replaces the dashboard's rows of that mode. `show` replaces only this dashboard's show rows and never touches default rows. `default` writes through `metadata.dashboard_role_defaults` (upsert on `role_id`, delete to clear), whose triggers maintain `dashboard_roles`. Because a role has one default, it moves each listed role's default from any other dashboard, as the legacy upsert did; `priority` is one value per call, which is enough because it only orders defaults on different dashboards. It rejects unknown role keys, unknown dashboards and other modes. It needs a signed-in admin JWT, so init scripts (which run without one) write `show` rows into `metadata.dashboard_roles` directly. Write `default` rows through `set_dashboard_roles()` or `dashboard_role_defaults`, never by inserting into `dashboard_roles` directly, or the legacy table goes stale. `metadata.dashboard_roles` is readable and writable by admins only.

**Landing dashboard** (`get_user_default_dashboard()`): the user's saved preference if still visible, then the highest-priority role default, then the `is_default` public dashboard (each checked for visibility before it is returned), then the first dashboard the user can see (listed dashboards first, then by `sort_order`, then `id`).

**Unlisted dashboards** (v0.82.0): `show_in_selector = false` leaves a dashboard out of the navbar's dashboard selector. It changes nothing else: whoever can see the dashboard (the rule above) can still open it by direct link (`/dashboard/:id`), from a `dashboard_navigation` or `nav_buttons` widget, and as a landing dashboard. Use it for drill-down pages, the later chapters of a storymap, or a role's landing page that doesn't need a second entry in the menu. It is not access control: to hide a dashboard from some people, use `is_public = false` and `dashboard_roles`.

**Dashboards in the sidebar menu** (v0.83.0): a dashboard can also sit in the sidebar, as a dashboard node or as the link of a module heading, shown only to callers who can see it. Menu placement is independent of `show_in_selector` and of access. See [Dashboards in the menu](#dashboards-in-the-menu-v0830).
- `get_dashboards()` returns every visible dashboard with its `show_in_selector`, and the selector filters, so it can still name an unlisted dashboard that is open. `get_dashboard()` returns the flag too.
- Landing: a saved preference, a role default and the `is_default` dashboard may be unlisted (a landing-only dashboard for a role is a common use). The last tier prefers listed dashboards, so a user with no default does not land on a drill-down page; it returns an unlisted one only when nothing listed is visible.
- The selector keeps its "Default Dashboard" entry when every visible dashboard is unlisted.
- Admins see the same list as everyone else.

```sql
-- Reachable from the Operations dashboard's nav buttons, but not listed in the selector
UPDATE metadata.dashboards SET show_in_selector = FALSE WHERE dashboard_key = 'operations_drilldown';
-- A landing-only dashboard for the staff role
UPDATE metadata.dashboards SET show_in_selector = FALSE WHERE dashboard_key = 'staff_home';
SELECT public.set_dashboard_roles(id, ARRAY['staff'], 'default', 90)
  FROM metadata.dashboards WHERE dashboard_key = 'staff_home';
```

See `examples/storymap/init-scripts/08_storymap_unlisted_chapters.sql` for a working example.

**Impersonation and the creator clause**: the creator clause uses the real user id, while role matching follows the impersonated roles. An admin impersonating a role still sees dashboards they created and, because `is_admin()` follows the JWT roles, otherwise sees what that role sees. The dashboard selector refetches, and the dashboard page reloads (the default on `/`, `get_dashboard` on `/dashboard/:id`, so a dashboard the new roles cannot see shows "not found"), when impersonation starts, stops or changes and on login or logout.

**`metadata.dashboard_role_defaults` (deprecated)**: the v0.37.0 table that maps a role to its default dashboard remains writable, so seeds that upsert into it keep working. Triggers copy each insert, update and delete into `dashboard_roles` as a `default` row (one way only). Existing rows were copied by the v0.80.3 migration. Use `set_dashboard_roles()` for new work. Reverting the migration rebuilds the legacy table from the `default` rows and drops `show` rows.

**Dashboard keys** (v0.104.0): dashboard ids differ between instances and admins rename dashboards, so a script finds a dashboard by its `dashboard_key`. The key is for scripts: links, menu nodes and `dashboard_roles` still store the id, and the app never shows the key. `get_dashboards()` and `get_dashboard()` return it, `NULL` for a dashboard without one.

- **Re-running a script**: upsert the dashboard by key, then replace its widgets, as the example below does. The dashboard keeps its id, so links, menu placement, role grants, saved user preferences and the translations of its name and description stay. The script's values win: a name an admin changed goes back to the script's, unless you leave `display_name` out of `DO UPDATE SET`. Always leave out `is_public` and `is_default`: writing `is_public = TRUE` back would open a dashboard an admin had restricted to everyone, signed-out visitors included, and `is_default` would undo an admin's choice of landing dashboard. The replaced widgets get new ids, so translated widget titles (`dashboard.<id>.widget.<widget id>.title`) have to be inserted again after them.
- **Adopting a dashboard that has no key**: give it one before the script that upserts it runs, or the upsert adds a second dashboard. Match on the name the dashboard has on that instance and only while no dashboard has the key, so running it again changes nothing, even after an admin made another dashboard with that name:

  ```sql
  UPDATE metadata.dashboards SET dashboard_key = 'operations'
   WHERE display_name = 'Operations Dashboard' AND dashboard_key IS NULL
     AND NOT EXISTS (SELECT 1 FROM metadata.dashboards WHERE dashboard_key = 'operations');
  ```

  If two dashboards share the name before either has the key, the unique constraint refuses the update; match on the id instead.
- **Deleted dashboards**: deleting a dashboard frees its key, and Civic OS keeps no record of it. A script that upserts by key therefore creates the dashboard again after an admin deleted it. If that matters, have the script check its own record of what it installed first.

Every example ships a script that gives its dashboards keys, for instance `examples/pothole/init-scripts/18_dashboard_keys.sql`.

**Creating Dashboards** (safe to run again):
```sql
-- 1. Create the dashboard, or update the one that has this key
DO $$
DECLARE v_dashboard_id INT;
BEGIN
  INSERT INTO metadata.dashboards (dashboard_key, display_name, description, is_default, is_public, sort_order)
  VALUES ('operations', 'Operations Dashboard', 'Real-time system metrics', FALSE, TRUE, 10)
  ON CONFLICT (dashboard_key) DO UPDATE SET
    display_name = EXCLUDED.display_name,
    description  = EXCLUDED.description,
    sort_order   = EXCLUDED.sort_order   -- not is_public or is_default: an admin may have changed them
  RETURNING id INTO v_dashboard_id;

  -- Widgets have no key: replace them all
  DELETE FROM metadata.dashboard_widgets WHERE dashboard_id = v_dashboard_id;

  -- 2. Add markdown widget
  INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, title, config, sort_order, width, height)
  VALUES (
    v_dashboard_id,
    'markdown',
    NULL,  -- No title for header-only markdown
    jsonb_build_object(
      'content', E'## Operations Overview\n\nMonitor system health and metrics below.',
      'enableHtml', false
    ),
    1, 2, 1  -- Full-width, single height unit
  );

  -- 3. Add filtered list widget
  INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, title, entity_key, config, sort_order, width, height)
  VALUES (
    v_dashboard_id,
    'filtered_list',
    'Recent Issues',
    'issues',
    jsonb_build_object(
      'filters', jsonb_build_array(
        jsonb_build_object('column', 'status_id', 'operator', 'eq', 'value', 1)
      ),
      'orderBy', 'created_at',
      'orderDirection', 'desc',
      'limit', 10,
      'showColumns', jsonb_build_array('display_name', 'status_id', 'created_at')
    ),
    2, 1, 2  -- Half-width, double height
  );

  -- 4. Add map widget
  INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, title, entity_key, config, sort_order, width, height)
  VALUES (
    v_dashboard_id,
    'map',
    'Issue Locations',
    'issues',
    jsonb_build_object(
      'entityKey', 'issues',
      'mapPropertyName', 'location',
      'filters', jsonb_build_array(
        jsonb_build_object('column', 'status_id', 'operator', 'eq', 'value', 1)
      ),
      'showColumns', jsonb_build_array('display_name', 'severity'),
      'enableClustering', true,
      'clusterRadius', 50,
      'maxMarkers', 500
    ),
    3, 1, 2  -- Half-width, double height
  );

  -- 5. Add calendar widget
  INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, title, entity_key, config, sort_order, width, height)
  VALUES (
    v_dashboard_id,
    'calendar',
    'Upcoming Reservations',
    'reservations',
    jsonb_build_object(
      'entityKey', 'reservations',
      'timeSlotPropertyName', 'time_slot',
      'colorProperty', 'status_color',
      'defaultColor', '#3B82F6',
      'initialView', 'timeGridWeek',
      'showCreateButton', true,
      'maxEvents', 500,
      'filters', jsonb_build_array(
        jsonb_build_object('column', 'status', 'operator', 'neq', 'value', 'cancelled')
      ),
      'showColumns', jsonb_build_array('display_name', 'resource_id', 'status')
    ),
    4, 2, 2  -- Full-width, double height
  );

  -- 6. Add navigation buttons widget; the Reports button finds its dashboard by key,
  --    and opens the home page on an instance that has no such dashboard
  INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, title, config, sort_order, width, height)
  VALUES (
    v_dashboard_id,
    'nav_buttons',
    NULL,  -- Header is in config
    jsonb_build_object(
      'header', 'Quick Actions',
      'description', 'Navigate to commonly used areas',
      'buttons', jsonb_build_array(
        jsonb_build_object('text', 'New Issue', 'url', '/create/issues', 'icon', 'add_circle', 'variant', 'primary'),
        jsonb_build_object('text', 'View All', 'url', '/view/issues', 'icon', 'list'),
        jsonb_build_object('text', 'Reports', 'icon', 'bar_chart', 'variant', 'ghost', 'url',
          COALESCE('/dashboard/' || (SELECT id FROM metadata.dashboards WHERE dashboard_key = 'reports'), '/'))
      )
    ),
    5, 2, 1  -- Full-width, single height
  );
END $$;
```

**Widget Config Examples**:

Markdown widget (`enableHtml` allows sanitized HTML via DOMPurify):
```json
{
  "content": "## Hello World\n\nMarkdown **formatting** supported.",
  "enableHtml": false
}
```

**Heading levels (required convention)**: Start markdown widget headings at `##` (h2), never `#` (h1). The dashboard page already renders the dashboard's `display_name` as the page's only `<h1>`; a `#` in widget content produces a second h1, breaking the page's heading hierarchy (WCAG 1.3.1). Nest deeper sections at `###` and below. The same rule applies to raw `<h1>` tags when `enableHtml` is true.

Filtered List widget:
```json
{
  "filters": [
    {"column": "status_id", "operator": "eq", "value": 1},
    {"column": "severity", "operator": "gte", "value": 3}
  ],
  "orderBy": "created_at",
  "orderDirection": "desc",
  "limit": 10,
  "showColumns": ["display_name", "status_id", "severity", "created_at"]
}
```

**Empty state and "See more"** (v0.80.2): `emptyMessage` replaces the default "Nothing to show" (translatable through `metadata.translate_widget_config()`; since v0.81.3 it appears at `/admin/translations` under the Dashboard source type, with its English default and a Missing entry until translated), for example `"emptyMessage": "No requests awaiting approval"`. When more rows match than `limit`, the widget shows a "See more" link to the entity's list page with the same filters, and the same sort when `orderBy` is a column the list shows (the default `id` usually is not); `"showSeeMore": false` hides it. A widget with an `in` filter whose items contain a comma, quote or parenthesis shows no link, since the list could not apply that filter. See `docs/development/DASHBOARD_WIDGETS.md` (Empty State and "See more").

**Filter operators**: `eq` (equals), `neq` (not equals), `lt` (less than), `lte` (less than or equal), `gt` (greater than), `gte` (greater than or equal), `in` (in array), `is` (null check), `like` (pattern match), `ov` (overlaps for ranges)

Map widget (requires geography column with paired `_text` computed field):
```json
{
  "entityKey": "issues",
  "mapPropertyName": "location",
  "filters": [
    {"column": "status_id", "operator": "eq", "value": 1}
  ],
  "showColumns": ["display_name", "severity"],
  "enableClustering": true,
  "clusterRadius": 50,
  "maxMarkers": 500,
  "defaultZoom": 12,
  "defaultCenter": [42.3314, -83.0458]
}
```

Calendar widget (requires time_slot column):
```json
{
  "entityKey": "reservations",
  "timeSlotPropertyName": "time_slot",
  "colorProperty": "status_color",
  "defaultColor": "#3B82F6",
  "initialView": "timeGridWeek",
  "initialDate": "2025-03-15",
  "showCreateButton": true,
  "maxEvents": 1000,
  "filters": [
    {"column": "status", "operator": "neq", "value": "cancelled"}
  ],
  "showColumns": ["display_name", "resource_id", "status"]
}
```

**Calendar features**: Displays events with `time_slot` properties on interactive calendar with month/week/day views. Auto-fetches events when navigating calendar using the `ov` (overlaps) operator. Event clicks open detail page in new tab. Optional create button navigates to entity create form.

**Map clustering**: When `enableClustering=true`, nearby markers are grouped into clusters to improve performance and reduce visual clutter. Click clusters to zoom in and expand. `clusterRadius` controls grouping distance in pixels (default: 50).

**StoryMap Example**: See `examples/storymap/` for a complete Phase 2 demonstration. The Youth Soccer StoryMap shows program growth from 2018-2025 through four narrative dashboards with progressive clustering, filtered lists, and markdown narratives. This example demonstrates:
- Temporal filtering (dashboards for different years)
- Geographic visualization with clustering strategy (2018: no clustering, 2025: heavy clustering)
- Filtered list widgets showing teams and sponsors by season
- Map widgets displaying participant home locations
- Markdown narratives with editable placeholders

Setup: `cd examples/storymap && docker-compose up -d && npm run generate storymap && npm start`

**Chart Widget** (v0.61.0):

Chart widgets render pre-aggregated data from PostgreSQL VIEWs as grouped bar charts. The aggregation logic lives entirely in SQL — the widget is a presentation layer only.

**Step 1**: Create a chart-ready VIEW (pre-aggregated, no `id` column):
```sql
CREATE OR REPLACE VIEW issues_by_status AS
SELECT
  s.display_name AS status_label,
  COUNT(*) AS issue_count
FROM issues i
JOIN metadata.statuses s ON i.status_id = s.id
GROUP BY s.display_name, s.sort_order
ORDER BY s.sort_order;

GRANT SELECT ON issues_by_status TO web_anon, authenticated;
```

**Step 2**: Add chart widget to a dashboard:
```sql
INSERT INTO metadata.dashboard_widgets (
  dashboard_id, widget_type, entity_key, title, config, sort_order, width, height
) VALUES (
  1, 'chart', 'issues_by_status', 'Issues by Status',
  jsonb_build_object(
    'labelColumn', 'status_label',
    'valueColumns', jsonb_build_array('issue_count'),
    'xAxisLabel', 'Status',
    'yAxisLabel', 'Count'
  ),
  5, 2, 2  -- full width, 2 rows tall
);
```

**Grouped bars** (multi-series): Use multiple entries in `valueColumns`:
```sql
jsonb_build_object(
  'labelColumn', 'week_label',
  'valueColumns', jsonb_build_array('total_referrals', 'poor_outcome_referrals'),
  'seriesLabels', jsonb_build_array('Total Referrals', 'Poor Outcome'),
  'orderBy', 'week_start',
  'orderDirection', 'asc'
)
```

**Custom colors**: `seriesColors` accepts DaisyUI theme names (`'primary'`, `'error'`) or hex values (`'#ff0000'`). Theme names follow the active DaisyUI theme automatically:
```sql
jsonb_build_object(
  'colorMode', 'custom',
  'seriesColors', jsonb_build_array('primary', 'error')
)
```

See `docs/development/DASHBOARD_WIDGETS.md` (ChartWidgetConfig section) for full config reference and troubleshooting.

**Adding Custom Widget Types**:

See `docs/notes/DASHBOARD_DESIGN.md` for complete architecture, Phase 2-5 roadmap, and future features.

---

## Built-in PostgreSQL Functions

Civic OS provides helper functions for common integration tasks. These can be called via PostgREST API or used directly in SQL (RLS policies, triggers, seed scripts).

### JWT Helper Functions

Extract authenticated user data from Keycloak JWT tokens. The JWT is automatically included in PostgreSQL's `request.jwt.claims` via PostgREST.

**`current_user_id()`** → UUID
- Returns user's unique identifier from JWT 'sub' claim
- Returns NULL for anonymous requests (no JWT)
- **Most common use case**: Row Level Security policies

**`current_user_email()`** → TEXT
- Returns email address from JWT 'email' claim
- Returns NULL if not present

**`current_user_name()`** → TEXT
- Returns display name from JWT 'name' or 'preferred_username' claim
- Returns NULL if not present

**`current_user_phone()`** → TEXT (v0.6.0+)
- Returns phone number from JWT custom attribute
- Requires Keycloak configuration (see `docs/AUTHENTICATION.md` Step 5)
- Returns NULL if not configured or not present

**Examples**:

Row Level Security policy:
```sql
CREATE POLICY "Users see own records"
  ON my_table FOR SELECT TO authenticated
  USING (user_id = current_user_id());

CREATE POLICY "Users edit own records"
  ON my_table FOR UPDATE TO authenticated
  USING (user_id = current_user_id());
```

Default value for user_id columns:
```sql
CREATE TABLE issues (
  id BIGSERIAL PRIMARY KEY,
  display_name VARCHAR(255) NOT NULL,
  created_by UUID NOT NULL DEFAULT current_user_id(),
  updated_by UUID NOT NULL DEFAULT current_user_id()
);

-- Update updated_by on changes
CREATE TRIGGER set_updated_by BEFORE UPDATE ON issues
  FOR EACH ROW EXECUTE FUNCTION set_updated_by_current_user();
```

---

### RBAC Functions

Check permissions and roles from application code (via PostgREST) or RLS policies.

**`get_user_roles()`** → TEXT[]
- Returns array of role names from JWT 'roles' claim
- Returns empty array for anonymous requests
- When called by a real admin with the `X-Impersonate-Roles` header, returns impersonated roles instead
- **Use case**: RLS policies, permission checks (respects impersonation for UI testing)

**`get_real_user_roles()`** → TEXT[] *(v0.41.2+)*
- Returns array of role names directly from JWT, **ignoring the impersonation header**
- Used internally by `refresh_current_user()` to prevent impersonation from poisoning role sync
- **Use case**: Any function that must always operate on the user's real identity (role sync, audit logging)

**`has_permission(table_name TEXT, permission TEXT)`** → BOOLEAN
- Checks if current user has specified permission on table
- Permission values, lowercase: 'create', 'read', 'update', 'delete'. Any other spelling, uppercase included, returns FALSE rather than an error
- Returns FALSE for anonymous requests
- **Use case**: RLS policies, RPC authorization checks, any access control logic
- **Preferred over `is_admin()`** because it integrates with the Permissions UI (`/permissions`), allowing admins to reconfigure access at runtime without SQL changes

**`is_admin()`** → BOOLEAN
- Checks if current user has 'admin' role
- Returns FALSE for anonymous requests
- **Use case**: Framework-level guards only (e.g., protecting `metadata.*` management RPCs)
- **WARNING**: `is_admin()` creates a hardcoded authorization check that bypasses the Permissions UI. Use `has_permission()` instead for application tables - this allows admins to delegate access to non-admin roles without modifying SQL.

**Examples**:

RLS policies (prefer `has_permission()` for all application tables):
```sql
CREATE POLICY "Users with read permission can view"
  ON sensitive_table FOR SELECT
  USING (has_permission('sensitive_table', 'read'));

CREATE POLICY "Users with update permission can modify"
  ON sensitive_table FOR UPDATE
  USING (has_permission('sensitive_table', 'update'))
  WITH CHECK (has_permission('sensitive_table', 'update'));
```

Combining permission check with row-level conditions:
```sql
CREATE POLICY "Authorized users can approve pending submissions"
  ON submissions FOR UPDATE
  USING (
    status = 'pending' AND has_permission('submissions', 'update')
  );
```

---

### Admin Functions

Programmatically configure entity and property metadata. Alternative to using admin UI pages.

**`upsert_entity_metadata(...)`**
- Configures entity display settings, search fields, map/calendar visualization
- Upserts (INSERT ON CONFLICT UPDATE) for idempotency
- **Use case**: Seed scripts that configure multiple entities at once

Parameters:
- `p_table_name` TEXT - Table name
- `p_display_name` TEXT - Friendly name (NULL = no change)
- `p_description` TEXT - Description (NULL = no change)
- `p_sort_order` INT - Default entity order (NULL = no change); sidebar order is set in `metadata.menu_nodes`
- `p_search_fields` TEXT[] - Full-text search columns (NULL = no change)
- `p_show_map` BOOLEAN - Enable map view (NULL = no change)
- `p_map_property_name` TEXT - Geography column name (NULL = no change)
- `p_show_calendar` BOOLEAN - Enable calendar view (NULL = no change)
- `p_calendar_property_name` TEXT - TimeSlot column name (NULL = no change)
- `p_calendar_color_property` TEXT - Color column name (NULL = no change)

**`upsert_property_metadata(...)`**
- Configures property labels, ordering, visibility, width
- Upserts (INSERT ON CONFLICT UPDATE) for idempotency
- **Use case**: Seed scripts that configure multiple properties at once

Parameters:
- `p_table_name` TEXT - Table name
- `p_column_name` TEXT - Column name
- `p_display_name` TEXT - Custom label (NULL = no change)
- `p_description` TEXT - Help text (NULL = no change)
- `p_sort_order` INT - Field ordering (NULL = no change)
- `p_column_width` INT - Form width: 1 or 2 (NULL = no change)
- `p_sortable` BOOLEAN - Enable sorting (NULL = no change)
- `p_filterable` BOOLEAN - Show in filter bar (NULL = no change)
- `p_show_on_list` BOOLEAN - Show on List page (NULL = no change)
- `p_show_on_create` BOOLEAN - Show in Create form (NULL = no change)
- `p_show_on_edit` BOOLEAN - Show in Edit form (NULL = no change)
- `p_show_on_detail` BOOLEAN - Show in Detail page (NULL = no change)
- `p_is_recurring` BOOLEAN, `p_join_table` NAME, `p_join_column` NAME - Optional, default NULL

Before v0.103.1 an older 12-parameter version of the function also existed, so a call that stopped at `p_show_on_detail` failed with `function upsert_property_metadata(...) is not unique`. A script that must run on an older instance passes `p_is_recurring` (NULL is fine).

**`set_role_permission(p_role_id SMALLINT, p_table_name TEXT, p_permission TEXT, p_enabled BOOLEAN)`** → JSON
- Grants or revokes permission for a role on a table
- Returns `{"success": true}`, or `{"success": false, "error": ...}` without raising: for a caller who is not an admin, or a permission that is not lowercase `create`, `read`, `update` or `delete`
- Creates permission record if it doesn't exist
- Since v0.101.1, any write to `metadata.permission_roles` (through this function, the Permissions page or plain SQL) touches the role's `updated_at`, so open sessions of that role's holders pick up the change on their next navigation; other users refetch nothing
- **Use case**: Seed scripts that configure RBAC

**`create_role(p_display_name TEXT, p_description TEXT)`** → JSON
- Creates a new role
- Returns `{"success": true, "role_id": ..., "role_key": ...}`, or `{"success": false, "error": ...}` without raising
- **Use case**: Seed scripts that define custom roles

**`add_status_transition(p_entity_type TEXT, p_from_key TEXT, p_to_key TEXT, p_on_transition_rpc NAME, p_display_name VARCHAR, p_description TEXT)`** → INT
- Declares an allowed status transition between two statuses using `status_key` strings
- Resolves keys to IDs via `get_status_id()` for ergonomic init script usage
- Upserts on conflict for idempotent re-runs
- **Use case**: Seed scripts that define status workflows (v0.33.0+)

**`add_property_change_trigger(p_table_name NAME, p_property_name NAME, p_change_type TEXT, p_function_name NAME, p_display_name VARCHAR, p_change_value TEXT, p_description TEXT)`** → INT
- Registers a property change binding that declares which function runs when a property changes
- `change_type`: `'any'`, `'set'`, `'cleared'`, `'changed_to'`
- Upserts on conflict for idempotent re-runs
- **Use case**: Seed scripts that document automation bindings (v0.33.0+)

**Examples**:

Seed script configuring entity metadata:
```sql
-- Configure issues entity
SELECT upsert_entity_metadata(
  'issues',                               -- table_name
  'Issues',                                -- display_name
  'Issue tracking system',                 -- description
  10,                                      -- sort_order
  ARRAY['display_name', 'description'],   -- search_fields
  TRUE, 'location',                        -- map enabled
  FALSE, NULL, NULL                        -- calendar disabled
);

-- Configure properties
SELECT upsert_property_metadata('issues', 'created_at', NULL, NULL, NULL, NULL, NULL, NULL, NULL, FALSE, FALSE, NULL);  -- Hide from create/edit
SELECT upsert_property_metadata('issues', 'status_id', 'Status', NULL, 1, 2, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE);  -- Enable filtering
```

Seed script configuring RBAC:
```sql
-- Create custom role (auto-generates role_key 'moderator')
SELECT create_role('Moderator', 'Can review and approve content');

-- Grant permissions using get_role_id() helper
SELECT set_role_permission(get_role_id('moderator'), 'submissions', 'read', TRUE);
SELECT set_role_permission(get_role_id('moderator'), 'submissions', 'update', TRUE);
```

### Securing RPC Functions (v0.76.5+)

**WARNING**: PostgreSQL grants `EXECUTE` on every new function to `PUBLIC`, and PostgREST exposes every function in the `public` schema at `/rpc/<name>`. `GRANT EXECUTE ... TO authenticated` does **not** remove the `PUBLIC` grant, and `REVOKE ... FROM web_anon` does nothing while `PUBLIC` holds it. Without the steps below, anonymous users can call your function, and if it is `SECURITY DEFINER` it runs with the owner's privileges and bypasses table GRANTs and RLS.

**Rules for every RPC function:**

1. **`REVOKE EXECUTE ... FROM PUBLIC`** (never `FROM web_anon`), then `GRANT EXECUTE` explicitly to the roles that need it.
2. **Add an in-body authorization guard to every `SECURITY DEFINER` function**, even when the GRANT looks sufficient. The GRANT is the outer gate; the guard keeps a future GRANT mistake from becoming an open endpoint.
3. **Never pass table or column names into dynamic SQL unchecked.** Validate the target and check `has_permission(table, action)` before touching it.

```sql
CREATE OR REPLACE FUNCTION public.close_request(p_request_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata
AS $$
BEGIN
  IF current_user_id() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF NOT has_permission('requests', 'update') THEN
    RAISE EXCEPTION 'Permission denied';
  END IF;
  -- ... function logic ...
  RETURN jsonb_build_object('success', true, 'message', 'Request closed');
END;
$$;

REVOKE EXECUTE ON FUNCTION public.close_request(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.close_request(BIGINT) TO authenticated;
```

Pick the guard that matches the audience: `current_user_id() IS NOT NULL` for any logged-in user, `has_permission()` for entity-level RBAC, `is_admin()` for admin-only functions. Add ownership checks (`created_by = current_user_id()`) where users act on their own records.

**Refusals over PostgREST:** a guard that raises with `ERRCODE = '42501'` (`insufficient_privilege`, also what PostgreSQL raises for a missing GRANT or EXECUTE) reaches the browser as HTTP **401**, not 403, for signed-in callers too: Keycloak tokens carry no `role` claim, so PostgREST takes every caller for anonymous and `metadata.check_jwt()` sets the role afterwards. Since v0.90.2 the app shows a `42501` on a request that carried a token as a permission error and leaves the user signed in; before, it sent them to the Keycloak login page, as it still does for an expired or missing token. A guard raised with the default code (`P0001`, as above) returns 400 and never took this path.

**Default privileges (v0.76.5+):** Civic OS runs `ALTER DEFAULT PRIVILEGES FOR ROLE postgres REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC`, so functions you create as `postgres` start with no `PUBLIC` grant and are uncallable until you GRANT them. This is fail-closed, but it also means:
- A function meant for anonymous callers (public lookups, helpers evaluated inside RLS policies for `web_anon`) needs an explicit `GRANT EXECUTE ... TO web_anon`.
- Functions from extensions installed by `postgres` after the migration also start without `PUBLIC`; GRANT explicitly if anonymous callers need them.
- `CREATE OR REPLACE` keeps a function's existing ACL, but a new overload with a different signature is a new function with default privileges.

**Auditing an existing instance:** list functions in `public` where the ACL still contains `PUBLIC` (`=X/` entry in `proacl`, or a NULL `proacl`), and compare against the intended audience. v0.76.5 revoked `PUBLIC` from the framework's authenticated-only and internal functions; it cannot know about your custom RPCs, so audit those yourself.

**References:** `postgres/migrations/templates/add_rpc_function.sql` (corrected template), `docs/notes/SECURITY_DEFINER_AUDIT_2026-10.md` (audit findings and rationale), `docs/development/PERMISSIONS_MODEL.md` (three-layer access model).

---

## Feature Configuration

### Full-Text Search

Civic OS supports **hybrid search** combining PostgreSQL Full-Text Search (FTS) with `pg_trgm` substring matching (v0.55.2+). FTS handles multi-word queries with stemming ("running" → "run"), while ILIKE handles autocomplete-style substring matches ("iel" → "Daniel").

**Two metadata columns** control search behavior:

| Column | Type | Purpose |
|--------|------|---------|
| `fulltext_search_column` | NAME | Column name containing tsvector for FTS (e.g., `'civic_os_text_search'`) |
| `substring_search_column` | NAME | Column name for ILIKE substring search (e.g., `'display_name'`) |

Search input appears on the List page when **either** column is set. The `search_fields` TEXT[] array is preserved for documentation (which source columns feed the tsvector) but does not control search behavior.

#### Setup Checklist

```sql
-- Step 1: Add tsvector column (existing pattern, unchanged)
ALTER TABLE my_table ADD COLUMN civic_os_text_search tsvector
  GENERATED ALWAYS AS (
    to_tsvector('english', coalesce(display_name, '') || ' ' || coalesce(notes, ''))
  ) STORED;
CREATE INDEX idx_my_table_fts ON my_table USING gin (civic_os_text_search);

-- Step 2: Enable full-text search on the entity
UPDATE metadata.entities
SET fulltext_search_column = 'civic_os_text_search',
    search_fields = ARRAY['display_name', 'notes']  -- informational: which columns feed the tsvector
WHERE table_name = 'my_table';

-- Step 3 (recommended): Enable substring search for autocomplete-style matching
CREATE INDEX idx_my_table_name_trgm ON my_table USING gin (display_name gin_trgm_ops);
UPDATE metadata.entities SET substring_search_column = 'display_name' WHERE table_name = 'my_table';
-- Small tables (<10K rows) work fine without the trgm index — ILIKE still works, just slower.
```

**Advanced**: Use a generated column for multi-field substring search:
```sql
ALTER TABLE my_table ADD COLUMN search_text TEXT
  GENERATED ALWAYS AS (
    coalesce(display_name, '') || ' ' || coalesce(description, '')
  ) STORED;
CREATE INDEX idx_my_table_search_trgm ON my_table USING gin (search_text gin_trgm_ops);
UPDATE metadata.entities SET substring_search_column = 'search_text' WHERE table_name = 'my_table';
```

#### Query Behavior

When both columns are set, the frontend constructs:
```
?or=(civic_os_text_search.wfts.query,display_name.ilike.*query*)
```

When only one is set:
- `fulltext_search_column` only → `?civic_os_text_search=wfts.query`
- `substring_search_column` only → `?display_name=ilike.*query*`

**Backward compatibility**: Entities with `search_fields` populated but the new columns NULL continue to work via the legacy `searchQuery` path.

#### Phone Number Search (v0.50.1)

**Problem**: `to_tsvector('english', '3135551234')` produces a single token — searching for `555` or `1234` won't match because tsvector uses lexeme-based lookup, not substring matching.

**Solution**: Use `phone_search_tokens(phone_number)` to pre-compute searchable fragments. The function returns the full number plus area code, exchange, last 4, last 7, and area+exchange as separate tokens.

```sql
-- Example: phone_search_tokens('3135551234')
-- Returns: '3135551234 313 555 1234 5551234 313555'

-- Use in a generated tsvector column:
civic_os_text_search tsvector GENERATED ALWAYS AS (
    to_tsvector('english',
        coalesce(display_name, '') || ' ' ||
        coalesce(email::text, '') || ' ' ||
        phone_search_tokens(phone)
    )
) STORED
```

**Search behavior** — what queries match which fragments:

| User types | Matches token | Example match |
|------------|---------------|---------------|
| `313`      | area code     | All 313 numbers |
| `555`      | exchange      | All x-555-xxxx numbers |
| `1234`     | last 4        | All xxx-xxx-1234 numbers |
| `5551234`  | last 7        | Exact local number |
| `313555`   | area+exchange | All 313-555-xxxx numbers |

**Requirements**:
- Column must use the `phone_number` domain type (10-digit CHECK enforced)
- Keep `'english'` text search config (not `'simple'`). English stemming does not modify numeric tokens, so phone fragments are unaffected. Using `'english'` ensures name searches work correctly with PostgREST's default `websearch_to_tsquery` config.
- The `civic_os_users` VIEW uses `phone_search_tokens()` automatically (v0.50.1+)

---

### Import/Export System

List pages automatically include Import/Export buttons for bulk data operations. No configuration required-feature is enabled globally.

**Export Features**:
- Preserves active filters, search, and sort order
- Includes all fields (system fields + foreign key display names)
- Dual-column format for foreign keys: `status_id` (integer) + `status_id_name` (display name)
- 50,000 row limit (configurable in `list.page.ts`)

**Import Features**:
- Name-to-ID resolution: Enter "Open" instead of `status_id=1`
- Web Worker validation: Non-blocking UI, comprehensive error reporting
- Template generation: Includes reference sheets for lookup tables
- All-or-nothing transactions: Single row failure rejects entire batch

**M:M Import (v0.60.0)**: Pure junction M:M relationships are included in import templates as comma-separated columns. Users enter display names separated by commas (e.g., "Legal Aid, Healthcare, Housing"). The import uses a two-phase insert: main entity rows are created first, then junction records are bulk-inserted. Rich junctions (with extra columns) and parent-hop M:M are excluded.

**Technical Limitations**:
- Rich junction M:M import not supported (use junction table import directly)
- 10MB file size limit (browser constraint)
- INSERT only (no updates)
- Requires CREATE permission on entity

**Use Cases**:
- Initial data migration from legacy systems
- Bulk data entry (e.g., importing 1000 issues from spreadsheet)
- Data export for external analysis

See `docs/development/IMPORT_EXPORT.md` for complete specification including validation rules, error handling, and template format.

---

### Calendar Views

Enable calendar visualization on List pages for entities with `time_slot` properties.

**Requirements**:
- Civic OS v0.9.0+ (includes `time_slot` domain and `btree_gist` extension)
- Table must have `time_slot` column (PostgreSQL tstzrange)
- Optional: `hex_color` column for event colors

**Configuration**:
```sql
-- Enable calendar on List page
UPDATE metadata.entities SET
  show_calendar = TRUE,
  calendar_property_name = 'time_slot',
  calendar_color_property = 'color'  -- Optional
WHERE table_name = 'reservations';
```

**Behavior**:
- List page shows toggle button to switch between table/calendar views
- Detail pages automatically show calendar sections for related entities with time_slot
- Calendar uses FullCalendar library with month/week/day views
- Events display entity's `display_name` as title

**Overlap Prevention** (optional):
```sql
-- Prevent double-booking via GIST exclusion constraint
ALTER TABLE reservations
  ADD CONSTRAINT no_overlaps
    EXCLUDE USING GIST (resource_id WITH =, time_slot WITH &&);
```

See `docs/development/CALENDAR_INTEGRATION.md` for complete implementation guide.

---

### Map Visualization

Enable map visualization on List pages for entities with geography properties.

**Supported types**:
- `geography(Point, 4326)` - displays markers (GeoPoint)
- `geography(Polygon, 4326)` - displays colored polygons (GeoPolygon, v0.49.0+)

**Requirements**:
- Table must have a geography column (PostGIS)
- Computed field function returning WKT: `<column_name>_text()`

**Setup (GeoPoint)**:
```sql
-- 1. Add geography column
ALTER TABLE issues
  ADD COLUMN location geography(Point, 4326);

-- 2. Create computed field function (required for PostgREST)
CREATE OR REPLACE FUNCTION issues_location_text(issues)
RETURNS TEXT AS $$
  SELECT postgis.ST_AsText($1.location);
$$ LANGUAGE SQL STABLE;

-- 3. Enable map on List page
UPDATE metadata.entities SET
  show_map = TRUE,
  map_property_name = 'location'
WHERE table_name = 'issues';
```

**Setup (GeoPolygon)**:
```sql
-- 1. Add polygon geography column
ALTER TABLE parcels
  ADD COLUMN boundary geography(Polygon, 4326);

-- 2. Create computed field function
CREATE OR REPLACE FUNCTION boundary_text(rec parcels)
RETURNS TEXT AS $$
  SELECT postgis.ST_AsText(rec.boundary);
$$ LANGUAGE SQL STABLE;

-- 3. Enable map on List page
UPDATE metadata.entities SET
  show_map = TRUE,
  map_property_name = 'boundary'
WHERE table_name = 'parcels';
```

Polygon colors are resolved from a Category column on the same entity. The `resolveColor()` utility handles both flat hex strings and Category embed objects, so you can point `colorProperty` in a dashboard map widget at a Category FK column directly.

**Behavior**:
- List page shows map alongside table (side-by-side layout)
- GeoPoint: markers for records with non-NULL location
- GeoPolygon: filled polygons with per-record color from Category column
- Clicking marker/polygon navigates to record detail
- Dark mode automatically switches to ESRI World Dark Gray tiles

**Accessibility (coordinate entry fallback)**: Both geo types provide a keyboard-accessible alternative to mouse interaction on Create/Edit forms. GeoPoint renders labeled decimal Latitude/Longitude inputs below the map, two-way synced with the marker. GeoPolygon offers a collapsible "Edit coordinates" textarea (one `lat, lng` pair per line, ring auto-closed, validated on Apply) synced with the drawn polygon.

**Accessibility (Use map center, v0.90.1)**: The GeoPoint picker also has a keyboard path that needs no coordinates. The edit map is a tab stop named "Location map", whose description says the arrow keys pan it and plus and minus zoom. While it has keyboard focus, a crosshair marks its center. The "Use map center" button next to "Use my location" places the marker there, fills the Latitude/Longitude inputs, and a screen reader announces "Location set to <lat>, <lng>". Hovering or focusing the button also shows the crosshair. Nothing needs configuring: the value is the same EWKT a click or drag produces.

Map marker and cluster names (the unnamed-marker fallback, "15 Issues", "Drag to set location") follow a language switch in place, without reloading the map (v0.90.1).

**Data Format (GeoPoint)**:
- Insert/Update: EWKT `"SRID=4326;POINT(lng lat)"`
- Read: WKT `"POINT(lng lat)"` (via computed field)

**Data Format (GeoPolygon)**:
- Insert/Update: EWKT `"SRID=4326;POLYGON((lng1 lat1, lng2 lat2, ..., lng1 lat1))"`
- Read: WKT `"POLYGON((lng1 lat1, ...))"` (via computed field)

---

### Notification System

**Version**: v0.11.0+ (email), v0.35.0+ (SMS via Telnyx)

Send multi-channel notifications (email, SMS) to users using database-managed templates and a River-based microservice.

**Features**:
- Database-managed templates with Go template syntax
- Multi-channel delivery: email via SMTP, SMS via Telnyx (v0.35.0+)
- Template validation and HTML preview UI
- User notification preferences with per-channel control
- Passive STOP/opt-out sync for SMS (`sms_opted_out` column)
- Polymorphic entity references (link notifications to any entity)
- Automatic retries with exponential backoff

**Requirements**:
- Civic OS v0.11.0+ (notification worker + schema)
- SMTP provider (AWS SES or equivalent) with verified sender email
- PostgreSQL database with River queue (`metadata.river_job`)
- (SMS) Telnyx account with API key and origination number (toll-free recommended)

#### Email Sender Configuration

Configure the consolidated worker's email sender via environment variables:

```bash
# Required
SMTP_HOST=email-smtp.us-east-1.amazonaws.com
SMTP_PORT=587
SMTP_USERNAME=your-smtp-username
SMTP_PASSWORD=your-smtp-password

# Sender address (v0.25.0+ supports display names)
SMTP_FROM='"Mott Park Reservations" <noreply@mottpark.org>'

# Optional: Reply-To address (v0.25.0+)
SMTP_REPLY_TO=reservations@mottpark.org
```

**Display Name Support (v0.25.0+)**: Use RFC 5322 format for branded emails:
- Plain email: `SMTP_FROM=noreply@example.com`
- With name: `SMTP_FROM='"Your App Name" <noreply@example.com>'` (in a `.env` file, single-quote the whole value; Docker Compose rejects it unquoted)

**Startup Validation**: Invalid `SMTP_FROM` or `SMTP_REPLY_TO` values cause the worker to fail immediately with a clear error, preventing silent email delivery failures.

See `docs/development/NOTIFICATIONS.md` for complete AWS SES setup and troubleshooting.

#### Creating Notification Templates

**Method 1: Template Management UI** (recommended for non-technical users)

1. Navigate to `/notifications/templates` (admin-only)
2. Click "Create Template"
3. Fill in template details:
   - **Name**: Unique identifier (e.g., `issue_created`)
   - **Description**: Human-readable description
   - **Entity Type**: Expected entity table name (documentation only)
   - **Subject**: Email subject line (Go template syntax)
   - **HTML Body**: Email HTML body (Go template with XSS protection)
   - **Text Body**: Plain text email fallback
   - **SMS** (optional): SMS message for Phase 2
4. Use live preview panel to test templates with sample data
5. Real-time validation shows syntax errors as you type
6. Save template

**Method 2: SQL INSERT** (recommended for seed scripts)

```sql
INSERT INTO metadata.notification_templates (
    name,
    description,
    entity_type,
    subject_template,
    html_template,
    text_template
) VALUES (
    'issue_created',
    'Notify assigned user when new issue is created',
    'issues',
    -- Subject (text/template)
    'New issue assigned: {{.Entity.display_name}}',
    -- HTML (html/template with XSS protection)
    '<div style="font-family: Arial, sans-serif;">
      <h2 style="color: #2563eb;">New Issue Assigned</h2>
      <p>You have been assigned to: <strong>{{.Entity.display_name}}</strong></p>
      {{if .Entity.severity}}
      <p><strong>Severity:</strong> {{.Entity.severity}}/5</p>
      {{end}}
      {{if .Entity.description}}
      <p><strong>Description:</strong> {{.Entity.description}}</p>
      {{end}}
      <p>
        <a href="{{.Metadata.site_url}}/view/issues/{{.Entity.id}}"
           style="display: inline-block; background-color: #2563eb; color: white;
                  padding: 12px 24px; text-decoration: none; border-radius: 4px;">
          View Issue
        </a>
      </p>
      <p style="color: #6b7280; font-size: 12px; margin-top: 24px;">
        This is an automated notification.
      </p>
    </div>',
    -- Text (text/template, plain text fallback)
    'New Issue Assigned

You have been assigned to: {{.Entity.display_name}}
{{if .Entity.severity}}
Severity: {{.Entity.severity}}/5
{{end}}
{{if .Entity.description}}
Description: {{.Entity.description}}
{{end}}

View at: {{.Metadata.site_url}}/view/issues/{{.Entity.id}}

---
This is an automated notification.'
);
```

**Go Template Syntax Quick Reference**:

```handlebars
{{.Entity.field_name}}                  # Access entity data
{{.Metadata.site_url}}                  # Site URL for links
{{.Metadata.site_name}}                 # Application display name
{{.Config.agency_name}}                 # Instance config value (any key)

{{if .Entity.field}}                    # Conditional rendering
  Field value: {{.Entity.field}}
{{end}}

{{if eq .Entity.status "urgent"}}       # Comparison
  ⚠️ URGENT
{{else}}
  Status: {{.Entity.status}}
{{end}}

{{range .Entity.items}}                 # Iteration
  - {{.name}}
{{end}}
```

**Template Context**:
- `Entity` - Entity data passed to `create_notification()` as JSONB
- `Metadata.site_url` - Application URL from `SITE_URL` environment variable
- `Metadata.site_name` - Application display name: the `app_title` instance config value, else the worker's `APP_TITLE` environment variable (default: `"Civic OS"`). Read through a 60-second cache.
- `Config.<key>` - Any [instance configuration](#instance-configuration-v0790) value (v0.79.0), for example `{{.Config.agency_name}}`. Unset keys are empty strings; booleans and JSON keep their types. See Instance Configuration (In notification emails).

See [Go template documentation](https://pkg.go.dev/text/template) for full syntax reference.

#### Sending Notifications

**Pattern 1: Automatic Notifications via Triggers** (recommended)

Create PostgreSQL triggers that automatically send notifications when events occur:

```sql
-- Send notification when issue is created with assigned user
CREATE OR REPLACE FUNCTION notify_issue_created()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = metadata, public
LANGUAGE plpgsql
AS $$
DECLARE
    v_issue_data JSONB;
BEGIN
    -- Only send if issue has assigned user
    IF NEW.assigned_user_id IS NOT NULL THEN
        -- Build issue data with embedded status relationship
        SELECT jsonb_build_object(
            'id', NEW.id,
            'display_name', NEW.display_name,
            'description', NEW.description,
            'severity', NEW.severity,
            'status', jsonb_build_object(
                'id', s.id,
                'display_name', s.display_name,
                'color', s.color
            )
        )
        INTO v_issue_data
        FROM statuses s
        WHERE s.id = NEW.status_id;

        -- Create notification (auto-enqueues River job)
        PERFORM create_notification(
            p_user_id := NEW.assigned_user_id,
            p_template_name := 'issue_created',
            p_entity_type := 'issues',
            p_entity_id := NEW.id::text,
            p_entity_data := v_issue_data,
            p_channels := ARRAY['email']::TEXT[]
        );
    END IF;

    RETURN NEW;
END;
$$;

-- Attach trigger
CREATE TRIGGER issue_created_notification_trigger
    AFTER INSERT ON issues
    FOR EACH ROW
    EXECUTE FUNCTION notify_issue_created();
```

**Pattern 2: Manual Notification Calls**

Send notifications directly from application code or scheduled jobs:

```sql
-- Send notification to specific user
SELECT create_notification(
    p_user_id := '123e4567-e89b-12d3-a456-426614174000',
    p_template_name := 'issue_created',
    p_entity_type := 'issues',
    p_entity_id := '42',
    p_entity_data := jsonb_build_object(
        'id', 42,
        'display_name', 'Pothole on Main St',
        'severity', 5,
        'description', 'Large pothole needs immediate attention'
    ),
    p_channels := ARRAY['email']
);

-- Batch notifications (e.g., daily digest)
SELECT create_notification(
    p_user_id := user_id,
    p_template_name := 'daily_summary',
    p_entity_type := NULL,  -- No entity reference
    p_entity_id := NULL,
    p_entity_data := jsonb_build_object(
        'date', CURRENT_DATE,
        'unread_count', (SELECT COUNT(*) FROM notifications WHERE user_id = u.id AND read = false),
        'new_issues_count', (SELECT COUNT(*) FROM issues WHERE created_at::date = CURRENT_DATE)
    )
)
FROM civic_os_users u
WHERE u.daily_digest_enabled = TRUE;
```

#### Embedded Relationships in Notifications

When templates need related entity data (e.g., status display name), manually join and construct nested JSONB:

```sql
-- Template accesses nested status: {{.Entity.status.display_name}}
CREATE OR REPLACE FUNCTION notify_issue_status_changed()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_issue_data JSONB;
BEGIN
    -- Only notify if status changed and user assigned
    IF NEW.status_id IS DISTINCT FROM OLD.status_id
       AND NEW.assigned_user_id IS NOT NULL THEN

        -- Fetch issue with embedded status relationship
        SELECT jsonb_build_object(
            'id', NEW.id,
            'display_name', NEW.display_name,
            'status', jsonb_build_object(
                'id', s.id,
                'display_name', s.display_name,
                'color', s.color
            )
        )
        INTO v_issue_data
        FROM statuses s
        WHERE s.id = NEW.status_id;

        PERFORM create_notification(
            p_user_id := NEW.assigned_user_id,
            p_template_name := 'issue_status_changed',
            p_entity_type := 'issues',
            p_entity_id := NEW.id::text,
            p_entity_data := v_issue_data
        );
    END IF;

    RETURN NEW;
END;
$$;
```

**Template using nested data**:
```handlebars
Subject: Issue status updated: {{.Entity.display_name}}

HTML:
<p>Status changed to:
  <span style="background-color: {{.Entity.status.color}};
                color: white; padding: 4px 8px; border-radius: 4px;">
    {{.Entity.status.display_name}}
  </span>
</p>
```

#### User Notification Preferences

Users can manage notification preferences via `metadata.notification_preferences`:

```sql
-- Disable email notifications
UPDATE metadata.notification_preferences
SET enabled = FALSE
WHERE user_id = current_user_id() AND channel = 'email';

-- Use custom email address
UPDATE metadata.notification_preferences
SET email_address = 'custom@example.com'
WHERE user_id = current_user_id() AND channel = 'email';

-- View notification history
SELECT
    n.created_at,
    n.template_name,
    n.status,
    n.channels_sent,
    t.description
FROM metadata.notifications n
JOIN metadata.notification_templates t ON n.template_name = t.name
WHERE n.user_id = current_user_id()
ORDER BY n.created_at DESC
LIMIT 20;
```

**Default Preferences**: When users are created, a trigger automatically creates default preferences (email enabled). Custom applications can modify this behavior by updating the `create_default_notification_preferences()` trigger function.

**SMS Opt-Out** (v0.35.0+): The `notification_preferences.sms_opted_out` column tracks carrier-level STOP blocks separately from `enabled`. When a user texts STOP, Telnyx rejects delivery and the worker automatically sets `sms_opted_out = true`. Both `enabled = false` and `sms_opted_out = true` prevent SMS delivery. The user must text START to their carrier to reverse a STOP block.

#### Monitoring & Troubleshooting

**Check notification status**:
```sql
-- View recent notifications
SELECT
    n.id,
    n.user_id,
    u.email,
    n.template_name,
    n.status,
    n.error_message,
    n.created_at,
    n.sent_at
FROM metadata.notifications n
JOIN metadata.civic_os_users u ON n.user_id = u.id
ORDER BY n.created_at DESC
LIMIT 20;

-- Count notifications by status
SELECT status, COUNT(*)
FROM metadata.notifications
GROUP BY status;
```

**Check River job queue**:
```sql
-- Queue depth (pending notifications)
SELECT COUNT(*)
FROM metadata.river_job
WHERE kind = 'send_notification' AND state = 'available';

-- Failed jobs
SELECT id, state, errors, attempt, max_attempts
FROM metadata.river_job
WHERE kind = 'send_notification' AND state = 'retryable'
ORDER BY scheduled_at DESC
LIMIT 10;
```

**Worker logs**:
```bash
# View consolidated worker logs (includes S3, thumbnail, and notification workers)
docker logs -f civic-os-consolidated-worker

# Check worker is running
docker ps | grep consolidated-worker
```

**Common Issues**:
- **Notifications stuck in pending**: Worker not running or database connection failed
- **Template validation timeout**: ValidationWorker overloaded (check logs)
- **AWS SES authentication errors**: Verify IAM credentials and SES region
- **Emails not delivered**: Check SES sandbox mode (only verified recipients) or SPF/DKIM configuration

See `docs/development/NOTIFICATIONS.md` for complete troubleshooting guide with diagnostics and fixes.

#### Example: Complete Notification Setup

Full example for "Pothole Tracker" domain with two notification types:

```sql
-- 1. Create templates
INSERT INTO metadata.notification_templates (name, description, entity_type, subject_template, html_template, text_template) VALUES
('issue_created', 'Notify assigned user when issue created', 'issues',
    'New issue assigned: {{.Entity.display_name}}',
    '<h2>New Issue Assigned</h2><p>{{.Entity.display_name}}</p><p>Severity: {{.Entity.severity}}/5</p><a href="{{.Metadata.site_url}}/view/issues/{{.Entity.id}}">View Issue</a>',
    'New Issue: {{.Entity.display_name}}\nSeverity: {{.Entity.severity}}/5\nView: {{.Metadata.site_url}}/view/issues/{{.Entity.id}}'
),
('issue_status_changed', 'Notify when status changes', 'issues',
    'Issue status updated: {{.Entity.display_name}}',
    '<h2>Status Updated</h2><p>{{.Entity.display_name}}</p><p>New Status: {{.Entity.status.display_name}}</p>',
    'Status Updated: {{.Entity.display_name}}\nNew Status: {{.Entity.status.display_name}}'
);

-- 2. Create trigger for issue creation
CREATE OR REPLACE FUNCTION notify_issue_created() RETURNS TRIGGER AS $$
DECLARE v_issue_data JSONB;
BEGIN
    IF NEW.assigned_user_id IS NOT NULL THEN
        SELECT jsonb_build_object('id', NEW.id, 'display_name', NEW.display_name, 'severity', NEW.severity)
        INTO v_issue_data;

        PERFORM create_notification(
            p_user_id := NEW.assigned_user_id,
            p_template_name := 'issue_created',
            p_entity_type := 'issues',
            p_entity_id := NEW.id::text,
            p_entity_data := v_issue_data
        );
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER issue_created_notification_trigger
    AFTER INSERT ON issues FOR EACH ROW EXECUTE FUNCTION notify_issue_created();

-- 3. Create trigger for status changes
CREATE OR REPLACE FUNCTION notify_issue_status_changed() RETURNS TRIGGER AS $$
DECLARE v_issue_data JSONB;
BEGIN
    IF NEW.status_id IS DISTINCT FROM OLD.status_id AND NEW.assigned_user_id IS NOT NULL THEN
        SELECT jsonb_build_object('id', NEW.id, 'display_name', NEW.display_name,
            'status', jsonb_build_object('id', s.id, 'display_name', s.display_name))
        INTO v_issue_data FROM statuses s WHERE s.id = NEW.status_id;

        PERFORM create_notification(
            p_user_id := NEW.assigned_user_id,
            p_template_name := 'issue_status_changed',
            p_entity_type := 'issues',
            p_entity_id := NEW.id::text,
            p_entity_data := v_issue_data
        );
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER issue_status_changed_notification_trigger
    AFTER UPDATE ON issues FOR EACH ROW EXECUTE FUNCTION notify_issue_status_changed();

-- 4. Test notification
INSERT INTO issues (display_name, severity, status_id, assigned_user_id)
VALUES ('Test Issue', 3, 1, (SELECT id FROM civic_os_users LIMIT 1));

-- 5. Verify notification created
SELECT * FROM metadata.notifications ORDER BY created_at DESC LIMIT 1;
```

**Production Deployment**:
1. Apply v0.11.0 migration: `sqitch deploy v0-11-0-add-notifications`
2. Configure environment variables (`AWS_SES_FROM_EMAIL`, `SITE_URL`, AWS credentials)
3. Deploy notification worker service (see `docker-compose.yml` examples)
4. Verify AWS SES sender email and move out of sandbox mode
5. Configure SPF/DKIM DNS records for deliverability

See `docs/development/NOTIFICATIONS.md` for complete architecture, Go worker implementation, SMTP setup, and Telnyx SMS configuration.

#### Bulk Email & Tracking (v0.70.0+)

Send bulk emails (newsletters, announcements) with open/click tracking, CAN-SPAM-compliant unsubscribe, and self-service subscription management. Built on top of the existing notification system — uses the same templates, SMTP config, and River job queue.

**How It Works**:
1. Mark a notification template as `is_bulk = TRUE`
2. Send emails using `metadata.send_email()` (not `create_notification()` — bulk sends don't target a single user)
3. The Go worker automatically injects: tracking pixel, unsubscribe link + footer, `List-Unsubscribe` headers, organization address
4. Recipients can unsubscribe via email link, Profile page, or admin toggle in User Management
5. Unsubscribed recipients are silently suppressed on future sends

**Requirements**:
- Civic OS v0.70.0+ (tracking migration + worker features)
- Tracking server port exposed (default: 8090) — must be reachable by email recipients
- `TRACKING_BASE_URL` environment variable on the consolidated worker (e.g., `https://track.example.com`)

**Step 1: Configure notification settings**

```sql
-- Set organization address (required for CAN-SPAM) and reason text
UPDATE metadata.notification_settings
SET organization_address = '123 Main Street, Anytown, MI 48502',
    unsubscribe_reason_text = 'You received this because you are a registered member.',
    tracking_enabled = TRUE
WHERE id = 1;
```

**Step 2: Create a bulk template**

```sql
INSERT INTO metadata.notification_templates (
    name, description, entity_type, is_bulk,
    subject_template, html_template, text_template
) VALUES (
    'newsletter_send',
    'Monthly newsletter to members',
    'newsletters',
    TRUE,  -- enables tracking injection
    '{{.Entity.subject}}',
    '<h2>{{.Entity.subject}}</h2>
     <div>{{ markdown .Entity.body }}</div>',
    '{{.Entity.body}}'
);
```

The `is_bulk` flag tells the worker to:
- Create a tracking token per recipient per send
- Inject a 1x1 tracking pixel before `</body>`
- Append a CAN-SPAM footer with unsubscribe link + organization address
- Add `List-Unsubscribe` and `List-Unsubscribe-Post` headers (RFC 8058)
- Check suppression before sending (skip unsubscribed recipients)

**Step 3: Send bulk email**

Use `metadata.send_email()` for multi-recipient sends. Typically called from a `SECURITY DEFINER` RPC:

```sql
CREATE OR REPLACE FUNCTION send_newsletter(p_newsletter_id BIGINT)
RETURNS VOID
SECURITY DEFINER
SET search_path = metadata, public
LANGUAGE plpgsql AS $$
DECLARE
    v_newsletter RECORD;
    v_recipient RECORD;
BEGIN
    SELECT id, subject, body INTO v_newsletter
    FROM newsletters WHERE id = p_newsletter_id;

    FOR v_recipient IN
        SELECT c.email
        FROM newsletter_recipients nr
        JOIN clients c ON nr.client_id = c.id
        WHERE nr.newsletter_id = p_newsletter_id AND c.email IS NOT NULL
    LOOP
        PERFORM metadata.send_email(
            p_template_name := 'newsletter_send',
            p_to := ARRAY[v_recipient.email],
            p_entity_type := 'newsletters',
            p_entity_id := v_newsletter.id::TEXT,
            p_entity_data := jsonb_build_object(
                'id', v_newsletter.id,
                'subject', v_newsletter.subject,
                'body', v_newsletter.body
            )
        );
    END LOOP;

    UPDATE newsletters SET status_id = (
        SELECT id FROM metadata.statuses
        WHERE entity_type = 'newsletter' AND status_key = 'sent'
    ), sent_at = NOW() WHERE id = p_newsletter_id;
END;
$$;
```

**Step 4: Docker configuration**

Add the tracking server port to your `docker-compose.yml`:

```yaml
consolidated-worker:
  environment:
    TRACKING_BASE_URL: "https://track.yourapp.com"  # Public URL for tracking endpoints
    TRACKING_PORT: "8090"                             # Default, optional
  ports:
    - "8090:8090"  # Tracking server (open pixel, unsubscribe page)
```

In production, reverse-proxy port 8090 through your web server (Caddy/Nginx) so tracking URLs use HTTPS.

**Tracking Endpoints** (served by the Go worker on the tracking port):

| Endpoint | Method | Purpose |
|----------|--------|---------|
| `/t/o?t={token}` | GET | Open tracking pixel (returns 1x1 transparent GIF) |
| `/t/u?t={token}` | GET | Unsubscribe page (marks token, shows confirmation) |
| `/t/c?t={token}&url={url}` | GET | Click tracking (records click, redirects to URL) |
| `/health` | GET | Health check |

**Bot Detection**: Opens within 5 seconds of send are flagged `suspected_bot = TRUE` in `notification_events` (email security scanners pre-fetch images). Bot-flagged events are recorded but not counted in aggregation stats.

**Subscription Management RPCs** (public schema, exposed via PostgREST):

```sql
-- User self-service (uses current_user_id() from JWT)
SELECT * FROM get_user_bulk_subscriptions();
-- Returns: template_name, description, unsubscribed, last_sent

SELECT set_bulk_email_unsubscribe('newsletter_send', TRUE);   -- unsubscribe
SELECT set_bulk_email_unsubscribe('newsletter_send', FALSE);  -- re-subscribe

-- Admin (requires admin role)
SELECT * FROM get_admin_bulk_subscriptions('user-uuid-here');
SELECT admin_set_bulk_email_unsubscribe('user-uuid-here', 'newsletter_send', TRUE);
```

**Frontend Integration**: The Profile page (`/profile`) and User Management edit modal automatically show bulk email subscription toggles when `get_user_bulk_subscriptions()` returns data. No additional frontend configuration needed.

**Monitoring**:

```sql
-- Tracking stats per entity
SELECT * FROM notification_tracking_stats
WHERE entity_type = 'newsletters';
-- Returns: entity_type, entity_id, template_name, total_sent,
--          total_opens, unique_opens, total_clicks, unique_clicks,
--          total_unsubscribes, open_rate, click_rate

-- Raw events for a specific send
SELECT ne.event_type, ne.suspected_bot, ne.created_at, ntt.recipient_email
FROM metadata.notification_events ne
JOIN metadata.notification_tracking_tokens ntt ON ne.tracking_token = ntt.id
WHERE ntt.entity_type = 'newsletters' AND ntt.entity_id = '1'
ORDER BY ne.created_at;

-- Check suppressed sends in worker logs
-- docker compose logs consolidated-worker | grep "suppressed"
```

**Working Example**: See `examples/client-intake/init-scripts/29_newsletter_entity.sql` for a complete newsletter implementation with status workflow (Draft → Scheduled → Sent → Archived), M:M recipients, scheduled send via cron job, and "Send Now" entity action button.

See `docs/notes/TRACKABLE_NOTIFICATIONS_DESIGN.md` for architecture decisions, token lifecycle, and bot detection design.

### Status Type System

**Version**: v0.15.0+

Framework-provided status and workflow system. Instead of creating separate status lookup tables (e.g., `issue_statuses`, `workpackage_statuses`), integrators use the centralized `metadata.statuses` table with `entity_type` discriminator for type safety.

**Features**:
- Colored badges with `hex_color` for visual status identification
- `is_initial` flag for default status on new records
- `is_terminal` flag for workflow end states
- `sort_order` for dropdown ordering
- `status_key` for stable programmatic references (v0.25.0+)
- Cache invalidation via `schema_cache_versions`
- Frontend auto-detects via `status_entity_type` in `metadata.properties`

**Requirements**:
- Civic OS v0.15.0+ (status schema + migrations)

#### Quick Setup

```sql
-- 1. Register entity type
INSERT INTO metadata.status_types (entity_type, display_name, description)
VALUES ('issue', 'Issue', 'Status values for issue tracking');

-- 2. Add status values
INSERT INTO metadata.statuses (entity_type, display_name, color, sort_order, is_initial, is_terminal)
VALUES
  ('issue', 'Open', '#F59E0B', 1, TRUE, FALSE),
  ('issue', 'In Progress', '#3B82F6', 2, FALSE, FALSE),
  ('issue', 'Resolved', '#22C55E', 3, FALSE, TRUE);

-- 3. Create table with FK (use helper function for default)
CREATE TABLE issues (
  id SERIAL PRIMARY KEY,
  status_id INT NOT NULL DEFAULT public.get_initial_status('issue') REFERENCES metadata.statuses(id),
  display_name VARCHAR(255) NOT NULL,
  -- other columns...
);

-- 4. Configure column for frontend detection
UPDATE metadata.properties SET status_entity_type = 'issue'
WHERE table_name = 'issues' AND column_name = 'status_id';
```

#### Schema Reference

**Admin UI**: Status types, values, and transitions can be managed via the Status Administration page at `/admin/statuses` (v0.40.0+). Requires `metadata.statuses` CRUD permissions.

**`metadata.status_types`** - Registers valid entity types for statuses

| Column | Type | Description |
|--------|------|-------------|
| `entity_type` | NAME | Entity type identifier (PK) |
| `display_name` | TEXT | Human-readable label for admin UI (v0.40.0+). Falls back to `entity_type` if NULL |
| `description` | TEXT | Human-readable description |

**`metadata.statuses`** - Status values per entity type

| Column | Type | Default | Description |
|--------|------|---------|-------------|
| `id` | SERIAL | auto | Primary key |
| `entity_type` | NAME | required | FK to status_types |
| `status_key` | VARCHAR(50) | auto-generated | Stable snake_case identifier for code references (v0.25.0+) |
| `display_name` | VARCHAR(100) | required | Status label shown in UI |
| `color` | hex_color | '#6B7280' | Badge color (#RRGGBB) |
| `sort_order` | INT | 100 | Dropdown ordering |
| `is_initial` | BOOLEAN | FALSE | Default for new records |
| `is_terminal` | BOOLEAN | FALSE | Workflow end state |

#### Helper Functions

**`get_initial_status(entity_type)`** - Returns the status ID where `is_initial = TRUE` for the given entity type. Use as column default:

```sql
status_id INT NOT NULL DEFAULT public.get_initial_status('issue')
```

**`get_status_id(entity_type, status_key)`** (v0.25.0+) - Returns the status ID for a given entity type and status key. Use this in migrations and RPC functions instead of display_name lookups:

```sql
-- Instead of fragile display_name lookup:
-- UPDATE issues SET status_id = (SELECT id FROM metadata.statuses WHERE display_name = 'Pending')

-- Use stable status_key lookup:
UPDATE issues SET status_id = public.get_status_id('issue', 'pending');
```

#### Status Key (v0.25.0+)

The `status_key` column provides a stable, programmatic identifier for statuses that won't break when display names change. It's auto-generated from `display_name` on INSERT (converted to snake_case: "In Progress" → "in_progress").

**Benefits**:
- Display names can be updated without breaking code
- No hard-coded IDs that differ between environments
- Clear, readable identifiers in migrations and RPC functions

**Usage**:
```sql
-- When inserting, status_key is auto-generated if not provided:
INSERT INTO metadata.statuses (entity_type, display_name) VALUES ('issue', 'In Progress');
-- status_key automatically becomes 'in_progress'

-- Or provide explicitly:
INSERT INTO metadata.statuses (entity_type, display_name, status_key)
VALUES ('issue', 'In Progress', 'in_progress');

-- In RPC functions, use get_status_id() helper:
IF current_status_id = get_status_id('reservation', 'pending') THEN
  UPDATE reservations SET status_id = get_status_id('reservation', 'approved');
END IF;
```

See `docs/development/STATUS_TYPE_SYSTEM.md` for complete design documentation and `examples/community-center/` for working example.

### Category System

**Version**: v0.34.0+

Rich enum categorization system for non-workflow properties. While the Status system tracks workflow states (with `is_initial`/`is_terminal` and transitions), Categories are simple colored badge enums for categorization - building types, staff roles, entry categories, etc.

**Features**:
- Colored badges with `hex_color` for visual identification
- `sort_order` for dropdown ordering
- `category_key` for stable programmatic references (auto-generated from `display_name`)
- Cache invalidation via `schema_cache_versions`
- Frontend auto-detects via `category_entity_type` in `metadata.properties`

**When to Use Category vs Status vs Custom Table**:
- **Category**: Simple categorization with colored badges and admin-managed values. Use when the categories are display-oriented and don't carry extra data beyond a name, color, and sort order. Examples: entry types (Clock In/Clock Out), building types, staff roles.
- **Status**: Workflow state tracking. Use when records progress through a lifecycle. Has `is_initial`/`is_terminal`, allowed transitions, causal bindings. Examples: Pending → Approved → Completed.
- **Custom lookup table**: Use when categories need extended properties that influence behavior - e.g., a `resource_types` table with `hourly_rate`, `capacity`, or `requires_approval` columns. Categories only store `display_name`, `color`, `sort_order`, and `description`. If you need additional columns that drive business logic, a dedicated table with its own schema is the right choice. Also use a custom table when you need **multi-select categorization** (M:M) - the Category system is single-value only (one category per record via FK). M:M auto-detection requires both tables to be in the `public` schema, and `metadata.categories` is in the `metadata` schema.

#### Quick Setup

```sql
-- 1. Register the category group
INSERT INTO metadata.category_groups (entity_type, display_name, description)
VALUES ('time_entry', 'Time Entry', 'Clock in/out entry types');

-- 2. Define category values with colors
INSERT INTO metadata.categories (entity_type, display_name, description, color, sort_order, category_key)
VALUES
  ('time_entry', 'Clock In', 'Staff member clocked in', '#22C55E', 1, 'clock_in'),
  ('time_entry', 'Clock Out', 'Staff member clocked out', '#6B7280', 2, 'clock_out');

-- 3. Create your table with FK to metadata.categories
CREATE TABLE time_entries (
  id BIGSERIAL PRIMARY KEY,
  entry_type_id INT NOT NULL REFERENCES metadata.categories(id),
  -- ... other columns
);
CREATE INDEX idx_time_entries_entry_type_id ON time_entries(entry_type_id);

-- 4. Configure the property to use the Category system
UPDATE metadata.properties SET category_entity_type = 'time_entry'
WHERE table_name = 'time_entries' AND column_name = 'entry_type_id';
```

#### Schema Reference

**Admin UI**: Category groups and values can be managed via the Category Administration page at `/admin/categories` (v0.40.0+). Requires `metadata.categories` CRUD permissions.

**`metadata.category_groups`** - Registry of entity types that use the Category system:
| Column | Type | Description |
|--------|------|-------------|
| `entity_type` | `TEXT PRIMARY KEY` | Identifier matching your entity concept |
| `display_name` | `TEXT` | Human-readable label for admin UI (v0.40.0+). Falls back to `entity_type` if NULL |
| `description` | `TEXT` | Human-readable description |

**`metadata.categories`** - Category values with display properties:
| Column | Type | Description |
|--------|------|-------------|
| `id` | `SERIAL PRIMARY KEY` | Auto-generated ID |
| `entity_type` | `TEXT NOT NULL` | FK to `category_groups` |
| `display_name` | `VARCHAR(50) NOT NULL` | Display label |
| `description` | `TEXT` | Optional description |
| `color` | `hex_color` | Badge color (default `#3B82F6`) |
| `sort_order` | `INT NOT NULL` | Dropdown ordering |
| `category_key` | `VARCHAR(50) NOT NULL` | Stable programmatic key (auto-generated) |

#### Helper Functions

```sql
-- Look up category ID by key (for use in RPC functions and defaults)
SELECT get_category_id('time_entry', 'clock_in');  -- Returns INT

-- Get all categories for an entity (used by frontend)
SELECT * FROM get_categories_for_entity('time_entry');
```

See `examples/staff-portal/` for a working example where `time_entry` uses the Category system for Clock In/Clock Out categorization.

### Guided Forms (v0.48.0+)

**Version**: v0.48.0+

Multi-step data collection system for complex intake flows - permit applications, grant submissions, building use requests. Unlike the Status Type System (which tracks work happening on an entity over time), Guided Forms help users capture a lot of structured information ahead of time through a sequence of related forms.

**Key distinction from Status Workflows:**
- **Status Workflows** (v0.15.0+): Track an entity's lifecycle - `Pending → Approved → Completed`. Work happens *on* the entity, and the status reflects progress.
- **Guided Forms** (v0.48.0+): Collect data *across* related tables through a guided sequence - parent info → event details → room preferences → submit. The form captures information; status is merely `draft` or `complete` per step.

**Features:**
- **Parent-as-step-zero**: The parent table is the first step. Users enter the guided form immediately; no separate "create parent" UX.
- **Conditional branching**: `skip_if` and `require_if` conditions based on parent field values (e.g., "skip event details for private events").
- **Draft auto-save**: Incomplete steps auto-save while typing; completed steps require explicit manual save.
- **Server-side validation**: `metadata.validations` drives both frontend validators and auto-generated PostgreSQL CHECK constraints.
- **Explicit submission**: Users review all steps in a collapsible summary, then click Submit. Only then does `on_submit_rpc` fire and `submitted_at` get set.
- **Submission locking**: Optional `lock_on_submit = TRUE` prevents further edits after submission, on the parent and on every step table (see What the submission lock covers, below).
- **Auto-submit on all skipped**: Optional `auto_submit_on_all_skipped = TRUE` auto-submits when all non-parent data steps are condition-skipped (e.g., Private Event skips all steps → ineligibility decision fires immediately without requiring manual review/submit).
- **Step navigation overlay**: Standard Detail/Edit pages show a progress bar when the entity is part of a guided form.

**Table conventions:**
```sql
-- Parent table (step 0)
-- NOTE: Do NOT manually add guided_form_status_id — register_guided_form() creates it automatically.
-- submitted_at is required (submit_guided_form() sets it). Since v0.89.1 register_guided_form() adds it,
-- hidden, if the table lacks it; a script that adds it later must use ADD COLUMN IF NOT EXISTS. The
-- v0.89.1 upgrade adds no columns: it raises a NOTICE for each existing form whose parent lacks it.
CREATE TABLE public.permit_applications (
    id                  BIGSERIAL PRIMARY KEY,
    submitted_at        TIMESTAMPTZ,
    applicant_name      VARCHAR(200),    -- nullable! enforcement via validations
    project_type        INT,             -- category FK driving skip conditions
    -- ... other fields (all nullable)
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Step 1 table
CREATE TABLE public.permit_site_info (
    id                  BIGSERIAL PRIMARY KEY,
    permit_application_id BIGINT NOT NULL REFERENCES permit_applications(id) ON DELETE CASCADE,
    street_address      VARCHAR(255),    -- nullable!
    parcel_number       VARCHAR(50),
    -- ... other fields (all nullable)
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE UNIQUE INDEX ON permit_site_info(permit_application_id);
```

**Critical conventions:**
- All content columns must be **nullable**. The framework enforces required fields via `metadata.validations` → auto-generated CHECK constraints, not `NOT NULL`.
- Do NOT manually create `guided_form_status_id` — `register_guided_form()` adds it automatically.

**Dual-Status Pattern (v0.55.2+):** If your entity also needs a business workflow status (e.g., pending → approved → denied), add a **separate** `status_id` column:

```sql
-- Business workflow status — added by integrator, NOT managed by the GF framework
ALTER TABLE permit_applications ADD COLUMN status_id INT REFERENCES metadata.statuses(id);
```

The framework manages `guided_form_status_id` (draft → complete → submitted). Your `on_submit_rpc` sets the business `status_id`. These columns are independent — the framework never touches `status_id`, and your RPCs should never touch `guided_form_status_id`. See `docs/notes/GUIDED_FORM_SYSTEM_DESIGN.md` (Dual-Status Pattern) for details.

**Registration:**
```sql
-- 1. Register the guided form
SELECT register_guided_form(
    'permit_application'::name,
    'permit_applications'::name,
    'Multi-step building permit application'::text,
    'notify_permit_submitted'::name,           -- on_submit_rpc (optional)
    'Application Details'::varchar,              -- parent step display name
    'Please review your information before submitting.'::text,
    TRUE                                         -- lock_on_submit
);

-- 2. Add steps
SELECT add_guided_form_step('permit_application', 'site_info',
    'Site Information', 1, 'permit_site_info', 'permit_application_id');

-- 3. Add conditions (optional; the deployment role only, since authenticated cannot write conditions)
SELECT add_guided_form_step_condition('permit_application', 'site_info',
    'skip_if', 'project_type', 'eq', '7');  -- skip site info for project type 7

-- 4. Register validations (framework auto-generates CHECK constraints)
INSERT INTO metadata.validations (table_name, column_name, validation_type, validation_value, error_message, sort_order)
VALUES
  ('permit_applications', 'applicant_name', 'required', NULL, 'Applicant name is required', 1),
  ('permit_site_info', 'street_address', 'required', NULL, 'Street address is required', 1);

-- 5. Rebuild constraints
SELECT metadata.rebuild_guided_form_constraints('permit_applications');
SELECT metadata.rebuild_guided_form_constraints('permit_site_info');
```

**Setup errors (v0.90.0):** `register_guided_form()`, `add_guided_form_step()`, `add_guided_form_step_condition()`, `rebuild_guided_form_triggers()` and `grant_guided_form_permissions()` raise when they cannot do their job, so a script run with `psql -v ON_ERROR_STOP=1` stops at the call that failed, and the call changes nothing. Statements before it stay unless the script runs as one transaction (`psql --single-transaction`). Success still returns `{"success": true, ...}` with the same keys as before. Over PostgREST each SQLSTATE becomes its usual status, except `42501`, which is 401 rather than 403 for signed-in callers too (`metadata.check_jwt` sets the role, so PostgREST sees its anonymous role):

| SQLSTATE | HTTP | Raised when |
|---|---|---|
| `42501` | 401 | The caller is not an admin (admin JWT or the deployment role). `add_guided_form_step_condition()` runs with the caller's rights and only the deployment role can write conditions, so API callers get it there too. |
| `42P01` | 404 | The parent table (`register_guided_form`) or step table (`add_guided_form_step`) does not exist. |
| `22023` | 400 | Other bad input: no ownership column, a parent primary key that is missing or not `BIGINT`, an unknown form or step, a condition on step zero. `grant_guided_form_permissions()` still counts a permission name it does not know as `skipped` rather than raising. |
| `23505` | 409 | The form key exists; the step key or step order is already used in the form (the message names the step holding the order); a menu heading uses the step table's name as its key. |

Any other error, such as a condition's `CHECK` violation or a failing `CREATE POLICY`, is raised as itself.

**Upgrading to v0.90.0:** before, these functions caught every error and returned `{"success": false, "message": ...}`, which a bare `SELECT` ignores: a refused step was undone (row level security included) while the script carried on. Scripts that already check the result keep working. A script that branched on `success = false` must catch the error instead (`BEGIN ... EXCEPTION WHEN unique_violation THEN ... END` in a `DO` block). A script that re-runs a setup call for a form or step that exists now stops at it: guard the call, or run setup once. `rebuild_guided_form_triggers()` now refuses non-admins; before, any signed-in user could call it.

**Auto-submit on all skipped:**
```sql
-- Enable after registration (not a register_guided_form parameter)
UPDATE metadata.guided_forms
   SET auto_submit_on_all_skipped = TRUE
 WHERE guided_form_key = 'permit_application';
```

When enabled and all non-parent data steps are condition-skipped (via `skip_if`), `complete_guided_form_step()` automatically calls `submit_guided_form()` internally. The response includes `"auto_submitted": true` and the frontend navigates using `navigate_to` from the `on_submit_rpc`. This avoids forcing users through a review step when there's nothing to review. Business logic (eligibility decisions, notifications) stays in the `on_submit_rpc` - the framework just enables the shortcut.

**Hooks:**
- `precondition_rpc`: Called by `start_guided_form()` before creating the parent record. Use to block starting (e.g., "maximum 5 open requests"). Must return `{"success": true}` or `{"success": false, "message": "..."}`.
- `on_submit_rpc`: Called by `submit_guided_form()` after validation but before locking. Use for side effects (send email, update display_name, create related records). Can return `{"success": true, "navigate_to": "/view/permits/42"}` to control post-submit navigation.

**Frontend behavior:**
- List page shows a "Start New" button for entities with `guided_form_key` set
- Edit page detects guided form mode, shows the step nav overlay, enables auto-save for draft steps
- "Save & Continue" completes the current step and advances to the next
- Detail page shows the review section when all steps are complete but not yet submitted
- Submitted records show a "Submitted" badge and are read-only when `lock_on_submit = TRUE`

**What the submission lock covers** (`lock_on_submit = TRUE`):

- **The parent record**: a trigger refuses every update once `submitted_at` is set.
- **Step tables** (v0.89.1): the owner policies `add_guided_form_step()` creates let the form's owner insert, update and delete step rows only while the parent's `submitted_at` is NULL. After submit the owner can still read them. Before v0.89.1 the owner could change a submitted form's step rows through the API; the upgrade migration rebuilds the policies on existing step tables. These policies name the parent's `submitted_at` (see Table conventions: every form needs it).
- **Staff are not locked out**: a role with `update` on the parent table can still edit a submitted form's parent and step rows, and a role with `delete` can delete step rows.
- **Not covered: junction tables on a step table** (a many-to-many on a step). Core creates no policies there, so write the lock into yours, checking the parent through the step:

```sql
CREATE POLICY guest_needs_owner_write ON public.guest_needs
  FOR ALL TO authenticated
  USING (EXISTS (
    SELECT 1
    FROM public.guest_details d
    JOIN public.applications a ON a.id = d.application_id
    WHERE d.id = guest_needs.guest_detail_id
      AND a.created_by = public.current_user_id()
      AND a.submitted_at IS NULL
  ));
```

The lock is set up when the form is registered and when each step is added. Changing `lock_on_submit` on an existing form does not rebuild the trigger or the policies.

**Complete example:** See `examples/neighborhood-hub/init-scripts/07_neh_building_use_workflow_prod.sql` for a comprehensive dogfood that exercises every feature: `skip_if`, `require_if`, `lock_on_submit`, `auto_submit_on_all_skipped`, `precondition_rpc`, `on_submit_rpc`, `metadata.validations`, and RPC-driven category dropdowns with `depends_on_columns`.

### Photo Gallery System

**Version**: v0.47.0+

Ordered image gallery system for any entity column. Unlike single-file properties (`FileImage`, `FilePDF`, `File`), PhotoGallery manages a collection of images with drag-drop upload, reordering, per-image metadata (captions, alt text), and lightbox viewing. Uses the same `metadata.files` storage and thumbnail pipeline as all other file types.

**Features**:
- Multiple images per column with configurable `max_images` limit
- Drag-drop upload and CDK DragDrop reordering
- Per-image caption and alt text
- Full-screen lightbox viewer with keyboard navigation
- Draft gallery pattern for Create pages (upload images before entity exists)
- Multiple gallery columns per entity (e.g., `before_photos`, `after_photos`)
- Gallery Admin page at `/admin/galleries`
- Orphan cleanup for abandoned drafts (12-hour TTL)

**Requirements**:
- Civic OS v0.47.0+ (gallery schema + migrations)
- File storage infrastructure (S3-compatible storage, consolidated worker)

#### Quick Setup

```sql
-- 1. Add UUID column with FK to photo_galleries
ALTER TABLE issues ADD COLUMN photos UUID REFERENCES metadata.photo_galleries(id);
CREATE INDEX idx_issues_photos ON issues(photos);

-- 2. Configure gallery limits
INSERT INTO metadata.photo_gallery_config (table_name, column_name, max_images, allowed_types, max_file_size)
VALUES ('issues', 'photos', 20, 'image/jpeg,image/png,image/webp', 10485760);

-- 3. (Optional) Customize display properties
INSERT INTO metadata.properties (table_name, column_name, display_name, description, sort_order)
VALUES ('issues', 'photos', 'Photos', 'Photo gallery for this issue', 60);

-- 4. Grant permissions (same as the parent entity's grants)
-- No separate grants needed - gallery access inherits from entity table RBAC

-- 5. Notify PostgREST to reload schema cache
NOTIFY pgrst, 'reload schema';
```

#### Configuration Options

**`metadata.photo_gallery_config`** controls gallery behavior per column:

| Column | Type | Default | Description |
|--------|------|---------|-------------|
| `table_name` | `NAME NOT NULL` | required | Target entity table name |
| `column_name` | `NAME NOT NULL` | required | Column name on the entity |
| `max_images` | `INT` | `20` | Maximum images per gallery |
| `allowed_types` | `TEXT` | `'image/*'` | Allowed MIME types, separated by commas (`'image/jpeg,image/png'`); not an array |
| `max_file_size` | `INT` | none | Max file size in bytes |

**Unique constraint**: `(table_name, column_name)` - one config per gallery column.

#### Multiple Galleries Per Entity

An entity can have multiple gallery columns. Each column is independently configured:

```sql
-- Add two gallery columns for before/after photos
ALTER TABLE work_orders ADD COLUMN before_photos UUID REFERENCES metadata.photo_galleries(id);
ALTER TABLE work_orders ADD COLUMN after_photos UUID REFERENCES metadata.photo_galleries(id);
CREATE INDEX idx_work_orders_before_photos ON work_orders(before_photos);
CREATE INDEX idx_work_orders_after_photos ON work_orders(after_photos);

-- Configure each gallery independently
INSERT INTO metadata.photo_gallery_config (table_name, column_name, max_images, allowed_types, max_file_size)
VALUES
  ('work_orders', 'before_photos', 10, 'image/jpeg,image/png', 5242880),
  ('work_orders', 'after_photos', 10, 'image/jpeg,image/png', 5242880);

-- Customize display names
INSERT INTO metadata.properties (table_name, column_name, display_name, sort_order)
VALUES
  ('work_orders', 'before_photos', 'Before Photos', 70),
  ('work_orders', 'after_photos', 'After Photos', 80);

NOTIFY pgrst, 'reload schema';
```

#### Permissions

Gallery access **inherits from the parent entity's permissions** via tiered RLS:

1. `is_admin()` - full access to all galleries
2. Gallery `created_by = current_user_id()` - owner can manage their own galleries
3. `has_permission(entity_table, 'read')` - table-level RBAC on the parent entity
4. `can_view_entity_record(entity_table, entity_id)` - record-level RLS on the parent entity

No separate permission grants are needed for galleries. If a user can view an entity record, they can view its galleries. If they can edit the record, they can manage its gallery images.

#### RPCs

| Function | Description |
|----------|-------------|
| `create_draft_gallery(entity_type, property_name)` | Creates a draft gallery for a column of the entity table; link it with `link_gallery_to_entity` |
| `link_gallery_to_entity(gallery_id, entity_type, entity_id, column_name)` | Links a draft gallery to its entity after record creation (Create page flow) |
| `add_gallery_image(entity_type, entity_id, column_name, file_id, sort_order?, caption?, alt_text?)` | Adds an uploaded file to a record's gallery, creating the gallery if the column is empty; returns the gallery id |
| `add_gallery_image_by_id(gallery_id, file_id)` | Links an existing `metadata.files` record to the gallery |
| `remove_gallery_image(gallery_id, file_id)` | Removes an image from the gallery |
| `reorder_gallery_images(gallery_id, file_ids[])` | Reorders images based on the provided UUID array |
| `update_gallery_image_meta(gallery_id, file_id, caption?, alt_text?)` | Updates caption and/or alt text for an image |
| `get_gallery_storage_stats()` | Returns aggregate storage statistics (admin use) |
| `metadata.cleanup_draft_galleries()` | Deletes draft galleries older than 12 hours (server-side only, not exposed via PostgREST) |

#### Gallery Lifecycle

- **Existing entities**: Gallery is lazily created on first interaction - the FK column starts as NULL and is populated when the user first opens the gallery editor
- **Create pages**: Uses draft gallery pattern - a temporary gallery is created for uploads, then linked to the entity after form submission
- **Orphan cleanup**: Draft galleries not linked within 12 hours are deleted by `metadata.cleanup_draft_galleries` (server-side only), cascading to files and S3 objects

See `docs/notes/PHOTO_GALLERY_DESIGN.md` for complete architecture, edge cases, and RLS policy details. See `docs/development/FILE_STORAGE.md` (Photo Gallery Integration section) for how gallery files relate to the file storage system.

#### Photo Gallery in Entity Actions

Gallery columns can also be populated via entity action params (`photo_gallery` type, v0.55.0+). This allows capturing photos as part of a workflow action (e.g., "Confirm Checkout" captures checkout photos). The gallery always starts blank in the action modal; the RPC receives the draft gallery UUID and links it to the entity. See the Entity Action Buttons section (Photo Gallery Action Params) for setup.

### Event-to-Function Bindings

**Version**: v0.33.0+

Declare causal relationships (what happens at runtime) as queryable metadata instead of burying them in PL/pgSQL function bodies. Two binding types:

#### Status Transitions

Declare allowed transitions between statuses with optional RPC binding. Uses `add_status_transition()` helper which accepts `status_key` strings.

```sql
-- Define the allowed state machine for reservation requests
SELECT add_status_transition('reservation_request', 'pending', 'approved',
    'approve_reservation'::NAME, 'Approve');
SELECT add_status_transition('reservation_request', 'pending', 'denied',
    'deny_reservation'::NAME, 'Deny');
SELECT add_status_transition('reservation_request', 'approved', 'cancelled',
    'cancel_reservation'::NAME, 'Cancel');
SELECT add_status_transition('reservation_request', 'denied', 'pending',
    NULL, 'Resubmit');
```

The `on_transition_rpc` parameter is optional - transitions without an RPC are purely declarative (useful for documenting the state machine even when the transition logic lives in an entity action).

#### Property Change Triggers

Declare property-level event-to-function bindings. Four `change_type` options:

```sql
-- 'any' - fires on any modification to the property
SELECT add_property_change_trigger(
    'permits', 'assigned_reviewer_id', 'any',
    'notify_reviewer_assignment'::NAME, 'Notify on reviewer change');

-- 'set' - fires when value changes from NULL to non-NULL
SELECT add_property_change_trigger(
    'applications', 'submitted_at', 'set',
    'process_application_submission'::NAME, 'Process submission');

-- 'cleared' - fires when value changes from non-NULL to NULL
SELECT add_property_change_trigger(
    'tasks', 'assigned_to', 'cleared',
    'return_to_unassigned_queue'::NAME, 'Return to queue');

-- 'changed_to' - fires when value changes to a specific value
SELECT add_property_change_trigger(
    'inspections', 'result', 'changed_to',
    'schedule_reinspection'::NAME, 'Auto-schedule reinspection',
    'failed');
```

#### Causal Chain Concept

These declarations make automation queryable and visualizable through `schema_entity_dependencies` (which now uses `'causal'` category instead of `'behavioral'`). New relationship types: `property_trigger_modifies` and `status_transition_modifies`.

See `docs/design/INTROSPECTION_UX_DESIGN.md` for the full conceptual model of structural vs. causal relationships.

**Working examples:**
- `examples/community-center/init-scripts/15_causal_bindings.sql` - 4 status transitions, 7 property change triggers
- `examples/mottpark/init-scripts/25_mpra_causal_bindings.sql` - 10 status transitions (2 entity types), 15+ property change triggers including Stripe integration
- `examples/staff-portal/init-scripts/09_staff_portal_causal_bindings.sql` - 8 status transitions (4 entity types), computed status pattern, file-upload trigger binding
- `examples/pothole/init-scripts/10_causal_bindings.sql` - Property change triggers only (legacy status tables)

### Entity Action Buttons

**Version**: v0.18.0+

Add metadata-driven action buttons to Detail pages that execute PostgreSQL RPC functions. Perfect for workflow transitions (Approve/Deny), status changes, or any custom business logic.

**Features**:
- Buttons appear in the Detail page action bar alongside Edit/Delete
- Conditional visibility (hide buttons based on record state)
- Conditional enablement (disable with tooltip when not applicable)
- Confirmation modals before execution
- Role-based permissions (managed via Permissions page)
- Customizable icons, colors, and messages
- Responsive overflow to "More" dropdown on small screens

**Requirements**:
- Civic OS v0.18.0+ (entity_actions schema + migrations)
- PostgreSQL RPC function that accepts `p_entity_id BIGINT` and returns `JSONB`

#### Quick Setup

**1. Create your RPC function:**

```sql
CREATE OR REPLACE FUNCTION public.approve_request(p_entity_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  -- Your business logic here
  UPDATE my_requests SET status = 'approved' WHERE id = p_entity_id;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Request approved successfully!',
    'refresh', true  -- Reload the page after action
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.approve_request(BIGINT) TO authenticated;
```

**2. Register the action in metadata:**

```sql
INSERT INTO metadata.entity_actions (
  table_name,
  action_name,
  display_name,
  description,
  rpc_function,
  icon,
  button_style,
  sort_order,
  requires_confirmation,
  confirmation_message
) VALUES (
  'my_requests',
  'approve',
  'Approve',
  'Approve this request',
  'approve_request',
  'check_circle',
  'primary',
  10,
  TRUE,
  'Are you sure you want to approve this request?'
);
```

**3. Grant permission to roles:**

```sql
-- Grant to editor and admin roles
INSERT INTO metadata.entity_action_roles (entity_action_id, role_id)
SELECT ea.id, r.id
FROM metadata.entity_actions ea
CROSS JOIN metadata.roles r
WHERE ea.table_name = 'my_requests'
  AND ea.action_name = 'approve'
  AND r.display_name IN ('editor', 'admin')
ON CONFLICT DO NOTHING;
```

#### RPC Function Requirements

Your RPC function must:
- Accept `p_entity_id BIGINT` as the first parameter
- Return `JSONB` with at least `success` (boolean) and `message` (string)
- Use `SECURITY DEFINER` if it needs elevated privileges, and then include an in-body authorization guard and `REVOKE EXECUTE ... FROM PUBLIC` (see [Securing RPC Functions](#securing-rpc-functions-v0765))

**Return Object Fields:**

| Field | Type | Description |
|-------|------|-------------|
| `success` | boolean | Whether the action succeeded |
| `message` | string | Message to display to user |
| `refresh` | boolean | If true, reload the page after action |
| `navigate_to` | string | Path to open after the action (optional) |

**Example with validation:**

```sql
CREATE OR REPLACE FUNCTION public.cancel_order(p_entity_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_order RECORD;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_entity_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'message', 'Order not found');
  END IF;

  IF v_order.status = 'shipped' THEN
    RETURN jsonb_build_object('success', false, 'message', 'Cannot cancel shipped orders');
  END IF;

  UPDATE orders SET status = 'cancelled' WHERE id = p_entity_id;

  RETURN jsonb_build_object('success', true, 'message', 'Order cancelled', 'refresh', true);
END;
$$;
```

#### Visibility and Enabled Conditions

Control when buttons appear and when they're clickable using JSONB condition expressions.

**Condition Format:**
```json
{
  "field": "status_id",
  "operator": "eq",
  "value": 1
}
```

**Supported Operators:**

| Operator | Description | Example |
|----------|-------------|---------|
| `eq` | Equals | `{"field": "status_id", "operator": "eq", "value": 1}` |
| `ne` | Not equals | `{"field": "status_id", "operator": "ne", "value": 3}` |
| `in` | In array | `{"field": "status_id", "operator": "in", "value": [1, 2]}` |
| `gt`, `lt`, `gte`, `lte` | Comparisons | `{"field": "amount", "operator": "gt", "value": 100}` |
| `is_null` | Is null | `{"field": "cancelled_at", "operator": "is_null"}` |
| `is_not_null` | Is not null | `{"field": "approved_at", "operator": "is_not_null"}` |

**Dot-notation for embedded FK properties (v0.53.2+):**

The `field` value supports dot-notation to access properties of embedded FK objects. This is especially useful with `status_key`, which is a stable string identifier that doesn't change across environments (unlike numeric status IDs):

```json
{"field": "status_id.status_key", "operator": "eq", "value": "preparing"}
```

This traverses into the PostgREST embedded object (`status_id: {id: 5, status_key: "preparing", ...}`) and compares the nested property. Works with any operator including `in`:

```json
{"field": "status_id.status_key", "operator": "in", "value": ["pending", "approved"]}
```

**Recommended:** Prefer `status_id.status_key` over numeric `status_id` values — status keys are portable across dev/staging/production where auto-increment IDs may differ.

**Example with conditions:**

```sql
INSERT INTO metadata.entity_actions (
  table_name, action_name, display_name, rpc_function,
  icon, button_style, sort_order,
  visibility_condition,    -- When to SHOW the button
  enabled_condition,       -- When button is CLICKABLE
  disabled_tooltip         -- Tooltip when disabled
) VALUES (
  'reservation_requests',
  'approve',
  'Approve',
  'approve_reservation_request',
  'check_circle',
  'primary',
  10,
  -- Hide button if already approved (status_id = 2)
  '{"field": "status_id", "operator": "ne", "value": 2}'::jsonb,
  -- Only enable if pending (status_id = 1)
  '{"field": "status_id", "operator": "eq", "value": 1}'::jsonb,
  'Only pending requests can be approved'
);
```

#### Button Styling

Available `button_style` values (DaisyUI 5):

| Style | Use Case | Color |
|-------|----------|-------|
| `primary` | Main/recommended actions | Theme primary |
| `secondary` | Alternative actions | Theme secondary |
| `accent` | Highlighted actions | Theme accent |
| `success` | Positive outcomes | Green |
| `warning` | Caution actions | Yellow/Orange |
| `error` | Destructive actions | Red |
| `ghost` | Subtle/minimal | Transparent |

**Icons**: Use any [Material Symbols](https://fonts.google.com/icons) name (e.g., `check_circle`, `cancel`, `event_busy`).

#### Schema Reference

**`metadata.entity_actions`** - Action definitions

| Column | Type | Description |
|--------|------|-------------|
| `id` | SERIAL | Primary key |
| `table_name` | VARCHAR | Entity this action applies to |
| `action_name` | VARCHAR | Unique identifier (e.g., 'approve') |
| `display_name` | VARCHAR | Button label |
| `description` | TEXT | Tooltip when enabled |
| `rpc_function` | VARCHAR | PostgreSQL function to call |
| `icon` | VARCHAR | Material Symbols icon name |
| `button_style` | VARCHAR | DaisyUI button color |
| `sort_order` | INT | Display order (lower = first) |
| `requires_confirmation` | BOOLEAN | Show confirmation modal |
| `confirmation_message` | TEXT | Modal message |
| `visibility_condition` | JSONB | When to show button |
| `enabled_condition` | JSONB | When button is clickable |
| `disabled_tooltip` | TEXT | Tooltip when disabled |
| `default_success_message` | TEXT | Fallback success message |
| `refresh_after_action` | BOOLEAN | Reload page after action |
| `show_on_detail` | BOOLEAN | Show on Detail page (default: true) |

**`metadata.entity_action_roles`** - Permission grants

| Column | Type | Description |
|--------|------|-------------|
| `entity_action_id` | INT | FK to entity_actions |
| `role_id` | SMALLINT | FK to roles |
| `created_at` | TIMESTAMPTZ | Grant timestamp |

**Note**: Admins can execute any action regardless of role grants.

#### Managing Permissions via UI

Entity action permissions can be managed on the **Permissions page** (`/permissions`):

1. Select a role from the dropdown
2. Click the "Entity Actions" tab
3. Check/uncheck actions to grant/revoke permission

#### Complete Example

See `examples/community-center/init-scripts/13_entity_actions.sql` for a complete implementation with:
- Approve/Deny/Cancel workflow for reservation requests
- Status-based visibility and enabled conditions
- Triggers that create/delete reservations on approval/cancellation
- Role permission grants

#### Action Parameters (v0.32.0)

An action can ask for input before it runs, such as a reason for a denial. Each row in `metadata.entity_action_params` adds one field to the confirmation modal, and its value is passed to the RPC argument of the same name.

```sql
-- 1. The RPC takes the parameter after p_entity_id
CREATE OR REPLACE FUNCTION public.deny_request(p_entity_id BIGINT, p_reason TEXT DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata, pg_catalog
AS $$
BEGIN
  IF NOT has_permission('my_requests', 'update') THEN
    RETURN jsonb_build_object('success', false, 'message', 'Permission denied');
  END IF;

  UPDATE my_requests SET status = 'denied', denial_reason = p_reason WHERE id = p_entity_id;

  RETURN jsonb_build_object('success', true, 'message', 'Request denied', 'refresh', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.deny_request(BIGINT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.deny_request(BIGINT, TEXT) TO authenticated;

-- 2. Register the action (grant it to roles as in Quick Setup, step 3)
INSERT INTO metadata.entity_actions (table_name, action_name, display_name, rpc_function, icon, button_style, sort_order)
VALUES ('my_requests', 'deny', 'Deny', 'deny_request', 'cancel', 'error', 20);

-- 3. Add the field
INSERT INTO metadata.entity_action_params (
  entity_action_id, param_name, display_name, param_type, required, sort_order, placeholder
)
SELECT ea.id, 'p_reason', 'Reason for Denial', 'text', FALSE, 10, 'Optional: explain why'
FROM metadata.entity_actions ea
WHERE ea.table_name = 'my_requests' AND ea.action_name = 'deny';
```

**Parameter types:**

| `param_type` | Field shown | RPC argument type | Also set |
|--------------|-------------|-------------------|----------|
| `text`, `text_short` | Multi-line or single-line text | `TEXT` | |
| `number`, `money` | Number | `INT`, `NUMERIC` or `MONEY` | |
| `boolean` | Checkbox | `BOOLEAN` | |
| `date` | Date | `DATE` | |
| `datetime` | Date and time, not converted | `TIMESTAMP` | |
| `datetime_local` | Date and time, converted to UTC | `TIMESTAMPTZ` | |
| `color`, `email`, `telephone` | Color, email or phone | `TEXT` | |
| `status` | Dropdown | `INT` | `status_entity_type` |
| `category` (v0.41.1) | Dropdown | `INT` | `category_entity_type` |
| `foreign_key` | Dropdown | Type of the target's key | `join_table` and `join_column` |
| `user` | Dropdown | `UUID` | |
| `file` | Upload | `UUID` | `file_type`: `image`, `pdf` or `any` |
| `photo_gallery` (v0.55.0) | Photo uploader | `UUID` | `target_column`; see [below](#photo-gallery-action-params-v0550) |
| `geo_point`, `time_slot` | Plain text; no map or range picker yet | `TEXT` | |

**Behavior:**
- An action with parameters always opens the modal, even when `requires_confirmation` is false
- An optional parameter left empty is omitted from the call, so give its RPC argument a `DEFAULT`
- `required` is checked in the form only; the RPC must check any value it depends on
- `default_value` is text. Detail pages convert it by type (`true` or `1` ticks a boolean); the Profile page does not, so leave it NULL there for an unticked boolean
- `photo_gallery` ignores `default_value`

Each parameter holds one value. Many-to-many, payment and recurring schedule inputs are not supported. See `docs/development/ENTITY_ACTIONS.md` for more detail.

#### Filtered Action Param Dropdowns (v0.54.0)

FK action parameters can use a custom RPC for filtered options instead of loading all rows from `join_table`. Supports cascading dropdowns between sibling params via `depends_on_params`.

**New columns on `metadata.entity_action_params`:**

| Column | Type | Purpose |
|--------|------|---------|
| `options_source_rpc` | NAME | RPC function returning `[{id, display_name}]` |
| `depends_on_params` | TEXT[] | Sibling param names whose values trigger RPC re-fetch |

**RPC signature convention** (same as property-level `options_source_rpc`):
```sql
CREATE FUNCTION get_filtered_options(p_id BIGINT, p_depends_on JSONB DEFAULT '{}')
RETURNS TABLE(id BIGINT, display_name TEXT)
```
- `p_id` = the entity ID (record being viewed on the Detail page)
- `p_depends_on` = JSONB with sibling param values (e.g., `{"p_tool_type_id": 5}`)

**Example: Cascading Tool Type → Tool Instance dropdown:**
```sql
-- 1. RPC that filters instances by selected tool type
CREATE FUNCTION get_tool_instance_options(p_id BIGINT, p_depends_on JSONB DEFAULT '{}')
RETURNS TABLE(id INT, display_name TEXT)
LANGUAGE sql STABLE AS $$
    SELECT ti.id, ti.display_name
    FROM tool_instances ti
    JOIN metadata.statuses s ON ti.status_id = s.id
    WHERE ti.tool_type_id = (p_depends_on->>'p_tool_type_id')::INT
      AND s.status_key = 'in_service'
    ORDER BY ti.display_name;
$$;

-- 2. Configure the param with RPC + dependency
UPDATE metadata.entity_action_params
SET options_source_rpc = 'get_tool_instance_options',
    depends_on_params = ARRAY['p_tool_type_id']
FROM metadata.entity_actions ea
WHERE entity_action_params.entity_action_id = ea.id
  AND ea.table_name = 'my_checkouts'
  AND ea.action_name = 'add_item'
  AND entity_action_params.param_name = 'p_tool_instance_id';
```

**Behavior:**
- When `options_source_rpc` is set, the frontend calls the RPC instead of querying `join_table`
- When `depends_on_params` is set, the frontend watches those params' form controls for value changes
- Dependency changes trigger RPC re-fetch with 300ms debounce
- When a dependency is cleared (null), the dependent param's options are emptied and its selection is reset
- When a dependency changes and the current selection is no longer in the new options, it's automatically cleared

**Constraints:**
- `depends_on_params` requires `options_source_rpc` (can't have cascading without an RPC)
- `options_source_rpc` is only allowed on `foreign_key` param type
- `join_table` and `join_column` are still required on that param, although the options come from the RPC

See `examples/neighborhood-hub/init-scripts/24_neh_action_param_filters.sql` for a complete working example with checkout item removal and cascading tool type/instance dropdowns.

#### Photo Gallery Action Params (v0.55.0)

Actions can include photo upload fields that embed the full gallery editor inside the action modal. Useful for capturing evidence, documentation photos, or before/after images as part of a workflow action.

**New column on `metadata.entity_action_params`:**

| Column | Type | Purpose |
|--------|------|---------|
| `target_column` | `NAME` | Entity column name — used to look up `photo_gallery_config` constraints (max_images, allowed_types) |

**Key principle:** Gallery params always start blank. The RPC receives the gallery UUID and links/merges as needed.

**Setup:**

```sql
-- 1. Ensure the entity has a gallery column + config (see Photo Gallery System section above)

-- 2. RPC accepts gallery UUID (DEFAULT NULL for optional photos)
CREATE OR REPLACE FUNCTION mark_returned(
    p_entity_id BIGINT,
    p_return_photos UUID DEFAULT NULL
)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
    -- Business logic...

    IF p_return_photos IS NOT NULL THEN
        PERFORM link_gallery_to_entity(
            p_return_photos, 'checkouts', p_entity_id::TEXT, 'return_photos'
        );
    END IF;

    RETURN jsonb_build_object('success', true, 'message', 'Returned.', 'refresh', true);
END;
$$;

-- 3. Register the gallery param
INSERT INTO metadata.entity_action_params (
    entity_action_id, param_name, display_name, param_type,
    target_column, required, sort_order
)
SELECT ea.id, 'p_return_photos', 'Return Photos', 'photo_gallery',
       'return_photos', FALSE, 20
FROM metadata.entity_actions ea
WHERE ea.table_name = 'checkouts' AND ea.action_name = 'mark_returned';
```

**Behavior:**
- Gallery editor appears in the action modal with drag-drop upload zone
- Constraints (max_images, allowed_types, max_file_size) loaded from `photo_gallery_config` for `target_column`
- Draft gallery created automatically on first upload
- Photos persist immediately (S3 upload + file record) for thumbnail feedback
- On Confirm: `saveChanges()` finalizes gallery → UUID passed to RPC → RPC links to entity
- If no photos uploaded, NULL is passed to the RPC (optional by default)
- Multiple `photo_gallery` params on one action are supported (each independent)
- Photos are visible and editable on Detail and Edit pages after the action completes

See `examples/neighborhood-hub/init-scripts/25_neh_fix_checkout_instance_status.sql` for a complete working example with checkout and return photo galleries.

### Recurring Time Slots

**Version**: v0.19.0+

Enable RFC 5545 RRULE-compliant recurring schedules for time-slotted entities. Supports patterns like "Every Tuesday and Thursday at 6pm", "First Monday of each month", or "Daily for 10 occurrences".

**Features**:
- Entity-level configuration via `supports_recurring` and `recurring_property_name`
- RRULE validation with DoS prevention (max 1000 occurrences); bounded series expand to their end (capped), open-ended ones on a rolling horizon, kept current by a sweep (v0.89.0)
- Series management UI at `/admin/recurring-schedules` (editor/admin only)
- Conflict check before series creation (v0.92.0): the create wizard lists each date's overlapping records, from a function you name per entity
- Edit and delete scope dialogs: "This only", "This and future", "All"
- Exception handling (cancel, reschedule, modify individual occurrences)
- Go worker for background instance expansion

**Requirements**:
- Civic OS v0.19.0+ (recurring schema + migrations)
- Entity must have a `time_slot` column
- `btree_gist` extension (included in Civic OS)

#### Enabling Recurring for an Entity

```sql
-- 1. Enable recurring in metadata.entities
UPDATE metadata.entities SET
  supports_recurring = TRUE,
  recurring_property_name = 'time_slot'
WHERE table_name = 'reservation_requests';

-- Or via upsert_entity_metadata RPC
SELECT upsert_entity_metadata(
  p_table_name := 'reservation_requests',
  p_display_name := 'Reservation Requests',
  p_description := 'Requests for resource reservations',
  p_sort_order := 10,
  p_supports_recurring := TRUE,
  p_recurring_property_name := 'time_slot'
);
```

#### Granting Series Permissions

Series management requires permissions on the metadata tables:

```sql
-- Grant to editor role
DO $$
DECLARE
  v_editor_id SMALLINT;
BEGIN
  SELECT id INTO v_editor_id FROM metadata.roles WHERE role_key = 'editor';

  -- Series groups (containers)
  PERFORM set_role_permission(v_editor_id, 'time_slot_series_groups', 'read', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_series_groups', 'create', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_series_groups', 'update', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_series_groups', 'delete', TRUE);

  -- Series (RRULE definitions)
  PERFORM set_role_permission(v_editor_id, 'time_slot_series', 'read', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_series', 'create', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_series', 'update', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_series', 'delete', TRUE);

  -- Instances (junction to entities)
  PERFORM set_role_permission(v_editor_id, 'time_slot_instances', 'read', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_instances', 'create', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_instances', 'update', TRUE);
  PERFORM set_role_permission(v_editor_id, 'time_slot_instances', 'delete', TRUE);
END $$;
```

#### Creating a Recurring Series

```sql
-- Create weekly yoga class (Tuesdays and Thursdays, 6-7pm)
SELECT create_recurring_series(
  p_group_name := 'Weekly Yoga Class',
  p_group_description := 'Community yoga sessions',
  p_group_color := '#10B981',
  p_entity_table := 'reservation_requests',
  p_entity_template := jsonb_build_object(
    'resource_id', 1,
    'purpose', 'Weekly Yoga Class',
    'requested_by', 'user-uuid-here',
    'attendee_count', 15
  ),
  p_rrule := 'FREQ=WEEKLY;BYDAY=TU,TH;COUNT=12',
  p_dtstart := '2025-01-07T18:00:00'::timestamp,
  p_duration := 'PT1H',  -- 1 hour duration
  p_timezone := 'America/New_York',
  p_time_slot_property := 'time_slot',
  p_expand_now := TRUE,
  p_skip_conflicts := TRUE
);

-- Optional: expand at least this far ahead at creation (default: 90 days). Since v0.89.0
-- the worker expands further on its own: bounded series to their end, open-ended ones
-- to RECURRING_SERIES_HORIZON_DAYS (see "How far series are expanded" below)
-- p_expand_horizon_days := 365
```

#### Checking a New Series for Conflicts (v0.92.0)

Nothing stops a series whose dates overlap other bookings unless the entity itself has an exclusion constraint, and request-style entities usually do not: the constraint sits on the table a request is copied into later in its workflow (at approval, say). To show those overlaps when a series is created, write a function that lists them and name it in `metadata.entities.recurring_conflict_rpc`. The create wizard calls it on its last step, after the dates are expanded, and lists each overlapping date's records under it, linked to their Detail page. The list is a warning: the series is still created, and if the call fails the wizard says so and leaves Create enabled.

The function must live in `public`, take `(p_template jsonb, p_occurrences tstzrange[])` and return `TABLE(occurrence_index int, display_name text, entity_type text, entity_id text)`:

- `p_template` is the wizard's template form value, keyed by column name. Values arrive as the form holds them, so cast them (`(p_template->>'resource_id')::int`) and allow a missing key.
- `p_occurrences` holds the series' dates in order, at most 100. The wizard expands no further: for a longer series it says only the first 100 dates are shown and checked. `occurrence_index` is 1-based into it; `unnest(p_occurrences) WITH ORDINALITY` gives it.
- Return one row per overlapping record. `display_name` is shown as given, so put anything the reader needs (a status, a hint) in it, in the instance's language: the wizard does not translate it. For several languages, build hints with `metadata.t()`, as the examples' English-only labels do not. Set `entity_type` (the table name) and `entity_id` to link the record, or leave them NULL for plain text.

```sql
CREATE OR REPLACE FUNCTION public.check_reservation_request_conflicts(
  p_template JSONB, p_occurrences TSTZRANGE[]
)
RETURNS TABLE(occurrence_index INT, display_name TEXT, entity_type TEXT, entity_id TEXT)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = public, metadata, pg_catalog
AS $$
  SELECT o.idx::int, r.display_name, 'reservation_requests', r.id::text
  FROM unnest(p_occurrences) WITH ORDINALITY AS o(slot, idx)
  JOIN reservation_requests r ON r.time_slot && o.slot
  WHERE r.resource_id = NULLIF(p_template->>'resource_id', '')::int
  ORDER BY 1, 2
$$;

REVOKE EXECUTE ON FUNCTION public.check_reservation_request_conflicts(JSONB, TSTZRANGE[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.check_reservation_request_conflicts(JSONB, TSTZRANGE[]) TO authenticated;

UPDATE metadata.entities
   SET recurring_conflict_rpc = 'check_reservation_request_conflicts'
 WHERE table_name = 'reservation_requests';
```

Rules:

- Declare it `SECURITY INVOKER` (the default). The wizard calls it with the user's token, so their RLS decides which records the list names. A `SECURITY DEFINER` function would name records the user cannot open; setting one is accepted with a NOTICE.
- Revoke `PUBLIC` and grant `authenticated`, like every RPC (Securing RPC Functions).
- Setting the column checks the function: a missing function, other argument types, other argument names (PostgREST calls it by name, so they must be `p_template` and `p_occurrences`) or another return shape raise `22023`. A function `authenticated` cannot execute is accepted with a NOTICE, since every check would fail until it is granted. Create the function first. Clear the column before dropping the function; a dangling name makes every check fail, and the wizard shows its failed note. `upsert_entity_metadata()` has no parameter for it; use `UPDATE`.
- Keep it fast: it runs while the user waits. Index the columns it filters on, and the time slot (GiST).

Working examples: `examples/community-center/init-scripts/25_recurring_conflict_check.sql` (requests on the same resource still Pending or Approved, with their status, and reservations made directly) and `examples/mottpark/init-scripts/33_recurring_conflict_check.sql` (a single venue: booked public calendar events, and requests still Pending or Approved, since the slot locks only at Secured). v0.92.0 removed `preview_recurring_conflicts()`, which nothing in the app called after the property-level recurring editor was removed.

**Template fields (v0.92.0)**: a series group's template tab includes a field only when its box is checked. The worker inserts just the included fields, so an unchecked column gets its default value, or NULL when it has none, and a checked field left blank is saved as NULL. Unchecking a `NOT NULL` column without a default shows a warning, since every new occurrence would fail to save. Give such columns a default, or keep them checked.

**Template values (v0.92.1)**: a template stores each value as the API takes it. A `timestamptz` (DateTimeLocal) is a UTC instant read in the browser's zone, and a `timestamp` (DateTime) is wall clock with seconds. The template tab shows them in the browser's zone again. Before v0.92.1 the create wizard stored a `timestamptz` as wall clock with no offset, which the worker's insert read in the database session's zone (UTC on most deployments), so occurrences were off by the creator's UTC offset. To repair such a series, open its template tab from the creator's zone and save it with the field checked: the value is rewritten as an instant and the non-exception occurrences follow.

**Blank fields and defaults (v0.92.1)**: the create wizard leaves a blank field (empty text, no selection) out of the template, so the column's default applies to every occurrence; `false` and `0` are values and are kept. A column with a default is optional in the wizard even when it is `NOT NULL`, but a `required` rule in `metadata.validations` still applies. A Boolean starts at its column default, so a `DEFAULT true` checkbox starts checked. The template tab saves only when every checked field is valid; unchecked fields are left out and not validated, and a checked field left blank is saved as NULL, so a checked `NOT NULL` field is required there even with a default (the template tab merges into the stored template and writes to existing records, where NULL would fail): uncheck it to leave it out. Unchecking a field the template holds removes it, so later occurrences get the column default; existing records keep their values. Scripts do the same with `p_remove_keys` (below).

**Which properties a template holds (v0.92.1)**: every property of the entity shown on Create or Edit, except the time slot (the schedule sets it), ManyToMany, PhotoGallery, File, FileImage and FilePDF columns, which a template cannot carry. A Status column is a template field in the wizard: the status chosen there, or the column default when left blank, is each new occurrence's status.

#### Core Tables

| Table | Purpose |
|-------|---------|
| `metadata.time_slot_series_groups` | User-facing containers with name, description, color |
| `metadata.time_slot_series` | RRULE definitions, entity templates, version tracking |
| `metadata.time_slot_instances` | Junction mapping series occurrences to entity records |

#### Key RPCs

| Function | Purpose |
|----------|---------|
| `create_recurring_series()` | Create group + series + expand instances |
| `expand_series_instances()` | Queue expansion to a date (series owner or admin; the app does not call it, the recurring sweep keeps series filled) |
| `split_series_from_date()` | "This and future" edits: new version from the split date, saved with the edited occurrence in one transaction; following non-exception occurrences move to the new time/template in place, COUNT stays a series total (v0.76.9) |
| `update_series_template()` | "All" edits (non-exception occurrences only). Merges `p_new_template` into the stored template; `p_remove_keys text[]` (v0.92.1) first removes keys, which `split_series_from_date()` also takes. Status columns are never changed or removed |
| `cancel_series_occurrence()` | "This only" delete: deletes the record, keeps a `cancelled` tombstone for the date |
| `end_series_from_date()` | "This and future" delete: ends the series the day before the occurrence and deletes every record from that date on, later versions included (v0.78.1) |
| `delete_series_group()` | "All" delete: every version, every record and the group |
| `update_series_schedule()` | Update schedule (new RRULE, dtstart, duration) |
| `reschedule_occurrence()` | Reschedule single occurrence |
| `delete_series_with_instances()` | Delete one series version and its records |

**Series edits and permissions (v0.76.9+)**: `split_series_from_date()` and `update_series_template()` require `update` permission on the entity table as well as series ownership (or admin). Status columns never propagate through a template, so change workflow state with actions. Since v0.86.3 the occurrence edited in a "this and following" split is saved with the caller's own rights: your RLS UPDATE policies and column grants apply to it as they do to a direct edit, and if they refuse the change (or hide the row) the whole split is rolled back with a permission error. An occurrence edited directly (from its own Edit page, an action or SQL) becomes an exception: `rescheduled` if its time slot changed, otherwise `modified`. Later series edits leave it alone. `time_slot_series.timezone` must be an exact IANA name from `pg_timezone_names`, for example `America/New_York`; offsets and wrong-case names are rejected.

**How far series are expanded (v0.89.0)**: a series with an end (`COUNT` or `UNTIL`) gets all its occurrences, up to `RECURRING_SERIES_MAX_DAYS` ahead (default 730); an open-ended series is kept filled `RECURRING_SERIES_HORIZON_DAYS` ahead (default 180). The consolidated worker's recurring sweep (every `RECURRING_SWEEP_INTERVAL`, default `6h`, `0` disables) queues the missing future dates of every active series. It never creates an occurrence before today or on a date that already has one, cancelled and conflict-skipped dates included, and skips paused, `needs_attention` and ended series. To take a date out of a series, cancel the occurrence or delete its record; deleting its `time_slot_instances` row frees the date, and the sweep fills it again. Before v0.89.0 every series stopped 90 days after it was created or rescheduled. `consolidated-worker recurring-sweep --dry-run` lists what a sweep would queue. Instances without an exclusion constraint on the time slot should run the dry run before enabling the sweep, since the worker inserts occurrences unattended.

**End dates (v0.89.0)**: "Ends on" a date includes that date. The app and `modify_rrule_until()` write it as `UNTIL=<date>T235959`, the end of that day in the series' local time, without the `Z` RFC 5545 asks for. Rules written by earlier versions (`T000000Z` from the app, which excluded the date, and `T235959Z` from splits) keep their meaning. Scripts that build rules should use the no-`Z` form, or core's `untilFromEndDate()`.

**Status in templates (v0.89.0)**: a Status column is set when the series is created, from the wizard's template (v0.92.1), and is never changed by a template edit (it never was; the editor used to offer it and drop the change). The series template editor leaves it out, and the read-only template shows it with a note. Change an occurrence's status through its actions.

**Series deletes (v0.78.1+)**: deleting a series record from its Detail page asks for a scope. "This occurrence only" deletes that record; "This and future occurrences" ends the series on the day before and deletes that record and every later one, including records edited on their own and every later version from a "this and future" edit; "All occurrences" deletes the whole group. Every delete RPC requires `delete` permission on the entity table as well as series ownership (or admin). These are **hard deletes**: the framework has no soft delete yet, so a deleted record can only be restored from a backup. If another table references the records with a restricting foreign key (`ON DELETE RESTRICT` or `NO ACTION`, the default), the delete fails as a whole and nothing is removed; add `ON DELETE CASCADE` or `SET NULL` where dependent rows should follow, or clear them first.

#### Complete Example

See `examples/community-center/init-scripts/14_recurring_reservations.sql` for a complete implementation with:
- Entity configuration for recurring reservation requests
- Permission grants for editor role
- Sample series (Weekly Yoga, Monthly Board Meeting)
- RRULE patterns for weekly and monthly recurrence

See `docs/notes/RECURRING_TIMESLOT_DESIGN.md` for complete architecture documentation.

### Entity Notes System

**Version**: v0.16.0+

Add first-class notes/comments to any entity via metadata configuration. Supports both human-authored notes and system-generated notes (e.g., status change audit trail).

**Features**:
- Opt-in per entity via `enable_notes` flag in `metadata.entities`
- Virtual permissions pattern (`{entity}:notes`) for fine-grained access control
- Markdown support (bold, italic, links) with sanitized rendering
- System notes with "Auto" badge, written only by triggers and actions you install (v0.104.1)
- User display with full name and avatar
- Excel export with optional "Notes" worksheet
- RLS-enforced edit/delete (own notes only; nobody edits a system note, and only admins delete one)

**Requirements**:
- Civic OS v0.16.0+ (notes schema + migrations)
- Entity must exist in `metadata.entities`

#### Enabling Notes for an Entity

```sql
-- 1. Enable notes for the entity
UPDATE metadata.entities
SET enable_notes = TRUE
WHERE table_name = 'reservations';

-- 2. Grant permissions to roles (virtual permission pattern)
SELECT set_role_permission(get_role_id('editor'), 'reservations:notes', 'create', TRUE);
SELECT set_role_permission(get_role_id('editor'), 'reservations:notes', 'read', TRUE);
SELECT set_role_permission(get_role_id('user'), 'reservations:notes', 'read', TRUE);
```

After enabling, the Notes section appears on Detail pages for that entity. Users with `read` permission can view notes; users with `create` permission can add notes and edit/delete their own.

#### Permission Model

Notes use virtual permissions with restricted operations:

| Permission | Effect |
|------------|--------|
| `{entity}:notes:read` | View all notes for entity records |
| `{entity}:notes:create` | Add new notes, edit/delete own notes |

**Note**: `update` and `delete` are not separate permissions. Users with `create` permission can edit/delete only their own notes (enforced by RLS). An edit can change a note's text and its `is_internal` flag, never its type, record or author. A note is always written under the name of the person who creates it, admins included (v0.104.1).

The Permissions admin page (`/permissions`) automatically shows only Read/Create checkboxes for `:notes` permissions.

#### System Notes (Audit Trail)

Create automatic notes when entity state changes using PostgreSQL triggers. Write them by calling `create_entity_note()` with `p_note_type := 'system'`, never by inserting into `metadata.entity_notes`:

```sql
-- Generic status change note function (reusable)
CREATE OR REPLACE FUNCTION add_status_change_note()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_old_status TEXT;
    v_new_status TEXT;
BEGIN
    SELECT display_name INTO v_old_status FROM metadata.statuses WHERE id = OLD.status_id;
    SELECT display_name INTO v_new_status FROM metadata.statuses WHERE id = NEW.status_id;

    PERFORM create_entity_note(
        p_entity_type := TG_TABLE_NAME::NAME,
        p_entity_id := NEW.id::TEXT,
        p_content := format('Status changed from **%s** to **%s**', v_old_status, v_new_status),
        p_note_type := 'system',
        p_author_id := current_user_id()
    );

    RETURN NEW;
END;
$$;

-- Attach to specific entity
CREATE TRIGGER reservations_status_change_note
    AFTER UPDATE OF status_id ON reservations
    FOR EACH ROW
    WHEN (OLD.status_id IS DISTINCT FROM NEW.status_id)
    EXECUTE FUNCTION add_status_change_note();
```

System notes display with an "Auto" badge and distinct styling to differentiate from human notes. No notes permission is needed to cause one: the user only needs to be allowed to make the change that fires the trigger.

**Who can write a system note** (v0.104.1). A system note is a record of what happened, so only code you install writes one:

| Caller of `create_entity_note(..., 'system')` | Result |
|---|---|
| A trigger, `SECURITY DEFINER` or not | Written |
| An entity action or other RPC that is `SECURITY DEFINER` | Written |
| An entity action or other RPC that is not `SECURITY DEFINER` | Refused with `42501`, and the action's other changes roll back |
| A migration, a worker or a scheduled job | Written |
| A direct API call (`POST /rpc/create_entity_note`), admins included | Refused with `42501` |

A `SECURITY DEFINER` action skips RLS, so it must check its caller before it writes anything; see [Securing RPC Functions](#securing-rpc-functions-v0765). A trigger that is not `SECURITY DEFINER` can write a system note only under the current user's name, unless that user is an admin.

**Editing and deleting**: nobody edits a system note over the API, not even the user it names, and only admins delete one. The Notes section shows Edit and Delete accordingly.

**Before upgrading to v0.104.1**, list the functions on your instance that write notes with the caller's rights:

```sql
WITH f AS (
    SELECT p.oid::regprocedure AS function,
           p.prorettype = 'trigger'::regtype AS is_trigger,
           COALESCE(pg_get_function_sqlbody(p.oid), p.prosrc) AS body
    FROM pg_proc p
    WHERE NOT p.prosecdef
      AND p.prokind IN ('f', 'p')
      AND p.proname <> 'create_entity_note'
)
SELECT function,
       is_trigger,
       body ~* 'insert\s+into\s+((metadata|public)\.)?entity_notes\M' AS inserts_directly,
       body ~ '''system''' AS mentions_system
FROM f
WHERE body ~* 'insert\s+into\s+((metadata|public)\.)?entity_notes\M'
   OR body ~* '\mcreate_entity_note\s*\('
ORDER BY 1;
```

Read each function listed. It needs a change in these cases:

- **It inserts into `entity_notes` itself** (`inserts_directly`): call `create_entity_note()` instead, in a trigger too.
- **It writes a system note and users call it** (`mentions_system`, not `is_trigger`): make it `SECURITY DEFINER` with a permission check. A function that only a trigger, a job or a definer function calls needs no change.
- **It writes an ordinary note under another person's name** (it passes a `p_author_id` other than `current_user_id()`), in a trigger too: v0.104.0 allowed this when an admin was signed in, and v0.104.1 refuses it with `Permission denied`, which rolls back the admin's save. Leave `p_author_id` out, so the note carries the name of the person who made the change, or make the function `SECURITY DEFINER`, with a permission check if users can call it.

The migration prints the first two cases as `check function ...` notices and never fails because of them. It does not look for the third, so run the query for that one. It also names a `SECURITY DEFINER` function whose owner may not write notes, which happens when a role other than the one that runs migrations owns it. Both are text searches: they miss a function that builds its SQL at run time.

#### Excel Export with Notes

When exporting entities with notes enabled:
1. User clicks Export button
2. Modal appears with "Include notes" checkbox (checked by default)
3. If checked, export includes a second "Notes" worksheet

Notes worksheet columns:
| Column | Description |
|--------|-------------|
| Record ID | The entity record ID (e.g., reservation ID) |
| Note ID | Unique note identifier |
| Author | User's full name (falls back to display name) |
| Date | Note creation timestamp |
| Type | "Note" for human notes, "System" for auto-generated |
| Content | Note text (markdown stripped for Excel) |

#### NotesService API

```typescript
import { NotesService } from './services/notes.service';

// Get notes for a single entity record
notesService.getNotes('reservations', '123')
  .subscribe(notes => console.log(notes));

// Get notes for multiple entity records (batch)
notesService.getNotesForEntities('reservations', ['123', '456', '789'])
  .subscribe(notes => console.log(notes));

// Create a note
notesService.createNote('reservations', '123', 'This is my note')
  .subscribe(response => console.log(response));

// Update own note
notesService.updateNote(noteId, 'Updated content')
  .subscribe(response => console.log(response));

// Delete own note
notesService.deleteNote(noteId)
  .subscribe(response => console.log(response));
```

#### EntityNote Interface

```typescript
interface EntityNote {
  id: number;
  entity_type: string;
  entity_id: string;
  author_id: string;
  author?: {
    id: string;
    display_name: string;
    full_name?: string;
  };
  content: string;
  note_type: 'note' | 'system';
  is_internal: boolean;
  created_at: string;
  updated_at: string;
}
```

See `examples/community-center/init-scripts/11_enable_notes.sql` for a complete working example with status change triggers.

### Static Text Blocks

**Version**: v0.17.0+

Add static markdown content to Detail, Create, and Edit pages without database columns. Useful for rental agreements, terms of service, section headers, submission guidelines, help text, and contact information.

**Features**:
- Full Markdown support (headers, lists, bold, italic, links)
- Sort order integration with properties (interspersed positioning)
- Per-page visibility (`show_on_detail`, `show_on_create`, `show_on_edit`)
- Column width control (1-8 grid columns, 8 = full width)
- Drag-and-drop reordering in Property Management UI

**Requirements**:
- Civic OS v0.17.0+ (static text schema + migrations)

#### Adding Static Text

```sql
-- Add rental agreement at bottom of detail/create pages
INSERT INTO metadata.static_text (
  table_name, content, sort_order, column_width,
  show_on_detail, show_on_create, show_on_edit
) VALUES (
  'reservation_requests',
  '## Rental Agreement

By submitting this reservation request, you agree to:
1. Pay all associated fees on time
2. Follow facility rules and guidelines
3. Leave the space in its original condition

*Contact staff with questions.*',
  999,    -- High sort_order = appears after properties
  2,      -- Column width: 2 = full width (default)
  TRUE,   -- Show on detail pages
  TRUE,   -- Show on create forms
  FALSE   -- Hide on edit forms
);

-- Add submission guidelines at TOP of create form only
INSERT INTO metadata.static_text (
  table_name, content, sort_order, column_width,
  show_on_detail, show_on_create, show_on_edit
) VALUES (
  'reservation_requests',
  '### Before You Submit

Please have the following ready:
- Preferred date and time slot
- Purpose of reservation
- Contact phone number',
  5,      -- Low sort_order = appears before properties
  2,
  FALSE,  -- Don't show on detail
  TRUE,   -- Show on create
  FALSE   -- Don't show on edit
);
```

#### Video Embeds

**Version**: v0.50.0+

`@[video](url)` on a line of its own embeds a YouTube video, in static text and anywhere else markdown renders (notes, Markdown properties). `youtube.com/watch?v=`, `youtu.be/`, `youtube.com/embed/` and `youtube.com/playlist?list=` links are accepted, and a `t=` or `start=` timestamp is kept. The player always loads from the privacy-enhanced `https://www.youtube-nocookie.com`; a link to any other host renders as a plain link.

The frontend image's Content-Security-Policy must allow that host in `frame-src`, or browsers block the player. The image does so since v0.88.0 (`docker/frontend/nginx.conf`); before then embedded videos only played under `ng serve`, which sends no CSP. A proxy that sets its own CSP in front of the frontend needs `frame-src https://www.youtube-nocookie.com` too.

```sql
INSERT INTO metadata.static_text (table_name, content, sort_order, column_width)
VALUES ('reservation_requests', '### How to book

@[video](https://www.youtube.com/watch?v=dQw4w9WgXcQ)', 1, 2);
```

#### Schema Reference

| Column | Type | Default | Description |
|--------|------|---------|-------------|
| `id` | SERIAL | auto | Primary key |
| `table_name` | NAME | required | Target entity table name |
| `content` | TEXT | required | Markdown content (max 10,000 chars) |
| `sort_order` | INT | 100 | Position relative to properties |
| `column_width` | SMALLINT | 2 | Width: 1-8 (8 = full width) |
| `show_on_detail` | BOOLEAN | TRUE | Show on detail pages |
| `show_on_create` | BOOLEAN | FALSE | Show on create forms |
| `show_on_edit` | BOOLEAN | FALSE | Show on edit forms |

#### Column Width Examples

| Width | Grid Columns | Use Case |
|-------|--------------|----------|
| 1 | 1/8 | Narrow hint |
| 2 | 2/8 (quarter) | Short text |
| 4 | 4/8 (half) | Side-by-side with property |
| 8 | 8/8 (full) | Full agreements, section dividers |

#### Managing via Property Management UI

Static text blocks appear in the Property Management page (`/property-management`) alongside entity properties. They are styled with a distinct background and can be reordered via drag-and-drop. Sort order changes are saved to the database in real-time.

See `docs/development/STATIC_TEXT_FEATURE.md` for complete implementation details and `examples/community-center/init-scripts/12_static_text_example.sql` for a working example.

### Payment System

**Version**: v0.13.0+

Enable secure payment processing for any entity using metadata-driven configuration with Stripe integration. Payments are displayed as badges on List pages and detailed payment flows on Detail pages.

**Features**:
- Metadata-driven payment initiation (no hardcoded table names)
- Domain-specific payment logic via RPC functions
- Stripe payment intent creation via River-based Go microservice
- Payment status tracking (`pending_intent`, `pending`, `succeeded`, `failed`, `canceled`)
- Automatic retry on failed payments
- Webhook-based status updates
- Support for immediate or deferred capture

**Requirements**:
- Civic OS v0.13.0+ (payment metadata + schema)
- Stripe account with API keys
- PostgreSQL database with River queue (`metadata.river_job`)
- Payment worker service (part of consolidated-worker-go)

#### How It Works

The payment system uses **metadata-driven configuration** to enable payments on any entity without hardcoding table names in the frontend.

**Architecture Overview**:

1. **Payment Infrastructure** (v0.13.0 migrations):
   - `payments.transactions` table - Stores all payment records
   - `payments.payment_transactions` view - Public view with user data joined
   - `metadata.entities.payment_initiation_rpc` column - Stores RPC function name
   - `metadata.entities.payment_capture_mode` column - Stores capture timing
   - `public.schema_entities` view - **Exposes payment metadata to frontend**

2. **Domain-Specific Integration** (your init scripts):
   - Add `payment_transaction_id UUID` FK column to your entity table
   - Create payment initiation RPC with domain-specific cost calculation
   - Configure `payment_initiation_rpc` and `payment_capture_mode` in `metadata.entities`

3. **Frontend Detection** (automatic):
   - Frontend reads `schema_entities` view via PostgREST
   - Detects `Payment` property type from `payment_transaction_id` column
   - Checks `entity.payment_initiation_rpc` to enable "Pay Now" button
   - Calls configured RPC when user clicks button

**Critical: View vs Table Distinction**

The frontend queries `public.schema_entities` **VIEW**, not `metadata.entities` **TABLE** directly. This separation provides:
- **Security**: Views enforce RLS and filter sensitive data
- **Abstraction**: View definitions can change without altering frontend code
- **Performance**: Views aggregate data from multiple tables in one query

The v0.13.0 migration updates BOTH:
- `metadata.entities` table (adds `payment_initiation_rpc`, `payment_capture_mode` columns)
- `public.schema_entities` view (exposes new columns to frontend)

**Without the view update**, the frontend would never receive payment metadata even if it exists in the database table.

#### Adding Payments to an Entity

Follow this pattern to enable payments for any entity (e.g., `reservation_requests`, `orders`, `invoices`):

**Step 1: Add payment_transaction_id column**

```sql
-- Add UUID FK to payments.transactions
ALTER TABLE public.reservation_requests
  ADD COLUMN payment_transaction_id UUID
    REFERENCES payments.transactions(id) ON DELETE SET NULL;

COMMENT ON COLUMN public.reservation_requests.payment_transaction_id IS
'Link to payment record in payments.transactions. Null if payment not yet initiated.';

-- Create index for payment lookups (required for performance)
CREATE INDEX idx_reservation_requests_payment_id
  ON public.reservation_requests(payment_transaction_id)
  WHERE payment_transaction_id IS NOT NULL;
```

**Step 2: Create domain-specific payment initiation RPC**

All payment RPCs **must follow this standardized pattern**:
- **Parameter**: `p_entity_id` (BIGINT or TEXT depending on entity PK type)
- **Return**: UUID (payment_id from `payments.transactions`)
- **Security**: `SECURITY DEFINER` with proper authorization checks
- **Helpers**: Use `payments.check_existing_payment()` and `payments.create_and_link_payment()` to reduce boilerplate

**Helper Functions** (provided by v0.13.0 migration):

These helper functions reduce boilerplate code (~50 lines per RPC) and prevent common integration errors like duplicate charges or orphaned payment records. **All payment RPCs should use these helpers** instead of implementing idempotency and linking logic manually.

1. **`payments.check_existing_payment(payment_id UUID) RETURNS TEXT`**

   Handles idempotency logic for payment creation. Returns status indicating whether to create new payment, reuse existing, or reject as duplicate.

   **Parameters**:
   - `payment_id` - Existing `payment_transaction_id` from entity (may be NULL)

   **Return Values**:
   - `'create_new'` - No existing payment or previous payment failed/canceled, safe to create new payment
   - `'reuse'` - Payment exists in `pending_intent` or `pending` status, return existing payment_id to user (payment in progress)
   - `'duplicate'` - Payment already succeeded, raise exception to prevent double-charging

   **Usage**:
   ```sql
   v_idempotency_status := payments.check_existing_payment(v_entity.payment_transaction_id);

   IF v_idempotency_status = 'reuse' THEN
     RETURN v_entity.payment_transaction_id;  -- Payment already in progress
   END IF;

   IF v_idempotency_status = 'duplicate' THEN
     RAISE EXCEPTION 'Payment already succeeded for this entity';
   END IF;
   -- v_idempotency_status = 'create_new', proceed to create payment
   ```

   **Why This Matters**: Without proper idempotency checks, users clicking "Pay Now" multiple times could be charged twice. This helper ensures:
   - In-progress payments are reused (prevents duplicate Stripe PaymentIntents)
   - Succeeded payments cannot be retried (prevents double-charging)
   - Failed/canceled payments can be retried (allows recovery from errors)

2. **`payments.create_and_link_payment(...) RETURNS UUID`**

   Creates payment record in `payments.transactions` and atomically links it to your entity table. Handles all boilerplate for status, currency, provider, and user_id initialization.

   **Full Signature**:
   ```sql
   payments.create_and_link_payment(
     entity_table_name NAME,           -- Entity table name (e.g., 'reservation_requests')
     entity_pk_column NAME,             -- Entity PK column name (e.g., 'id')
     entity_pk_value ANYELEMENT,        -- Entity PK value (e.g., 123 or '550e8400-e29b-41d4-a716-446655440000')
     payment_fk_column NAME,            -- Payment FK column name (e.g., 'payment_transaction_id')
     amount NUMERIC,                    -- Payment amount in dollars (e.g., 50.00)
     description TEXT,                  -- Payment description for Stripe (e.g., 'Reservation for Main Hall')
     user_id UUID DEFAULT current_user_id(),  -- User making payment (defaults to current user)
     currency TEXT DEFAULT 'USD'        -- Currency code (defaults to USD)
   ) RETURNS UUID                       -- Returns payment_id from payments.transactions
   ```

   **Parameters Explained**:
   - `entity_table_name` - Your entity's table name (qualified with schema if not `public`)
   - `entity_pk_column` - Primary key column of your entity (usually `'id'`)
   - `entity_pk_value` - The specific entity ID (BIGINT, INT, UUID, or TEXT depending on your PK type)
   - `payment_fk_column` - Name of the UUID FK column linking to `payments.transactions` (usually `'payment_transaction_id'`)
   - `amount` - Payment amount as NUMERIC (e.g., `50.00` for $50.00)
   - `description` - Human-readable description shown in Stripe Dashboard and receipts
   - `user_id` - (Optional) Override user making payment (defaults to `current_user_id()`)
   - `currency` - (Optional) Currency code (defaults to `'USD'`)

   **Usage Example**:
   ```sql
   RETURN payments.create_and_link_payment(
     'reservation_requests',           -- Table name
     'id',                              -- PK column
     p_entity_id,                       -- PK value (from RPC parameter)
     'payment_transaction_id',          -- FK column
     v_cost,                            -- Amount (calculated earlier)
     format('Reservation for %s', v_resource_name)  -- Description
     -- user_id defaults to current_user_id()
     -- currency defaults to 'USD'
   );
   ```

   **What It Does Atomically**:
   - Inserts payment record with `status = 'pending_intent'`, `provider = 'stripe'`
   - Updates entity table to link payment: `UPDATE {table} SET {fk_column} = payment_id WHERE {pk_column} = {pk_value}`
   - Returns payment UUID for RPC to return to frontend
   - Trigger automatically enqueues River job for Stripe PaymentIntent creation

   **Why This Matters**: Manual payment creation requires careful attention to:
   - Setting correct initial status (`pending_intent`, not `pending`)
   - Atomically linking payment to entity (prevents orphaned payments)
   - Using correct user_id (prevents payments attributed to wrong user)
   - Handling different PK types (BIGINT, UUID, etc.) without SQL injection

   This helper handles all edge cases correctly and prevents common errors like orphaned payments or wrong user attribution.

**Example RPC (using helpers)**:

```sql
CREATE OR REPLACE FUNCTION public.initiate_reservation_request_payment(
  p_entity_id BIGINT  -- Standardized parameter name
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, metadata  -- Pin lookups: SECURITY DEFINER must not trust the caller's path
AS $$
DECLARE
  v_request RECORD;
  v_cost NUMERIC(10,2);
  v_idempotency_status TEXT;
  v_description TEXT;
BEGIN
  -- 0. Authentication guard (SECURITY DEFINER functions must authorize in the body)
  IF current_user_id() IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING HINT = 'Must be logged in to pay for a reservation request';
  END IF;

  -- 1. Fetch entity data with row lock (prevent race conditions)
  SELECT rr.*, res.display_name AS resource_name, res.hourly_rate
  INTO v_request
  FROM public.reservation_requests rr
  JOIN public.resources res ON rr.resource_id = res.id
  WHERE rr.id = p_entity_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Reservation request not found: %', p_entity_id;
  END IF;

  -- 2. Authorize: Only entity owner can initiate payment
  -- IS DISTINCT FROM, not !=: "!=" yields NULL (and skips the check) when either side is NULL
  IF v_request.requested_by IS DISTINCT FROM current_user_id() THEN
    RAISE EXCEPTION 'You can only make payments for your own reservation requests';
  END IF;

  -- 3. Check for existing payment (GENERALIZED HELPER)
  v_idempotency_status := payments.check_existing_payment(v_request.payment_transaction_id);

  IF v_idempotency_status = 'reuse' THEN
    RETURN v_request.payment_transaction_id;  -- Payment in progress
  END IF;

  IF v_idempotency_status = 'duplicate' THEN
    RAISE EXCEPTION 'Payment already succeeded for this request';
  END IF;
  -- v_idempotency_status = 'create_new', fall through

  -- 4. Business validation (domain-specific)
  -- Resolve statuses by status_key: metadata.statuses ids are shared by every
  -- entity type, so a literal id breaks as soon as another entity's statuses exist.
  IF v_request.status_id IS DISTINCT FROM get_status_id('reservation_request', 'pending') THEN
    RAISE EXCEPTION 'Can only pay for pending requests';
  END IF;

  -- 5. Calculate cost (domain-specific logic)
  v_cost := public.calculate_reservation_cost(v_request.resource_id, v_request.time_slot);

  IF v_cost <= 0 THEN
    RAISE EXCEPTION 'Request does not require payment (cost: $%)', v_cost;
  END IF;

  -- 6. Create and link payment (GENERALIZED HELPER)
  v_description := format('Reservation Request for %s - %s',
    v_request.resource_name, v_request.purpose);

  RETURN payments.create_and_link_payment(
    'reservation_requests',      -- Entity table
    'id',                         -- Entity PK column
    p_entity_id,                  -- Entity PK value
    'payment_transaction_id',     -- Payment FK column
    v_cost,                       -- Amount
    v_description                 -- Description
    -- user_id defaults to current_user_id()
    -- currency defaults to 'USD'
  );
END;
$$;

COMMENT ON FUNCTION public.initiate_reservation_request_payment IS
'Initiate payment for reservation request. Uses helper functions to reduce boilerplate
and prevent common errors. Only request owner can initiate. Follows standardized payment
RPC pattern: accepts p_entity_id parameter, returns UUID.';

GRANT EXECUTE ON FUNCTION public.initiate_reservation_request_payment TO authenticated;
-- PostgreSQL grants EXECUTE to PUBLIC on every new function; the GRANT above does not remove it
REVOKE EXECUTE ON FUNCTION public.initiate_reservation_request_payment(bigint) FROM PUBLIC;
```

**Step 3: Configure payment metadata**

This enables the "Pay Now" button on Detail pages:

```sql
-- Configure payment initiation for reservation_requests entity
UPDATE metadata.entities
SET
  payment_initiation_rpc = 'initiate_reservation_request_payment',
  payment_capture_mode = 'immediate'  -- or 'deferred' for manual capture later
WHERE table_name = 'reservation_requests';

-- Configure payment property display (optional - customize labels/visibility)
INSERT INTO metadata.properties (
  table_name, column_name,
  display_name, description,
  sort_order,
  show_on_list, show_on_create, show_on_edit, show_on_detail
) VALUES (
  'reservation_requests', 'payment_transaction_id',
  'Payment', 'Payment transaction for this reservation request',
  100,  -- Show at bottom
  TRUE, FALSE, FALSE, TRUE  -- List + Detail only (not create/edit)
) ON CONFLICT (table_name, column_name) DO UPDATE SET
  display_name = EXCLUDED.display_name,
  description = EXCLUDED.description;
```

**Step 4: Grant permissions**

```sql
-- Allow authenticated users to view their own payment transactions
GRANT SELECT ON payments.transactions TO authenticated;

-- RLS policy: Users can only see their own payments
CREATE POLICY "Users see own payments" ON payments.transactions
  FOR SELECT TO authenticated
  USING (user_id = current_user_id());
```

#### Payment Workflow

1. **User creates entity** (e.g., reservation_request) - `payment_transaction_id` is NULL
2. **User clicks "Pay Now"** on Detail page - Framework calls configured RPC (`payment_initiation_rpc`)
3. **RPC validates and creates payment** - Record inserted with `status = 'pending_intent'`
4. **Trigger enqueues River job** - Payment worker creates Stripe PaymentIntent
5. **Worker updates with client_secret** - Status changes to `pending`, UI opens payment modal
6. **User completes payment** - Stripe Elements collects card details
7. **Stripe webhook updates status** - `succeeded`, `failed`, or `canceled`
8. **Domain logic runs** - The entity's payment event handler (v0.93.0, see Payment Events) marks the record paid, sends confirmation, etc.

#### Payment Capture Modes

**Immediate Capture** (default):
```sql
payment_capture_mode = 'immediate'
```
- Funds captured immediately when payment succeeds
- Best for: Digital goods, instant services, non-refundable items

**Deferred Capture**:
```sql
payment_capture_mode = 'deferred'
```
- Funds authorized but not captured (held for up to 7 days)
- Manual capture via Stripe Dashboard or API
- Best for: Reservations that may be canceled, pre-orders, hotel bookings

#### Webhook Architecture

Stripe webhooks update payment status after user completes payment. The webhook flow uses **HTTP endpoints** (not PostgREST RPC) due to Stripe's signature verification requirements.

**Why HTTP Instead of PostgREST?**

Stripe webhooks require access to the **raw request body** for signature verification using HMAC-SHA256. PostgREST processes JSON payloads and doesn't expose the raw body to RPC functions, making signature verification impossible. The payment worker runs a dedicated HTTP server to handle webhook requests directly.

**Webhook Flow**:

1. **Stripe sends webhook** → HTTP POST to `https://your-domain.com/webhooks/stripe`
2. **Worker verifies signature** → Uses `STRIPE_WEBHOOK_SECRET` to verify request authenticity
3. **Worker updates database** → Transaction: insert `metadata.webhooks` + update `payments.transactions` status
4. **Worker responds 200 OK** → Stripe marks webhook as delivered

**Architecture Components**:

```
Stripe → [HTTP: /webhooks/stripe] → Payment Worker → PostgreSQL
                                     - Signature verification
                                     - Idempotent processing
                                     - Transactional updates
```

**Setting Up Webhooks**:

**1. Configure Webhook URL in Stripe Dashboard**

Production:
- URL: `https://your-domain.com/webhooks/stripe`
- Events to send: `payment_intent.succeeded`, `payment_intent.payment_failed`, `payment_intent.canceled`, `charge.refunded`
- Copy the **Signing secret** (starts with `whsec_`)

Development:
- Use Stripe CLI for local testing: `stripe listen --events payment_intent.succeeded,payment_intent.payment_failed,payment_intent.canceled,charge.refunded --forward-to http://localhost:8081/webhooks/stripe` (Stripe CLI 1.53+ requires `--events`)
- CLI prints signing secret to console

**2. Set Environment Variable**

```bash
# Production (from Stripe Dashboard webhook settings)
STRIPE_WEBHOOK_SECRET=whsec_abc123...

# Development (from Stripe CLI output)
STRIPE_WEBHOOK_SECRET=whsec_xyz789...
```

**3. Verify Worker Configuration**

Check payment worker logs on startup:
```
[Init] Stripe Webhook Secret: whsec_***xyz789
[Init] ✓ Webhook server initialized
[Init] Starting HTTP webhook server...
HTTP Server: Listening on :8080/webhooks/stripe
```

**Testing Webhooks Locally**:

Use Stripe CLI to forward webhooks from Stripe's test environment to your local worker:

```bash
# Start Stripe listener (forwards webhooks to local worker; Stripe CLI 1.53+ requires --events)
stripe listen --events payment_intent.succeeded,payment_intent.payment_failed,payment_intent.canceled,charge.refunded \
  --forward-to http://localhost:8081/webhooks/stripe

# In another terminal, trigger test webhook events
stripe trigger payment_intent.succeeded
stripe trigger payment_intent.payment_failed

# Check worker logs for webhook processing
docker logs -f civic-os-consolidated-worker | grep Webhook
```

**Expected output** (successful webhook):
```
[Webhook] Processing event: id=evt_abc123, type=payment_intent.succeeded
[Webhook] Created webhook record: abc-123-def-456
[Webhook] Marking payment pi_xyz789 as succeeded
[Webhook] ✓ Payment pi_xyz789 marked as succeeded
[Webhook] ✓ Event evt_abc123 processed successfully
```

**Webhook Idempotency**:

The webhook handler automatically prevents duplicate processing:
- `metadata.webhooks` table has unique constraint on `(provider, provider_event_id)`
- Duplicate webhooks return 200 OK without processing (Stripe requires 200 for idempotency)
- Check `metadata.webhooks.processed = TRUE` to see which events succeeded

**Verifying Webhook Delivery**:

```sql
-- Check recent webhook events
SELECT
  id,
  event_type,
  signature_verified,
  processed,
  processed_at,
  error_message,
  created_at
FROM metadata.webhooks
WHERE provider = 'stripe'
ORDER BY created_at DESC
LIMIT 10;

-- Find unprocessed webhooks (should be empty in healthy system)
SELECT * FROM metadata.webhooks
WHERE provider = 'stripe' AND processed = FALSE;
```

**Stripe Dashboard**:
- Go to Developers → Webhooks → [Your endpoint]
- View webhook delivery history and retry failed deliveries
- Check response codes (200 = success, 500 = error)

**Common Webhook Issues**:
- **Webhooks not arriving**: Verify endpoint URL in Stripe Dashboard (must be publicly accessible)
- **Signature verification fails**: `STRIPE_WEBHOOK_SECRET` doesn't match webhook signing secret
- **"Payment not found" warnings**: Orphaned PaymentIntent from retry (safe to ignore - see Troubleshooting)

#### Monitoring & Troubleshooting

**Check payment status**:
```sql
-- View recent payments with user details
SELECT
  p.id,
  p.created_at,
  u.display_name AS user_name,
  u.email,
  p.amount,
  p.currency,
  p.status,
  p.description,
  p.error_message
FROM payments.transactions p
JOIN metadata.civic_os_users u ON p.user_id = u.id
ORDER BY p.created_at DESC
LIMIT 20;

-- Count payments by status
SELECT status, COUNT(*), SUM(amount) AS total_amount
FROM payments.transactions
GROUP BY status;
```

**Check River job queue**:
```sql
-- Queue depth (pending payment intent creation)
SELECT COUNT(*)
FROM metadata.river_job
WHERE kind = 'create_payment_intent' AND state = 'available';

-- Failed jobs
SELECT id, state, errors, attempt, max_attempts, args
FROM metadata.river_job
WHERE kind IN ('create_payment_intent', 'handle_payment_webhook')
  AND state = 'retryable'
ORDER BY scheduled_at DESC
LIMIT 10;
```

**Worker logs**:
```bash
# View payment worker logs
docker logs -f civic-os-consolidated-worker | grep -i payment

# Check worker is running
docker ps | grep consolidated-worker
```

**Troubleshooting Guide**:

**Issue 1: Payment Stuck in `pending_intent` Status**

**Symptom**: Payment record created but `provider_client_secret` remains NULL, modal never opens

**Root Causes**:
- Payment worker not running
- Invalid Stripe API key
- River job failed to enqueue
- Job stuck in retry queue

**Diagnostic Steps**:

1. Check if payment worker is running:
```bash
docker ps | grep consolidated-worker
# Should show container with "Up" status

# Check worker logs for errors
docker logs civic-os-consolidated-worker | tail -50
```

2. Query River job queue for stuck jobs:
```sql
-- Check if job was created for this payment
SELECT
  j.id,
  j.state,
  j.attempt,
  j.max_attempts,
  j.errors,
  j.scheduled_at,
  j.args->>'payment_id' AS payment_id
FROM metadata.river_job j
WHERE j.kind = 'create_payment_intent'
  AND j.args->>'payment_id' = 'YOUR_PAYMENT_UUID'  -- Replace with actual payment_id
ORDER BY j.created_at DESC;

-- State meanings:
-- 'available' = waiting to be picked up by worker
-- 'running' = currently processing
-- 'completed' = successfully processed
-- 'retryable' = failed but will retry
-- 'discarded' = failed max attempts
```

3. Check Stripe API key configuration:
```bash
# Verify environment variable is set
docker exec civic-os-consolidated-worker printenv STRIPE_API_KEY
# Should print: sk_test_... or sk_live_...
```

4. Examine job errors:
```sql
-- View error details from failed jobs
SELECT
  id,
  state,
  errors,  -- JSON array of error messages
  attempt,
  max_attempts,
  created_at,
  scheduled_at
FROM metadata.river_job
WHERE kind = 'create_payment_intent'
  AND state IN ('retryable', 'discarded')
ORDER BY created_at DESC
LIMIT 5;
```

**Fix**:
- Worker not running → Start worker: `docker-compose up -d civic-os-consolidated-worker`
- Invalid API key → Update `STRIPE_API_KEY` environment variable and restart worker
- Job discarded → Check `errors` column for Stripe API error, fix root cause, then manually retry payment (user clicks "Pay Now" again)

---

**Issue 2: Payment Modal Doesn't Open (Client Secret NULL)**

**Symptom**: User clicks "Pay Now" but nothing happens, or error appears in browser console

**Root Cause**: CreateIntentJob succeeded but didn't update `provider_client_secret` (should never happen with helper functions)

**Diagnostic Steps**:

1. Check payment record:
```sql
-- Verify client secret was populated
SELECT
  id,
  status,
  provider_payment_id,  -- Stripe PaymentIntent ID (pi_...)
  provider_client_secret,  -- Client secret for Stripe Elements (should NOT be NULL)
  created_at,
  updated_at
FROM payments.transactions
WHERE id = 'YOUR_PAYMENT_UUID';
```

2. Check browser console (F12):
```
Error: Missing clientSecret
  or
Error: Invalid publishable key
```

3. Verify the Stripe publishable key. The repository ships none, so set `stripe_publishable_key` in `/admin/config` (or `STRIPE_PUBLISHABLE_KEY` on the container); without one, checkout shows "Payments are not configured for this site".

**Fix**:
- `provider_client_secret` NULL → Check worker logs for CreateIntentJob errors, Stripe API may have rejected intent creation
- "Invalid publishable key" → Update `stripe_publishable_key` (`/admin/config`) or `STRIPE_PUBLISHABLE_KEY` with the correct Stripe publishable key (must match secret key's account)

---

**Issue 3: Webhook Events Not Processing**

**Symptom**: Payment completes in Stripe UI but status never updates to `succeeded` in database

**Root Causes**:
- Webhook URL not configured in Stripe Dashboard
- Incorrect `STRIPE_WEBHOOK_SECRET`
- Worker HTTP server not accessible from internet (production) or Stripe CLI not running (development)

**Diagnostic Steps**:

1. Check if webhook record was created:
```sql
-- Check recent webhook events
SELECT
  id,
  event_type,
  signature_verified,
  processed,
  error_message,
  created_at
FROM metadata.webhooks
WHERE provider = 'stripe'
ORDER BY created_at DESC
LIMIT 10;

-- If no records → webhooks not reaching worker
-- If signature_verified = FALSE → wrong STRIPE_WEBHOOK_SECRET
-- If processed = FALSE → check error_message column
```

2. Check Stripe Dashboard webhook delivery:
- Go to Developers → Webhooks → [Your endpoint]
- Click on recent events to see response codes
- 200 = success, 401 = signature verification failed, 500 = worker error

3. Verify webhook endpoint configuration:
```bash
# Production: Check environment variable
docker exec civic-os-consolidated-worker printenv STRIPE_WEBHOOK_SECRET
# Should print: whsec_...

# Development: Verify Stripe CLI is running
ps aux | grep "stripe listen"
```

4. Test webhook processing manually:
```bash
# Trigger test webhook
stripe trigger payment_intent.succeeded

# Check worker logs immediately
docker logs -f civic-os-consolidated-worker | grep Webhook
```

**Fix**:
- No webhook records → Configure webhook URL in Stripe Dashboard (production) or start `stripe listen` (development)
- Signature verification fails → Copy correct signing secret from Stripe Dashboard webhook settings
- Worker error → Check `error_message` in `metadata.webhooks` table, worker logs for stack trace

---

**Issue 4: Orphaned PaymentIntent Warning in Logs**

**Symptom**: Worker logs show "⚠ Payment pi_xyz789 not found (likely orphaned from retry)"

**Root Cause**: User retried failed payment, creating new payment record with new Stripe PaymentIntent. Old PaymentIntent may still complete if user had payment form open.

**Is This Normal?** YES - This is expected behavior and safe to ignore.

**Why It Happens**:
1. User initiates payment → Creates payment record A with PaymentIntent A
2. Payment fails (card declined, network error, etc.)
3. User clicks "Retry Payment" → Creates NEW payment record B with NEW PaymentIntent B
4. Stripe webhook for OLD PaymentIntent A still arrives (user had form open, finally submitted)
5. Worker can't find payment record for PaymentIntent A (it was replaced by B)
6. Worker logs warning and returns 200 OK (tells Stripe "handled successfully, don't retry")

**Diagnostic Query**:
```sql
-- Find abandoned payment records (replaced by retries)
SELECT
  p1.id AS old_payment_id,
  p1.provider_payment_id AS old_payment_intent,
  p1.status AS old_status,
  p1.created_at AS old_created_at,
  p2.id AS new_payment_id,
  p2.provider_payment_id AS new_payment_intent,
  p2.status AS new_status,
  p2.created_at AS new_created_at
FROM payments.transactions p1
JOIN payments.transactions p2 ON p1.user_id = p2.user_id
WHERE p1.status IN ('failed', 'canceled')
  AND p2.status IN ('succeeded', 'pending')
  AND p2.created_at > p1.created_at
  AND p1.description = p2.description  -- Same entity
ORDER BY p1.created_at DESC;
```

**Fix**: No action required - this is intentional audit trail preservation.

---

**Issue 5: Payment Already Succeeded Error**

**Symptom**: User clicks "Pay Now" but gets error "Payment already succeeded for this request"

**Root Cause**: Idempotency check detected completed payment, preventing duplicate charge (CORRECT BEHAVIOR)

**Is This an Error?** NO - This is the helper function protecting against double-charging.

**Diagnostic Query**:
```sql
-- Verify payment succeeded
SELECT
  id,
  status,
  amount,
  description,
  provider_payment_id,
  created_at,
  updated_at
FROM payments.transactions
WHERE id = (
  SELECT payment_transaction_id
  FROM reservation_requests  -- Replace with your entity table
  WHERE id = YOUR_ENTITY_ID
);
```

**Fix**:
- If status = 'succeeded' → Payment completed successfully, no action needed
- If status = 'failed'/'canceled' → This shouldn't happen (indicates bug in `check_existing_payment` logic)

---

**General Debugging Tips**:

1. **Enable debug logging** in worker (if available):
```bash
# Set log level to debug
docker-compose exec civic-os-consolidated-worker sh -c 'export LOG_LEVEL=debug'
```

2. **Query payment timeline**:
```sql
-- See full lifecycle of a payment
SELECT
  'Payment Created' AS event,
  p.created_at AS timestamp,
  p.status
FROM payments.transactions p
WHERE p.id = 'YOUR_PAYMENT_UUID'

UNION ALL

SELECT
  'Job Enqueued' AS event,
  j.created_at AS timestamp,
  j.state AS status
FROM metadata.river_job j
WHERE j.kind = 'create_payment_intent'
  AND j.args->>'payment_id' = 'YOUR_PAYMENT_UUID'

UNION ALL

SELECT
  'Webhook Received' AS event,
  w.created_at AS timestamp,
  w.event_type AS status
FROM metadata.webhooks w
WHERE w.payload->>'data'->>'object'->>'id' = 'YOUR_STRIPE_PAYMENT_INTENT_ID'

ORDER BY timestamp;
```

3. **Check Stripe Dashboard** for payment details, error messages, and webhook delivery status

See `docs/development/PAYMENT_PROCESSING.md` for complete architecture, testing guide, and Phase 2 roadmap (polymorphic payments, multiple payments per entity).

#### Example: Complete Payment Setup

Full example for "Community Center" reservation system:

```sql
-- 1. Add payment column to reservation_requests (already done in 01_reservations_schema.sql)
ALTER TABLE public.reservation_requests
  ADD COLUMN payment_transaction_id UUID
    REFERENCES payments.transactions(id) ON DELETE SET NULL;

-- 2. Create cost calculation helper (domain logic)
CREATE FUNCTION public.calculate_reservation_cost(
  p_resource_id INT,
  p_time_slot time_slot
) RETURNS NUMERIC(10,2) AS $$
DECLARE
  v_hourly_rate MONEY;
  v_duration_hours NUMERIC;
BEGIN
  SELECT hourly_rate INTO v_hourly_rate
  FROM public.resources WHERE id = p_resource_id;

  IF v_hourly_rate IS NULL OR v_hourly_rate::numeric <= 0 THEN
    RETURN 0.00;  -- Free resource
  END IF;

  v_duration_hours := EXTRACT(EPOCH FROM (
    upper(p_time_slot::tstzrange) - lower(p_time_slot::tstzrange)
  )) / 3600.0;

  RETURN ROUND(v_hourly_rate::numeric * v_duration_hours, 2);
END;
$$ LANGUAGE plpgsql STABLE;

-- 3. Create payment initiation RPC (see Step 2 above for full implementation)
CREATE FUNCTION public.initiate_reservation_request_payment(p_entity_id BIGINT)
RETURNS UUID AS $$ ... $$ LANGUAGE plpgsql SECURITY DEFINER;

-- 4. Configure metadata
UPDATE metadata.entities
SET
  payment_initiation_rpc = 'initiate_reservation_request_payment',
  payment_capture_mode = 'immediate'
WHERE table_name = 'reservation_requests';

-- 5. Test payment flow
-- (a) Create test resource with hourly rate
INSERT INTO resources (display_name, hourly_rate) VALUES ('Test Room', 50.00);

-- (b) Create reservation request
INSERT INTO reservation_requests (resource_id, requested_by, time_slot, purpose)
VALUES (
  (SELECT id FROM resources WHERE display_name = 'Test Room'),
  current_user_id(),
  '[2025-03-15 14:00:00-05, 2025-03-15 16:00:00-05)'::time_slot,
  'Team Meeting'
);

-- (c) Initiate payment (simulates "Pay Now" button click)
SELECT public.initiate_reservation_request_payment(
  (SELECT id FROM reservation_requests ORDER BY created_at DESC LIMIT 1)
);

-- (d) Verify payment created
SELECT * FROM payments.transactions ORDER BY created_at DESC LIMIT 1;
```

**Production Deployment**:
1. Apply v0.13.0 migration: `sqitch deploy v0-13-0-add-payment-metadata`
2. Configure environment variables (`STRIPE_SECRET_KEY`, `STRIPE_PUBLISHABLE_KEY`, `STRIPE_WEBHOOK_SECRET`)
3. Deploy consolidated worker service AND the separate `payment-worker` service
4. Configure Stripe webhook endpoint: `https://your-domain.com/rpc/process_payment_webhook`
5. Test with Stripe test mode before going live
6. Monitor payment success rate and failed jobs

See `examples/community-center/init-scripts/10_payment_integration.sql` for working reference implementation.

#### Processing Fees

**Version**: v0.21.0+

Enable transparent, configurable processing fees that pass credit card costs to customers. Fees are calculated in the payment worker, stored in the database for auditing, and displayed as a breakdown in the checkout UI.

**Formula**: `total = base + (base × percent/100) + flat_cents/100`

**Example**: $100 base + 2.9% + $0.30 = $103.20 total

**Configuration** (Environment Variables):

| Variable | Default | Description |
|----------|---------|-------------|
| `PROCESSING_FEE_ENABLED` | `false` | Enable/disable fee pass-through |
| `PROCESSING_FEE_PERCENT` | `0` | Percentage fee (e.g., `2.9` for 2.9%) |
| `PROCESSING_FEE_FLAT_CENTS` | `0` | Flat fee in cents (e.g., `30` for $0.30) |
| `PROCESSING_FEE_REFUNDABLE` | `false` | Whether fee is refundable |

**Refund Behavior**:

- `PROCESSING_FEE_REFUNDABLE=false` (default): Max refund = base amount only. Processing fee is retained even on full refund.
- `PROCESSING_FEE_REFUNDABLE=true`: Max refund = total amount. Fee is included in refunds.

**Database Columns** (added by v0.21.0 migration):

| Column | Type | Description |
|--------|------|-------------|
| `processing_fee` | NUMERIC(10,2) | Calculated fee amount |
| `total_amount` | NUMERIC(10,2) | Generated: `amount + processing_fee` |
| `fee_percent` | NUMERIC(5,3) | Rate applied (for audit trail) |
| `fee_flat_cents` | INTEGER | Flat fee applied (for audit trail) |
| `fee_refundable` | BOOLEAN | Whether fee was refundable at payment time |
| `max_refundable` | NUMERIC(10,2) | Generated: max refundable amount |

**Frontend Display**:

When processing fees are enabled, the checkout modal automatically shows a fee breakdown:

```
Payment Summary
─────────────────────
Amount:           $100.00
Processing Fee:     $3.20
─────────────────────
Total:            $103.20
```

If fees are disabled or zero, only the total is displayed (no breakdown).

**Deployment**:

1. **Deploy v0.21.0 migration** - Adds fee columns with safe defaults (`processing_fee = 0`)
2. **Deploy payment worker** - With `PROCESSING_FEE_ENABLED=false` initially
3. **Deploy frontend** - Handles both old and new payment data gracefully
4. **Enable fees** - Set `PROCESSING_FEE_ENABLED=true` with desired rates

**Rollback**: Set `PROCESSING_FEE_ENABLED=false` - new payments have no fee, existing fee data preserved.

**Example Configuration** (Kubernetes ConfigMap):

```yaml
# k8s/configmap.yaml
data:
  PROCESSING_FEE_ENABLED: "true"
  PROCESSING_FEE_PERCENT: "2.9"
  PROCESSING_FEE_FLAT_CENTS: "30"
  PROCESSING_FEE_REFUNDABLE: "false"
```

**Important Notes**:

- Fee configuration is stored per-payment (`fee_percent`, `fee_flat_cents`, `fee_refundable`), so changing config doesn't affect past payments
- The `max_refundable` computed column ensures refund validation respects the fee policy at time of payment
- Stripe's minimum payment is $0.50 - verify your base amounts meet this after fees are added
- Fee calculation uses banker's rounding for consistent cent-level precision

#### Stripe Metadata

Since v0.90.1 the payment worker sends Stripe **metadata** with every PaymentIntent and Refund, so a Stripe admin or a bookkeeper reading a payout report can tell which Civic OS transaction, record and instance a payment belongs to without matching `pi_…` ids by hand. No SQL or migration is needed: the worker builds the keys from the transaction row and its own settings.

| Key | Value | On |
|-----|-------|----|
| `civic_os_transaction_id` | `payments.transactions.id` | PaymentIntent, Refund |
| `civic_os_entity_type` | `entity_type` (table name), omitted when NULL | PaymentIntent, Refund |
| `civic_os_entity_id` | `entity_id`, omitted when NULL | PaymentIntent, Refund |
| `civic_os_instance` | `PAYMENT_INSTANCE_KEY`, omitted when unset | PaymentIntent, Refund |
| `civic_os_record_url` | The paid record's Detail page, `<SITE_URL>/view/<entity_type>/<entity_id>`; omitted when `SITE_URL` is unset or the entity is NULL | PaymentIntent, Refund |
| `civic_os_base_cents` | `amount` in cents | PaymentIntent |
| `civic_os_fee_cents` | Processing fee in cents, `"0"` when fees are disabled | PaymentIntent |
| `civic_os_refund_id` | `payments.refunds.id` | Refund (beside the existing `reason` key) |

`entity_type` and `entity_id` are filled by `payments.create_and_link_payment()`. A payment row inserted without the helper has no entity keys in Stripe.

**Configuration** (payment worker environment):

| Variable | Default | Description |
|----------|---------|-------------|
| `PAYMENT_INSTANCE_KEY` | *(unset)* | Short, stable name for this instance, sent as `civic_os_instance` (for example `mottpark`). Set it whenever several instances or systems share one Stripe account. Don't rename it later: Stripe history would split under two names. The worker logs a warning at startup when the Stripe key is live (`sk_live_`, `rk_live_`) and this is unset, and refuses to start when it is over 500 characters. |
| `SITE_URL` | *(unset)* | Public URL of the frontend (for example `https://permits.example.gov`), the same value the consolidated worker uses for notification links. The base of `civic_os_record_url`; with it unset the key is left out. A trailing slash is dropped and a path is kept. The worker refuses to start when the value is not an absolute `http` or `https` URL or carries a query or fragment. |

**Using the keys in Stripe**:

- **Payout and balance reports**: add `payment_metadata[civic_os_transaction_id]` (and any other key) as a column when downloading. Report columns read the PaymentIntent's metadata, which also covers refunds' original payments.
- **Dashboard and Search API**: filter with `metadata['civic_os_entity_type']:'reservation_requests'` or by transaction id.
- **Charges**: Stripe copies PaymentIntent metadata to the Charge once, when the Charge is created.
- **Record links**: the Stripe Dashboard shows `civic_os_record_url` as a clickable link. The page asks for sign-in and shows the record only to users whose permissions allow it.

**Notes**:

- Keys use the `civic_os_` prefix; don't add your own keys with that prefix in Stripe.
- Metadata holds identifiers only: no payer details, and no program or funding-source classification (the accounting export is the source for those).
- Anyone with access to the Stripe Dashboard sees the metadata; the browser-side Stripe Elements flow does not.
- Payments created before v0.90.1 have no Civic OS keys in Stripe.
- **Upgrading**: Stripe accepts a retried request under the same idempotency key only with the same parameters, and the worker retries create-intent and refund jobs under a fixed key. A job that reached Stripe on the old worker but failed to update the database, and is retried by the new worker within 24 hours, fails with `idempotency_error`. Upgrade with no `create_payment_intent` or `process_refund` job in `retryable` state; the same applies when you change `PAYMENT_INSTANCE_KEY`, `SITE_URL` or the fee settings. A job stuck this way has a Stripe object already: match it in the Dashboard and set the row's status by hand.
- The refund reason is cut to Stripe's 500-character limit in `metadata[reason]`; the full reason stays in `payments.refunds`.
- `PAYMENT_INSTANCE_KEY` is trimmed of surrounding spaces at startup.
- `civic_os_record_url` is written once, when the PaymentIntent or Refund is created. A later domain change leaves old Stripe objects pointing at the old host, and a deleted record's link leads to a not-found page. The link points at the record named by `entity_type`, which for a payment made through a view or a child table may not be the record finance staff want.

See `docs/notes/STRIPE_METADATA_DESIGN.md` for the design and the later phases (integrator-supplied keys, stored provider data).

#### Payment Events

Since v0.93.0 an entity can name a **payment event handler**: a function core calls when one of the entity's payments or refunds succeeds or fails. Use it to mark the record paid, release a hold, record a refund or add a note. Before v0.93.0 each instance wrote its own trigger on `payments.transactions` or `payments.refunds`; replace such a trigger with a handler.

**Writing a handler.** A function `public.<name>(p_event jsonb)` (the return value is ignored). Core calls it once per event for payments whose `payments.transactions.entity_type` is the entity's table:

| `event` | When |
|---|---|
| `payment_succeeded` | the payment's status becomes `succeeded` |
| `payment_failed` | the payment's status becomes `failed` |
| `payment_canceled` | the payment's status becomes `canceled` |
| `refund_succeeded` | a refund is recorded as, or becomes, `succeeded` |
| `refund_failed` | a refund is recorded as, or becomes, `failed` |

The event (version 1):

| Key | Value |
|---|---|
| `version` | `1`; new keys may be added within a version |
| `event` | one of the names above |
| `entity_type`, `entity_id` | the paid record (`entity_id` is text) |
| `transaction_id` | `payments.transactions.id` |
| `refund_id` | `payments.refunds.id`, NULL for payment events |
| `amount`, `currency` | the payment's base amount (numeric dollars) and currency |
| `refund_amount` | this refund's amount, NULL for payment events |
| `total_refunded` | sum of the payment's succeeded refunds, this one included |
| `max_refundable` | the most the payment can refund |
| `fully_refunded` | `total_refunded >= amount` |
| `error_message` | for refund events the refund's error, else the payment's. From Stripe, the worker stores Stripe's sentence and code, `<message> (Stripe code: <code>)`, never the raw response. The payer may read what a handler writes to their record: strip the code or leave the text out |
| `occurred_at` | when the event was built |

```sql
CREATE OR REPLACE FUNCTION public.handle_order_payment_event(p_event JSONB)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_catalog
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM public.orders
   WHERE id = (p_event->>'entity_id')::BIGINT
   FOR UPDATE;
  -- A payer who retried links a new payment: ignore events for the old one
  IF NOT FOUND OR v_order.payment_transaction_id IS DISTINCT FROM (p_event->>'transaction_id')::UUID THEN
    RETURN;
  END IF;

  CASE p_event->>'event'
    WHEN 'payment_succeeded' THEN
      UPDATE public.orders SET paid_at = COALESCE(paid_at, now()) WHERE id = v_order.id;
    WHEN 'payment_failed', 'payment_canceled' THEN
      UPDATE public.orders SET payment_transaction_id = NULL WHERE id = v_order.id AND paid_at IS NULL;
    WHEN 'refund_succeeded' THEN
      IF (p_event->>'fully_refunded')::BOOLEAN THEN
        UPDATE public.orders SET refunded_at = COALESCE(refunded_at, now()) WHERE id = v_order.id;
      END IF;
    ELSE
      NULL;  -- refund_failed: the badge and an email already tell staff
  END CASE;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.handle_order_payment_event(JSONB) FROM PUBLIC;

-- An upsert: an UPDATE would do nothing, silently, if orders had no metadata row.
INSERT INTO metadata.entities (table_name, payment_event_rpc)
VALUES ('orders', 'handle_order_payment_event')
ON CONFLICT (table_name) DO UPDATE SET payment_event_rpc = EXCLUDED.payment_event_rpc;
```

**Rules**:

- **Register from an install script.** Only the deployment role (a session with no JWT that is a superuser or has CREATEROLE) may set `payment_event_rpc`; an API admin gets `42501`, because the handler runs with the payment worker's rights. A name that is not a function `public.<name>(jsonb)` raises `22023`.
- **Make handlers idempotent.** Check the record's current state before changing it, and that the event's `transaction_id` is still the record's payment.
- **No hand-written trigger beside a handler.** Drop any trigger of your own on `payments.transactions` or `payments.refunds` that does the same work, or the record is written twice.
- **A handler error never blocks the payment.** Core runs the handler in a subtransaction: on an error its changes roll back, the payment or refund status still commits, the error is recorded and logged as a `WARNING`, and the worker does not retry. A later event of the same kind that the handler handles resolves it: a payment event resolves the payment's errors, a refund event only that refund's.
- **No `SECURITY DEFINER` needed.** Core's dispatch is a definer function owned by the migration role, so the handler already runs with its rights, whoever changed the payment. Set `search_path` and revoke `EXECUTE` from `PUBLIC`: nothing but core calls it.

**Handler errors.** Admins read them in `payment_event_failures` (event, transaction, refund, entity, handler, SQLSTATE message and detail, `resolved_at`, and how each was resolved: `resolution` is `superseded` with `resolved_by_event`, or `dismissed` with `resolved_by` and `resolved_by_name`). `/admin/payments` shows the latest unresolved one in the payment's Entity column ("Record not updated: ..."), and a **Handler errors** link there lists every error the payment had, resolved ones included. Fix the handler, then repair the record by hand (events are not replayed) and dismiss the error, from that dialog or with `SELECT dismiss_payment_event_failure(<id>);` (admins only).

**Failed refunds.** Three columns on `payment_transactions` describe the payment's newest refund (a later successful refund clears them):

| Column | Who sees a value |
|---|---|
| `last_refund_failed` | anyone who sees the payment |
| `last_refund_error` | callers with `payment_refunds:read` |
| `entity_event_error` | callers with `payment_transactions:read` |

The payment badge shows a "Refund failed" marker; on Detail and Edit pages its help toggletip also gives the refund breakdown and, for staff, the error. `/admin/payments` filters on "Refund Failed". MCP appends "refund failed" to the payment value. Core emails the user who started the refund (`payments.refunds.initiated_by`) with template `payment_refund_failed`; edit that template to change the wording. Templates are not translated yet, so it is sent in English.

See `docs/notes/PAYMENT_EVENTS_DESIGN.md` for the design and `examples/mottpark/init-scripts/34_mpra_payment_event_handler.sql` for a complete handler (status, method, auto-secure, refunds and staff notes).

### Scheduled Jobs System

**Version**: v0.22.0+

Execute SQL functions on a cron-based schedule using a metadata-driven job system. Perfect for daily cleanup tasks, periodic notifications, scheduled reports, or any recurring database operations.

**Features**:
- Metadata-driven job configuration (no code changes needed)
- Cron expression scheduling (5-field format)
- Per-job timezone support for DST handling
- Automatic catch-up for missed jobs (worker downtime)
- Run history with timing and results
- RPC pattern for structured results

**Requirements**:
- Civic OS v0.22.0+ (scheduled jobs schema)
- Consolidated worker service (includes scheduler)
- PostgreSQL database with River queue (`metadata.river_job`)

#### How It Works

The scheduled jobs system uses a **Scheduler + Executor pattern**:

1. **Scheduler** runs every minute via Go ticker (in consolidated-worker only)
   - Reads all enabled jobs from `metadata.scheduled_jobs`
   - Parses cron expressions with timezone awareness
   - Finds any due or overdue jobs (not just jobs due that minute)
   - Queues execution jobs for each due job in River queue

2. **Executor Worker** (River job) receives queued jobs
   - Executes the configured SQL function dynamically
   - Records execution in `metadata.scheduled_job_runs`
   - Updates `last_run_at` on the job configuration
   - Logs success/failure with timing

**Catch-up Behavior**: If the worker was down at 8 AM when a job was scheduled, it will run that job when it comes back up. River's unique jobs (by job and scheduled time, in every job state) ensure the same scheduled time is never executed twice.

> **Scaling Note**: The scheduled jobs scheduler runs in a single consolidated-worker instance. If you scale to multiple instances, the scheduler runs on each, but job deduplication prevents duplicate execution. For large-scale deployments, see `docs/notes/SCHEDULED_JOBS_DESIGN.md` for guidance on River leader election configuration.

#### Quick Setup

**Step 1: Create your scheduled function**

All scheduled functions **must** return JSONB with `success` (boolean) and `message` (string):

```sql
CREATE OR REPLACE FUNCTION run_daily_cleanup()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public
AS $$
DECLARE
    v_deleted INT;
BEGIN
    -- Your cleanup logic
    DELETE FROM some_temp_table
    WHERE created_at < NOW() - INTERVAL '30 days';

    GET DIAGNOSTICS v_deleted = ROW_COUNT;

    RETURN jsonb_build_object(
        'success', true,
        'message', format('Deleted %s old records', v_deleted),
        'details', jsonb_build_object('deleted_count', v_deleted)
    );
EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object(
        'success', false,
        'message', SQLERRM,
        'details', jsonb_build_object('sqlstate', SQLSTATE)
    );
END;
$$;
```

**Function Contract:**

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `success` | boolean | Yes | Whether the job completed successfully |
| `message` | string | Yes | Human-readable result description |
| `details` | object | No | Additional structured data for debugging |

**How Results Are Stored in `scheduled_job_runs`:**

| Scenario | `success` | `message` | `details` |
|----------|-----------|-----------|-----------|
| Function returns normally | From function | From function | Entire function response |
| Function throws exception | `false` | PostgreSQL error text | `NULL` |

> **Best Practice**: Always wrap your function in an exception handler. This gives you control over error messages and allows you to populate `details` with debugging info. Without a handler, unhandled exceptions result in `details = NULL`.

**Step 2: Register the job**

```sql
INSERT INTO metadata.scheduled_jobs (name, function_name, schedule, timezone, description)
VALUES (
    'daily_cleanup',
    'run_daily_cleanup',
    '0 3 * * *',           -- 3 AM daily
    'America/New_York',    -- Eastern time
    'Clean up temporary records older than 30 days'
);
```

**Step 3: Monitor execution**

```sql
-- Quick status overview
SELECT name, enabled, last_run_at, last_run_success, total_runs, success_rate_percent
FROM scheduled_job_status;

-- Recent run history
SELECT started_at, completed_at, success, message, triggered_by
FROM metadata.scheduled_job_runs
WHERE job_id = (SELECT id FROM metadata.scheduled_jobs WHERE name = 'daily_cleanup')
ORDER BY started_at DESC
LIMIT 10;
```

#### Cron Expression Reference

Standard 5-field cron format: `minute hour day-of-month month day-of-week`

| Expression | Description |
|------------|-------------|
| `0 8 * * *` | Daily at 8:00 AM |
| `*/15 * * * *` | Every 15 minutes |
| `0 0 * * 0` | Weekly on Sunday at midnight |
| `0 9 1 * *` | Monthly on the 1st at 9:00 AM |
| `0 8 * * 1-5` | Weekdays at 8:00 AM |

#### Function Contract

Scheduled functions **MUST** follow this pattern:

```sql
CREATE OR REPLACE FUNCTION my_scheduled_job()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = metadata, public
AS $$
BEGIN
    -- Do work...
    RETURN jsonb_build_object(
        'success', true,
        'message', 'Processed N records',
        'details', jsonb_build_object('key', 'value')  -- optional
    );
EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object(
        'success', false,
        'message', SQLERRM
    );
END;
$$;
```

**Key points**:
- Function must return JSONB with at least `success` (boolean) and `message` (string)
- Use `SECURITY DEFINER` to run with elevated privileges if needed
- Use `SET search_path` to control schema resolution
- Always wrap in exception handler to gracefully report errors
- Return `success: false` with error details instead of raising exceptions

#### Manual Trigger

Admins can manually trigger any job via RPC:

```sql
SELECT trigger_scheduled_job('daily_cleanup');
-- Returns: {"success": true, "run_id": 42, "job_name": "daily_cleanup", ...}
```

This is useful for testing or running jobs outside their normal schedule.

#### Best Practices

**Idempotency**: Design functions to be idempotent since the system provides at-least-once delivery:

```sql
-- Good: Uses INSERT ... ON CONFLICT
INSERT INTO processed_items (item_id, processed_at)
SELECT id, NOW() FROM items WHERE status = 'pending'
ON CONFLICT (item_id) DO NOTHING;

-- Good: Uses row-level locking to prevent double-processing
UPDATE items SET status = 'processing'
WHERE id IN (
    SELECT id FROM items WHERE status = 'pending'
    FOR UPDATE SKIP LOCKED
    LIMIT 100
);
```

**Execution Time**: Keep scheduled functions fast (< 30 seconds). For longer operations:
- Break into smaller batches
- Use River jobs for parallelization
- Run more frequently with smaller workloads

**Error Handling**: Always catch exceptions and return structured errors:

```sql
EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object(
        'success', false,
        'message', SQLERRM,
        'details', jsonb_build_object(
            'sqlstate', SQLSTATE,
            'context', pg_exception_context()
        )
    );
```

#### Database Schema

**`metadata.scheduled_jobs`** - Job configuration:

| Column | Type | Description |
|--------|------|-------------|
| `id` | SERIAL | Primary key |
| `name` | VARCHAR(100) | Unique job identifier |
| `description` | TEXT | Human-readable description |
| `function_name` | VARCHAR(200) | SQL function to call |
| `schedule` | VARCHAR(100) | Cron expression |
| `timezone` | VARCHAR(100) | Timezone for schedule interpretation (default: UTC) |
| `enabled` | BOOLEAN | Whether job is active (default: true) |
| `last_run_at` | TIMESTAMPTZ | Last execution timestamp |

**`metadata.scheduled_job_runs`** - Execution history:

| Column | Type | Description |
|--------|------|-------------|
| `id` | BIGSERIAL | Primary key |
| `job_id` | INT | Foreign key to scheduled_jobs |
| `started_at` | TIMESTAMPTZ | When execution started |
| `completed_at` | TIMESTAMPTZ | When execution finished |
| `duration_ms` | INT | Execution time in milliseconds |
| `success` | BOOLEAN | Whether function returned success |
| `message` | TEXT | Result message from function |
| `details` | JSONB | Full result from function |
| `scheduled_for` | TIMESTAMPTZ | When this run was supposed to happen |
| `triggered_by` | VARCHAR(50) | `scheduler`, `manual`, or `catchup` |

#### Observability

```sql
-- View pending/running scheduled job executions
SELECT id, kind, args, state, attempt, created_at
FROM metadata.river_job
WHERE kind = 'scheduled_job_execute'
ORDER BY created_at DESC;

-- Average execution time by job (last 7 days)
SELECT
    sj.name,
    COUNT(*) as total_runs,
    AVG(duration_ms) as avg_duration_ms,
    MAX(duration_ms) as max_duration_ms,
    SUM(CASE WHEN success THEN 1 ELSE 0 END)::float / COUNT(*) * 100 as success_rate
FROM metadata.scheduled_job_runs r
JOIN metadata.scheduled_jobs sj ON r.job_id = sj.id
WHERE r.started_at > NOW() - INTERVAL '7 days'
GROUP BY sj.name;
```

See `docs/notes/SCHEDULED_JOBS_DESIGN.md` for complete architecture documentation.

---

### System Introspection (v0.23.0+)

System Introspection provides auto-generated documentation and dependency visualization for RPC functions, database triggers, and notification workflows. This enables end-users to understand what functions do without exposing source code.

**Key Features**:
- **RPC Registry**: Document public functions with descriptions, parameters, and return types
- **Trigger Documentation**: Explain what happens automatically when data changes
- **Entity Effects**: Track which entities each function/trigger modifies (auto-detected via static analysis)
- **Notification Mapping**: Document when and to whom notifications are sent
- **Dependency Graph**: Visualize FK relationships and behavioral dependencies
- **Permission-Filtered**: Users only see documentation for entities they can access

**Public Views** (permission-filtered, accessible via PostgREST):

| View | Description | Access |
|------|-------------|--------|
| `schema_functions` | RPC function documentation with entity effects | All users (filtered) |
| `schema_triggers` | Trigger documentation with affected entities | All users (filtered) |
| `schema_entity_dependencies` | FK + behavioral relationships between entities | All users (filtered) |
| `schema_notifications` | Notification trigger documentation | All users (filtered) |
| `schema_cache_versions` | Cache versioning for frontend invalidation | All users |
| `schema_permissions_matrix` | RBAC overview (all entities × all roles) | Admin only |
| `schema_scheduled_functions` | Scheduled job execution status | Admin only |

**Quick Start - Register an RPC Function**:

```sql
-- Auto-register with static analysis for entity effects
SELECT metadata.auto_register_function(
    'approve_request',           -- function_name
    'Approve Request',           -- display_name
    'Approves a pending request and notifies the user.', -- description
    'workflow'                   -- category: workflow|crud|utility|payment|notification
);

-- Add parameter documentation
UPDATE metadata.rpc_functions
SET parameters = '[
    {"name": "p_request_id", "type": "BIGINT", "description": "Request to approve"}
]'::jsonb,
    returns_type = 'JSONB',
    returns_description = 'Object with success status and message',
    minimum_role = 'manager'
WHERE function_name = 'approve_request';
```

**Register a Database Trigger**:

```sql
INSERT INTO metadata.database_triggers
    (trigger_name, table_name, schema_name, timing, events, function_name,
     display_name, description, purpose)
VALUES
    ('validate_booking', 'reservations', 'public', 'BEFORE', ARRAY['INSERT', 'UPDATE'],
     'validate_booking_fn', 'Validate Booking',
     'Ensures booking time slots don''t overlap and are within business hours.',
     'validation');
```

**Register Trigger Entity Effects** (for cross-table effects):

```sql
INSERT INTO metadata.trigger_entity_effects
    (trigger_name, trigger_table, trigger_schema, affected_table, effect_type, description)
VALUES
    ('create_audit_note', 'orders', 'public', 'audit_log', 'create',
     'Creates audit log entry when order status changes');
```

**Register Notification Triggers**:

```sql
INSERT INTO metadata.notification_triggers
    (trigger_type, source_function, source_table, template_id,
     trigger_condition, recipient_description, description)
SELECT
    'rpc',                              -- trigger_type: rpc|trigger|manual
    'approve_request',                  -- source RPC function
    'requests',                         -- source table
    t.id,                               -- template ID (from notification_templates)
    'When a request is approved',       -- human-readable condition
    'The user who submitted the request',
    'Sends approval confirmation email with next steps.'
FROM metadata.notification_templates t
WHERE t.name = 'request_approved';
```

**Bulk Register All Public Functions**:

```sql
-- Auto-discovers all public schema functions and analyzes their entity effects
SELECT * FROM metadata.auto_register_all_rpcs();
```

**Static Analysis**: The `auto_register_function()` helper automatically parses function source code to detect entity effects (INSERT, UPDATE, DELETE, SELECT patterns). Manually add effects for complex cases:

```sql
INSERT INTO metadata.rpc_entity_effects
    (function_name, entity_table, effect_type, description, is_auto_detected)
VALUES
    ('process_order', 'inventory', 'update',
     'Decrements inventory counts for ordered items', false);
```

**Cache Invalidation**: The `introspection` cache version updates automatically when introspection tables change. Frontend can poll `schema_cache_versions` to detect when to refresh documentation.

**API Response Reference** (for script writers and automation):

`GET /schema_functions` - Returns array of function documentation:
```json
[{
  "function_name": "approve_request",
  "schema_name": "public",
  "display_name": "Approve Request",
  "description": "Approves a pending request and notifies the user.",
  "category": "workflow",
  "parameters": [
    {"name": "p_request_id", "type": "BIGINT", "description": "Request to approve"}
  ],
  "returns_type": "JSONB",
  "returns_description": "Object with success status and message",
  "is_idempotent": false,
  "minimum_role": "manager",
  "entity_effects": [
    {"table": "requests", "effect": "update", "auto_detected": true, "description": null},
    {"table": "notifications", "effect": "create", "auto_detected": false, "description": "Sends approval email"}
  ],
  "hidden_effects_count": 0,
  "has_active_schedule": false,
  "can_execute": true
}]
```

`GET /schema_triggers` - Returns array of trigger documentation:
```json
[{
  "trigger_name": "validate_booking",
  "table_name": "reservations",
  "schema_name": "public",
  "timing": "BEFORE",
  "events": ["INSERT", "UPDATE"],
  "function_name": "validate_booking_fn",
  "display_name": "Validate Booking",
  "description": "Ensures booking time slots don't overlap.",
  "purpose": "validation",
  "is_enabled": true,
  "entity_effects": [
    {"table": "audit_log", "effect": "create", "description": "Logs validation failures"}
  ],
  "hidden_effects_count": 0
}]
```

`GET /schema_entity_dependencies` - Returns dependency graph edges:
```json
[{
  "source_entity": "orders",
  "target_entity": "products",
  "relationship_type": "foreign_key",
  "via_column": "product_id",
  "via_object": null,
  "category": "structural"
},
{
  "source_entity": "orders",
  "target_entity": "inventory",
  "relationship_type": "rpc_modifies",
  "via_column": null,
  "via_object": "process_order",
  "category": "behavioral"
}]
```

`GET /schema_notifications` - Returns notification trigger documentation:
```json
[{
  "trigger_name": "notify_on_approve",
  "trigger_type": "rpc",
  "source_function": "approve_request",
  "source_table": "requests",
  "template_name": "request_approved",
  "template_entity_type": "requests",
  "trigger_condition": "When a request is approved",
  "recipient_description": "The user who submitted the request",
  "description": "Sends approval confirmation email."
}]
```

`GET /schema_permissions_matrix` (admin only) - Returns RBAC grid:
```json
[{
  "table_name": "orders",
  "entity_name": "Orders",
  "role_id": 2,
  "role_name": "user",
  "can_create": true,
  "can_read": true,
  "can_update": false,
  "can_delete": false
}]
```

`GET /schema_scheduled_functions` (admin only) - Returns scheduled job info:
```json
[{
  "function_name": "run_daily_tasks",
  "display_name": "Daily Tasks",
  "description": "Runs cleanup and reminder jobs.",
  "category": "utility",
  "job_name": "daily_tasks",
  "cron_schedule": "0 8 * * *",
  "timezone": "America/Detroit",
  "schedule_enabled": true,
  "last_run_at": "2025-01-15T08:00:00Z",
  "last_run_success": true,
  "success_rate_percent": 98.5
}]
```

See `docs/notes/SYSTEM_INTROSPECTION_DESIGN.md` for complete architecture and `examples/mottpark/init-scripts/13_mpra_introspection.sql` for a complete working example.

### iCal Calendar Feeds (v0.27.0+)

Provide subscribable calendar feeds for any entity with time-based data. Users can subscribe in Google Calendar, Apple Calendar, Outlook, or any iCal-compatible application.

**Features**:
- RFC 5545 compliant VEVENT generation
- Core helper functions for building custom feeds
- UTC timestamp conversion for universal compatibility
- Special character escaping per iCal spec
- RLS-enforced data access (SECURITY INVOKER)
- `LAST-MODIFIED` / `SEQUENCE` change-detection properties (v0.66.0+)
- HTTP `Last-Modified` response header for cache validation (v0.66.0+)
- Byte-stable output: `DTSTAMP` derives from `last_modified`, so the feed only changes when data changes (v0.71.0+)
- HTTP `ETag` + `Cache-Control`, and `304 Not Modified` for `If-None-Match` / `If-Modified-Since` (v0.71.0+)
- RFC 5545 line folding at 75 octets, UTF-8 safe (v0.71.0+)
- `REFRESH-INTERVAL` / `X-PUBLISHED-TTL` polling hint for clients that honor it (v0.71.0+)

**Requirements**:
- Civic OS v0.27.0+ (iCal helper migrations)
- Entity with `time_slot` or `timestamptz` columns for event times
- PostgREST 12+ (uses domain-based media type handlers)

**How it Works**: The `wrap_ical_feed()` function returns the `"*/*"` domain type (any media type handler), which responds to ALL Accept headers including requests with no Accept header. This ensures universal compatibility with all calendar applications (iOS, macOS, Google Calendar, Outlook). Content-Type is set to `text/calendar; charset=utf-8` via the PostgREST `response.headers` GUC.

#### Core Helper Functions

Civic OS provides these helper functions in the `metadata` schema:

| Function | Purpose |
|----------|---------|
| `escape_ical_text(text)` | Escape special characters (commas, semicolons, backslashes, newlines) |
| `fold_ical_line(text)` (v0.71.0+) | Fold one content line at 75 octets per RFC 5545 §3.1. Used internally; exposed for custom properties. |
| `ical_property(name, value)` (v0.71.0+) | Emit a folded `NAME:value` line with CRLF; returns `''` for NULL/empty values. Use it to add custom properties (e.g. `URL`, `CATEGORIES`) to a VEVENT. |
| `format_ical_event(uid, summary, dtstart, dtend, description, location, last_modified, sequence)` | Generate a single VEVENT block. `last_modified` (TIMESTAMPTZ, optional) emits `LAST-MODIFIED` **and** drives `DTSTAMP` (v0.71.0+); `sequence` (INTEGER, default 0) emits `SEQUENCE`. |
| `wrap_ical_feed(events, calendar_name, feed_updated_at, refresh_interval)` | Wrap VEVENT blocks in a VCALENDAR container. `feed_updated_at` (TIMESTAMPTZ, optional) drives the HTTP `Last-Modified` and `ETag` headers and 304 handling. `refresh_interval` (INTERVAL, default `'1 hour'`, v0.71.0+) emits `REFRESH-INTERVAL` / `X-PUBLISHED-TTL`; pass `NULL` to omit. |

#### Creating a Calendar Feed RPC

Create a PostgreSQL function that queries your entity and builds the iCal feed:

```sql
CREATE OR REPLACE FUNCTION public.my_events_ical_feed(
  p_start_date DATE DEFAULT (CURRENT_DATE - interval '30 days')::date,
  p_end_date DATE DEFAULT (CURRENT_DATE + interval '1 year')::date
) RETURNS "*/*"  -- Any media type handler for universal calendar client compatibility
LANGUAGE plpgsql
SECURITY INVOKER  -- Respects RLS policies
AS $$
DECLARE
  v_events TEXT := '';
  v_event RECORD;
  v_max_updated_at TIMESTAMPTZ := NULL;
BEGIN
  FOR v_event IN
    SELECT
      id,
      title,
      lower(time_slot) as start_time,  -- Extract start from tstzrange
      upper(time_slot) as end_time,    -- Extract end from tstzrange
      description,
      location,
      updated_at                       -- For LAST-MODIFIED (v0.66.0+)
    FROM my_events
    WHERE time_slot && tstzrange(p_start_date::timestamptz, p_end_date::timestamptz)
    ORDER BY lower(time_slot)
  LOOP
    -- Track most recent modification for HTTP Last-Modified header
    IF v_max_updated_at IS NULL OR v_event.updated_at > v_max_updated_at THEN
      v_max_updated_at := v_event.updated_at;
    END IF;

    v_events := v_events || metadata.format_ical_event(
      p_uid := 'my-event-' || v_event.id || '@my-domain.org',
      p_summary := v_event.title,
      p_dtstart := v_event.start_time,
      p_dtend := v_event.end_time,
      p_description := v_event.description,
      p_location := v_event.location,
      p_last_modified := v_event.updated_at  -- Change-detection signal (v0.66.0+)
    ) || chr(13) || chr(10);
  END LOOP;

  -- feed_updated_at sets HTTP Last-Modified header for cache validation
  RETURN metadata.wrap_ical_feed(v_events, 'My Calendar', v_max_updated_at);
END;
$$;

-- Grant access (web_anon for public feeds, authenticated for private)
GRANT EXECUTE ON FUNCTION public.my_events_ical_feed(DATE, DATE) TO web_anon;
GRANT EXECUTE ON FUNCTION public.my_events_ical_feed(DATE, DATE) TO authenticated;
```

#### Subscription URL Patterns

Users subscribe via the PostgREST RPC endpoint:

| URL Pattern | Purpose |
|-------------|---------|
| `/rpc/my_events_ical_feed` | All events (default date range) |
| `/rpc/my_events_ical_feed?p_start_date=2025-01-01&p_end_date=2025-12-31` | Specific date range |
| `/rpc/my_events_ical_feed?p_resource_id=5` | Filtered by resource (if implemented) |

**Example subscription URLs**:
- Google Calendar: Add calendar → From URL → paste your API endpoint
- Apple Calendar: File → New Calendar Subscription → paste URL
- Outlook: Add calendar → Subscribe from web → paste URL

#### Best Practices

1. **UID Format**: Use globally unique identifiers like `entity-type-id@your-domain.org`
2. **Date Range**: Default to 30 days past through 1 year future for reasonable data volume
3. **Security**: Use `SECURITY INVOKER` to respect RLS policies; grant to `web_anon` only for public data
4. **Caching & Change Detection** (v0.66.0+, hardened v0.71.0+): Always pass `p_last_modified` (your `updated_at` column) to `format_ical_event()` and `p_feed_updated_at` (max `updated_at`) to `wrap_ical_feed()`. With both supplied the feed is byte-identical between real changes, carries `ETag` + `Last-Modified` headers, and answers conditional requests with `304 Not Modified`. **This relies on the project convention that every row change bumps `updated_at` via trigger** — if a column affecting the feed can change without touching `updated_at`, clients may be served a stale 304.
5. **Set expectations on refresh cadence**: Apple Calendar, Outlook and Thunderbird honor `REFRESH-INTERVAL` (default 1 hour). **Google Calendar ignores it** and polls on its own schedule — observed in production at roughly every 4–6 hours per feed, and Google's fetch is shared across every subscriber of the same URL. There is no way to force a Google refresh; unsubscribing and re-adding the URL (optionally with a cache-busting query string such as `?v=2`) is the only reset. Tell subscribers that same-day changes may take several hours to appear in Google Calendar.
6. **`SEQUENCE` on reschedule**: When an instance allows an event's time to change, pass a monotonically increasing `p_sequence` (e.g. a counter column, or `extract(epoch FROM updated_at)::int`) so clients treat the change as an update to the same event rather than ignoring it.
7. **Optional Filters**: Add parameters like `p_resource_id` or `p_category` for filtered feeds

#### Diagnosing "my event isn't showing in Google Calendar"

1. `curl -sI <feed-url>` — confirm `200`, `Content-Type: text/calendar`, `ETag`, `Last-Modified`.
2. `curl -s <feed-url> | grep -A8 'UID:<expected-uid>'` — confirm the VEVENT is in the body.
3. Check PostgREST access logs for `Google-Calendar-Importer` requests — they show exactly when Google last fetched and the byte count it received.
4. If the event is in the body and Google has fetched since it appeared, the problem is on Google's side (rendering lag or a stuck import); resubscribe with a new query string.

See `docs/notes/ICAL_FEED_DESIGN.md` for the design rationale behind the caching behavior.

#### Complete Example

See `examples/community-center/init-scripts/18_ical_feed_example.sql` for a complete implementation with:
- Public events feed for community center reservations
- `LAST-MODIFIED` and `SEQUENCE` change-detection fields (v0.66.0+)
- HTTP `Last-Modified` / `ETag` headers and 304 handling (v0.66.0+ / v0.71.0+)
- Resource filtering parameter
- Date range parameters
- Usage examples with curl and calendar apps

---

### Virtual Entities (v0.28.0+)

Virtual Entities enable PostgreSQL VIEWs with INSTEAD OF triggers to behave like regular entities in Civic OS. This allows simplified form interfaces, auto-approval workflows, computed defaults, and other patterns where you want the UI to interact with a subset or transformation of an underlying table.

**Use Cases**:
- **Simplified forms**: Expose only the fields managers need, auto-fill the rest
- **Auto-approval workflows**: Create records that automatically transition through status workflows
- **Computed defaults**: Fill in values based on the current user, date, or other context
- **Audit-preserving shortcuts**: Insert with different logic while reusing existing triggers

**Requirements**:

1. **PostgreSQL VIEW** in the `public` schema
2. **INSTEAD OF triggers** for INSERT, UPDATE, and DELETE operations
3. **Explicit `metadata.entities` entry** (VIEWs are NOT auto-discovered to prevent random views from appearing)
4. **RBAC permissions** via `metadata.permissions` (same as tables)

**Quick Setup**:

```sql
-- 1. Create the VIEW (selecting from base table)
--    Keep WITH (security_invoker = true): without it the view runs as its superuser owner and
--    ignores RLS on the base table. CREATE OR REPLACE VIEW resets this option, so repeat it
--    every time you re-create the view.
CREATE OR REPLACE VIEW public.simplified_form
WITH (security_invoker = true) AS
SELECT
  r.id,
  r.field_a,
  r.field_b,
  r.status_id,
  r.created_at
FROM base_table r;

-- 2. Create INSTEAD OF INSERT trigger
CREATE OR REPLACE FUNCTION simplified_form_insert()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_new_id BIGINT;
BEGIN
  -- Insert with auto-filled defaults
  INSERT INTO base_table (field_a, field_b, hidden_field, status_id)
  VALUES (NEW.field_a, NEW.field_b, 'default_value', get_initial_status('my_entity'))
  RETURNING id INTO v_new_id;

  -- Optional: Auto-transition status or trigger workflows
  UPDATE base_table SET status_id = get_status_id('my_entity', 'approved')
  WHERE id = v_new_id;

  NEW.id := v_new_id;
  RETURN NEW;
END;
$$;

CREATE TRIGGER simplified_form_insert_trigger
  INSTEAD OF INSERT ON simplified_form
  FOR EACH ROW EXECUTE FUNCTION simplified_form_insert();

-- 3. Create INSTEAD OF UPDATE trigger (pass-through)
CREATE OR REPLACE FUNCTION simplified_form_update()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  UPDATE base_table SET field_a = NEW.field_a, field_b = NEW.field_b
  WHERE id = OLD.id;
  RETURN NEW;
END;
$$;

CREATE TRIGGER simplified_form_update_trigger
  INSTEAD OF UPDATE ON simplified_form
  FOR EACH ROW EXECUTE FUNCTION simplified_form_update();

-- 4. Create INSTEAD OF DELETE trigger (pass-through)
CREATE OR REPLACE FUNCTION simplified_form_delete()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  DELETE FROM base_table WHERE id = OLD.id;
  RETURN OLD;
END;
$$;

CREATE TRIGGER simplified_form_delete_trigger
  INSTEAD OF DELETE ON simplified_form
  FOR EACH ROW EXECUTE FUNCTION simplified_form_delete();

-- 5. Grant permissions on the VIEW
GRANT SELECT, INSERT, UPDATE, DELETE ON simplified_form TO authenticated;

-- 6. Register as entity (REQUIRED - VIEWs are not auto-discovered)
INSERT INTO metadata.entities (table_name, display_name, description, sort_order)
VALUES ('simplified_form', 'Simplified Form', 'Streamlined entry with auto-defaults', 100);

-- 7. Set up RBAC permissions
INSERT INTO metadata.permissions (table_name, permission)
SELECT 'simplified_form'::name, p.permission::metadata.permission
FROM (VALUES ('create'), ('read'), ('update'), ('delete')) AS p(permission)
ON CONFLICT DO NOTHING;

INSERT INTO metadata.permission_roles (permission_id, role_id)
SELECT p.id, r.id
FROM metadata.permissions p, metadata.roles r
WHERE p.table_name = 'simplified_form' AND r.display_name = 'manager'
ON CONFLICT DO NOTHING;
```

**FK Handling**: Auto-Inherit + Manual Fallback

> **⚠️ A VIEW must be registered in `metadata.entities` to get inferred FKs (v0.76.10).**
> - A VIEW that has no `metadata.entities` row is not an entity at all: it has no properties and no FK inference. `public.schema_view_relations_func()` returns no rows for it, even when it has direct FK columns.
> - **Symptom**: `SELECT * FROM schema_view_relations_func() WHERE view_name = 'my_view'` returns nothing, and the view's FK columns show a raw id instead of a link or dropdown.
> - **Fix**: register the view (step 6 of the example above, or `SELECT upsert_entity_metadata('my_view', 'My View', ...)`). Registering is picked up at the next schema refresh: the new row advances the `entities` version in `schema_cache_versions`, so open clients reload the schema on their next version check, and a page reload does it immediately.
> - An explicit `join_table` in `metadata.properties` still overrides the inferred value for a direct column of a registered view.
> - See `docs/TROUBLESHOOTING.md` (A view column shows a raw id).

VIEW columns cannot have FK constraints, but Civic OS infers them from the view's **output columns**: a view column gets the FK of the base-table column it outputs directly, under whatever name the view gives it (`public.schema_view_relations_func()`, which reads the origin the parser recorded for each top-level output column). Since v0.76.10 a column that the view only uses in a `JOIN` condition, `WHERE` clause or expression never gains an FK.

| Pattern | Example | Auto-Detected? |
|---------|---------|----------------|
| Simple column | `SELECT r.user_id` | ✅ Yes |
| Aliased column | `SELECT r.user_id AS uid` | ✅ Yes |
| Column through a FROM subquery or CTE | `SELECT s.user_id FROM (SELECT user_id FROM r) s` | ✅ Yes |
| Join-only column | `JOIN profiles p ON p.id = r.user_id` when the view outputs `r.id` | ❌ No (never inferred) |
| Computed, or a cast (`r.user_id::bigint`) | `SELECT COALESCE(a, b)` | ❌ No (PostgREST's automatic detection cannot embed it) |
| UNION | `SELECT a FROM t1 UNION ALL SELECT a FROM t2` | ❌ No (PostgREST's automatic detection cannot embed it) |
| A view over another view | `SELECT user_id FROM other_view` | ❌ No inferred FK (known gap: PostgREST follows view chains, this function does not) |

When a column is covered by more than one FK, the one with the alphabetically first constraint name is used. An explicit `join_table` in `metadata.properties` wins over the inferred value for a direct column.

**Parse fallback**: the output columns are read from the view's rewrite rule (`pg_rewrite.ev_action`), an internal PostgreSQL format. If the rule of one view cannot be read, the database logs `WARNING: schema_view_relations_func: cannot read the rewrite rule of view public.<name> ...` and that view alone falls back to the older dependency-based matching (a view column is paired with the same-named base column's FK, which can include join-only columns). Other views keep the output-column inference. If you see the warning, report the view definition; the view still gets name-matched FKs in the meantime. No view in the shipped examples triggers it.

**The inferred set is a subset of what PostgREST can embed.** PostgREST discovers relationships through a view from the same origin data (`resorigtbl`/`resorigcol`), and Civic OS infers FKs for the direct columns of a view, aliased or not. PostgREST also follows chains of views (a view over a view), which this function does not yet; that is a known gap (see `docs/ROADMAP.md`, View-chain FK inference). For a cast (`ref_id::bigint AS ref_id`), a computed column or a UNION column, PostgREST's automatic detection cannot embed the column, whatever the metadata says: the request fails with `PGRST200` (HTTP 400). Only a PostgREST computed relationship could make it embeddable, and Civic OS does not support those yet (see `docs/ROADMAP.md`, Computed-relationship FKs for views). So Civic OS infers no FK for them, and a `join_table`/`join_column` row in `metadata.properties` cannot turn them into a link: `schema_properties` has no `join_schema` override, the frontend embeds only when `join_schema` is `public`, and PostgREST would reject the embed anyway. (Under v0.41.0 the name match inferred an FK for a same-named cast column, and the list or detail request that embedded it failed with that 400.)

**To get a link for such a column**: output the FK column directly and uncast (an alias is fine). If the view needs the value in another type, add the cast as an additional column next to the direct one.

An explicit `join_table`/`join_column` in `metadata.properties` still overrides the inferred value for a direct column of a registered view.

**Status Column Configuration**:

If your VIEW exposes a `status_id` column, configure the status entity type:

```sql
UPDATE metadata.properties
SET status_entity_type = 'my_entity_type'
WHERE table_name = 'my_view' AND column_name = 'status_id';
```

**Frontend Awareness**:

The `schema_entities` view includes an `is_view` column (boolean) that the frontend can use to detect Virtual Entities. This is available in `SchemaEntityTable.is_view` in TypeScript.

**Complete Example**: See `examples/mottpark/init-scripts/22_mpra_manager_events.sql` for a production example demonstrating:
- Manager-only simplified event creation form
- Auto-approval workflow that triggers payment record creation
- Reuse of existing status triggers and validation logic
- Calendar integration for the virtual entity

---

### Schema Decisions (ADR) System (v0.30.0+)

Track the reasoning behind schema design choices using database-native architectural decision records (ADRs). Unlike traditional markdown ADRs in a repo, these records travel with the database - if you `pg_dump` and restore elsewhere, the reasoning comes along.

**Why Schema Decisions matter**:
- **Prevent flip-flop changes**: Making prior reasoning visible prevents re-litigating settled tradeoffs
- **Government accountability**: Civic OS's government customers expect documentation for architectural choices
- **Integrator onboarding**: New integrators understand WHY a schema is designed the way it is, not just WHAT it looks like

**Key Concepts**:
- Decisions attach to **schema objects** (tables/columns), not data records
- **Array-based linking** - a single decision can reference multiple entity types and/or property names for cross-entity architectural choices
- **Append-only** with supersession model - decisions are never edited, only superseded by newer decisions
- **Admin-only write**, authenticated read access via RLS. Since v0.84.0 `create_schema_decision()` also accepts the deployment role without a JWT (see [Scripting Instance Changes](#scripting-instance-changes-v0840)); `author_id` is then `NULL`
- No Angular UI needed - usable via SQL immediately

#### Quick Setup

Document a schema decision alongside your schema changes:

```sql
SELECT create_schema_decision(
    p_title := 'Use tstzrange for reservation time slots',
    p_decision := 'Reservation time slots use the time_slot domain (tstzrange) rather than separate start/end columns',
    p_entity_types := ARRAY['reservations']::NAME[],
    p_property_names := ARRAY['time_slot']::NAME[],
    p_rationale := 'Single-column range type enables GIST exclusion constraints for automatic double-booking prevention.',
    p_consequences := 'Calendar visualization built-in. Requires btree_gist extension.',
    p_migration_id := 'v0-9-0-add-time-slot'
);
```

For cross-entity decisions, pass multiple entity types:

```sql
SELECT create_schema_decision(
    p_title := 'Separate request and calendar tables with one-way sync',
    p_decision := 'Reservation requests and public calendar events are stored in separate tables with trigger-based sync',
    p_entity_types := ARRAY['reservation_requests', 'public_calendar_events']::NAME[],
    p_rationale := 'Clean privacy isolation - public table is always a safe subset of the full request data.'
);
```

#### `create_schema_decision()` API Reference

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `p_title` | TEXT | Yes | Short title (max 200 chars) |
| `p_decision` | TEXT | Yes | What was decided |
| `p_entity_types` | NAME[] | No | Array of table/view names (NULL for system-level decisions) |
| `p_property_names` | NAME[] | No | Array of column names (requires `p_entity_types`) |
| `p_context` | TEXT | No | Problem statement / current situation |
| `p_rationale` | TEXT | No | Why this approach over alternatives |
| `p_consequences` | TEXT | No | Expected effects, tradeoffs |
| `p_status` | TEXT | No | `proposed`, `accepted` (default), `deprecated`, `superseded` |
| `p_migration_id` | TEXT | No | Sqitch migration reference for traceability |
| `p_supersedes_id` | INT | No | ID of the decision being superseded |

**Returns**: `INT` - the new decision's ID.

**Validation**:
- Each element of `p_entity_types` is validated against `information_schema.tables` and `information_schema.views`
- `p_property_names` requires `p_entity_types` to be specified
- `p_supersedes_id` must reference an existing decision
- Author is automatically set from the JWT via `current_user_id()`

#### Superseding a Prior Decision

When a design choice is revised, create a new decision that supersedes the old one:

```sql
-- Original decision (ID = 1):
-- "Use single status column for reservation workflow"

-- Supersede it with a new approach:
SELECT create_schema_decision(
    p_title := 'Use Status Type System for reservation workflow',
    p_decision := 'Migrate from single status column to centralized metadata.statuses with entity_type discriminator',
    p_entity_types := ARRAY['reservations']::NAME[],
    p_rationale := 'Status Type System provides colored badges, dropdown ordering, terminal state tracking, and is_initial defaults without custom code.',
    p_supersedes_id := 1  -- Marks decision #1 as 'superseded'
);
```

The old decision's status is automatically set to `superseded` and its `superseded_by_id` links to the new decision.

#### Query Examples

```sql
-- Find all decisions for a specific entity (array containment query)
SELECT * FROM schema_decisions
WHERE 'reservation_requests' = ANY(entity_types)
ORDER BY decided_date DESC;

-- Find cross-entity decisions (decisions spanning multiple tables)
SELECT id, title, entity_types FROM schema_decisions
WHERE array_length(entity_types, 1) > 1;

-- Find all active (non-superseded) decisions
SELECT * FROM schema_decisions
WHERE status = 'accepted'
ORDER BY decided_date;

-- Find superseded decisions and their replacements
SELECT
    old.title AS original_decision,
    old.decided_date AS original_date,
    new.title AS replacement_decision,
    new.decided_date AS replacement_date
FROM schema_decisions old
JOIN schema_decisions new ON old.superseded_by_id = new.id
WHERE old.status = 'superseded';
```

#### Best Practices

1. **Every schema change should document its rationale** via `create_schema_decision()` or direct INSERT alongside the schema change. This applies to human integrators AND AI assistants (Claudes) working on the codebase
2. **Before modifying any entity's schema, query existing decisions first** to understand prior tradeoffs: `SELECT * FROM schema_decisions WHERE 'entity_name' = ANY(entity_types) AND status = 'accepted'`
3. **Use arrays for cross-entity decisions**: If a design choice spans multiple tables (e.g., separating request and calendar tables), list all affected entities in `p_entity_types`
4. **Focus on "why"**: The `decision` field says what you chose; the `rationale` field explains why that approach was better than alternatives
5. **Link to migrations**: Use `p_migration_id` to trace decisions back to specific Sqitch migrations
6. **Don't over-document**: Not every column needs a decision - focus on choices where alternatives existed and tradeoffs were weighed
7. **Use supersession**: When changing a prior approach, create a new decision with `p_supersedes_id` rather than editing the old one

#### Schema Reference

**Table**: `metadata.schema_decisions`

| Column | Type | Description |
|--------|------|-------------|
| `id` | SERIAL | Primary key |
| `entity_types` | NAME[] | Array of table/view names (nullable) |
| `property_names` | NAME[] | Array of column names (nullable) |
| `migration_id` | TEXT | Sqitch migration reference |
| `title` | VARCHAR(200) | Decision title |
| `status` | VARCHAR(50) | `proposed`, `accepted`, `deprecated`, `superseded` |
| `context` | TEXT | Problem statement |
| `decision` | TEXT | What was decided |
| `rationale` | TEXT | Why this approach |
| `consequences` | TEXT | Expected effects |
| `superseded_by_id` | INT | FK to replacement decision |
| `author_id` | UUID | FK to `metadata.civic_os_users` |
| `decided_date` | DATE | When the decision was made |
| `created_at` | TIMESTAMPTZ | Record creation timestamp |
| `updated_at` | TIMESTAMPTZ | Record update timestamp |
| `domain_version` | TEXT | Domain version this decision introduced (set only by `set_domain_version()`; v0.77.0+) |

**RLS Policies**: All authenticated users can read. Only admins can insert or update (enforced via `is_admin()`).

**Complete Example**: See `examples/mottpark/init-scripts/24_mpra_schema_decisions.sql` for 8 retroactive decisions documenting the Mott Park reservation system design.

### Domain Version (v0.77.0+)

A domain version is a semver number you assign to your instance's own tables and their evolution. It lets a custom app built against generated types (see below) know whether it still matches the instance, and lets you tell old apps to update. The framework version is separate and is not stored: `metadata.framework_version()` derives it from the Sqitch registry, so it is the release of the newest core migration on the instance. It moves only with Civic OS releases that ship a migration and can trail the app version after a frontend-only patch.

**What is recorded** (single row, `metadata.domain_version`, read through the public view `schema_domain_version`):

| Column | Meaning |
|--------|---------|
| `framework_version` | Highest `vX-Y-Z` change in the Sqitch registry; `NULL` if the registry is absent |
| `domain_version` | Your semver; `0.0.0` until you set one |
| `min_client_domain_version` | The lowest domain version a client must understand; `NULL` means no floor |
| `set_by_migration` | Name of the migration that set it |
| `decision_id` | The schema decision (ADR) behind it |
| `contract_hash` | `sha256:` hash of the typed-codegen contract (entities, properties, M:M, actions), identical for every role and locale; excludes permissions and presentation |

**Setting it.** `set_domain_version()` and `bump_domain_version()` (v0.84.0) are the only write paths. Both take an admin JWT, or the deployment role in a script without one (see [Scripting Instance Changes](#scripting-instance-changes-v0840)), and every version except the seeded `0.0.0` needs an ADR: pass the id of an existing decision (`create_schema_decision()` returns it).

```sql
SELECT set_domain_version(
    p_domain_version := '1.1.0',
    p_min_client_domain_version := '1.0.0',   -- NULL for no floor
    p_migration := 'v1-1-0-reservation-deposit',
    p_decision_id := create_schema_decision(  -- returns the new decision's id
        p_title := 'Reservations gain a deposit column',
        p_decision := 'Add reservations.deposit_cents and require it for paid rooms',
        p_entity_types := ARRAY['reservations']::NAME[],
        p_rationale := 'Deposits must be recorded before approval.'
    )
);
```

The decision must exist and must not already be linked to a different domain version; it is stamped with the new version (`schema_decisions.domain_version`), so the ADR and the version point at each other. Errors: `42501` neither an admin JWT nor the deployment role, `22023` malformed version, a floor above the version, or a blank migration name, `23502` no decision given, `23503` decision does not exist, `23505` decision already linked to another version.

**Choosing versions.** Bump the domain version for breaking changes to what apps depend on, and raise `min_client_domain_version` only when older apps must stop working. Apps check capability (does this entity or column exist) rather than version numbers; the number is for breaking changes.

**What the user sees.** The About modal shows the domain version and, when known, the framework version (labelled "Database core version" since v0.77.2), read each time the modal opens. Instances older than v0.77.0 have no version record and the modal shows only the app version.

**What custom apps do with it.** An app generated with `civic-os gen types` knows the `DOMAIN_VERSION` and `SCHEMA_HASH` it was built for. At bootstrap it reads this view, always refuses to run when `min_client_domain_version` is above its `DOMAIN_VERSION`, and otherwise follows its mismatch policy (`block`, `warn` or `verify`) when the hash differs. A schema change that alters a typed column, relation or action changes `contract_hash`, so regenerate the types and redeploy the app.

### Scripting Instance Changes (v0.84.0+)

Module installs, report packs and other changes to a live instance are applied by scripts that deployment automation runs, not by core migrations. Organizations change their instances after an install, so a script cannot assume the schema it was written against. Core gives such scripts two things: an **interface check** that stops the script before any change if something it depends on is missing or different, and a way to **record a schema decision and raise the domain version without a JWT**.

**Who can call what.** A script connects as the **deployment role**, the login role that runs core migrations (`postgres` on a self-hosted instance, `doadmin` or `rds_admin` on a managed database). It has no JWT. `create_schema_decision()`, `set_domain_version()` and `bump_domain_version()` admit it through `metadata._is_db_admin()`, which accepts an admin JWT, a superuser, or a login role with `CREATEROLE`. PostgREST connects as `authenticator`, which is neither, so over the API these functions still need an admin JWT. The deployment role owns the functions, so it needs no grant; a deployment that runs scripts as a different login role grants it `EXECUTE` on each.

#### Install sequence

Run the whole script in one transaction, so it completes or leaves nothing behind:

```sql
BEGIN;
-- 1. Core version: the functions this script uses exist from v0.84.0
DO $$ BEGIN
  -- framework_version() is NULL when the Sqitch registry is absent, which counts as too old
  IF coalesce(string_to_array(metadata.framework_version(), '.')::int[], ARRAY[0]) < ARRAY[0, 84, 0] THEN
    RAISE EXCEPTION 'people_served@1.1.0 needs Civic OS 0.84.0 or later';
  END IF;
END $$;

-- 2. Everything the script reads or writes, checked before any change
SELECT assert_interface($json$
{ "template": "people_served@1.1.0",
  "elements": [
    { "element": "table", "name": "public.programs", "source": "shared/program", "writes": true,
      "columns": [
        { "name": "id",           "type": "bigint" },
        { "name": "parent_id",    "type": "bigint", "nullable": true, "references": "public.programs.id" },
        { "name": "display_name", "type": "varchar(100)" } ] },
    { "element": "rpc", "name": "public.get_config", "args": ["text"] } ] }
$json$::jsonb);

-- 3. The changes: create or check tables, seed defaults, register what the module registers

-- 4. Record why, and raise the domain version by one minor version linked to that decision
SELECT bump_domain_version(
  'minor',
  'people_served@1.1.0',
  create_schema_decision(
    p_title        := 'People Served v1.1.0 module installed',
    p_decision     := 'Install the People Served module',
    p_migration_id := 'people_served@1.1.0'));
COMMIT;
```

A script that can be re-run checks first whether it is already installed at the same version and, if so, skips the decision and the bump; core does not detect "nothing changed".

#### `compare_interface()` and `assert_interface()`

`compare_interface(jsonb)` returns one row per difference (`template`, `source`, `element`, `name`, `column_name`, `difference`, `severity`, `expected`, `actual`), ordered by element, name and column, and no rows when the instance matches. `assert_interface(jsonb)` prints each `info` row as a `NOTICE` and, if any row is an `error`, raises SQLSTATE `55000` with one `DETAIL` line per error:

```
ERROR:  interface check failed for people_served@1.1.0: 1 difference
DETAIL: public.programs.parent_id: type integer, required bigint (required by shared/program)
```

**Declare what the script uses, not everything the table has.** Every property given is checked and every property left out is not. Columns a table element does not list are never looked at, so an organization that adds or drops a column the script never touches installs without a difference. The one exception is `"writes": true` on a table the script inserts into: then every undeclared column must be nullable, have a default, or be an identity or generated column, or the check reports `missing_default` before the `INSERT` would fail.

| Element | Keys (required in bold) | Checks |
|---|---|---|
| `table` | **`name`** (`schema.table`), `columns`, `writes`, `source` | The relation exists and is a table, not a view. Per column (**`name`**, `type`, `nullable`, `references` as `schema.table.column`, and `keys`, `keys_column` since v0.98.0): it exists, its type is compatible, its nullability is compatible, a single-column FK points at the given column, the listed keys exist in the table it points at (below) |
| `rpc` | **`name`** (`schema.function`), **`args`** (types in order, possibly `[]`), `returns`, `source` | The exact signature resolves; `returns` (`bigint`, `setof bigint`, `TABLE(a integer, b text)`) matches after normalizing type names |
| `dimension` | **`key`**, `table`, `columns` (roles `key`, `label`, `parent`, `active`, `external_id`, and `sort` since v0.86.0), `keys` (v0.98.0), `source` | The key is registered (`missing_dimension`); `keys` exist in the registry's `external_id` column (below); when given, the registry names the same table and, per declared role, the same column, and that column still exists (`dimension_mismatch`, which is how a registry row left stale by a column rename comes to light). Undeclared roles are not compared. `sort` compares with the registry's sort column, including one taken from the `sort_order` convention. Before v0.85.0: `missing_core_feature` |
| `module` | **`key`**, `version` (`MAJOR.MINOR`), `source` | The key is registered (`missing_module`); with `version: "1.2"`, the installed version has major 1 and minor 2 or higher (`module_version_mismatch`). Before v0.85.0: `missing_core_feature` |
| `report` (v0.102.0) | **`key`**, `view`, `runs_as` (`invoker` or `owner`), `measures`, `axes`, `columns` (**`name`**, `type`), `source` | The key is registered in the report registry (`missing_report`, and nothing else is checked); its VIEW exists and, when `view` is given, is that VIEW (`report_mismatch`); the VIEW's `security_invoker` option matches `runs_as` (`runs_as_mismatch`); each listed measure and axis is registered for the report (`missing_measure`, `missing_axis`) and its registered column still exists (`report_mismatch`); each listed column exists on the VIEW with a compatible type (`missing_column`, `type_mismatch`, `widened`). Before v0.102.0: `22023` (unknown kind) |

`template` and `source` are free labels used only in messages. Types are written in SQL spelling and normalized, so `int8`, `bigint` and `BIGINT` are the same and `varchar(50)` carries its length. A malformed declaration (an unknown element kind or key, a missing name, an unqualified name, a type that does not resolve) is a bug in the script, and both functions raise `22023` at once.

**Type compatibility.** A difference is accepted, as an `info` row (`widened`), when every value the declaration describes still fits and readers still get the kind of value they expect:

| Declared → live | Result |
|---|---|
| Same type and modifier | No row |
| `varchar(n)` → `varchar(m)` with m ≥ n, unbounded `varchar`, or `text` | `widened` (info) |
| `numeric(p,s)` → `numeric(p',s')` with s' ≥ s and p'−s' ≥ p−s, or unconstrained `numeric` | `widened` (info) |
| `smallint` → `integer` → `bigint` | `widened` (info) |
| nullable → `NOT NULL` | `now_required` (info) |
| `NOT NULL` → nullable | `nullability_mismatch` (error) |
| Anything else: shorter, less precise, `bigint` → `integer`, `timestamp` ↔ `timestamptz`, base type ↔ domain (`text` ↔ `email_address`), `json` ↔ `jsonb`, enum, array | `type_mismatch` (error) |

A view that projects a widened column must be re-created with `DROP VIEW` and `CREATE VIEW` (repeating `WITH (security_invoker = true)`): `CREATE OR REPLACE VIEW` refuses to change a column's type.

**Keys (v0.98.0).** A script that looks up a Status, a Category, a dimension value or a row of its own lookup table by key (`WHERE status_key = 'approved'`) breaks just as surely when an organization deletes or renames that value as when a column goes. List the keys on the column that holds them, and the check looks each one up through the column's live foreign key:

```json
{"element": "table", "name": "public.requests", "columns": [
  {"name": "status_id", "keys": ["approved", "paid"]},
  {"name": "program_id", "keys": ["youth"]},
  {"name": "fund_id", "keys": ["general"], "keys_column": "fund_code"}
]}
```

| The foreign key points at | Keys are looked up in |
|---|---|
| `metadata.statuses` | `status_key`, among the statuses of the column's `status_entity_type` in `metadata.properties` |
| `metadata.categories` | `category_key`, among the categories of the column's `category_entity_type` |
| A registered dimension with an `external_id` column | that column |
| Anything else | the column `keys_column` names (it also overrides the three above) |

A `dimension` element takes `keys` too, looked up in its `external_id` column. Only the listed keys are checked; values the instance adds are ignored. Each key that has no row is a `missing_key` error, so `assert_interface()` stops the install. A dimension value whose rows are all inactive (the registry's active column is false) is still there for lookups and history: it is an `inactive_key` info row. When the lookup cannot be made at all (the column has no foreign key, a Status or Category column has no type in `metadata.properties`, no key column applies, the key column is gone, or the caller lacks `USAGE` on its schema or `SELECT` on it) the column gets one `keys_unresolved` error instead. A missing table, column or dimension reports only that. `keys` must be a non-empty array of distinct, non-blank strings, and `keys_column` needs `keys` (`22023` otherwise).

Keys are checked when the comparison runs, at install and upgrade. A value an organization deletes afterwards is not caught until the next run. The lookups run with the caller's rights, so a row row-level security hides reads as missing: run installs as the deployment role or an admin.

```
DETAIL: public.requests.status_id: key closed is missing (no row in metadata.statuses.status_key for status request) (required by shared/requests)
```

**Reports (v0.102.0).** A pack that reads another pack's report, through a VIEW of its own, a query or a dashboard widget, declares it by its registry key (see Reports below). The check reads `metadata.report_views` and the live VIEW, so a report re-registered onto another VIEW, switched to owner rights, or stripped of a measure the reader sums stops the install before it writes anything:

```json
{"element": "report", "key": "tool_borrowers", "source": "report_lending_fiscal_summary",
 "view": "report_tool_borrowers", "runs_as": "invoker",
 "measures": ["borrowers", "reservations"], "axes": ["category"],
 "columns": [
   {"name": "bucket_kind", "type": "text"},
   {"name": "bucket_start", "type": "date"},
   {"name": "borrowers", "type": "bigint"},
   {"name": "borrowers_suppressed", "type": "boolean"}]}
```

- **`view`** is optional. Give it when the reader names the VIEW in SQL (a dependent VIEW, a query): a registration moved to another VIEW is then `report_mismatch`, though the old VIEW may still exist. Leave it out when the reader goes through the registry by key and follows wherever it points.
- **`runs_as`** is compared both ways. A reader declared `invoker` counts with each caller's rights and must not start seeing every row because the report's VIEW became owner-run; one declared `owner` may rely on rows its callers cannot read themselves. The option is read from the VIEW when the check runs, as the registry's `runs_as` column is.
- **`measures` and `axes`** are registry keys, not column names. A measure or axis the registry still lists but whose column the VIEW no longer has (renamed, dropped) is `report_mismatch` on that column: re-register the report after renaming its columns.
- **`columns`** are VIEW columns, checked like table columns with the same type rules; a column without `type` is checked for existence only.

Only what the declaration lists is checked; the owner of the report may add measures, axes and columns, or re-register it with other labels, without breaking a reader. The check runs at install and upgrade. Between installs, a reader that is a VIEW over the report keeps PostgreSQL from dropping or re-typing the columns it selects (`DROP VIEW` without `CASCADE` fails), but not from a re-registration or an `ALTER VIEW ... SET (security_invoker = false)`, which the next check reports. Neighborhood Hub's `51_neh_funder_summary.sql` is a worked reader of its `tool_borrowers` report.

```
DETAIL: tool_borrowers: the view runs as owner, required invoker (required by report_lending_fiscal_summary)
```

**Difference codes.** Errors: `missing_table`, `kind_mismatch`, `missing_column`, `type_mismatch`, `nullability_mismatch`, `missing_reference` (no FK, even when the column is intact: reporting axes come from FKs), `reference_mismatch` (the FK points elsewhere), `missing_default`, `missing_rpc`, `missing_core_feature`; from v0.85.0 also `missing_dimension`, `dimension_mismatch`, `missing_module`, `module_version_mismatch`; from v0.98.0 also `missing_key`, `keys_unresolved`; from v0.102.0 also `missing_report`, `report_mismatch`, `runs_as_mismatch`, `missing_measure`, `missing_axis`. Info: `widened`, `now_required`; from v0.98.0 also `inactive_key`.

Both functions write nothing and run as the caller; they read `pg_catalog` and the registries, and, for declared keys, the tables those keys live in. `authenticated` may call them, so other tools can run the same check.

#### `bump_domain_version()`

```sql
bump_domain_version(p_part TEXT,          -- 'major' | 'minor' | 'patch'
                    p_migration TEXT,     -- stored as set_by_migration, e.g. 'people_served@1.1.0'
                    p_decision_id INT,
                    p_min_client_domain_version TEXT DEFAULT NULL)  -- NULL keeps the current floor
RETURNS TEXT                              -- the new domain version
```

It drops pre-release and build metadata, raises the requested part and resets the lower ones (`1.3.0` + minor = `1.4.0`; `0.0.0` + minor = `0.1.0`; `1.4.0-rc.1` + minor = `1.5.0`), and sets the version through the same checks as `set_domain_version()`, with the same errors plus `22023` for an unknown part. It locks the version row, so two scripts running at once get consecutive versions instead of both writing the same one. A major bump that breaks clients generated for the previous version should pass the new version as the floor.

#### Module registry (v0.85.0+)

`metadata.modules` records what is installed: modules (`people_served`), report packs (`pack:<key>`) and bridges (`bridge:<key>`), each with its own semver, distinct from the domain version.

| Function | Who | What |
|---|---|---|
| `register_module(p_module_key, p_display_name, p_version, p_interface)` | Admin JWT or the deployment role | Registers or re-registers (upgrade, re-run): replaces the name, version and interface, keeps `installed_at`. `p_interface` (v0.86.1) is the declaration the script passed to `assert_interface()`, stored in `metadata.modules.interface` so later tools can tell which modules depend on a column; `NULL` for none. `22023` for a malformed key (lowercase, digits, underscores, optional `pack:` or `bridge:` prefix), a blank name, a non-semver version or a malformed declaration. The v0.85.0 three-argument form still works and registers with no interface |
| `module_installed(p_module_key)` | Any role, anonymous included | `true` when the key is registered |

The install script registers its own module, not the deployment automation: last, after the schema decision and the domain version bump, in the same transaction as the install, so the registry never names a module whose install failed partway. Pass the same declaration to `assert_interface()` and to `register_module(p_interface)`. A report pack starts with `module_installed()` for each module it needs and exits quietly when one is absent, then declares the modules it needs as `module` elements in `assert_interface()`. A script that may run again checks `metadata.modules.version` to skip the decision and the bump when it is already installed at that version.

#### Dimensions (v0.85.0+)

A **dimension** is a lookup table that reports are cut by: program, site, department, ward. You create the table wherever you like, then register it; every foreign key from an entity to a registered table is a reporting axis, and in forms it becomes a tree select (see In forms below).

**Table requirements**, checked by `register_dimension()` (`22023` otherwise):

- a `BIGINT` key column that is the primary key or unique on its own (`id BIGSERIAL PRIMARY KEY`);
- a label column (default `display_name`);
- a `BOOLEAN` active column (default `is_active`): rows are **retired, never deleted**;
- for a hierarchy, a parent column with a foreign key from the table to its own key;
- a base table (not a view). Over the API, with an admin JWT, only tables in `public`; the deployment role can register any schema, but forms show the tree select only for tables in `public`.

Index the parent column like any foreign key column; registration does not check it.

```sql
CREATE TABLE public.programs (
  id BIGSERIAL PRIMARY KEY,
  parent_id BIGINT REFERENCES public.programs(id),
  display_name VARCHAR(100) NOT NULL,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  qb_class TEXT
);
CREATE INDEX ON public.programs(parent_id);
INSERT INTO public.programs (display_name) VALUES ('General');

SELECT register_dimension(
  p_dimension_key      := 'program',
  p_display_name       := 'Program',
  p_table_schema       := 'public',
  p_table_name         := 'programs',
  p_parent_column      := 'parent_id',        -- NULL (default) for a flat dimension
  p_external_id_column := 'qb_class',         -- optional: an id in an external system
  p_default_value_id   := (SELECT id FROM public.programs WHERE display_name = 'General'));
```

Other parameters: `p_sort_column` (sibling order, see below), `p_key_column` (default `id`), `p_label_column` (default `display_name`), `p_active_column` (default `is_active`), `p_hide_when_single` (default `true`: with exactly one active row, forms hide the field, see In forms), `p_sort_order` (the dimension's position in `schema_dimensions`, not the order of its rows).

**What registration installs:**

| Trigger | On | Effect |
|---|---|---|
| `dimension_delete_guard`, `dimension_truncate_guard` | The dimension table | Refuses every `DELETE` and `TRUNCATE` (`23514`, constraint `dimension_row_delete`, with a friendly message). Set the active column to false instead |
| `tree_parent_guard` | The dimension table, when it has a parent column | Refuses a parent change that would create a cycle (see below). Registration refuses a table that already holds a cycle and names the rows |
| `dimension_default_<column>` | Every table with a single-column FK to the dimension, except the table's own parent column and exempt columns (v0.94.0, see below) | On `INSERT`, fills a `NULL` value with the default, unless the default row is retired. Never on `UPDATE`; an explicit value (or a column `DEFAULT`) is kept. Runs before `NOT NULL` checks, so a required column can be left out |

**Existing data.** Registration changes no rows. A record whose FK is already empty stays empty: the fill trigger acts only on later inserts. `DELETE` grants on the dimension table stay, but the guard refuses every delete. A hierarchical table that already holds a parent cycle is refused (`23514`) with the rows named; fix them and register again.

**Retiring a value.** Set its active column to false. Forms stop offering it, records that point at it keep it, and while it is the default the fill trigger skips it; reactivating the row restores both.

**Re-register after adding tables.** `register_dimension()` is idempotent and looks for referencing columns each time, so an install script that adds a table with a FK to a dimension calls it again afterwards. A `NULL` `p_default_value_id` on re-registration keeps the current default; the other settings follow the latest call. Over the API, fill triggers go only on referencing tables in `public` (a `NOTICE` names the ones skipped); the deployment role adds the rest.

**Sibling order (v0.86.0):** `p_sort_column` names the column that orders a dimension's rows within each parent (it must exist, `22023` otherwise). When omitted, a `sort_order` column is used if the table has one; without either, rows sort by label. Like every setting but the default, it follows the latest registration, so re-registering without `p_sort_column` falls back to `sort_order` or the label. Clients request it through PostgREST: `order=<sort_column>.asc.nullslast,<label>.asc,<key>.asc`. `schema_dimensions.sort_column` returns it, and `compare_interface()` dimension elements may declare it as the `sort` column role.

```sql
ALTER TABLE public.programs ADD COLUMN rank INT;
SELECT register_dimension('program', 'Program', 'public', 'programs',
  p_parent_column := 'parent_id', p_sort_column := 'rank');
```

**Changing the default:** `set_dimension_default(p_dimension_key, p_value_id)` (admin JWT or the deployment role). `NULL` clears it. An unregistered key or a retired row is `22023`, a missing row `23503`. A default that is retired later is skipped, not cleared, and returns when the row is reactivated.

**Columns where empty means unassigned (v0.94.0).** Some foreign keys to a dimension must stay empty unless someone picks a value: an "assigned to site" column whose empty value means the record is assigned some other way, or a secondary program that most records do not have. The default fill would put the default there. Exempt the column:

```sql
SELECT set_dimension_fill_exempt('site', 'public', 'staff_tasks', 'assigned_to_site_id');
-- p_exempt := false clears the exemption and puts the fill back
SELECT set_dimension_fill_exempt('site', 'public', 'staff_tasks', 'assigned_to_site_id', false);
```

- **What it changes:** the column's `dimension_default_<column>` trigger is dropped, and forms leave the field empty and visible (no default preselected, never hidden by `hide_when_single`). Other columns that reference the dimension keep their fill, and the delete guard is unchanged.
- **Order does not matter.** An exemption may be set before the dimension is registered (`register_dimension()` then never adds the trigger) or after (the trigger is dropped at once). Re-registration keeps it. Clearing it puts the trigger back only when the dimension is registered and the column is still a single-column foreign key to the dimension's key; otherwise re-register.
- **Nullable columns only.** A `NOT NULL` column is refused (`22023`): an insert without a value would fail. If a column is made `NOT NULL` after its exemption, registration keeps its fill and raises a `NOTICE` naming the exemption, so a stale mark never breaks an install.
- **Who may call it:** an admin JWT or the deployment role (`42501` otherwise); over the API, only tables in `public`. A malformed key, a column that does not exist, (once the dimension is registered) a column that is not a foreign key to it, or a column of the dimension's own table (its parent column is never filled) is `22023`.
- **Reading it back:** `schema_dimensions.fill_exempt_columns` lists the exempt columns as `schema.table.column`; core's `isFillExempt(dimension, property)` checks one. An instance whose clients predate v0.94.0 still gets the server-side behavior; only the form preselects the default.
- **Reports:** records with an empty exempt column belong to no value of the dimension. Group them on purpose, for example `COALESCE(s.display_name, 'Unassigned')` over a `LEFT JOIN`, rather than letting an inner join drop them.

Working example: `examples/staff-portal/init-scripts/22_staff_task_assigned_site_unfilled.sql`. Without it, a staff task assigned to a person also got the default site, and one assigned to a role was sent to everyone at that site.

**In forms (v0.86.0).** A column is the **Dimension** property type when it is a `BIGINT` foreign key to the key column of a registered table in `public`. A column configured as Status or Category (`status_entity_type`, `category_entity_type`) keeps that type, and an `INTEGER` foreign key to a dimension stays an ordinary foreign key. A Dimension column differs from a foreign key in these ways:

- **Edit control:** a searchable tree select. Options are indented and named label first with their ancestors in parentheses, root first: "Shovels (Hand Tools › Digging & Soil)". Siblings follow the sort column. Typing filters by label and keeps the ancestors of matches visible.
- **Retired rows** are not offered. A record that already points at one keeps it, shown marked "Inactive".
- **A dimension table's own parent column** gets the same control, with the record and its descendants disabled.
- **New records** start on the dimension's default when that row is active, so a required column validates. With `hide_when_single` (the default) and exactly one active row, the field is hidden and set to that row, unless the record already holds a different value. An exempt column (v0.94.0) does neither: it starts empty and stays visible.
- **Detail** shows the value the same way, label first with its ancestors in parentheses. List pages and other views show the label alone.
- **Ignored settings:** today the tree select is the only control. `fk_search_modal`, `options_source_rpc` and `depends_on_columns` on a Dimension column are ignored, and `register_dimension()` raises a `NOTICE` naming each referencing column that has one set. Issue #142 will honor `fk_search_modal` with a tree-aware search modal; without the flag the tree select stays. The tree select works well up to about 20 rows in a flat dimension and about 100 in a nested one; above that, set `fk_search_modal` once #142 ships.

Everything else (filters, sorting, import, export) works as for any foreign key. Filtering by a parent matches that row only, not its descendants. Many-to-many relationships to a dimension table are not supported as dimensions yet (issue #139). Forms read the dimension's rows each time they open, so added and retired rows show on the next form; a new registration or default reaches open browsers on their next navigation (the properties cache version follows the registry).

**Converting an existing lookup table.** The neighborhood-hub example (below) moves tool categories out of the Category system into a nested dimension. The steps that apply to any conversion:

1. Give the table a `BIGINT` key and a boolean active column (the staff portal example adds `is_active` and `sort_order` to an existing table; the neighborhood-hub example creates a new one).
2. For each referencing column: drop its FK, point its values at the new keys if they changed, `ALTER COLUMN ... TYPE BIGINT`, and add the FK again.
3. Clear `status_entity_type` or `category_entity_type` on those columns in `metadata.properties`, or they keep their old type.
4. Register the dimension after every referencing table exists, and record a schema decision.

**Renamed or dropped columns (v0.86.1).** The registry stores column names. When a table no longer has a column the registry names (a rename, a drop, or the table itself gone), `schema_dimensions.missing_columns` lists it, and forms treat the dimension as unregistered: its foreign keys show the ordinary dropdown instead of the tree select until you re-register with the new names. The delete guard keeps working. The parent-cycle guard and the default-fill triggers read columns by the names they were installed with, so a renamed parent column or referencing FK column goes unguarded or unfilled until re-registration reinstalls them under the new names. A renamed referencing column does not appear in `missing_columns`, which covers only the dimension table's own columns. `compare_interface()` reports the same columns as `dimension_mismatch`. Renames cannot be refused (that needs an event trigger, which needs a superuser), so rename and re-register in one script.

**Reading:** `public.schema_dimensions` lists the registry (any role), with `missing_columns` empty for a healthy registration. `dimension_subtree(p_dimension_key, p_value_id)` returns the value and all its descendants that the caller can read (RLS applies), bounded even if a cycle exists; an unregistered key is `22023`.

**Rolling a value up its tree (v0.94.0):** `dimension_ancestors(p_dimension_key, p_value_id)` is the upward counterpart. It returns the value and each ancestor up to the root, nearest first, as `value_id`, `distance` (0 for the value itself) and `parent_id`. Retired values are included, since a retired parent is still where its children roll up to. A flat dimension returns the value alone; a missing value returns no rows; an unregistered key is `22023`. It runs with the caller's rights, so RLS on the dimension table applies: the walk stops at the first parent the caller cannot read, and the last row then has a non-`NULL` `parent_id`. A complete path ends with `parent_id` `NULL`.

```sql
-- Enrollments counted at every level of the program tree
WITH used AS (SELECT DISTINCT program_id FROM enrollments WHERE program_id IS NOT NULL),
     rollup AS (SELECT u.program_id, a.value_id AS ancestor_id
                FROM used u CROSS JOIN LATERAL dimension_ancestors('program', u.program_id) a)
SELECT p.display_name, count(*) AS enrollments
FROM enrollments e
JOIN rollup r ON r.program_id = e.program_id
JOIN programs p ON p.id = r.ancestor_id
GROUP BY p.display_name;
```

Each call costs about 1.3 ms (measured on a three-level tree, mostly planning the recursive query), so call it once per distinct value, as above, and join the result back, rather than once per fact row. There is no set-based variant yet.

Errors from `register_dimension()` (`set_dimension_fill_exempt()` uses the same codes, listed above): `42501` neither an admin JWT nor the deployment role, or a table outside `public` over the API; `22023` a malformed key, a table or column that does not qualify, or a retired default; `23505` the key is registered for another table, or the table under another key; `23503` the default row does not exist; `23514` an existing parent cycle.

Working examples: `examples/staff-portal/init-scripts/21_sites_dimension.sql` registers the staff portal's `sites` as a flat `site` dimension with a default; `examples/neighborhood-hub/init-scripts/48_neh_tool_category_dimension.sql` turns tool categories into a nested `tool_category` dimension, converting the referencing `INT` column to `BIGINT` and moving values out of the Category system. A dimension's table is an ordinary table: registering it adds no RLS, so give it the policies your other tables have (`49_neh_tool_categories_rls.sql` does this for the example's table, which 48 left with grants only).

Design: `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md` and `docs/notes/IMPACT_REPORTING_DESIGN.md` (Dimensions, Build amendments).

#### Reports (v0.99.0+)

A report is a VIEW you write in `public`, registered under a stable key so dashboards can name it without knowing its name or columns. Core generates no report SQL: it supplies helpers for the parts that are easy to get wrong, and a registry that maps keys to the VIEW that is current. A report pack or an integrator script creates the VIEW and registers it on every deploy, like a dimension. Design: `docs/notes/IMPACT_REPORTING_DESIGN.md` (Amendment 2026-12-18 and its Build amendments).

**Helpers.** All three run with the caller's rights and are callable by every API role.

| Function | Returns | Use |
|---|---|---|
| `report_periods(p_bucket_kind, p_from, p_to)` | `bucket_kind`, `bucket_start`, `bucket_end` | The `month`, `quarter`, `year` or `fiscal_year` buckets that intersect `[p_from, p_to]`, half-open. Join a dated row with `date >= bucket_start AND date < bucket_end`; a range with `daterange(start, end, '[]') && daterange(bucket_start, bucket_end)`; "active at period end" with `start < bucket_end AND (end IS NULL OR end >= bucket_end)`. |
| `dimension_closure(p_dimension_key)` | `descendant_id`, `ancestor_id`, `depth` | Every value of a registered dimension paired with itself (depth 0) and each ancestor. Join a fact's dimension column to `descendant_id` and group by `ancestor_id`: `COUNT(DISTINCT person_id)` is then unduplicated at every level. Retired values are included; a parent hidden by RLS cuts the path. |
| `report_cell_suppressed(p_cell_size)` | boolean | True when a count of people is above 0 and below `report_min_cell_size`. Return such a cell as `NULL` with a boolean flag column, and keep the row. |

Two integrator config keys in the `reporting` group, both private (`/admin/config` or `set_instance_config()`): `fiscal_year_start_month` (1 to 12, default 1) and `report_min_cell_size` (default 5). `report_periods()` raises `22023` for a NULL argument, `p_from` after `p_to`, a span over 100 years or an unknown kind; `dimension_closure()` raises `22023` for an unregistered key.

**Shaping the VIEW.** The stat card reads one row per bucket, so:
- Give each row a bucket kind column (`bucket_kind`) and a period column (`bucket_start`), and union the kinds you offer.
- For each breakdown axis, one column with the value and, when you include an all-values row, a boolean column that is true on it. Use the marker rather than a `NULL` axis value: on a fill-exempt dimension `NULL` means Unassigned.
- Every column that makes a row unique must be the period column, the bucket kind column, an axis column or an axis's all-values column; registration refuses any other (`grain_columns`).
- Emit a row for every bucket you cover, with 0 where nothing happened, or the card shows "No data yet" instead of 0.
- Counts of distinct people cannot be summed, so count each total in the VIEW (a separate all-values `SELECT`, or `GROUPING SETS`) rather than adding category rows.
- `WITH (security_invoker = true)`, repeated on every `CREATE OR REPLACE`, so RLS on the base tables decides what each caller counts. A VIEW that must count rows its viewers cannot list (Money and Grants totals) runs as its owner instead: registration records it as `runs_as = 'owner'`, takes a `runs_as_reason`, and the instance's `view-security-allowlist.txt` still needs a line for it, or the nightly view guard fails.
- `GRANT SELECT` on the VIEW to the roles whose dashboards show it.

**Registering.** `register_report_view(p_report jsonb)` replaces the report's stored rows each time it runs. It requires an admin JWT or the deployment role (it creates no DDL).

```sql
SELECT public.register_report_view($j${
  "report_key": "people_served",
  "view_name": "report_people_served",
  "display_name": "People served",
  "grain_columns": ["bucket_kind", "bucket_start", "program_id", "all_programs"],
  "period_column": "bucket_start",
  "bucket_kind_column": "bucket_kind",
  "default_bucket_kind": "quarter",
  "default_comparison": "prior_year",
  "measures": [
    {"measure_key": "people", "column_name": "people", "display_name": "People served",
     "additivity": "non_additive", "suppressed_column": "people_suppressed",
     "trend": "up_is_good", "unit_label": "people"}
  ],
  "axes": [
    {"axis_key": "program", "column_name": "program_id", "display_name": "Program",
     "dimension_key": "program", "all_values_column": "all_programs"}
  ]
}$j$::jsonb);
```

| Field | Values (default) |
|---|---|
| report, measure and axis keys | lowercase letters, digits and `_`, starting with a letter |
| `default_measure_key` | a measure key (the first measure) |
| `sort_order` | report `0`; measures and axes `10`, `20`, … in the order given |
| `default_bucket_kind` | `month`, `quarter`, `year`, `fiscal_year` (required) |
| `default_period` | `current`, `previous`, `last_complete` (`current`) |
| `default_comparison` | `none`, `prior_period`, `prior_year` (`none`) |
| measure `format` | `number`, `money`, `percent`, `hours` (`number`); a column of type `money` needs format `money`, see below |
| measure `additivity` | `additive` (sums across axes and periods), `snapshot` (across axes only), `non_additive` (never) — required |
| measure `trend` | `up_is_good`, `down_is_good`, `neutral` (`neutral`) |
| measure `suppressed_column`, `cell_size_column` | a boolean flag column; the count column a suppression was decided on |
| axis `rollup` | `includes_descendants`, `leaf` (`includes_descendants` with a `dimension_key`, else `leaf`) |
| axis `default_pin` | the value a card pins when its config does not (`NULL`: the all-values row) |
| axis `is_demographic`, `dimension_key` | flags a demographic breakdown; names a registered dimension |
| `pack_key`, `description`, `runs_as_reason` | optional |

**Money measures.** Give a measure `"format": "money"` when its column holds an amount, whether the column is `numeric` or PostgreSQL `money`. Since v0.102.1 the stat card reads it as `numeric`, so the database's currency setting does not matter. `unit_label` picks the symbol: none shows US dollars (`$1,234.50`), as record pages do; an ISO 4217 code shows that currency (`EUR`: `€1,234.50`); any other label follows a plain number (`1,234.50 dollars`). Registration does not check the column's type: a `money` column left at the default format `number` registers, but the card shows no value, because the API sends `money` as text.

Registration refuses (`22023`) an unknown field at any level, a VIEW `public` does not have, a column the VIEW lacks, a flag column that is not boolean, an unregistered `dimension_key` and a grain column it cannot pin; `42501` without an admin JWT or the deployment role. A re-registration that drops a measure or axis key a stat card still names succeeds and raises a `NOTICE` naming the dashboard and widget; `unregister_report_view(p_report_key)` does the same for every card naming the report, and leaves the VIEW alone.

**Reading.** `public.schema_report_views` (every role, anonymous included: a public dashboard reads it first) returns one row per report with its measures and axes as JSON arrays and labels translated through `metadata.t()` (source types `report_view`, `report_view_measure` and `report_view_axis`, under Reports at `/admin/translations`). `missing_columns` names registered columns the VIEW no longer has, after a VIEW changed outside registration; clients treat those measures and axes as missing until you re-register. Every registration moves the `reports` row of `schema_cache_versions`, so open browsers pick it up on their next navigation.

**Showing it.** A `stat_card` widget names the report key, and optionally a measure, bucket kind, period, comparison, axis pins and a label; see `docs/development/DASHBOARD_WIDGETS.md` (StatCardWidgetConfig).

Working example: `examples/neighborhood-hub/init-scripts/50_neh_lending_report.sql` builds `report_tool_borrowers` (distinct borrowers and served reservations by month, quarter and fiscal year, per tool category rolled up through `dimension_closure()`), registers it as `tool_borrowers`, and adds the four-card "NEH Lending Impact" dashboard. For a money measure, `examples/mottpark/init-scripts/36_mpra_payments_report.sql` registers `payments_collected` over two PostgreSQL `money` columns and adds one card to an existing dashboard.

**Reading another pack's report (v0.102.0).** A pack that builds on a report it does not own declares it as a `report` element in `assert_interface()` (key, optionally the VIEW, the rights it runs with, the measures, axes and columns it reads) and passes the same declaration to `register_module(p_interface)`; see Scripting Instance Changes (`compare_interface()`). `examples/neighborhood-hub/init-scripts/51_neh_funder_summary.sql` reads `tool_borrowers` through its own invoker VIEW `report_lending_fiscal_summary` (one row per fiscal year, with reservations per borrower), registers that as a second report and adds a fifth card to "NEH Lending Impact".

### Parent-Cycle Guard (v0.85.0+)

Nothing in a self-referencing foreign key stops row A from being B's parent while B is A's. The `tree_parent_guard` trigger refuses any insert or update that would place a row under itself or one of its own descendants, with SQLSTATE `23514` and constraint name `tree_parent_cycle`. Users see the translated message "A record cannot be placed under itself or one of its own descendants. Choose a different parent."

```sql
SELECT enable_tree_parent_guard('categories', 'parent_id');          -- key column defaults to 'id'
SELECT enable_tree_parent_guard('org_units', 'parent_unit_id', 'unit_id');
```

- Accepts a base table in `public` whose parent column has a single-column foreign key to the table's own key column (`22023` otherwise). Admin JWT or the deployment role.
- Refuses (`23514`) a table that already contains a cycle, and names up to 20 rows in cycles. Fix them, then enable again.
- The walk ignores RLS, so a row hidden from the writer still counts. Parent changes in one table are serialized by an advisory lock, so two concurrent edits cannot form a cycle between them (at `READ COMMITTED`, the API's isolation level).
- The trigger has no column list, so the parent column can still be dropped or renamed. After a rename the guard is off until you enable it again with the new name, which refreshes the trigger. To remove the guard, `DROP TRIGGER tree_parent_guard ON <table>`.
- Registered hierarchical dimensions get the guard from `register_dimension()`.

Design: `docs/notes/TREE_LIST_VIEW_DESIGN.md` (Editing and cycle protection).

### Turning Entities Off (v0.100.0+)

An entity can be turned off without dropping its table. Use it to ship an optional entity in a template that an organization turns on later, to build and test an entity before people see it, or to retire one and keep its records. The switch is `metadata.entities.is_enabled` (default `true`), set through one RPC:

```sql
SELECT set_entity_enabled('reservation_requests', false);
-- {"table_name": "reservation_requests", "enabled": false, "warnings": [...]}
SELECT set_entity_enabled('reservation_requests', true);
```

Admins can also flip it with the **Enabled** toggle on `/entity-management`, which shows the warnings below.

**What stops, for everyone but admins.**

- `has_permission()` returns false for every permission on the entity, its notes (`<entity>:notes`) and, for a guided form, its step tables. Every RLS policy, RPC guard and view that asks `has_permission()` refuses the entity, so the API returns no rows and refuses writes.
- `schema_entities` and `schema_properties` leave it out, so the app, the MCP server and generated clients stop offering it: the sidebar link goes, its List, Detail, Create and Edit pages show "This page is not available" (the same message as an unknown entity, so the page does not reveal that it exists), links to its records on other entities show as plain text, and dashboard widgets over it show an unavailable state.
- `user_profile_extensions` leaves out an extension whose entity is off, and it never counts as required, so the profile completion guard never sends anyone to a form they cannot open.

**What stays.**

- Rows, grants, constraints and the entity's menu node. Turning it back on restores the link in its old place.
- Admins keep full access. The sidebar marks the entity **Off**, `schema_entities` returns it with `is_enabled = false`, and MCP lists it as "(turned off)". Admins are the only role that sees an off entity; there is no per-role setting.
- Definer code: notification triggers, payment handlers, iCal feeds, scheduled jobs, the recurring sweep and any `SECURITY DEFINER` RPC keep running, since they do not ask `has_permission()`. An anonymous endpoint that should stop when its entity is off must check for itself:

```sql
IF NOT metadata.entity_enabled('reservations') THEN
  RETURN;  -- or RAISE, as the endpoint prefers
END IF;
```

- Generated types and the schema contract hash include off entities, so turning one off never invalidates a typed client.

**Warnings.** Turning an entity off returns a `warnings` array; nothing is refused except a registered dimension (`22023`, deactivate its values instead).

| `code` | Meaning |
|---|---|
| `required_reference` (`table`, `column`) | An enabled entity holds a `NOT NULL` foreign key into it. Non-admins can no longer pick a value for that field, so they cannot create those records. |
| `no_row_security` | The table has no row level security. Its grants still admit every role through the API; only the app and MCP hide it. |
| `ungated_policy` (`policy`, `command`) | A permissive policy on the table never calls `has_permission()`, so it still admits rows for its command (`SELECT`, `INSERT`, `UPDATE`, `DELETE` or `ALL`) whatever the flag says. One warning per policy. The check reads the policy text, so a policy that calls `has_permission()` on one `OR` branch, or for another table, is not reported. |
| `view_not_enforced` | A view: core cannot tell whether its base tables or triggers check permissions. |

The flag only removes access that `has_permission()` grants. It never writes policies or DDL on your tables: an ownership policy (`created_by = current_user_id()`) still admits a record's owner, and a policy such as `WITH CHECK (requested_by = current_user_id())` still lets any signed-in user insert. Permissive policies combine with OR, so one ungated policy opens its command. Add `AND metadata.entity_enabled('<table>')` to such a policy when that access must stop too. The check reads each policy's expression text: a policy that calls `has_permission()` on one `OR` branch is not warned about, though its other branches still admit what they match.

**Rules.**

- Admin JWT or the deployment role (`42501` otherwise); `22004` for a NULL argument; `42P01` when `public.<name>` is not a table or view; `42704` for a view with no `metadata.entities` row (register it with `upsert_entity_metadata()` first, since writing the flag would publish it as an entity).
- `upsert_entity_metadata()` keeps the flag, so re-running install SQL does not turn an entity back on.
- Install scripts that ship an entity off should set the flag only when the install creates the table, never on a re-run, so an organization that turned it on keeps its choice.
- Open browsers pick up the change on their next navigation (the `entities` and `menu` cache versions move).

Design: `docs/notes/ENTITY_ENABLED_DESIGN.md`.

### Instance Configuration (v0.79.0+)

`metadata.instance_config` is a key/value store for instance-wide settings: the app title, default theme and language, integration switches, and any keys your own modules need (an agency name, a support email). Admins edit the values at `/admin/config`; SQL reads them with `get_config()`. A NULL value means "not set": a framework key then falls back to the container's environment variable, and then to the built-in default, so an empty table behaves exactly like an instance before v0.79.0. A key you define falls back to its own `default_value`.

**No secrets in ordinary keys.** Every signed-in user can read every key, and keys marked `is_public` are readable without signing in. API secrets, SMTP passwords and Stripe *secret* keys stay in the environment or a secret store. A Stripe *publishable* key is fine here; it is made for the browser.

**Secret keys** (v0.88.0). A row with `is_secret = true` can be written but never read back through the API: RLS hides it from every API role (admins included), `get_config()` returns NULL for it in every context (inside definer functions and triggers too), `public.instance_config` masks its value, and notification templates never see it. Use one only for a secret that SQL itself must use, such as the S3 key that signs file URLs.

- `managed_by = 'deployment'`: written only by the deployment role through `metadata.publish_deployment_config(jsonb)` (superuser or CREATEROLE session without a JWT). The five `s3_*` keys (group File storage) are of this kind: the consolidated worker publishes its S3 settings at startup, and rotation means changing the worker's environment and restarting it. `/admin/config` shows them read-only (Set or Missing, the last four characters of the key id, the region, endpoint and bucket, never the secret).
- `managed_by = 'admin'`: written write-only by admins through `set_instance_secret(key, value)`; `/admin/config` shows a password field with Replace and Clear. No framework key uses this yet.
- `secret_display` decides what `/admin/config` shows of a set value: `none`, `last4` or `full`. A secret row is a `string`, never `is_public`, and has no `default_value` (CHECK constraints).
- Your own definer functions read a secret with `metadata.get_instance_secret('<key>')`, which only the migration role can execute. Such a function must return only what it computed from the secret (a signature, a URL, a yes/no), never the secret, and never let its caller choose which key it reads.

Dumps and database backups contain secret values, so treat them as secrets. See `docs/notes/INSTANCE_SETUP_DESIGN.md` (Secret Keys).

**Framework keys** (all NULL until seeded or set):

| Key | Type | Public | Environment fallback | Effect |
|-----|------|--------|----------------------|--------|
| `app_title` | `string` | yes | `APP_TITLE` | Navbar, browser tab and page titles, settings modal, PWA install banner; `site_name` in notification emails |
| `default_theme` | `theme` | yes | `DEFAULT_THEME` | Theme for users who have not picked one (a name outside the theme list falls back to `DEFAULT_THEME`, then to `corporate`) |
| `default_locale` | `locale` | yes | `DEFAULT_LOCALE` | Language for users with no saved choice whose browser language is not supported |
| `supported_locales` | `locale_list` | yes | `SUPPORTED_LOCALES` | Languages offered in Settings; two or more also show the Translations admin page |
| `sms_configured` | `boolean` | no | `SMS_CONFIGURED` | Shows the SMS controls in Settings, My Profile and User Management |
| `matomo_enabled` | `boolean` | yes | `MATOMO_ENABLED` | Turns Matomo tracking on or off. `MATOMO_URL` and `MATOMO_SITE_ID` must still be set in the frontend environment. Read once per page load: turning it on reaches open tabs on their next reload, turning it off stops the app's tracking calls at once. |
| `stripe_publishable_key` | `string` | yes | `STRIPE_PUBLISHABLE_KEY` | Key the payment checkout gives Stripe.js. Must start with `pk_test_` or `pk_live_`, so a secret key is rejected. With no key, the Pay button shows an error instead of opening Stripe. |
| `map_default_lat` / `map_default_lng` | `number` | yes | `MAP_DEFAULT_LAT` / `MAP_DEFAULT_LNG` | Center of a new map (latitude -90 to 90, longitude -180 to 180) |
| `map_default_zoom` | `integer` | yes | `MAP_DEFAULT_ZOOM` | Zoom of a new map (0 to 22) |

A user's own theme and language always win over the instance defaults. The app fetches only these ten keys; it never loads keys you define (see "Reading values from a client" below).

**Defining your own keys.** Add a group (optional) and the key in an init script or migration. Give the key a `default_value` when it has a sensible one: the default is checked by type on INSERT, so a bad default stops the script, and it applies whenever the value is unset. Insert the key with a NULL value and set the value separately: the value's type check runs on UPDATE, not on INSERT.

```sql
INSERT INTO metadata.instance_config_groups (group_key, display_name, description, icon, sort_order)
VALUES ('org', 'Organization', 'Who runs this instance', 'business', 50)
ON CONFLICT DO NOTHING;

INSERT INTO metadata.instance_config
  (config_key, config_type, display_name, description, group_key, sort_order, is_public, default_value)
VALUES
  ('agency_name',   'string', 'Organization Name', 'Shown in emails and reports', 'org', 10, true,  'Our team'),
  ('support_email', 'string', 'Support Email',     'Where users send questions',  'org', 20, false, NULL)
ON CONFLICT DO NOTHING;

UPDATE metadata.instance_config SET config_value = 'Flint Public Works'
 WHERE config_key = 'agency_name' AND config_value IS NULL;
```

| Column | Meaning |
|--------|---------|
| `config_type` | One of `string`, `integer`, `number`, `boolean`, `json`, `theme`, `locale`, `locale_list`. Picks the input on `/admin/config` and the check on write: `integer` is a whole number, `number` a plain decimal such as `-83.04` (no exponent or hex), `boolean` is `true`/`false`, `json` must parse, `locale` looks like `en`, `prs` or `pt-BR`, `locale_list` is a comma list of locales. `string` and `theme` are stored as given. A blank value is stored as NULL. |
| `default_value` | Used while `config_value` is NULL: by `get_config()`, by notification templates and as the placeholder on `/admin/config`. Checked by `config_type` on INSERT and UPDATE. Set it in SQL; admins cannot change it over the API, and **Reset** returns to it. Framework keys cannot have one: their default comes from the environment (a CHECK constraint refuses it). |
| `is_public` | Anonymous visitors may read the row. Leave it `false` for anything only signed-in users need. |
| `group_key`, `sort_order` | Section and order on `/admin/config`. Rows without a group are listed last. |
| `display_name`, `description` | Label and help text on `/admin/config`, in English. Other locales come from `metadata.translations` (see Translating labels below). |

Admins can change only `config_value` over the API. The type, labels, `default_value` and `is_public` are changed in SQL.

**What admins see.** Defining a key is all the frontend needs: the next time an admin opens `/admin/config`, each group you added is a section with its icon, name and description, and its keys appear in `sort_order`. Keys without a group come last, under **Other**. Each key shows `display_name` as its label and `description` as help text, with the input for its `config_type`: a text box (`string`, `locale`, `locale_list`), a number box (`integer`, `number`), a toggle (`boolean`), a multi-line box (`json`) or the theme list (`theme`). A value of the wrong type shows the error next to the field and is not stored. Your keys have no environment fallback: an unset field shows its default as a `Default: <value>` placeholder (a toggle shows the default's state with a "Using the default" note), or is empty without one. **Reset** appears once a value is set, and returns the key to its default. Only `json` is multi-line, so store a postal address on one line or as JSON:

```sql
INSERT INTO metadata.instance_config
  (config_key, config_type, display_name, description, group_key, sort_order, is_public)
VALUES
  ('agency_phone',   'string', 'Main Phone Number', 'Printed on notices',             'org', 30, true),
  ('agency_address', 'json',   'Mailing Address',   'JSON with street, city and zip', 'org', 40, true)
ON CONFLICT DO NOTHING;
```

**Reading values in SQL.** `get_config(key)` returns the value as text, else the key's `default_value`, or NULL when both are unset or the key is unknown or not visible to the caller. It runs as the caller, so an anonymous request reads NULL for a key that is not public. Cast where you need another type. A key with a `default_value` needs no `COALESCE`; a framework key has no default in the table (its default lives in the environment), so supply one in SQL:

```sql
SELECT get_config('agency_name') AS signature;                       -- 'Our team' until set
SELECT COALESCE(get_config('map_default_zoom')::integer, 13) AS zoom;  -- framework key
SELECT get_config('agency_address')::jsonb ->> 'city' AS city;
```

"The caller" is the role the code runs as. Inside a `SECURITY DEFINER` function, which is how most notification triggers are written, that is the function's owner, so the function reads private keys even during an anonymous request. Set `is_public` by who will read the key directly: anonymous pages and invoker functions that serve signed-out visitors need it, and a definer function does not.

**Reading values from a client.** A custom page or app reads a key through the same function over PostgREST: `GET /rpc/get_config?p_key=agency_name` returns the value as a JSON string, the key's default while unset, and `null` when neither is set or the caller may not read the key (anonymous callers read public keys only). Prefer it to selecting from the `instance_config` view: the view returns `config_value` and `default_value` as separate columns, so you would have to apply the default yourself. Framework keys come back NULL until seeded or set, because their default lives in the frontend's environment, not in the table.

```bash
curl "$POSTGREST_URL/rpc/get_config?p_key=agency_name"                       # anonymous: public keys only
curl -H "Authorization: Bearer $TOKEN" "$POSTGREST_URL/rpc/get_config?p_key=support_email"
```

**In notification emails.** Templates read every key as `{{.Config.<key>}}`, private keys included (the worker reads the table directly, and every signed-in recipient can read every key anyway):

```handlebars
{{.Config.agency_name}}
{{if .Config.agency_phone}}Questions? Call {{.Config.agency_phone}}.{{end}}
{{or .Config.agency_name "Our team"}}
{{with .Config.agency_address}}{{.city}}{{end}}
{{if .Config.open_saturdays}}We are open Saturdays.{{end}}
```

The worker resolves a key as its database value, then its `default_value`. It does not read the frontend's environment, with one exception: `app_title` falls back to the worker's own `APP_TITLE`, then to `"Civic OS"`, so `{{.Config.app_title}}` always equals `{{.Metadata.site_name}}`. A framework key such as `sms_configured` is therefore empty in a template until it is seeded or set, even when the frontend shows a value from its environment. Give your own keys a default rather than repeating `or` in every template (keep `or` for a key with no default). A key with neither value nor default is an empty string, so `if` and `or` treat it as missing. `boolean` keys are true/false and `json` keys are parsed, so `{{if}}` works on both. Every other type is the stored text. **Guard field access on a `json` key with `with`**, as above: while the key is unset it is an empty string, and `{{.Config.agency_address.city}}` then fails the whole render instead of printing nothing. The worker reads the table through a 60-second cache, so an edit reaches new emails within a minute, without a restart.

Values are read when the email is rendered, not when the notification is created. A value that belongs to one record, or that must stay as it was at the moment of the event, goes in the data you pass to `create_notification()` instead. The template reads it as `{{.Entity.<field>}}`:

```sql
PERFORM create_notification(
    p_user_id := NEW.assigned_user_id,
    p_template_name := 'issue_created',
    p_entity_type := 'issues',
    p_entity_id := NEW.id::text,
    p_entity_data := jsonb_build_object(
        'id', NEW.id,
        'display_name', NEW.display_name,
        'office_hours', get_config('office_hours')   -- copied now; {{.Entity.office_hours}}
    )
);
```

**Writing values.** `set_instance_config(key, value)` is the API write path and is what `/admin/config` calls. It needs the `metadata.instance_config:update` permission (mapped to `admin`). It returns `{"success": true, "config_key": ..., "config_value": ...}` with the stored (normalized) value, or `{"success": false, "error": "..."}` for a missing permission, an unknown key or a value of the wrong type. An empty string or NULL clears the value.

```sql
SELECT set_instance_config('app_title', 'Pothole Tracker');
SELECT set_instance_config('app_title', NULL);   -- back to APP_TITLE
```

**Changing or removing your keys.** Do it in SQL, in a migration or init script. Changing `config_type` does not re-check the stored value or the default, because each check runs only when that column is written. Assign each to itself in the same statement to check them again: one that no longer fits stops the script, and you can then clear it first. Deleting a key makes `get_config()` return NULL, so callers that supply a default keep working. Deleting a group moves its keys to **Other**.

```sql
UPDATE metadata.instance_config
   SET config_type = 'integer', config_value = config_value, default_value = default_value
 WHERE config_key = 'staff_count';

DELETE FROM metadata.instance_config WHERE config_key = 'support_email';
```

**Seeding from the environment.** After a successful `sqitch deploy`, the migrations container copies each framework key's variable that is set (`APP_TITLE`, `DEFAULT_THEME`, `DEFAULT_LOCALE`, `SUPPORTED_LOCALES`, `SMS_CONFIGURED`, `MATOMO_ENABLED`, `MAP_DEFAULT_LAT`, `MAP_DEFAULT_LNG`, `MAP_DEFAULT_ZOOM`, `STRIPE_PUBLISHABLE_KEY`) into its key, **only where the value is NULL**. An admin's value is never overwritten, so changing a variable later and redeploying changes nothing. To make the new variable take effect, Reset the key on `/admin/config` (or set it to NULL) and run the migrations container again. Leaving it NULL is enough for the frontend, which reads its own environment, but `get_config()`, `/rpc/get_config` and notification templates then see no value. A value of the wrong type is skipped with a warning in the migrations log, and the deploy still succeeds. See `docker/migrations/README.md` for the log lines.

The migrations container only sees the variables you pass to it. `docker-compose.prod.yml` and `infrastructure/vps/docker-compose.vps.yml` pass the same ten as the frontend. `scripts/migrate-production.sh`, `scripts/setup-hosted-db.sh` and the Kubernetes manifests pass none, so they seed nothing. The frontend still falls back to its own environment, so the app looks the same, but SQL and template readers see NULL framework keys until an admin sets them.

**When changes show up.** A saved value reaches every open browser on its next navigation, with no reload, through the `schema_cache_versions` check. Notification emails pick up any changed key within 60 seconds. On a first visit the theme, language and title come from the frontend container's environment until the config request returns, so keep the environment in step with the database if you want no flash on first load.

**Translating labels (v0.80.2+).** The framework keys and groups ship translated in the core locales. For your own keys and groups, keep the English text in `display_name` and `description`, and add one row per locale to `metadata.translations` with source type `instance_config` (key `<config_key>.display_name` or `<config_key>.description`) or `instance_config_group` (key `<group_key>.display_name` or `<group_key>.description`). A locale without a row shows the English column text. Since v0.81.1 the labels are also listed at `/admin/translations` under the **Configuration** source type, with their English defaults, and untranslated keys and groups appear on its Missing tab.

```sql
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('instance_config', 'agency_name.display_name', 'es', 'Nombre de la agencia'),
('instance_config_group', 'org.display_name', 'es', 'Organización');
```

**The `/admin/config` page.** Admins (anyone with `metadata.instance_config:update`) see it in the sidebar's Admin section. Each group is a collapsible section; each field saves on its own, one second after the last keystroke (toggles and selects at once), and shows Saving, Saved or the error. An unset field's placeholder shows the inherited environment value and its variable name, and **Reset** clears the stored value. A read-only **Deployment** section lists the values only the deployer can change (favicon, PWA, map tile server). Open it with `?returnTo=/some/path` to get a **Done** button that goes back there; only same-origin paths are accepted.

### Menu Configuration (v0.81.0+)

The sidebar lists your entities as a tree of headings and entity links, stored in `metadata.menu_nodes`. The tree decides which entities appear in the sidebar, in what order, under which heading, and under what label. Since v0.83.0 it can also hold dashboards (see [Dashboards in the menu](#dashboards-in-the-menu-v0830)). Admins edit it at `/admin/menu`; integrators can seed it in SQL.

**Rules.**

- A node is a `heading` (a label with no target, which may open a dashboard), an `entity` (a link) or, since v0.83.0, a `dashboard` (a link with nothing under it). The tree is at most three levels deep, the root being level 1.
- Headings sit at the root or under a heading. Entity and dashboard nodes sit at the root, under a heading or under an entity node. Nothing sits under a dashboard node.
- An entity node's `node_key` is its table name (also its `target_key`). A heading's `node_key` is a slug matching `^[a-z][a-z0-9_]*$`, and a heading needs a `display_name`.
- Each entity has at most one node. The target must be a table in the `public` schema or a view registered in `metadata.entities` (virtual entities qualify). Junction tables are never listed.
- `is_hidden = TRUE` hides the node and everything under it. A hidden entity is not offered again as "unplaced".
- An entity with no node still appears at the root, after every root node, ordered among the other unplaced entities by its `sort_order` and then its table name. A new table shows up at the end of the menu without any menu SQL; place it when you want it elsewhere.
- Siblings order by `sort_order` (NULL counts as 0) and then `node_key`.
- A node may name the roles that see it (v0.103.0). A node that names none follows its parent, and a root node that names none shows to everyone. See [Menu nodes by role](#menu-nodes-by-role-v01030).
- A node whose target is no longer listable (the table was dropped, or it is a junction table) is dropped and its children take its place. A heading with no visible entry under it disappears.
- Label: the node's `display_name`, else the entity's display name. `collapsed_by_default` starts a heading or parent entity closed. The branch that holds the current page is always open, and each user's open and closed choices persist in the browser (`localStorage` key `civic-os.menu.open`).
- A root heading renders as a section title like the sidebar's About and Admin, with its entries at the root indent. Root entities that follow a heading (usually the unplaced ones), or every root entity when there is no heading, sit under a **Data** title, so they never read as part of the heading above. Root entities placed before the first heading show untitled, under Home. Data, About and Admin collapse like headings, start open, and stay open while they hold the current page.
- The database enforces the structural rules with a trigger on `metadata.menu_nodes`, so SQL that breaks them fails with a check violation.

**Who sees what (v0.81.2).** Row-level security on `metadata.menu_nodes` filters `schema_menu_nodes` per caller, by the rules the sidebar applies, so a user never receives a hidden node, or a label or table name for a table they cannot read:

- Admins, holders of `metadata.menu_nodes:update` and holders of `metadata.translations:update` read every node with its stored parent. The editor and Translation Admin need the hidden ones.
- Everyone else, anonymous users included, gets only the nodes their sidebar shows. A hidden node and its subtree are left out, a node limited to roles the caller does not hold counts as hidden (v0.103.0), and so is an entity node whose table the caller cannot read (it is not in their `schema_entities`); its children are returned with the nearest kept ancestor as `parent_node_key`. A heading with no visible entry under it is left out.
- One exception keeps hidden entities hidden: an entity node inside a hidden subtree whose table the caller can read is returned as a stub (`node_key`, `node_kind`, `target_key`, `is_hidden = true`, every other column NULL). Without it the sidebar would treat the entity as unplaced and list it at the root. The stub names only a table the caller already sees in `schema_entities`.

#### Dashboards in the menu (v0.83.0)

A dashboard can sit in the sidebar next to the entities it belongs to, in two ways:

- **A dashboard node** links to one dashboard. Its `node_kind` is `dashboard`, its `dashboard_id` is the dashboard, its `node_key` is `dashboard:<id>` (for example `dashboard:7`), and it has no `target_key`. It sits wherever an entity node may: at the root, under a heading, or under an entity node (a dashboard about that entity's records). Nothing nests under it. Its label is the node's `display_name`, else the dashboard's translated title.
- **A heading may open a dashboard**: set its `dashboard_id`. The heading's title becomes a link to the dashboard and the chevron beside it opens and closes the section, so a module heading can lead to the module's landing page. Headings keep their own `display_name` (always required), never the dashboard title.

A dashboard has one place in the menu: one dashboard node or one heading link (a `UNIQUE` constraint). Dashboards without a node are not in the menu at all; unlike entities, they are never listed as unplaced.

**Who sees it.** A dashboard node shows, and a heading's title links, only for callers who can see the dashboard under the dashboard visibility rule (admin, the creator, `is_public`, or a `dashboard_roles` row for one of their roles; see [Dashboard System](#dashboard-system)). For everyone else the dashboard node is left out, and a linked heading stays as a plain heading when it has entries under it, or disappears when its link was all it had. `schema_menu_nodes` returns the dashboard's translated title as `dashboard_display_name`, which is NULL when the caller cannot see it, so a heading's label is the only text a caller ever gets about a dashboard they cannot open. Entity nodes show regardless of permission, unless they or a node above them are [limited to roles](#menu-nodes-by-role-v01030).

**Placement is not access, and not listing.** Putting a dashboard in the menu changes neither who can open it nor whether the navbar's dashboard selector lists it (`show_in_selector`, v0.82.0): a dashboard can be in the menu, the selector, both or neither. To keep a dashboard from some people, use `is_public = false` and `dashboard_roles`.

**Deleting a dashboard** deletes its dashboard node and clears a heading's link (the heading and everything under it stay). Changes to a placed dashboard's title, `is_public`, `created_by` or role rows move the menu's cache version, so open browsers refetch the menu on their next navigation. The sidebar also refetches it when an admin starts or stops impersonating, and on login and logout.

```sql
-- The module heading opens the staff dashboard; the borrower dashboard sits under it
UPDATE metadata.menu_nodes n
SET dashboard_id = d.id
FROM metadata.dashboards d
WHERE d.dashboard_key = 'lending_staff' AND n.node_key = 'tool_lending';

INSERT INTO metadata.menu_nodes (node_key, node_kind, dashboard_id, parent_node_key, sort_order)
SELECT 'dashboard:' || d.id, 'dashboard', d.id, 'tool_lending', 40
FROM metadata.dashboards d WHERE d.dashboard_key = 'borrower_home'
ON CONFLICT (node_key) DO UPDATE SET parent_node_key = EXCLUDED.parent_node_key, sort_order = EXCLUDED.sort_order;
```

Dashboard ids differ between instances, so install scripts find the dashboard by its `dashboard_key` (v0.104.0; see Dashboard keys under [Dashboard System](#dashboard-system)). `examples/neighborhood-hub/init-scripts/52_neh_dashboard_keys.sql` is a working example. A dashboard node's label override translates like any node label, under `menu_node` and `dashboard:<id>.display_name`.

#### Menu nodes by role (v0.103.0)

Any node, a heading, an entity or a dashboard, can name the roles that see it. Set them at `/admin/menu` (**Visible to** on the row) or in install SQL:

```sql
-- Only managers and editors see the Operations heading and everything under it
SELECT set_menu_node_roles('operations', '{manager,editor}');

-- One entry under it, for managers only
SELECT set_menu_node_roles('work_orders', '{manager}');

-- Remove the limit: the node follows its parent again, or shows to everyone at the root
SELECT set_menu_node_roles('work_orders', NULL);
```

- **Roles pass down.** A node that names no roles takes its parent's. Set the roles once on a heading and everything under it follows, at any depth.
- **A node's own roles only narrow.** The caller must pass every limit from the root down to the node, so a child can never show to someone its heading leaves out. A caller with several roles may pass each limit with a different one.
- **A denied node takes its branch with it**, exactly as `is_hidden` does. Its entities are not listed again as unplaced.
- **Admins see every node**, whatever it names. `set_menu_node_roles('operations', '{}')` names nobody and so leaves a node to admins only.
- **Any role works**, including `anonymous`, `user` and derived roles. An unknown role key fails with `22023`, a missing node with `P0002`, and a caller without `metadata.menu_nodes:update` (or admin) with `42501`. The deployment role may call it from install scripts.
- **Deleting a role** removes it from every node. A node that loses its last role stays limited and shows to admins only; it never opens up to everyone.

**This is navigation, not access control.** A limited node leaves the sidebar; the page behind it still opens by its URL for anyone whose grants and row-level security allow it. Protect records with permissions and policies, and dashboards with `is_public` and `dashboard_roles`. Limiting a dashboard's node does not change who can open the dashboard, and naming a role on it does not let that role see a dashboard it otherwise cannot.

Roles live in `metadata.menu_node_roles`, with foreign keys to the node and to `metadata.roles`. Because of the first, a script that clears the tree with a plain `TRUNCATE metadata.menu_nodes` now needs `CASCADE`; a `DELETE` needs no change. `schema_menu_nodes` returns `visible_to_roles` (the roles the node names itself, NULL when it names none) to callers who read the whole tree, and `role_visible` for the caller. `examples/mottpark/init-scripts/37_mpra_menu_roles.sql` is a working example.

**Seeding the tree.** Seed the tree from migrations and init scripts, which run as a database role and are not subject to the policies. The `metadata` schema is not exposed by PostgREST, so API callers change the menu only through `save_menu_tree()`. Insert parents before children.

```sql
-- A heading, with two entities under it
INSERT INTO metadata.menu_nodes (node_key, node_kind, display_name, icon, sort_order)
VALUES ('operations', 'heading', 'Operations', 'engineering', 20);

INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, parent_node_key, sort_order)
VALUES ('work_orders', 'entity', 'work_orders', 'operations', 10),
       ('inspections', 'entity', 'inspections', 'operations', 20);

-- An entity nested under another entity (a sub-list under its parent)
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, parent_node_key, sort_order)
VALUES ('work_order_notes', 'entity', 'work_order_notes', 'work_orders', 10);

-- Hide an entity from the sidebar (its pages still work)
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, is_hidden)
VALUES ('audit_log', 'entity', 'audit_log', TRUE)
ON CONFLICT (node_key) DO UPDATE SET is_hidden = TRUE;

-- A label that differs from the entity's display name, with a translation
UPDATE metadata.menu_nodes SET display_name = 'Field Visits' WHERE node_key = 'inspections';

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('menu_node', 'operations.display_name', 'es', 'Operaciones'),
('menu_node', 'inspections.display_name', 'es', 'Visitas de campo');
```

Every example ships a layout script to copy from (`examples/<example>/init-scripts/*menu_layout.sql`); `docs/EXAMPLES.md` (Menu Layouts) lists what each one demonstrates.

Menu labels translate through source type `menu_node` and key `<node_key>.display_name`. A node with no `display_name` uses the entity's name, which translates through its own `entity` key. Translation Admin picks up nodes that have a `display_name` as source type `menu_node`.

**The `/admin/menu` page** (admins, and since v0.81.2 any role granted `metadata.menu_nodes:update` on the Permissions page; linked from Entity Management and the sidebar's Admin section). The editor works on a draft and changes nothing for users until you press **Save menu**; **Discard changes** returns to the saved tree.

- Drag rows to reorder or nest them, or use the Move up, Move down, Indent and Outdent buttons. Keyboard moves are announced to screen readers.
- Each row has a label, icon and Collapsed by default, and an eye button that hides or shows it. A hidden row shrinks to one line (dimmed name, a Hidden badge and the row buttons). An entity row's label placeholder is the entity's display name; the editor edits the untranslated base label, so use the translations table (or Translation Admin) for other locales.
- A **Not shown** badge marks an entity row the sidebar leaves out for you: a junction table, a table you cannot read (it still shows to users who can), or a table or view that no longer exists. These rows never block saving.
- **Not in the menu** lists tables and views that have no row. They show at the root until placed; **Add to menu** places one. Removing a row from the tree returns it there.
- **Dashboards not in the menu** (v0.83.0) lists the dashboards you can see that have no row, listed in the selector or not. **Add to menu** appends a dashboard node at the root; move or indent it from there (it cannot take children). A heading's **Opens dashboard** select links the heading to one of them; choosing None returns the dashboard to the list. A dashboard row or link to a dashboard you cannot see (a non-admin menu editor) gets the **Not shown** badge and is saved back unchanged.
- **Visible to** (v0.103.0) opens a role list on the row: **Everyone** (or **Same as** the parent), or **Only these roles**. A limited row carries a badge naming its roles, and the list warns when a row and its parent have no role in common, since then only admins or someone holding a role from each see it. If the roles cannot be loaded, the page says so and offers a retry.
- **Add a heading** creates a root heading whose key is a slug of its label. The key never changes after that, so renaming the label later keeps its translations.
- A live preview shows the menu as users will see it. **Preview as** (v0.103.0) shows it for one role; a user holding several roles sees the entries of all of them, and the preview can list an entity the role has no database grant on, which their sidebar leaves out. Structural problems (depth, a heading under an entity, duplicates) are reported before save.
- Saving calls `save_menu_tree(p_nodes jsonb, p_expected_version timestamptz DEFAULT NULL)`, which replaces the whole tree in one transaction. It requires `is_admin()` or `metadata.menu_nodes:update` (error `42501` otherwise) and runs as the caller, so the table's write policies apply too. A stored entity node whose table or view has since been dropped (or the view unregistered) is skipped and its children move up to its parent, so a dropped table never makes the menu unsaveable; the result lists the skipped keys in `skipped`, and the editor reloads to show the stored tree. Since v0.103.0 a node may carry `visible_to_roles`: an array of role keys limits it (`[]` means admins only), `null` removes the limit, and leaving the key out keeps the roles already stored, so a script or an app from before v0.103.0 never clears them. An unknown role fails with `22023`. A new node with a bad target is still rejected. The result is `{nodes, skipped, menu_version}`.
- **Stale saves are rejected (v0.81.2).** The editor sends the menu version it loaded (the `menu` row of `schema_cache_versions`) as `p_expected_version`. If someone saved since, the call fails with code `PT409` (HTTP 409) and a hint naming the stored version, and the editor shows "Someone changed the menu since you opened it" with a **Reload** button beside Discard; Reload replaces the draft with the stored tree. Concurrent saves queue on a lock rather than fail. A script that passes no version (or `NULL`) is not checked and overwrites the tree, as in v0.81.0.

Open browsers pick up a saved menu on their next navigation. Menu edits refresh only the menu, not the entity schema.

**Ordering and `sort_order`.** `metadata.entities.sort_order` still means the default entity order: it orders the Detail page's related sections, the MCP server's entity list, and entities that have no menu node. Sidebar order comes from `metadata.menu_nodes.sort_order` for placed entities.

**If the menu cannot load.** The sidebar shows Home, a notice and a Retry button. It never falls back to a flat entity list, because that would show entities the menu hides.

**Upgrading from `show_in_sidebar` (v0.81.0).** The `metadata.entities.show_in_sidebar` column and the `p_show_in_sidebar` parameter of `upsert_entity_metadata()` are gone, and `schema_entities` no longer returns the column. The migration creates a hidden root entity node for each entity that had `show_in_sidebar = FALSE`. Visible entities get no node, so they show after the (empty) root in their `sort_order`, and an upgraded instance looks the same as before and the same as a fresh install. Install scripts that wrote the column or passed the parameter fail after the upgrade. Replace a `show_in_sidebar = FALSE` with a hidden node:

```sql
INSERT INTO metadata.menu_nodes (node_key, node_kind, target_key, sort_order, is_hidden)
VALUES ('my_table', 'entity', 'my_table', 10, TRUE)
ON CONFLICT (node_key) DO UPDATE SET is_hidden = TRUE;
```

Drop `p_show_in_sidebar` from `upsert_entity_metadata()` calls (the function now takes 16 parameters; named-argument calls just remove the argument). A script that sets `show_in_sidebar = TRUE` needs nothing: entities without a node already show. `add_guided_form_step()` hides step tables with a hidden node. Entities registered after the migration have no node until you place or hide them.

**Rolling back v0.103.0** drops the roles set on menu nodes, so limited nodes show to everyone again; hide them first if that matters. The tree itself is untouched.

**Rolling back v0.83.0** deletes dashboard nodes and clears heading links; the rest of the tree is untouched.

**Rolling back.** Reverting the v0.81.0 migration restores `show_in_sidebar` and writes a flat `sort_order` (position times 10, in the menu's top-to-bottom order). An entity is hidden if its node or any ancestor was hidden. Headings, nesting, labels, icons, collapsed flags and menu translations are lost, so export `schema_menu_nodes` first if you want them back.

Not yet: custom-page nodes, per-role menus (dashboard nodes are the only per-caller filter on leaves), and a grouping hint for the MCP server (it addresses entities by name and ignores the menu). See `docs/notes/MENU_CONFIGURATION_DESIGN.md` for the design.

### Generated Types for Custom Apps

Teams building a custom frontend on an instance can generate a typed `Database` interface (row, insert, embedded and relation shapes, action parameters, status keys) with the `@civic-os/cli` package: `civic-os gen types --url <api> --token <admin jwt> --out <file>`. The typed client verifies the generated schema hash against the instance once at startup. Installation, the typed query API, mismatch policies and regeneration are in `docs/development/SDK_PACKAGES.md`.

---

## Database Patterns

### Custom Domains

Create custom PostgreSQL domains for property types to enable automatic UI generation.

**Existing Domains** (included in Civic OS):
- `hex_color` - RGB color values (#RRGGBB)
- `email_address` - Email validation
- `phone_number` - US phone numbers (10 digits)
- `time_slot` - Timestamp ranges (wrapper for tstzrange)
- `markdown` - Rich text with CommonMark formatting (v0.70.0+). See detailed guide below.

#### Markdown Domain (v0.70.0+)

The `markdown` domain stores CommonMark-formatted text and provides automatic WYSIWYG editing and rich rendering across the frontend and email notifications.

**Creating a Markdown Column**:

```sql
-- Add a rich-text column to any entity
ALTER TABLE articles ADD COLUMN body markdown;

-- That's it — the frontend auto-detects the domain and renders appropriately
```

The `markdown` domain is `CREATE DOMAIN markdown AS TEXT` — it's just text with a semantic label that Civic OS's `schema_properties` VIEW resolves via `udt_name`. No special VIEW or metadata configuration is needed.

**Display Behavior**:

On Detail and List pages, markdown content renders as formatted HTML via `ngx-markdown` (the same library used for Static Text Blocks and Entity Notes). Headings, bold, italic, links, code blocks, lists, and tables all render correctly.

**Edit Behavior**:

On Create and Edit pages, markdown columns present a **TipTap WYSIWYG editor** with a toolbar offering:
- Bold, italic, strikethrough
- Headings (H1–H3)
- Bullet and ordered lists
- Code blocks and blockquotes
- Links (with auto-detection)

The editor is lazy-loaded via `@defer` — the TipTap bundle (~150KB gzipped) only downloads when a user actually opens a form with a markdown column.

**Email Template Usage**:

In Go notification templates, use the `markdown` template function to render markdown content as HTML:

```
{{ markdown .Entity.body }}
```

This converts the stored CommonMark into HTML via `goldmark` in the Go worker, allowing newsletter bodies or notification content to include rich formatting. Without the `markdown` function, the raw markdown source text would appear in emails.

**Import/Export**:

Markdown columns import and export as plain text in Excel files — identical to `TextLong`. The raw markdown string is the stored value.

**Rendering Consistency Note**:

Three different CommonMark parsers are used across contexts:

| Context | Library |
|---------|---------|
| Browser display | `ngx-markdown` (marked.js) |
| Browser edit | `@tiptap/markdown` (markdown-it) |
| Email (Go worker) | `goldmark` |

All three are CommonMark-compliant. Stick to standard CommonMark syntax to ensure consistent rendering across all contexts. Avoid parser-specific extensions (e.g., GitHub-flavored markdown tables work in most parsers but are not part of the core CommonMark spec).

See `docs/notes/MARKDOWN_TYPE_DESIGN.md` for full architecture details including TipTap library rationale, ControlValueAccessor pattern, and zone isolation.

**Creating Custom Domains**:
```sql
-- Example: US ZIP code domain
CREATE DOMAIN zip_code AS VARCHAR(10)
  CHECK (VALUE ~ '^\d{5}(-\d{4})?$');

-- Example: Percentage domain
CREATE DOMAIN percentage AS NUMERIC(5,2)
  CHECK (VALUE >= 0 AND VALUE <= 100);
```

**Frontend Integration** (requires code changes):
1. Add new type to `EntityPropertyType` enum in `src/app/interfaces/entity.ts`
2. Update `SchemaService.getPropertyType()` to detect domain via `udt_name`
3. Add rendering logic to `DisplayPropertyComponent`
4. Add input control to `EditPropertyComponent`

---

### Junction Tables (Many-to-Many)

Civic OS automatically detects junction tables and renders many-to-many relationships on Detail pages.

**Requirements**:
1. **Composite Primary Key** (NOT surrogate id)
2. **Two Foreign Keys** to related entities
3. **Indexes on Both FKs** (required for inverse relationships)
4. **ON DELETE CASCADE** (optional, for automatic cleanup)

**Example**:
```sql
CREATE TABLE issue_tags (
  issue_id BIGINT NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
  tag_id INT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (issue_id, tag_id)  -- Composite key prevents duplicates
);

-- REQUIRED: Index both FKs for performance
CREATE INDEX idx_issue_tags_issue_id ON issue_tags(issue_id);
CREATE INDEX idx_issue_tags_tag_id ON issue_tags(tag_id);
```

**Why Composite Keys**: Prevents duplicate relationships (e.g., adding same tag to issue twice). Surrogate IDs allow duplicates, breaking the M:M contract.

**UI Behavior**:
- Detail pages show M:M editor component with checkboxes
- Changes saved immediately (not on form submit)
- Users need CREATE and DELETE permissions on junction table

See `docs/notes/MANY_TO_MANY_DESIGN.md` for implementation details.

---

### Options Source RPC (v0.44.0)

Override how FK dropdowns and M:M editors load their option lists using a custom PostgreSQL RPC. Enables filtered options, cascading dropdowns, and context-dependent selections.

**RPC Signature** - All options source RPCs must accept these parameters:

```sql
CREATE FUNCTION my_options_rpc(p_id TEXT, p_depends_on JSONB DEFAULT '{}')
RETURNS TABLE (id INT, display_name TEXT)
LANGUAGE SQL STABLE AS $$ ... $$;
```

| Parameter | Type | Description |
|---|---|---|
| `p_id` | TEXT | Entity ID being edited (NULL on Create pages) |
| `p_depends_on` | JSONB | Current values of dependency form fields (from `depends_on_columns`) |

**Return shape**: Must return `id` (INT or TEXT) and `display_name` (TEXT). Optionally include `color` (TEXT) for M:M editors with colored badges.

**Configuration** - Set on `metadata.properties`:

```sql
-- Simple filtered FK: show only approved borrowers
INSERT INTO metadata.properties (table_name, column_name, options_source_rpc)
VALUES ('reservations', 'borrower_id', 'get_eligible_borrowers')
ON CONFLICT (table_name, column_name) DO UPDATE
  SET options_source_rpc = EXCLUDED.options_source_rpc;

-- Cascading FK: category → tool type (tool_type_id depends on category_id)
INSERT INTO metadata.properties (table_name, column_name, options_source_rpc, depends_on_columns)
VALUES ('reservations', 'tool_type_id', 'get_tool_types_by_category', '{category_id}')
ON CONFLICT (table_name, column_name) DO UPDATE
  SET options_source_rpc = EXCLUDED.options_source_rpc,
      depends_on_columns = EXCLUDED.depends_on_columns;

-- Filtered M:M: show only eligible parcels on projects
-- table_name = parent entity, column_name = {junction_table}_m2m (synthetic column)
INSERT INTO metadata.properties (table_name, column_name, options_source_rpc)
VALUES ('projects', 'project_parcels_m2m', 'get_eligible_parcels')
ON CONFLICT (table_name, column_name) DO UPDATE
  SET options_source_rpc = EXCLUDED.options_source_rpc;
```

**Example RPCs**:

```sql
-- Filtered FK: only approved borrowers
CREATE FUNCTION get_eligible_borrowers(p_id TEXT, p_depends_on JSONB DEFAULT '{}')
RETURNS TABLE (id INT, display_name TEXT)
LANGUAGE SQL STABLE AS $$
  SELECT b.id, b.display_name FROM borrowers b
  JOIN metadata.statuses s ON b.status_id = s.id
  WHERE s.status_key = 'approved'
  ORDER BY b.display_name;
$$;
GRANT EXECUTE ON FUNCTION get_eligible_borrowers TO authenticated;

-- Cascading FK: filter tool types by selected category
CREATE FUNCTION get_tool_types_by_category(p_id TEXT, p_depends_on JSONB DEFAULT '{}')
RETURNS TABLE (id INT, display_name TEXT)
LANGUAGE SQL STABLE AS $$
  SELECT tt.id, tt.display_name FROM tool_types tt
  WHERE (p_depends_on->>'category_id') IS NULL
     OR tt.category_id = (p_depends_on->>'category_id')::INT
  ORDER BY tt.display_name;
$$;
GRANT EXECUTE ON FUNCTION get_tool_types_by_category TO authenticated;

-- M:M with colored badges: eligible parcels
CREATE FUNCTION get_eligible_parcels(p_id TEXT, p_depends_on JSONB DEFAULT '{}')
RETURNS TABLE (id INT, display_name TEXT, color TEXT)
LANGUAGE SQL STABLE AS $$
  SELECT p.id, p.display_name,
         CASE p.eligibility WHEN 'good' THEN '#22c55e' ELSE '#f59e0b' END
  FROM parcels p
  WHERE p.eligibility IN ('good', 'few_issues')
  ORDER BY p.display_name;
$$;
GRANT EXECUTE ON FUNCTION get_eligible_parcels TO authenticated;
```

**Frontend Behavior**:
- **FK dropdowns**: When `options_source_rpc` is set, `EditPropertyComponent` calls the RPC instead of querying the related table. If `depends_on_columns` is configured, changing a dependency field re-fetches options (debounced 300ms). Stale selections are cleared automatically.
- **M:M editors**: When `options_source_rpc` is set, `ManyToManyEditorComponent` calls the RPC for available options. After add/remove mutations, options are re-fetched to reflect updated availability.
- **Create pages**: `p_id` is NULL since the entity doesn't exist yet. Cascading dropdowns still work via `p_depends_on`.

**Important Notes**:
- RPCs must be `STABLE` (not `VOLATILE`) for PostgREST to allow GET-style caching
- Grant `EXECUTE` to `authenticated` (and `web_anon` if needed for anonymous access)
- The RPC is called via PostgREST's `/rpc/function_name` endpoint
- See `docs/notes/OPTIONS_SOURCE_RPC_DESIGN.md` for full architecture details

---

### FK Search Modal (v0.45.0)

Replace native `<select>` dropdowns with a searchable modal for FK fields with many options. The modal provides search, sort, filter, and pagination - a mini List page inside a dialog.

**When to use**: Native `<select>` elements become unusable at scale (50+ options). The FK search modal provides a rich browsing experience with the same capabilities as the List page.

**Configuration** - Set `fk_search_modal = true` on `metadata.properties`:

```sql
-- Basic FK search modal: render borrower_id as searchable modal
INSERT INTO metadata.properties (table_name, column_name, join_table, fk_search_modal)
VALUES ('tool_reservations', 'borrower_id', 'borrowers', true)
ON CONFLICT (table_name, column_name) DO UPDATE
  SET join_table = EXCLUDED.join_table,
      fk_search_modal = EXCLUDED.fk_search_modal;
```

**Requirements**:
- `join_table` must be set (tells the modal which entity to query)
- A CHECK constraint (`fk_search_modal_requires_fk`) enforces this - you cannot set `fk_search_modal = true` without `join_table` (or a `_m2m` column name)
- For auto-detected FKs that don't have a `metadata.properties` row, you must create one with `join_table` to use the search modal

**Compatibility with Options Source RPC**: Both features can be used together. When `options_source_rpc` and `fk_search_modal` are both set, the RPC filters the available options and the modal provides rich UI with client-side search within the filtered set:

```sql
-- Combined: RPC filters to approved borrowers, modal provides search UI
INSERT INTO metadata.properties
  (table_name, column_name, join_table, options_source_rpc, fk_search_modal)
VALUES
  ('tool_reservations', 'borrower_id', 'borrowers', 'get_eligible_borrowers', true)
ON CONFLICT (table_name, column_name) DO UPDATE
  SET join_table = EXCLUDED.join_table,
      options_source_rpc = EXCLUDED.options_source_rpc,
      fk_search_modal = EXCLUDED.fk_search_modal;
```

**Two data modes** - The modal adapts its behavior based on configuration:

| Mode | When | Search | Sort | Filter | Pagination |
|------|------|--------|------|--------|------------|
| **Table mode** | `fk_search_modal` only | Server-side (PostgREST full-text) | Server-side | FilterBar with entity properties | Server-side |
| **RPC mode** | `fk_search_modal` + `options_source_rpc` | Client-side (text match) | Client-side (alphabetical) | Hidden (no property metadata) | Client-side |

**Frontend behavior**:
- **Create pages**: Borrower field shows a button with "Select..." and a search icon instead of a `<select>` dropdown. Clicking opens the modal.
- **Edit pages**: Button shows the current value's display name (resolved via a lookup query). Opening the modal pre-highlights the current selection.
- **Selection model**: Click a row to highlight it (radio-button style), then click Confirm to apply. This enables an "inspect before choosing" workflow.
- **Nullable fields**: A Clear button (warning style) appears in the footer to set the FK to null.
- **Query param pre-fill**: When Create pages pre-fill FK fields via URL query parameters (e.g., `/create/tool_reservations?borrower_id=5`), the display name is automatically resolved.

**Important Notes**:
- Table mode requires `search_fields` on the target entity for the search input to appear. Without it, users can still sort, filter, and paginate.
- The modal reuses existing infrastructure: `SchemaService`, `DataService.getDataPaginated()`, `FilterBarComponent`, `PaginationComponent`, and `DisplayPropertyComponent`.
- See `docs/notes/FK_SEARCH_MODAL_DESIGN.md` for architecture details.

---

### M:M Search Modal (v0.46.0)

The FK search modal's multi-select mode provides a split-panel interface for M:M relationships with large option sets. Left panel for browsing/searching, right panel showing selected items as chips.

**Configuration** - Set `fk_search_modal = true` on the synthetic M:M column:

```sql
-- Enable search modal on M:M (uses split panel with checkboxes + chip list)
INSERT INTO metadata.properties (table_name, column_name, fk_search_modal)
VALUES ('projects', 'project_parcels_m2m', true)
ON CONFLICT (table_name, column_name) DO UPDATE
  SET fk_search_modal = EXCLUDED.fk_search_modal;
```

**Behavior**:
- **Detail page (default position)**: "Browse & Select" button replaces the checkbox list. Apply executes mutations immediately.
- **Checkboxes**: Multi-select via checkboxes (not radio buttons). Checked state persists across search queries and pagination.
- **Right panel**: Shows all selected items as chips with X buttons. Removing a chip unchecks the corresponding row.
- **Apply button**: Shows diff summary - e.g., "Apply (2 added, 1 removed)". Disabled when no changes.
- **RPC filtering**: When `options_source_rpc` is also set, the modal filters to eligible options only.

**Compatibility**: Works alongside `options_source_rpc` (v0.44.0). The RPC filters the available options; the modal provides the rich multi-select UI within that filtered set.

---

### Inline M:M Positioning (v0.46.0)

By default, M:M relationships render in a bottom card on Detail pages. Setting `show_inline = true` moves them into the property grid at their `sort_order` position.

**Configuration**:

```sql
-- Inline M:M with search modal (recommended combination)
INSERT INTO metadata.properties
  (table_name, column_name, fk_search_modal, show_inline)
VALUES
  ('projects', 'project_parcels_m2m', true, true)
ON CONFLICT (table_name, column_name) DO UPDATE
  SET fk_search_modal = EXCLUDED.fk_search_modal,
      show_inline = EXCLUDED.show_inline;
```

**Behavior by page type**:

| Page | Rendering | Save model |
|------|-----------|------------|
| **Detail** | Read-only chips in property grid (clickable links to related entity) | N/A |
| **Edit** | Chips with "Change {name}" button, pending state (green dashed = added, strikethrough = removed) | Buffered - entity PATCH fires first, then M:M mutations. Progress shown in success modal. |
| **Create** | Empty state with "Change {name}" button | Buffered - entity POST captures new ID, then M:M mutations execute. |

**Constraint**: A database constraint (`show_inline_requires_m2m`) prevents setting `show_inline = true` on non-M:M columns.

**Metadata bridge**: M:M columns are synthetic (not in `information_schema.columns`), so their metadata flags are loaded from the `schema_m2m_properties` VIEW. This VIEW is automatically created by the v0.46.0 migration and queried once by `SchemaService` during property enrichment.

- See `docs/notes/FK_SEARCH_MODAL_DESIGN.md` (M:M Search Modal Design section) for architecture details.

---

### Computed Column Filters (v0.53.0)

When `options_source_rpc` returns a large result set (e.g., 50,000 eligible parcels out of 70,000 total), the FK search modal can't embed all IDs in the URL (`?id=in.(1,2,...,50000)` exceeds HTTP limits). `options_filter_column` solves this by pushing the filter to the server.

**How it works**: The modal adds `?{column}=is.true` to its query — a simple WHERE clause that scales to any dataset size. The column can be:
- **A stored boolean column** on the table (simplest; indexed natively)
- **A PostgREST computed column** — a `STABLE` function accepting the row type (e.g., `is_eligible(parcels) RETURNS boolean`), evaluated server-side per row
- **Any column PostgREST can filter on** — including columns exposed by VIEWs or `RETURNS TABLE` RPCs

The most common pattern is a computed column function, which keeps the base table clean while enabling complex filtering logic.

**Configuration**:

```sql
-- 1. Create a computed boolean function on the target table
CREATE FUNCTION is_eligible(parcels) RETURNS boolean
LANGUAGE SQL STABLE AS $$
  SELECT $1.eligibility IN (
    SELECT id FROM metadata.categories
    WHERE entity_type = 'parcel_eligibility'
    AND category_key IN ('good', 'few_issues')
  )
$$;

-- 2. Configure the property to use it
UPDATE metadata.properties
SET options_filter_column = 'is_eligible'
WHERE table_name = 'tool_reservation_work_site'
  AND column_name = 'work_site_parcels_m2m';
```

**Result**: The modal queries `GET /parcels?is_eligible=is.true&order=display_name.asc` with full pagination, search, sort, and filter capabilities.

**When to use each filtering mechanism**:

| `options_filter_column` | `options_source_rpc` | `fk_search_modal` | Behavior |
|---|---|---|---|
| set | — | true | Modal adds `?{col}=is.true`. No ID pre-fetch. Scales to any size. |
| — | set | true | Fetch IDs, `in(...)` filter. For small dynamic sets with `depends_on_columns`. |
| set | set | true | Both applied: server-side filter + client-side ID filter (layered). |
| — | set | false | Populate dropdown options. Unchanged. |

**Choosing the right mechanism**:

- **`options_filter_column`**: Filter depends only on the candidate row's own data and/or JWT session context. Good for: "Show only eligible parcels" (row-level), "Staff see all; borrowers see only themselves" (JWT). Cannot access form field values.
- **`options_source_rpc`**: Filter depends on the entity being edited (`p_id`) or other form field values (`p_depends_on`). Good for: "Show tools available during THIS time slot" (form-context). Limited to small/medium result sets (URL length).
- **Both (layered)**: Server narrows to eligible candidates (70k → 50k), RPC refines by form context (50k → 200 in selected ward). The 200-ID `in(...)` is well within URL limits.

**Column requirements**:

The value of `options_filter_column` must name a column (real or computed) that PostgREST can filter with `=is.true`. Three patterns are supported:

1. **Stored boolean column** — simplest, indexable, fastest:
   ```sql
   ALTER TABLE parcels ADD COLUMN is_eligible BOOLEAN
     GENERATED ALWAYS AS (eligibility IN (SELECT id FROM ...)) STORED;
   CREATE INDEX idx_parcels_is_eligible ON parcels(is_eligible) WHERE is_eligible;
   ```

2. **PostgREST computed column function** (most flexible):
   ```sql
   -- Function must: accept the row type, return boolean, be STABLE
   CREATE FUNCTION is_eligible(parcels) RETURNS boolean
   LANGUAGE SQL STABLE AS $$ ... $$;
   ```
   - Can access JWT claims via `current_user_id()`, `get_user_roles()` for role-dependent filtering
   - For performance, create indexes on columns used in the function body

3. **VIEW column** — if the FK target is a VIEW, any boolean column in the VIEW definition works

All three are treated identically by the frontend — it just appends `?{column}=is.true` to the query.

See `docs/notes/OPTIONS_SOURCE_RPC_DESIGN.md` (Computed Column Filters section) for architecture details.

---

### Indexes & Performance

**Critical Indexes**:

1. **Foreign Key Indexes** (NOT auto-created by PostgreSQL):
   ```sql
   CREATE INDEX idx_issues_status_id ON issues(status_id);
   CREATE INDEX idx_issues_assigned_to ON issues(assigned_to);
   ```
   Required for: Inverse relationships, JOIN performance, cascading deletes

2. **GIST Indexes** (for geometry and ranges):
   ```sql
   CREATE INDEX idx_issues_location ON issues USING GIST(location);
   CREATE INDEX idx_reservations_time_slot ON reservations USING GIST(time_slot);
   ```
   Required for: Map queries, time_slot overlap checks, spatial searches

3. **GIN Indexes** (for full-text search):
   ```sql
   CREATE INDEX idx_issues_text_search ON issues USING GIN(civic_os_text_search);
   ```
   Required for: Full-text search performance

4. **Default sort index** (large tables): List pages show rows alphabetically by `display_name`, with `id` as a tie-breaker, until the user picks a sort. On tables of roughly 100k rows or more, add a matching index; without it PostgreSQL reads and sorts every matching row to produce each page:
   ```sql
   CREATE INDEX ON issues (display_name, id);
   ```
   An entity with only one of the two columns orders by that column; one with neither is not ordered.

**Index Maintenance**:
```sql
-- Reindex after major data changes
REINDEX INDEX idx_issues_text_search;

-- Analyze tables for query planner
ANALYZE issues;
```

---

### Row Level Security Policies

Use RLS to enforce data access controls at the database level (defense in depth).

#### Best Practice: Granular CRUD Policies

**Every table should have separate policies for SELECT, INSERT, UPDATE, and DELETE** that use `has_permission()`. This enables the Permissions UI (`/permissions`) to control access without modifying RLS policies.

```sql
-- Enable RLS
ALTER TABLE my_table ENABLE ROW LEVEL SECURITY;

-- SELECT: Users with read permission
CREATE POLICY "my_table: authorized read" ON my_table
  FOR SELECT TO authenticated
  USING (has_permission('my_table', 'read'));

-- INSERT: Users with create permission
CREATE POLICY "my_table: authorized insert" ON my_table
  FOR INSERT TO authenticated
  WITH CHECK (has_permission('my_table', 'create'));

-- UPDATE: Users with update permission
CREATE POLICY "my_table: authorized update" ON my_table
  FOR UPDATE TO authenticated
  USING (has_permission('my_table', 'update'))
  WITH CHECK (has_permission('my_table', 'update'));

-- DELETE: Users with delete permission
CREATE POLICY "my_table: authorized delete" ON my_table
  FOR DELETE TO authenticated
  USING (has_permission('my_table', 'delete'));
```

**Why granular policies?**
- **UI Administration**: Permissions page can toggle access per role without SQL changes
- **Audit Trail**: Delete can be admin-only while allowing manager updates
- **Clarity**: Easy to understand which roles can do what
- **Avoid `FOR ALL`**: Coarse-grained policies can't be controlled via UI

#### Common Patterns

1. **Users see own records** (combine with permission-based):
   ```sql
   CREATE POLICY "my_table: read own or authorized" ON my_table
     FOR SELECT TO authenticated
     USING (
       created_by = current_user_id()
       OR has_permission('my_table', 'read')
     );
   ```

2. **Public read, restricted write** (lookup tables):
   ```sql
   CREATE POLICY "my_table: public read" ON my_table
     FOR SELECT TO web_anon, authenticated
     USING (true);

   CREATE POLICY "my_table: authorized insert" ON my_table
     FOR INSERT TO authenticated
     WITH CHECK (has_permission('my_table', 'create'));
   ```
   Then grant CREATE on `my_table` to admin (and optionally manager) via the Permissions UI or `set_role_permission()`.

3. **Conditional access** (published vs draft):
   ```sql
   CREATE POLICY "articles: view published or own" ON articles
     FOR SELECT TO authenticated
     USING (
       status = 'published'
       OR created_by = current_user_id()
       OR has_permission('articles', 'read')
     );
   ```

**Enable RLS**:
```sql
ALTER TABLE my_table ENABLE ROW LEVEL SECURITY;
```

**Important**: Always test RLS policies with different user roles. Use `SET ROLE` to impersonate users in psql.

---

## Multi-Language (i18n)

> v0.57.0+ — Phase 1: Framework UI strings

Civic OS can display framework UI (buttons, labels, navigation, error messages) in the user's preferred language. Instance-specific text (entity names, property labels) will be translatable in Phase 2.

### Enabling Multi-Language Support

Add supported locales to your instance's runtime configuration:

```js
// config.js (runtime override) or environment.ts
locale: {
  defaultLocale: 'en',
  supportedLocales: ['en', 'es']
}
```

When `supportedLocales` has more than one entry, a **Language** tab appears in the Settings modal. Users can switch languages there.

For Docker deployments, set the locale config in your `config.js` file served alongside the app.

### Supported Locales

Phase 1 ships with English (`en`) and Spanish (`es`) translations for ~190 framework UI strings. To add a new locale:

1. **Seed translations** using the `upsert_translations` RPC:

```sql
-- Check which keys need translating
SELECT * FROM get_missing_translations('fr');

-- Bulk upsert translations (admin auth required)
SELECT upsert_translations('[
  {"source_type": "ui", "source_key": "nav.home", "locale": "fr", "translated_text": "Accueil"},
  {"source_type": "ui", "source_key": "nav.data", "locale": "fr", "translated_text": "Données"},
  {"source_type": "ui", "source_key": "action.save", "locale": "fr", "translated_text": "Enregistrer"}
]'::jsonb);
```

2. **Add the locale** to your runtime config's `supportedLocales` array:

```js
supportedLocales: ['en', 'es', 'fr']
```

3. **Configure Keycloak** (optional, for persistence across devices):
   - Add the locale to the realm's supported locales
   - Ensure the `locale` user attribute mapper exists in the client scope

### Managing Translations

#### Via SQL (Direct Database Access)

```sql
-- View all Spanish translations
SELECT source_key, translated_text
FROM metadata.translations
WHERE source_type = 'ui' AND locale = 'es'
ORDER BY source_key;

-- Add or update a single translation
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text)
VALUES ('ui', 'nav.home', 'fr', 'Accueil')
ON CONFLICT (source_type, source_key, locale)
DO UPDATE SET translated_text = EXCLUDED.translated_text,
             updated_at = NOW();

-- Check translation coverage for a locale (UI keys only)
SELECT count(*) as total_keys,
       count(*) FILTER (WHERE t.id IS NOT NULL) as translated,
       count(*) FILTER (WHERE t.id IS NULL) as missing
FROM metadata.translations en
LEFT JOIN metadata.translations t
  ON en.source_key = t.source_key AND t.locale = 'fr' AND t.source_type = en.source_type
WHERE en.locale = 'en' AND en.source_type = 'ui';

-- Comprehensive missing translations (all source types: UI, entities,
-- properties, statuses, categories, actions, dashboards, widget config).
-- Uses get_translation_defaults() which is granted to PUBLIC, making it
-- safe for readonly roles (MCP servers, monitoring, CI checks).
SELECT d.source_type, d.source_key, d.default_text
FROM get_translation_defaults() d
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.translations t
  WHERE t.source_type = d.source_type
  AND t.source_key = d.source_key
  AND t.locale = 'es'  -- target locale
)
ORDER BY d.source_type, d.source_key;
```

> **Tip:** The `get_missing_translations('es')` RPC wraps this same logic but requires authenticated/admin access. The `get_translation_defaults()` + `NOT EXISTS` approach above works identically and is available to any database role, including readonly MCP connections.

#### Via PostgREST API

```bash
# Fetch all Spanish UI translations
curl -s -X POST "$POSTGREST/rpc/get_translations_for_locale" \
  -H "Content-Type: application/json" \
  -d '{"p_locale": "es"}'

# Check missing translations for French
curl -s -X POST "$POSTGREST/rpc/get_missing_translations" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $ADMIN_JWT" \
  -d '{"p_target_locale": "fr"}'

# Bulk upsert translations (admin only)
curl -s -X POST "$POSTGREST/rpc/upsert_translations" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $ADMIN_JWT" \
  -d '{"p_translations": [
    {"source_type": "ui", "source_key": "nav.home", "locale": "fr", "translated_text": "Accueil"},
    {"source_type": "ui", "source_key": "action.save", "locale": "fr", "translated_text": "Enregistrer"}
  ]}'
```

### Translation Fallback Chain

When a translation key is requested:

1. **Database translations** for the current locale (fetched once on locale change)
2. **Bundled English text** from `en.translations.ts` (synchronous, always available)
3. **Raw key name** as last resort (e.g., `nav.home`)

This means untranslated keys gracefully fall back to English rather than showing broken UI.

### How It Works (Technical)

- **Frontend**: `LocaleService` manages the current locale as a signal. `TranslationService` fetches translations from the database and caches them. The `TranslatePipe` (`{{ 'key' | translate }}`) renders translated text in templates.
- **Backend**: An HTTP interceptor adds `Accept-Language` to all PostgREST requests. The `metadata.t()` function reads this header to return translated text. For English, `t()` short-circuits with zero table lookup overhead. Since v0.82.2, `metadata.current_locale()` reads only the first language range of the header: every English variant (`en-US,en;q=0.9`) counts as `en`, and other tags keep their region with conventional casing (`es-mx` → `es-MX`), falling back to the base language when the regional row is missing. Store regional translations under conventionally cased tags (`es-MX`, not `es-mx`). Also since v0.82.2, `t()` compares its lookups under the default collation, so a non-English request uses the translations index even where views pass `information_schema` names; a function of your own that looks rows up by such names should add `COLLATE "default"` to its comparisons for the same reason.
- **Persistence**: The user's locale preference is stored in `civic_os_users_private.locale` and synced to the JWT via Keycloak, so the preference persists across devices.

### Keycloak Configuration

For locale persistence across sessions and devices, configure Keycloak:

1. Enable internationalization on the realm (`internationalizationEnabled: true`)
2. Add `locale` as a user attribute in the Declarative User Profile (must be optional)
3. Add a Client Scope Mapper: user attribute `locale` → JWT claim `locale`
4. Add supported locales to match your instance config

The dev realm config at `examples/keycloak/civic-os-dev.json` includes this configuration for `en` and `es`.

### Translation Key Reference

Translation keys follow a `namespace.key_name` convention:

| Namespace | Examples | Count |
|-----------|----------|-------|
| `nav.*` | `nav.home`, `nav.admin` | 7 |
| `sidebar.*` | `sidebar.entities`, `sidebar.users` | 14 |
| `action.*` | `action.save`, `action.delete` | 23 |
| `state.*` | `state.loading`, `state.error` | 9 |
| `form.*` | `form.required`, `form.create_title` | 32 |
| `detail.*` | `detail.overview`, `detail.confirm_delete` | 25 |
| `list.*` | `list.search_placeholder`, `list.no_records` | 14 |
| `error.*` | `error.forbidden`, `error.network` | 14 |
| `pagination.*` | `pagination.showing`, `pagination.next` | 10 |
| `settings.*` | `settings.title`, `settings.privacy` | 12 |
| `guided_form.*` | `guided_form.draft`, `guided_form.submit` | 20 |
| `gallery.*` | `gallery.upload`, `gallery.counter` | 10 |
| `a11y.*` | `a11y.close_dialog`, `a11y.filters_applied` | 137 |
| Other | `map.*`, `file.*`, `calendar.*`, `import_export.*`, etc. | ~40 |

The complete key list is in `src/app/i18n/en.translations.ts`.

See `docs/notes/I18N_DESIGN.md` for full architecture details.

### Pre-Release Checklist for Integrators

Before shipping a multi-language instance, verify screen-reader string coverage per locale:

1. Open `/admin/translations` and use the missing-translation coverage report to check each `supportedLocales` entry.
2. Framework `a11y.*` strings (aria-labels and screen-reader announcements) ship translated for **es, ar, fr, de, ps** as of v0.68.0 (`postgres/migrations/deploy/v0-68-0-a11y-translations.sql`). Any other locale falls back to English for these strings until translated.
3. Untranslated `a11y.*` keys are not a hard failure (English fallback keeps the app usable), but they degrade the screen-reader experience for users in that locale — treat gaps here as a release blocker for locales your instance officially supports.

### Metadata Translations (Phase 2)

> v0.58.0+ — Translating instance-specific entity names, property labels, statuses, etc.

Phase 2 extends translations beyond framework UI strings to **instance-specific metadata**: entity display names, property labels, status names, category names, action buttons, guided form steps, and static text blocks. When a user switches to Spanish, "Building Use Application" becomes "Solicitud de Uso de Edificio" and "Street Address" becomes "Dirección".

#### How It Works

Seven public VIEWs are wrapped with `metadata.t()` on translatable text columns. The `Accept-Language` header (already sent by the locale interceptor from Phase 1) drives translation lookup at query time. For English, `t()` short-circuits with zero overhead — no table lookups occur.

When the user changes locale, the frontend automatically clears schema and dashboard caches, triggering re-fetches of metadata VIEWs with the new `Accept-Language` header.

#### Adding Metadata Translations for Your Instance

To translate your instance's metadata into a new locale:

**Step 1: Identify what needs translating**

```sql
-- See all entity display names (these appear in sidebar, page titles)
SELECT table_name, display_name, description
FROM metadata.entities
WHERE display_name IS NOT NULL;

-- See all property labels (these appear as column headers, form labels)
SELECT table_name, column_name, display_name, description
FROM metadata.properties
WHERE display_name IS NOT NULL;

-- See status names
SELECT entity_type, status_key, display_name, description
FROM metadata.statuses;

-- See category names
SELECT entity_type, category_key, display_name, description
FROM metadata.categories;
```

**Step 2: Insert translations using the correct source keys**

```sql
-- Entity translations
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text)
VALUES
  ('entity', 'Issue.display_name', 'es', 'Problemas'),
  ('entity', 'Issue.description', 'es', 'Rastrea problemas reportados por la comunidad'),
  ('entity', 'Inspector.display_name', 'es', 'Inspectores')
ON CONFLICT (source_type, source_key, locale)
DO UPDATE SET translated_text = EXCLUDED.translated_text, updated_at = NOW();

-- Property translations
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text)
VALUES
  ('property', 'Issue.street_address.display_name', 'es', 'Dirección'),
  ('property', 'Issue.street_address.description', 'es', 'Dirección de la calle del problema'),
  ('property', 'Issue.status_id.display_name', 'es', 'Estado')
ON CONFLICT (source_type, source_key, locale)
DO UPDATE SET translated_text = EXCLUDED.translated_text, updated_at = NOW();

-- Status translations (use status_key, not display_name)
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text)
VALUES
  ('status', 'issue.open.display_name', 'es', 'Abierto'),
  ('status', 'issue.in_progress.display_name', 'es', 'En Progreso'),
  ('status', 'issue.closed.display_name', 'es', 'Cerrado')
ON CONFLICT (source_type, source_key, locale)
DO UPDATE SET translated_text = EXCLUDED.translated_text, updated_at = NOW();

-- Category translations (use category_key, not display_name)
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text)
VALUES
  ('category', 'time_entry.billable.display_name', 'es', 'Facturable')
ON CONFLICT (source_type, source_key, locale)
DO UPDATE SET translated_text = EXCLUDED.translated_text, updated_at = NOW();
```

Or use the bulk RPC:

```sql
SELECT upsert_translations('[
  {"source_type": "entity", "source_key": "Issue.display_name", "locale": "es", "translated_text": "Problemas"},
  {"source_type": "property", "source_key": "Issue.street_address.display_name", "locale": "es", "translated_text": "Dirección"},
  {"source_type": "status", "source_key": "issue.open.display_name", "locale": "es", "translated_text": "Abierto"}
]'::jsonb);
```

**Step 3: Verify translations are served**

```bash
# English (default)
curl -s "$POSTGREST/schema_entities?table_name=eq.Issue&select=display_name"
# → [{"display_name": "Issues"}]

# Spanish (via Accept-Language header)
curl -s "$POSTGREST/schema_entities?table_name=eq.Issue&select=display_name" \
  -H "Accept-Language: es"
# → [{"display_name": "Problemas"}]
```

#### Metadata Source Key Reference

Each metadata type uses a unique `source_type` and hierarchical dot-notation `source_key`:

| Source Type | Key Pattern | Example Key | VIEW |
|-------------|-------------|-------------|------|
| `entity` | `{table_name}.display_name` | `Issue.display_name` | `schema_entities` |
| `entity` | `{table_name}.description` | `Issue.description` | `schema_entities` |
| `property` | `{table_name}.{column_name}.display_name` | `Issue.street_address.display_name` | `schema_properties` |
| `property` | `{table_name}.{column_name}.description` | `Issue.street_address.description` | `schema_properties` |
| `status` | `{entity_type}.{status_key}.display_name` | `issue.open.display_name` | `statuses` |
| `status` | `{entity_type}.{status_key}.description` | `issue.open.description` | `statuses` |
| `category` | `{entity_type}.{category_key}.display_name` | `time_entry.billable.display_name` | `categories` |
| `category` | `{entity_type}.{category_key}.description` | `time_entry.billable.description` | `categories` |
| `static_text` | `{table_name}.{id}` | `Issue.42` | `static_text` |
| `action` | `{table_name}.{action_name}.{column}` | `Issue.approve.display_name` | `schema_entity_actions` |
| `action_param` | `{table_name}.{action_name}.{param_name}.{column}` | `Issue.approve.reason.display_name` | `schema_entity_actions` |
| `guided_form_step` | `{guided_form_key}.{step_key}.display_name` | `building_use.contact_info.display_name` | `schema_guided_form_steps` |

**Key design choices**:
- Status and category keys use `status_key`/`category_key` (not `display_name`) for stability across renames
- `table_name` in keys uses the actual PostgreSQL table name (e.g., `Pot_Hole`), not the display name
- Action columns include: `display_name`, `description`, `confirmation_message`, `disabled_tooltip`, `success_message`
- Action param columns include: `display_name`, `placeholder`

#### Dashboard Translations (Phase 3, v0.62.0)

Dashboard content is served via RPC functions (not VIEWs), so Phase 3 modifies `get_dashboards()` and `get_dashboard()` to wrap translatable fields with `metadata.t()`.

**Dashboard source key conventions:**

| Source Type | Key Pattern | Example |
|---|---|---|
| `dashboard` | `dashboard.{id}.display_name` | `dashboard.1.display_name` |
| `dashboard` | `dashboard.{id}.description` | `dashboard.1.description` |
| `dashboard` | `dashboard.{id}.widget.{widget_id}.title` | `dashboard.1.widget.3.title` |
| `widget_config` | `dashboard.{id}.widget.{widget_id}.{path}` | `dashboard.1.widget.5.content` |

**Widget config JSONB translation**: Only five widget types have translatable text in config — `markdown` (content), `nav_buttons` (header, description, buttons[].text), `dashboard_navigation` (backward.text, forward.text, chips[].text), `filtered_list` (emptyMessage, v0.80.2) and `stat_card` (label, v0.99.0). Other widget types pass through unchanged. The `metadata.translate_widget_config()` helper handles this automatically. Each of these paths is also listed by `get_translation_defaults()`, so it shows at `/admin/translations` with its English default (the `emptyMessage` since v0.81.3). A value that is not a string, such as a JSON `null`, is neither translated nor listed.

**Adding dashboard translations:**
```sql
INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('dashboard', 'dashboard.1.display_name', 'es', 'Bienvenida'),
('dashboard', 'dashboard.1.widget.3.title', 'es', 'Problemas Recientes'),
('widget_config', 'dashboard.1.widget.5.content', 'es', '# Hola\nBienvenido al portal.');
```

#### Admin Translation Management

Admins can manage translations at `/admin/translations` without writing SQL. The page appears in the sidebar when the instance has multiple supported locales.

**Features:**
- **Locale selector**: Choose which language to manage (English is excluded — it's the source language)
- **Source type filter**: Narrow by type (UI, Entity, Status, Dashboard, Configuration, etc.). Dashboard covers dashboards and widget text; Configuration (v0.81.1) covers instance config key and group labels
- **Search**: Filter by key or translation text
- **Missing tab**: Shows English keys without translations for the selected locale — click "Add" to translate
- **Excel export and import**: Export writes the filtered translations, and the import template lists the missing keys. Row 1 holds a hint per column, row 2 the column headers, row 3 on the data. The hints and sheet names follow the UI language; the column headers (`Source Type`, `Source Key`, `English Default`, `Translated Text`) stay English in every language, so a file exported in one language imports in any other (v0.81.3)
- **Translated chrome** (v0.81.3): the page's own titles, labels, messages and source type names follow the user's language in the six core locales
- **Live preview**: Changes apply immediately to the running UI (no page reload needed). Since v0.81.1 every other open browser shows an added, edited or deleted translation on its next navigation, also with no reload. Translations written in SQL reach open browsers the same way

**When to use the admin UI vs SQL:**
- **Admin UI**: Individual translation edits, reviewing coverage, non-technical translators
- **SQL**: Bulk seeding translations for a new instance, migration scripts, automated workflows

#### What's Not Yet Translated

- Notification template translations (requires Go worker refactoring)
- Schema decisions (developer-facing ADR content, not user-facing)

See `docs/notes/I18N_DESIGN.md` for full architecture details.

---

## User Profile Extensions (v0.65.0+)

User Profile Extensions let integrators register any table as a "user profile extension" — a 1:1 table linked to `civic_os_users` that appears on the self-service My Profile page.

### Requirements for Extension Tables

Extension tables MUST have:
1. A `UUID` FK column referencing `metadata.civic_os_users(id)` (or the `civic_os_users` VIEW)
2. A `UNIQUE` constraint on that FK column (enforcing 0-or-1 records per user)
3. Standard PostgREST grants and RLS policies

### Registering an Extension

```sql
-- 1. Create your extension table
CREATE TABLE public.borrower_profiles (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES metadata.civic_os_users(id) ON DELETE CASCADE,
    library_card_number TEXT,
    max_items INT DEFAULT 5,
    preferred_branch TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT unique_borrower_per_user UNIQUE (user_id)
);

-- 2. Standard grants
GRANT SELECT, INSERT, UPDATE, DELETE ON public.borrower_profiles TO authenticated;

-- 3. RLS (users can only see/edit their own profile)
ALTER TABLE public.borrower_profiles ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage their own borrower profile"
  ON public.borrower_profiles
  FOR ALL TO authenticated
  USING (user_id = public.current_user_id())
  WITH CHECK (user_id = public.current_user_id());

-- 4. Register as entity
INSERT INTO metadata.entities (table_name, display_name)
VALUES ('borrower_profiles', 'Borrower Profile');

-- 5. Register as profile extension
INSERT INTO metadata.user_profile_extensions
  (table_name, sort_order, is_required, display_name, description, user_fk_column)
VALUES
  ('borrower_profiles', 1, true, 'Borrower Profile', 'Your library borrowing information', 'user_id');
```

### Configuration Options

| Column | Type | Description |
|--------|------|-------------|
| `table_name` | `NAME` | References `metadata.entities(table_name)` |
| `sort_order` | `INT` | Display order on the profile page (lower = higher) |
| `is_required` | `BOOLEAN` | When `true`, the completion guard blocks navigation until the user creates a record |
| `display_name` | `TEXT` | Overrides the entity's `display_name` in the profile context. Translatable via `metadata.t()` (optional) |
| `description` | `TEXT` | Help text shown in the section header. Translatable via `metadata.t()` (optional) |
| `user_fk_column` | `NAME` | FK column name pointing to `civic_os_users(id)` (required) |
| `user_fk_constraint` | `NAME` | FK constraint name for PostgREST embedding hints. Defaults to `{table_name}_{user_fk_column}_fkey` if NULL (optional) |
| `exempt_roles` | `NAME[]` | Roles exempt from `is_required` enforcement. When the current user holds any listed role, the VIEW returns `is_required=false`. Default `'{}'` (no exemptions). (v0.66.1+) |
| `link_email_column` | `NAME` | The record's email column. Setting it links unlinked records to accounts by verified address; NULL (default) turns linking off. See [Linking Records by Verified Email](#linking-records-by-verified-email-v0950). (v0.95.0+) |
| `link_first_name_column`, `link_last_name_column` | `NAME` | The person's first and last name columns, needed to create their account from the record. See [Inviting a Person from Their Record](#inviting-a-person-from-their-record-v0960). (v0.96.0+) |

#### Exempting Roles from Profile Completion (v0.66.1+)

Admins and staff who configure the system may not need to complete user-facing profile extensions. Use `exempt_roles` to skip the completion guard for specific roles:

```sql
-- Exempt admins and managers from the borrower profile requirement
INSERT INTO metadata.user_profile_extensions
  (table_name, sort_order, is_required, display_name, description, user_fk_column, exempt_roles)
VALUES
  ('borrower_profiles', 1, true, 'Borrower Profile', 'Your library borrowing information',
   'user_id', '{admin,manager}');

-- Or update an existing extension
UPDATE metadata.user_profile_extensions
SET exempt_roles = '{admin,manager}'
WHERE table_name = 'borrower_profiles';
```

The resolution happens server-side in the VIEW: `is_required AND NOT (exempt_roles && get_user_roles())`. The frontend guard consumes the resolved boolean unchanged — no frontend changes needed.

### How It Works (v0.65.2+)

The profile extension system separates metadata from data following the standard Civic OS pattern:

**Metadata**: The `public.user_profile_extensions` VIEW serves extension configuration with i18n-translated `display_name` and `description` (via `metadata.t()`), plus a computed `user_fk_constraint` for PostgREST embedding hints.

**Data (has_record check)**: The Angular frontend builds a single PostgREST query with resource embedding to check record existence for all extensions at once:

```
GET /civic_os_users?id=eq.{userId}&select=id,borrower_profiles!borrower_profiles_user_id_fkey(id)
```

Response: `[{ "id": "...", "borrower_profiles": {"id": "rec-1"} }]` (record exists) or `borrower_profiles: null` (no record). RLS naturally gates results — users see their own extensions, admins see all.

**Cache invalidation**: The `schema_cache_versions` VIEW includes a `profile_extensions` row tracking `metadata.user_profile_extensions.updated_at`. When extension config changes (add/remove/reorder), the frontend automatically detects the version bump and refetches metadata.

### Profile Completion Guard

When `is_required = true` on any extension, the profile completion guard automatically redirects users to `/profile?incomplete=true` on any navigation attempt. The guard:
- Skips for unauthenticated users (authGuard handles login)
- Skips when already on `/profile` (prevents redirect loop)
- Fails open on errors (doesn't lock users out)
- Caches results for 60 seconds (avoids per-navigation API calls)
- Waits for the sign-in refresh (`refresh_current_user()`) to return, at most 5 seconds, before it checks, so a record linked at sign-in counts (v0.95.0+)

### Self-Service Profile Page

The `/profile` page shows three collapsible sections:
1. **Personal Information** — First name, last name, phone (inline edit). Email is read-only (Keycloak-managed).
2. **Notification Preferences** — Email/SMS toggles (same as Settings modal).
3. **Extension Sections** — One per registered extension, showing completion badges ("Complete", "Required", or "Not Started") and data.

### Viewing Other Users' Profiles (v0.65.0+)

Navigate to `/profile/:userId` to view another user's profile. Behavior depends on permissions:
- **Admin** (has `civic_os_users_private:update`): Can view and edit core info (first name, last name, phone) plus see extension status
- **Non-admin**: Can view the profile if they have `civic_os_users_private:read`, but cannot edit
- **No permission**: Shows "User not found"

Extension visibility respects per-table RLS — each extension table's policies determine whether the viewer can see extension data.

### Admin Integration

The User Management edit modal shows a "Profile Extensions" section with completion badges for each extension. Admins can click "View" to navigate to the extension record.

### RPC

| RPC | Purpose | Auth |
|-----|---------|------|
| `update_own_profile(p_first_name, p_last_name, p_phone)` | Self-service name/phone update + Keycloak sync | `authenticated` (JWT identity) |

### Overriding the FK Constraint Name

By default, the VIEW computes the FK constraint name as `{table_name}_{user_fk_column}_fkey` (PostgreSQL naming convention). If your table uses a non-standard constraint name, set `user_fk_constraint` explicitly:

```sql
-- For a table where the FK constraint has a custom name
UPDATE metadata.user_profile_extensions
SET user_fk_constraint = 'my_custom_fk_constraint_name'
WHERE table_name = 'my_extension_table';
```

This is needed for PostgREST resource embedding disambiguation — when a table has multiple FKs to `civic_os_users` (e.g., `user_id` + `created_by`), the constraint name tells PostgREST which FK to follow.

### Linking Records by Verified Email (v0.95.0+)

Staff often record a person before that person has an account: a walk-in client, a volunteer. Name the record's email column in `link_email_column`, and core links the record to the account with the same verified address, so the person is not asked to fill in a second record when they sign up.

```sql
UPDATE metadata.user_profile_extensions
SET link_email_column = 'email'
WHERE table_name = 'clients';
```

Only an admin JWT or the deployment role may set it. Clearing it (or deleting the extension row) turns linking off and removes what it installed.

**Requirements.** Setting the column raises `22023` with a hint unless:

- the email column exists and is an `email_address` (or a domain over it). Its check refuses malformed, blank and space-padded addresses when a record is saved, so every address linking reads, and invitations mail, is well formed. The error's hint gives the `ALTER TABLE … TYPE email_address` to run, which fails on rows that would not pass the check: correct those first;
- the user column is nullable (an unlinked record must be able to exist) and has a single-column `UNIQUE` constraint or index;
- the table has a single-column primary key;
- no two unlinked records already share an address (the error gives the count; merge or correct them first).

Setting it installs two row triggers on the table (`zz_civic_os_record_link_check` before and `zz_civic_os_record_link` after insert or update of the email and user columns) and a partial unique index `<table>_record_link_email` on `lower(trim(email))` for unlinked rows. A table name over 42 characters is shortened to its first 33 characters plus an 8-character hash, so two long names that share a prefix still get separate indexes.

**When records link.**

| When | What links |
|---|---|
| A user signs in with a verified address | the one unlinked record in each linked table with that address, unless the user already has a record there |
| A record is inserted, or its address changes | the record, to the one verified account with that address, if that account has no record in the table yet |

Addresses compare case-insensitively and trimmed. A NULL or empty address never matches. A record that already names a user is never moved. Only addresses with `email_verified_at` set count, which depends on the realm's settings: see `docs/AUTHENTICATION.md` (Step 5d). Linking at sign-in never makes sign-in fail; an error becomes a `WARNING` in the database log.

A link is an ordinary `UPDATE` of the user column, so the table's own triggers (status changes, notifications, audit) still fire.

**Instant feedback.** Two cases are refused when the record is saved, with translated messages on the form (named check errors, `23514`, in `metadata.constraint_messages`):

| Constraint | Message |
|---|---|
| `record_link_duplicate_email` | Another record that is not linked to an account already uses this email address. |
| `record_link_account_has_record` | An account with this email address already has a record here. |

Neither names the account or the other record. Households that share one address leave it off the dependants, or keep linking off.

**Unique addresses.** Do not add your own `UNIQUE` constraint on the email column for linking: the index and the two checks above already refuse every duplicate that would make a link ambiguous. A plain `UNIQUE (email)` compares case and spaces, which linking ignores, and its violation (`23505`) shows the generic "Record must be unique" instead of the messages above. The one duplicate core allows is an unlinked record that reuses the address of a record linked to an account with a different address (for example through an invitation). An instance where one address must always mean one person can refuse that too with its own index, accepting the generic message:

```sql
CREATE UNIQUE INDEX clients_email_unique ON public.clients (lower(btrim(email::text)));
```

**What staff and admins see.** Staff who save a record see the user column fill in when it links. Admins get a **Linked records** section in User Management with open problems (a user signed in who already has their own record, or two accounts share one address) and recent link history, and **Unlink** and **Move** buttons on each linked extension of another user's profile page (`/profile/:id`):

| RPC | Purpose |
|---|---|
| `unlink_profile_record(p_table, p_record_id)` | Clears the user column and stops matching from relinking that pair |
| `move_profile_record(p_table, p_record_id, p_user_id)` | Links the record to another account that has no record in the table |
| `dismiss_record_link_problem(p_id)` | Closes a problem dealt with by hand |

All three are admin only (`42501`). A refusal raises `22023` with a `record_link_*` hint (`table_not_linked`, `not_linked`, `no_account`, `account_taken`, `no_record`, `problem_closed`) that the app translates. Every change of a linked user column, including manual edits on the Edit page, leaves a row in `public.record_link_history`; that view and `public.record_link_problems` return rows only to admins.

**Limits.** Linking trusts the identity provider's verification: a shared or recycled inbox links whoever holds it. For records too sensitive to link on an address alone, leave linking off. See `docs/notes/RECORD_LINKING_DESIGN.md` for the design and its risks.

### Inviting a Person from Their Record (v0.96.0+)

Staff who may edit a linked record can bring the person on it into the system, without user management rights. There are two paths. Pick one per action:

- **Invite.** Core emails the person a single-use link. They sign in or register, and the record links to whichever account accepts it. Use this when the realm allows self-registration.
- **Create the account.** Core creates the user with no roles beyond `user`, links the record as soon as the account exists, and Keycloak sends its set-password email. Use this when self-registration is off, or the person can't register on their own.

The table must have `link_email_column` set (above). The create path also needs the person's name, read from two optional columns on the extension:

```sql
UPDATE metadata.user_profile_extensions
SET link_first_name_column = 'first_name',
    link_last_name_column = 'last_name'
WHERE table_name = 'clients';
```

Both name text columns. Only an admin JWT or the deployment role may set them (`42501`), and a missing or non-text column raises `22023`.

**Calling them.** `invite_record_person(p_table, p_record_id)` and `provision_record_person(p_table, p_record_id)` are `SECURITY INVOKER`. They read the record as the caller, so RLS decides which records a caller reaches, and they require `update` permission on the table (or admin). Permission comes from the record's own entity: a role that can edit clients can invite clients. Call them from an entity action RPC (as client-intake does in `34_client_invitations.sql`) or from a trigger:

```sql
CREATE FUNCTION public.invite_client(p_entity_id BIGINT) RETURNS JSONB
LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, metadata, pg_catalog AS $$
DECLARE v JSONB := public.invite_record_person('clients', p_entity_id::TEXT);
BEGIN
  RETURN jsonb_build_object('success', (v->>'success')::BOOLEAN, 'message', v->>'message', 'refresh', true);
END $$;
```

Only a missing permission (`42501`: no `update` on the table, or a row policy that keeps the caller from editing this record), a record the caller can't see (`P0002`) and a table without `link_email_column` (`22023`) raise. Every other outcome returns `{success, status, message}`, with `message` translated into the caller's language, so an action shows it as is:

| `status` | Path | `success` | Meaning |
|---|---|---|---|
| `sent` / `resent` | invite | true | Invitation emailed. Inviting again sends a fresh link and voids the old one. |
| `linked` | both | true | A verified account with this address had no record here, so the record linked now. No invitation was sent and no account created; the account gets the profile updated email (below). |
| `requested` | create | true | The account is being created; the record links when it is ready. |
| `already_linked` | both | false | The record already names a user. |
| `no_email` | both | false | The record has no address. |
| `no_name` | create | false | The name columns aren't set, or are empty on this record. |
| `account_exists` | create | false | An account with this address exists but isn't verified: invite instead. |
| `account_has_record` | both | false | The verified account with this address already has a record here. |
| `ambiguous_account` | both | false | Two accounts share the address. |
| `provision_pending` | create | false | An account for this record is already being created. |

**Accepting.** The email (template `record_invitation`) links to `/invite/<token>`. A signed-out visitor sees one Continue button to the sign-in page, which offers the instance's social providers, password sign-in and registration; once signed in, the page calls `accept_record_invitation(p_token)`, which links the record to the signed-in user. It doesn't compare addresses: holding the link proves the inbox, so a person who registers with another address still gets the record. The email names the invited address and recommends signing in with an account that uses it, since people often have several, but says another account they already use works too. The link works once; opening it again shows the same result to the same user and "already used" to anyone else. Links last `record_invite_ttl_days` days (instance config, default 14). The invitation is canceled when the record's address changes, when the record links another way, or when it is deleted.

**Invitation state.** `public.record_invitations` lists each record's invitation (status `sent`, `resent`, `accepted`, `expired`, `failed` or `canceled`, times, send count, inviter) to admins, to the inviter, and to roles with `update` on the table that can read the record. It never shows the token. When the email can't be delivered (no template, a rendering error, a permanent SMTP refusal, or the last retry failing), the worker marks the invitation `failed` with the error. Show it with a related list or a status column on the instance's own view.

**Profile updated email.** When staff link a record to an account, core emails that account "Your <app> profile has been updated" (template `record_linked`, email only). It names the record's address, since the account's notification address can differ, and links to `/profile`. Staff link a record when a record write links it (an insert, or a change of its address, matching a verified account; see [Linking Records by Verified Email](#linking-records-by-verified-email-v0950)) or when an invite or create returns `linked`. Nothing is sent when the person links it themselves (signing in, accepting an invitation), when the record links as their account is created (Keycloak's set-password email covers that), or when a write sets the user column directly. Edit the template's wording on the instance; core never overwrites it. An instance without the template sends nothing and still links.

**Bulk imports.** Core never invites by itself. A trigger that invites on insert should skip Excel imports, which it can detect with `metadata.is_bulk_import()` (true when the request carries `X-Civic-OS-Import: 1`, which the List page import sends):

```sql
IF NOT metadata.is_bulk_import() AND NEW.email IS NOT NULL THEN
  PERFORM public.invite_record_person(TG_TABLE_NAME, NEW.id::TEXT);
END IF;
```

**Security notes.** The token is 32 random bytes and the database stores only its SHA-256. The send job's arguments hold the token until River prunes the finished job (24 hours by default). River's job table is in the `metadata` schema, which the API does not expose, so only database sessions read it: don't grant read-only reporting roles `metadata.river_job` on instances where invitations protect sensitive records. Accepting needs a signed-in user, and a user who already has a record in the table can't accept a second one.

### Derived Roles (v0.101.0+)

A derived role is a marker role that core computes on every request from the signed-in user's linked profile extension record, optionally only while the record is in given statuses. Use it when a person's relationship to your instance, not an assignment by staff, decides what they see first: active clients land on their own dashboard, applicants on a status page, volunteers on a shift board. Nothing is stored or synced: the role is not in `metadata.user_roles`, Keycloak never hears of it, and it ends the moment the record moves to another status or is deleted. A role granted by hand would need someone to grant and revoke it as records change.

```sql
SELECT public.add_profile_extension_role(
  'clients',          -- p_table_name: a registered profile extension
  'active_client',    -- p_role_key: lower case letters, digits, underscores
  'Active Client',    -- p_display_name (optional; defaults from the key)
  'status_id',        -- p_status_column: a Status column of the table (optional)
  ARRAY['active']     -- p_status_keys: status_key values that grant the role (optional)
);
```

| Parameter | Notes |
|-----------|-------|
| `p_table_name` | A table in `metadata.user_profile_extensions`. Its user column is `user_fk_column`, else its one unique FK to `civic_os_users` |
| `p_role_key` | Created as a derived role, or reused when a derived role of that key exists (a repeat call updates its rule) |
| `p_display_name` | Shown on the Permissions page and in the impersonation list |
| `p_status_column`, `p_status_keys` | Give both or neither. Neither: any linked record grants the role. Both: the column must be a Status column and every key must exist for its status type |

Only an admin JWT or the deployment role (no JWT, as install scripts run) may call it. It returns the role id, and one role has one rule. Errors: `42501` for any other caller, `42P01` when the table is not a profile extension, `22023` for a malformed key, a status column given without keys (or the reverse), a column that is not a Status column, an unknown status key, an extension with no user column, a built-in key (`anonymous`, `user`, `admin`, `editor`, `manager`), and a key that already belongs to a stored role. A role's kind is fixed when it is created.

**What a derived role is for.** Landing dashboards and menus. `metadata.dashboard_roles` and `metadata.dashboard_role_defaults` take it like any role, `get_user_roles()` returns it, and the app reloads roles, permissions, menu and dashboards on the next navigation after a record's status change (no reload or new sign-in). An install script can ship its own role and dashboard with no dependence on install order. At equal `priority` in the landing choice, a stored role other than `user` wins, then a derived role, then `user`, so staff keep landing by their stored roles and a client who is also a manager lands on the manager's dashboard. Example: `examples/client-intake/init-scripts/36_client_derived_role.sql` registers `active_client` (status `active`) and a "My Services" dashboard that only that role (and admins) can see.

**What it does not do.**
- It does not replace row-level security. A derived role may hold permissions through `metadata.permission_roles` like any role, but the record's own RLS (`user_id = current_user_id()`) should stay what limits the rows a person reads; do not grant broad access to a role that anyone with a record holds.
- It cannot be assigned: `assign_user_role()` and inserts into `user_roles` refuse it (`22023`). It is left out of role delegation (`role_can_manage`, `get_manageable_roles()`), and the Permissions page marks it with a "Derived" badge.
- It never appears in the JWT, so token-based checks do not see it; anything that reads `get_user_roles()`, `has_permission()` or `dashboard_visible()` does.
- A rule gives nothing while its extension's entity is turned off (v0.100.0).
- A role without a signed-in user (anonymous) never holds one.

**Impersonation.** While an admin impersonates roles, derived roles are hidden so the impersonated set is exact; impersonate the derived role's key from the Settings list to see what its holders see (the list includes derived roles).

**Removing a rule.** There is no remove function. As the deployment role (or an admin over the API), delete the rule: `DELETE FROM metadata.profile_extension_roles WHERE role_id = (SELECT id FROM metadata.roles WHERE role_key = 'active_client');`. The role then holds for no one, and the role row stays; delete it from `metadata.roles` once no `dashboard_roles`, `dashboard_role_defaults`, `permission_roles` or (since v0.103.0) `menu_node_roles` rows name it. A menu node limited only to that role shows to admins only from the moment the rule is gone, so change its roles first (`/admin/menu` or `set_menu_node_roles()`). Deleting the extension's registration removes its rules.

**Freshness.** Core publishes a per-caller `roles` row in `schema_cache_versions`. Since v0.101.1 it is a hash of all the caller's roles (derived roles included) with each role's `updated_at`, which core moves whenever the role's grants change, so a record's status change, a grant and a revoke all reach the caller's open browser and MCP session on the next navigation or tool call. Since v0.101.0 every `version` in that view is text, compared for equality only; a client that parses versions as dates must stop. See `docs/notes/USER_PROFILE_EXTENSION_DESIGN.md` (Amendment: Derived Roles).

### v0.65.2 Upgrade Notes

If you have custom integrations that called the v0.65.0 RPCs directly:
- `get_user_profile_extensions()` — **Removed**. Use `GET /user_profile_extensions` (VIEW) for metadata, plus PostgREST resource embedding for `has_record` checks.
- `get_user_profile_extensions_admin(p_user_id)` — **Removed**. The same VIEW + embedding pattern works for any user when the caller has appropriate RLS permissions.
- `update_own_profile()` — **Unchanged**, still available.
- `civic_os_users` VIEW now includes `first_name` and `last_name` columns (permission-gated like `email`/`phone`).

See `docs/notes/USER_PROFILE_EXTENSION_DESIGN.md` for architecture details.

---

## Production Considerations

### Sqitch Migrations

Civic OS uses Sqitch for versioned schema migrations. All core Civic OS schema is managed via migrations in `postgres/migrations/`.

**Important for Integrators**:
- **DO NOT** modify core migrations (anything in `postgres/migrations/`)
- **DO** create separate migrations for your domain-specific tables
- **DO** run migrations via the migrations container for version compatibility

**Quick Commands**:
```bash
# Deploy migrations to production
./scripts/migrate-production.sh v0.9.0 $DATABASE_URL

# Verify migrations
sqitch verify prod

# Rollback if needed
sqitch revert prod --to @HEAD^
```

See `postgres/migrations/README.md` for complete documentation.

---

### Deployment

Civic OS provides production-ready Docker containers for all components:
- **Frontend** (Angular app): `ghcr.io/civic-os/frontend:latest`
- **PostgREST** API: `ghcr.io/civic-os/postgrest:latest`
- **Migrations** (Sqitch): `ghcr.io/civic-os/migrations:latest`
- **Consolidated Worker** (Go + River): `ghcr.io/civic-os/consolidated-worker:latest` - Handles thumbnail generation, file reconcile and notifications in a single service, and publishes the S3 settings the database signs file URLs with (v0.88.0)

> **Note:** For production deployments, pin to specific versions (e.g., `v0.14.0`) to ensure reproducible builds. Check [GitHub Releases](https://github.com/civic-os/civic-os-frontend/releases) for available versions.

**Runtime Configuration**: All instances use environment variables for configuration (PostgREST URL, Keycloak settings, S3 credentials, etc.). No rebuild required for deployment. Instances can be branded with `APP_TITLE` (page title, navbar, modals) and `FAVICON_URL` (custom favicon). See `docker/README.md` for the full environment variable reference.

**Consolidated Worker Architecture (v0.11.0+)**: File storage, thumbnail generation, and notification features run in a single Go microservice with a shared PostgreSQL connection pool (4 connections vs 12 with separate services). Uses PostgreSQL-based River job queue for reliable background processing. See File Storage System and Notification System sections above for architecture details.

See `docs/deployment/PRODUCTION.md` for complete deployment guide including:
- Environment variable configuration
- Docker Compose examples
- Kubernetes manifests
- SSL/TLS setup
- Monitoring and logging

---

### Performance Tuning

**Database**:
- Connection pooling: PgBouncer recommended for high traffic
- Query optimization: Use EXPLAIN ANALYZE for slow queries
- Vacuum strategy: Configure autovacuum for large tables
- Indexes: Monitor with `pg_stat_user_indexes`, drop unused indexes

**PostgREST**:
- Connection pool: Configure `db-pool` for concurrent requests
- Request limits: Set `max-rows` to prevent unbounded queries
- JWT caching: Enable `jwt-cache-max-lifetime` for performance

**Frontend**:
- CDN: Serve static assets from CDN in production
- Compression: Enable gzip/brotli in nginx/CDN
- Lazy loading: Angular already implements lazy-loaded routes

**File Storage Microservices** (v0.10.0+):
- **Thumbnail Worker**: Tune `THUMBNAIL_MAX_WORKERS` based on available memory
  - Low memory (512Mi): 2-3 workers
  - Medium (1Gi): 5-7 workers (default: 5)
  - High (2Gi): 10-12 workers
- **River Job Queue**: Monitor `metadata.river_job` table for stuck jobs, configure retries

---

### Backup & Recovery

**Database Backups**:
```bash
# Full backup
pg_dump -Fc civic_os > civic_os_backup.dump

# Restore
pg_restore -d civic_os civic_os_backup.dump

# Continuous archiving (WAL)
# Configure in postgresql.conf
archive_mode = on
archive_command = 'cp %p /backup/wal/%f'
```

**S3 File Storage**:
- Enable S3 versioning for file recovery
- Configure lifecycle policies for cost optimization
- Regular S3 bucket sync to backup location

---

### Monitoring

**Key Metrics**:
- Database: Connection count, query latency, table sizes
- PostgREST: Request rate, error rate, response time
- Frontend: Page load time, API call latency
- File Storage Microservices (v0.10.0+):
  - Thumbnail Worker: Processing time per file, memory usage, failed jobs
  - River Queue: Monitor `metadata.river_job` for stuck jobs (state = 'running' for >10 min)

**Recommended Tools**:
- Database: pg_stat_statements, pg_stat_activity
- APM: New Relic, Datadog, or Grafana + Prometheus
- Logs: ELK stack or CloudWatch

---

## PWA Support

> **Version**: v0.69.0+

Civic OS supports optional Progressive Web App (PWA) features — app shell caching for fast repeat loads and "Add to Home Screen" installability. PWA is **off by default** and opt-in per instance.

### Enabling PWA

Set `PWA_ENABLED=true` in your Docker deployment:

```yaml
# docker-compose.yml
services:
  frontend:
    environment:
      PWA_ENABLED: "true"
      APP_TITLE: "My Civic App"       # Browser tab title
      PWA_APP_NAME: "My Civic App"    # Manifest name + install banners (optional, defaults to APP_TITLE)
```

| Variable | Default | Description |
|----------|---------|-------------|
| `PWA_ENABLED` | `false` | Enable/disable PWA features |
| `PWA_APP_NAME` | `APP_TITLE` | App name shown in manifest and install banners. Falls back to `APP_TITLE`, then `"Civic OS"`. Set this when you want the installed app name to differ from the browser tab title. |

### Icon Requirements

Place PNG icons in the container's `/usr/share/nginx/html/assets/icons/` directory (or mount a volume):

| File | Size | Purpose |
|------|------|---------|
| `icon-192x192.png` | 192×192 | Android install icon |
| `icon-512x512.png` | 512×512 | Splash screen |
| `icon-maskable-512x512.png` | 512×512 | Adaptive icon (safe zone) |

### HTTPS Requirement

Service workers require HTTPS in production (localhost is exempt for development). Ensure your deployment uses SSL/TLS.

### What Gets Cached

Only the **app shell** (HTML, CSS, JS, static assets) is cached by the service worker. **No API data is cached** — all PostgREST requests always go to the network, ensuring data is always fresh.

### User-Facing Features

When PWA is enabled:
- **Install banner**: Appears on first visit, dismissable (remembered via localStorage)
- **Settings install**: "Install App" option in Settings > Preferences (survives banner dismissal)
- **Update toast**: "A new version is available — Reload" when a new deployment is detected
- **Offline banner**: Warning bar when the device loses network connection (works regardless of PWA setting)
- **Theme-color**: Mobile address bar and PWA title bar match the user's selected DaisyUI theme

### Disabling PWA After Enable

When `PWA_ENABLED` is set back to `false`, the frontend automatically unregisters any existing service workers on the next page load, ensuring a clean transition.

### Architecture

See `docs/notes/PWA_DESIGN.md` for detailed architecture, security considerations, and design decisions.

---

## Maintenance Mode

> **Version**: v0.76.0+

Civic OS supports two maintenance modes to protect data integrity during deployments and database migrations. A single `MAINTENANCE_MODE` environment variable controls enforcement across all services (PostgREST, frontend, MCP server, and worker).

### Modes

| Mode | User Experience | API Behavior | Use Case |
|------|----------------|-------------|----------|
| `off` (default) | Normal operation | All requests allowed | -- |
| `readonly` | Warning banner, write controls hidden | GET allowed, POST/PATCH/PUT/DELETE return 503 | Schema migration, DB maintenance |
| `full` | Full-screen maintenance overlay | All requests return 503 | Database transition, major migration |

### Enabling Maintenance Mode

Set the `MAINTENANCE_MODE` environment variable and restart affected services:

```bash
# In your .env file
MAINTENANCE_MODE=readonly
MAINTENANCE_MESSAGE="Scheduled maintenance in progress"

# Restart PostgREST to enforce at API level
docker compose up -d postgrest

# Optionally restart frontend for immediate static detection
docker compose up -d frontend
```

### Disabling Maintenance Mode

```bash
# In your .env file
MAINTENANCE_MODE=off

# Restart services
docker compose up -d postgrest frontend
```

### Admin Bypass

Users with the `admin` role can access the system normally during maintenance. They see a distinctive info banner indicating maintenance is active but are not restricted. This allows administrators to verify the system works after a migration before opening it to all users.

### Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `MAINTENANCE_MODE` | `off` | Maintenance mode: `off`, `readonly`, or `full` |
| `MAINTENANCE_MESSAGE` | (none) | Optional message displayed in banners and overlay |

`MAINTENANCE_MODE` is consumed by PostgREST (via `PGRST_APP_SETTINGS_MAINTENANCE_MODE`), the frontend container (via `docker-entrypoint.sh`), and the consolidated worker. The MCP server does not need an env var — it detects maintenance from PostgREST responses. `MAINTENANCE_MESSAGE` is consumed by the frontend only.

### VPS Deployment with Maintenance

The deploy script supports automatic maintenance wrapping:

```bash
./deploy.sh --maintenance          # Enables readonly during migration
./deploy.sh --maintenance --payments  # With payment worker
```

### How Detection Works

Each client detects maintenance through PostgREST responses:

- **Frontend (active users)**: Detected instantly via PostgREST response headers on every API call (HTTP interceptor reads `X-Maintenance-Mode` header and 503 status)
- **Frontend (idle users)**: Detected within 30 seconds via `/maintenance.json` polling (static file written by `docker-entrypoint.sh`)
- **Frontend (fresh page loads)**: Detected immediately if the frontend container was restarted with the env var (first poll fires on app init)
- **MCP server**: Detected on any tool call that hits PostgREST — 503 with `PT503` error code triggers a typed `MaintenanceError` that produces an LLM-friendly tool response

### Worker Behavior

The consolidated worker reads `MAINTENANCE_MODE` at startup. In `readonly` or `full` mode, it blocks and waits for a restart signal instead of starting the River job queue. This prevents background jobs (notifications, file processing, user provisioning) from running while the database schema may be in flux.

Restart the worker after clearing the maintenance env var to resume processing.

### MCP Server Behavior

The MCP server detects maintenance mode from PostgREST 503 responses (no env var needed). In `readonly` mode, read tools (`list_records`, `get_record`, `search`) work normally while write tools (`create_record`, `update_record`, etc.) return clear error messages explaining that reads still work but writes are blocked. In `full` mode, all tools return a maintenance message. The LLM client can then adjust its behavior — e.g., switching to read-only queries during readonly maintenance.

### Custom Maintenance Messages

The optional `MAINTENANCE_MESSAGE` env var allows operators to provide context:

```bash
MAINTENANCE_MODE=readonly
MAINTENANCE_MESSAGE="Upgrading to v0.77.0 — estimated 15 minutes"
```

The message appears in the maintenance banner (readonly mode) and full-screen overlay (full mode). The message is displayed as-is and is not translated, since it is operator-provided per-deployment context.

### Recommended Deployment Sequence

```
1. Set MAINTENANCE_MODE=readonly in .env
2. Restart PostgREST (enforces API restrictions)
3. Restart frontend (updates /maintenance.json for idle users)
4. Stop worker (prevents background processing)
5. Run database migrations
6. Verify migrations succeeded
7. Set MAINTENANCE_MODE=off in .env
8. Restart PostgREST, frontend, worker
```

### Architecture

See `docs/notes/MAINTENANCE_MODE_DESIGN.md` for detailed architecture, dual detection mechanisms, security considerations, and design decisions.

---

## MCP Server

The MCP (Model Context Protocol) server lets LLMs interact with a Civic OS instance through structured tools — browsing entities, querying records, creating/updating data, and executing entity actions. It acts as a semantic API adapter over PostgREST, using the same JWT auth and RLS permissions as the web frontend.

### Setup

**Local development (stdio transport):**

```bash
cd tools/mcp-server
npm install && npm run build
POSTGREST_URL=http://localhost:3000 CIVICOS_TOKEN=<jwt> npm start
```

**Claude Desktop configuration** (`claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "civic-os": {
      "command": "npx",
      "args": ["@civic-os/mcp-server", "--url", "http://localhost:3000", "--token", "<your-jwt>"]
    }
  }
}
```

**Docker deployment** (add to your instance's docker-compose):

```yaml
mcp-server:
  image: ghcr.io/civic-os/mcp-server:${VERSION}
  environment:
    POSTGREST_URL: http://postgrest:3000
    MCP_TRANSPORT: http
    MCP_PORT: 3001
    # Optional: enable OAuth discovery for MCP clients
    KEYCLOAK_URL: http://keycloak:8080
    KEYCLOAK_REALM: civic-os
    MCP_PUBLIC_URL: https://your-instance.civic-os.org/_/mcp
  depends_on:
    postgrest:
      condition: service_healthy
  healthcheck:
    test: ["CMD", "wget", "-qO-", "http://localhost:3001/health"]
    interval: 30s
    timeout: 5s
    retries: 3
  restart: unless-stopped
  deploy:
    resources:
      limits:
        memory: 64M
        cpus: '0.25'
```

The container uses Bun runtime (~97 MB image, ~30 MB RAM) and defaults to HTTP transport mode. Add a Caddy route to expose it:

```
handle_path /_/mcp/* {
    reverse_proxy mcp-server:3001
}
```

### Authentication

The MCP server forwards the JWT token to PostgREST as `Authorization: Bearer <jwt>`. It does **not** verify the token — PostgREST + `metadata.check_jwt()` handle verification against Keycloak's JWKS.

**Two ways users connect** (both result in Bearer tokens on every request):

1. **Pre-configured token**: User obtains a Keycloak JWT (via Direct Access Grant, Client Credentials, or copying from browser dev tools) and pastes it into their MCP client config. Works with any MCP client.

2. **OAuth 2.1 auto-flow** (requires `KEYCLOAK_URL` config): MCP client discovers Keycloak via `/.well-known/oauth-protected-resource`, does Authorization Code + PKCE flow (user logs in via browser), gets a JWT automatically. Works with OAuth-capable MCP clients. See `docs/AUTHENTICATION.md` for Keycloak client setup.

The MCP server respects all RLS policies and permission checks. A user connecting via MCP sees exactly the same data as they would in the web UI.

**Environment variables for HTTP mode:**

| Variable | Description | Default |
|----------|-------------|---------|
| `POSTGREST_URL` | PostgREST base URL | `http://localhost:3000` |
| `MCP_TRANSPORT` | Transport mode: `stdio` or `http` | `stdio` (CLI), `http` (Docker) |
| `MCP_PORT` | HTTP server port | `3001` |
| `KEYCLOAK_URL` | Keycloak base URL (enables OAuth discovery) | — |
| `KEYCLOAK_REALM` | Keycloak realm name | `civic-os` |
| `MCP_PUBLIC_URL` | Public URL of MCP server (for OAuth metadata) | `http://localhost:3001` |

### Available Tools

| Tool | Type | Description |
|------|------|-------------|
| `list_entities` | Read | Browse entities the user has access to |
| `describe_entity` | Read | Inspect entity structure, properties, types, and available actions |
| `list_actions` | Read | See available entity actions with parameter requirements |
| `list_records` | Read | Query/filter/search records with FK embedding and pagination |
| `get_record` | Read | Full record detail with resolved FK values and available actions |
| `search` | Read | Full-text search across all searchable entities |
| `create_record` | Write | Create record with FK display name resolution |
| `update_record` | Write | Update record with FK display name resolution |
| `execute_action` | Write | Run entity actions (RPCs with business logic) |
| `add_note` | Write | Add a note to any entity with notes enabled |
| `get_status_workflow` | Read | View status values and allowed transitions |

### Name Resolution

All tools resolve human-readable names to database identifiers:

- **Entities**: "Time Entry" or "time_entries" → `time_entries`
- **Columns**: "Client" or "client_id" → `client_id`
- **FK values**: "Website Redesign" → queries the target table, returns the matching ID
- **Statuses**: "Active" → looks up `metadata.statuses` scoped by `entity_type`, returns the status ID
- **Categories**: "Email" → same entity_type-scoped pattern as statuses
- **Actions**: "Approve" → matches by `display_name` or `action_name`

Ambiguous matches return an error with candidate suggestions.

**Important:** Status and Category resolution is entity_type-scoped. The shared `metadata.statuses` table can have "Active" for both clients and projects — these are different status rows with different IDs. The MCP server uses `resolveStatus(entity_type, name)` to match the correct one. Generic FK resolution (`resolveForeignKeyValue`) queries the target table without entity_type scoping and is used only for regular foreign key columns.

### Tool Behaviors

#### list_records

- **Includes ID when available**: The `id` column is included in the PostgREST select string when the entity has one. Junction tables with composite primary keys (no `id` column) skip this. This gives LLM consumers the record identifiers needed for follow-up calls.
- **FK embedding**: Foreign key columns are automatically embedded via PostgREST `?select=` syntax, returning display names instead of raw IDs.
- **Filter resolution**: Filters on Status and Category columns use entity_type-scoped resolution. Filters on FK columns use async PostgREST queries against the target table. The `in` operator supports arrays with mixed name/ID values.
- **Same-column range filters**: Multiple conditions on the same column (e.g., date ranges) use PostgREST `and=()` syntax to avoid query param key collisions.
- **Operator guards**: `like`/`ilike` on FK, Status, or Category columns returns an early error explaining the column stores IDs. Suggests using `eq` with exact name or the `search` parameter.
- **Pagination**: 416 Range Not Satisfiable is caught and returns a friendly message instead of a raw error.

#### get_record

- **Available actions**: Lists actions the user has permission to execute and whose `visibility_condition` passes for the record's current state. Actions with failing `enabled_condition` are shown but marked disabled with the `disabled_tooltip`.
- **Timestamp formatting**: `created_at` and `updated_at` are appended as formatted timestamps (e.g., "Jan 15, 2024, 05:30 AM") when not already included in detail properties.
- **Notes teaser**: When `enable_notes = true`, shows note count and most recent note (author, timestamp, content preview) with a pointer to `list_notes` for the full history.

#### create_record / update_record

- **Not-null errors**: Postgres `23502` errors are intercepted and column names resolved to display names (e.g., "Required field 'First Name' is missing").
- **Empty display_name guard**: Empty or whitespace-only `display_name` values are converted to `null`, triggering the NOT NULL constraint with a friendly error.

#### execute_action

- **Condition evaluation**: Before calling the RPC, the tool fetches the current record with full FK embedding and evaluates `visibility_condition` and `enabled_condition`. Conditions support dot-notation paths like `status_id.status_key` for checking embedded FK fields.
- **Diagnostic errors**: When a condition fails, the error message explains what went wrong — e.g., `status_id.status_key is "completed", expected "pending"` — and suggests using `get_record` to see available actions. For `enabled_condition` failures, the integrator's `disabled_tooltip` is used when configured.
- **Parameter resolution**: Action parameters with FK, Status, or Category types are resolved from display names to IDs automatically. Resolution errors are surfaced with available values listed.

#### list_notes

- **Pagination**: Supports `limit` and `offset` for paginating through notes. Returns note count via `count=exact`.
- **Record validation**: Verifies the target record exists before querying notes, distinguishing "no notes" from "record not found".
- **Content normalization**: Literal `\n` sequences (common LLM serialization artifact) are converted to actual newlines.

### Concurrency Model

> **Note (2026-09-01):** This section previously described ETag-based optimistic concurrency. PostgREST does not support native HTTP ETags ([issue #1176](https://github.com/PostgREST/postgrest/issues/1176), open since 2018). The MCP server's ETag code was removed in v0.72.3.

The MCP server uses a **last-write-wins** model for `update_record`. Best practice is to always call `get_record` before `update_record` to see current state. Entity Actions (`execute_action`) are atomic RPCs and are preferred for status changes and workflow transitions.

### Database Role for MCP

For read-only MCP access (e.g., reporting or analytics LLM agents), create a dedicated role:

```sql
CREATE ROLE civic_os_mcp_readonly WITH LOGIN PASSWORD 'secure-password';
GRANT web_anon TO civic_os_mcp_readonly;
GRANT USAGE ON SCHEMA public TO civic_os_mcp_readonly;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO civic_os_mcp_readonly;
```

`SELECT` grants alone do not make a login role read-only: PostgreSQL grants `TEMPORARY` on every database to `PUBLIC`, and creating temporary objects is enough to exploit CVE-2026-6460. Since v0.91.0 the migrations revoke it on the Civic OS database. Revoke it on the cluster's other databases too, as a superuser (`REVOKE TEMPORARY ON DATABASE postgres, template_postgis FROM PUBLIC;`, naming the databases the v0.91.0 deploy notice lists), and never grant `TEMPORARY` to this role. See `docs/notes/CVE_2026_6460_RESPONSE.md`.

For full CRUD access, use the same `authenticated` role as the web frontend by authenticating through Keycloak.

See `tools/mcp-server/README.md` for full setup documentation and `docs/notes/MCP_SERVER_DESIGN.md` for architecture details.

---

## Planned Core Features

The features below have completed design documents but are **not yet implemented**. They are listed here so that instance designers can anticipate core capabilities and avoid building custom workarounds for problems that will have framework-level solutions.

When designing an instance, consider whether any of these planned features would serve your use case. Building a custom version of something the framework will provide natively creates migration friction and duplicated maintenance.

> **Status key**: *Ready* = design finalized, implementation next. *Designed* = design complete, not yet scheduled. *Proposed* = architecture explored, awaiting prioritization. *Research* = solution space mapped, no single design chosen.

### Setup Task Checklist — Ready

**Setup Task Checklist** (`metadata.setup_tasks`): A metadata-driven admin page at `/setup` that guides the first admin through required configuration. Automatic completion detection via live checks (`record_count`, `config_set`, `rpc_check`, `manual`), `returnTo`-based walkthrough flow, regression warnings when completed data is deleted, and a database-driven guard that activates only when tasks exist. Its companion, the instance config store, shipped in v0.79.0 (see [Instance Configuration](#instance-configuration-v0790)); `config_set` checks will read it.

**Instance design impact**: If your instance needs first-run configuration (naming the org, adding staff, setting up locations), wait for this rather than building a custom onboarding flow. Seed `metadata.setup_tasks` rows in your init script to define the checklist.

See `docs/notes/INSTANCE_SETUP_DESIGN.md` (Part 2) for the full design.

### Custom Pages — Designed

Mixed read/write pages that load from a context RPC and submit to a target RPC. Custom page configuration lives in a dedicated `metadata.custom_pages` table (separate from `metadata.entities`). A VIEW defines the page shape with `is_readonly` per-property flags controlling which fields are display vs. input. The submit payload is auto-discovered via RPC parameter introspection. Custom pages use short, human-friendly URLs at `/p/:slug` (and `/p/:slug/:id`), where the slug is configured via `page_slug` on `metadata.custom_pages`.

**Instance design impact**: If you need pages that show read-only context alongside editable inputs (e.g., a check-in tablet showing child info while recording attendance, or a work order form displaying client history), this will handle it natively. Currently requires a standalone Angular component or a Virtual Entity with INSTEAD OF triggers.

See `docs/notes/CUSTOM_PAGES_DESIGN.md` for the full design.

### Soft Delete (Archive) — Designed

Convention-based reversible record archival. Any table with a `deleted_at TIMESTAMPTZ` column automatically gets soft delete behavior: "Delete" becomes "Archive" in the UI, archived records are hidden via RLS (visible only to users with DELETE permission), and an "Archived" toggle on List pages lets authorized users browse and restore records.

**Instance design impact**: If your instance requires audit trails, accidental deletion recovery, or compliance-driven data retention, wait for this rather than building custom `is_active` flags or terminal statuses as a deletion substitute. Enable via `SELECT enable_soft_delete('your_table')`.

See `docs/notes/SOFT_DELETE_DESIGN.md` for the full design.

### Optimistic Concurrency Control — Proposed

Conflict detection for Edit pages. When two users edit the same record concurrently, the second save receives a 412 error with a "record was modified" message, instead of silently overwriting the first user's changes.

> **Note (2026-09-01):** The original design assumed PostgREST supports native HTTP ETags. This turned out to be incorrect ([PostgREST issue #1176](https://github.com/PostgREST/postgrest/issues/1176)). The implementation will use a database-level approach (e.g., `updated_at` timestamp column or `row_version` integer) instead.

**Instance design impact**: Relevant for multi-editor instances (multiple case workers, site leads at different locations). Single-user instances are unaffected. Will require a per-table opt-in column.

See `docs/notes/ETAG_CONCURRENCY_DESIGN.md` for the original design and alternative approaches.

### System Timezone Unification — Proposed (v1.0)

A single `SYSTEM_TIMEZONE` environment variable (IANA format) that unifies timezone handling across the Angular frontend, PostgREST API (`Prefer: timezone` header), and Go worker. Currently each layer makes its own assumptions — the browser uses local time, PostgREST returns UTC, and the worker uses `NOTIFICATION_TIMEZONE`.

**Instance design impact**: If your instance operates in a single timezone (most municipal/civic deployments), this eliminates timezone inconsistencies between UI display, exported spreadsheets, and notification timestamps. No schema changes — configure via Docker env var.

See `docs/notes/SYSTEM_TIMEZONE_DESIGN.md` for the full design.

### Document Templates (PDF Generation) — Ready

Fill DOCX/DOTX templates with entity data and convert to PDF via Gotenberg. Mirrors the notification template architecture: integrator writes a `SECURITY INVOKER` RPC that builds JSONB data (with RLS), calls `generate_document()`, and a River worker renders the template and stores the output.

**Key capabilities**:
- Same `{{.Entity.field}}` / `{{range}}` / `{{if}}` Go template syntax as email templates
- Same formatters (`formatMoney`, `formatDateTime`, `formatPhone`, etc.)
- Dynamic images via `{{image .Entity.photo 200 150}}`
- Template DOCX stored in S3 via the existing file system; generated PDFs stored the same way
- Trigger via Entity Action buttons, status transitions, or any RPC
- `metadata.generated_documents` audit table tracks every generation with version history
- Gotenberg is optional — filled DOCX output works without it

**Instance design impact**: If your instance needs to generate permits, certificates, letters, invoices, contracts, or any other document from entity data, this will handle it natively. Templates are authored in Word/LibreOffice by non-technical users. Currently requires a custom external document generation pipeline.

See `docs/notes/DOCUMENT_TEMPLATE_DESIGN.md` for the full design.

### Notification Contacts — Designed

Decouple notification recipients from user accounts. A `notification_contacts` table becomes the canonical recipient identity, enabling email/SMS to non-users (borrowers, applicants, community contacts) without creating Keycloak accounts. Phone-level TCPA opt-out tracking replaces per-user tracking.

**Instance design impact**: If your instance needs to notify people who don't log in (e.g., sending appointment reminders to clients, permit status updates to applicants), this eliminates the need to provision dummy user accounts. Currently, `send_email()` supports arbitrary addresses but SMS requires a `civic_os_users` record.

See `docs/notes/NOTIFICATION_CONTACTS_DESIGN.md` for the full design.

### Read Audit (Access Logging) — Designed

Server-side audit of read operations for government and law-enforcement deployments. Uses pgAudit (object mode) for capture, PostgREST `db-pre-request` for user attribution, and the Go worker for log-to-table transport. The audit record is established entirely by PostgreSQL configuration — no reliance on client behavior.

**Instance design impact**: If your deployment requires CJIS-style access logging ("who viewed which record"), this will be a framework feature. Enable per-entity via a metadata flag. Requires pgAudit extension on the PostgreSQL server.

See `docs/notes/READ_AUDIT_DESIGN.md` for the full design.

### Federation — Research

Cross-instance data sharing protocol for networks of Civic OS instances. Outbound data projections with schema mapping, batch or real-time cadence, and hub-spoke or peer-to-peer topologies. Design space explored; awaiting first real customer requirement to define initial scope.

**Instance design impact**: If you're designing a multi-site deployment where each site runs its own instance but a central office needs aggregated reporting, federation will handle this natively. Currently requires custom ETL or shared database access.

See `docs/notes/FEDERATION_DESIGN.md` for the design exploration.

### Third-Party System Sync — Research

Solution space research covering 16 approaches across 6 categories (pull-based polling, push-based triggers, webhook inbound/outbound, ETL, bidirectional sync, real-time streaming) for synchronizing external SaaS systems with Civic OS. Builds on existing infrastructure (River jobs, scheduled jobs, Stripe webhook handler).

**Instance design impact**: If your instance needs to sync with an external CRM, case management system, or government database, review the research doc to understand what's possible today with existing infrastructure vs. what will require new framework support.

See `docs/notes/THIRD_PARTY_SYNC_DESIGN.md` for the full research.

---

## Additional Resources

- **CLAUDE.md** - Developer quick-reference for building Civic OS apps
- **docs/deployment/PRODUCTION.md** - Production deployment guide
- **docs/AUTHENTICATION.md** - Keycloak setup and RBAC configuration
- **docs/development/FILE_STORAGE.md** - File storage architecture and setup
- **docs/development/GO_MICROSERVICES_GUIDE.md** - Go microservices architecture (River job queue)
- **docs/development/CALENDAR_INTEGRATION.md** - Calendar system implementation
- **docs/development/IMPORT_EXPORT.md** - Import/Export specification
- **docs/notes/DASHBOARD_DESIGN.md** - Dashboard system architecture
- **docs/notes/I18N_DESIGN.md** - Multi-language (i18n) system architecture
- **docs/notes/PWA_DESIGN.md** - PWA architecture and design decisions
- **docs/notes/MCP_SERVER_DESIGN.md** - MCP server architecture and design decisions
- **tools/mcp-server/README.md** - MCP server setup, tools reference, and deployment
- **postgres/migrations/README.md** - Sqitch migrations guide

For questions or support, see the project README or file an issue on GitHub.
