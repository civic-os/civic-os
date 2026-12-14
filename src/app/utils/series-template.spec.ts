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

import { FormControl } from '@angular/forms';
import { ValueTransformError } from '@civic-os/core';
import { EntityPropertyType, SchemaEntityProperty } from '../interfaces/entity';
import { createMockProperty } from '../testing';
import { templateControlValue, templateInitialValue, templateProperties, templateValidators, templateValuesForApi } from './series-template';

const NY = 'America/New_York';
const prop = (over: Partial<SchemaEntityProperty>) =>
  createMockProperty({ table_name: 'reservation_requests', show_on_create: true, show_on_edit: true, ...over });

/** A reservation-like entity: required columns with and without defaults, and every excluded type. */
const props: SchemaEntityProperty[] = [
  prop({ column_name: 'id', type: EntityPropertyType.IntegerNumber, show_on_create: false, show_on_edit: false }),
  prop({ column_name: 'time_slot', type: EntityPropertyType.TimeSlot, is_nullable: false }),
  prop({ column_name: 'resource_id', type: EntityPropertyType.ForeignKeyName, is_nullable: false }),
  prop({ column_name: 'purpose', type: EntityPropertyType.TextShort, is_nullable: false }),
  prop({ column_name: 'requested_by', type: EntityPropertyType.User, is_nullable: false, column_default: 'current_user_id()' }),
  prop({ column_name: 'status_id', type: EntityPropertyType.Status, is_nullable: false, column_default: "get_initial_status('reservation_request')", show_on_create: false }),
  prop({ column_name: 'reviewed_at', type: EntityPropertyType.DateTimeLocal }),
  prop({ column_name: 'starts_local', type: EntityPropertyType.DateTime }),
  prop({ column_name: 'tags', type: EntityPropertyType.ManyToMany }),
  prop({ column_name: 'photos', type: EntityPropertyType.PhotoGallery }),
  prop({ column_name: 'attachment', type: EntityPropertyType.File }),
  prop({ column_name: 'image', type: EntityPropertyType.FileImage }),
  prop({ column_name: 'contract', type: EntityPropertyType.FilePDF }),
  prop({ column_name: 'other_table_col', type: EntityPropertyType.TextShort, table_name: 'other' }),
];

describe('series template helpers', () => {
  describe('templateProperties', () => {
    const names = () => templateProperties(props, 'reservation_requests', 'time_slot').map((p) => p.column_name);

    it('keeps the fields a template can hold, Status included', () => {
      expect(names()).toEqual(['resource_id', 'purpose', 'requested_by', 'status_id', 'reviewed_at', 'starts_local']);
    });

    it('leaves out the time slot, many-to-many, galleries, files and fields hidden on both forms', () => {
      for (const left of ['time_slot', 'tags', 'photos', 'attachment', 'image', 'contract', 'id', 'other_table_col']) {
        expect(names()).not.toContain(left);
      }
    });

    it('returns a column with a default as nullable, and one without as given', () => {
      const byName = new Map(templateProperties(props, 'reservation_requests', 'time_slot').map((p) => [p.column_name, p]));
      expect(byName.get('requested_by')?.is_nullable).toBe(true);
      expect(byName.get('status_id')?.is_nullable).toBe(true);
      expect(byName.get('resource_id')?.is_nullable).toBe(false);
      expect(byName.get('purpose')?.is_nullable).toBe(false);
      // The schema's own objects are not changed.
      expect(props.find((p) => p.column_name === 'status_id')?.is_nullable).toBe(false);
    });

    it('without defaultsOptional (the template editor), returns a column with a default as given', () => {
      const editor = templateProperties(props, 'reservation_requests', 'time_slot', { defaultsOptional: false });
      expect(editor.map((p) => p.column_name)).toEqual(names());
      expect(editor.find((p) => p.column_name === 'requested_by')?.is_nullable).toBe(false);
    });
  });

  describe('templateInitialValue', () => {
    it('starts a Boolean at its column default, and false without one', () => {
      const bool = (column_default: string | undefined) =>
        templateInitialValue(prop({ column_name: 'is_public', type: EntityPropertyType.Boolean, column_default: column_default as string }));
      expect(bool('true')).toBe(true);
      expect(bool(' TRUE ')).toBe(true);
      expect(bool('false')).toBe(false);
      expect(bool(undefined)).toBe(false);
    });

    it('starts any other field blank', () => {
      expect(templateInitialValue(props.find((p) => p.column_name === 'requested_by')!)).toBeNull();
    });
  });

  describe('templateValuesForApi', () => {
    const tp = templateProperties(props, 'reservation_requests', 'time_slot');

    it('sends a DateTimeLocal as the UTC instant of its wall clock in the zone, and a DateTime with seconds', () => {
      const out = templateValuesForApi({ reviewed_at: '2027-03-16T19:00', starts_local: '2027-03-16T18:00' }, tp, NY, { dropBlank: true });
      expect(out).toEqual({ reviewed_at: '2027-03-16T23:00:00.000Z', starts_local: '2027-03-16T18:00:00' });
    });

    it("with dropBlank, leaves out null, undefined and '' and keeps false and 0", () => {
      const out = templateValuesForApi(
        { resource_id: 0, purpose: '', requested_by: null, status_id: undefined, reviewed_at: null, flag: false },
        tp, NY, { dropBlank: true },
      );
      expect(out).toEqual({ resource_id: 0, flag: false });
    });

    it('without dropBlank, keeps blank keys and sends them as null', () => {
      const out = templateValuesForApi({ purpose: '', reviewed_at: null, attendee_count: undefined, flag: false }, tp, NY, { dropBlank: false });
      expect(out).toEqual({ purpose: null, reviewed_at: null, attendee_count: null, flag: false });
    });

    it('reads a select\'s blank option ("null") as blank, and the word in a text field as text', () => {
      const values = { status_id: 'null', resource_id: 'null', purpose: 'null' };
      expect(templateValuesForApi(values, tp, NY, { dropBlank: true })).toEqual({ purpose: 'null' });
      expect(templateValuesForApi(values, tp, NY, { dropBlank: false })).toEqual({ status_id: null, resource_id: null, purpose: 'null' });
    });

    it('throws ValueTransformError for a date-time that is not one', () => {
      expect(() => templateValuesForApi({ reviewed_at: '2027-02-30T10:00' }, tp, NY, { dropBlank: true })).toThrow(ValueTransformError);
    });
  });

  describe('templateControlValue', () => {
    const reviewedAt = props.find((p) => p.column_name === 'reviewed_at')!;

    it('shows a stored instant as wall clock in the zone, and round-trips to the same instant', () => {
      const shown = templateControlValue(reviewedAt, '2027-03-16T23:00:00.000Z', NY);
      expect(shown).toBe('2027-03-16T19:00');
      expect(templateValuesForApi({ reviewed_at: shown }, [reviewedAt], NY, { dropBlank: false })).toEqual({
        reviewed_at: '2027-03-16T23:00:00.000Z',
      });
    });

    it('passes null through', () => {
      expect(templateControlValue(reviewedAt, null, NY)).toBeNull();
    });
  });

  describe('templateValidators', () => {
    const valid = (p: SchemaEntityProperty, value: unknown) => new FormControl(value, templateValidators(p)).valid;

    it('in the wizard, requires a NOT NULL column without a default, and not one with a default', () => {
      const wizard = templateProperties(props, 'reservation_requests', 'time_slot');
      expect(valid(wizard.find((p) => p.column_name === 'purpose')!, null)).toBe(false);
      expect(valid(wizard.find((p) => p.column_name === 'status_id')!, null)).toBe(true);
    });

    it('in the template editor, requires every NOT NULL column, with a default or not', () => {
      const editor = templateProperties(props, 'reservation_requests', 'time_slot', { defaultsOptional: false });
      expect(valid(editor.find((p) => p.column_name === 'requested_by')!, null)).toBe(false);
      expect(valid(editor.find((p) => p.column_name === 'reviewed_at')!, null)).toBe(true);
    });

    it('still applies a metadata required rule to a column with a default', () => {
      const ruled = prop({
        column_name: 'requested_by', type: EntityPropertyType.User, is_nullable: false, column_default: 'current_user_id()',
        validation_rules: [{ type: 'required', message: 'Pick a requester' }],
      });
      expect(valid(ruled, null)).toBe(false);
      expect(valid(ruled, 'a-user-id')).toBe(true);
    });
  });
});
