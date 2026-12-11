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
import { of } from 'rxjs';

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
            createSeries: vi.fn().mockName("RecurringService.createSeries")
        };

        mockSchemaService.getProperties.mockReturnValue(of(mockProperties));
        mockRecurringService.describeRRule.mockReturnValue('Weekly');

        await TestBed.configureTestingModule({
            imports: [CreateSeriesWizardComponent],
            providers: [
                provideTranslationTesting(),
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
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
            // Simulate entity selection and schema loading
            component.entityProperties.set(mockProperties);
            component.timeSlotPropertyName.set('time_slot');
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
        });

        it('reports a missing start date', () => {
            component.scheduleValue.set({ dtstart: '', dtend: '', rrule: 'FREQ=DAILY', duration: '', isValid: false });

            preview();

            expect(component.previewError()).toBe('Invalid start date');
            expect(component.previewOccurrences()).toEqual([]);
        });

        it('reports a rule it cannot read', () => {
            component.scheduleValue.set({
                dtstart: '2027-03-03T18:00', dtend: '2027-03-03T19:00',
                rrule: 'FREQ=WEEKLY;BYDAY=XX', duration: 'PT1H', isValid: true
            });

            preview();

            expect(component.previewError()).toContain('Failed to generate preview');
            expect(component.previewOccurrences()).toEqual([]);
            expect(component.loadingPreview()).toBe(false);
        });
    });
});
