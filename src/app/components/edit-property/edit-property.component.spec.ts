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
import { FormGroup, FormControl, ReactiveFormsModule, Validators } from '@angular/forms';
import { By } from '@angular/platform-browser';
import { provideZonelessChangeDetection } from '@angular/core';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { of, Subject } from 'rxjs';
import { EditPropertyComponent } from './edit-property.component';
import { DataService } from '../../services/data.service';
import { SchemaService } from '../../services/schema.service';
import { EntityPropertyType } from '../../interfaces/entity';
import { MOCK_PROPERTIES, createMockProperty } from '../../testing';
import { provideTranslationTesting } from '../../testing/translation-testing';
import { GeoPointMapComponent } from '../geo-point-map/geo-point-map.component';
import { settleLazyComponents } from '../../testing/lazy-components';
import { advanceTime, useFakeTimeInEachTest } from '../../testing/fake-time';
import { DimensionService, SchemaDimension } from '../../services/dimension.service';
import { FileUploadService } from '../../services/file-upload.service';

describe('EditPropertyComponent', () => {
    // Fixed real-time waits raced debounces, polling and change-detection
    // scheduling under CPU starvation; every test runs on fake time
    // (testing/fake-time.ts) and advances it instead.
    useFakeTimeInEachTest();

    let component: EditPropertyComponent;
    let fixture: ComponentFixture<EditPropertyComponent>;
    let mockDataService: any;
    let mockSchemaService: any;

    beforeEach(async () => {
        mockDataService = {
            getData: vi.fn().mockName("DataService.getData"),
            getDataPaginated: vi.fn().mockName("DataService.getDataPaginated"),
            callRpc: vi.fn().mockName("DataService.callRpc")
        };
        mockSchemaService = {
            getEntity: vi.fn().mockName("SchemaService.getEntity"),
            getPropsForList: vi.fn().mockName("SchemaService.getPropsForList"),
            getPropsForFilter: vi.fn().mockName("SchemaService.getPropsForFilter"),
            getStatusesForEntity: vi.fn().mockName("SchemaService.getStatusesForEntity"),
            getCategoriesForEntity: vi.fn().mockName("SchemaService.getCategoriesForEntity"),
            getStatusOptionsSync: vi.fn().mockName("SchemaService.getStatusOptionsSync"),
            ensureStatusOptionsLoaded: vi.fn().mockName("SchemaService.ensureStatusOptionsLoaded"),
            getCategoryOptionsSync: vi.fn().mockName("SchemaService.getCategoryOptionsSync"),
            ensureCategoryOptionsLoaded: vi.fn().mockName("SchemaService.ensureCategoryOptionsLoaded")
        };

        // Default return values to prevent unhandled calls
        mockDataService.getDataPaginated.mockReturnValue(of({ data: [], totalCount: 0 }));
        mockSchemaService.getStatusesForEntity.mockReturnValue(of([]));
        mockSchemaService.getCategoriesForEntity.mockReturnValue(of([]));
        mockSchemaService.getEntity.mockReturnValue(of(undefined));
        mockSchemaService.getPropsForList.mockReturnValue(of([]));
        mockSchemaService.getPropsForFilter.mockReturnValue(of([]));

        await TestBed.configureTestingModule({
            imports: [EditPropertyComponent, ReactiveFormsModule],
            providers: [
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
                provideTranslationTesting(),
                { provide: DataService, useValue: mockDataService },
                { provide: SchemaService, useValue: mockSchemaService }
            ]
        })
            .compileComponents();

        fixture = TestBed.createComponent(EditPropertyComponent);
        component = fixture.componentInstance;
    });

    // Let lazy-loaded children (maps, editor, Blockly) finish initializing
    // before teardown so nothing outlives this spec file (testing/lazy-components.ts).
    afterEach(async () => {
        await settleLazyComponents(fixture);
    });

    it('should create', () => {
        expect(component).toBeTruthy();
    });

    describe('TextShort Type', () => {
        it('should render text input', () => {
            const formGroup = new FormGroup({
                name: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="text"]'));
            expect(input).toBeTruthy();
            expect(input.nativeElement.id).toBe('name');
        });

        it('should bind form control to input', () => {
            const formGroup = new FormGroup({
                name: new FormControl('Initial Value')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="text"]')).nativeElement;
            expect(input.value).toBe('Initial Value');
        });
    });

    describe('Accessibility (WCAG plumbing — Batch 4)', () => {
        it('should set aria-required when the property is required', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                column_name: 'name', display_name: 'Name', is_nullable: false,
                type: EntityPropertyType.TextShort
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="text"]')).nativeElement;
            expect(input.getAttribute('aria-required')).toBe('true');
        });

        it('should not set aria-required for a nullable, non-validated property', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="text"]')).nativeElement;
            expect(input.getAttribute('aria-required')).toBeNull();
        });

        it('should set aria-invalid and associate the error block only once the control is invalid and touched', () => {
            const formGroup = new FormGroup({ name: new FormControl('', Validators.required) });
            fixture.componentRef.setInput('property', createMockProperty({
                column_name: 'name', display_name: 'Name', is_nullable: false,
                type: EntityPropertyType.TextShort
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="text"]')).nativeElement;
            // Pristine/untouched: no invalid noise, no error association
            expect(input.getAttribute('aria-invalid')).toBeNull();
            expect(input.getAttribute('aria-describedby')).toBeNull();

            formGroup.get('name')!.markAsTouched();
            fixture.detectChanges();

            expect(input.getAttribute('aria-invalid')).toBe('true');
            expect(input.getAttribute('aria-describedby')).toBe('name-error');
            const errorBlock = fixture.debugElement.query(By.css('#name-error'));
            expect(errorBlock).toBeTruthy();
        });

        it('should render an sr-only description and reference it via aria-describedby', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                column_name: 'name', display_name: 'Name', description: 'Enter the full name',
                type: EntityPropertyType.TextShort
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const desc = fixture.debugElement.query(By.css('#name-desc'));
            expect(desc).toBeTruthy();
            expect(desc.nativeElement.classList.contains('sr-only')).toBe(true);
            expect(desc.nativeElement.textContent.trim()).toBe('Enter the full name');

            const input = fixture.debugElement.query(By.css('input[type="text"]')).nativeElement;
            expect(input.getAttribute('aria-describedby')).toBe('name-desc');
        });

        it('should convey required on native inputs via aria-required with an aria-hidden asterisk and NO sr-only marker (avoids VO triple-announcing)', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                column_name: 'name', display_name: 'Name', is_nullable: false,
                type: EntityPropertyType.TextShort
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input#name'));
            expect(input.nativeElement.getAttribute('aria-required')).toBe('true');
            const asterisk = fixture.debugElement.query(By.css('label span[aria-hidden="true"]'));
            expect(asterisk?.nativeElement.textContent.trim()).toBe('*');
            const srOnly = fixture.debugElement.query(By.css('label .sr-only'));
            expect(srOnly).toBeNull();
        });

        it('should append the sr-only "(required)" marker for custom widgets whose control cannot carry aria-required', () => {
            const formGroup = new FormGroup({ location: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                column_name: 'location', display_name: 'Location', is_nullable: false,
                type: EntityPropertyType.GeoPoint
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const srOnly = fixture.debugElement.query(By.css('label .sr-only'));
            expect(srOnly).toBeTruthy();
            expect(srOnly.nativeElement.textContent.trim()).toBe('(required)');
        });

        it('should not render the sr-only required marker for a non-required property', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const srOnly = fixture.debugElement.query(By.css('label .sr-only'));
            expect(srOnly).toBeNull();
        });

        it('should drop the dangling label[for] and wrap custom widgets in a labelled group', () => {
            const formGroup = new FormGroup({ location: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                column_name: 'location', display_name: 'Location',
                type: EntityPropertyType.GeoPoint
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const label = fixture.debugElement.query(By.css('label'));
            expect(label.nativeElement.getAttribute('for')).toBeNull();
            const group = fixture.debugElement.query(By.css('[role="group"]'));
            expect(group).toBeTruthy();
            expect(group.nativeElement.getAttribute('aria-label')).toBe('Location');
        });
    });

    describe('RecurringTimeSlot Type', () => {
        // v0.92.0: the property-level recurring editor could not save; a RecurringTimeSlot edits as one slot.
        it('should render the time slot editor in a labelled group', () => {
            const formGroup = new FormGroup({ time_slot: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                column_name: 'time_slot', display_name: 'When',
                type: EntityPropertyType.RecurringTimeSlot
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const group = fixture.debugElement.query(By.css('[role="group"]'));
            expect(group.nativeElement.getAttribute('aria-label')).toBe('When');
            expect(group.query(By.css('app-edit-time-slot'))).toBeTruthy();
            expect(fixture.debugElement.query(By.css('app-edit-recurring-time-slot'))).toBeNull();
        });
    });

    describe('TextLong Type', () => {
        it('should render textarea', () => {
            const formGroup = new FormGroup({
                description: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textLong);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const textarea = fixture.debugElement.query(By.css('textarea'));
            expect(textarea).toBeTruthy();
            expect(textarea.nativeElement.id).toBe('description');
        });
    });

    describe('Markdown Type', () => {
        it('should render app-markdown-editor inside @defer', async () => {
            const formGroup = new FormGroup({
                body: new FormControl('# Hello')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.markdown);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            // @defer renders a skeleton placeholder initially
            const skeleton = fixture.debugElement.query(By.css('.skeleton'));
            expect(skeleton).toBeTruthy();
        });

        it('should treat Markdown as a custom widget (no label[for])', () => {
            const formGroup = new FormGroup({
                body: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.markdown);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            expect(component.isCustomWidget()).toBe(true);
        });
    });

    describe('Boolean Type', () => {
        it('should render checkbox', () => {
            const formGroup = new FormGroup({
                is_active: new FormControl(false)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.boolean);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const checkbox = fixture.debugElement.query(By.css('input[type="checkbox"]'));
            expect(checkbox).toBeTruthy();
            expect(checkbox.nativeElement.classList.contains('toggle')).toBe(true);
        });

        it('should reflect checked state from form control', () => {
            const formGroup = new FormGroup({
                is_active: new FormControl(true)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.boolean);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const checkbox = fixture.debugElement.query(By.css('input[type="checkbox"]')).nativeElement;
            expect(checkbox.checked).toBe(true);
        });

        it('should display Yes/No labels next to toggle', () => {
            const formGroup = new FormGroup({
                is_active: new FormControl(false)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.boolean);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const yesLabel = fixture.debugElement.query(By.css('.boolean-yes'));
            const noLabel = fixture.debugElement.query(By.css('.boolean-no'));
            expect(yesLabel).toBeTruthy();
            expect(noLabel).toBeTruthy();
            expect(yesLabel.nativeElement.textContent.trim()).toBe('Yes');
            expect(noLabel.nativeElement.textContent.trim()).toBe('No');
        });

        it('should show "No" as active when value is false', () => {
            const formGroup = new FormGroup({
                is_active: new FormControl(false)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.boolean);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const yesLabel = fixture.debugElement.query(By.css('.boolean-yes'));
            const noLabel = fixture.debugElement.query(By.css('.boolean-no'));
            expect(yesLabel.nativeElement.classList.contains('active')).toBe(false);
            expect(noLabel.nativeElement.classList.contains('active')).toBe(true);
        });

        it('should show "Yes" as active when value is true', () => {
            const formGroup = new FormGroup({
                is_active: new FormControl(true)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.boolean);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const yesLabel = fixture.debugElement.query(By.css('.boolean-yes'));
            const noLabel = fixture.debugElement.query(By.css('.boolean-no'));
            expect(yesLabel.nativeElement.classList.contains('active')).toBe(true);
            expect(noLabel.nativeElement.classList.contains('active')).toBe(false);
        });

        it('should toggle active label when checkbox is clicked', async () => {
            const formControl = new FormControl(false);
            const formGroup = new FormGroup({
                is_active: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.boolean);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();
            await fixture.whenStable();

            // Initially "No" should be active
            let yesLabel = fixture.debugElement.query(By.css('.boolean-yes'));
            let noLabel = fixture.debugElement.query(By.css('.boolean-no'));
            expect(noLabel.nativeElement.classList.contains('active')).toBe(true);
            expect(yesLabel.nativeElement.classList.contains('active')).toBe(false);

            // Click the checkbox to toggle
            const checkbox = fixture.debugElement.query(By.css('input[type="checkbox"]'));
            checkbox.nativeElement.click();
            fixture.detectChanges();
            await fixture.whenStable();

            // Now "Yes" should be active
            yesLabel = fixture.debugElement.query(By.css('.boolean-yes'));
            noLabel = fixture.debugElement.query(By.css('.boolean-no'));
            expect(yesLabel.nativeElement.classList.contains('active')).toBe(true);
            expect(noLabel.nativeElement.classList.contains('active')).toBe(false);
        });

        it('should toggle checkbox when clicking the label text', async () => {
            const formControl = new FormControl(false);
            const formGroup = new FormGroup({
                is_active: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.boolean);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();
            await fixture.whenStable();

            // Initial state should be false
            expect(formControl.value).toBe(false);

            // Click the label container (which wraps the toggle and text)
            const labelContainer = fixture.debugElement.query(By.css('label.cursor-pointer'));
            expect(labelContainer).toBeTruthy();

            // Click on the Yes/No label area
            const booleanLabelContainer = fixture.debugElement.query(By.css('.boolean-label-container'));
            booleanLabelContainer.nativeElement.click();
            fixture.detectChanges();
            await fixture.whenStable();

            // Value should now be true
            expect(formControl.value).toBe(true);
        });
    });

    describe('IntegerNumber Type', () => {
        it('should render number input with step=1', () => {
            const formGroup = new FormGroup({
                count: new FormControl(0)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.integer);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="number"]'));
            expect(input).toBeTruthy();
            expect(input.nativeElement.getAttribute('step')).toBe('1');
        });
    });

    describe('Money Type', () => {
        it('should render currency input', () => {
            const formGroup = new FormGroup({
                amount: new FormControl(null)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.money);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[currencyMask]'));
            expect(input).toBeTruthy();
        });
    });

    describe('Date Type', () => {
        it('should render date input', () => {
            const formGroup = new FormGroup({
                due_date: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.date);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="date"]'));
            expect(input).toBeTruthy();
        });
    });

    describe('DateTime Type', () => {
        it('should render datetime input', () => {
            const formGroup = new FormGroup({
                created_at: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.dateTime);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="datetime-local"]'));
            expect(input).toBeTruthy();
        });
    });

    describe('DateTimeLocal Type', () => {
        it('should render datetime-local input', () => {
            const formGroup = new FormGroup({
                updated_at: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.dateTimeLocal);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="datetime-local"]'));
            expect(input).toBeTruthy();
        });
    });

    describe('ForeignKeyName Type', () => {
        it('should fetch dropdown options on init', async () => {
            const mockOptions = [
                { id: 1, display_name: 'Option 1', created_at: '', updated_at: '' },
                { id: 2, display_name: 'Option 2', created_at: '', updated_at: '' }
            ];

            mockDataService.getData.mockReturnValue(of(mockOptions as any));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.foreignKey);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(mockDataService.getData).toHaveBeenCalledWith({
                key: 'Status',
                fields: ['id:id', 'display_name'],
                orderField: 'id'
            });

            component.selectOptions$?.subscribe(options => {
                expect(options.length).toBe(2);
                expect(options[0]).toEqual({ id: 1, text: 'Option 1' });
                expect(options[1]).toEqual({ id: 2, text: 'Option 2' });
            });
        });

        it('should include null option for nullable foreign keys', async () => {
            mockDataService.getData.mockReturnValue(of([{ id: 1, display_name: 'Option', created_at: '', updated_at: '' }] as any));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                is_nullable: true
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            await advanceTime(10);
            fixture.detectChanges();

            const options = fixture.debugElement.queryAll(By.css('option'));
            expect(options[0].nativeElement.textContent).toContain('Select...');
        });

        it('should not include null option for non-nullable foreign keys', async () => {
            mockDataService.getData.mockReturnValue(of([{ id: 1, display_name: 'Option', created_at: '', updated_at: '' }] as any));

            const formGroup = new FormGroup({
                status_id: new FormControl(1)
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                is_nullable: false
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            await advanceTime(10);
            fixture.detectChanges();

            const options = fixture.debugElement.queryAll(By.css('option'));
            // Should only have data options, no "Select an Option"
            expect(options.length).toBe(1);
            expect(options[0].nativeElement.textContent).toContain('Option');
        });
    });

    describe('GeoPoint Type', () => {
        it('should render GeoPointMapComponent in edit mode', () => {
            const formGroup = new FormGroup({
                location: new FormControl(null)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.geoPoint);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const mapComponent = fixture.debugElement.query(By.directive(GeoPointMapComponent));
            expect(mapComponent).toBeTruthy();

            const mapInstance = mapComponent.componentInstance as GeoPointMapComponent;
            expect(mapInstance.mode()).toBe('edit');
            expect(mapInstance.width()).toBe('100%');
            expect(mapInstance.height()).toBe('250px');
        });

        it('should update form control when map value changes', async () => {
            const formControl = new FormControl<string | null>(null);
            const formGroup = new FormGroup({
                location: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.geoPoint);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const newValue = 'SRID=4326;POINT(-83.5 43.2)';
            component.onMapValueChange(newValue);

            // onMapValueChange uses setTimeout(0), wait for it
            await advanceTime(10);

            expect(formControl.value).toBe(newValue);
            expect(formControl.dirty).toBe(true);
        });
    });

    describe('Email Type', () => {
        it('should render email input with HTML5 email type', () => {
            const emailProp = createMockProperty({
                column_name: 'contact_email',
                display_name: 'Contact Email',
                udt_name: 'email_address',
                type: EntityPropertyType.Email
            });
            const formGroup = new FormGroup({
                contact_email: new FormControl('test@example.com')
            });
            fixture.componentRef.setInput('property', emailProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="email"]'));
            expect(input).toBeTruthy();
            expect(input.nativeElement.id).toBe('contact_email');
            expect(input.nativeElement.placeholder).toBe('user@example.com');
        });

        it('should bind form control to email input', () => {
            const emailProp = createMockProperty({
                column_name: 'contact_email',
                udt_name: 'email_address',
                type: EntityPropertyType.Email
            });
            const formGroup = new FormGroup({
                contact_email: new FormControl('john@example.com')
            });
            fixture.componentRef.setInput('property', emailProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="email"]')).nativeElement;
            expect(input.value).toBe('john@example.com');
        });
    });

    describe('Telephone Type', () => {
        it('should render tel input with masking', () => {
            const telProp = createMockProperty({
                column_name: 'contact_phone',
                display_name: 'Contact Phone',
                udt_name: 'phone_number',
                type: EntityPropertyType.Telephone
            });
            const formGroup = new FormGroup({
                contact_phone: new FormControl('5551234567')
            });
            fixture.componentRef.setInput('property', telProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const input = fixture.debugElement.query(By.css('input[type="tel"]'));
            expect(input).toBeTruthy();
            expect(input.nativeElement.id).toBe('contact_phone');
            expect(input.nativeElement.getAttribute('maxlength')).toBe('14');
            expect(input.nativeElement.placeholder).toBe('(555) 123-4567');
        });

        describe('getFormattedPhone()', () => {
            it('should format empty string', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formGroup = new FormGroup({
                    contact_phone: new FormControl('')
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                expect(component.getFormattedPhone('contact_phone')).toBe('');
            });

            it('should format 1-3 digits with opening parenthesis', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formGroup = new FormGroup({
                    contact_phone: new FormControl('5')
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                expect(component.getFormattedPhone('contact_phone')).toBe('(5');
            });

            it('should format 4-6 digits with closing parenthesis and space', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formGroup = new FormGroup({
                    contact_phone: new FormControl('5551')
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                expect(component.getFormattedPhone('contact_phone')).toBe('(555) 1');
            });

            it('should format 7-10 digits with dash', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formGroup = new FormGroup({
                    contact_phone: new FormControl('5551234567')
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                expect(component.getFormattedPhone('contact_phone')).toBe('(555) 123-4567');
            });

            it('should truncate beyond 10 digits', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formGroup = new FormGroup({
                    contact_phone: new FormControl('55512345678901')
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                expect(component.getFormattedPhone('contact_phone')).toBe('(555) 123-4567');
            });

            it('should handle null value', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formGroup = new FormGroup({
                    contact_phone: new FormControl(null)
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                expect(component.getFormattedPhone('contact_phone')).toBe('');
            });
        });

        describe('onPhoneInput()', () => {
            it('should strip non-digit characters and update form control', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formControl = new FormControl('');
                const formGroup = new FormGroup({
                    contact_phone: formControl
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();
                fixture.detectChanges();

                const input = fixture.debugElement.query(By.css('input[type="tel"]')).nativeElement as HTMLInputElement;

                // Simulate typing "(555) 123-4567"
                input.value = '(555) 123-4567';
                input.setSelectionRange(14, 14); // Cursor at end
                const event = new Event('input', { bubbles: true });
                Object.defineProperty(event, 'target', { value: input, writable: false });

                component.onPhoneInput(event, 'contact_phone');

                // Form control should have raw digits only
                expect(formControl.value).toBe('5551234567');
                // Display should be formatted
                expect(input.value).toBe('(555) 123-4567');
            });

            it('should limit to 10 digits', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formControl = new FormControl('');
                const formGroup = new FormGroup({
                    contact_phone: formControl
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();
                fixture.detectChanges();

                const input = fixture.debugElement.query(By.css('input[type="tel"]')).nativeElement as HTMLInputElement;

                // Try to input more than 10 digits
                input.value = '123456789012345';
                const event = new Event('input', { bubbles: true });
                Object.defineProperty(event, 'target', { value: input, writable: false });

                component.onPhoneInput(event, 'contact_phone');

                // Should truncate to 10 digits
                expect(formControl.value).toBe('1234567890');
            });

            it('should handle empty input', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formControl = new FormControl('5551234567');
                const formGroup = new FormGroup({
                    contact_phone: formControl
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();
                fixture.detectChanges();

                const input = fixture.debugElement.query(By.css('input[type="tel"]')).nativeElement as HTMLInputElement;

                // Clear the input
                input.value = '';
                const event = new Event('input', { bubbles: true });
                Object.defineProperty(event, 'target', { value: input, writable: false });

                component.onPhoneInput(event, 'contact_phone');

                expect(formControl.value).toBe('');
                expect(input.value).toBe('');
            });

            it('should preserve cursor position when typing in middle', () => {
                const telProp = createMockProperty({
                    column_name: 'contact_phone',
                    udt_name: 'phone_number',
                    type: EntityPropertyType.Telephone
                });
                const formControl = new FormControl('5551234');
                const formGroup = new FormGroup({
                    contact_phone: formControl
                });
                fixture.componentRef.setInput('property', telProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();
                fixture.detectChanges();

                const input = fixture.debugElement.query(By.css('input[type="tel"]')).nativeElement as HTMLInputElement;

                // Set initial formatted value "(555) 123-4"
                input.value = '(555) 123-4';
                // User inserts a digit in middle: cursor at position 5 (after "555)")
                input.setSelectionRange(5, 5);

                // Simulate typing "9" after area code
                input.value = '(555)9 123-4';
                const event = new Event('input', { bubbles: true });
                Object.defineProperty(event, 'target', { value: input, writable: false });

                component.onPhoneInput(event, 'contact_phone');

                // Form control updated
                expect(formControl.value).toBe('55591234');
                // Cursor position restored (tests that cursor logic runs)
                expect(input.selectionStart).toBeDefined();
            });
        });
    });

    describe('Color Type', () => {
        it('should render both color picker and text input', () => {
            const colorProp = createMockProperty({
                column_name: 'color',
                display_name: 'Color',
                udt_name: 'hex_color',
                type: EntityPropertyType.Color
            });
            const formGroup = new FormGroup({
                color: new FormControl('#3b82f6')
            });
            fixture.componentRef.setInput('property', colorProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const colorInput = fixture.debugElement.query(By.css('input[type="color"]'));
            expect(colorInput).toBeTruthy();
            expect(colorInput.nativeElement.classList.contains('cursor-pointer')).toBe(true);

            const textInput = fixture.debugElement.query(By.css('input[type="text"]'));
            expect(textInput).toBeTruthy();
            expect(textInput.nativeElement.classList.contains('font-mono')).toBe(true);
            expect(textInput.nativeElement.placeholder).toBe('#3B82F6');
        });

        it('should bind both inputs to the same form control', () => {
            const colorProp = createMockProperty({
                column_name: 'color',
                udt_name: 'hex_color',
                type: EntityPropertyType.Color
            });
            const formGroup = new FormGroup({
                color: new FormControl('#ff5733')
            });
            fixture.componentRef.setInput('property', colorProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const colorInput = fixture.debugElement.query(By.css('input[type="color"]')).nativeElement;
            const textInput = fixture.debugElement.query(By.css('input[type="text"]')).nativeElement;

            expect(colorInput.value).toBe('#ff5733');
            expect(textInput.value).toBe('#ff5733');
        });

        it('should update form control when color picker changes', () => {
            const colorProp = createMockProperty({
                column_name: 'color',
                udt_name: 'hex_color',
                type: EntityPropertyType.Color
            });
            const formControl = new FormControl('#000000');
            const formGroup = new FormGroup({
                color: formControl
            });
            fixture.componentRef.setInput('property', colorProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const colorInput = fixture.debugElement.query(By.css('input[type="color"]')).nativeElement;
            colorInput.value = '#3b82f6';
            colorInput.dispatchEvent(new Event('input'));
            fixture.detectChanges();

            expect(formControl.value).toBe('#3b82f6');
        });

        it('should update form control when text input changes', () => {
            const colorProp = createMockProperty({
                column_name: 'color',
                udt_name: 'hex_color',
                type: EntityPropertyType.Color
            });
            const formControl = new FormControl('#000000');
            const formGroup = new FormGroup({
                color: formControl
            });
            fixture.componentRef.setInput('property', colorProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const textInput = fixture.debugElement.query(By.css('input[type="text"]')).nativeElement;
            textInput.value = '#FF6B6B';
            textInput.dispatchEvent(new Event('input'));
            fixture.detectChanges();

            expect(formControl.value).toBe('#FF6B6B');
        });

        it('should handle null color value', () => {
            const colorProp = createMockProperty({
                column_name: 'color',
                udt_name: 'hex_color',
                type: EntityPropertyType.Color
            });
            const formGroup = new FormGroup({
                color: new FormControl(null)
            });
            fixture.componentRef.setInput('property', colorProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const colorInput = fixture.debugElement.query(By.css('input[type="color"]'));
            const textInput = fixture.debugElement.query(By.css('input[type="text"]'));

            expect(colorInput).toBeTruthy();
            expect(textInput).toBeTruthy();
            // Both inputs should render even with null value
        });
    });

    describe('Unknown Type', () => {
        it('should not render any input for unknown types', () => {
            const formGroup = new FormGroup({
                unknown_field: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.unknown);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const inputs = fixture.debugElement.queryAll(By.css('input, select, textarea'));
            // Should only find the label, no actual input elements
            expect(inputs.length).toBe(0);
        });
    });

    describe('Label Rendering', () => {
        it('should render label with display_name', () => {
            const formGroup = new FormGroup({
                name: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const label = fixture.debugElement.query(By.css('label'));
            expect(label.nativeElement.textContent).toContain('Name');
        });

        it('should add asterisk for required (non-nullable) fields', () => {
            const formGroup = new FormGroup({
                name: new FormControl('')
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                is_nullable: false
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const label = fixture.debugElement.query(By.css('label'));
            expect(label.nativeElement.textContent).toContain('*');
        });

        it('should not add asterisk for nullable fields', () => {
            const formGroup = new FormGroup({
                name: new FormControl('')
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                is_nullable: true
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const label = fixture.debugElement.query(By.css('label'));
            expect(label.nativeElement.textContent).not.toContain('*');
        });
    });

    describe('Validation Error Display', () => {
        it('should show required error when field is touched and empty', () => {
            const formControl = new FormControl('', { validators: [] });
            const formGroup = new FormGroup({
                name: formControl
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                is_nullable: false
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            // Simulate user interaction
            formControl.markAsTouched();
            formControl.setErrors({ required: true });
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeTruthy();
            expect(errorDiv.nativeElement.textContent).toContain('This field is required');
        });

        it('should not show error when field is valid', () => {
            const formControl = new FormControl('Valid Value');
            const formGroup = new FormGroup({
                name: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeFalsy();
        });

        it('should not show error when field is invalid but not touched', () => {
            const formControl = new FormControl('');
            formControl.setErrors({ required: true });
            const formGroup = new FormGroup({
                name: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeFalsy();
        });

        it('should show error when field is dirty and invalid', () => {
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                name: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            // Mark as dirty and set errors after initialization
            formControl.markAsDirty();
            formControl.setErrors({ required: true });
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeTruthy();
        });

        it('should show default error message when validation_rules is empty array', () => {
            // This tests the critical bug fix: empty arrays [] are truthy in JS
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                name: formControl
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: [] // Empty array - the bug case
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            formControl.markAsTouched();
            formControl.setErrors({ required: true });
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeTruthy();
            expect(errorDiv.nativeElement.textContent).toContain('This field is required');
        });

        it('should show custom message when validation_rules has matching rule', () => {
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                name: formControl
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: [
                    { type: 'required', message: 'Please enter your name' }
                ]
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            formControl.markAsTouched();
            formControl.setErrors({ required: true });
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeTruthy();
            expect(errorDiv.nativeElement.textContent).toContain('Please enter your name');
        });

        it('should show default message when validation_rules has no matching rule type', () => {
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                name: formControl
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: [
                    { type: 'minLength', value: '5', message: 'Too short' } // Different rule type
                ]
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            formControl.markAsTouched();
            formControl.setErrors({ required: true }); // required error, but only minLength rule
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeTruthy();
            expect(errorDiv.nativeElement.textContent).toContain('This field is required');
        });

        it('should show min error with custom message', () => {
            const formControl = new FormControl(0);
            const formGroup = new FormGroup({
                count: formControl
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.integer,
                validation_rules: [
                    { type: 'min', value: '1', message: 'Must have at least 1 item' }
                ]
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            formControl.markAsTouched();
            formControl.setErrors({ min: { min: 1, actual: 0 } });
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeTruthy();
            expect(errorDiv.nativeElement.textContent).toContain('Must have at least 1 item');
        });

        it('should show default min error when validation_rules is empty', () => {
            const formControl = new FormControl(0);
            const formGroup = new FormGroup({
                count: formControl
            });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.integer,
                validation_rules: []
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            formControl.markAsTouched();
            formControl.setErrors({ min: { min: 5, actual: 0 } });
            fixture.detectChanges();

            const errorDiv = fixture.debugElement.query(By.css('.text-error'));
            expect(errorDiv).toBeTruthy();
            expect(errorDiv.nativeElement.textContent).toContain('Minimum value: 5');
        });
    });

    describe('getValidationMessage()', () => {
        it('should return null when validation_rules is undefined', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: undefined
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.getValidationMessage('required')).toBeNull();
        });

        it('should return null when validation_rules is empty array', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: []
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.getValidationMessage('required')).toBeNull();
        });

        it('should return null when rule type not found', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: [
                    { type: 'minLength', value: '5', message: 'Too short' }
                ]
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.getValidationMessage('required')).toBeNull();
        });

        it('should return message when rule type found', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: [
                    { type: 'required', message: 'This field is mandatory' }
                ]
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.getValidationMessage('required')).toBe('This field is mandatory');
        });

        it('should return null when rule has empty message', () => {
            const formGroup = new FormGroup({ name: new FormControl('') });
            fixture.componentRef.setInput('property', createMockProperty({
                ...MOCK_PROPERTIES.textShort,
                validation_rules: [
                    { type: 'required', value: 'true', message: '' } // Empty message
                ]
            }));
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.getValidationMessage('required')).toBeNull();
        });
    });

    describe('isControlInvalidAndTouched()', () => {
        it('should return false when control is valid', () => {
            const formGroup = new FormGroup({
                name: new FormControl('valid value')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.isControlInvalidAndTouched('name')).toBe(false);
        });

        it('should return false when control is invalid but not touched', () => {
            const formControl = new FormControl('');
            formControl.setErrors({ required: true });
            const formGroup = new FormGroup({ name: formControl });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.isControlInvalidAndTouched('name')).toBe(false);
        });

        it('should return true when control is invalid and touched', () => {
            const formControl = new FormControl('');
            formControl.setErrors({ required: true });
            formControl.markAsTouched();
            const formGroup = new FormGroup({ name: formControl });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.isControlInvalidAndTouched('name')).toBe(true);
        });
    });

    describe('onPhoneBlur()', () => {
        it('should mark phone control as touched', () => {
            const telProp = createMockProperty({
                column_name: 'contact_phone',
                udt_name: 'phone_number',
                type: EntityPropertyType.Telephone
            });
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                contact_phone: formControl
            });
            fixture.componentRef.setInput('property', telProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            expect(formControl.touched).toBe(false);

            component.onPhoneBlur('contact_phone');

            expect(formControl.touched).toBe(true);
        });
    });

    describe('Telephone validation highlighting', () => {
        it('should have blur event handler wired up to call onPhoneBlur', () => {
            const telProp = createMockProperty({
                column_name: 'contact_phone',
                udt_name: 'phone_number',
                type: EntityPropertyType.Telephone
            });
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                contact_phone: formControl
            });
            fixture.componentRef.setInput('property', telProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            vi.spyOn(component, 'onPhoneBlur').mockReturnValue(undefined);

            const input = fixture.debugElement.query(By.css('input[type="tel"]'));
            input.triggerEventHandler('blur', {});

            expect(component.onPhoneBlur).toHaveBeenCalledWith('contact_phone');
        });

        it('should have class bindings for validation state', () => {
            const telProp = createMockProperty({
                column_name: 'contact_phone',
                udt_name: 'phone_number',
                type: EntityPropertyType.Telephone
            });
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                contact_phone: formControl
            });
            fixture.componentRef.setInput('property', telProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            // Verify the input element exists and has our manual class binding attributes
            const input = fixture.debugElement.query(By.css('input[type="tel"]'));
            expect(input).toBeTruthy();
            // The class bindings are driven by form control state,
            // which we test via isControlInvalidAndTouched() helper
        });
    });

    describe('Status validation styling helpers', () => {
        it('isControlInvalidAndTouched should be used by status select for conditional styling', () => {
            // Verify the helper returns correct values that would be used by the status select
            const statusProp = createMockProperty({
                column_name: 'status_id',
                type: EntityPropertyType.Status,
                status_entity_type: 'test_status'
            });

            // Test 1: Invalid and touched should return true (skip color styling)
            const formControlInvalid = new FormControl(null);
            formControlInvalid.setErrors({ required: true });
            formControlInvalid.markAsTouched();
            const formGroupInvalid = new FormGroup({ status_id: formControlInvalid });
            fixture.componentRef.setInput('property', statusProp);
            fixture.componentRef.setInput('formGroup', formGroupInvalid);
            component.ngOnInit();

            expect(component.isControlInvalidAndTouched('status_id')).toBe(true);

            // Test 2: Valid should return false (apply color styling)
            const formControlValid = new FormControl(1);
            const formGroupValid = new FormGroup({ status_id: formControlValid });
            fixture.componentRef.setInput('formGroup', formGroupValid);

            expect(component.isControlInvalidAndTouched('status_id')).toBe(false);
        });
    });

    describe('Component Initialization', () => {
        it('should set propType from property type on init', () => {
            const formGroup = new FormGroup({
                name: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.propType()).toBe(EntityPropertyType.TextShort);
        });

        it('should not call getData for non-ForeignKey types', () => {
            const formGroup = new FormGroup({
                name: new FormControl('')
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.textShort);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(mockDataService.getData).not.toHaveBeenCalled();
        });
    });

    describe('onMapValueChange()', () => {
        it('should update form control value and mark as dirty', async () => {
            const formControl = new FormControl('');
            const formGroup = new FormGroup({
                location: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.geoPoint);
            fixture.componentRef.setInput('formGroup', formGroup);

            const newValue = 'SRID=4326;POINT(-80.5 40.2)';
            component.onMapValueChange(newValue);

            await advanceTime(10);

            expect(formControl.value).toBe(newValue);
            expect(formControl.dirty).toBe(true);
        });

        it('should handle empty string value from map', async () => {
            const formControl = new FormControl('initial value');
            const formGroup = new FormGroup({
                location: formControl
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.geoPoint);
            fixture.componentRef.setInput('formGroup', formGroup);

            component.onMapValueChange('');

            await advanceTime(10);

            expect(formControl.value).toBe('');
        });
    });

    describe('Label and Tooltip Display', () => {
        it('should display property label', () => {
            const mockProperty = createMockProperty({
                column_name: 'test_field',
                display_name: 'Test Field'
            });

            const formGroup = new FormGroup({ test_field: new FormControl('') });
            fixture.componentRef.setInput('property', mockProperty);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.detectChanges();

            const label = fixture.nativeElement.querySelector('label span');
            expect(label.textContent).toContain('Test Field');
        });

        // Issue #130: the (?) is a help toggletip, a button that shows the description in the page
        it('should show a help button for the description when it exists', () => {
            const mockProperty = createMockProperty({
                column_name: 'test',
                description: 'This is a helpful description'
            });

            const formGroup = new FormGroup({ test: new FormControl('') });
            fixture.componentRef.setInput('property', mockProperty);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.detectChanges();

            const button = fixture.nativeElement.querySelector('app-help-toggletip button') as HTMLButtonElement;
            expect(button).toBeTruthy();
            expect(button.getAttribute('aria-expanded')).toBe('false');
            const panel = fixture.nativeElement.querySelector('#' + button.getAttribute('aria-controls')) as HTMLElement;
            expect(panel.hidden).toBe(true);
            expect(panel.textContent!.trim()).toBe('This is a helpful description');

            button.click();
            fixture.detectChanges();
            expect(button.getAttribute('aria-expanded')).toBe('true');
            expect(panel.hidden).toBe(false);
        });

        it('should not show a help button when description is null', () => {
            const mockProperty = createMockProperty({
                column_name: 'test',
                description: undefined
            });

            const formGroup = new FormGroup({ test: new FormControl('') });
            fixture.componentRef.setInput('property', mockProperty);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.detectChanges();

            expect(fixture.nativeElement.querySelector('app-help-toggletip')).toBeFalsy();
        });

        it('should use font-semibold for label', () => {
            const mockProperty = createMockProperty({ column_name: 'test' });

            const formGroup = new FormGroup({ test: new FormControl('') });
            fixture.componentRef.setInput('property', mockProperty);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.detectChanges();

            const labelSpan = fixture.nativeElement.querySelector('label span');
            expect(labelSpan.classList.contains('font-semibold')).toBe(true);
        });
    });

    describe('Status Type', () => {
        const mockStatusOptions = [
            { id: 1, text: 'Pending', color: '#F59E0B' },
            { id: 2, text: 'Approved', color: '#22C55E' },
            { id: 3, text: 'Denied', color: '#EF4444' },
            { id: 4, text: 'No Color', color: null }
        ];

        beforeEach(() => {
            // Mock callRpc for Status type tests
            mockDataService.callRpc.mockReturnValue(of([
                { id: 1, display_name: 'Pending', color: '#F59E0B' },
                { id: 2, display_name: 'Approved', color: '#22C55E' },
                { id: 3, display_name: 'Denied', color: '#EF4444' },
                { id: 4, display_name: 'No Color', color: null }
            ]));
        });

        describe('getSelectedStatusColor()', () => {
            it('should return color of selected status', () => {
                const statusProp = createMockProperty({
                    column_name: 'status_id',
                    type: EntityPropertyType.Status,
                    status_entity_type: 'test_status'
                });
                const formGroup = new FormGroup({
                    status_id: new FormControl(2) // Approved
                });
                fixture.componentRef.setInput('property', statusProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedStatusColor(mockStatusOptions);
                expect(color).toBe('#22C55E');
            });

            it('should return null when no status selected', () => {
                const statusProp = createMockProperty({
                    column_name: 'status_id',
                    type: EntityPropertyType.Status,
                    status_entity_type: 'test_status'
                });
                const formGroup = new FormGroup({
                    status_id: new FormControl(null)
                });
                fixture.componentRef.setInput('property', statusProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedStatusColor(mockStatusOptions);
                expect(color).toBeNull();
            });

            it('should return null when selected status has no color', () => {
                const statusProp = createMockProperty({
                    column_name: 'status_id',
                    type: EntityPropertyType.Status,
                    status_entity_type: 'test_status'
                });
                const formGroup = new FormGroup({
                    status_id: new FormControl(4) // No Color status
                });
                fixture.componentRef.setInput('property', statusProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedStatusColor(mockStatusOptions);
                expect(color).toBeNull();
            });

            it('should handle string status_id (from select element)', () => {
                const statusProp = createMockProperty({
                    column_name: 'status_id',
                    type: EntityPropertyType.Status,
                    status_entity_type: 'test_status'
                });
                const formGroup = new FormGroup({
                    status_id: new FormControl('1') // String value from select
                });
                fixture.componentRef.setInput('property', statusProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedStatusColor(mockStatusOptions);
                expect(color).toBe('#F59E0B');
            });
        });

        describe('getSelectedStatusBackgroundColor()', () => {
            it('should return rgba color with 15% opacity', () => {
                const statusProp = createMockProperty({
                    column_name: 'status_id',
                    type: EntityPropertyType.Status,
                    status_entity_type: 'test_status'
                });
                const formGroup = new FormGroup({
                    status_id: new FormControl(1) // Pending - #F59E0B
                });
                fixture.componentRef.setInput('property', statusProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const bgColor = component.getSelectedStatusBackgroundColor(mockStatusOptions);
                // #F59E0B = rgb(245, 158, 11)
                expect(bgColor).toBe('rgba(245, 158, 11, 0.15)');
            });

            it('should return null when no status selected', () => {
                const statusProp = createMockProperty({
                    column_name: 'status_id',
                    type: EntityPropertyType.Status,
                    status_entity_type: 'test_status'
                });
                const formGroup = new FormGroup({
                    status_id: new FormControl(null)
                });
                fixture.componentRef.setInput('property', statusProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const bgColor = component.getSelectedStatusBackgroundColor(mockStatusOptions);
                expect(bgColor).toBeNull();
            });

            it('should correctly convert different hex colors', () => {
                const statusProp = createMockProperty({
                    column_name: 'status_id',
                    type: EntityPropertyType.Status,
                    status_entity_type: 'test_status'
                });
                const formGroup = new FormGroup({
                    status_id: new FormControl(2) // Approved - #22C55E
                });
                fixture.componentRef.setInput('property', statusProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const bgColor = component.getSelectedStatusBackgroundColor(mockStatusOptions);
                // #22C55E = rgb(34, 197, 94)
                expect(bgColor).toBe('rgba(34, 197, 94, 0.15)');
            });
        });
    });

    describe('Category (Rich Enum)', () => {
        const mockCategoryOptions = [
            { id: 1, text: 'Clock In', color: '#22C55E' },
            { id: 2, text: 'Clock Out', color: '#6B7280' },
            { id: 3, text: 'No Color', color: null }
        ];

        beforeEach(() => {
            mockDataService.callRpc.mockReturnValue(of([
                { id: 1, display_name: 'Clock In', color: '#22C55E' },
                { id: 2, display_name: 'Clock Out', color: '#6B7280' },
                { id: 3, display_name: 'No Color', color: null }
            ]));
        });

        describe('getSelectedCategoryColor()', () => {
            it('should return color of selected category', () => {
                const categoryProp = createMockProperty({
                    column_name: 'entry_type_id',
                    type: EntityPropertyType.Category,
                    category_entity_type: 'time_entry'
                });
                const formGroup = new FormGroup({
                    entry_type_id: new FormControl(1) // Clock In
                });
                fixture.componentRef.setInput('property', categoryProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedCategoryColor(mockCategoryOptions);
                expect(color).toBe('#22C55E');
            });

            it('should return null when no category selected', () => {
                const categoryProp = createMockProperty({
                    column_name: 'entry_type_id',
                    type: EntityPropertyType.Category,
                    category_entity_type: 'time_entry'
                });
                const formGroup = new FormGroup({
                    entry_type_id: new FormControl(null)
                });
                fixture.componentRef.setInput('property', categoryProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedCategoryColor(mockCategoryOptions);
                expect(color).toBeNull();
            });

            it('should return null when selected category has no color', () => {
                const categoryProp = createMockProperty({
                    column_name: 'entry_type_id',
                    type: EntityPropertyType.Category,
                    category_entity_type: 'time_entry'
                });
                const formGroup = new FormGroup({
                    entry_type_id: new FormControl(3) // No Color category
                });
                fixture.componentRef.setInput('property', categoryProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedCategoryColor(mockCategoryOptions);
                expect(color).toBeNull();
            });

            it('should handle string category_id (from select element)', () => {
                const categoryProp = createMockProperty({
                    column_name: 'entry_type_id',
                    type: EntityPropertyType.Category,
                    category_entity_type: 'time_entry'
                });
                const formGroup = new FormGroup({
                    entry_type_id: new FormControl('2') // String value from select
                });
                fixture.componentRef.setInput('property', categoryProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const color = component.getSelectedCategoryColor(mockCategoryOptions);
                expect(color).toBe('#6B7280');
            });
        });

        describe('getSelectedCategoryBackgroundColor()', () => {
            it('should return rgba color with 15% opacity', () => {
                const categoryProp = createMockProperty({
                    column_name: 'entry_type_id',
                    type: EntityPropertyType.Category,
                    category_entity_type: 'time_entry'
                });
                const formGroup = new FormGroup({
                    entry_type_id: new FormControl(1) // Clock In - #22C55E
                });
                fixture.componentRef.setInput('property', categoryProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const bgColor = component.getSelectedCategoryBackgroundColor(mockCategoryOptions);
                // #22C55E = rgb(34, 197, 94)
                expect(bgColor).toBe('rgba(34, 197, 94, 0.15)');
            });

            it('should return null when no category selected', () => {
                const categoryProp = createMockProperty({
                    column_name: 'entry_type_id',
                    type: EntityPropertyType.Category,
                    category_entity_type: 'time_entry'
                });
                const formGroup = new FormGroup({
                    entry_type_id: new FormControl(null)
                });
                fixture.componentRef.setInput('property', categoryProp);
                fixture.componentRef.setInput('formGroup', formGroup);
                component.ngOnInit();

                const bgColor = component.getSelectedCategoryBackgroundColor(mockCategoryOptions);
                expect(bgColor).toBeNull();
            });
        });
    });

    describe('Options Source RPC (v0.44.0)', () => {
        const mockRpcOptions = [
            { id: 10, display_name: 'Approved Borrower A' },
            { id: 20, display_name: 'Approved Borrower B' }
        ];

        it('should call callRpc instead of getData when options_source_rpc is set', async () => {
            mockDataService.callRpc.mockReturnValue(of(mockRpcOptions));

            const fkPropWithRpc = createMockProperty({
                column_name: 'borrower_id',
                display_name: 'Borrower',
                data_type: 'integer',
                udt_name: 'int4',
                join_schema: 'public',
                join_table: 'borrowers',
                join_column: 'id',
                type: EntityPropertyType.ForeignKeyName,
                options_source_rpc: 'get_eligible_borrowers'
            });

            const formGroup = new FormGroup({
                borrower_id: new FormControl(null)
            });

            fixture.componentRef.setInput('property', fkPropWithRpc);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', '42');
            component.ngOnInit();

            expect(mockDataService.callRpc).toHaveBeenCalledWith('get_eligible_borrowers', {
                p_id: '42',
                p_depends_on: {}
            });
            expect(mockDataService.getData).not.toHaveBeenCalled();

            // Signal-driven: options are set synchronously after callRpc completes
            expect(component.rpcSelectOptions().length).toBe(2);
            expect(component.rpcSelectOptions()[0]).toEqual({ id: 10, text: 'Approved Borrower A' });
            expect(component.useRpcOptions()).toBe(true);
        });

        it('should pass p_id=null on Create pages (empty entityId)', async () => {
            mockDataService.callRpc.mockReturnValue(of(mockRpcOptions));

            const fkPropWithRpc = createMockProperty({
                column_name: 'borrower_id',
                display_name: 'Borrower',
                data_type: 'integer',
                udt_name: 'int4',
                join_schema: 'public',
                join_table: 'borrowers',
                join_column: 'id',
                type: EntityPropertyType.ForeignKeyName,
                options_source_rpc: 'get_eligible_borrowers'
            });

            const formGroup = new FormGroup({
                borrower_id: new FormControl(null)
            });

            fixture.componentRef.setInput('property', fkPropWithRpc);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', ''); // Create page
            component.ngOnInit();

            expect(mockDataService.callRpc).toHaveBeenCalledWith('get_eligible_borrowers', {
                p_id: null, // Empty string → null
                p_depends_on: {}
            });

            expect(component.rpcSelectOptions().length).toBe(2);
        });

        it('should re-call RPC when a dependency field changes', async () => {
            mockDataService.callRpc.mockReturnValue(of(mockRpcOptions));

            const cascadingProp = createMockProperty({
                column_name: 'tool_type_id',
                display_name: 'Tool Type',
                data_type: 'integer',
                udt_name: 'int4',
                join_schema: 'public',
                join_table: 'tool_types',
                join_column: 'id',
                type: EntityPropertyType.ForeignKeyName,
                options_source_rpc: 'get_tool_types_by_category',
                depends_on_columns: ['category_id']
            });

            const formGroup = new FormGroup({
                category_id: new FormControl<number | null>(null),
                tool_type_id: new FormControl<number | null>(null)
            });

            fixture.componentRef.setInput('property', cascadingProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', '42');
            component.ngOnInit();
            fixture.detectChanges();

            // Reset spy after init to isolate dependency change calls
            mockDataService.callRpc.mockClear();

            // Change dependency value
            formGroup.get('category_id')?.setValue(5);

            // Wait past debounce (300ms)
            await advanceTime(400);
            expect(mockDataService.callRpc).toHaveBeenCalled();
            expect(mockDataService.callRpc).toHaveBeenCalledWith('get_tool_types_by_category', {
                p_id: '42',
                p_depends_on: { category_id: 5 }
            });
        });

        it('should debounce rapid dependency changes (300ms)', async () => {
            mockDataService.callRpc.mockReturnValue(of(mockRpcOptions));

            const cascadingProp = createMockProperty({
                column_name: 'tool_type_id',
                display_name: 'Tool Type',
                data_type: 'integer',
                udt_name: 'int4',
                join_schema: 'public',
                join_table: 'tool_types',
                join_column: 'id',
                type: EntityPropertyType.ForeignKeyName,
                options_source_rpc: 'get_tool_types_by_category',
                depends_on_columns: ['category_id']
            });

            const formGroup = new FormGroup({
                category_id: new FormControl<number | null>(null),
                tool_type_id: new FormControl<number | null>(null)
            });

            fixture.componentRef.setInput('property', cascadingProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', '42');
            component.ngOnInit();
            fixture.detectChanges();

            // Reset spy after init to isolate dependency change calls
            mockDataService.callRpc.mockClear();

            // Rapid changes within debounce window
            formGroup.get('category_id')?.setValue(1);
            await advanceTime(50);
            formGroup.get('category_id')?.setValue(2);
            await advanceTime(100);
            formGroup.get('category_id')?.setValue(3);

            // Wait past debounce from last change — only the final value should trigger a call
            await advanceTime(500);
            // The debounced callback fires loadOptionsFromRpc once.
            // The underlying callRpc may be invoked multiple times due to async pipe re-subscription,
            // but the most recent call should contain the final dependency value.
            const lastCallArgs = vi.mocked(mockDataService.callRpc).mock.lastCall!;
            expect(lastCallArgs[1]['p_depends_on']['category_id']).toBe(3);
        });

        it('should clear selection when dependency change removes current value from options', async () => {
            const filteredOptions = [
                { id: 10, display_name: 'Only Available Option' }
            ];
            mockDataService.callRpc.mockReturnValue(of(filteredOptions));

            const fkPropWithRpc = createMockProperty({
                column_name: 'borrower_id',
                display_name: 'Borrower',
                data_type: 'integer',
                udt_name: 'int4',
                join_schema: 'public',
                join_table: 'borrowers',
                join_column: 'id',
                type: EntityPropertyType.ForeignKeyName,
                options_source_rpc: 'get_eligible_borrowers'
            });

            const formGroup = new FormGroup({
                borrower_id: new FormControl(99) // Value not in filtered options
            });

            fixture.componentRef.setInput('property', fkPropWithRpc);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', '42');
            component.ngOnInit();

            // Signal-driven: invalidation happens synchronously after callRpc completes
            // Value 99 is not in the options, should be cleared
            expect(formGroup.get('borrower_id')?.value).toBeNull();
            expect(formGroup.get('borrower_id')?.touched).toBe(true);
        });

        it('should NOT clear selection when FK search modal is used and value not in RPC options', async () => {
            const filteredOptions = [
                { id: 10, display_name: 'Only Available Option' }
            ];
            mockDataService.callRpc.mockReturnValue(of(filteredOptions));
            // resolveDisplayName calls getData to look up the display name for the current value
            mockDataService.getData.mockReturnValue(of([{ id: 99, display_name: 'Saved Borrower' }] as any));

            const fkPropWithModal = createMockProperty({
                column_name: 'borrower_id',
                display_name: 'Borrower',
                data_type: 'integer',
                udt_name: 'int4',
                join_schema: 'public',
                join_table: 'borrowers',
                join_column: 'id',
                type: EntityPropertyType.ForeignKeyName,
                options_source_rpc: 'get_eligible_borrowers',
                fk_search_modal: true
            });

            const formGroup = new FormGroup({
                borrower_id: new FormControl(99) // Value not in filtered options
            });

            fixture.componentRef.setInput('property', fkPropWithModal);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', '42');
            component.ngOnInit();

            // Value 99 is NOT in options, but FK search modal means we should NOT invalidate
            expect(formGroup.get('borrower_id')?.value).toBe(99);
            expect(formGroup.get('borrower_id')?.touched).toBeFalsy();
        });

        it('should call getData when options_source_rpc is not set (existing behavior)', async () => {
            const mockOptions = [
                { id: 1, display_name: 'Option 1', created_at: '', updated_at: '' },
                { id: 2, display_name: 'Option 2', created_at: '', updated_at: '' }
            ];
            mockDataService.getData.mockReturnValue(of(mockOptions as any));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.foreignKey);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(mockDataService.getData).toHaveBeenCalled();
            expect(mockDataService.callRpc).not.toHaveBeenCalled();

            component.selectOptions$?.subscribe(options => {
                expect(options.length).toBe(2);
            });
        });
    });

    describe('FK Search Modal (v0.45.0)', () => {
        const fkSearchProp = createMockProperty({
            ...MOCK_PROPERTIES.foreignKey,
            fk_search_modal: true,
            is_nullable: true
        });

        it('should render button (not select) when fk_search_modal is true', async () => {
            mockDataService.getData.mockReturnValue(of([{ id: 1, display_name: 'Test', created_at: '', updated_at: '' }] as any));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            await advanceTime(10);
            fixture.detectChanges();

            const button = fixture.debugElement.query(By.css('button.btn-outline'));
            expect(button).toBeTruthy();
            expect(button.nativeElement.textContent).toContain('Select...');

            // Should NOT render <select>
            const select = fixture.debugElement.query(By.css('select'));
            expect(select).toBeFalsy();
        });

        it('should show display name on button when value is set', async () => {
            mockDataService.getData.mockReturnValue(of([{ id: 1, display_name: 'Open Status', created_at: '', updated_at: '' }] as any));

            const formGroup = new FormGroup({
                status_id: new FormControl(1)
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            await advanceTime(50);
            fixture.detectChanges();

            const button = fixture.debugElement.query(By.css('button.btn-outline'));
            expect(button.nativeElement.textContent).toContain('Open Status');
        });

        it('should show search icon in button', () => {
            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const icon = fixture.debugElement.query(By.css('button.btn-outline .material-symbols-outlined'));
            expect(icon).toBeTruthy();
            expect(icon.nativeElement.textContent.trim()).toBe('search');
        });

        it('should open modal on button click', () => {
            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            expect(component.showFkSearchModal()).toBe(false);

            const button = fixture.debugElement.query(By.css('button.btn-outline'));
            button.nativeElement.click();
            fixture.detectChanges();

            expect(component.showFkSearchModal()).toBe(true);
        });

        it('should update form on confirmed event', () => {
            const formControl = new FormControl<number | null>(null);
            const formGroup = new FormGroup({
                status_id: formControl
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            component.showFkSearchModal.set(true);

            component.onFkSearchConfirm({ id: 5, displayName: 'Selected Item' });

            expect(formControl.value).toBe(5);
            expect(formControl.dirty).toBe(true);
            expect(component.selectedDisplayName()).toBe('Selected Item');
            expect(component.showFkSearchModal()).toBe(false);
        });

        it('should not update form on closed event (cancel)', () => {
            mockDataService.getData.mockReturnValue(of([{ id: 3, display_name: 'Existing', created_at: '', updated_at: '' }] as any));

            const formControl = new FormControl(3);
            const formGroup = new FormGroup({
                status_id: formControl
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            component.showFkSearchModal.set(true);
            fixture.detectChanges();

            // Cancel (close without confirm)
            component.showFkSearchModal.set(false);

            expect(formControl.value).toBe(3);
            expect(formControl.dirty).toBe(false);
        });

        it('should clear form value on null confirmed event', () => {
            mockDataService.getData.mockReturnValue(of([{ id: 3, display_name: 'Existing', created_at: '', updated_at: '' }] as any));

            const formControl = new FormControl(3);
            const formGroup = new FormGroup({
                status_id: formControl
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            component.onFkSearchConfirm(null);

            expect(formControl.value).toBeNull();
            expect(formControl.dirty).toBe(true);
            expect(component.selectedDisplayName()).toBe('');
        });

        it('should pass rpcSelectOptions to modal when RPC configured', () => {
            const fkSearchRpcProp = createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                fk_search_modal: true,
                options_source_rpc: 'get_eligible_options'
            });

            mockDataService.callRpc.mockReturnValue(of([
                { id: 10, display_name: 'RPC Option A' },
                { id: 20, display_name: 'RPC Option B' }
            ]));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkSearchRpcProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            expect(component.useFkSearchModal()).toBe(true);
            expect(component.useRpcOptions()).toBe(true);
            expect(component.rpcSelectOptions().length).toBe(2);
        });

        it('should pass null rpcOptions when no RPC configured', () => {
            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkSearchProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.useFkSearchModal()).toBe(true);
            expect(component.useRpcOptions()).toBe(false);
        });

        it('should not use search modal when fk_search_modal is false', () => {
            const regularFkProp = createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                fk_search_modal: false
            });
            mockDataService.getData.mockReturnValue(of([]));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', regularFkProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.useFkSearchModal()).toBe(false);
        });

        it('should not use search modal when fk_search_modal is undefined', () => {
            mockDataService.getData.mockReturnValue(of([]));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.foreignKey);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.useFkSearchModal()).toBe(false);
        });
    });

    describe('Computed Column Filter (v0.53.0)', () => {
        it('should build computedFilter when options_filter_column is set with fk_search_modal', () => {
            const fkFilterProp = createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                fk_search_modal: true,
                options_filter_column: 'is_eligible'
            });

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkFilterProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            const filter = component.computedFilter();
            expect(filter).toBeTruthy();
            expect(filter!.column).toBe('is_eligible');
            expect(filter!.operator).toBe('is');
            expect(filter!.value).toBe('true');
        });

        it('should return null computedFilter when options_filter_column is not set', () => {
            const fkSearchPropNoFilter = createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                fk_search_modal: true
            });

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkSearchPropNoFilter);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.computedFilter()).toBeNull();
        });

        it('should return null computedFilter when fk_search_modal is false', () => {
            const regularFkWithFilter = createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                fk_search_modal: false,
                options_filter_column: 'is_eligible'
            });
            mockDataService.getData.mockReturnValue(of([]));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', regularFkWithFilter);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.computedFilter()).toBeNull();
        });

        it('should NOT call RPC when options_filter_column is set', () => {
            const fkFilterProp = createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                fk_search_modal: true,
                options_source_rpc: 'get_eligible_items',
                options_filter_column: 'is_eligible'
            });

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkFilterProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            // Should NOT call RPC since options_filter_column takes precedence
            expect(mockDataService.callRpc).not.toHaveBeenCalled();
            expect(component.useRpcOptions()).toBe(false);
        });

        it('should still call RPC when options_source_rpc is set without options_filter_column', () => {
            const fkRpcProp = createMockProperty({
                ...MOCK_PROPERTIES.foreignKey,
                fk_search_modal: true,
                options_source_rpc: 'get_eligible_items'
            });
            mockDataService.callRpc.mockReturnValue(of([{ id: 1, display_name: 'Item' }]));

            const formGroup = new FormGroup({
                status_id: new FormControl(null)
            });
            fixture.componentRef.setInput('property', fkRpcProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            // RPC should be called since no options_filter_column
            expect(mockDataService.callRpc).toHaveBeenCalled();
            expect(component.useRpcOptions()).toBe(true);
        });
    });

    describe('User Type Search Modal (v0.49.1)', () => {
        it('should always return true for useFkSearchModal when type is User', () => {
            const formGroup = new FormGroup({
                assigned_to: new FormControl(null)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.user);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.useFkSearchModal()).toBe(true);
        });

        it('should render search modal button (not select) for User type', async () => {
            const formGroup = new FormGroup({
                assigned_to: new FormControl(null)
            });
            fixture.componentRef.setInput('property', MOCK_PROPERTIES.user);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            await advanceTime(10);
            fixture.detectChanges();

            const button = fixture.debugElement.query(By.css('button.btn-outline'));
            expect(button).toBeTruthy();
            expect(button.nativeElement.textContent).toContain('Select...');

            // Should NOT render <select>
            const select = fixture.debugElement.query(By.css('select'));
            expect(select).toBeFalsy();
        });

        it('should not require fk_search_modal flag for User type', () => {
            // User type has no fk_search_modal flag set — should still use modal
            const userProp = createMockProperty({
                ...MOCK_PROPERTIES.user,
                fk_search_modal: false
            });
            const formGroup = new FormGroup({
                assigned_to: new FormControl(null)
            });
            fixture.componentRef.setInput('property', userProp);
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();

            expect(component.useFkSearchModal()).toBe(true);
        });
    });

    describe('Dimension Type (v0.86.0)', () => {
        const dim = (over: Partial<SchemaDimension> = {}): SchemaDimension => ({
            dimension_key: 'program', display_name: 'Program', table_schema: 'public', table_name: 'programs',
            key_column: 'id', label_column: 'display_name', parent_column: 'parent_id', active_column: 'is_active',
            external_id_column: null, default_value_id: null, hide_when_single: true, sort_order: 0, ...over,
        });
        const rows = [
            { id: 1, label: 'General', parent_id: null, active: true },
            { id: 2, label: 'Youth', parent_id: 1, active: true },
            { id: 3, label: 'Teens', parent_id: 2, active: true },
            { id: 4, label: 'Retired', parent_id: null, active: false },
        ];
        const dimensionProp = (over = {}) => createMockProperty({
            table_name: 'enrollments', column_name: 'program_id', display_name: 'Program',
            type: EntityPropertyType.Dimension, udt_name: 'int8', join_table: 'programs', join_column: 'id',
            join_schema: 'public', is_nullable: true, ...over,
        });
        const setup = (d: SchemaDimension | undefined, r = rows, value: number | null = null, prop = dimensionProp(), entityId = '') => {
            const dims = TestBed.inject(DimensionService);
            vi.spyOn(dims, 'getDimensionFor').mockReturnValue(of(d));
            vi.spyOn(dims, 'getOptions').mockReturnValue(of(r));
            const formGroup = new FormGroup({ [prop.column_name]: new FormControl<number | null>(value) });
            fixture.componentRef.setInput('property', prop);
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', entityId);
            component.ngOnInit();
            fixture.detectChanges();
            return formGroup.get(prop.column_name)!;
        };

        it('renders the tree select labelled by the field, with the dimension rows', () => {
            setup(dim());
            const box = fixture.debugElement.query(By.css('app-tree-select input[role="combobox"]'));
            expect(box.nativeElement.id).toBe('program_id');
            expect(fixture.debugElement.query(By.css('label')).nativeElement.getAttribute('for')).toBe('program_id');
            expect(component.dimensionOptions()).toHaveLength(4);
        });

        it('preselects the active default on an empty control', () => {
            expect(setup(dim({ default_value_id: 2 })).value).toBe(2);
        });

        it('keeps an existing value and skips a retired default', () => {
            expect(setup(dim({ default_value_id: 2 }), rows, 3).value).toBe(3);
            expect(setup(dim({ default_value_id: 4 })).value).toBeNull();
        });

        it('hides the field and holds the only active row when hide_when_single', () => {
            const control = setup(dim(), [rows[0], rows[3]]);
            expect(component.hideSingleDimension()).toBe(true);
            expect(control.value).toBe(1);
            expect(fixture.debugElement.query(By.css('app-tree-select'))).toBeNull();
        });

        it('shows the field when hide_when_single is off, or the value is another row', () => {
            setup(dim({ hide_when_single: false }), [rows[0]]);
            expect(component.hideSingleDimension()).toBe(false);
            setup(dim(), [rows[0], rows[3]], 4);
            expect(component.hideSingleDimension()).toBe(false);
        });

        it('disables the record and its descendants when editing the dimension table\'s own parent', () => {
            setup(dim(), rows, null, dimensionProp({ table_name: 'programs', column_name: 'parent_id' }), '2');
            expect([...component.dimensionDisabledIds()].sort()).toEqual([2, 3]);
        });

        it('disables nothing for other tables or on create', () => {
            setup(dim(), rows, null, dimensionProp(), '2');
            expect(component.dimensionDisabledIds().size).toBe(0);
            setup(dim(), rows, null, dimensionProp({ table_name: 'programs', column_name: 'parent_id' }), '');
            expect(component.dimensionDisabledIds().size).toBe(0);
        });

        it('leaves an exempt column empty: no default preselected (v0.94.0)', () => {
            const exempt = dim({ default_value_id: 2, hide_when_single: false, fill_exempt_columns: ['public.enrollments.program_id'] });
            expect(setup(exempt).value).toBeNull();
            expect(component.dimensionOptions()).toHaveLength(4);
        });

        it('keeps an exempt column visible and empty with a single active row and hide_when_single (v0.94.0)', () => {
            const control = setup(dim({ fill_exempt_columns: ['public.enrollments.program_id'] }), [rows[0], rows[3]]);
            expect(component.hideSingleDimension()).toBe(false);
            expect(control.value).toBeNull();
            expect(fixture.debugElement.query(By.css('app-tree-select'))).toBeTruthy();
        });

        it('keeps an existing value in an exempt column', () => {
            expect(setup(dim({ default_value_id: 2, fill_exempt_columns: ['public.enrollments.program_id'] }), rows, 3).value).toBe(3);
        });

        it('still fills a column when another column of the dimension is exempt', () => {
            expect(setup(dim({ default_value_id: 2, hide_when_single: false, fill_exempt_columns: ['public.notes.program_id'] })).value).toBe(2);
        });

        it('renders an empty select when the dimension is not registered', () => {
            setup(undefined, []);
            expect(component.dimensionOptions()).toEqual([]);
            expect(fixture.debugElement.query(By.css('app-tree-select'))).toBeTruthy();
        });
    });
    describe('File upload on a Create page (issue #141)', () => {
        const fileProp = () => createMockProperty({ column_name: 'photo', display_name: 'Photo', type: EntityPropertyType.FileImage, udt_name: 'uuid', data_type: 'uuid' });
        const selectFile = (name = 'pic.png') => {
            const input = document.createElement('input');
            Object.defineProperty(input, 'files', { value: [new File(['x'], name, { type: 'image/png' })] });
            return { target: input } as unknown as Event;
        };

        it('uploads with an empty entity id and writes the file id into the form control', async () => {
            const uploads = TestBed.inject(FileUploadService);
            const upload = vi.spyOn(uploads, 'uploadFile').mockResolvedValue({ id: 'f-1', file_name: 'pic.png' } as any);
            const formGroup = new FormGroup({ photo: new FormControl(null) });
            fixture.componentRef.setInput('property', fileProp());
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityType', 'Issue');
            fixture.componentRef.setInput('entityId', '');
            component.ngOnInit();
            fixture.detectChanges();

            await component.onFileSelected(selectFile(), 'photo');

            expect(upload).toHaveBeenCalledWith(expect.any(File), 'Issue', '', true, 'photo');
            expect(formGroup.get('photo')!.value).toBe('f-1');
            expect(formGroup.get('photo')!.dirty).toBe(true);
            expect(component.uploadError()).toBeNull();
        });

        it('shows a deleted file with the Deleted chip and no preview, and keeps Clear', () => {
            const formGroup = new FormGroup({ photo: new FormControl<any>({
                id: 'f-9', file_name: 'old.png', file_type: 'image/png', file_size: 10, thumbnail_status: 'completed',
                url: null, thumb_small_url: null, deleted_at: '2026-12-01T00:00:00Z', deleted_reason: 'Deleted'
            }) });
            fixture.componentRef.setInput('property', fileProp());
            fixture.componentRef.setInput('formGroup', formGroup);
            component.ngOnInit();
            fixture.detectChanges();

            const el: HTMLElement = fixture.nativeElement;
            expect(el.querySelector('[data-testid="deleted-file"]')?.textContent).toContain('old.png');
            expect(el.querySelector('[data-testid="file-deleted-chip"]')).toBeTruthy();
            expect(el.querySelector('.alert-warning')).toBeTruthy();
            expect(el.querySelector('app-file-thumbnail')).toBeNull();
            expect(el.querySelector('input[type="file"]')).toBeTruthy();
        });

        it('leaves the control empty and shows the error when the upload fails', async () => {
            const uploads = TestBed.inject(FileUploadService);
            vi.spyOn(uploads, 'uploadFile').mockRejectedValue(new Error('Upload failed: Invalid object key'));
            const formGroup = new FormGroup({ photo: new FormControl(null) });
            fixture.componentRef.setInput('property', fileProp());
            fixture.componentRef.setInput('formGroup', formGroup);
            fixture.componentRef.setInput('entityId', '');
            component.ngOnInit();
            fixture.detectChanges();

            await component.onFileSelected(selectFile(), 'photo');

            expect(formGroup.get('photo')!.value).toBeNull();
            expect(component.uploadError()).toBe('Upload failed: Invalid object key');
        });
    });
});
