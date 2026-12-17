/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 * SPDX-License-Identifier: Apache-2.0
 */

import { EntityPropertyType } from '../model/index.js';
import type { SchemaDimension, SchemaEntityProperty } from '../model/index.js';
import { isSystemType } from './system-types.js';

/** The slice of a registry row that identifies a dimension's table and key. */
type DimensionTarget = Pick<SchemaDimension, 'table_schema' | 'table_name' | 'key_column' | 'missing_columns'>;

/**
 * The registered dimension a property's foreign key points at (v0.86.0): the FK targets, in `public`, the
 * table and key column of a row of `schema_dimensions`. A dimension outside `public` has no API path, so an
 * FK to it is not a Dimension. A registry row whose `missing_columns` is not empty (a renamed or dropped column,
 * v0.86.1) is skipped, so the FK stays an ordinary one. Undefined when the property is not an FK to a registered
 * table.
 *
 * @consumer app
 */
export function dimensionFor<D extends DimensionTarget>(
  val: Pick<SchemaEntityProperty, 'join_schema' | 'join_table' | 'join_column'>,
  dimensions: readonly D[] | undefined,
): D | undefined {
  if (!dimensions || !val.join_table || !val.join_column) return undefined;
  if (val.join_schema && val.join_schema !== 'public') return undefined;
  return dimensions.find(
    d =>
      d.table_schema === 'public' &&
      d.table_name === val.join_table &&
      d.key_column === val.join_column &&
      // a registry naming a column the table no longer has (v0.86.1) is not trusted: the FK stays an ordinary one
      !d.missing_columns?.length,
  );
}

/**
 * Whether a dimension's default fill skips this property's column (v0.94.0): `schema_dimensions.fill_exempt_columns`
 * names it as `schema.table.column`. An empty value in an exempt column means unassigned, so a form leaves it
 * empty and visible instead of preselecting the default or hiding a single-row dimension. False when the registry
 * row predates v0.94.0.
 *
 * @consumer app
 */
export function isFillExempt(
  dimension: Pick<SchemaDimension, 'fill_exempt_columns'>,
  prop: Pick<SchemaEntityProperty, 'table_schema' | 'table_name' | 'column_name'>,
): boolean {
  return !!dimension.fill_exempt_columns?.includes(`${prop.table_schema}.${prop.table_name}.${prop.column_name}`);
}

/**
 * Determine the {@link EntityPropertyType} of a raw `schema_properties` row from its
 * PostgreSQL type and metadata. Pure: the caller assigns the result to `prop.type`.
 *
 * `dimensions` are the rows of `schema_dimensions`: a BIGINT FK to a registered table is a `Dimension`
 * (v0.86.0). Without them, such a column is a `ForeignKeyName`, which behaves the same except for the
 * edit control.
 *
 * @consumer app
 */
export function getPropertyType(val: SchemaEntityProperty, dimensions?: readonly DimensionTarget[]): EntityPropertyType {
  // T-01: a foreign key needs both join_table and join_column (join_column alone cannot be embedded or offered as options)
  const hasFK = !!val.join_table && !!val.join_column;

  // Status type detection: Integer FK with status_entity_type configured in metadata.properties
  // This takes precedence over generic ForeignKeyName to show status badges instead of plain text
  if (val.status_entity_type && ['int4', 'int8'].includes(val.udt_name) && hasFK) {
    return EntityPropertyType.Status;
  }

  // Category detection: Integer FK with category_entity_type configured in metadata.properties (v0.34.0)
  // Like Status but for non-guidedForm categorization (rich enums). Must come before ForeignKeyName.
  if (val.category_entity_type && ['int4', 'int8'].includes(val.udt_name) && hasFK) {
    return EntityPropertyType.Category;
  }

  // Dimension detection (v0.86.0): a BIGINT FK to a table registered in the dimensions registry, like the
  // system types below are an FK to a known table. Must come before ForeignKeyName; Status and Category
  // above win when a column is configured as either.
  if (hasFK && val.udt_name === 'int8' && dimensionFor(val, dimensions)) {
    return EntityPropertyType.Dimension;
  }

  // System type detection: foreign keys to metadata tables (File, User, Payment types)
  // T-03: whatever the column type; the view-FK inference fix (v0.76.10) removed the false FKs this once risked.
  // Uses centralized isSystemType() for consistency with Schema Editor/Inspector filtering
  if (hasFK && isSystemType(val.join_table)) {
    // Discriminate between file, user, and payment system types
    if (val.join_table === 'files') {
      // File type detection: Check fileType validation to determine specific subtype
      const fileTypeValidation = val.validation_rules?.find(v => v.type === 'fileType');
      if (fileTypeValidation?.value) {
        if (fileTypeValidation.value.startsWith('image/')) {
          return EntityPropertyType.FileImage;
        } else if (fileTypeValidation.value === 'application/pdf') {
          return EntityPropertyType.FilePDF;
        }
      }
      return EntityPropertyType.File;
    } else if (val.join_table === 'civic_os_users') {
      return EntityPropertyType.User;
    } else if (val.join_table === 'payment_transactions' ||
               (val.join_table === 'transactions' && val.join_schema === 'payments')) {
      // Payment type: FK to payment_transactions view OR payments.transactions table
      return EntityPropertyType.Payment;
    } else if (val.join_table === 'photo_galleries') {
      // PhotoGallery type: FK to photo_galleries (v0.47.0)
      return EntityPropertyType.PhotoGallery;
    }
  }

  // T-08: int2 joins int4/int8 as an integer or an FK. T-09: a uuid FK is a ForeignKeyName; a plain uuid is
  // display-only TextShort (the edit control renders it read-only).
  return (['int2', 'int4', 'int8', 'uuid'].includes(val.udt_name) && hasFK) ? EntityPropertyType.ForeignKeyName :
    // T-07: only Point and Polygon are geography types (MultiPolygon stays Unknown); data_type is not checked
    (['geography'].includes(val.udt_name) && val.geography_type == 'Polygon') ? EntityPropertyType.GeoPolygon :
    (['geography'].includes(val.udt_name) && val.geography_type == 'Point') ? EntityPropertyType.GeoPoint :
    ['timestamp'].includes(val.udt_name) ? EntityPropertyType.DateTime :
    ['timestamptz'].includes(val.udt_name) ? EntityPropertyType.DateTimeLocal :
    ['date'].includes(val.udt_name) ? EntityPropertyType.Date :
    ['bool'].includes(val.udt_name) ? EntityPropertyType.Boolean :
    ['int2', 'int4', 'int8'].includes(val.udt_name) ? EntityPropertyType.IntegerNumber :
    ['money'].includes(val.udt_name) ? EntityPropertyType.Money :
    ['numeric', 'float4', 'float8'].includes(val.udt_name) ? EntityPropertyType.DecimalNumber :
    ['hex_color'].includes(val.udt_name) ? EntityPropertyType.Color :
    ['email_address'].includes(val.udt_name) ? EntityPropertyType.Email :
    ['phone_number'].includes(val.udt_name) ? EntityPropertyType.Telephone :
    (['time_slot'].includes(val.udt_name) && val.is_recurring) ? EntityPropertyType.RecurringTimeSlot :
    ['time_slot'].includes(val.udt_name) ? EntityPropertyType.TimeSlot :
    ['markdown'].includes(val.udt_name) ? EntityPropertyType.Markdown :
    ['varchar', 'bpchar', 'uuid'].includes(val.udt_name) ? EntityPropertyType.TextShort :
    ['text'].includes(val.udt_name) ? EntityPropertyType.TextLong :
    EntityPropertyType.Unknown;
}
