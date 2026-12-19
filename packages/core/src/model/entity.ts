/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

/* eslint-disable @typescript-eslint/no-explicit-any -- moved verbatim from src/app/interfaces; PostgREST payloads are untyped JSON and tightening `any` would change the public types (SDK P1.4+). */

/** @consumer app */
export interface SchemaEntityTable {
    display_name: string,
    sort_order: number,
    description: string | null,
    search_fields: string[] | null,
    show_map: boolean,
    map_property_name: string | null,
    map_color_property?: string | null,
    show_calendar: boolean,
    calendar_property_name: string | null,
    calendar_color_property: string | null,
    table_name: string,
    insert: boolean,
    select: boolean,
    update: boolean,
    delete: boolean,
    payment_initiation_rpc?: string | null,
    payment_capture_mode?: 'immediate' | 'deferred' | null,
    // Notes configuration (v0.16.0)
    enable_notes?: boolean,
    // Recurring configuration (v0.19.0)
    supports_recurring?: boolean,
    recurring_property_name?: string | null,
    // Virtual Entity flag (v0.28.0)
    // True when entity is backed by a VIEW with INSTEAD OF triggers
    is_view?: boolean,
    // Guided form membership (v0.48.0)
    guided_form_key?: string | null,
    // Rich junction flag (v0.51.0)
    // When true, junction table has extra editable columns beyond FKs
    is_rich_junction?: boolean,
    // Hybrid search columns (v0.55.2)
    // Explicit column names that tell the frontend how to search
    fulltext_search_column?: string | null,    // tsvector column for FTS (wfts operator)
    substring_search_column?: string | null,   // column for ILIKE substring search (pg_trgm)
    // Recurring conflict check (v0.92.0): a function in public the create-series wizard calls,
    // (p_template jsonb, p_occurrences tstzrange[]), to list a new series' overlaps
    recurring_conflict_rpc?: string | null,
    // Turned off (v0.100.0): false when an admin or the deployment role turned the entity off.
    // Only admins and the deployment role receive off entities; absent on older servers (enabled).
    is_enabled?: boolean,
}

/** @consumer app */
export interface ValidationRule {
    type: 'required' | 'min' | 'max' | 'minLength' | 'maxLength' | 'pattern' | 'fileType' | 'maxFileSize';
    value?: string;
    message: string;
}

/**
 * File reference returned from files table
 *
 * @consumer app
 */
export interface FileReference {
    id: string;
    entity_type: string;
    entity_id: string;
    file_name: string;
    file_type: string;
    file_size: number;
    s3_bucket: string;
    s3_key_prefix: string;
    s3_original_key: string;
    s3_thumbnail_small_key?: string;
    s3_thumbnail_medium_key?: string;
    s3_thumbnail_large_key?: string;
    thumbnail_status: 'pending' | 'processing' | 'completed' | 'failed' | 'not_applicable';
    thumbnail_error?: string;
    property_name?: string;  // Column name of entity property referencing this file (v0.39.0)
    /** Who uploaded the file (`civic_os_users.id`); that user and admins may delete it (v0.97.0). */
    created_by?: string | null;
    created_at: string;
    updated_at: string;
    /** Static assets only: direct URLs and public-read objects (v0.88.0). */
    is_public?: boolean;
    /**
     * URLs from `public.files` (v0.88.0): direct for a public file, signed and valid at least 15 minutes
     * otherwise, NULL while a thumbnail does not exist or the instance has no S3 signing config.
     * Read them with {@link fileDisplayUrl}; never build a URL from the keys.
     */
    url?: string | null;
    thumb_small_url?: string | null;
    thumb_medium_url?: string | null;
    thumb_large_url?: string | null;
    /** A signed URL that downloads under file_name. Not embedded: fetch the row when the user downloads. */
    download_url?: string | null;
    /**
     * Soft delete (v0.97.0): set when the file was deleted. The row stays; its URLs are NULL and the worker
     * deletes the objects (at once for reason `deleted`, after a grace period otherwise).
     */
    deleted_at?: string | null;
    /** Key of the reason, a `file_deleted_reason` category: `deleted`, `unreferenced`, `retention`, or an instance's. */
    deleted_reason_key?: string | null;
    /** The reason's name, translated. */
    deleted_reason?: string | null;
    /** The reason's description, translated. */
    deleted_reason_description?: string | null;
    /** When the worker deleted the file's objects; NULL while they are kept. */
    objects_purged_at?: string | null;
}

/**
 * True when the file was deleted (v0.97.0): it has no URLs, and the display shows a "Deleted" chip.
 *
 * @consumer app
 */
export function isFileDeleted(file: Pick<FileReference, 'deleted_at'> | null | undefined): boolean {
    return !!file?.deleted_at;
}

/** A display size: a thumbnail, or the original. */
type FileDisplaySize = 'small' | 'medium' | 'large' | 'original';

const FILE_URL_ORDER: Record<FileDisplaySize, readonly ('thumb_small_url' | 'thumb_medium_url' | 'thumb_large_url' | 'url')[]> = {
    small: ['thumb_small_url', 'thumb_medium_url', 'thumb_large_url', 'url'],
    medium: ['thumb_medium_url', 'thumb_large_url', 'url'],
    large: ['thumb_large_url', 'url'],
    original: ['url'],
};

/**
 * The URL to show a file at a size: that thumbnail, else the next larger one, else the original.
 * Null when the file has none (no signing config, not yet a record, or deleted).
 *
 * @consumer app
 */
export function fileDisplayUrl(
    file: Pick<FileReference, 'url' | 'thumb_small_url' | 'thumb_medium_url' | 'thumb_large_url' | 'deleted_at'> | null | undefined,
    size: FileDisplaySize,
): string | null {
    if (!file || isFileDeleted(file)) return null;
    for (const field of FILE_URL_ORDER[size]) {
        const value = file[field];
        if (value) return value;
    }
    return null;
}

/** @consumer app */
export interface SchemaEntityProperty {
    table_catalog: string,
    table_schema: string,
    table_name: string,
    column_name: string,
    display_name: string,
    description?: string,
    sort_order: number,
    column_width?: number,
    sortable?: boolean,
    filterable?: boolean,
    column_default: string,
    is_nullable: boolean,
    data_type: string,
    character_maximum_length: number,
    udt_schema: string,
    udt_name: string,
    is_self_referencing: boolean,
    is_identity: boolean,
    is_generated: boolean,
    is_updatable: boolean,
    join_schema: string,
    join_table: string,
    join_column: string,
    geography_type: string,
    show_on_list?: boolean,
    show_on_create?: boolean,
    show_on_edit?: boolean,
    show_on_detail?: boolean,

    type: EntityPropertyType, // Calculated in Schema Service

    // M:M metadata (populated when type === ManyToMany)
    many_to_many_meta?: ManyToManyMeta;

    // Validation rules from metadata
    validation_rules?: ValidationRule[];

    // Status type configuration (v0.15.0)
    // When present, indicates this is a Status type column
    status_entity_type?: string;

    // Category system configuration (v0.34.0)
    // When present, indicates this is a Category column (rich enum, not workflow)
    category_entity_type?: string;

    // Recurring time slot configuration (v0.19.0)
    // When true and udt_name is 'time_slot', enables recurring series UI
    is_recurring?: boolean;

    // Options source RPC configuration (v0.44.0)
    // When set, FK dropdowns and M:M editors call this RPC instead of the default table query
    options_source_rpc?: string;
    // Form field names whose values are passed as p_depends_on keys; changes trigger re-fetch
    depends_on_columns?: string[];

    // FK search modal flag (v0.45.0)
    // When true, FK fields render as a searchable modal instead of a <select> dropdown
    fk_search_modal?: boolean;

    // Computed column filter for FK search modal (v0.53.0)
    // When set, the FK search modal adds ?{column}=is.true as a server-side filter
    // instead of fetching all IDs via options_source_rpc
    options_filter_column?: string;

    // Inline M:M positioning flag (v0.46.0)
    // When true, M:M relationships render inline in the property grid instead of bottom card
    show_inline?: boolean;
}

/** @consumer app */
export enum EntityPropertyType {
    Unknown,
    TextShort,
    TextLong,
    Boolean,
    Date,
    DateTime,
    DateTimeLocal,
    Money,
    IntegerNumber,
    DecimalNumber,
    ForeignKeyName,
    User,
    GeoPoint,
    Color,
    Email,
    Telephone,
    TimeSlot,
    ManyToMany,
    File,
    FileImage,
    FilePDF,
    Payment,
    Status,
    Category,           // v0.34.0 - Rich enum for categorization (not workflow)
    RecurringTimeSlot,  // v0.19.0 - TimeSlot with recurring series support
    PhotoGallery,       // v0.47.0 - Multi-image gallery with drag-drop reorder
    GeoPolygon,         // v0.49.0 - Interactive polygon map (geography(Polygon, 4326))
    Markdown,           // v0.70.0 - Rich text with markdown formatting
    Dimension,          // v0.86.0 - BIGINT FK to a registered dimension table: tree select
}

/**
 * Status value from metadata.statuses table.
 * Returned when a Status property type is embedded in entity data via PostgREST.
 *
 * @consumer typed EntityData
 */
export interface StatusValue {
    id: number;
    display_name: string;
    color: string | null;  // hex_color, nullable
}

/**
 * Category value from metadata.categories table.
 * Returned when a Category property type is embedded in entity data via PostgREST.
 * Same shape as StatusValue (both are colored badge enums).
 * Added in v0.34.0.
 *
 * @consumer typed EntityData
 */
export interface CategoryValue {
    id: number;
    display_name: string;
    color: string | null;  // hex_color, nullable
}

/**
 * Image within a photo gallery, from metadata.photo_gallery_files junction table.
 * Includes embedded file metadata from metadata.files via PostgREST.
 * Added in v0.47.0.
 *
 * @consumer app
 */
export interface GalleryImage {
    file_id: string;
    sort_order: number;
    caption?: string | null;
    alt_text?: string | null;
    created_at: string;
    file?: FileReference;  // Embedded via PostgREST
}

/**
 * Per-column configuration for photo gallery constraints.
 * From metadata.photo_gallery_config table.
 * Added in v0.47.0.
 *
 * @consumer app
 */
export interface PhotoGalleryConfig {
    table_name: string;
    column_name: string;
    max_images: number;
    allowed_types: string;
    max_file_size?: number | null;
}

/**
 * Gallery container returned when a PhotoGallery property type is embedded in entity data.
 * From metadata.photo_galleries via PostgREST embedding.
 * Added in v0.47.0.
 *
 * @consumer typed EntityData
 */
export interface PhotoGalleryValue {
    id: string;
    created_at: string;
    photo_gallery_files?: GalleryImage[];
}

/**
 * Polygon data for multi-polygon map rendering (list pages, dashboards).
 * WKT format: POLYGON((lng1 lat1, lng2 lat2, ..., lng1 lat1))
 * Added in v0.49.0.
 *
 * @consumer app
 */
export interface MapPolygon {
    id: number;
    name: string;
    wkt: string;
    color?: string;
}

/**
 * Entity note from metadata.entity_notes table.
 * Notes are polymorphic - one table serves all entities.
 * Added in v0.16.0.
 *
 * @consumer app
 */
export interface EntityNote {
    id: number;
    entity_type: string;
    entity_id: string;
    author_id: string;
    author?: { id: string; display_name: string; full_name?: string | null };  // Embedded via PostgREST select
    content: string;
    note_type: 'note' | 'system';
    is_internal: boolean;
    created_at: string;
    updated_at: string;
    deleted_at?: string | null;
}

/**
 * Payment transaction value from payments.transactions view.
 * Returned when a Payment property type is embedded in entity data.
 *
 * @property status - Original payment status (for auditing)
 * @property effective_status - Display status accounting for refunds (use this for UI)
 *
 * @consumer app
 */
export interface PaymentValue {
    id: string;  // UUID
    status: 'pending_intent' | 'pending' | 'succeeded' | 'failed' | 'canceled';
    effective_status: 'pending_intent' | 'pending' | 'succeeded' | 'failed' | 'canceled' | 'refunded' | 'partially_refunded' | 'refund_pending';
    amount: number;           // Base amount (original pricing)
    processing_fee: number;   // Processing fee amount
    total_amount: number;     // Total charged to Stripe (amount + processing_fee)
    max_refundable: number;   // Maximum refundable amount (respects fee_refundable)
    currency: string;
    display_name: string;
    provider_client_secret?: string;
    error_message?: string;
    created_at: string;
    // Processing fee configuration at time of payment (for auditing/receipts)
    fee_percent?: number;     // Fee percentage applied (e.g., 2.9 for 2.9%)
    fee_flat_cents?: number;  // Flat fee in cents (e.g., 30 for $0.30)
    fee_refundable: boolean;  // Whether fee was refundable at payment time
    // Aggregated refund data (supports multiple refunds per transaction)
    total_refunded: number;  // Sum of succeeded refund amounts
    refund_count: number;    // Number of succeeded refunds
    pending_refund_count: number;  // Number of pending refunds
    // Latest refund by creation time (v0.93.0); a later successful refund clears it
    last_refund_failed: boolean;      // The latest refund failed
    last_refund_error: string | null; // Its error; null without payment_refunds:read
}

/**
 * Valid types for entity property values.
 * Entities can have various column types that map to these TypeScript types.
 *
 * @consumer typed EntityData
 */
export type EntityPropertyValue = string | number | boolean | null | undefined | object;

/** @consumer app */
export interface EntityData {
    id?: number,
    created_at?: string,
    updated_at?: string,
    display_name: string,
    [key: string]: EntityPropertyValue; // Allow dynamic properties for entity-specific columns
}

/**
 * Metadata for an inverse relationship (back-reference).
 * Describes a relationship where another entity references this entity via foreign key.
 *
 * @consumer app
 */
export interface InverseRelationshipMeta {
    sourceTable: string;
    sourceTableDisplayName: string;
    sourceColumn: string;
    sourceColumnDisplayName: string;
    showOnDetail: boolean;
    sortOrder: number;
    previewLimit: number;
    /**
     * How preview records can be fetched and rendered, based on which columns
     * the source table actually has (from schema_properties):
     * - 'display_name': select id,display_name (linked names)
     * - 'id': select id only (linked "#id" entries; no display_name column)
     * - 'count': no per-record select (composite-PK tables with no id column);
     *   only the total count is fetched
     */
    previewMode: 'display_name' | 'id' | 'count';
}

/**
 * Complete inverse relationship data including metadata and fetched records.
 * Used to display related records on the Detail page.
 *
 * @consumer app
 */
export interface InverseRelationshipData {
    meta: InverseRelationshipMeta;
    totalCount: number;
    previewRecords: EntityData[];
    targetId: string | number;
}

/**
 * Represents one FK hop in a parent traversal chain.
 * Used when the junction's direct FK target (e.g., a guided form step table)
 * lacks display_name, so we traverse through it to a displayable parent.
 *
 * Added in v0.51.0.
 *
 * @consumer app
 */
export interface ParentHop {
    table: string;       // Table to traverse to (e.g., 'tool_reservations')
    fkColumn: string;    // FK column in the previous table pointing here (e.g., 'tool_reservation_id')
}

/**
 * Metadata for a many-to-many relationship.
 * Describes one side of a bidirectional M:M relationship via junction table.
 *
 * @consumer app
 */
export interface ManyToManyMeta {
    // Junction table info
    junctionTable: string;

    // The two entities in the relationship
    sourceTable: string;       // The entity we're viewing/editing
    targetTable: string;       // The related entity (other side)

    // Foreign key columns in junction table
    sourceColumn: string;      // FK to source (e.g., 'issue_id')
    targetColumn: string;      // FK to target (e.g., 'tag_id')

    // Display info for the related entity
    relatedTable: string;           // Same as targetTable (convenience)
    relatedTableDisplayName: string; // Human-readable (e.g., 'Tags')

    // Configuration
    showOnSource: boolean;     // Show this M:M on source entity forms
    showOnTarget: boolean;     // Show this M:M on target entity forms
    displayOrder: number;      // Sort order in property list

    // Optional fields on related table
    relatedTableHasColor: boolean;  // Whether related table has 'color' column

    // Rich junction support (v0.51.0)
    // Non-FK, non-PK columns from the junction table (e.g., quantity, notes)
    // Empty array for pure junctions — no behavior change.
    extraColumns: SchemaEntityProperty[];

    // Parent hops: chain from junction's direct FK target to the displayable entity.
    // When present, targetTable is the junction's direct FK target (may lack display_name),
    // and relatedTable is the FINAL table in the chain (has display_name).
    // Undefined/empty = standard M:M (targetTable === relatedTable).
    parentHops?: ParentHop[];
}

/**
 * Complete FK lookup structure for import validation.
 * Supports: ID validation, name-to-ID lookup, and reverse lookup for error messages.
 *
 * @consumer app
 */
export interface ForeignKeyLookup {
    // Name-to-IDs mapping (handles duplicates)
    // Key: lowercase display_name, Value: array of matching IDs
    displayNameToIds: Map<string, (number | string)[]>;

    // Fast ID existence check
    // Contains all valid IDs for this FK field
    validIds: Set<number | string>;

    // Reverse lookup for error messages
    // Key: ID, Value: display_name (original casing)
    idsToDisplayName: Map<number | string, string>;
}

/**
 * Represents a single validation error during import.
 *
 * @consumer app
 */
export interface ImportError {
    row: number;        // Excel row number (1-indexed, includes header)
    column: string;     // Column display name
    value: any;         // The invalid value
    error: string;      // Error message
    errorType: string;  // Error category for grouping
}

/**
 * Summary of all validation errors with grouping and limits.
 *
 * @consumer app
 */
export interface ValidationErrorSummary {
    totalErrors: number;
    errorsByType: Map<string, number>;    // "Status not found" → 450
    errorsByColumn: Map<string, number>;  // "Status" → 450
    firstNErrors: ImportError[];          // First 100 for UI display
    allErrors: ImportError[];             // All errors for download
}

/**
 * Progress message during validation in Web Worker.
 *
 * @consumer app
 */
export interface ValidationProgress {
    type: 'progress';
    progress: {
        currentRow: number;
        totalRows: number;
        percentage: number;
        stage: string;
    };
}

/**
 * Completion message from Web Worker validation.
 *
 * @consumer typed ValidationErrorSummary
 */
export interface ValidationComplete {
    type: 'complete';
    results: {
        validRows: any[];
        errorSummary: ValidationErrorSummary;
    };
}

/**
 * Cancellation message from Web Worker.
 *
 * @consumer app
 */
export interface ValidationCancelled {
    type: 'cancelled';
}

/**
 * Error message from Web Worker.
 *
 * @consumer typed ValidationErrorSummary
 */
export interface ValidationError {
    type: 'error';
    error: string;
}

// ============================================================================
// STATIC TEXT SYSTEM (v0.17.0)
// ============================================================================

/**
 * Static text block from metadata.static_text table.
 * Displayed on Detail/Edit/Create pages alongside regular properties.
 * Uses full markdown rendering via ngx-markdown.
 *
 * Added in v0.17.0.
 *
 * @consumer app
 */
export interface StaticText {
    /** Discriminator for type guards in RenderableItem union */
    itemType: 'static_text';

    /** Primary key */
    id: number;

    /** Target entity table name */
    table_name: string;

    /** Markdown content (full markdown support) */
    content: string;

    /** Position relative to properties (lower = earlier) */
    sort_order: number;

    /** Width in grid columns: 1 = half, 2 = full */
    column_width: number;

    /** Show on Detail pages */
    show_on_detail: boolean;

    /** Show on Create pages */
    show_on_create: boolean;

    /** Show on Edit pages */
    show_on_edit: boolean;
}

/**
 * Property with itemType discriminator added for RenderableItem union.
 * Used when merging properties with static text for unified rendering.
 *
 * @consumer typed RenderableItem
 */
export type PropertyItem = SchemaEntityProperty & { itemType: 'property' };

/**
 * Union type for items that can be rendered on Detail/Edit/Create pages.
 * Includes both database properties and static text blocks.
 *
 * Use type guards `isStaticText()` and `isProperty()` to discriminate.
 *
 * @consumer app
 */
export type RenderableItem = PropertyItem | StaticText;

/**
 * Type guard to check if a renderable item is static text.
 *
 * @example
 * ```typescript
 * @for (item of renderables; track trackRenderable(item)) {
 *   @if (isStaticText(item)) {
 *     <app-static-text [staticText]="item"></app-static-text>
 *   } @else {
 *     <app-display-property [property]="item"></app-display-property>
 *   }
 * }
 * ```
 *
 * @consumer app
 */
export function isStaticText(item: RenderableItem): item is StaticText {
    return item.itemType === 'static_text';
}

/**
 * Type guard to check if a renderable item is a property.
 *
 * @consumer app
 */
export function isProperty(item: RenderableItem): item is PropertyItem {
    return item.itemType === 'property';
}

// ============================================================================
// ENTITY ACTIONS SYSTEM (v0.18.0)
// ============================================================================

/**
 * Condition for evaluating visibility or enablement of an action button.
 * Evaluated against the current record data.
 *
 * @example
 * ```typescript
 * // Button enabled only when status_id equals 1 (Pending)
 * { field: 'status_id', operator: 'eq', value: 1 }
 *
 * // Button visible when status is NOT Cancelled
 * { field: 'status_id', operator: 'ne', value: 4 }
 *
 * // Button enabled when status is one of [1, 2]
 * { field: 'status_id', operator: 'in', value: [1, 2] }
 * ```
 */
/**
 * Simple field-level condition
 *
 * @consumer typed ActionCondition
 */
export interface SimpleCondition {
    /** Field name to evaluate from the record data */
    field: string;
    /** Comparison operator */
    operator: 'eq' | 'ne' | 'gt' | 'lt' | 'gte' | 'lte' | 'in' | 'is_null' | 'is_not_null';
    /** Value to compare against (not used for is_null/is_not_null) */
    value?: any;
}

/**
 * Compound condition with logical OR
 *
 * @consumer typed ActionCondition
 */
export interface OrCondition {
    or: ActionCondition[];
}

/**
 * Compound condition with logical AND
 *
 * @consumer typed ActionCondition
 */
export interface AndCondition {
    and: ActionCondition[];
}

/**
 * Condition that can be simple or compound (or/and)
 *
 * @consumer app
 */
export type ActionCondition = SimpleCondition | OrCondition | AndCondition;

/**
 * Entity action configuration from metadata.entity_actions table.
 * Represents a button on the Detail page that executes an RPC.
 *
 * Added in v0.18.0.
 *
 * @consumer app
 */
export interface EntityAction {
    /** Primary key */
    id: number;

    /** Target entity table name */
    table_name: string;

    /** Unique action identifier within the entity */
    action_name: string;

    /** Button label */
    display_name: string;

    /** Optional description (shown in tooltips) */
    description?: string;

    /** PostgreSQL RPC function to call */
    rpc_function: string;

    /** Material icon name */
    icon?: string;

    /** DaisyUI 5 button style (color modifier) */
    button_style: 'primary' | 'secondary' | 'accent' | 'neutral' | 'info' | 'success' | 'warning' | 'error' | 'ghost';

    /** Display order (lower = earlier) */
    sort_order: number;

    /** Whether to show confirmation modal before executing */
    requires_confirmation: boolean;

    /** Message shown in confirmation modal */
    confirmation_message?: string;

    /** Condition for button visibility (null = always visible) */
    visibility_condition?: ActionCondition;

    /** Condition for button enablement (null = always enabled, true = enabled) */
    enabled_condition?: ActionCondition;

    /** Tooltip shown when button is disabled */
    disabled_tooltip?: string;

    /** Default success message (RPC can override) */
    default_success_message?: string;

    /** Path to navigate to after success (RPC can override) */
    default_navigate_to?: string;

    /** Whether to refresh data after action completes */
    refresh_after_action: boolean;

    /** Whether this action appears on Detail pages */
    show_on_detail: boolean;

    /** Whether current user can execute this action (from view) */
    can_execute: boolean;

    /** Parameters for this action (v0.32.0) - rendered as form fields in modal */
    parameters: EntityActionParam[];
}

/**
 * Supported parameter types for entity action params.
 * Mirrors EntityPropertyType where applicable.
 *
 * MAINTENANCE NOTE: When adding a new EntityPropertyType, check if it
 * should also be added here as an ActionParamType.
 *
 * @consumer tooling
 */
export type ActionParamType =
    | 'text' | 'text_short' | 'number' | 'boolean'
    | 'money' | 'date' | 'datetime' | 'datetime_local'
    | 'color' | 'email' | 'telephone'
    | 'status' | 'category' | 'foreign_key' | 'user' | 'file'
    | 'geo_point' | 'time_slot' | 'photo_gallery';

/**
 * Parameter definition for an entity action.
 * Rendered as a form field in the action confirmation modal.
 *
 * Added in v0.32.0.
 *
 * @consumer app
 */
export interface EntityActionParam {
    /** Primary key */
    id: number;

    /** RPC parameter name (e.g., 'p_reason') */
    param_name: string;

    /** Label in modal form */
    display_name: string;

    /** Input control type */
    param_type: ActionParamType;

    /** Whether the field is required */
    required: boolean;

    /** Display order in form (lower = earlier) */
    sort_order: number;

    /** Placeholder text for input */
    placeholder?: string;

    /** Default value (cast by frontend based on param_type) */
    default_value?: string;

    /** For foreign_key type: source table for dropdown options */
    join_table?: string;

    /** For foreign_key type: display column name */
    join_column?: string;

    /** For status type: entity_type discriminator for statuses lookup */
    status_entity_type?: string;

    /** For category param: entity_type discriminator for categories lookup */
    category_entity_type?: string;

    /** For file type: accepted file category ('image', 'pdf', 'any') */
    file_type?: string;

    /** RPC function returning [{id, display_name}] for filtered FK options (v0.54.0) */
    options_source_rpc?: string;

    /** Sibling param names whose values trigger RPC re-fetch (v0.54.0) */
    depends_on_params?: string[];

    /** Entity column name used to look up photo_gallery_config constraints (v0.55.0) */
    target_column?: string;
}

/**
 * Result returned from an entity action RPC.
 * RPCs should return JSONB matching this structure.
 *
 * @example
 * ```sql
 * RETURN jsonb_build_object(
 *   'success', true,
 *   'message', 'Request approved!',
 *   'refresh', true
 * );
 * ```
 *
 * @consumer app
 */
export interface EntityActionResult {
    /** Whether the action succeeded */
    success: boolean;

    /** Message to display (overrides default_success_message) */
    message?: string;

    /** Path to navigate to (overrides default_navigate_to) */
    navigate_to?: string;

    /** Whether to refresh data (overrides refresh_after_action) */
    refresh?: boolean;

    /** Additional data returned by the RPC */
    data?: any;
}

// ============================================================================
// RECURRING TIME SLOT SYSTEM (v0.19.0)
// ============================================================================

/**
 * Series group - logical container for recurring schedule versions.
 * What users see as "one recurring event" in the UI.
 * Added in v0.19.0.
 *
 * @consumer app
 */
export interface SeriesGroup {
    id: number;
    display_name: string;
    description?: string | null;
    color?: string | null;
    created_by?: string | null;
    created_at: string;
    updated_at: string;

    // Summary stats (from view)
    version_count?: number;
    started_on?: string;
    entity_table?: string;
    current_version?: SeriesVersionSummary;
    active_instance_count?: number;
    exception_count?: number;
    status?: 'active' | 'needs_attention' | 'ended';

    // Expanded detail data (from detail endpoint)
    versions?: SeriesVersionSummary[];
    total_instances?: number;
    upcoming_instances?: Array<{
        id: number;
        entity_id?: number;
        occurrence_date: string;
        is_exception: boolean;
    }>;

    // Embedded instances from view (added in v0.19.0)
    instances?: SeriesInstanceSummary[];
}

/**
 * Summary of a series instance embedded in the group view.
 * Added in v0.19.0.
 *
 * @consumer app
 */
export interface SeriesInstanceSummary {
    id: number;
    series_id: number;
    occurrence_date: string;
    entity_table: string;
    entity_id: number | null;
    is_exception: boolean;
    exception_type?: string | null;
    exception_reason?: string | null;
}

/**
 * Summary of the current series version (embedded in SeriesGroup).
 *
 * @consumer app
 */
export interface SeriesVersionSummary {
    series_id: number;
    rrule: string;
    rrule_description?: string;
    dtstart: string;
    duration: string;
    /** Series IANA timezone (v0.76.9+; null: the worker expands in UTC) */
    timezone?: string | null;
    status: string;
    expanded_until?: string;
    terminated_at?: string;
    instance_count?: number;
    /** Entity template (JSONB from database) - included in current_version from view */
    entity_template?: Record<string, any>;
}

/**
 * Series - RRULE definition and entity template.
 * Multiple series can belong to one group (after splits).
 * Added in v0.19.0.
 *
 * @consumer app
 */
export interface Series {
    id: number;
    group_id?: number | null;
    version_number: number;
    effective_from: string;
    effective_until?: string | null;
    entity_table: string;
    entity_template: Record<string, any>;
    rrule: string;
    dtstart: string;
    duration: string;
    timezone?: string | null;
    time_slot_property: string;
    status: 'active' | 'paused' | 'needs_attention' | 'ended';
    expanded_until?: string | null;
    created_by?: string | null;
    created_at: string;
    template_updated_at?: string | null;
    template_updated_by?: string | null;
}

/**
 * Series instance - junction record mapping series to entity.
 * Tracks exceptions and cancellations.
 * Added in v0.19.0.
 *
 * @consumer app
 */
export interface SeriesInstance {
    id: number;
    series_id: number;
    occurrence_date: string;
    entity_table: string;
    entity_id?: number | null;
    is_exception: boolean;
    exception_type?: 'modified' | 'rescheduled' | 'cancelled' | 'conflict_skipped' | 'insert_failed' | null;
    original_time_slot?: string | null;
    exception_reason?: string | null;
    exception_at?: string | null;
    exception_by?: string | null;
    created_at: string;
}

/**
 * Series membership info returned by get_series_membership RPC.
 * Used to detect if an entity record is part of a series.
 * Added in v0.19.0.
 *
 * @consumer app
 */
export interface SeriesMembership {
    is_member: boolean;
    series_id?: number;
    group_id?: number;
    group_name?: string;
    group_color?: string;
    occurrence_date?: string;
    is_exception?: boolean;
    exception_type?: string;
    original_template?: Record<string, any>;
}

/**
 * One overlap a new recurring series would have, as the entity's conflict check returns it: the function named in
 * `metadata.entities.recurring_conflict_rpc` (`SchemaEntityTable.recurring_conflict_rpc`), called by the
 * create-series wizard with the template and the occurrence ranges. `occurrence_index` is 1-based into the ranges
 * sent. `entity_type` and `entity_id` name the overlapping record when it can be linked, else both are null.
 * Added in v0.92.0, replacing `ConflictInfo` from the dropped `preview_recurring_conflicts()`.
 *
 * @consumer app
 */
export interface SeriesConflict {
    occurrence_index: number;
    display_name: string;
    entity_type: string | null;
    entity_id: string | null;
}

/**
 * Result returned by create_recurring_series RPC.
 *
 * @consumer app
 */
export interface CreateSeriesResult {
    success: boolean;
    group_id?: number;
    series_id?: number;
    message: string;
}

/**
 * Edit scope options for series members.
 * Determines how edits/deletes affect the series.
 *
 * @consumer app
 */
export type SeriesEditScope = 'this_only' | 'this_and_future' | 'all';

/**
 * RRULE frequency options for UI.
 *
 * @consumer app
 */
export type RRuleFrequency = 'DAILY' | 'WEEKLY' | 'MONTHLY' | 'YEARLY';

/**
 * Day of week constants for RRULE BYDAY parameter.
 *
 * @consumer app
 */
export type RRuleDayOfWeek = 'MO' | 'TU' | 'WE' | 'TH' | 'FR' | 'SA' | 'SU';

/**
 * RRULE configuration for UI builder component.
 *
 * @consumer app
 */
export interface RRuleConfig {
    frequency: RRuleFrequency;
    interval: number;
    byDay?: RRuleDayOfWeek[];
    byMonthDay?: number[];
    byMonth?: number[];
    bySetPos?: number[];  // Position in set: 1-5 (1st-5th), -1 (last). Used with BYDAY for "2nd Tuesday" patterns.
    count?: number;
    until?: string;
}
