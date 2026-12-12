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
import { of } from 'rxjs';
import { provideTranslationTesting } from '../../testing/translation-testing';
import { SeriesGroupDetailComponent } from './series-group-detail.component';
import { SchemaService } from '../../services/schema.service';
import { RecurringService } from '../../services/recurring.service';
import { DataService } from '../../services/data.service';
import { EntityPropertyType, SchemaEntityProperty, SeriesGroup } from '../../interfaces/entity';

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

const PROPERTIES = [
  prop('purpose', EntityPropertyType.TextShort),
  prop('status_id', EntityPropertyType.Status, { status_entity_type: 'reservation_request' }),
  prop('time_slot', EntityPropertyType.TimeSlot),
  prop('attendee_count', EntityPropertyType.IntegerNumber)
];

const group = (): SeriesGroup =>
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
      entity_template: { purpose: 'Yoga', status_id: 5, attendee_count: 4 }
    },
    versions: [],
    instances: []
  }) as unknown as SeriesGroup;

describe('SeriesGroupDetailComponent template Status', () => {
  let fixture: ComponentFixture<SeriesGroupDetailComponent>;
  let component: SeriesGroupDetailComponent;
  let recurring: Record<string, ReturnType<typeof vi.fn>>;

  beforeEach(async () => {
    recurring = {
      describeRRule: vi.fn().mockReturnValue('Weekly on Wednesday'),
      updateSeriesGroupInfo: vi.fn().mockReturnValue(of({ success: true })),
      updateSeriesTemplate: vi.fn().mockReturnValue(of({ success: true })),
      updateSeriesSchedule: vi.fn().mockReturnValue(of({ success: true })),
      splitSeries: vi.fn()
    };
    await TestBed.configureTestingModule({
      imports: [SeriesGroupDetailComponent],
      providers: [
        provideTranslationTesting(),
        provideZonelessChangeDetection(),
        provideHttpClient(withXhr()),
        provideRouter([]),
        {
          provide: SchemaService,
          useValue: {
            getEntities: () => of([{ table_name: 'reservation_requests', recurring_property_name: 'time_slot' }]),
            getProperties: () => of(PROPERTIES)
          }
        },
        { provide: RecurringService, useValue: recurring },
        {
          provide: DataService,
          useValue: { getData: () => of([{ id: 5, display_name: 'Approved', color: '#22C55E' }]) }
        }
      ]
    }).compileComponents();

    fixture = TestBed.createComponent(SeriesGroupDetailComponent);
    component = fixture.componentInstance;
    component.group = group();
    component.ngOnChanges({
      group: { currentValue: component.group, previousValue: undefined, firstChange: true, isFirstChange: () => true }
    });
    fixture.detectChanges();
    await fixture.whenStable();
    fixture.detectChanges();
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
    expect(recurring['updateSeriesTemplate']).toHaveBeenCalledWith(53, { purpose: 'Yoga', attendee_count: 6 });
  });
});
