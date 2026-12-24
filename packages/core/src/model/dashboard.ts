/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

/* eslint-disable @typescript-eslint/no-explicit-any -- moved verbatim from src/app/interfaces; PostgREST payloads are untyped JSON and tightening `any` would change the public types (SDK P1.4+). */

import type { ReportBucketKind, ReportComparison, ReportPeriodChoice } from './report.js';

/**
 * Dashboard metadata and configuration.
 * Represents a collection of widgets displayed together.
 *
 * @consumer app
 */
export interface Dashboard {
  id: number;
  /**
   * Stable, write-once key that scripts find the dashboard by, null when none was set. Routes and links use
   * the id. Returned by get_dashboards() and get_dashboard() since v0.104.0, whose frontend requires a
   * matching database.
   */
  dashboard_key: string | null;
  display_name: string;
  description: string | null;
  is_default: boolean;
  is_public: boolean;
  show_title: boolean;
  sort_order: number;
  created_by: string | null;
  created_at: string;
  updated_at: string;
  is_role_default?: boolean;
  /**
   * false leaves the dashboard out of the dashboard selector; it stays reachable by link, from navigation
   * widgets and as a landing dashboard. Listing only, not access control. NOT NULL in the database and
   * returned by get_dashboards() and get_dashboard() since v0.82.0, whose frontend requires a matching
   * database.
   */
  show_in_selector: boolean;
  widgets?: DashboardWidget[];  // Embedded widgets from PostgREST
}

/**
 * Widget configuration and metadata.
 * Uses hybrid storage: common fields as columns, widget-specific config in JSONB.
 *
 * @consumer app
 */
export interface DashboardWidget {
  id: number;
  dashboard_id: number;
  widget_type: string;
  title: string | null;
  entity_key: string | null;
  refresh_interval_seconds: number | null;
  sort_order: number;
  width: number;  // 1-2 grid columns
  height: number; // 1-3 grid rows
  config: Record<string, any>;  // Widget-specific configuration (JSONB)
  created_at: string;
  updated_at: string;
}

/**
 * Widget type metadata from metadata.widget_types table.
 * Defines available widget types and their properties.
 *
 * @consumer app
 */
export interface WidgetType {
  widget_type: string;
  display_name: string;
  description: string;
  icon_name: string;
  is_active: boolean;
  config_schema?: any;  // JSON Schema for validation (Phase 3)
}

/**
 * Configuration for markdown widget.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * @consumer app
 */
export interface MarkdownWidgetConfig {
  content: string;
  enableHtml: boolean;
}

/**
 * Base configuration for widgets that display filtered entity data.
 * Used by FilteredListWidget, MapWidget, and future data-driven widgets (charts, stats, etc.).
 *
 * This establishes the common pattern: fetch entity records → apply filters → display subset of columns.
 *
 * @consumer typed FilteredListWidgetConfig
 */
export interface FilteredEntityWidgetBase {
  filters?: FilterCondition[];  // Optional pre-filters applied to entity query
  showColumns?: string[];       // Properties to display (default: ['display_name'])
}

/**
 * Configuration for filtered list widget (Phase 2).
 * Extends the base filtered entity pattern with table-specific display options.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * @consumer app
 */
export interface FilteredListWidgetConfig extends FilteredEntityWidgetBase {
  orderBy: string;              // Column to sort by
  orderDirection: 'asc' | 'desc'; // Sort direction
  limit: number;                // Maximum records to display
  emptyMessage?: string;        // Text shown when no record matches (integrator-supplied, translatable); default is a neutral "Nothing to show"
  showSeeMore?: boolean;        // Show a "See more" link to the list page when more records match than `limit` (default true)
}

/**
 * Configuration for map widget (Phase 2).
 * Extends the base filtered entity pattern with geography-specific options.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * Displays filtered entity records with geography columns on an interactive map.
 *
 * @consumer app
 */
export interface MapWidgetConfig extends FilteredEntityWidgetBase {
  // Data source (required)
  entityKey: string;           // Which entity to show (e.g., 'participants', 'sponsors')
  mapPropertyName: string;     // Which geography column (e.g., 'home_location', 'location')

  // Result limiting (optional)
  maxMarkers?: number;         // Default 500 (performance safety limit)

  // Display (optional - inherited showColumns from base)
  popupTemplate?: string;      // Custom popup HTML template (Phase 3+)

  // Map behavior (optional)
  defaultZoom?: number;        // Override auto-fit zoom level
  defaultCenter?: [number, number]; // [lng, lat] - override auto-fit center

  // Clustering (optional)
  enableClustering?: boolean;  // Group nearby markers (default: false)
  clusterRadius?: number;      // Pixels for clustering (default: 50)

  // Future enhancements (Phase 4+)
  colorProperty?: string;      // hex_color column for marker colors
}

/**
 * Configuration for calendar widget (Phase 2).
 * Extends the base filtered entity pattern with time_slot-specific options.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * Displays filtered entity records with time_slot columns on an interactive calendar
 * with month/week/day views.
 *
 * @consumer app
 */
export interface CalendarWidgetConfig extends FilteredEntityWidgetBase {
  // Data source (required)
  entityKey: string;              // Which entity to show (e.g., 'reservations', 'appointments')
  timeSlotPropertyName: string;   // Which time_slot column (e.g., 'time_slot', 'scheduled_time')

  // Display options (optional)
  colorProperty?: string;         // hex_color column for event colors
  defaultColor?: string;          // Fallback event color (default: '#3B82F6')
  initialView?: 'dayGridMonth' | 'timeGridWeek' | 'timeGridDay'; // Default: 'timeGridWeek'
  initialDate?: string;           // YYYY-MM-DD format (default: today)

  // Month view options (optional)
  dayMaxEvents?: number | boolean; // Events per day before "+more" link (default: 2, true = auto-calc)
  eventDisplay?: 'auto' | 'block' | 'list-item' | 'background'; // Event rendering style (default: 'block')
  moreLinkClick?: 'popover' | 'day' | 'week'; // "+more" click behavior (default: 'day')

  // Performance (optional)
  maxEvents?: number;             // Maximum events to display (default: 1000)

  // Interaction (optional)
  showCreateButton?: boolean;     // Show "Create {Entity}" button (default: false)

  // Future enhancements (Phase 3+)
  // showColumns inherited from base - will be used for event tooltips
}

/**
 * Configuration for dashboard navigation widget (Phase 2).
 * Provides sequential navigation between dashboards with prev/next buttons
 * and progress indicator chips.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * @consumer app
 */
export interface DashboardNavigationWidgetConfig {
  // Previous button (optional - hidden placeholder shown if not provided)
  backward?: {
    url: string;   // Route URL (e.g., '/', '/dashboard/3')
    text: string;  // Button text (e.g., '2018: Foundation Year')
  };

  // Next button (optional - hidden placeholder shown if not provided)
  forward?: {
    url: string;
    text: string;
  };

  // Progress chips (required) - current route auto-highlighted
  chips: Array<{
    text: string;  // Chip label (e.g., '2018', '2020')
    url: string;   // Route URL
  }>;

  // DaisyUI button size for the prev/next buttons and every chip (default: 'xs', v0.77.1+)
  size?: 'xs' | 'sm' | 'md' | 'lg';
}

/**
 * Configuration for chart widget (v0.61.0).
 * Renders pre-aggregated data as grouped bar charts using Unovis.
 * Aggregation lives in PostgreSQL VIEWs; the widget is presentation only.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * @consumer app
 */
export interface ChartWidgetConfig extends FilteredEntityWidgetBase {
  chartType?: 'bar';               // Extensible later: 'line' | 'pie' | 'donut'
  labelColumn: string;             // x-axis categories (e.g., 'week_label')
  valueColumns: string[];          // y-axis values — one bar per column per label
                                   // Single entry = simple bar; multiple = grouped bar
  seriesLabels?: string[];         // Legend labels per series (e.g., ['Total', 'Poor Outcome'])
  orderBy?: string;                // Sort column (default: labelColumn)
  orderDirection?: 'asc' | 'desc';
  limit?: number;                  // Max bars (default: 50)
  colorMode?: 'theme' | 'custom';  // 'theme' = DaisyUI palette, 'custom' = explicit colors
  seriesColors?: string[];         // Colors per series: DaisyUI names ('primary', 'error') or hex ('#ff0000')
  yAxisLabel?: string;
  xAxisLabel?: string;
}

/**
 * Configuration for the stat card widget (v0.99.0): one value from a registered report VIEW, named by keys so
 * the report's VIEW and columns can change without editing the widget. Everything but `report` is an
 * override of the report's stat card defaults in `schema_report_views`. Stored in
 * dashboard_widgets.config as JSONB.
 *
 * @consumer app
 */
export interface StatCardWidgetConfig {
  /** The report's `report_key`. */
  report: string;
  /** A `measure_key` of the report; default the report's `default_measure_key`. */
  measure?: string;
  /** Default the report's `default_bucket_kind`. */
  bucket?: ReportBucketKind;
  /** Default the report's `default_period`. */
  period?: ReportPeriodChoice;
  /** Default the report's `default_comparison`. */
  comparison?: ReportComparison;
  /**
   * Axis key to the value the card shows (a dimension row id, a category key); `null` pins the all-values row.
   * An axis left out takes its `default_pin`. A key the report no longer has is ignored, with a warning.
   */
  pins?: Record<string, string | number | null>;
  /** Replaces the measure's name as the card's label; translated as `dashboard.<id>.widget.<id>.label`. */
  label?: string;
}

/**
 * Filter condition for widgets.
 * Used in filtered list and stat card widgets.
 *
 * @consumer typed FilteredListWidgetConfig
 */
export interface FilterCondition {
  column: string;
  operator: string;  // 'eq', 'neq', 'gt', 'gte', 'lt', 'lte', 'like', 'in'
  value: any;
}

/**
 * Configuration for navigation buttons widget.
 * Displays a flexible set of navigation buttons with optional header and description.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * @consumer app
 */
export interface NavButtonsWidgetConfig {
  // Optional header text displayed above the buttons
  header?: string;

  // Optional description/instructions text
  description?: string;

  // Array of navigation buttons (required)
  buttons: Array<{
    text: string;      // Button label (required)
    url: string;       // Internal route URL (required)
    icon?: string;     // Material Symbol name (optional, e.g., 'home', 'settings')
    variant?: 'primary' | 'secondary' | 'accent' | 'outline' | 'ghost' | 'link';  // Button style (default: 'outline')
  }>;
}

/**
 * Configuration for image widget (v0.38.0).
 * Displays a static image asset with art-directed responsive crops.
 * Uses <picture>/<source> elements for breakpoint-aware display.
 * Stored in dashboard_widgets.config as JSONB.
 *
 * @consumer app
 */
export interface ImageWidgetConfig {
  // The slug of the static asset to display (required)
  // References metadata.static_assets.slug
  static_asset: string;

  // Optional CSS object-fit for the image (default: 'cover')
  objectFit?: 'cover' | 'contain' | 'fill' | 'none';

  // Optional max height constraint (e.g., '300px', '50vh')
  maxHeight?: string;

  // Optional link URL — clicking the image navigates here
  linkUrl?: string;
}

/**
 * Static asset record from metadata.static_assets table.
 * Represents an uploaded image with art-directed responsive crops.
 *
 * @consumer app
 */
export interface StaticAsset {
  id: string;       // UUID
  slug: string;
  display_name: string;
  alt_text: string | null;
  original_file_id: string;    // UUID FK to metadata.files
  desktop_file_id: string | null;
  tablet_file_id: string | null;
  mobile_file_id: string | null;
  crop_state: CropState | null;
  created_by: string | null;   // UUID
  created_at: string;
  updated_at: string;
}

/**
 * Crop coordinates per breakpoint, stored in static_assets.crop_state JSONB.
 * Used to restore previous crop selections when re-editing.
 *
 * @consumer app
 */
export interface CropState {
  desktop?: CropCoordinates;
  tablet?: CropCoordinates;
  mobile?: CropCoordinates;
  /** Name of the selected crop preset profile (e.g., "Card Image", "Hero Banner") */
  profileName?: string;
}

/**
 * Crop coordinates for a single breakpoint.
 * Describes the region of the original image that was cropped.
 *
 * @consumer app
 */
export interface CropCoordinates {
  x: number;       // Left offset in pixels (relative to original image)
  y: number;       // Top offset in pixels
  width: number;   // Crop width in pixels
  height: number;  // Crop height in pixels
  ratio: number;   // Aspect ratio (width/height), e.g., 1.778 for 16:9
  /** Viewport-relative crop box position for restoring via ngx-image-cropper [cropper] input */
  cropperPosition?: { x1: number; y1: number; x2: number; y2: number };
  /** Whether the aspect ratio was unlocked (freeform) when this crop was made */
  ratioLocked?: boolean;
}

/**
 * Breakpoint definition for the crop workflow.
 * Defines the named breakpoints and their default aspect ratios.
 *
 * @consumer app
 */
export interface CropBreakpoint {
  key: 'desktop' | 'tablet' | 'mobile';
  label: string;          // e.g., 'Desktop (16:9)'
  ratio: number;          // Width/height ratio
  mediaQuery: string;     // CSS media query for <source> element
}

/**
 * Preset crop profiles for common use cases.
 * Pre-fills the 3 breakpoint aspect ratios as a UX convenience.
 *
 * @consumer app
 */
export interface CropPresetProfile {
  name: string;           // e.g., 'Hero Banner'
  description: string;
  breakpoints: {
    desktop: number;      // Aspect ratio for desktop
    tablet: number;       // Aspect ratio for tablet
    mobile: number;       // Aspect ratio for mobile
  };
}
