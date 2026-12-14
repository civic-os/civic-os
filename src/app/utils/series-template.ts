/**
 * Copyright (C) 2023-2026 Civic OS, L3C
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published
 * by the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import { ValidatorFn } from '@angular/forms';
import { transformValueForControl, transformValuesForApi } from '@civic-os/core';
import { EntityPropertyType, SchemaEntityProperty } from '../interfaces/entity';
import { SchemaService } from '../services/schema.service';

/**
 * A series template (`metadata.time_slot_series.entity_template`) is the column values the
 * worker inserts into each occurrence's record (#216, #217). These helpers keep the create-series
 * wizard and the series page's template editor in step: which properties a template holds, how
 * its values are shown and sent, and which fields are required.
 */

/**
 * Types a template cannot hold: a junction has no column on the record, and galleries and
 * files belong to one record each, so copying the id onto every occurrence would share them.
 */
const NOT_TEMPLATABLE = new Set<EntityPropertyType>([
  EntityPropertyType.ManyToMany,
  EntityPropertyType.PhotoGallery,
  EntityPropertyType.File,
  EntityPropertyType.FileImage,
  EntityPropertyType.FilePDF,
]);

/** Select-backed types whose blank option sets the control to the string "null" (`[value]="null"`). */
const SELECT_TYPES = new Set<EntityPropertyType>([
  EntityPropertyType.ForeignKeyName,
  EntityPropertyType.Status,
  EntityPropertyType.Category,
]);

/**
 * A column with a default may be left out of a template, so the worker's insert takes the
 * default: shown and validated as optional. A metadata `required` rule still applies.
 */
function withDefaultOptional(prop: SchemaEntityProperty): SchemaEntityProperty {
  return prop.is_nullable || !prop.column_default ? prop : { ...prop, is_nullable: true };
}

/**
 * The properties a template for `entityTable` can hold: those on the create or edit form,
 * without the series' time slot (the worker fills it) and the types in NOT_TEMPLATABLE. Status
 * stays: an occurrence's status is filled from the template.
 *
 * With `defaultsOptional` (the wizard, the default), a column with a default comes back as
 * nullable, so the field shows no required mark, keeps its blank option, and a blank is left out.
 * Without it (the series page's template editor), each property is returned as given: the editor
 * merges a checked field into the stored template and writes it to existing records, so a blank on
 * a NOT NULL column would be saved as NULL. There, a field is left out by unchecking it.
 */
export function templateProperties(
  props: readonly SchemaEntityProperty[],
  entityTable: string,
  timeSlotProp: string | null | undefined,
  options: { defaultsOptional?: boolean } = {},
): SchemaEntityProperty[] {
  const templatable = props.filter(
    (p) =>
      p.table_name === entityTable &&
      p.column_name !== timeSlotProp &&
      (p.show_on_create !== false || p.show_on_edit !== false) &&
      !NOT_TEMPLATABLE.has(p.type),
  );
  return options.defaultsOptional === false ? templatable : templatable.map(withDefaultOptional);
}

/**
 * A wizard field's starting value: a Boolean starts at its column default (`DEFAULT true` is
 * checked), since a checkbox is never blank and so never left out; any other field starts blank.
 */
export function templateInitialValue(prop: SchemaEntityProperty): unknown {
  if (prop.type === EntityPropertyType.Boolean) {
    return prop.column_default?.trim().toLowerCase() === 'true';
  }
  return SchemaService.getDefaultValueForProperty(prop);
}

/**
 * Template control values in the shape the API stores: a DateTimeLocal becomes a UTC instant
 * read in `timeZone`, a DateTime gains seconds (core's `transformValuesForApi`, edit mode).
 * A select's blank option ("null") becomes null. A blank field (null, undefined or '') is left out
 * with `dropBlank`, so the column default applies, and is otherwise sent as null, which a column of
 * any type accepts where '' would fail its cast; false and 0 are kept.
 *
 * Throws core's `ValueTransformError` for a date-time that is not one.
 */
export function templateValuesForApi(
  values: Record<string, unknown>,
  props: readonly SchemaEntityProperty[],
  timeZone: string,
  options: { dropBlank: boolean },
): Record<string, unknown> {
  const normalized: Record<string, unknown> = { ...values };
  for (const prop of props) {
    if (SELECT_TYPES.has(prop.type) && normalized[prop.column_name] === 'null') {
      normalized[prop.column_name] = null;
    }
  }
  const transformed: Record<string, unknown> = transformValuesForApi(normalized, props, { mode: 'edit', timeZone });
  for (const [key, value] of Object.entries(transformed)) {
    if (value !== null && value !== undefined && value !== '') continue;
    if (options.dropBlank) delete transformed[key];
    else transformed[key] = null;
  }
  return transformed;
}

/** A stored template value in its control's shape: a UTC instant shown as wall clock in `timeZone`. */
export function templateControlValue(prop: SchemaEntityProperty, raw: unknown, timeZone: string): unknown {
  return transformValueForControl(prop, raw, { timeZone });
}

/**
 * A template field's validators, for a property from `templateProperties`: required when that
 * property is NOT NULL (so, in the wizard, only without a default), plus metadata rules.
 */
export function templateValidators(prop: SchemaEntityProperty): ValidatorFn[] {
  return SchemaService.getFormValidatorsForProperty(prop);
}
