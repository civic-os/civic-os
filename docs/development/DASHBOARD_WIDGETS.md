# Dashboard Widget Development Guide

This guide documents the configuration and development patterns for Civic OS dashboard widgets.

## Overview

Dashboard widgets display filtered entity data in various formats (tables, maps, etc.). They use a configuration-driven approach where widget behavior is defined via JSONB config in the database.

**Key Architecture:**
1. Widget config stored in `metadata.dashboard_widgets.config` (JSONB)
2. Angular component reads config and builds PostgREST queries
3. DataService executes query with proper filter formatting
4. Component renders results using display components

> **Directional:** a schema for these config shapes, validated on write, is proposed in `docs/notes/WIDGET_CONFIG_VALIDATION_DESIGN.md`. Today unknown keys are stored and silently ignored, so check key names against the references below.

## Filter Operators Reference

Filters are the core mechanism for selecting which records to display. Each filter has three parts:

```typescript
interface WidgetFilter {
  column: string;    // Database column name, or <column>.status_key / <column>.category_key
  operator: string;  // PostgREST operator
  value: any;        // Filter value (type depends on operator)
}
```

### Available Operators

| Operator | Description | Value Type | PostgREST Output | Example |
|----------|-------------|------------|------------------|---------|
| `eq` | Equal to | `string \| number \| boolean` | `column=eq.value` | `status_id=eq.1` |
| `neq` | Not equal to | `string \| number \| boolean` | `column=neq.value` | `status=neq.closed` |
| `lt` | Less than | `string \| number` | `column=lt.value` | `enrolled_date=lt.2019-01-01` |
| `lte` | Less than or equal | `string \| number` | `column=lte.value` | `amount=lte.1000` |
| `gt` | Greater than | `string \| number` | `column=gt.value` | `created_at=gt.2024-01-01` |
| `gte` | Greater than or equal | `string \| number` | `column=gte.value` | `priority=gte.3` |
| `in` | In list | `string[]` | `column=in.(val1,val2)` | `status=in.(Active,Alumni)` |
| `is` | Is (for NULL/boolean) | `null \| true \| false` | `column=is.value` | `deleted_at=is.null` |
| `like` | Pattern match (case-sensitive) | `string` | `column=like.*pattern*` | `name=like.*smith*` |
| `ilike` | Pattern match (case-insensitive) | `string` | `column=ilike.*pattern*` | `email=ilike.*@gmail.com` |
| `ov` | Overlaps (for ranges) | `string` (range format) | `column=ov.[start,end)` | `time_slot=ov.[2025-03-10,2025-03-17)` |

### The `in` Operator (Important!)

The `in` operator requires an **array** value. The DataService automatically wraps array values in parentheses for PostgREST:

**Correct:**
```sql
jsonb_build_object(
  'column', 'status',
  'operator', 'in',
  'value', jsonb_build_array('Active', 'Alumni')
)
```

**Incorrect (will cause 400 error):**
```sql
-- DON'T DO THIS - string values don't get parentheses
jsonb_build_object(
  'column', 'status',
  'operator', 'in',
  'value', 'Active,Alumni'
)
```

### Filtering by Status or Category Key

Status and category ids differ between environments, so a widget config should not hold them. All four widgets that take `filters` (`filtered_list`, `map`, `chart`, `calendar`) accept the stable key instead: write `<column>.status_key` or `<column>.category_key`, and the frontend replaces the key with its id before it queries.

```sql
jsonb_build_object(
  'filters', jsonb_build_array(
    jsonb_build_object('column', 'workflow_status_id.status_key', 'operator', 'eq', 'value', 'pending'),
    jsonb_build_object('column', 'tool_category.category_key', 'operator', 'not.in',
                       'value', jsonb_build_array('retired', 'archived'))
  )
)
```

- `<column>` is the real column on the widget's entity, so a table with two status columns says which one it means. `status.status_key` names no column and is rejected.
- Allowed operators are `eq`, `neq`, `not.eq`, `in` and `not.in`. `in` and `not.in` take an array of keys; the others take one key.
- Any other filter, including any other dotted column, is sent to PostgREST unchanged.
- Key values come from the same cached statuses and categories as the dropdowns, so a dashboard of widgets on one type makes one lookup. The cache follows `schema_cache_versions`: a change to `metadata.statuses`, `metadata.status_types`, `metadata.categories` or `metadata.category_groups` reaches other browsers on their next navigation.

A `chart` widget usually reads a VIEW, and a key filter needs the same typing there. Select the status or category column straight through the view so it keeps its inferred foreign key, and set `status_entity_type` or `category_entity_type` for it in `metadata.properties`. A cast or computed column has no foreign key, so the widget shows the invalid filter error.

A filter that cannot be resolved stops the widget before any data request and shows a translated error. See [Key filter errors](#key-filter-errors).

## MarkdownWidgetConfig

Displays static markdown content.

```typescript
interface MarkdownWidgetConfig {
  content: string;      // Markdown source
  enableHtml?: boolean; // Allow sanitized HTML (DOMPurify), default false
}
```

### Heading Levels (Required Convention)

The dashboard page renders the dashboard's `display_name` as the page `<h1>`. Markdown widget content must therefore start its headings at `##` (h2) — a `#` heading renders a second `<h1>` on the page, breaking the heading hierarchy (WCAG 1.3.1). Nest deeper sections at `###` and below. Raw `<h1>` tags (with `enableHtml: true`) are equally disallowed.

The widget renders content as-is (no automatic demotion), so this convention is enforced by authoring discipline: check heading levels when writing dashboard SQL, and when generating dashboards via the LLM Schema Assistant.

## FilteredListWidgetConfig

Displays entity records in a compact table format.

### Complete Configuration Reference

```typescript
interface FilteredListWidgetConfig {
  // Filtering (optional)
  filters?: WidgetFilter[];     // Array of filter objects

  // Sorting (optional)
  orderBy?: string;             // Column to sort by (default: 'id')
  orderDirection?: 'asc' | 'desc';  // Sort direction (default: 'desc')

  // Pagination (optional)
  limit?: number;               // Max records to display (default: 10)

  // Display columns (required)
  showColumns: string[];        // Column names to display in table

  // Empty state and overflow (optional, v0.80.2)
  emptyMessage?: string;        // Text shown when no record matches (default: "Nothing to show")
  showSeeMore?: boolean;        // "See more" link when more rows match than `limit` (default: true)
}
```

### Empty State and "See more" (v0.80.2)

- **Empty list**: the widget says "Nothing to show" with no filter hint (a dashboard has no filter controls, and an empty work queue is good news). Set `emptyMessage` to say something specific, such as "No requests awaiting approval". `metadata.translate_widget_config()` translates it per locale under `dashboard.{dashboard_id}.widget.{widget_id}.emptyMessage`.
- **"See more"**: the widget requests `limit + 1` rows and renders `limit`. When the extra row comes back, a "See more" link opens the entity's list page with the same filters (`f{n}_col/op/val`). There is no count query, and a short list shows no link. Set `showSeeMore: false` to hide it, for example when viewers cannot list the entity. The link's accessible name includes the widget title ("See more: <title>") so several links on one dashboard stay distinct.
- **Key filters** (`<column>.status_key`, `<column>.category_key`) are resolved first, so the link carries ids, never keys.
- **`in` / `not.in` filters** are written as `(a,b)`, the form the List page's filter bar writes. An item with a comma, quote or parenthesis cannot be written that way, so the widget shows no link rather than open a list without that filter. The same holds for a filter whose value is an object, or `null` with an operator other than `eq`/`neq`/`is`/`not.is`. A filter with an empty value is skipped, as the API query skips it too.
- **Order**: the List page sorts only by a column it shows (`show_on_list`) and ignores any other `sort`. The link therefore carries `sort` / `dir` only when `orderBy` is a list column. The default `orderBy` (`id`) usually is not, so the list then opens in its own default order (`display_name`, then `id`). Set `orderBy` to a list column, such as `submitted_at` or `created_at` when shown, if the list must keep the widget's order.
- **Calendar entities**: an entity with `show_calendar` opens its list in calendar mode, which limits the rows to the visible week. "See more" then shows only the matching rows in that week.
- **Row cap**: the API returns at most 1000 rows per request. A `limit` of 1000 or more cannot detect overflow, so no link is shown.
- **Other widgets**: the generic load-failure and empty strings of the chart, calendar, map and image widgets are translated (`dashboard.error_*`, `dashboard.chart_empty`).

### SQL Example

```sql
INSERT INTO metadata.dashboard_widgets (
  dashboard_id, widget_type, title, entity_key, config, sort_order, width, height
) VALUES (
  v_dashboard_id,
  'filtered_list',
  '2025 Season Teams',
  'teams',
  jsonb_build_object(
    'filters', jsonb_build_array(
      jsonb_build_object('column', 'season_year', 'operator', 'eq', 'value', 2025)
    ),
    'orderBy', 'age_group',
    'orderDirection', 'asc',
    'limit', 20,
    'showColumns', jsonb_build_array('display_name', 'age_group')
  ),
  1, 1, 1
);
```

### How It Works

1. **Config parsing**: Component extracts typed config from JSONB
2. **Property fetching**: Gets schema properties for the entity
3. **Select string building**: Uses `SchemaService.propertyToSelectString()` for foreign key expansion
4. **Query execution**: DataService builds PostgREST URL with filters
5. **Rendering**: Table uses `DisplayPropertyComponent` to render each cell value

**Important**: The template passes `record[column]` (not the whole record) to `DisplayPropertyComponent`. This extracts the specific column value, which for foreign keys is a nested object like `{ id: 1, display_name: 'Open' }`.

## MapWidgetConfig

Displays entity records with geography columns on an interactive map.

### Complete Configuration Reference

```typescript
interface MapWidgetConfig {
  // Data source (required)
  entityKey: string;            // Entity to display (e.g., 'participants')
  mapPropertyName: string;      // Geography column name (e.g., 'home_location')

  // Filtering (optional)
  filters?: WidgetFilter[];     // Same filter format as filtered_list

  // Display options (optional)
  showColumns?: string[];       // Columns to include in marker popup (default: ['display_name'])

  // Clustering (optional)
  enableClustering?: boolean;   // Group nearby markers (default: false)
  clusterRadius?: number;       // Cluster radius in pixels (default: 50)

  // Performance (optional)
  maxMarkers?: number;          // Limit total markers (default: 500)
}
```

### SQL Example

```sql
INSERT INTO metadata.dashboard_widgets (
  dashboard_id, widget_type, title, entity_key, config, sort_order, width, height
) VALUES (
  v_dashboard_id,
  'map',
  'Our Full Community',
  'participants',
  jsonb_build_object(
    'entityKey', 'participants',
    'mapPropertyName', 'home_location',
    'filters', jsonb_build_array(
      jsonb_build_object(
        'column', 'status',
        'operator', 'in',
        'value', jsonb_build_array('Active', 'Alumni')
      )
    ),
    'showColumns', jsonb_build_array('display_name', 'enrolled_date', 'status'),
    'enableClustering', true,
    'clusterRadius', 50,
    'maxMarkers', 500
  ),
  2, 1, 2
);
```

### Geography Data Requirements

Your entity must have:
1. A `geography(Point, 4326)` column (e.g., `home_location`)
2. A computed text function: `home_location_text` returning `ST_AsText(home_location)`

The widget automatically fetches the `_text` field to get WKT format coordinates.

### How It Works

1. **Config parsing**: Extracts typed MapWidgetConfig
2. **Property fetching**: Gets schema properties
3. **Select string building**: Includes geography `_text` field
4. **Query execution**: Fetches records with filters
5. **Marker transformation**: Converts `{ id, display_name, home_location_text }` to `{ id, name, wkt }`
6. **Map rendering**: GeoPointMapComponent displays markers with optional clustering

## CalendarWidgetConfig

Displays entity records with time_slot columns on an interactive calendar with month/week/day views.

### Complete Configuration Reference

```typescript
interface CalendarWidgetConfig {
  // Data source (required)
  entityKey: string;              // Entity to display (e.g., 'reservations', 'appointments')
  timeSlotPropertyName: string;   // time_slot column name (e.g., 'time_slot', 'scheduled_time')

  // Filtering (optional)
  filters?: WidgetFilter[];       // Same filter format as filtered_list

  // Display options (optional)
  colorProperty?: string;         // hex_color column for event colors
  defaultColor?: string;          // Fallback event color (default: '#3B82F6')
  initialView?: string;           // 'dayGridMonth', 'timeGridWeek', 'timeGridDay' (default: 'timeGridWeek')
  initialDate?: string;           // YYYY-MM-DD format (default: today)

  // Interaction (optional)
  showCreateButton?: boolean;     // Display "Create {Entity}" button (default: false)

  // Performance (optional)
  maxEvents?: number;             // Limit total events (default: 1000)

  // Display columns (optional)
  showColumns?: string[];         // Columns for future tooltip display (Phase 3+)
}
```

### SQL Example

```sql
INSERT INTO metadata.dashboard_widgets (
  dashboard_id, widget_type, title, entity_key, config, sort_order, width, height
) VALUES (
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
    'initialDate', '2025-03-15',
    'showCreateButton', true,
    'maxEvents', 500,
    'filters', jsonb_build_array(
      jsonb_build_object(
        'column', 'status',
        'operator', 'neq',
        'value', 'cancelled'
      )
    ),
    'showColumns', jsonb_build_array('display_name', 'resource_id', 'status')
  ),
  1, 2, 2  -- sort_order, width (full width), height (medium)
);
```

### TimeSlot Data Requirements

Your entity must have:
1. A `time_slot` column using the `time_slot` domain (PostgreSQL `tstzrange`)
2. BTREE_GIST extension installed: `CREATE EXTENSION IF NOT EXISTS btree_gist;`
3. (Optional) A `hex_color` column for per-event coloring

The `time_slot` domain stores timestamp ranges with timezone. Data format:
- **Storage**: `["2025-03-15 14:00:00+00","2025-03-15 16:00:00+00")`
- **Display**: "Mar 15, 2025 2:00 PM - 4:00 PM" (in user's local timezone)

### The `ov` (Overlaps) Operator

The calendar widget uses the `ov` operator to filter events based on the visible date range:

```sql
-- Automatically applied when user navigates calendar
WHERE time_slot && '[2025-03-10T00:00:00Z,2025-03-17T00:00:00Z)'
```

This operator finds all events that overlap with the specified date range.

### How It Works

1. **Config parsing**: Extracts typed CalendarWidgetConfig
2. **Property fetching**: Gets schema properties including time_slot and color fields
3. **Initial render**: The calendar renders at once under its loading overlay and reports its visible range (`dateRangeChange`). The widget sends no request before that, so it never fetches events outside the visible range (since v0.80.0; earlier versions first fetched up to `maxEvents` rows from any date).
4. **Date navigation**: User changes calendar view/date → `dateRangeChange` fires again, and the new fetch cancels any fetch still in flight
5. **Dynamic filtering**: Combines static filters + date range filter (ov operator)
6. **Query execution**: Fetches records matching filters
7. **Event transformation**: Converts `{ id, display_name, time_slot, color }` to `{ id, title, start, end, color }`
8. **Calendar rendering**: TimeSlotCalendarComponent displays events with FullCalendar
9. **Event interaction**: Click opens detail page in new tab
10. **Auto-refresh**: If `refresh_interval_seconds` is set, refetches the visible range on that interval (v0.80.0 fixed a duplicate check that had skipped every refresh)

### Common Use Cases

**Resource Scheduling**:
```sql
-- Display room/equipment reservations with color-coded status
config := jsonb_build_object(
  'entityKey', 'reservations',
  'timeSlotPropertyName', 'time_slot',
  'colorProperty', 'status_color',
  'showCreateButton', true,
  'filters', jsonb_build_array(
    jsonb_build_object('column', 'resource_id', 'operator', 'eq', 'value', 5)
  )
);
```

**Appointment Calendar**:
```sql
-- Show appointments for specific user with week view
config := jsonb_build_object(
  'entityKey', 'appointments',
  'timeSlotPropertyName', 'scheduled_time',
  'initialView', 'timeGridWeek',
  'showCreateButton', true,
  'filters', jsonb_build_array(
    jsonb_build_object('column', 'assigned_user_id', 'operator', 'eq', 'value', current_user_id())
  )
);
```

**Event Calendar**:
```sql
-- Display all upcoming events in month view
config := jsonb_build_object(
  'entityKey', 'events',
  'timeSlotPropertyName', 'event_time',
  'initialView', 'dayGridMonth',
  'defaultColor', '#10B981'
);
```

## DashboardNavigationWidgetConfig

Provides client-side navigation between dashboards using Angular's `routerLink` directive. This widget is ideal for storymap-style sequential dashboards.

To keep the chapters after the first out of the navbar's dashboard selector, set `show_in_selector = false` on them (v0.82.0). They stay reachable through this widget and by direct link. The StoryMap example does this (`examples/storymap/init-scripts/08_storymap_unlisted_chapters.sql`); see `docs/INTEGRATOR_GUIDE.md` (Unlisted dashboards).

### Complete Configuration Reference

```typescript
interface DashboardNavigationWidgetConfig {
  // Navigation buttons (optional)
  backward?: {
    url: string;    // Route URL (e.g., '/dashboard/3')
    text: string;   // Button label
  };
  forward?: {
    url: string;    // Route URL
    text: string;   // Button label
  };

  // Progress chips (required)
  chips: Array<{
    text: string;   // Chip label (e.g., '2018')
    url: string;    // Route URL (e.g., '/')
  }>;

  // Size of every button and chip (optional, v0.77.1+)
  size?: 'xs' | 'sm' | 'md' | 'lg';  // Default: 'xs'
}
```

### SQL Example

```sql
INSERT INTO metadata.dashboard_widgets (
  dashboard_id, widget_type, title, config, sort_order, width, height
) VALUES (
  v_dashboard_id,
  'dashboard_navigation',
  NULL,  -- Navigation widgets typically have no title
  jsonb_build_object(
    'backward', jsonb_build_object('url', '/dashboard/3', 'text', '2020: Building Momentum'),
    'forward', jsonb_build_object('url', '/dashboard/5', 'text', '2025: Impact at Scale'),
    'chips', jsonb_build_array(
      jsonb_build_object('text', '2018', 'url', '/'),
      jsonb_build_object('text', '2020', 'url', '/dashboard/3'),
      jsonb_build_object('text', '2022', 'url', '/dashboard/4'),
      jsonb_build_object('text', '2025', 'url', '/dashboard/5')
    )
  ),
  100,  -- High sort_order places at bottom
  2,    -- Full width
  1     -- Minimal height
);
```

### Features

- **Client-side navigation**: Uses Angular `routerLink` for instant transitions without page reload
- **Active chip highlighting**: Current dashboard chip displays as `btn-primary` with `aria-current="page"`
- **Uniform sizing** (v0.77.1+): Prev/next buttons and chips share one DaisyUI button size, set by `size` (`xs` by default; `md` is DaisyUI's unmodified `btn`). Add `'size', 'sm'` to the config object for larger touch targets
- **Invisible placeholders**: When `backward` or `forward` is omitted, an invisible placeholder maintains layout alignment while the widget is single-row
- **Stacked layout** (v0.77.1+): When the widget itself is narrower than 36rem (576px), on phones or in a half-width column, the chips take their own centered row and prev/next sit beneath them at opposite ends; placeholders are dropped. This uses a Tailwind container query (`@container` / `@xl:`), so it follows the widget's width, not the viewport's. Long prev/next labels that can't share a row stack one above the other
- **DaisyUI styling**: Uses `btn` and flex utilities

### Layout Patterns

**First dashboard (no backward):**
```sql
jsonb_build_object(
  'forward', jsonb_build_object('url', '/dashboard/3', 'text', 'Next Chapter'),
  'chips', jsonb_build_array(...)
)
```

**Middle dashboards (both directions):**
```sql
jsonb_build_object(
  'backward', jsonb_build_object('url', '/dashboard/3', 'text', 'Previous'),
  'forward', jsonb_build_object('url', '/dashboard/5', 'text', 'Next'),
  'chips', jsonb_build_array(...)
)
```

**Last dashboard (loop back):**
```sql
jsonb_build_object(
  'backward', jsonb_build_object('url', '/dashboard/4', 'text', '2022: Acceleration'),
  'forward', jsonb_build_object('url', '/', 'text', '↺ Back to Start'),
  'chips', jsonb_build_array(...)
)
```

### Why Not Markdown with HTML?

Previous implementations used markdown widgets with HTML links (`<a href="...">`). While functional, this approach causes full page reloads because standard HTML links bypass Angular's router. The `dashboard_navigation` widget solves this by using `routerLink` for client-side navigation, providing:

- Instant transitions (no white flash)
- Preserved application state
- Better user experience for narrative flows

## NavButtonsWidgetConfig

Displays a flexible set of navigation buttons with optional header and description. More general-purpose than the sequential `dashboard_navigation` widget—ideal for quick action panels, link collections, or navigation hubs.

### Complete Configuration Reference

```typescript
interface NavButtonsWidgetConfig {
  // Optional header text displayed above the buttons
  header?: string;

  // Optional description/instructions text
  description?: string;

  // Array of navigation buttons (required)
  buttons: Array<{
    text: string;      // Button label (required)
    url: string;       // Internal route URL (required)
    icon?: string;     // Material Symbol name (optional, e.g., 'home', 'settings')
    variant?: 'primary' | 'secondary' | 'accent' | 'outline' | 'ghost' | 'link';  // Default: 'outline'
  }>;
}
```

### SQL Example

```sql
INSERT INTO metadata.dashboard_widgets (
  dashboard_id, widget_type, title, config, sort_order, width, height
) VALUES (
  v_dashboard_id,
  'nav_buttons',
  NULL,  -- Header is in config, title usually not needed
  jsonb_build_object(
    'header', 'Quick Actions',
    'description', 'Navigate to commonly used areas',
    'buttons', jsonb_build_array(
      jsonb_build_object('text', 'View Issues', 'url', '/view/issues', 'icon', 'bug_report', 'variant', 'primary'),
      jsonb_build_object('text', 'Add User', 'url', '/create/users', 'icon', 'person_add', 'variant', 'outline'),
      jsonb_build_object('text', 'Reports', 'url', '/dashboard/5', 'icon', 'bar_chart'),
      jsonb_build_object('text', 'Settings', 'url', '/settings', 'icon', 'settings', 'variant', 'ghost')
    )
  ),
  1,    -- sort_order
  2,    -- Full width
  1     -- Minimal height
);
```

### Features

- **Flexible button array**: Add as many navigation buttons as needed
- **Optional header/description**: Provide context for the navigation options
- **Icon support**: Uses Material Symbols Outlined (same as rest of Civic OS)
- **Style variants**: Match button importance with DaisyUI button styles
- **Client-side navigation**: Uses Angular `routerLink` for instant transitions
- **Responsive layout**: Buttons wrap on smaller screens using flexbox

### Button Variants

| Variant | DaisyUI Class | Use Case |
|---------|---------------|----------|
| `primary` | `btn-primary` | Main action, call-to-action |
| `secondary` | `btn-secondary` | Important but not primary |
| `accent` | `btn-accent` | Highlight or special action |
| `outline` | `btn-outline` | Default, subtle buttons |
| `ghost` | `btn-ghost` | Minimal, text-like buttons |
| `link` | `btn-link` | Link-style, underlined on hover |

### Common Icon Names

Use Material Symbols Outlined names:
- Navigation: `home`, `arrow_back`, `arrow_forward`, `menu`
- Actions: `add_circle`, `edit`, `delete`, `settings`
- Content: `bug_report`, `bar_chart`, `person`, `group`
- Files: `folder`, `description`, `upload`, `download`

Browse all icons at: https://fonts.google.com/icons

### Use Cases

**Quick Actions Panel:**
```sql
jsonb_build_object(
  'header', 'Quick Actions',
  'buttons', jsonb_build_array(
    jsonb_build_object('text', 'New Issue', 'url', '/create/issues', 'icon', 'add_circle', 'variant', 'primary'),
    jsonb_build_object('text', 'My Tasks', 'url', '/view/tasks?assigned_to=me', 'icon', 'task_alt')
  )
)
```

**Admin Navigation Hub:**
```sql
jsonb_build_object(
  'header', 'Administration',
  'description', 'System configuration and management',
  'buttons', jsonb_build_array(
    jsonb_build_object('text', 'Users', 'url', '/view/users', 'icon', 'group'),
    jsonb_build_object('text', 'Roles', 'url', '/permissions', 'icon', 'admin_panel_settings'),
    jsonb_build_object('text', 'Entities', 'url', '/entity-management', 'icon', 'table_chart'),
    jsonb_build_object('text', 'Properties', 'url', '/property-management', 'icon', 'list')
  )
)
```

**Dashboard Switcher (without sequential prev/next):**
```sql
jsonb_build_object(
  'header', 'View By',
  'buttons', jsonb_build_array(
    jsonb_build_object('text', 'Overview', 'url', '/', 'variant', 'primary'),
    jsonb_build_object('text', 'By Region', 'url', '/dashboard/2'),
    jsonb_build_object('text', 'By Status', 'url', '/dashboard/3'),
    jsonb_build_object('text', 'Timeline', 'url', '/dashboard/4')
  )
)
```

### nav_buttons vs dashboard_navigation

| Feature | `nav_buttons` | `dashboard_navigation` |
|---------|---------------|------------------------|
| Layout | Horizontal button row | Prev/Next with progress chips |
| Icons | Yes | No |
| Button styles | Configurable per-button | Fixed (outline/primary); one `size` for all |
| Header/Description | Yes | No |
| Best for | Quick actions, link hubs | Sequential storymap flows |

## ChartWidgetConfig

**Version**: v0.61.0
**Library**: Unovis (F5) — SVG rendering, CSS variable theming
**Registration key**: `chart`

Renders pre-aggregated data from PostgreSQL VIEWs as grouped bar charts. Aggregation logic lives in SQL; the widget is presentation-only.

### Config Interface

```typescript
interface ChartWidgetConfig extends FilteredEntityWidgetBase {
  chartType?: 'bar';               // Extensible later: 'line' | 'pie' | 'donut'
  labelColumn: string;             // x-axis categories (e.g., 'week_label')
  valueColumns: string[];          // y-axis values — one column per bar series
  seriesLabels?: string[];         // Legend labels (e.g., ['Total', 'Poor Outcome'])
  orderBy?: string;                // Sort column (default: labelColumn)
  orderDirection?: 'asc' | 'desc';
  limit?: number;                  // Max data points (default: 50)
  colorMode?: 'theme' | 'custom';  // 'theme' = DaisyUI palette (default)
  seriesColors?: string[];         // DaisyUI names ('primary', 'error') or hex ('#ff0000')
  yAxisLabel?: string;
  xAxisLabel?: string;
}
```

### Key Design Decisions

1. **`isSummaryView: true`**: Chart VIEWs lack `id` columns. This flag prevents DataService from auto-appending `id` to the select list.
2. **No SchemaService**: Chart VIEWs return flat, denormalized data — no FK expansion needed.
3. **`not-prose` wrapper**: Prevents Tailwind Typography from interfering with SVG elements.
4. **Theme reactivity**: Colors re-resolve on theme change via `effect()` watching `ThemeService.theme()`.
5. **DaisyUI color names**: `seriesColors` accepts DaisyUI names like `'primary'`, `'error'` — resolved to hex at render time, so they follow the active theme.

### SQL Example: Simple Bar Chart

```sql
-- 1. Create a chart-ready VIEW (pre-aggregated, no id column)
CREATE OR REPLACE VIEW issues_by_status AS
SELECT
  s.display_name AS status_label,
  COUNT(*) AS issue_count
FROM issues i
JOIN metadata.statuses s ON i.status_id = s.id
GROUP BY s.display_name, s.sort_order
ORDER BY s.sort_order;

GRANT SELECT ON issues_by_status TO web_anon, authenticated;

-- 2. Add chart widget to dashboard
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
  5, 2, 2
);
```

### SQL Example: Grouped Bar Chart (Multi-Series)

```sql
-- 1. Create VIEW with multiple value columns
CREATE OR REPLACE VIEW referrals_per_week AS
SELECT
  TO_CHAR(DATE_TRUNC('week', referral_date), 'MM/DD') AS week_label,
  DATE_TRUNC('week', referral_date)::date AS week_start,
  COUNT(*) AS total_referrals,
  COUNT(*) FILTER (WHERE outcome = 'poor') AS poor_outcome_referrals
FROM referrals
GROUP BY DATE_TRUNC('week', referral_date)
ORDER BY week_start DESC LIMIT 12;

GRANT SELECT ON referrals_per_week TO web_anon, authenticated;

-- 2. Widget config: multiple valueColumns = grouped bars
INSERT INTO metadata.dashboard_widgets (
  dashboard_id, widget_type, entity_key, title, config, sort_order, width, height
) VALUES (
  1, 'chart', 'referrals_per_week', 'Referrals Per Week',
  jsonb_build_object(
    'labelColumn', 'week_label',
    'valueColumns', jsonb_build_array('total_referrals', 'poor_outcome_referrals'),
    'seriesLabels', jsonb_build_array('Total Referrals', 'Poor Outcome'),
    'seriesColors', jsonb_build_array('primary', 'error'),
    'colorMode', 'custom',
    'orderBy', 'week_start',
    'orderDirection', 'asc',
    'xAxisLabel', 'Week',
    'yAxisLabel', 'Referrals'
  ),
  5, 2, 2
);
```

### Config Reference

| Property | Required | Default | Description |
|----------|----------|---------|-------------|
| `labelColumn` | Yes | — | Column for x-axis labels |
| `valueColumns` | Yes | — | Array of columns for bar heights |
| `seriesLabels` | No | — | Legend labels (one per valueColumn) |
| `chartType` | No | `'bar'` | Chart type (only `'bar'` for v1) |
| `orderBy` | No | `labelColumn` | Sort column |
| `orderDirection` | No | `'asc'` | Sort direction |
| `limit` | No | `50` | Max data points |
| `colorMode` | No | `'theme'` | `'theme'` = auto DaisyUI, `'custom'` = explicit |
| `seriesColors` | No | — | DaisyUI names or hex per series |
| `xAxisLabel` | No | — | X-axis label text |
| `yAxisLabel` | No | — | Y-axis label text |
| `filters` | No | `[]` | PostgREST filters (inherited from base) |

### Troubleshooting

| Problem | Cause | Fix |
|---------|-------|-----|
| "No data to display" | VIEW returns no rows, or `entity_key` doesn't match VIEW name | Check PostgREST: `curl http://localhost:3000/your_view` |
| Bars all black | Running in SSR or `getComputedStyle` returns empty | Fallback palette used — check Canvas API availability |
| X-axis labels missing | `labelColumn` doesn't match a column in the VIEW | Verify column names match exactly |
| 404 from PostgREST | VIEW not granted to `web_anon`/`authenticated` | Add `GRANT SELECT ON your_view TO authenticated;` |

## StatCardWidgetConfig

**Version**: v0.99.0 (issue #279)
**Registration key**: `stat_card`

One number from a registered report: a large value, a label, its period, and optionally the change from an earlier period. The card reads the report registry (`schema_report_views`), never a VIEW name or column, so a report's VIEW can be renamed, split or reshaped and re-registered without editing a widget. See `docs/INTEGRATOR_GUIDE.md` (Reports) for writing and registering the VIEW.

### Config Interface

```typescript
interface StatCardWidgetConfig {
  report: string;                                    // report_key from register_report_view()
  measure?: string;                                  // measure_key; default: the report's default_measure_key
  bucket?: 'month' | 'quarter' | 'year' | 'fiscal_year';         // default: default_bucket_kind
  period?: 'current' | 'previous' | 'last_complete'; // default: default_period
  comparison?: 'none' | 'prior_period' | 'prior_year';            // default: default_comparison
  pins?: Record<string, string | number | null>;     // axis_key → value; null = the all-values row
  label?: string;                                    // default: the measure's display name
}
```

`entity_key` is not used. Every key except `report` is optional; a card with `{ "report": "people_served" }` follows the report's defaults, so changing a default in the registry changes every card that does not override it.

### SQL Example

```sql
INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, config, sort_order, refresh_interval_seconds)
VALUES (
  5, 'stat_card',
  jsonb_build_object(
    'report', 'tool_borrowers',
    'measure', 'borrowers',
    'bucket', 'quarter',
    'comparison', 'prior_period',
    'pins', jsonb_build_object('category', 2),   -- the Hand Tools row; omit for all categories
    'label', 'Hand tool borrowers this quarter'
  ),
  30, 300
);
```

`label` is translated by `translate_widget_config()` (key `widget_config:dashboard.<id>.widget.<id>.label`) and listed at `/admin/translations`. The neighborhood-hub example's "NEH Lending Impact" dashboard (`init-scripts/50_neh_lending_report.sql`) has four cards; the mottpark example (`init-scripts/36_mpra_payments_report.sql`) has a money card.

### How It Works

1. **Plan** (core `planStatCard()`): finds the report, then the measure; applies the overrides (an unknown value falls back to the default with a console warning); and pins every grain column except the period column. The bucket kind column is pinned to the bucket. Each axis is pinned to the widget's `pins` value, else the axis's `default_pin`; a NULL pin selects the all-values row (`all_values_column = true`, or a NULL axis value when the axis has no such column). So the read returns one row per bucket.
2. **Buckets**: `POST /rpc/report_periods` for the bucket kind over three years back from today (core `statCardWindow()`), which holds the current bucket, the one before it and either one's bucket a year earlier.
3. **Read**: one `GET` on the report's VIEW (core `statCardQuery()`) selecting the period column, the measure column (as `<column>::numeric` for format `money`, since PostgREST sends a `money` column as text) and its suppressed column, with the pins and `period_column=in.(…)` over those buckets. Two requests in all, with or without a comparison.
4. **Pick** (core `pickStatCardCells()`): `current` is the bucket holding today, `previous` the one before it, `last_complete` the newest bucket that ended by today and has a row. The compared bucket is the one before (`prior_period`) or the one starting a year earlier (`prior_year`).
5. **Compare** (core `compareStatCardCells()`): the change and percent change; the arrow's color follows the measure's `trend` (`up_is_good`, `down_is_good`, `neutral`). No comparison is shown when either cell is suppressed or empty.

The VIEW's own RLS applies: an invoker VIEW counts only the rows the viewer can read.

### Display

| State | Shown |
|-------|-------|
| Value | Value in the measure's `format` (see below), `unit_label` after it, the label, the period ("December 2026", "Q4 2026", "FY 2026"), and a change badge ("↑ 12% vs. Q3 2026") whose screen-reader text is a sentence ("Up 12% from Q3 2026") |
| Suppressed | "Too few to show" (the row's suppressed column is true); never the threshold |
| Empty | "No data yet" (no row for the bucket, or a NULL value) |
| Missing | "This measure is no longer in this report" when the report, the measure, or a registered column of the VIEW is gone; never a load error |
| Error | "Failed to load this measure" |

Formats: `number` up to two decimals; `money` two decimals, in US dollars when there is no `unit_label` (since v0.102.1), in the named currency when it is an ISO 4217 code (`EUR`), and as a plain number followed by any other label; `percent` takes a number of percent (42.5, not 0.425); `hours` up to one decimal, with the locale's hours unit when there is no `unit_label`. All use the current language's number and date formats.

A `pins` key the report has no axis for is ignored with a console warning, and the card still shows. Fiscal years are named by the calendar year they start in, or "FY 2025–2026" when they span two.

`refresh_interval_seconds` reloads the card in place, keeping the shown value until the new one arrives. A `reports` row in `schema_cache_versions` refetches the registry on the next navigation after any registration.

### Not in this version

- **Link to a filtered List page.** The card does not link to the records behind it; a report VIEW has no List page, and mapping a bucket and pins back to an entity's filters is not designed yet.
- **Threshold colors.** The value is not colored by bands (for example, red below a target). Only the change badge is colored, by `trend`.
- **Chart widgets reading the registry.** The chart widget still names its VIEW and columns (`entity_key`, `labelColumn`, `valueColumns`).

### Troubleshooting

| Problem | Cause | Fix |
|---------|-------|-----|
| "This measure is no longer in this report" | The report or measure key is not registered, or the VIEW lost a registered column (`schema_report_views.missing_columns`) | `SELECT report_key, missing_columns FROM schema_report_views;` then re-register the report |
| "Too few to show" | The cell's count is below `report_min_cell_size` (default 5) | Expected; choose a larger bucket or the all-values row |
| "No data yet" for a bucket with activity | The VIEW has no row for that bucket, or the viewer's RLS hides the rows | Check `GET /<view>?bucket_kind=eq.month&bucket_start=eq.2026-12-01` with the viewer's token |
| A card ignores a pin | The `pins` key is not an `axis_key` of the report (console warning names it) | Use the `axis_key`, not the column name |
| "No component registered for widget type: stat_card" | Frontend older than v0.99.0 | Upgrade the frontend |

## Widget Grid Layout

Widgets use a 2-column grid system:

- **width**: 1 = half-width, 2 = full-width
- **height**: 1-3 grid rows
- **sort_order**: Determines layout order (lower = earlier)

### Layout Patterns

**Side-by-side (text left, map right):**
```sql
-- Markdown: sort_order=1, width=1
-- Map: sort_order=2, width=1
```

**Full-width list:**
```sql
-- List: sort_order=3, width=2
```

**Two lists side-by-side:**
```sql
-- List 1: sort_order=3, width=1
-- List 2: sort_order=4, width=1
```

## Common Errors and Troubleshooting

### Error: `failed to parse filter (in.Active,Alumni)`

**Cause**: The `in` operator value is a string instead of an array.

**Fix**: Use `jsonb_build_array()` for array values:
```sql
-- Correct
jsonb_build_object('column', 'status', 'operator', 'in',
  'value', jsonb_build_array('Active', 'Alumni'))

-- Wrong
jsonb_build_object('column', 'status', 'operator', 'in',
  'value', 'Active,Alumni')
```

### Key filter errors

Each reason below is a `KeyFilterError` from `@civic-os/core`, shown in the widget's error area.

| Message | Reason | Cause | Fix |
|---------|--------|-------|-----|
| "This widget filters on "x", which does not exist for y." | `unknown_key` | The key is not a value of that status or category type | Correct the key, or add the value |
| "This widget has an invalid filter on y." | `not_status_or_category` | The column does not exist on the entity, is not typed Status or Category (an integer FK with `status_entity_type` or `category_entity_type` set), or the key kind does not match it. The old `status.status_key` form fails this way | Use the real column, such as `status_id.status_key` |
| The same | `operator` | The operator is not one of `eq`, `neq`, `not.eq`, `in`, `not.in` | Use an allowed operator |
| The same | `invalid_value` | `in` or `not.in` without a non-empty array of keys, or another operator without a single key | Match the value to the operator |
| "The filter values for y could not be loaded." | `unavailable` | The lookup failed, or the type has no values | Reload. The resolver clears the empty result from the cache, so the next load retries |

### Error: `[Object object]` displayed in table

**Cause**: Passing whole record instead of column value to DisplayPropertyComponent.

**Fix**: In template, use `record[column]` not `record`:
```html
<app-display-property [datum]="record[column]" />
```

### Error: Map shows no markers

**Possible causes:**
1. **Missing geography data**: Check that records have non-NULL geography values
2. **Filter mismatch**: Verify filter dates/values match your data
3. **Missing _text field**: Entity needs computed `column_name_text` returning `ST_AsText()`

**Debug steps:**
1. Check browser DevTools Network tab for the API response
2. Verify the response contains records with `mapPropertyName_text` values
3. Check console for "Map widget error" messages

### Error: No data loaded (empty response)

**Possible causes:**
1. **Filter too restrictive**: Check filter values match actual data
2. **Date range mismatch**: Historical dates vs recent data
3. **Entity key mismatch**: `entity_key` must match table name

**Debug**: Query the entity directly via PostgREST to verify data exists:
```bash
curl "http://localhost:3000/participants?limit=5"
```

## Development Patterns

### Signal-First Architecture

Widgets use Angular's signal-first pattern with computed signals and effects:

```typescript
// Computed signal derives from input
config = computed<MapWidgetConfig>(() => this.widget().config as MapWidgetConfig);

// Effect reacts to computed signal changes
constructor() {
  effect((onCleanup) => {
    const cfg = this.config();             // the only signals this effect depends on
    const load = untracked(() =>           // the load runs outside the reactive graph
      this.schemaService.getProperties().pipe(
        switchMap(props => this.dataService.getData(buildQuery(cfg, props)))
      ).subscribe(rows => this.records.set(rows))
    );
    onCleanup(() => load.unsubscribe());   // a re-run or destroy cancels the load in flight
  });
}
```

**Why this pattern?**
- Inputs may not be available during class construction
- Computed signals only run when dependencies change
- An effect tracks every signal read while its body runs, including reads inside the services it
  calls. `getProperties()` reads the entities signal while its cache is cold, so a tracked load
  re-runs when the schema finishes loading, and every widget on the dashboard sent its data request
  twice (fixed in v0.80.0). Read the config first, then start the load in `untracked()`.
- `onCleanup` cancels the previous run's requests, so a slow response for an old config, or one
  that lands after the widget is destroyed, never overwrites newer state. When something other than
  the effect also starts a load (the calendar's refresh timer), keep the subscription in a field,
  cancel it before each new load, and cancel it on `DestroyRef.onDestroy`.
- The same rule applies to admin pages: see `docs/notes/ADMIN_PAGE_PITFALLS.md`.

### Property Select String Building

Always use `SchemaService.propertyToSelectString()` to build column selects:

```typescript
const propsToSelect = entityProps.filter(p => columnNames.includes(p.column_name));
const columns = propsToSelect.map(p => SchemaService.propertyToSelectString(p));
```

This handles:
- Foreign key expansion: `status_id:statuses(id,display_name)`
- User references: `assigned_user_id:civic_os_users(id,display_name,full_name,email)`
- Simple columns: `display_name`

### Adding New Widget Types

1. Create component in `src/app/components/widgets/`
2. Define TypeScript interface for config
3. Register in `WidgetComponentRegistry` (app.config.ts)
4. Add widget_type to `metadata.widget_types` table
5. Document config properties in this guide

See `docs/INTEGRATOR_GUIDE.md` for complete widget registration example.

## See Also

- `docs/INTEGRATOR_GUIDE.md` - Dashboard creation examples
- `docs/notes/DASHBOARD_DESIGN.md` - Architecture and design decisions
- `examples/storymap/` - Complete working example with all widget types
