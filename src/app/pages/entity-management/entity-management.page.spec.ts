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
import { provideRouter } from '@angular/router';
import { EntityManagementPage } from './entity-management.page';
import { SchemaService } from '../../services/schema.service';
import { EntityManagementService } from '../../services/entity-management.service';
import { of, Subject, throwError } from 'rxjs';
import { CdkDragDrop } from '@angular/cdk/drag-drop';
import { provideTranslationTesting } from '../../testing/translation-testing';
import { advanceTime, useFakeTimeInEachTest } from '../../testing/fake-time';

describe('EntityManagementPage', () => {
    // Fixed real-time waits raced debounces, polling and change-detection
    // scheduling under CPU starvation; every test runs on fake time
    // (testing/fake-time.ts) and advances it instead.
    useFakeTimeInEachTest();

    let component: EntityManagementPage;
    let fixture: ComponentFixture<EntityManagementPage>;
    let mockSchemaService: any;
    let mockEntityManagementService: any;

    const mockEntities = [
        { table_name: 'Issue', display_name: 'Issues', description: 'Track issues', search_fields: null, sort_order: 0, insert: true, select: true, update: true, delete: true, show_map: false, map_property_name: null, show_calendar: false, calendar_property_name: null, calendar_color_property: null },
        { table_name: 'WorkPackage', display_name: 'Work Packages', description: null, search_fields: null, sort_order: 1, insert: true, select: true, update: true, delete: true, show_map: false, map_property_name: null, show_calendar: false, calendar_property_name: null, calendar_color_property: null },
        { table_name: 'Bid', display_name: 'Bid', description: null, search_fields: null, sort_order: 2, insert: true, select: true, update: true, delete: false, show_map: false, map_property_name: null, show_calendar: false, calendar_property_name: null, calendar_color_property: null }
    ];

    beforeEach(async () => {
        mockSchemaService = {
            getEntitiesForManagement: vi.fn().mockName("SchemaService.getEntitiesForManagement"),
            getPropertiesForEntity: vi.fn().mockName("SchemaService.getPropertiesForEntity"),
            refreshCache: vi.fn().mockName("SchemaService.refreshCache")
        };
        mockEntityManagementService = {
            isAdmin: vi.fn().mockName("EntityManagementService.isAdmin"),
            upsertEntityMetadata: vi.fn().mockName("EntityManagementService.upsertEntityMetadata"),
            updateEntitiesOrder: vi.fn().mockName("EntityManagementService.updateEntitiesOrder"),
            setEntityEnabled: vi.fn().mockName("EntityManagementService.setEntityEnabled")
        };

        // Set default return value for getPropertiesForEntity to avoid undefined errors
        mockSchemaService.getPropertiesForEntity.mockReturnValue(of([]));

        await TestBed.configureTestingModule({
            imports: [EntityManagementPage],
            providers: [
                provideZonelessChangeDetection(),
                provideRouter([]),
                provideTranslationTesting(),
                { provide: SchemaService, useValue: mockSchemaService },
                { provide: EntityManagementService, useValue: mockEntityManagementService }
            ]
        })
            .compileComponents();
    });

    it('should create', () => {
        // Set up mocks before creating component
        mockEntityManagementService.isAdmin.mockReturnValue(of(false));

        fixture = TestBed.createComponent(EntityManagementPage);
        component = fixture.componentInstance;

        expect(component).toBeTruthy();
    });

    describe('Admin Access Check', () => {
        it('should load entities when user is admin', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            expect(component.isAdmin()).toBe(true);
            expect(component.entities().length).toBe(3);
            expect(component.loading()).toBe(false);
        });

        it('should show error when user is not admin', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(false));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            expect(component.isAdmin()).toBe(false);
            expect(component.error()).toBe('Admin access required');
            expect(component.loading()).toBe(false);
        });

        it('should handle admin check error', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(throwError(() => new Error('Network error')));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            expect(component.error()).toBe('Failed to verify admin access');
            expect(component.loading()).toBe(false);
        });
    });

    describe('Entity Loading', () => {
        it('should map entity data correctly', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const entities = component.entities();
            expect(entities[0].customDisplayName).toBe('Issues');
            expect(entities[0].customDescription).toBe('Track issues');
            expect(entities[1].customDisplayName).toBe('Work Packages'); // Different from table_name
            expect(entities[1].customDescription).toBeNull();
        });

        it('should handle entity loading error', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(throwError(() => new Error('Load error')));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            expect(component.error()).toBe('Failed to load entities');
            expect(component.loading()).toBe(false);
        });
    });

    describe('Drag and Drop', () => {
        it('should reorder entities and update sort order', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.updateEntitiesOrder.mockReturnValue(of({ success: true }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const event: CdkDragDrop<any> = {
                previousIndex: 0,
                currentIndex: 2,
                item: null as any,
                container: null as any,
                previousContainer: null as any,
                isPointerOverContainer: true,
                distance: { x: 0, y: 0 },
                dropPoint: { x: 0, y: 0 },
                event: null as any
            };

            component.onDrop(event);

            expect(component.entities()[0].table_name).toBe('WorkPackage');
            expect(component.entities()[1].table_name).toBe('Bid');
            expect(component.entities()[2].table_name).toBe('Issue');

            expect(mockEntityManagementService.updateEntitiesOrder).toHaveBeenCalledWith([
                { table_name: 'WorkPackage', sort_order: 0 },
                { table_name: 'Bid', sort_order: 1 },
                { table_name: 'Issue', sort_order: 2 }
            ]);
        });

        it('should refresh schema cache after reorder', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.updateEntitiesOrder.mockReturnValue(of({ success: true }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const event: CdkDragDrop<any> = {
                previousIndex: 0,
                currentIndex: 1,
                item: null as any,
                container: null as any,
                previousContainer: null as any,
                isPointerOverContainer: true,
                distance: { x: 0, y: 0 },
                dropPoint: { x: 0, y: 0 },
                event: null as any
            };

            component.onDrop(event);

            await advanceTime(10);
            expect(mockSchemaService.refreshCache).toHaveBeenCalled();
        });

        it('should handle reorder error', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.updateEntitiesOrder.mockReturnValue(of({
                success: false,
                error: {
                    httpCode: 500,
                    details: '',
                    hint: '',
                    message: 'Update failed',
                    humanMessage: 'Update failed'
                }
            }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const event: CdkDragDrop<any> = {
                previousIndex: 0,
                currentIndex: 1,
                item: null as any,
                container: null as any,
                previousContainer: null as any,
                isPointerOverContainer: true,
                distance: { x: 0, y: 0 },
                dropPoint: { x: 0, y: 0 },
                event: null as any
            };

            component.onDrop(event);

            await advanceTime(10);
            expect(component.error()).toBe('Update failed');
        });
    });

    describe('Keyboard Reorder (move buttons)', () => {
        it('moveDown should reorder entities, persist new order, and announce position', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.updateEntitiesOrder.mockReturnValue(of({ success: true }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            component.moveDown(0); // Move 'Issue' down one position

            expect(component.entities()[0].table_name).toBe('WorkPackage');
            expect(component.entities()[1].table_name).toBe('Issue');
            expect(mockEntityManagementService.updateEntitiesOrder).toHaveBeenCalledWith([
                { table_name: 'WorkPackage', sort_order: 0 },
                { table_name: 'Issue', sort_order: 1 },
                { table_name: 'Bid', sort_order: 2 }
            ]);
            // Announcement mentions the moved entity's new position (2 of 3)
            expect(component.reorderAnnouncement()).toContain('2');
            expect(component.reorderAnnouncement()).toContain('3');
        });

        it('moveUp should reorder entities and persist new order', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.updateEntitiesOrder.mockReturnValue(of({ success: true }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            component.moveUp(2); // Move 'Bid' up one position

            expect(component.entities()[1].table_name).toBe('Bid');
            expect(component.entities()[2].table_name).toBe('WorkPackage');
            expect(mockEntityManagementService.updateEntitiesOrder).toHaveBeenCalledWith([
                { table_name: 'Issue', sort_order: 0 },
                { table_name: 'Bid', sort_order: 1 },
                { table_name: 'WorkPackage', sort_order: 2 }
            ]);
        });

        it('should not move or persist when already at the boundary', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.updateEntitiesOrder.mockReturnValue(of({ success: true }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            component.moveUp(0); // First item cannot move up

            expect(component.entities()[0].table_name).toBe('Issue');
            expect(mockEntityManagementService.updateEntitiesOrder).not.toHaveBeenCalled();
        });

        // Issue #90: the keyed @for re-inserts the moved row's element, which blurred the pressed button.
        describe('keyboard focus', () => {
            const button = (key: string, action: 'up' | 'down') =>
                fixture.nativeElement.querySelector(`[data-row-key="${key}"] button[data-action="${action}"]`) as HTMLButtonElement;

            async function render() {
                mockEntityManagementService.isAdmin.mockReturnValue(of(true));
                mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
                mockEntityManagementService.updateEntitiesOrder.mockReturnValue(of({ success: true }));
                fixture = TestBed.createComponent(EntityManagementPage);
                component = fixture.componentInstance;
                fixture.detectChanges();
                await advanceTime(100);
                fixture.detectChanges();
            }

            async function press(b: HTMLButtonElement) {
                b.focus();
                b.click();
                fixture.detectChanges();
                await fixture.whenStable();
            }

            it('keeps focus on Move up of the moved row', async () => {
                await render();
                await press(button('Bid', 'up'));
                expect(component.entities()[1].table_name).toBe('Bid');
                expect(document.activeElement).toBe(button('Bid', 'up'));
            });

            it('moves focus to Move down when the row reaches the top', async () => {
                await render();
                await press(button('WorkPackage', 'up'));
                expect(component.entities()[0].table_name).toBe('WorkPackage');
                expect(button('WorkPackage', 'up').disabled).toBe(true);
                expect(document.activeElement).toBe(button('WorkPackage', 'down'));
            });
        });
    });

    describe('Metadata Saving', () => {

        it('should save metadata on blur', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.upsertEntityMetadata.mockReturnValue(of({ success: true }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const entity = component.entities()[0];
            entity.customDisplayName = 'Updated Issues';
            // A save starts the 4 s fade and 5 s removal timers of the saved checkmark;
            // run them under fake timers instead of leaving them to fire after this spec file.
            component.onFieldBlur(entity);

            await advanceTime(10);
            expect(mockEntityManagementService.upsertEntityMetadata).toHaveBeenCalledWith('Issue', 'Updated Issues', 'Track issues', 0, false, null, false, null, null, undefined, // enable_notes
            undefined, // supports_recurring
            undefined // recurring_property_name
            );
            await advanceTime(5000);
        });

        it('should show saved indicator after save completes', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.upsertEntityMetadata.mockReturnValue(of({ success: true }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const entity = component.entities()[0];
            component.onFieldBlur(entity);

            // With synchronous mock, save completes immediately
            await advanceTime(10);
            expect(component.isSaving('Issue')).toBe(false);
            expect(component.isSaved('Issue')).toBe(true);

            // The checkmark starts fading after 4 s and is removed after 5 s.
            await advanceTime(3990);
            expect(component.isFading('Issue')).toBe(true);
            await advanceTime(1000);
            expect(component.isSaved('Issue')).toBe(false);
            expect(component.isFading('Issue')).toBe(false);
        });

        it('should handle save errors', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));
            mockEntityManagementService.upsertEntityMetadata.mockReturnValue(of({
                success: false,
                error: {
                    httpCode: 500,
                    details: '',
                    hint: '',
                    message: 'Save failed',
                    humanMessage: 'Save failed'
                }
            }));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const entity = component.entities()[0];
            component.onFieldBlur(entity);

            await advanceTime(10);
            expect(component.error()).toBe('Save failed');
        });
    });

    // Issue #111: the map, calendar and recurring settings are translated and their selects are labeled
    describe('Map, calendar and recurring settings', () => {
        it('names each property select for its entity', async () => {
            const issue = { ...mockEntities[0], show_map: true, map_property_name: 'location', show_calendar: true, calendar_property_name: 'slot', supports_recurring: true, recurring_property_name: 'slot' };
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of([issue]));
            mockSchemaService.getPropertiesForEntity.mockReturnValue(of([
                { column_name: 'location', geography_type: 'Point', udt_name: 'geography' },
                { column_name: 'slot', geography_type: null, udt_name: 'time_slot' }
            ]));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();
            await advanceTime(100);
            fixture.detectChanges();

            const el: HTMLElement = fixture.nativeElement;
            const labels = Array.from(el.querySelectorAll('select')).map(s => s.getAttribute('aria-label'));
            expect(labels).toEqual([
                'Map property for Issue',
                'Calendar property for Issue',
                'Recurring schedule property for Issue'
            ]);
            const headings = Array.from(el.querySelectorAll('h3')).map(h => h.textContent?.trim());
            expect(headings).toEqual(expect.arrayContaining(['Map Settings', 'Calendar Settings', 'Recurring Schedules']));
        });
    });

    describe('Enabled toggle (v0.100.0)', () => {
        async function load(entities: any[] = mockEntities) {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(entities));
            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();
            await advanceTime(100);
            fixture.detectChanges();
            return fixture.nativeElement as HTMLElement;
        }
        const toggle = (el: HTMLElement, table: string) =>
            el.querySelector(`input[aria-describedby="enabled-help-${table}"]`) as HTMLInputElement;

        it('renders a checked toggle tied to its help text, and an Off badge for turned-off entities', async () => {
            const el = await load([{ ...mockEntities[0], is_enabled: false }, mockEntities[1]]);
            expect(toggle(el, 'Issue').checked).toBe(false);
            expect(toggle(el, 'WorkPackage').checked).toBe(true);
            expect(toggle(el, 'Issue').getAttribute('aria-label')).toBe('Enabled: Issue');
            expect(el.querySelector('#enabled-help-Issue')?.textContent).toContain('only admins');
            expect(el.querySelectorAll('.badge-warning').length).toBe(1);
        });

        it('turns an entity off, shows its warnings and refreshes the schema', async () => {
            mockEntityManagementService.setEntityEnabled.mockReturnValue(of({
                success: true, warnings: [
                    { code: 'required_reference', table: 'Bid', column: 'issue_id' },
                    { code: 'ungated_policy', policy: 'insert_own', command: 'INSERT' },
                    { code: 'unknown_code' },
                ]
            }));
            const el = await load();
            const input = toggle(el, 'Issue');
            input.checked = false;
            input.dispatchEvent(new Event('change'));
            fixture.detectChanges();

            expect(mockEntityManagementService.setEntityEnabled).toHaveBeenCalledWith('Issue', false);
            expect(component.entities().find(e => e.table_name === 'Issue')?.is_enabled).toBe(false);
            const note = component.enabledNotes().get('Issue')!;
            expect(note.kind).toBe('warning');
            expect(note.lines).toEqual([
                'Issues is turned off. Only admins can see and use it.',
                expect.stringContaining('Bid.issue_id requires a record'),
                expect.stringContaining('The insert_own policy (INSERT) does not check permissions'),
            ]);
            expect(mockSchemaService.refreshCache).toHaveBeenCalled();
            expect(el.querySelector('.alert-warning')?.textContent).toContain('Bid.issue_id');
        });

        it('says so without warnings when turning an entity on', async () => {
            mockEntityManagementService.setEntityEnabled.mockReturnValue(of({ success: true, warnings: [] }));
            const el = await load([{ ...mockEntities[0], is_enabled: false }]);
            const input = toggle(el, 'Issue');
            input.checked = true;
            input.dispatchEvent(new Event('change'));
            expect(component.enabledNotes().get('Issue')).toEqual({ kind: 'info', lines: ['Issues is turned on.'] });
        });

        it('stays focusable while a change is saving and ignores a second change until it ends', async () => {
            const pending = new Subject<{ success: boolean; warnings: never[] }>();
            mockEntityManagementService.setEntityEnabled.mockReturnValue(pending);
            const el = await load();
            const input = toggle(el, 'Issue');
            input.checked = false;
            input.dispatchEvent(new Event('change'));
            fixture.detectChanges();
            expect(input.disabled).toBe(false);
            expect(input.getAttribute('aria-disabled')).toBe('true');

            input.checked = true;
            input.dispatchEvent(new Event('change'));
            expect(input.checked).toBe(false);
            expect(mockEntityManagementService.setEntityEnabled).toHaveBeenCalledTimes(1);

            pending.next({ success: true, warnings: [] });
            fixture.detectChanges();
            expect(input.hasAttribute('aria-disabled')).toBe(false);
        });

        it('puts the toggle back and explains a refused dimension', async () => {
            mockEntityManagementService.setEntityEnabled.mockReturnValue(of({ success: false, code: '22023' }));
            const el = await load();
            const input = toggle(el, 'Issue');
            input.checked = false;
            input.dispatchEvent(new Event('change'));

            expect(input.checked).toBe(true);
            expect(component.entities().find(e => e.table_name === 'Issue')?.is_enabled).toBeUndefined();
            const note = component.enabledNotes().get('Issue')!;
            expect(note.kind).toBe('error');
            expect(note.lines[0]).toContain('is a dimension');
            expect(mockSchemaService.refreshCache).not.toHaveBeenCalled();
        });

        it('reports any other failure generically', async () => {
            mockEntityManagementService.setEntityEnabled.mockReturnValue(of({ success: false, code: '42501' }));
            const el = await load();
            const input = toggle(el, 'Issue');
            input.checked = false;
            input.dispatchEvent(new Event('change'));
            expect(component.enabledNotes().get('Issue')!.lines).toEqual(['Issues could not be turned on or off.']);
        });
    });

    describe('Helper Methods', () => {
        it('should get correct display name placeholder', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            const entity = component.entities()[0];
            expect(component.getDisplayNamePlaceholder(entity)).toBe('Issues');
        });

        it('should track saved state', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            expect(component.isSaved('Issue')).toBe(false);
            component.savedStates().set('Issue', true);
            expect(component.isSaved('Issue')).toBe(true);
        });

        it('should track fading state', async () => {
            mockEntityManagementService.isAdmin.mockReturnValue(of(true));
            mockSchemaService.getEntitiesForManagement.mockReturnValue(of(mockEntities));

            fixture = TestBed.createComponent(EntityManagementPage);
            component = fixture.componentInstance;
            fixture.detectChanges();

            await advanceTime(100);
            expect(component.isFading('Issue')).toBe(false);
            component.fadingStates().set('Issue', true);
            expect(component.isFading('Issue')).toBe(true);
        });
    });
});
