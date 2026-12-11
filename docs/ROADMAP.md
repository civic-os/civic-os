# Civic OS Roadmap

This document outlines the development roadmap for Civic OS, organized by phases as described in the [Civic OS Vision](https://github.com/civic-os/vision).

## Phase 1: Development Tools

### Schema
- [x] Build Entity metadata table
- [x] Build Property metadata table
- [x] Build out User table with public and private fields
- [x] Show related Entities (inverse relationships)
- [x] Allow one-to-many and many-to-many Properties
- [x] Build scheme for editable Properties, default values, etc.
- [x] Add Form Validation Messages
- [x] Allow sorting/layout of Property Views/Lists
- [x] Add User Profile and management (via Keycloak account console)
- [x] Add Login/Logout Screens (uses Keycloak Auth)
- [x] Add File/Image data types (S3-based with thumbnails)
- [x] Add File Administration page with tiered RLS and storage stats (`/admin/files`)
- [x] Signed file URLs (v0.88.0: files private by default, URLs signed in PostgreSQL after RLS and expiring, uploads issued by the database, only static assets public; write-only secret keys in instance config for the S3 credentials)
- [x] Live update page as Schema is updated
- [x] Add Color PropertyType
- [x] Configurable Entity Menu (v0.81.0: nested headings, hiding, labels and translations via `metadata.menu_nodes` and the `/admin/menu` editor; plural names are labels you set per node)
- [ ] **Time PropertyType** - Add `Time` to `EntityPropertyType` for PostgreSQL `time` columns. Render native `<input type="time">` on Create/Edit, formatted display on Detail/List. Currently `time` falls through to `Unknown` and is not editable. *(Identified via FFSC incident_reports.incident_time)*
- [ ] **View-chain FK inference** - `schema_view_relations_func()` should follow an output column through intermediate views to the base table, as PostgREST does (PostgREST resolves chains of views to any depth). Intermediate views are often unregistered in `metadata.entities`, and since v0.76.10 the function parses registered views only, so the chain walk must parse unregistered intermediate views on demand.
- [ ] **Computed-relationship FKs for views** - Support PostgREST computed relationships (a `SETOF <table> ROWS 1` function over the view's row type) so cast, computed and UNION view columns can render as links. Needs (a) a `join_schema` override in `metadata.properties` / `schema_properties`, since the column mapping cannot be read from `pg_proc` without parsing the function body, and (b) the select builder embedding by function name, because PostgREST ignores the hint for computed relationships. The current `col:table!col` syntax works only when the function is named after the table, and breaks for two columns pointing at the same table (e.g. `created_by` and `assigned_to` to `civic_os_users`).
- [x] **Cascading Dropdowns** (v0.44.0) - Implemented via `depends_on_columns` and `options_source_rpc`. See Neighborhood Hub example.
- [x] **M:M on Create/Edit Pages** - Inline M:M editor with `show_inline` flag (v0.46.0). Split-panel search modal with buffered save on Edit/Create pages. Coordinated save pipeline (entity PATCH/POST → sequential M:M mutations) with progress display in success modal.
- [x] **Dependent/Filtered M:M Options** - `options_source_rpc` on M:M columns (v0.44.0) + search modal integration (v0.46.0). RPC filters eligible options; modal provides rich multi-select UI within the filtered set.

#### List Pages
- [X] Add pagination
- [x] Add text search as an indexed column and toggle-able search box
- [x] Add Map view for List pages
- [x] Add Calendar view for List pages (TimeSlot property type with FullCalendar integration)
- [x] Add Sortable columns and default sort
- [x] Add filter-able columns (mostly FK fields, but also expand to other indexed fields like datetime)
- [x] Add spreadsheet Import/Export capabilities
- [x] Add iCal subscription feeds for calendar apps to subscribe to events (v0.27.0)

### Roles
- [x] Build Roles/Permissions schema
- [~] Give Roles display name, description (schema fields and create UI exist; no edit UI for existing roles yet)
- [x] Allow creation of Roles on the Permissions screen (or a role-specific screen)
- [x] **Role Delegation** (v0.31.0) - Admin-configurable matrix controlling which roles can assign which other roles
  - [x] `metadata.role_can_manage` table with RLS policies
  - [x] `set_role_can_manage()` / `get_role_can_manage()` RPCs
  - [x] Delegation matrix UI on Permissions page (checkbox grid)
  - [x] Delete custom roles from Permissions page
  - [x] Keycloak role sync (create/delete realm roles via Go worker)
- [~] **User Provisioning** (v0.31.0) - Admin/manager user creation with async Keycloak sync
  - [x] `metadata.user_provisioning` table with status tracking (pending → processing → completed/failed)
  - [x] `managed_users` UNION view combining active users + provisioning records
  - [x] INSTEAD OF triggers for view-based INSERT/UPDATE
  - [x] Go worker: create Keycloak user, assign roles, sync to `civic_os_users`
  - [x] User Management page (`/admin/users`) with search, status filter, create modal
  - [x] Role assignment/revocation RPCs with delegation enforcement
  - [x] Edit existing users (change name, phone; email read-only; enable/disable deferred)
  - [x] Edit user roles inline from user management page (assign/revoke roles per user)
  - [x] Bulk user import from CSV/Excel via the import modal

### Workflow
- [x] Build table structure for attaching workflow to Entity (Status system v0.15.0, status_transitions v0.33.0)
- [x] Status Admin UI (`/admin/statuses`) - Manage status types, values, and transitions (v0.40.0)
- [x] Category Admin UI (`/admin/categories`) - Manage category groups and values (v0.40.0)
- [ ] State diagram tab on Status Admin (JointJS statechart: colored status nodes, transition edges)
- [ ] Build Trigger rules to restrict transitions (`status_transitions` table exists but frontend doesn't filter status dropdowns)
- [ ] Create Override Workflow permission
- [ ] Limit UI Selectors based on Workflow
- [ ] Set up Record Defaults (On Create)

### Categorization
- [ ] **Tag System** - First-class M:M categorization using the Category system
  - [ ] Tags as Type values assignable to entities via framework-managed junction tables
  - [ ] Colored badge display with multi-select UI on Detail/Edit pages
  - [ ] Admin management of tag categories (reuses Type admin UI)
  - [ ] Use case: `broader_impact_categories` in broader-impacts example currently requires a standalone table + junction table per entity; a Tag system would centralize this

### Logic
- [x] **Entity Action Buttons** (v0.18.0) - Metadata-driven action buttons on Detail pages that execute PostgreSQL RPC functions
  - [x] Database schema (`metadata.entity_actions`, `metadata.entity_action_roles` tables) and migration
  - [x] Per-action permission system with role mapping (v0.18.1 refactor, managed via Permissions page)
  - [x] Conditional visibility and disabled state (JSONB expressions evaluated client-side)
  - [x] RPC-driven post-action behavior (messages, navigation, refresh controlled by return value)
  - [x] Frontend integration (ActionBarComponent with overflow, confirmation modals, loading states)
  - [x] Example implementation in community-center (Approve/Deny/Cancel reservation workflow)
  - [ ] User context in visibility/enabled conditions (e.g., `$user.role`, `$user.id` for ownership checks)
  - [ ] **Multi-select action parameters** - Extend `metadata.entity_action_params` to support `multi_select` / `checkbox_list` parameter types, enabling composite actions that create a parent record + M:M associations in one RPC call (e.g., "Refer Client" action creates referral + selects service categories in a single modal). *(Identified via IC pilot)*

- [x] **First-Class Notes System** - Polymorphic notes for any entity (v0.16.0, see `docs/development/ENTITY_NOTES.md`)
  - [x] Database schema (`metadata.entity_notes` table, polymorphic design)
  - [x] `create_entity_note()` RPC for manual and trigger-generated notes
  - [x] Metadata configuration (`enable_notes` on `metadata.entities`)
  - [x] RLS policies (read access follows entity, edit own notes, admin override)
  - [x] Frontend component (notes section on Detail pages, simple formatting)
  - [x] Example trigger for status change notes

- [x] **Recurring Time Slots** (v0.19.0) - RFC 5545 RRULE-based recurring schedules for time-slotted entities
  - [x] Database schema (`time_slot_series_groups`, `time_slot_series`, `time_slot_instances` tables)
  - [x] RRULE validation with DoS prevention (max occurrences, horizon limits)
  - [x] Series management UI (`/admin/recurring-schedules`) for editors/admins
  - [x] Go worker for background instance expansion
  - [x] Edit scope dialogs (this only, this and future, all)
  - [x] Conflict preview before series creation
  - [ ] Calendar integration showing recurring series badges

### Dashboards (Phased Development)
- [x] **Phase 1 - Core Infrastructure**: Database schema, widget registry, markdown widget, static dashboard with navigation
- [x] **Phase 2 - Dynamic Widgets**: Filtered list widget, map widget with clustering, calendar widget, auto-refresh infrastructure
- [x] **Static Assets & Image Widget** (v0.38.0): Upload images with responsive breakpoint crops (desktop 16:9, tablet 4:3, mobile 1:1), art-directed `<picture>` display widget, crop presets (Hero Banner, Card Image, Square Only), freeform aspect ratio with lock/unlock toggle, crop position memory across breakpoint navigation. Admin page at `/admin/static-assets`.
- [ ] **Phase 3 - Management**: Dashboard management UI, widget editor, user preferences, global filter bar
  - [x] **Role-based default dashboards** (v0.37.0) - `metadata.dashboard_role_defaults` table so different roles land on different dashboards (e.g., staff → Staff Portal, managers → Admin Overview)
  - [x] **Role-based dashboard visibility** (v0.80.3) - `metadata.dashboard_roles` grants roles access to a non-public dashboard (`show`) or makes it their landing dashboard (`default`); one rule shared by the RPCs and RLS; `set_dashboard_roles()` for admins
- [ ] **Phase 4 - Polish**: Drag-and-drop reordering, dashboard templates, embedded links, mobile optimizations
- [~] **Phase 5 - Advanced Widgets**: Stat cards, charts, query results
  - [x] Chart widget (grouped bar via Unovis, v0.61.0)
  - [ ] Stat cards (backend aggregation required)
  - [ ] Query results from views
- [~] **Phase 6 - Permissions**: Role-gated dashboards, widget-level permissions, private dashboards
  - [x] Role-gated dashboard visibility (v0.80.3, through `metadata.dashboard_roles`; see Phase 3)
  - [x] Dashboards reachable by link but unlisted in the selector (v0.82.0, `show_in_selector`)
  - [ ] Widget-level permissions
  - [ ] Private dashboards

### General
- [~] **ADA/WCAG Compatibility** - ~60% complete (Phases 1-3 done)
  - [x] Testing infrastructure (pa11y, Lighthouse; visual regression via Playwright screenshots in `tests/e2e/`, BackstopJS removed)
  - [x] ARIA labels on all icon buttons
  - [x] Skip navigation link
  - [x] Form label associations and validation announcements
  - [x] Table semantics (caption, scope, aria-sort)
  - [x] ARIA live regions for loading/errors
  - [x] Keyboard navigation for table rows
  - [x] Modal focus management (native `<dialog>` + `showModal()`)
  - [ ] Color contrast fixes (3 issues)
  - [ ] Focus indicators and Phase 4 polish items
  - See `docs/development/ACCESSIBILITY_WCAG.md` for details
- [x] Allow Angular app to be configured at container runtime (for flexible deployments)
- [x] Save selected Theme in localstorage and use on reload
- [x] Allow user profile editing (via Keycloak account console with JWT sync)
- [x] Self-service "My Profile" page with profile extensions, completion guard, and related records (v0.65.0)
- [x] View other users' profiles by ID with permission-gated editing (v0.65.0)
- [ ] Profile extension data in user import/export (1:1 extension columns merged into user CSV)
- [x] App and Database update deployments
- [x] Automatically assign new users the "user" role
- [x] Title updates (v0.42.0 - APP_TITLE/FAVICON_URL env vars via Angular runtime config)
- [~] Application Logging from frontend and pattern for SQL logging
  - [x] HTTP error tracking interceptor with Matomo analytics (v0.65.5)
  - [ ] Structured frontend logging service (beyond ad-hoc console.log)
  - [ ] SQL-side logging pattern
- [x] Application Analytics (external Matomo integration; see Phase 3 for built-in analytics engine)
- [x] **Instance Config Store** (v0.79.0) - Named key:value table (`metadata.instance_config`) for application-level configuration with `get_config()` for RPCs, VIEWs and notification templates, and an admin page at `/admin/config`. The Tier 2 runtime values (title, theme, locales, SMS, Matomo, map defaults, Stripe publishable key) moved from ENV to the database, seeded from ENV into NULL rows on each deploy. See `docs/notes/INSTANCE_SETUP_DESIGN.md`.
- [ ] **Setup Task Checklist** - Metadata-driven admin page (`/setup`) guiding first admin through required configuration with automatic completion detection, `returnTo`-based walkthrough flow, and regression warnings. Database-driven guard activation. See `docs/notes/INSTANCE_SETUP_DESIGN.md`.
- [ ] Move api functionality (views, functions, rpcs) into `api` schema that is also accessible via postgrest

## Phase 2: Introspection Tools

### Schema
- [x] Build automatic generation of Entity Relationship Diagrams showing how schema works
- [x] Permit other relationship types (one-to-one, many-to-many)
- [x] **ERD Interactive Features (Complete)** - Schema Editor with JointJS-based visualization
  - [x] Zoom controls (zoom in, zoom out, zoom to fit)
  - [x] Pan with Shift+drag
  - [x] Click to select entities
  - [x] Drag to reposition entities
  - [x] M:M relationship visualization
  - [x] Theme integration (dynamic color updates)
  - [ ] **Next Steps for Phase 3 Schema Editor**:
    - [ ] Add property lists inside entity boxes (currently just display_name)
    - [ ] Show data types and constraints for each property
    - [ ] Add legend for relationship types (FK, M:M, 1:1)
    - [ ] Implement entity grouping/nesting (for modules or related entities)
    - [ ] Add search/filter for large schemas
    - [ ] Save/restore custom layout positions to user preferences
    - [ ] Export diagram as image (PNG/SVG)
    - [ ] Minimap for navigation in large schemas
- [ ] Advanced Form Validation by use of RPCs
- [x] Add Static Text blocks (v0.17.0 - markdown content via `metadata.static_text`, see `docs/development/STATIC_TEXT_FEATURE.md`)
- [x] **Markdown PropertyType** (v0.70.0) - `markdown` domain type renders as HTML via `ngx-markdown` on display, TipTap WYSIWYG editor on forms. Lazy-loaded via `@defer`. See `docs/notes/MARKDOWN_TYPE_DESIGN.md`.
- [ ] Add customizable template pages (primarily for PDF)
- [ ] Research safe database schema editing, sandboxing
- [ ] One-to-One relationship created as child record
  - [ ] Grouped on Detail Page
  - [ ] Grouped on ERD
  - [ ] Multi-step create forms
- [ ] Use postgres Schemas to builder larger, modular apps

### Workflow
- [ ] Build automatic generation of Workflow diagrams showing how workflows operate (see "State Diagram on Status Admin" above)

### Logic
- [~] **Source Code Block Visualization** (v0.29.0) - Read-only Blockly-based visualization of PL/pgSQL functions and SQL views
  - [x] Go worker parses source code via `libpg_query` and stores AST in `metadata.parsed_source_code`
  - [x] `AstToBlocklyService` maps PL/pgSQL AST nodes to custom Blockly block definitions
  - [x] `BlocklyViewerComponent` lazy-loads Blockly (~150KB gzip) with read-only workspace
  - [x] Custom block definitions (`sql-blocks.ts`) for SQL/PL/pgSQL constructs (SELECT INTO, UPDATE, IF/ELSE, DECLARE, etc.)
  - [x] Theme integration (DaisyUI light/dark with `civic-os-theme.ts`)
  - [x] Entity Code page (`/system/entity-code/:tableName`) showing functions with Source/Blocks toggle
  - [x] System Functions page (`/system/functions`) and System Policies page (`/system/policies`)
  - [x] **Documentation** at `docs/notes/CODE_BLOCK_SYSTEM_DESIGN.md` (architecture and AST node mapping reference)
  - [x] Regex fallback (`SqlBlockTransformerService`) for functions without pre-parsed ASTs
  - [ ] Interactive editing (Phase 3: remove `readOnly: true`, enable visual SQL editing)
- [x] **Schema Decisions (ADR)** (v0.30.0) - Database-native decision records for schema evolution
  - [x] `metadata.schema_decisions` table with entity/property linking
  - [x] `create_schema_decision()` RPC with supersession support
  - [x] RLS policies (authenticated read, admin write)
  - [ ] Admin browse page (`/admin/schema-decisions`) — filter, search, create via UI
  - [ ] Surface decisions on Entity Management and Property Management pages

- [ ] **Entity Actions Management Page** - Read-only view of all configured entity actions
  - [ ] List all actions grouped by entity
  - [ ] Show action configuration (visibility/enabled conditions, RPC function, button style)
  - [ ] Show role permissions for each action

### Utilities
- [x] Build notification service (v0.11.0 - database templates, River-based worker, email via AWS SES)
  - [~] **External recipient notifications** - Send email/SMS to non-system users (e.g., partners, vendors, applicants who don't have accounts).
    - [x] Email to arbitrary addresses via `metadata.send_email()` (v0.59.0) — supports `p_to_addresses TEXT[]`, `p_cc_addresses TEXT[]`, template rendering, no `civic_os_users` row required
    - [ ] SMS to non-system users
  - [~] **Multi-recipient notifications** - Send a single notification to multiple recipients (system users and/or external contacts) in one call.
    - [x] `send_email()` natively supports multi-recipient arrays (`p_to_addresses TEXT[]`, `p_cc_addresses TEXT[]`)
    - [ ] `send_notification()` still accepts single `p_user_id UUID` — needs `p_user_ids UUID[]` overload for system users

  - [~] **Trackable notifications** (v0.70.0) - Framework-level email engagement tracking, CAN-SPAM compliance, and RFC 8058 one-click unsubscribe for bulk emails
    - [x] Tracking infrastructure: `notification_tracking_tokens`, `notification_events`, `notification_settings` tables
    - [x] `is_bulk` flag on templates with auto-injection of tracking pixel, CAN-SPAM footer, unsubscribe link
    - [x] Tracking HTTP server (open/click/unsubscribe endpoints) in consolidated Go worker
    - [x] Bot detection heuristics (timing threshold, known user-agent matching)
    - [x] Aggregation VIEW (`notification_tracking_stats`) with raw and bot-filtered metrics
    - [x] User self-service bulk email management on Profile page
    - [x] Admin bulk email status in User Management edit modal
    - [ ] Click tracking link rewriting — automatic `<a href>` rewriting via HTML tokenizer to route clicks through `/t/c` endpoint
    - [ ] `rawHTML` template function — `{{ rawHTML .Entity.field }}` to bypass Go `html/template` auto-escaping for pre-formatted HTML
    - [ ] Bounce tracking — auto-insert bounce events from SMTP errors, repeated bounces auto-suppress
    - [ ] Admin notifications page (`/admin/notifications`) — delivery stats, engagement metrics, unsubscription management
    - [ ] Send throttling — River per-queue rate limits for bulk sends to avoid ISP throttling
    - [ ] A/B testing — variant templates to recipient subsets, compare via `notification_tracking_stats`
    - [ ] Campaign Performance dashboard widget — open/click rates for bulk notifications

- [ ] **Outbound Webhooks** - HTTP callbacks to external systems on entity events
  - [ ] `metadata.webhooks` table (URL, entity_type, event_type, secret, active flag)
  - [ ] Integration with causal bindings (status transitions, property change triggers)
  - [ ] HMAC signature verification for webhook consumers
  - [ ] Retry with exponential backoff via consolidated Go worker
  - [ ] Webhook delivery log with status tracking
  - [ ] Admin management UI for registering/testing webhook endpoints

- [ ] **Multi-Tenancy** - First-class support for multi-tenant applications
  - [ ] Row-level tenant isolation with `tenant_id` column and automatic RLS
  - [ ] Tenant context detection (subdomain, header, or JWT-based)
  - [ ] Tenant management UI for provisioning and configuration
  - [ ] Schema-per-tenant option for stronger data boundaries

- [ ] **Optimistic Concurrency Control** - Prevent silent overwrites on Edit pages when two users edit the same record. Originally planned via PostgREST ETags, but PostgREST does not support native ETags ([issue #1176](https://github.com/PostgREST/postgrest/issues/1176)). Will use a database-level approach (`updated_at` column or `row_version` integer) instead. See `docs/notes/ETAG_CONCURRENCY_DESIGN.md`.

- [ ] **Activity/Audit Log** - Track who changed what and when
  - [ ] Database schema (`metadata.audit_log` table, polymorphic design)
  - [ ] PostgreSQL trigger function for automatic change capture
  - [ ] JSONB diff format (`{"field": {"old": X, "new": Y}}`)
  - [ ] UI component (Activity tab on Detail pages, timeline view)
  - [ ] Filter by user, field, date range
  - [ ] RLS policies (entity-level read permissions)

- [ ] **Read Audit (Access Logging)** - Server-side audit of read operations (who viewed which record) for government/law-enforcement deployments. Pure PostgreSQL + PostgREST configuration establishes the record (no reliance on client behavior); the Go worker post-processes. See `docs/notes/READ_AUDIT_DESIGN.md`.
  - [ ] Phase 1 (config only): pgAudit object mode with `civic_os_auditor` role, `audit_reads` metadata flag + grant function, `db-pre-request` user attribution via `application_name`, deployment docs (self-hosted, RDS, DigitalOcean)
  - [ ] Phase 2: Go worker log ingestion (`LogSource` adapters: file tail / CloudWatch / DO logsink syslog), `pg_query_go` statement normalization, append-only partitioned `audit.read_log`, admin page (`/admin/read-audit`)
  - [ ] Phase 3: bespoke alert RPCs on `metadata.scheduled_jobs` (high-water-mark pattern, delivery via notification pipeline), retention jobs, optional S3/WORM raw log archive
  - [ ] Phase 4: structured alert rules (`metadata.audit_alert_rules`) with GUI management; optional RPC-gated strict mode for per-row read receipts

- [ ] **Due Date / SLA Property Type** - Time-based prioritization
  - [ ] `due_at` property type with DateTimeLocal handling
  - [ ] Overdue highlighting on List pages (visual indicator)
  - [ ] "Overdue Items" dashboard widget
  - [ ] Optional: SLA calculation from entity creation

## Phase 3: Graphical Editing Tools

### Schema
- [ ] **Build GUI editor for Entity Relationship Diagrams** - Extend Phase 2 Schema Editor with editing capabilities
  - [ ] Right-click context menus for entities and relationships
  - [ ] Add new entity modal with property definitions
  - [ ] Edit entity properties (name, display_name, description)
  - [ ] Add/edit/delete properties within entities
  - [ ] Create relationships by dragging between entities
  - [ ] Edit relationship properties (FK column name, cascade rules)
  - [ ] Delete entities and relationships with confirmation
  - [ ] Undo/redo support for all editing operations
  - [ ] Live validation and database schema updates
  - [ ] Migration preview before applying changes
- [ ] Allow creating new columns on an existing entity
- [ ] Allow creation/modification of text search columns

### Workflow
- [ ] Build GUI editor for Workflow diagrams showing how workflows operate

### Logic
- [ ] Build GUI editor for Block Diagrams showing how Logic works
- [ ] **Schema Decision Prompts** - Require ADR documentation for schema changes
  - [ ] Prompt for decision rationale when modifying schema through GUI editor
  - [ ] Show prior decisions for an entity/property before editing
  - [ ] Auto-link new decisions to migrations
- [ ] **Entity Actions Editor** - Full CRUD for entity actions via UI
  - [ ] Create new actions (select entity, configure RPC, set conditions)
  - [ ] Edit existing actions (update visibility/enabled conditions, button style, messages)
  - [ ] Delete actions with confirmation
  - [ ] Manage role permissions inline

- [ ] **Validation Management UI** - Full CRUD for validation rules
  - [ ] Add/edit/delete validation rules per property
  - [ ] Validation type picker (required, min, max, minLength, maxLength, pattern)
  - [ ] Custom error message editor
  - [ ] Link from Schema Inspector Validations tab

### Analytics & Observability
- [ ] Build integrated analytics engine (no external servers required)
  - [ ] Error logging and tracking
  - [ ] Usage metrics and user behavior analytics
  - [ ] Query performance monitoring (detect and log slow queries)
  - [ ] Database-backed storage for all telemetry data
  - [ ] Admin dashboard for viewing analytics and trends
  - [ ] Replace external Matomo dependency with self-contained solution


## Phase 4: Extension Modules
- [ ] Financial Tools (Accounting)
- [x] **Payments Integration** (v0.13.0/v0.14.0 - Stripe, metadata-driven, refunds, admin UI, notifications)
  - [ ] Conditional payment button visibility (`payment_show_condition` JSONB, like action buttons)

- [ ] **Assignment Queue / Load Balancing** - Work distribution for teams
  - [ ] Work queue concept (entities with `assigned_user_id` column)
  - [ ] Round-robin assignment algorithm
  - [ ] Load-based assignment (items per user)
  - [ ] Workload visibility dashboard widget
  - [ ] Manual reassignment via Entity Actions

- [ ] **E-Signatures** - Electronic document signing capabilities

- [ ] **Accessibility follow-ups** (WCAG remediation completed July 2026; see `docs/notes/ACCESSIBILITY_AUDIT_2026-07.md` "Future accessibility work" for the full backlog)
  - [ ] Migrate `cos-modal` to native `<dialog>`/`showModal()` (browser-managed focus + background inerting)
  - [ ] Translate `a11y.*` screen-reader strings for non-English locales
  - [ ] Authenticated pa11y in CI (promote from best-effort to gate)

---

For more details on the vision behind these phases, see the [Civic OS Vision repository](https://github.com/civic-os/vision).
