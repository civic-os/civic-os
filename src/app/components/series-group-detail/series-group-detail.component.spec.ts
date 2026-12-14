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

import { ComponentFixture, TestBed } from '@angular/core/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { provideRouter } from '@angular/router';
import { Observable, of, Subject } from 'rxjs';
import { provideTranslationTesting } from '../../testing/translation-testing';
import { SeriesGroupDetailComponent } from './series-group-detail.component';
import { SchemaService } from '../../services/schema.service';
import { RecurringService } from '../../services/recurring.service';
import { DataService } from '../../services/data.service';
import { EntityPropertyType, SchemaEntityProperty, SeriesGroup } from '../../interfaces/entity';
import { BROWSER_TIME_ZONE } from '../../sdk/time-zone';

const prop = (column_name: string, type: EntityPropertyType, extra: Partial<SchemaEntityProperty> = {}) =>
  ({
    table_name: 'reservation_requests',
    column_name,
    display_name: column_name,
    type,
    show_on_edit: true,
    show_on_create: true,
    ...extra
  }) as SchemaEntityProperty;

// purpose and attendee_count mirror community-center: both NOT NULL, purpose without a default.
const PROPERTIES = [
  prop('purpose', EntityPropertyType.TextShort, { is_nullable: false, column_default: null as unknown as string }),
  prop('status_id', EntityPropertyType.Status, { status_entity_type: 'reservation_request' }),
  prop('time_slot', EntityPropertyType.TimeSlot),
  prop('attendee_count', EntityPropertyType.IntegerNumber, { is_nullable: false, column_default: '1' })
];

const TEMPLATE: Record<string, unknown> = { purpose: 'Yoga', status_id: 5, attendee_count: 4 };

const group = (entity_template: Record<string, unknown> = TEMPLATE): SeriesGroup =>
  ({
    id: 7,
    display_name: 'Weekly Yoga',
    description: null,
    color: '#3B82F6',
    entity_table: 'reservation_requests',
    current_version: {
      series_id: 53,
      rrule: 'FREQ=WEEKLY;BYDAY=WE;COUNT=10',
      dtstart: '2027-03-10T18:00:00',
      duration: '01:00:00',
      timezone: 'America/Detroit',
      entity_template
    },
    versions: [],
    instances: []
  }) as unknown as SeriesGroup;

const recurringMock = (): Record<string, ReturnType<typeof vi.fn>> => ({
  describeRRule: vi.fn().mockReturnValue('Weekly on Wednesday'),
  updateSeriesGroupInfo: vi.fn().mockReturnValue(of({ success: true })),
  updateSeriesTemplate: vi.fn().mockReturnValue(of({ success: true })),
  updateSeriesSchedule: vi.fn().mockReturnValue(of({ success: true })),
  splitSeries: vi.fn()
});

async function createComponent(
  recurring: Record<string, ReturnType<typeof vi.fn>>,
  properties: () => Observable<SchemaEntityProperty[]> = () => of(PROPERTIES),
  entityTemplate: Record<string, unknown> = TEMPLATE
) {
  await TestBed.configureTestingModule({
    imports: [SeriesGroupDetailComponent],
    providers: [
      provideTranslationTesting(),
      provideZonelessChangeDetection(),
      provideHttpClient(withXhr()),
      provideRouter([]),
      { provide: BROWSER_TIME_ZONE, useValue: 'America/New_York' },
      {
        provide: SchemaService,
        useValue: {
          getEntities: () => of([{ table_name: 'reservation_requests', recurring_property_name: 'time_slot' }]),
          getProperties: properties
        }
      },
      { provide: RecurringService, useValue: recurring },
      {
        provide: DataService,
        useValue: { getData: () => of([{ id: 5, display_name: 'Approved', color: '#22C55E' }]) }
      }
    ]
  }).compileComponents();

  const fixture = TestBed.createComponent(SeriesGroupDetailComponent);
  const component = fixture.componentInstance;
  component.group = group(entityTemplate);
  component.ngOnChanges({
    group: { currentValue: component.group, previousValue: undefined, firstChange: true, isFirstChange: () => true }
  });
  fixture.detectChanges();
  await fixture.whenStable();
  fixture.detectChanges();
  return { fixture, component };
}

describe('SeriesGroupDetailComponent template Status', () => {
  let fixture: ComponentFixture<SeriesGroupDetailComponent>;
  let component: SeriesGroupDetailComponent;
  let recurring: Record<string, ReturnType<typeof vi.fn>>;

  beforeEach(async () => {
    recurring = recurringMock();
    ({ fixture, component } = await createComponent(recurring));
  });

  it('leaves Status out of the editable template properties', () => {
    expect(component.allEditableProperties().map(p => p.column_name)).toEqual(['purpose', 'attendee_count']);
  });

  it('shows the stored Status in the read-only template, with a note on how to change it', () => {
    expect(component.templateProperties().map(p => p.column_name)).toEqual(['purpose', 'status_id', 'attendee_count']);
    const el: HTMLElement = fixture.nativeElement;
    expect(el.textContent).toContain('Approved');
    const notes = el.querySelectorAll('[data-testid="template-status-note"]');
    expect(notes.length).toBe(1);
    expect(notes[0].textContent?.trim()).toBe("Set when the schedule was created. Change an occurrence's status through its actions.");
  });

  it('offers no Status field in the template editor', async () => {
    component.openEditModal('template');
    fixture.detectChanges();
    await fixture.whenStable();
    expect(Object.keys(component.templateFormGroup().controls)).toEqual(['purpose', 'attendee_count']);
    const editors = Array.from(fixture.nativeElement.querySelectorAll('app-edit-property')) as HTMLElement[];
    expect(editors.length).toBe(2);
  });

  it('names each include checkbox in the template editor after its property', async () => {
    component.openEditModal('template');
    fixture.detectChanges();
    await fixture.whenStable();
    const boxes = Array.from(fixture.nativeElement.querySelectorAll('dialog input[type="checkbox"]')) as HTMLInputElement[];
    expect(boxes.map(b => b.getAttribute('aria-label'))).toEqual([
      'Include in template: purpose',
      'Include in template: attendee_count'
    ]);
  });

  it('saves a template without Status, so the server keeps the stored value', () => {
    component.openEditModal('template');
    component.templateFormGroup().get('attendee_count')!.setValue(6);
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).toHaveBeenCalledWith(53, { purpose: 'Yoga', attendee_count: 6 }, true, []);
  });
});

describe('SeriesGroupDetailComponent template inclusion (#206)', () => {
  let fixture: ComponentFixture<SeriesGroupDetailComponent>;
  let component: SeriesGroupDetailComponent;

  const row = (column: string): HTMLElement =>
    fixture.nativeElement.querySelector(`[data-template-row="${column}"]`) as HTMLElement;
  const box = (column: string): HTMLInputElement => row(column).querySelector('input[type="checkbox"]') as HTMLInputElement;
  const toggle = async (column: string) => {
    box(column).click();
    fixture.detectChanges();
    await fixture.whenStable();
  };

  beforeEach(async () => {
    ({ fixture, component } = await createComponent(recurringMock()));
    component.openEditModal('template');
    fixture.detectChanges();
    await fixture.whenStable();
  });

  it('says what unchecked and blank fields get', () => {
    const help = fixture.nativeElement.querySelector('[data-testid="template-help"]') as HTMLElement;
    expect(help.textContent?.trim()).toBe(
      'Unchecked fields are left out of new occurrences: they get their default value, or stay empty. A checked field left blank is saved empty.'
    );
  });

  it('counts a property as required without a default only when it is NOT NULL and has no default', () => {
    const p = (extra: Partial<SchemaEntityProperty>) => prop('x', EntityPropertyType.TextShort, extra);
    expect(component.isRequiredWithoutDefault(p({ is_nullable: false, column_default: null as unknown as string }))).toBe(true);
    expect(component.isRequiredWithoutDefault(p({ is_nullable: false, column_default: '' }))).toBe(true);
    expect(component.isRequiredWithoutDefault(p({ is_nullable: false, column_default: "'none'::text" }))).toBe(false);
    expect(component.isRequiredWithoutDefault(p({ is_nullable: true, column_default: null as unknown as string }))).toBe(false);
    expect(component.isRequiredWithoutDefault(p({}))).toBe(false);
  });

  it('warns when a required field without a default is unchecked, and clears the warning when it is checked again', async () => {
    expect(row('purpose').querySelector('.alert')).toBeNull();
    expect(row('purpose').querySelector('[aria-live="polite"]')).not.toBeNull();

    await toggle('purpose');
    const warning = row('purpose').querySelector('[aria-live="polite"] .alert') as HTMLElement;
    const text = Array.from(warning.querySelectorAll('span:not([aria-hidden])')).map(e => e.textContent?.trim()).join('');
    expect(text).toBe('purpose is required and has no default value. Unchecked, every new occurrence will fail to save.');
    expect(box('purpose').getAttribute('aria-describedby')).toBe(warning.id);

    await toggle('purpose');
    expect(row('purpose').querySelector('.alert')).toBeNull();
    expect(box('purpose').hasAttribute('aria-describedby')).toBe(false);
  });

  it('does not warn for a required field that has a default', async () => {
    expect(row('attendee_count').querySelector('[aria-live]')).toBeNull();
    await toggle('attendee_count');
    expect(row('attendee_count').querySelector('.alert')).toBeNull();
    expect(component.isPropertyIncluded('attendee_count')).toBe(false);
  });
});

describe('SeriesGroupDetailComponent template key removal (#219)', () => {
  it('names no key to remove when the unchecked field is not in the stored template', async () => {
    const recurring = recurringMock();
    const { fixture, component } = await createComponent(recurring, () => of(PROPERTIES), { purpose: 'Yoga' });
    component.openEditModal('template');
    fixture.detectChanges();
    await fixture.whenStable();
    expect(component.isPropertyIncluded('attendee_count')).toBe(false);
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).toHaveBeenCalledWith(53, { purpose: 'Yoga' }, true, []);
  });
});

describe('SeriesGroupDetailComponent template editor opened before properties load', () => {
  it('builds a control for each property when they arrive, so every row renders its named checkbox', async () => {
    const properties$ = new Subject<SchemaEntityProperty[]>();
    const { fixture, component } = await createComponent(recurringMock(), () => properties$);
    component.openEditModal('template');
    fixture.detectChanges();
    expect(Object.keys(component.templateFormGroup().controls)).toEqual([]);

    properties$.next(PROPERTIES);
    properties$.complete();
    fixture.detectChanges();
    await fixture.whenStable();

    expect(Object.keys(component.templateFormGroup().controls)).toEqual(['purpose', 'attendee_count']);
    expect(component.templateFormGroup().get('purpose')!.value).toBe('Yoga');
    const boxes = Array.from(fixture.nativeElement.querySelectorAll('dialog input[type="checkbox"]')) as HTMLInputElement[];
    expect(boxes.map(b => [b.getAttribute('aria-label'), b.checked])).toEqual([
      ['Include in template: purpose', true],
      ['Include in template: attendee_count', true]
    ]);
  });
});

describe('SeriesGroupDetailComponent template values (#216)', () => {
  // reviewed_at is timestamptz: the template stores a UTC instant, the editor shows New York wall clock.
  const VALUE_PROPERTIES = [
    ...PROPERTIES,
    prop('reviewed_at', EntityPropertyType.DateTimeLocal, { is_nullable: true }),
    prop('notes', EntityPropertyType.TextLong, { is_nullable: true }),
    prop('requested_by', EntityPropertyType.TextShort, {
      is_nullable: true,
      validation_rules: [{ type: 'required', message: 'Pick a requester' }]
    } as Partial<SchemaEntityProperty>)
  ];
  const STORED = { purpose: 'Yoga', status_id: 5, attendee_count: 4, reviewed_at: '2027-03-16T23:00:00.000Z', notes: 'Bring mats', requested_by: 'Ann' };

  let fixture: ComponentFixture<SeriesGroupDetailComponent>;
  let component: SeriesGroupDetailComponent;
  let recurring: Record<string, ReturnType<typeof vi.fn>>;

  beforeEach(async () => {
    recurring = recurringMock();
    ({ fixture, component } = await createComponent(recurring, () => of(VALUE_PROPERTIES), STORED));
    component.openEditModal('template');
    fixture.detectChanges();
    await fixture.whenStable();
  });

  const control = (column: string) => component.templateFormGroup().get(column)!;
  const toggle = async (column: string) => {
    (fixture.nativeElement.querySelector(`[data-template-row="${column}"] input[type="checkbox"]`) as HTMLInputElement).click();
    fixture.detectChanges();
    await fixture.whenStable();
  };

  it('D6: shows a stored instant as wall clock in the browser zone and saves it back as the same instant', () => {
    expect(control('reviewed_at').value).toBe('2027-03-16T19:00');
    const input = fixture.nativeElement.querySelector('[data-template-row="reviewed_at"] input#reviewed_at') as HTMLInputElement;
    expect(input.value).toBe('2027-03-16T19:00');

    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).toHaveBeenCalledWith(53, {
      purpose: 'Yoga',
      attendee_count: 4,
      reviewed_at: '2027-03-16T23:00:00.000Z',
      notes: 'Bring mats',
      requested_by: 'Ann'
    }, true, []);
  });

  it('removes an unchecked stored key from the template, and never the Status the editor does not show (#219)', async () => {
    await toggle('notes');
    component.saveEdit();
    const [, sent, , removeKeys] = recurring['updateSeriesTemplate'].mock.calls[0];
    expect(sent).not.toHaveProperty('notes');
    expect(removeKeys).toEqual(['notes']);
  });

  it('removes an unchecked stored key from the new version on a dated change (#219)', async () => {
    recurring['splitSeries'].mockReturnValue(of({ success: true }));
    await toggle('notes');
    component.editForm.effectiveFrom = '2027-04-07';
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).not.toHaveBeenCalled();
    const params = recurring['splitSeries'].mock.calls[0][0];
    expect(params.newTemplate).not.toHaveProperty('notes');
    expect(params.removeKeys).toEqual(['notes']);
  });

  it('D6: reads an edited date-time in the browser zone', () => {
    control('reviewed_at').setValue('2027-03-16T20:00');
    component.saveEdit();
    expect(recurring['updateSeriesTemplate'].mock.calls[0][1].reviewed_at).toBe('2027-03-17T00:00:00.000Z');
  });

  it('D6: sends a checked blank field as null (#206)', () => {
    control('notes').setValue('');
    control('reviewed_at').setValue(null);
    component.saveEdit();
    const sent = recurring['updateSeriesTemplate'].mock.calls[0][1];
    expect(sent.notes).toBeNull();
    expect(sent.reviewed_at).toBeNull();
  });

  it('D6b: blocks Save while a checked required field is blank, and sends nothing', () => {
    control('purpose').setValue('');
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).not.toHaveBeenCalled();
    expect(component.saving()).toBe(false);
    expect(component.showEditModal()).toBe(true);
    expect(control('purpose').touched).toBe(true);
  });

  it('D6b: blocks Save while a checked field with a metadata required rule is blank', () => {
    control('requested_by').setValue('');
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).not.toHaveBeenCalled();
  });

  it('D6b: saves when the blank required field is unchecked, and leaves it out', async () => {
    control('purpose').setValue('');
    control('requested_by').setValue('');
    await toggle('purpose');
    await toggle('requested_by');
    expect(control('purpose').disabled).toBe(true);
    component.saveEdit();
    const sent = recurring['updateSeriesTemplate'].mock.calls[0][1];
    expect('purpose' in sent).toBe(false);
    expect('requested_by' in sent).toBe(false);
  });

  it('D6b: blocks Save while a checked NOT NULL column that has a default is blank, since NULL would replace the stored value', () => {
    control('attendee_count').setValue(null);
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).not.toHaveBeenCalled();
    expect(control('attendee_count').invalid).toBe(true);
  });

  it('D6b: re-checking a field validates it again', async () => {
    await toggle('purpose');
    control('purpose').setValue('');
    await toggle('purpose');
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).not.toHaveBeenCalled();
  });

  it('shows the date-time transform message and sends nothing for a date-time that is not one', () => {
    control('reviewed_at').setValue('2027-02-30T10:00');
    component.saveEdit();
    expect(recurring['updateSeriesTemplate']).not.toHaveBeenCalled();
    expect(component.editError()).toContain('is not a valid date and time for reviewed_at');
  });
});
