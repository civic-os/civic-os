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
import { provideTranslationTesting } from '../../testing/translation-testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { CreateSeriesWizardComponent } from './create-series-wizard.component';
import { SchemaService } from '../../services/schema.service';
import { RecurringService } from '../../services/recurring.service';
import { BROWSER_TIME_ZONE } from '../../sdk/time-zone';
import { EntityPropertyType, SchemaEntityProperty } from '../../interfaces/entity';
import { createMockProperty, createMockEntity } from '../../testing';
import { provideRouter } from '@angular/router';
import { FormControl } from '@angular/forms';
import { Observable, of, Subject, throwError } from 'rxjs';

describe('CreateSeriesWizardComponent', () => {
    let component: CreateSeriesWizardComponent;
    let fixture: ComponentFixture<CreateSeriesWizardComponent>;
    let mockSchemaService: any;
    let mockRecurringService: any;

    // Mock properties for testing template field visibility
    const mockProperties: SchemaEntityProperty[] = [
        createMockProperty({
            table_name: 'test_entity',
            column_name: 'id',
            type: EntityPropertyType.IntegerNumber,
            display_name: 'ID',
            show_on_create: false,
            show_on_edit: false
        }),
        createMockProperty({
            table_name: 'test_entity',
            column_name: 'time_slot',
            type: EntityPropertyType.TimeSlot,
            display_name: 'Time Slot',
            show_on_create: true,
            show_on_edit: true
        }),
        createMockProperty({
            table_name: 'test_entity',
            column_name: 'title',
            type: EntityPropertyType.TextShort,
            display_name: 'Title',
            show_on_create: true,
            show_on_edit: true
        }),
        createMockProperty({
            table_name: 'test_entity',
            column_name: 'description',
            type: EntityPropertyType.TextLong,
            display_name: 'Description',
            show_on_create: true,
            show_on_edit: true
        }),
        createMockProperty({
            table_name: 'test_entity',
            column_name: 'status_id',
            type: EntityPropertyType.ForeignKeyName,
            display_name: 'Status',
            show_on_create: true,
            show_on_edit: false // Only visible on create, not edit
        }),
        createMockProperty({
            table_name: 'test_entity',
            column_name: 'manager_id',
            type: EntityPropertyType.User,
            display_name: 'Manager',
            show_on_create: false,
            show_on_edit: true // Only visible on edit, not create
        }),
        createMockProperty({
            table_name: 'test_entity',
            column_name: 'internal_notes',
            type: EntityPropertyType.TextLong,
            display_name: 'Internal Notes',
            show_on_create: false,
            show_on_edit: false // Hidden in both contexts
        })
    ];

    beforeEach(async () => {
        mockSchemaService = {
            getProperties: vi.fn().mockName("SchemaService.getProperties")
        };
        mockRecurringService = {
            describeRRule: vi.fn().mockName("RecurringService.describeRRule"),
            createSeries: vi.fn().mockName("RecurringService.createSeries"),
            checkSeriesConflicts: vi.fn().mockName("RecurringService.checkSeriesConflicts")
        };

        mockSchemaService.getProperties.mockReturnValue(of(mockProperties));
        mockRecurringService.describeRRule.mockReturnValue('Weekly');

        await TestBed.configureTestingModule({
            imports: [CreateSeriesWizardComponent],
            providers: [
                provideTranslationTesting(),
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
                provideRouter([]),
                { provide: SchemaService, useValue: mockSchemaService },
                { provide: RecurringService, useValue: mockRecurringService },
                { provide: BROWSER_TIME_ZONE, useValue: 'America/Detroit' }
            ]
        }).compileComponents();

        fixture = TestBed.createComponent(CreateSeriesWizardComponent);
        component = fixture.componentInstance;
    });

    it('should create', () => {
        expect(component).toBeTruthy();
    });

    describe('templateProperties computed', () => {
        beforeEach(() => {
            // Entity selection loads the entity's template properties
            component.availableEntities = [
                createMockEntity({ table_name: 'test_entity', display_name: 'Test Entity', recurring_property_name: 'time_slot' }) as any
            ];
            component.infoForm.patchValue({ entity_table: 'test_entity' });
            component.onEntityTypeChange();
        });

        it('should include properties with show_on_edit=true', () => {
            const templateProps = component.templateProperties();
            const managerProp = templateProps.find(p => p.column_name === 'manager_id');

            expect(managerProp).toBeTruthy();
            expect(managerProp?.show_on_edit).toBe(true);
        });

        it('should include properties with show_on_create=true', () => {
            const templateProps = component.templateProperties();
            const statusProp = templateProps.find(p => p.column_name === 'status_id');

            expect(statusProp).toBeTruthy();
            expect(statusProp?.show_on_create).toBe(true);
        });

        it('should include properties visible in either create or edit context', () => {
            const templateProps = component.templateProperties();
            const titleProp = templateProps.find(p => p.column_name === 'title');
            const descProp = templateProps.find(p => p.column_name === 'description');

            expect(titleProp).toBeTruthy();
            expect(descProp).toBeTruthy();
        });

        it('should exclude properties hidden in both create and edit contexts', () => {
            const templateProps = component.templateProperties();
            const internalNotesProp = templateProps.find(p => p.column_name === 'internal_notes');

            expect(internalNotesProp).toBeUndefined();
        });

        it('should exclude the time slot property', () => {
            const templateProps = component.templateProperties();
            const timeSlotProp = templateProps.find(p => p.column_name === 'time_slot');

            expect(timeSlotProp).toBeUndefined();
        });

        it('should exclude id column (hidden in both contexts)', () => {
            // The ID is excluded via show_on_create=false AND show_on_edit=false
            const templateProps = component.templateProperties();
            const idProp = templateProps.find(p => p.column_name === 'id');

            expect(idProp).toBeUndefined();
        });
    });

    describe('buildTemplateForm', () => {
        it('should create form controls for properties visible in either context', () => {
            component.timeSlotPropertyName.set('time_slot');

            // Call the method indirectly via onEntityTypeChange
            component.infoForm.patchValue({ entity_table: 'test_entity' });
            component.availableEntities = [
                createMockEntity({
                    table_name: 'test_entity',
                    display_name: 'Test Entity',
                    recurring_property_name: 'time_slot'
                }) as any
            ];

            mockSchemaService.getProperties.mockReturnValue(of(mockProperties));
            component.onEntityTypeChange();

            // Check form has expected controls
            expect(component.templateForm.contains('title')).toBe(true);
            expect(component.templateForm.contains('description')).toBe(true);
            expect(component.templateForm.contains('status_id')).toBe(true); // show_on_create=true
            expect(component.templateForm.contains('manager_id')).toBe(true); // show_on_edit=true
        });

        it('should NOT create form controls for properties hidden in both contexts', () => {
            component.timeSlotPropertyName.set('time_slot');
            component.infoForm.patchValue({ entity_table: 'test_entity' });
            component.availableEntities = [
                createMockEntity({
                    table_name: 'test_entity',
                    display_name: 'Test Entity',
                    recurring_property_name: 'time_slot'
                }) as any
            ];

            mockSchemaService.getProperties.mockReturnValue(of(mockProperties));
            component.onEntityTypeChange();

            // internal_notes has show_on_create=false AND show_on_edit=false
            expect(component.templateForm.contains('internal_notes')).toBe(false);
        });

        it('should initialize boolean controls with false instead of null', () => {
            const propsWithBoolean: SchemaEntityProperty[] = [
                ...mockProperties,
                createMockProperty({
                    table_name: 'test_entity',
                    column_name: 'is_active',
                    type: EntityPropertyType.Boolean,
                    display_name: 'Active',
                    is_nullable: false,
                    show_on_create: true,
                    show_on_edit: true
                })
            ];

            component.timeSlotPropertyName.set('time_slot');
            component.infoForm.patchValue({ entity_table: 'test_entity' });
            component.availableEntities = [
                createMockEntity({
                    table_name: 'test_entity',
                    display_name: 'Test Entity',
                    recurring_property_name: 'time_slot'
                }) as any
            ];

            mockSchemaService.getProperties.mockReturnValue(of(propsWithBoolean));
            component.onEntityTypeChange();

            // Boolean should be initialized with false, not null
            expect(component.templateForm.get('is_active')?.value).toBe(false);
            // Form should be valid without user interaction on the boolean field
            // (required validator accepts false but rejects null)
            expect(component.templateForm.get('is_active')?.valid).toBe(true);
        });

        it('should NOT create form control for time slot property', () => {
            component.timeSlotPropertyName.set('time_slot');
            component.infoForm.patchValue({ entity_table: 'test_entity' });
            component.availableEntities = [
                createMockEntity({
                    table_name: 'test_entity',
                    display_name: 'Test Entity',
                    recurring_property_name: 'time_slot'
                }) as any
            ];

            mockSchemaService.getProperties.mockReturnValue(of(mockProperties));
            component.onEntityTypeChange();

            // Time slot is managed by the recurrence system, not the template
            expect(component.templateForm.contains('time_slot')).toBe(false);
        });
    });

    describe('datetime-local handling (v0.39.0 TIMESTAMP fix)', () => {
        it('createSeries sends datetime-local string directly without UTC conversion', () => {
            // Setup entity selection
            component.entityProperties.set(mockProperties);
            component.timeSlotPropertyName.set('time_slot');
            component.infoForm.patchValue({
                display_name: 'Test Series',
                entity_table: 'test_entity'
            });

            // Set schedule with datetime-local strings (no Z suffix)
            component.scheduleValue.set({
                dtstart: '2026-04-28T17:00',
                dtend: '2026-04-28T19:00',
                rrule: 'FREQ=WEEKLY;BYDAY=TU;COUNT=3',
                duration: 'PT2H',
                isValid: true
            });

            mockRecurringService.createSeries.mockReturnValue(of({
                success: true,
                group_id: 1,
                series_id: 1,
                message: 'Created'
            }));

            component.createSeries();

            expect(mockRecurringService.createSeries).toHaveBeenCalled();
            const params = vi.mocked(mockRecurringService.createSeries).mock.calls[0][0];
            // dtstart should be the raw datetime-local string, NOT an ISO UTC string
            expect(params.dtstart).toBe('2026-04-28T17:00');
            expect(params.dtstart).not.toContain('Z');
        });

        it('createSeries stores the browser zone as the series zone', () => {
            component.infoForm.patchValue({ display_name: 'Test Series', entity_table: 'test_entity' });
            component.scheduleValue.set({
                dtstart: '2026-04-28T17:00', dtend: '2026-04-28T19:00',
                rrule: 'FREQ=WEEKLY;COUNT=1', duration: 'PT2H', isValid: true
            });
            mockRecurringService.createSeries.mockReturnValue(of({ success: true, group_id: 1, series_id: 1, message: 'Created' }));

            component.createSeries();

            expect(vi.mocked(mockRecurringService.createSeries).mock.calls[0][0].timezone).toBe('America/Detroit');
        });
    });

    describe('series template values (#216, #217)', () => {
        // A reservation-like entity. The browser zone is America/Detroit, which keeps Eastern time
        // like New York: 19:00 on 2027-03-16 (EDT, UTC-4) is 23:00Z.
        const rprop = (over: Partial<SchemaEntityProperty>) =>
            createMockProperty({ table_name: 'reservation_requests', show_on_create: true, show_on_edit: true, ...over });
        const reservationProps: SchemaEntityProperty[] = [
            rprop({ column_name: 'time_slot', type: EntityPropertyType.TimeSlot, is_nullable: false, display_name: 'Time Slot' }),
            rprop({ column_name: 'resource_id', type: EntityPropertyType.ForeignKeyName, is_nullable: false, display_name: 'Facility' }),
            rprop({ column_name: 'purpose', type: EntityPropertyType.TextShort, is_nullable: false, display_name: 'Purpose' }),
            rprop({ column_name: 'requested_by', type: EntityPropertyType.User, is_nullable: false, column_default: 'current_user_id()', display_name: 'Requested By' }),
            rprop({ column_name: 'status_id', type: EntityPropertyType.Status, is_nullable: false, display_name: 'Status',
                column_default: "get_initial_status('reservation_request')", show_on_create: false, status_entity_type: 'reservation_request' }),
            rprop({ column_name: 'attendee_count', type: EntityPropertyType.IntegerNumber, display_name: 'Expected Attendees' }),
            rprop({ column_name: 'is_public', type: EntityPropertyType.Boolean, is_nullable: false, column_default: 'false', display_name: 'Public' }),
            rprop({ column_name: 'notes', type: EntityPropertyType.TextLong, display_name: 'Notes' }),
            rprop({ column_name: 'reviewed_at', type: EntityPropertyType.DateTimeLocal, display_name: 'Review Date' }),
            rprop({ column_name: 'starts_local', type: EntityPropertyType.DateTime, display_name: 'Local Start' }),
            rprop({ column_name: 'tags', type: EntityPropertyType.ManyToMany, display_name: 'Tags' }),
            rprop({ column_name: 'photos', type: EntityPropertyType.PhotoGallery, display_name: 'Photos' }),
            rprop({ column_name: 'attachment', type: EntityPropertyType.File, display_name: 'Attachment' }),
            rprop({ column_name: 'image', type: EntityPropertyType.FileImage, display_name: 'Image' }),
            rprop({ column_name: 'contract', type: EntityPropertyType.FilePDF, display_name: 'Contract' }),
        ];
        const room = createMockEntity({ table_name: 'reservation_requests', display_name: 'Reservation Requests',
            recurring_property_name: 'time_slot', recurring_conflict_rpc: 'check_room_conflicts' });

        /** Opens the wizard and selects the entity, which builds step 2's form. */
        function selectEntity(props = reservationProps): void {
            mockSchemaService.getProperties.mockReturnValue(of(props));
            fixture.componentRef.setInput('availableEntities', [room]);
            fixture.componentRef.setInput('isOpen', true);
            fixture.detectChanges();
            component.infoForm.patchValue({ entity_table: 'reservation_requests', display_name: 'Yoga' });
            component.onEntityTypeChange();
        }

        /** Fills step 2's required fields without a default, sets a schedule and goes to step 4. */
        function toStep4(values: Record<string, unknown> = {}): void {
            component.templateForm.patchValue({ resource_id: '5', purpose: 'Yoga', ...values });
            component.scheduleValue.set({
                dtstart: '2027-03-16T18:00', dtend: '2027-03-16T20:00',
                rrule: 'FREQ=WEEKLY;BYDAY=TU;COUNT=3', duration: 'PT2H', isValid: true
            });
            component.currentStep.set(3);
            component.nextStep();
            fixture.detectChanges();
        }

        const createParams = () => vi.mocked(mockRecurringService.createSeries).mock.calls[0][0];
        const conflictTemplate = () => vi.mocked(mockRecurringService.checkSeriesConflicts).mock.calls[0][1];

        beforeEach(() => {
            mockRecurringService.checkSeriesConflicts.mockReturnValue(of([]));
            mockRecurringService.createSeries.mockReturnValue(of({ success: true, group_id: 1, series_id: 1, message: 'Created' }));
        });

        it('D1: sends a DateTimeLocal as its UTC instant and a DateTime with seconds, to create and to the conflict check', () => {
            selectEntity();
            toStep4({ reviewed_at: '2027-03-16T19:00', starts_local: '2027-03-16T18:00' });
            component.createSeries();

            expect(createParams().entityTemplate.reviewed_at).toBe('2027-03-16T23:00:00.000Z');
            expect(createParams().entityTemplate.starts_local).toBe('2027-03-16T18:00:00');
            expect(conflictTemplate()).toEqual(createParams().entityTemplate);
        });

        it("D2: leaves out null, undefined and '' fields and keeps false and 0", () => {
            selectEntity();
            toStep4({ attendee_count: 0, notes: '' });
            component.createSeries();

            expect(createParams().entityTemplate).toEqual({ resource_id: '5', purpose: 'Yoga', attendee_count: 0, is_public: false });
            expect(conflictTemplate()).toEqual(createParams().entityTemplate);
        });

        it('D3: step 2 is valid with Requested By and Status blank, and still requires a NOT NULL column without a default', () => {
            selectEntity();
            component.currentStep.set(2);
            component.templateForm.patchValue({ resource_id: '5', purpose: 'Yoga' });
            expect(component.templateForm.get('requested_by')?.value).toBeNull();
            expect(component.templateForm.get('status_id')?.value).toBeNull();
            expect(component.canProceed()).toBe(true);

            component.templateForm.patchValue({ purpose: '' });
            expect(component.templateForm.get('purpose')?.hasError('required')).toBe(true);
            expect(component.canProceed()).toBe(false);
        });

        it('D3: a metadata required rule still applies to a column with a default', () => {
            selectEntity(reservationProps.map(p => p.column_name === 'requested_by'
                ? { ...p, validation_rules: [{ type: 'required' as const, message: 'Pick a requester' }] }
                : p));
            component.currentStep.set(2);
            component.templateForm.patchValue({ resource_id: '5', purpose: 'Yoga' });

            expect(component.canProceed()).toBe(false);
            component.templateForm.patchValue({ requested_by: 'b0e1-user' });
            expect(component.canProceed()).toBe(true);
        });

        /** Step 2 rendered with Purpose and Status only (the other fields load options over HTTP). */
        function renderStep2(): HTMLElement {
            mockSchemaService.getStatusesForEntity = vi.fn().mockReturnValue(of([
                { id: 1, display_name: 'Pending', color: '#cccccc' },
                { id: 2, display_name: 'Approved', color: '#22c55e' },
            ]));
            selectEntity(reservationProps.filter(p => ['time_slot', 'purpose', 'status_id'].includes(p.column_name)));
            component.currentStep.set(2);
            fixture.detectChanges();
            return fixture.nativeElement as HTMLElement;
        }

        it('D3: shows Status without a required mark and with a blank option, and Purpose as required', () => {
            const el = renderStep2();
            const status = el.querySelector('select#status_id') as HTMLSelectElement;

            expect(status.getAttribute('aria-required')).toBeNull();
            expect(Array.from(status.options).map(o => o.textContent?.trim())).toEqual(['Select a status...', 'Pending', 'Approved']);
            expect(el.querySelector('#purpose')?.getAttribute('aria-required')).toBe('true');
        });

        it('D2: starts a Boolean at its column default, so an untouched DEFAULT true checkbox sends true', () => {
            selectEntity(reservationProps.map(p => p.column_name === 'is_public' ? { ...p, column_default: 'true' } : p));
            expect(component.templateForm.get('is_public')?.value).toBe(true);
            toStep4();
            component.createSeries();
            expect(createParams().entityTemplate.is_public).toBe(true);
        });

        it('D4: shows the Status field and sends a chosen status', () => {
            renderStep2();
            toStep4({ status_id: '2' });
            component.createSeries();

            expect(createParams().entityTemplate).toEqual({ purpose: 'Yoga', status_id: '2' });
        });

        it('D4: reads the Status select\'s blank option as blank, so the default applies', () => {
            selectEntity();
            toStep4({ status_id: 'null' });
            component.createSeries();
            expect('status_id' in createParams().entityTemplate).toBe(false);
        });

        it('D5: has no control for the time slot, many-to-many, gallery or file fields', () => {
            selectEntity();
            for (const left of ['time_slot', 'tags', 'photos', 'attachment', 'image', 'contract']) {
                expect(component.templateForm.contains(left)).toBe(false);
                expect(component.templateProperties().some(p => p.column_name === left)).toBe(false);
            }
        });

        it('D7: shows the transform\'s message for an invalid date-time and sends nothing', () => {
            selectEntity();
            toStep4({ reviewed_at: '2027-02-30T10:00' });
            expect(component.conflictState()).toBe('failed');
            expect(mockRecurringService.checkSeriesConflicts).not.toHaveBeenCalled();

            component.createSeries();
            fixture.detectChanges();
            expect(mockRecurringService.createSeries).not.toHaveBeenCalled();
            const alert = (fixture.nativeElement as HTMLElement).querySelector('.alert-error span:not([aria-hidden])');
            expect(alert?.textContent?.trim()).toContain('"2027-02-30T10:00" is not a valid date and time for reviewed_at');
            expect(component.creating()).toBe(false);
        });
    });

    describe('loadPreview', () => {
        const preview = () => (component as any).loadPreview();

        it('keeps 18:00 local across the March 2027 DST change, with the duration from dtend', () => {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T20:00',
                rrule: 'FREQ=WEEKLY;BYDAY=WE;COUNT=3', duration: 'PT2H', isValid: true
            });

            preview();

            expect(component.previewOccurrences()).toEqual([
                { start: '2027-03-03T23:00:00.000Z', end: '2027-03-04T01:00:00.000Z' },
                { start: '2027-03-10T23:00:00.000Z', end: '2027-03-11T01:00:00.000Z' },
                { start: '2027-03-17T22:00:00.000Z', end: '2027-03-18T00:00:00.000Z' },
            ]);
            expect(component.previewError()).toBeNull();
            expect(component.loadingPreview()).toBe(false);
        });

        it('includes the "ends on" date of a rule with a local UNTIL', () => {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00',
                rrule: 'FREQ=WEEKLY;BYDAY=WE;UNTIL=20270421T235959', duration: 'PT1H', isValid: true
            });

            preview();

            const starts = component.previewOccurrences().map(o => o.start);
            expect(starts).toHaveLength(8);
            expect(starts.at(-1)).toBe('2027-04-21T22:00:00.000Z');
        });

        it('assumes one hour without dtend', () => {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '',
                rrule: 'FREQ=DAILY;COUNT=1', duration: '', isValid: true
            });

            preview();

            expect(component.previewOccurrences()).toEqual([
                { start: '2027-03-03T23:00:00.000Z', end: '2027-03-04T00:00:00.000Z' },
            ]);
        });

        it('caps an open-ended rule at 100 occurrences', () => {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00',
                rrule: 'FREQ=DAILY', duration: 'PT1H', isValid: true
            });

            preview();

            expect(component.previewOccurrences()).toHaveLength(100);
            expect(component.previewTruncated()).toBe(true);
        });

        it('reports a missing start date', () => {
            component.scheduleValue.set({ dtstart: '', dtend: '', rrule: 'FREQ=DAILY', duration: '', isValid: false });

            preview();

            expect(component.previewError()).toBe('error.recurrence_rule_unreadable');
            expect(component.previewOccurrences()).toEqual([]);
        });

        it('reports a rule it cannot read', () => {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00',
                rrule: 'FREQ=WEEKLY;BYDAY=XX', duration: 'PT1H', isValid: true
            });

            preview();

            expect(component.previewError()).toBe('error.recurrence_rule_unreadable');
            expect(component.previewOccurrences()).toEqual([]);
            expect(component.loadingPreview()).toBe(false);
        });

        it('says something went wrong, and rethrows, on an error that is not the rule\'s', () => {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00', duration: 'PT1H', isValid: true,
                get rrule(): string { throw new TypeError('boom'); }
            });

            expect(() => preview()).toThrow('boom');
            expect(component.previewError()).toBe('error.generic');
            expect(component.previewOccurrences()).toEqual([]);
            expect(component.loadingPreview()).toBe(false);
        });
    });

    describe('conflict check (v0.92.0)', () => {
        const room = createMockEntity({ table_name: 'reservation_requests', display_name: 'Reservation Requests',
            recurring_property_name: 'time_slot', recurring_conflict_rpc: 'check_room_conflicts' });
        const plain = createMockEntity({ table_name: 'tasks', display_name: 'Tasks', recurring_property_name: 'time_slot' });
        const el = () => fixture.nativeElement as HTMLElement;
        /** The status region's text as assistive technology reads it (icons are aria-hidden). */
        const statusText = () => {
            const region = el().querySelector('[data-testid="series-conflicts"]')?.cloneNode(true) as HTMLElement | undefined;
            region?.querySelectorAll('[aria-hidden="true"]').forEach(n => n.remove());
            return region?.textContent?.replace(/\s+/g, ' ').trim();
        };
        const createButton = () => Array.from(el().querySelectorAll('button'))
            .find(b => b.textContent?.includes('Create Series')) as HTMLButtonElement;

        /** Opens the wizard on step 4 for the entity, with a weekly schedule of `count` dates. */
        function openStep4(entity: ReturnType<typeof createMockEntity>, count = 3): void {
            fixture.componentRef.setInput('availableEntities', [entity]);
            fixture.componentRef.setInput('isOpen', true);
            fixture.detectChanges();
            component.infoForm.patchValue({ entity_table: entity.table_name, display_name: 'Yoga' });
            component.onEntityTypeChange();
            component.templateForm.addControl('resource_id', new FormControl(5));
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00',
                rrule: `FREQ=WEEKLY;BYDAY=WE;COUNT=${count}`, duration: 'PT1H', isValid: true
            });
            component.currentStep.set(3);
            component.nextStep();
            fixture.detectChanges();
        }

        /** Reloads step 4's preview with another rule. */
        function reloadWith(rrule: string): void {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00', rrule, duration: 'PT1H', isValid: true
            });
            (component as any).loadPreview();
            fixture.detectChanges();
        }
        const limitNote = () => el().querySelector('[data-testid="series-preview-limit"]');

        it('says only the first 100 dates are shown and checked when the series goes past them', () => {
            mockRecurringService.checkSeriesConflicts.mockReturnValue(of([]));
            openStep4(room);
            reloadWith('FREQ=DAILY');

            expect(limitNote()?.textContent?.trim()).toBe('Only the first 100 dates are shown and checked. The series continues past them.');
            expect(mockRecurringService.checkSeriesConflicts).toHaveBeenLastCalledWith(
                'check_room_conflicts', { resource_id: 5 }, component.previewOccurrences());
            expect(component.previewOccurrences()).toHaveLength(100);
        });

        it('says nothing of a limit for a series of exactly 100 dates', () => {
            openStep4(plain);
            reloadWith('FREQ=DAILY;COUNT=100');

            expect(component.previewOccurrences()).toHaveLength(100);
            expect(limitNote()).toBeNull();
        });

        it('shows no section and sends no call when the entity names no check', () => {
            openStep4(plain);

            expect(mockRecurringService.checkSeriesConflicts).not.toHaveBeenCalled();
            expect(el().querySelector('[data-testid="series-conflicts"]')).toBeNull();
            expect(createButton().disabled).toBe(false);
        });

        it('sends the template and the previewed dates to the named function', () => {
            mockRecurringService.checkSeriesConflicts.mockReturnValue(of([]));
            openStep4(room);

            expect(mockRecurringService.checkSeriesConflicts).toHaveBeenCalledWith(
                'check_room_conflicts', { resource_id: 5 }, component.previewOccurrences());
        });

        it('says it is checking, then lists each overlap under its date with a link to the record', () => {
            const reply = new Subject<any[]>();
            mockRecurringService.checkSeriesConflicts.mockReturnValue(reply);
            openStep4(room);

            expect(statusText()).toBe('Checking for overlaps with existing records…');
            expect(createButton().disabled).toBe(false);

            reply.next([
                { occurrence_index: 2, display_name: 'Request #7 - Book club (Pending)', entity_type: 'reservation_requests', entity_id: '7' },
                { occurrence_index: 2, display_name: 'Private Event', entity_type: null, entity_id: null },
            ]);
            fixture.detectChanges();

            expect(el().querySelector('[data-testid="series-conflicts"]')?.getAttribute('role')).toBe('status');
            expect(statusText()).toBe('Overlapping dates: 1 of 3');
            const second = el().querySelector('[data-occurrence="2"]')!;
            expect(second.querySelector('.badge')?.textContent?.trim()).toBe('Overlaps');
            const link = second.querySelector('a')!;
            expect(link.getAttribute('href')).toBe('/view/reservation_requests/7');
            expect(link.getAttribute('target')).toBe('_blank');
            expect(link.textContent).toContain('(Opens in a new tab)');
            expect(second.textContent).toContain('Private Event');
            expect(second.querySelectorAll('a')).toHaveLength(1);
            expect(el().querySelector('[data-occurrence="1"] .badge')).toBeNull();
            expect(createButton().disabled).toBe(false);
        });

        it('says no date overlaps when the check returns nothing', () => {
            mockRecurringService.checkSeriesConflicts.mockReturnValue(of([]));
            openStep4(room);

            expect(statusText()).toBe('No dates overlap existing records.');
        });

        it('shows a note and leaves Create enabled when the check fails', () => {
            mockRecurringService.checkSeriesConflicts.mockReturnValue(throwError(() => ({ status: 500 })));
            openStep4(room);

            expect(statusText()).toBe('Could not check for overlaps. You can still create the series.');
            expect(createButton().disabled).toBe(false);
        });

        it('lists a later overlapping date beyond the first 20 and counts the rest', () => {
            mockRecurringService.checkSeriesConflicts.mockReturnValue(of([
                { occurrence_index: 25, display_name: 'Reservation #4', entity_type: 'reservations', entity_id: '4' },
                { occurrence_index: 99, display_name: 'Outside the preview', entity_type: null, entity_id: null },
            ]));
            openStep4(room, 30);

            expect(component.listedOccurrences().map(o => o.index)).toEqual([...Array.from({ length: 20 }, (_, i) => i + 1), 25]);
            expect(component.hiddenOccurrenceCount()).toBe(9);
            expect(component.overlappingCount()).toBe(1);
            expect(el().textContent).toContain('+9 more occurrences');
        });

        it('ignores a reply for an older preview after Back', () => {
            const reply = new Subject<any[]>();
            mockRecurringService.checkSeriesConflicts.mockReturnValue(reply);
            openStep4(room);

            component.prevStep();
            expect(reply.observed).toBe(false);
            reply.next([{ occurrence_index: 1, display_name: 'Stale', entity_type: null, entity_id: null }]);

            expect(component.conflicts()).toEqual([]);
            expect(component.conflictState()).toBe('idle');
        });

        it('drops the first check when the preview reloads', () => {
            const first = new Subject<any[]>();
            const second = new Subject<any[]>();
            mockRecurringService.checkSeriesConflicts.mockReturnValueOnce(first).mockReturnValueOnce(second);
            openStep4(room);

            (component as any).loadPreview();
            first.next([{ occurrence_index: 1, display_name: 'Stale', entity_type: null, entity_id: null }]);
            expect(component.conflictState()).toBe('checking');
            second.next([]);

            expect(component.conflicts()).toEqual([]);
            expect(component.conflictState()).toBe('done');
        });
    });

    describe('create error', () => {
        const errorText = () => (fixture.nativeElement as HTMLElement).querySelector('.alert-error span:not([aria-hidden])')?.textContent?.trim();

        function createWith(reply: Observable<unknown>): void {
            const entity = createMockEntity({ table_name: 'tasks', display_name: 'Tasks', recurring_property_name: 'time_slot' });
            fixture.componentRef.setInput('availableEntities', [entity]);
            fixture.componentRef.setInput('isOpen', true);
            fixture.detectChanges();
            component.infoForm.patchValue({ entity_table: 'tasks', display_name: 'Yoga' });
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00',
                rrule: 'FREQ=WEEKLY;BYDAY=WE;COUNT=3', duration: 'PT1H', isValid: true
            });
            component.currentStep.set(3);
            component.nextStep();
            mockRecurringService.createSeries.mockReturnValue(reply);
            component.createSeries();
            fixture.detectChanges();
        }

        it('shows the translated fallback when the server gives no message', () => {
            createWith(throwError(() => ({ error: {} })));
            expect(errorText()).toBe('Could not create the series.');
        });

        it("shows the server's message as given", () => {
            createWith(of({ success: false, message: 'Resource is closed on Wednesdays' }));
            expect(errorText()).toBe('Resource is closed on Wednesdays');
        });
    });
});
