# Civic OS Examples Overview

This guide helps you choose the right example for learning or as a starting point for your project.

## Quick Comparison

| Example | Domain | Best For Learning |
|---------|--------|-------------------|
| [Pot Hole](#pot-hole) | Issue reporting | Basics: CRUD, file uploads, notifications |
| [Community Center](#community-center) | Facility reservations | Calendar, recurring schedules, action buttons, iCal feeds |
| [Broader Impacts](#broader-impacts) | Research tracking | Many-to-many relationships, dashboards |
| [Mott Park](#mott-park) | Clubhouse reservations | Payments, virtual entities, schema decisions, iCal feeds, money stat card |
| [Staff Portal](#staff-portal) | Staff management | Action parameters, multi-entity status workflows, three-tier RLS |
| [StoryMap](#storymap) | Geographic narratives | Map widgets, dashboard storytelling |
| [Neighborhood Hub](#neighborhood-hub) | Tool lending library | Guided Forms: multi-step data collection with conditional branching; Options Source RPC; FK Search Modal |

## Feature Matrix

| Feature | Pot Hole | Community Center | Broader Impacts | Mott Park | Staff Portal | StoryMap | Neighborhood Hub |
|---------|:--------:|:----------------:|:---------------:|:---------:|:------------:|:--------:|:----------------:|
| **TimeSlot / Calendar** | | ✅ | | ✅ | | | |
| **Recurring Schedules** | | ✅ | | | | | |
| **Status Workflows** | | ✅ | | ✅ | ✅ | | ✅ |
| **Guided Forms** | | | | | | | ✅ |
| **Stripe Payments** | | ✅ | | ✅ | | | |
| **Notifications (Email)** | ✅ | ✅ | | ✅ | ✅ | | ✅ |
| **Entity Notes** | | ✅ | | ✅ | | | |
| **Static Text Blocks** | | ✅ | | ✅ | | | |
| **Entity Action Buttons** | | ✅ | | ✅ | ✅ | | |
| **Action Parameters** | | | | | ✅ | | |
| **File Uploads** | ✅ | ✅ | ✅ | ✅ | ✅ | | |
| **Full-Text Search** | ✅ | ✅ | ✅ | | ✅ | | |
| **Many-to-Many** | | | ✅ | | | | ✅ |
| **Virtual Entities** | | | | ✅ | | | |
| **Geography/GeoPoint** | | | | | | ✅ | |
| **iCal Feeds** | | ✅ | | ✅ | | | |
| **System Introspection** | | ✅ | | ✅ | | | |
| **Causal Bindings** | ✅ | ✅ | | ✅ | ✅ | | |
| **Schema Decisions (ADR)** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| **Scheduled Jobs (River)** | | | | ✅ | | | |
| **Dimensions (tree select)** | | | | | ✅ | | ✅ |
| **Map Widgets** | | | | | | ✅ | |
| **Calendar Widgets** | | ✅ | | ✅ | | | |
| **Filtered List Widgets** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | |
| **Markdown Widgets** | | ✅ | ✅ | ✅ | ✅ | ✅ | |
| **Dashboard Navigation** | | | | | | ✅ | |
| **Reports and Stat Cards** | | | | ✅ | | | ✅ |
| **Menu Layout** (grouped sidebar) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| **Menu: Nested Entities** | ✅ | | | ✅ | ✅ | ✅ | ✅ |
| **Menu: Collapsed Headings** | ✅ | ✅ | | ✅ | ✅ | | ✅ |
| **Menu: Node Labels** | ✅ | | | | | | |
| **Menu: Translated Labels** | ✅ | | | | | | |
| **Menu: Roles** | | | | ✅ | | | |
| **Options Source RPC** | | | | | | | ✅ |
| **Cascading Dropdowns** | | | | | | | ✅ |
| **Filtered M:M** | | | | | | | ✅ |
| **Local Keycloak** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| **Mock Data Generator** | ✅ | ✅ | ✅ | | ✅ | ✅ | |

## Menu Layouts

Every example groups its sidebar with `metadata.menu_nodes` (v0.81.0+) in an init script that runs after the entities exist, so each is a model for seeding a tree in SQL. See `docs/INTEGRATOR_GUIDE.md` (Menu Configuration) for the rules.

| Example | Script | What it shows |
|---------|--------|---------------|
| Pot Hole | `17_menu_layout.sql` | A root entity (Issues) above the headings, depth-3 nesting (Work Details under Work Packages), node labels that replace CamelCase table names, Spanish translations for headings and labels, a collapsed Reports heading over a view, and an unplaced entity (Tags) trailing under Data |
| Community Center | `24_menu_layout.sql` | Two headings around a root entity (Resources, shown under Data because it follows a heading) and a collapsed Payments heading |
| Broader Impacts | `07_menu_layout.sql` | The smallest layout: one heading, with the lookup tables left unplaced |
| Mott Park | `32_mpra_menu_layout.sql` | Payments nested under requests, a virtual entity (Manager Events) under a collapsed Managers heading |
| Mott Park | `37_mpra_menu_roles.sql` | Roles on a node (v0.103.0): the Managers heading shows to the manager role and to admins only, and the entries under it follow |
| Staff Portal | `20_staff_menu_layout.sql` | Headings by audience (My Work, People, a collapsed Administration) and a nested entity |
| StoryMap | `07_storymap_menu_layout.sql` | One heading with a nested roster, and a root entity under Data |
| Neighborhood Hub | `46_neh_menu_layout.sql` | Five program headings beside nodes that earlier scripts hid; the layout never writes `is_hidden`, so they stay hidden |
| Neighborhood Hub | `47_neh_menu_dashboards.sql` | Dashboards in the menu (v0.83.0): the Tool Lending heading opens the NEH Staff dashboard, and NEH Borrower and NEH Admin sit under it as dashboard nodes. The staff and admin dashboards are role-gated, so testuser and anonymous visitors get a plain Tool Lending heading with only NEH Borrower under it |
| Neighborhood Hub | `50_neh_lending_report.sql` | A report dashboard in the menu (v0.99.0): NEH Lending Impact, shown to admins and the NEH staff roles, sits under Tool Lending after NEH Admin |
| Neighborhood Hub | `52_neh_dashboard_keys.sql` | Dashboards found by key (v0.104.0): gives the five dashboards keys, then repeats the Tool Lending link and the NEH Borrower and NEH Admin placements by `dashboard_key` instead of by title |
| Client Intake | `32_menu_layout.sql` | A heading over the entity of the same name (keyed `clients_group`, the entity labeled All Clients), nested consent records, a collapsed Reports heading over five report views, and hidden nodes from earlier scripts |

The sidebar does not filter by permission. Apart from dashboards the caller cannot open and nodes limited to roles (Mott Park's Managers heading), every role sees the same tree, and what each linked page shows is still decided by grants and RLS.

Every example also ships a dashboard keys script (`*_dashboard_keys.sql`, v0.104.0) that gives the dashboards its earlier scripts created a stable `dashboard_key`. See `docs/INTEGRATOR_GUIDE.md` (Dashboard keys).

## Services by Example

| Service | Port | Pot Hole | Community Center | Broader Impacts | Mott Park | Staff Portal | StoryMap | Neighborhood Hub |
|---------|------|:--------:|:----------------:|:---------------:|:---------:|:------------:|:--------:|:----------------:|
| PostgreSQL | 15432 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| PostgREST | 3000 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Swagger UI | 8080 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| RustFS S3 | 9000/9001 | ✅ | ✅ | ✅ | ✅ | ✅ | | ✅ |
| Inbucket SMTP | 9100 | ✅ | ✅ | ✅ | ✅ | ✅ | | ✅ |
| Consolidated Worker | — | ✅ | ✅ | ✅ | ✅ | ✅ | | ✅ |
| Payment Worker | 8081 | | ✅ | | ✅ | | | |
| Local Keycloak | 8082 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

---

## Pot Hole

**Path:** `examples/pothole/`

**Domain:** Citizen infrastructure issue reporting

**What it demonstrates:**
- Basic CRUD operations with foreign keys
- File uploads (photos of issues)
- Email notifications on status changes
- Form validation rules
- Full-text search
- Role-based permissions (citizen, maintainer, admin)
- Dashboard with filtered list widgets

**Key tables:** `issues`, `issue_statuses`, `issue_types`, `attachments`

**Good starting point for:** Simple issue tracking, service request systems

```bash
cd examples/pothole
docker-compose up -d
```

---

## Community Center

**Path:** `examples/community-center/`

**Domain:** Facility reservation and scheduling

**What it demonstrates:**
- **TimeSlot type** with calendar views (month/week/day)
- **Recurring schedules** (RFC 5545 RRULE support)
- **Entity Notes** (polymorphic notes on any entity)
- **Static Text Blocks** (markdown content on forms)
- **Entity Action Buttons** (Approve/Deny/Cancel workflows)
- **iCal subscription feeds** (RFC 5545 calendar export)
- **System introspection** (auto-registered functions)
- Calendar widgets on dashboards
- Overlap prevention (GiST exclusion constraints)
- Email notifications for reservation workflow
- Payment integration (POC)

**Key tables:** `resources`, `reservation_requests`, `reservations`, `time_slots`

**Good starting point for:** Booking systems, appointment scheduling, resource management

**Special files:**
- `CALENDAR_WIDGET_TESTS.md` - Testing calendar features
- `RECURRING_SCHEDULE_TEST_PLAN.md` - Recurring event testing

```bash
cd examples/community-center
docker-compose up -d
```

---

## Broader Impacts

**Path:** `examples/broader-impacts/`

**Domain:** Academic research and partnership tracking

**What it demonstrates:**
- **Many-to-many relationships** (4 junction tables)
- Auto-generated display names (computed columns)
- Filtered list widgets on dashboards
- Full-text search across multiple entities
- Role-based access (user=read-only, admin=full CRUD)

**Key tables:** `organizations`, `contacts`, `projects`, `interest_centers`, `broader_impact_categories`

**Junction tables:** `organization_impacts`, `contact_projects`, `contact_impacts`, `project_impacts`

**Good starting point for:** CRM systems, partnership tracking, grant management

```bash
cd examples/broader-impacts
docker-compose up -d
```

---

## Mott Park

**Path:** `examples/mottpark/`

**Domain:** Recreation area clubhouse reservations with payments

**What it demonstrates:**
- **Status Type System** (multi-stage workflow: Pending → Approved → Completed → Closed)
- **Multiple payment tracking** (security deposit, facility fee, cleaning fee)
- **Stripe payment integration** (production-ready)
- **Entity Action Buttons** (workflow actions: waive fees, cancel, payment method)
- **Entity Notes** (system audit trail on reservation requests)
- **Static Text Blocks** (on reservation forms)
- **Virtual Entities** (manager events view with INSTEAD OF triggers)
- **iCal subscription feeds** (public calendar export)
- **System introspection** (auto-registered functions)
- **Schema Decisions (ADR)** (rationale for design choices)
- **Scheduled jobs** (River-based daily automation)
- **Public/private calendar** (approved events visible publicly)
- **Local Keycloak** with pre-configured test users
- **Money report and stat card** (v0.99.0) — `36_mpra_payments_report.sql` builds `report_payments_collected`, a `security_invoker` VIEW of payments collected by month, quarter and fiscal year, with a second measure that leaves out refundable deposits. Both columns are PostgreSQL `money` and neither measure sets `unit_label`, so the card shows US dollars (needs app v0.102.1 or later, issue #313). A trigger fills an empty `payment_date` and `paid_amount` when staff mark a payment Paid on the Edit page, so the report counts it. It adds one `stat_card`, payments collected this month against the month before, to the Reservation Management dashboard, which only admins see. A fresh stack has no payments, so the card reads $0.00
- Holiday pricing rules

**Key tables:** `reservation_requests`, `reservation_payments`, `reservation_payment_types`, `public_calendar_events`, `holiday_rules`

**Good starting point for:** Complex booking systems with payments, multi-stage approval workflows

**Test accounts (local Keycloak):**
| Username | Password | Roles |
|----------|----------|-------|
| testuser | testuser | user |
| testmanager | testmanager | user, manager |
| testadmin | testadmin | user, admin |

**Special files:**
- `KEYCLOAK_SETUP.md` - Admin API documentation
- `keycloak/mottpark-dev.json` - Realm configuration

```bash
cd examples/mottpark
docker-compose up -d --build  # PostgREST auto-fetches JWKS from Keycloak
```

---

## Staff Portal

**Path:** `examples/staff-portal/`

**Domain:** Staff management for a summer education program

**What it demonstrates:**
- **Action Parameters** (form fields in action confirmation modals)
- **Entity Action Buttons** (Clock In/Out, Approve/Deny/Request Revision across 4 entities)
- **Status Type System** (4 status entity types: onboarding, documents, time-off, reimbursements)
- **File Uploads** (document and receipt uploads via S3)
- **Email Notifications** (10 templates with database triggers)
- **Three-tier RLS** (staff → site lead → manager → admin)
- **Schema Decisions (ADR)** (architecture rationale)
- **Full-text search** (staff members and incident reports)
- **Custom dashboards** (Staff Portal personal view, Admin Overview)
- **Dimensions** (v0.86.0: `sites` is the registered `site` dimension, so every `site_id` is a tree select with a default site and sites are retired, not deleted; `21_sites_dimension.sql`; v0.94.0 exempts a task's Assigned to Site from the default fill, `22_staff_task_assigned_site_unfilled.sql`)
- Auto-generated document checklists per staff member based on role
- Denormalized fields with trigger-based sync

**Key tables:** `staff_members`, `staff_documents`, `time_entries`, `time_off_requests`, `incident_reports`, `reimbursements`, `offboarding_feedback`

**Good starting point for:** HR portals, onboarding systems, program management with approval workflows

**Test accounts (local Keycloak):**
| Username | Password | Roles |
|----------|----------|-------|
| testuser | testuser | user (staff) |
| testeditor | testeditor | site_lead |
| testmanager | testmanager | manager |
| testadmin | testadmin | admin |

```bash
cd examples/staff-portal
docker-compose up -d
```

---

## StoryMap

**Path:** `examples/storymap/`

**Domain:** Geographic narrative visualization

**What it demonstrates:**
- **Map widgets** with progressive clustering
- **Filtered list widgets** with temporal filtering
- **Dashboard navigation** (sequential chapter flow with progress chips)
- **Multi-dashboard narratives** (4 connected chapters)
- **Unlisted dashboards** (v0.82.0): only chapter 1 is in the dashboard selector; chapters 2-4 are reached through the chapter navigation (`08_storymap_unlisted_chapters.sql`)
- **Geography/GeoPoint type** for location data
- Markdown content widgets

**Story:** "From 15 to 200+ Players" - Youth soccer program growth (2018-2025)

**Key tables:** `participants`, `teams`, `team_rosters`, `sponsors`

**Dashboard chapters:**
1. 2018 - Foundation Year (15 players)
2. 2020 - Building Momentum (45 players)
3. 2022 - Acceleration (120 players)
4. 2025 - Impact at Scale (200+ players)

**Good starting point for:** Data storytelling, geographic visualizations, annual reports

```bash
cd examples/storymap
docker-compose up -d
```

---

## Neighborhood Hub

**Path:** `examples/neighborhood-hub/`

**Domain:** Community tool lending library and neighborhood operations

**What it demonstrates:**
- **Guided Forms** (v0.48.0+) — multi-step data collection with conditional branching (`skip_if`/`require_if`), draft auto-save, server-side validation, and explicit submission
- **Options Source RPC** (v0.44.0) — custom RPC-driven option lists for FK dropdowns and M:M editors
- **Cascading dropdowns** — selecting a Tool Category filters the Tool Type dropdown
- **Filtered FK** — only approved Borrowers appear in reservation dropdowns
- **Filtered M:M** — only eligible Parcels appear in project editors (with color-coded eligibility)
- **Status workflows** — borrower approval (pending/approved/rejected) and tool condition (in-service/maintenance/retired)
- **Email notifications** — borrower approval and tool reservation notifications
- **MEK workflow** — multi-entity coordination with training records and census block groups
- **Nested dimension** (v0.86.0) — `tool_categories` is the registered `tool_category` dimension with up to three levels (Hand Tools › Digging & Soil › Shovels), so a tool type's Category is a searchable tree select ordered by `sort_order`, and a category's Parent field refuses cycles; `48_neh_tool_category_dimension.sql` reverses the earlier move into the Category system (31) with a superseding schema decision, and `49_neh_tool_categories_rls.sql` gives the table the RLS policies every other NEH table has
- **Report and stat cards** (v0.99.0) — `50_neh_lending_report.sql` builds `report_tool_borrowers`, a `security_invoker` VIEW of distinct borrowers and served reservations per month, quarter and fiscal year, per tool category (rolled up to its ancestors through `dimension_closure()`) and for all categories, with borrower counts from 1 to 4 suppressed through `report_cell_suppressed()`. It registers the VIEW as report `tool_borrowers` and adds the NEH Lending Impact dashboard, whose four `stat_card` widgets name the report, measure, bucket and comparison by key, one of them pinned to the Hand Tools category. The cards read 0 on a fresh stack; `generate-mock-data.ts` fills them (Mock Data Generation below)
- **Reading another script's report** (v0.102.0) — `51_neh_funder_summary.sql` is a separate pack (`pack:neh_funder_summary`) that reads report `tool_borrowers`: it first calls `assert_interface()` with a `report` element naming the key, the VIEW, invoker rights, the measures and axis it uses and the six columns it reads, then builds `report_lending_fiscal_summary` (fiscal-year totals and reservations per borrower), registers it as report `lending_fiscal_summary` and adds a fifth card to NEH Lending Impact. If `tool_borrowers` is later re-registered in a way the declaration rules out, the next run of 51 stops with `55000` before it changes anything

**Key tables:** `tool_categories`, `tool_types`, `tool_instances`, `borrowers`, `tool_reservations`, `projects`, `parcels`, `building_use_requests`, `building_use_event_details`, `building_use_room_preferences`

**Options Source RPCs:**
- `get_eligible_borrowers` — FK filter: approved borrowers only
- `get_tool_types_by_category` — Cascading FK: tool types filtered by `depends_on_columns: ['category_id']`
- `get_eligible_parcels` — M:M filter: eligible parcels with color coding
- `get_room_options_for_building_use` — Guided form step: room options filtered by group size

**Good starting point for:** Multi-step data collection, conditional form branching, dynamic dropdowns, context-aware option filtering

```bash
cd examples/neighborhood-hub
cp .env.example .env
docker-compose up -d --build  # PostgREST auto-fetches JWKS from Keycloak
```

---

## Running Examples

### Important: One Example at a Time

All examples use the same ports. Stop one before starting another:

```bash
# Stop current example
docker-compose down

# Switch to new example
cd ../another-example
docker-compose up -d
```

### Quick Start Pattern

```bash
cd examples/<example-name>
cp .env.example .env              # Create local config
docker-compose up -d --build      # Start services (PostgREST auto-fetches JWKS)

# From repo root:
npm start                         # Start Angular frontend
# Visit http://localhost:4200
```

### Reset Database

```bash
docker-compose down -v  # Remove volumes
docker-compose up -d    # Fresh start
```

---

## Learning Path

### Beginner
1. **Pot Hole** - Learn basic CRUD, file uploads, notifications
2. **StoryMap** - Understand dashboard widgets and geographic data

### Intermediate
3. **Broader Impacts** - Master many-to-many relationships
4. **Community Center** - Learn calendar/scheduling, recurring events, iCal feeds

### Advanced
5. **Staff Portal** - Multi-entity status workflows with action parameters, three-tier RLS
6. **Mott Park** - Full payment integration, virtual entities, schema decisions, scheduled jobs
7. **Neighborhood Hub** - Guided forms with conditional branching, cascading dropdowns, filtered FKs

---

## Mock Data Generation

Six examples include mock data generators:

```bash
# Generate fresh mock data
npm run generate pothole
npm run generate broader-impacts
npm run generate community-center
npm run generate staff-portal
npm run generate storymap
npm run generate neighborhood-hub

# SQL output only (for inspection)
npm run generate pothole -- --sql
```

Configuration files: `examples/<name>/mock-data-config.json`

`npm run generate` loads the example's `.env`. Without one, run a generator directly with the connection in the environment, for example on the Neighborhood Hub stack:

```bash
cd examples/neighborhood-hub && POSTGRES_PASSWORD=<password> npx ts-node generate-mock-data.ts
```

The Neighborhood Hub generator differs from the others: it knows the tool library's domain rather than filling every table from the schema. It keeps everything the init scripts seed (logins, tool catalog, categories) and adds borrowers, reservations and training records. Each reservation is inserted already in its final state (a submitted guided form with a tools step, tool lines, a work site and a workflow status, plus a checkout once picked up), so the workflow triggers that run on UPDATE (overlap check, notifications, checkout creation) never fire and no emails are queued. Reservations spread over the past 18 months, with a group served this month, so every NEH Lending Impact card shows a number and some months still show suppression. Its rows belong to users whose email ends in `@mock-neh.example`; each run deletes the previous run's rows first, so it can be re-run.

---

## See Also

- [CLAUDE.md](../CLAUDE.md) - Complete feature reference
- [INTEGRATOR_GUIDE.md](./INTEGRATOR_GUIDE.md) - Feature configuration guide
- [AUTHENTICATION.md](./AUTHENTICATION.md) - Keycloak setup details
- [docs/development/](./development/) - Technical implementation guides
