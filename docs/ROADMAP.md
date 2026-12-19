# Civic OS Roadmap

This document outlines the development roadmap for Civic OS, organized by phases as described in the [Civic OS Vision](https://github.com/civic-os/vision).

## How to Read and Edit This Page

This page lists capabilities: what Civic OS does or will do, named the way an integrator would recognize them. It does not track work in progress.

- `[x]` built, with the version that shipped it; `[~]` partly built; `[ ]` planned.
- A planned capability links its design doc and the GitHub issue that tracks it. The issue holds the scope, open questions and "done when". Tasks, bugs, edge cases and follow-ups go in issues only, never here.
- `(research, no issue)` marks intent with no plan yet. It gets an issue once someone scopes it.
- Sub-items are capabilities of their own, not implementation steps. When a capability ships, check it off and add its version; leave the details to its design doc.

## Phase 1: Development Tools

### Schema
- [x] Entity and Property metadata tables
- [x] User table with public and private fields
- [x] Show related entities (inverse relationships). See `docs/notes/INVERSE_RELATIONSHIPS_DESIGN.md`.
  - [ ] Relationship-level configuration and in-page pagination (design phases 3-4; research, no issue)
  - [ ] Calendar sections for related records, disabled since 2025-11 (`docs/notes/CALENDAR_RELATED_RECORDS_TODO.md`; research, no issue)
- [x] One-to-many and many-to-many properties
- [x] Editable properties, default values, form validation messages
- [x] Sorting and layout of properties on views and lists
- [x] User profile, login and logout through Keycloak
- [x] File and image types (S3 with thumbnails) and file administration (`/admin/files`)
- [x] Signed file URLs (v0.88.0) - Files private by default, URLs signed in PostgreSQL after RLS. See `docs/notes/SIGNED_FILE_URLS_DESIGN.md`.
- [x] Live page updates as the schema changes
- [x] Color PropertyType
- [x] Configurable entity menu (v0.81.0; per-caller filtering v0.81.2, dashboard nodes v0.83.0). See `docs/notes/MENU_CONFIGURATION_DESIGN.md`.
  - [ ] Per-role sidebar menus (#81)
  - [ ] Hide entity nodes the caller cannot read (#128)
- [x] **Dimension PropertyType** (v0.86.0) - FK into a registered dimension table renders as a tree select; dimensions and modules registries (v0.85.0). See `docs/notes/IMPACT_REPORTING_DESIGN.md`.
  - [ ] Dimension support for many-to-many properties (#139)
  - [ ] Tree-aware search modal for Dimension columns (#142)
  - [ ] Change a dimension's default value from an admin page (#236)
- [ ] **Attachments PropertyType** - Many files of any type on one record column (#193)
- [ ] **Soft Delete (Archive)** - Archive records instead of deleting them. See `docs/notes/SOFT_DELETE_DESIGN.md` and #237.
- [x] **Turn an entity off** without dropping its table (v0.100.0). See `docs/notes/ENTITY_ENABLED_DESIGN.md`.
  - [ ] Turn a whole module off (module lifecycle; see `docs/notes/IMPACT_REPORTING_DESIGN.md`) (research, no issue)
- [ ] **Entity color configuration** - Color records on calendars, maps and widgets from a Color, Status or Category column (#73)
- [ ] **Address search (geocoding)** in the location picker (#108)
- [ ] **Time PropertyType** - Edit and display PostgreSQL `time` columns (#247)
- [ ] **View-chain FK inference** - Follow a view column through intermediate views to its base table, as PostgREST does (#248)
- [ ] **Computed-relationship FKs for views** - Render cast, computed and UNION view columns as links through PostgREST computed relationships (#274)
- [x] **Cascading dropdowns** (v0.44.0) - `depends_on_columns` and `options_source_rpc`
- [x] **Many-to-many on Create and Edit pages** (v0.46.0) - Inline editor and search modal, filtered options (v0.44.0), rich junctions (v0.51.0). See `docs/notes/MANY_TO_MANY_DESIGN.md`.

#### List Pages
- [x] Pagination, sortable columns and default sort, filterable columns
- [x] Map and calendar views
- [x] Spreadsheet import and export
- [x] iCal subscription feeds (v0.27.0)
- [x] Full-text and substring (trigram) search, combinable (v0.55.2)
- [ ] **Tree List View** - ARIA tree grid for tables with a self-referencing parent column, enabled explicitly per entity. See `docs/notes/TREE_LIST_VIEW_DESIGN.md` and #242.
- [ ] **Bulk actions** - Run an entity action on several records from the List page (#197)
- [ ] Names in filter chips for linked records and users (#168)

#### Forms and Pages
- [ ] **Anonymous Public Submit** - Unauthenticated form submission for civic intake through one guarded RPC. See `docs/notes/ANONYMOUS_PUBLIC_SUBMIT_DESIGN.md` and #270.
- [ ] **Custom Pages** - Read/write pages assembled from a view, a context RPC and a submit RPC. See `docs/notes/CUSTOM_PAGES_DESIGN.md`, #271 and #80 (menu nodes).

### Roles
- [x] Roles and permissions schema, and role creation on the Permissions page
- [~] Role display names and descriptions (set on create; editing an existing role is #244)
- [x] **Role Delegation** (v0.31.0) - Admin-configurable matrix of which roles can assign which other roles, with Keycloak role sync
- [x] **Derived roles** (v0.101.0, #305) - Marker roles computed per request from a user's linked profile extension record, optionally by status, for landing dashboards and menus. See `docs/notes/USER_PROFILE_EXTENSION_DESIGN.md`.
- [x] **User Provisioning** (v0.31.0) - Create, edit and bulk-import users and assign roles from `/admin/users`, with async Keycloak sync

### Workflow
- [x] Status system (v0.15.0), status transitions (v0.33.0), Status and Category admin pages (v0.40.0). See `docs/development/STATUS_TYPE_SYSTEM.md`.
- [ ] State diagram tab on Status Admin (#246)
- [ ] Enforce status transitions on edit, with an override permission and transition-aware selectors (#245)
- [ ] Record defaults on create (#275)

### Categorization
- [x] Category system (v0.34.0)
- [ ] **Tag System** - First-class many-to-many tagging built on the Category system (#277)

### Logic
- [x] **Entity Action Buttons** (v0.18.0) - Metadata-driven buttons on Detail pages that call RPCs, with per-role permissions, conditions and parameters. See `docs/development/ENTITY_ACTIONS.md`.
  - [ ] Caller context (`$user`) in visibility and enabled conditions (#250)
  - [ ] Multi-select action parameters (#249)
- [x] **Entity Notes** (v0.16.0) - Polymorphic notes on any entity. See `docs/development/ENTITY_NOTES.md`.
- [x] **Recurring Time Slots** (v0.19.0) - RFC 5545 recurring schedules with series editing. See `docs/notes/RECURRING_TIMESLOT_DESIGN.md`.
  - [ ] Recurring series badges on calendars (#253)

### Dashboards
- [x] Core infrastructure, markdown, navigation, filtered list, map, calendar and image widgets (static assets v0.38.0)
- [x] Chart widget (v0.61.0)
- [x] Role-based landing dashboards (v0.37.0) and visibility (v0.80.3), unlisted dashboards (v0.82.0), dashboards in the menu (v0.83.0). See `docs/notes/DASHBOARD_DESIGN.md`.
- [ ] **Dashboard management UI** - Create and edit dashboards and widgets without SQL (#254)
- [ ] User dashboard preferences and a global filter bar (#278)
- [x] Stat card widget, read from registered report views (v0.99.0, #279). Links to List pages and threshold colors are not built.
- [ ] Widget-level permissions (#280)
- [ ] **Widget config validation** - Validate widget config against a schema per widget type. See `docs/notes/WIDGET_CONFIG_VALIDATION_DESIGN.md` and #273.
- [ ] Dashboard polish: drag-and-drop layout, templates, embedded links, mobile layouts (research, no issue)
- [ ] Query results from views as a widget (research, no issue; `filtered_list` and `chart` already read registered views)

### General
- [~] **ADA/WCAG Compatibility** - WCAG 2.2 AA audit and remediation completed July 2026, enforced in CI by ESLint template rules and authenticated pa11y. See `docs/notes/ACCESSIBILITY_AUDIT_2026-07.md` and `docs/development/ACCESSIBILITY_WCAG.md`.
  - [ ] Theme-wide color contrast (#212)
  - [ ] Screen reader pass on the sidebar menu and menu editor (#91)
- [x] Runtime container configuration, saved theme, app title and favicon (v0.42.0)
- [x] Self-service profile page with profile extensions (v0.65.0)
  - [x] Link a person's record to their account by verified email (v0.95.0), or invite them or create their account from the record (v0.96.0). See `docs/notes/RECORD_LINKING_DESIGN.md`.
  - [ ] Require any one of several profiles (#226)
  - [ ] Profile extension data in user import and export (#287)
- [x] App and database update deployments
- [x] New users get the `user` role automatically
- [~] Application logging - HTTP error tracking (v0.65.5); a frontend logging service and a SQL logging pattern are #286
- [x] Application analytics through Matomo
- [x] **Instance Configuration** (v0.79.0) - Instance-wide settings in the database with an admin page. See `docs/notes/INSTANCE_SETUP_DESIGN.md`.
- [x] **Guided Forms** (v0.48.0) - Multi-step forms with conditional steps, auto-save, review and lock on submit. See `docs/notes/GUIDED_FORM_SYSTEM_DESIGN.md`.
- [x] **Multi-Language (i18n)** (v0.57.0, admin translations v0.62.0, RTL v0.64.0). See `docs/notes/I18N_DESIGN.md`.
- [x] **Virtual Entities** (v0.28.0) - Views with INSTEAD OF triggers behave as CRUD entities
- [x] **PhotoGallery PropertyType** (v0.47.0) and GeoPolygon (v0.49.0)
- [x] **PWA Support** (v0.69.0) and **Maintenance Mode** (v0.76.0)
- [x] **MCP Server** (v0.72.1) - Semantic API over PostgREST for LLM clients. See `docs/notes/MCP_SERVER_DESIGN.md`.
  - [ ] **Instance Management MCP** - Validated operations for configuring metadata and evolving schema. See `docs/notes/INSTANCE_MANAGEMENT_MCP_DESIGN.md` and #291.
- [ ] **Deterministic Schema SDK** - Generate deploy/revert migrations from TypeScript. See `docs/notes/DETERMINISTIC_SCHEMA_SDK_DESIGN.md` and #289.
- [x] **Domain Version** (v0.77.0) and **Module Install Support** (v0.84.0–v0.86.1; keys a script relies on, v0.98.0). See `docs/notes/MODULE_INSTALL_SUPPORT_DESIGN.md`.
- [~] **Frontend SDK** - `@civic-os/core` and `@civic-os/cli`, form model, render plans and page facades. See `docs/notes/FRONTEND_SDK_DESIGN.md`.
  - [ ] Angular library (#292) and React library (#293)
  - [ ] Test harness consolidation (#294)
- [ ] **System timezone** - One instance-wide timezone for server-side date logic and display. See `docs/notes/SYSTEM_TIMEZONE_DESIGN.md` and #288.
- [ ] **Setup Task Checklist** - Admin page guiding the first admin through required configuration. See `docs/notes/INSTANCE_SETUP_DESIGN.md` and #268.
- [ ] Move the API (views, functions, RPCs) into an `api` schema (research, no issue)

## Phase 2: Introspection Tools

### Schema
- [x] **Schema Editor** - Interactive entity relationship diagram with one-to-one and many-to-many relationships. See `docs/notes/SCHEMA_EDITOR_DESIGN.md`.
  - [ ] Properties, types and constraints in the diagram, search, saved layouts and export (#272)
- [ ] Advanced form validation through RPCs (#265)
- [x] Static text blocks (v0.17.0) and Markdown PropertyType (v0.70.0)
- [ ] **Document templates** (primarily PDF) - Templates rendered from a record, with the file stored on the record. See `docs/notes/DOCUMENT_TEMPLATE_DESIGN.md` and #240.
- [x] Multi-step create forms (Guided Forms, v0.48.0)
- [ ] Create or edit a record with its child rows on one page (#241)
- [ ] One-to-one child records grouped on the Detail page and the diagram (research, no issue)
- [ ] Safe schema editing and sandboxing (research, no issue)
- [ ] PostgreSQL schemas for larger, modular apps (research, no issue)

### Workflow
- [ ] Generated workflow diagrams (the Status Admin state diagram, #246)

### Logic
- [x] **Source Code Block Visualization** (v0.29.0) - Read-only Blockly view of PL/pgSQL functions and SQL views. See `docs/notes/CODE_BLOCK_SYSTEM_DESIGN.md`.
- [x] **Schema Decisions (ADR)** (v0.30.0) - Database-native decision records
  - [ ] Browse decisions and see them on Entity and Property Management pages (#256)
- [ ] **Entity Actions Management Page** - Read-only view of every configured action (#252)

### Utilities
- [x] **Notifications** (v0.11.0 email, v0.35.0 SMS) - Database templates delivered by the worker. See `docs/development/NOTIFICATIONS.md`.
  - [x] Email to addresses outside the user table (v0.59.0) and notifications to every holder of a role (v0.36.0)
  - [ ] SMS to people without accounts (#257)
  - [ ] Notify an explicit list of users in one call (#284)
  - [ ] Let a recipient turn off one notification template (#239)
- [~] **Trackable notifications** (v0.70.0) - Open and click tracking, CAN-SPAM footer and one-click unsubscribe for bulk email. See `docs/notes/TRACKABLE_NOTIFICATIONS_DESIGN.md`.
  - [ ] Click link rewriting and `rawHTML` (#261)
  - [ ] Bounce suppression and send throttling (#262)
  - [ ] Admin notifications page and campaign widget (#263)
  - [ ] A/B testing (#285)
- [ ] **Outbound Webhooks** - Signed HTTP callbacks to external systems on entity events (#258)
- [ ] **Multi-Tenancy** - Several tenants in one instance: isolation by tenant column and RLS or by schema, tenant found from subdomain, header or JWT, and a tenant management page (research, no issue)
- [ ] **Optimistic Concurrency Control** - Stop silent overwrites when two users edit the same record. See `docs/notes/ETAG_CONCURRENCY_DESIGN.md` and #266.
- [ ] **Activity/Audit Log** - Who changed what and when, on a Detail page timeline (#264)
- [ ] **Read Audit (Access Logging)** - Server-side record of who viewed which record. See `docs/notes/READ_AUDIT_DESIGN.md`; phase 1 is #267.
- [ ] **Due Date / SLA Property Type** - Due dates with overdue highlighting (#276)

## Phase 3: Graphical Editing Tools

### Schema
- [ ] **Schema Editor editing** - Create and change entities, properties and relationships from the diagram, with migration preview and decision prompts (#290)

### Workflow
- [ ] GUI editor for workflows (research, no issue)

### Logic
- [ ] GUI editor for logic blocks, extending the read-only Blockly view (research, no issue)
- [ ] **Entity Actions Editor** - Create, edit and delete actions from the UI (#251)
- [ ] **Validation Management UI** - Create, edit and delete validation rules from the UI (#269)

### Analytics & Observability
- [ ] Built-in analytics: errors, usage and slow queries stored in the database with an admin dashboard, replacing Matomo (research, no issue)

## Phase 4: Extension Modules
- [~] **Impact Reporting** - Cross-cutting reporting for module lines. See `docs/notes/IMPACT_REPORTING_DESIGN.md`.
  - [x] Dimensions and modules registries (v0.85.0), Dimension PropertyType (v0.86.0)
  - [x] Report helpers and report registry (v0.99.0, #298)
  - [ ] Report packs
- [ ] **Financial Tools (Accounting)** - Attribution subledger with export to an external accounting system. See `docs/notes/ACCOUNTING_ATTRIBUTION_DESIGN.md` and #281 (phase 1).
- [x] **Payments** (v0.13.0, v0.14.0) - Stripe, metadata-driven, refunds, admin page, notifications. See `docs/development/PAYMENT_PROCESSING.md`.
  - [x] Stripe metadata on PaymentIntents and Refunds (v0.81.4). See `docs/notes/STRIPE_METADATA_DESIGN.md`.
  - [x] Payment Events (v0.93.0) - Handlers called on payment and refund outcomes. See `docs/notes/PAYMENT_EVENTS_DESIGN.md`.
  - [ ] Conditional payment button visibility (#255)
  - [ ] Store what Stripe reports back: fees, deposits, refunds made in Stripe, disputes (#259)
  - [ ] Integrator metadata keys on PaymentIntents (#260)
- [ ] **Assignment Queue / Load Balancing** - Work distribution for teams (#282)
- [ ] **E-Signatures** - Electronic document signing (#283)
- [ ] **Integration and sync** (research, no issue) - Federation between instances, sync with third-party systems, and outbound delivery to EHRs. See `docs/notes/FEDERATION_DESIGN.md`, `docs/notes/THIRD_PARTY_SYNC_DESIGN.md` and `docs/notes/EHR_OUTBOUND_SYNC_DESIGN.md`.

---

For more details on the vision behind these phases, see the [Civic OS Vision repository](https://github.com/civic-os/vision).
