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

import { TestBed } from '@angular/core/testing';
import { firstValueFrom } from 'rxjs';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { SchemaService } from './schema.service';
import { EntityPropertyType, SchemaEntityProperty, SchemaEntityTable } from '../interfaces/entity';
import { createMockEntity, createMockProperty, MOCK_PROPERTIES, MOCK_ENTITIES, expectPostgrestRequest, flushM2mMetadata } from '../testing';
import { settle } from '../testing/await-http';
import { provideTranslationTesting } from '../testing/translation-testing';
import { LocaleService } from './locale.service';
import { environment } from '../../environments/environment';
import { Validators } from '@angular/forms';
import type { SchemaClient } from '@civic-os/core';
import { KeyFilterError } from '@civic-os/core';

describe('SchemaService', () => {
    let service: SchemaService;
    let httpMock: HttpTestingController;

    beforeEach(() => {
        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
                provideHttpClientTesting(),
                provideTranslationTesting(),
                SchemaService
            ]
        });
        service = TestBed.inject(SchemaService);
        httpMock = TestBed.inject(HttpTestingController);
    });

    afterEach(() => {
        // Flush any outstanding M:M metadata requests before verify
        // (getProperties uses combineLatest with schema_m2m_properties)
        flushM2mMetadata(httpMock);
        httpMock.verify();
    });

    describe('Basic Service Setup', () => {
        it('should be created', () => {
            expect(service).toBeTruthy();
        });
    });

    describe('getEntities()', () => {
        it('should fetch entities from PostgREST on first call', async () => {
            const mockEntities: SchemaEntityTable[] = [
                MOCK_ENTITIES.issue,
                MOCK_ENTITIES.status
            ];

            const entities$ = firstValueFrom(service.getEntities());

            expectPostgrestRequest(httpMock, 'schema_entities', mockEntities);

            const entities = await entities$;
            expect(entities).toEqual(mockEntities);
            expect(entities.length).toBe(2);
        });

        it('should cache entities and return from memory on subsequent calls', async () => {
            const mockEntities: SchemaEntityTable[] = [MOCK_ENTITIES.issue];

            // First call - fetches from HTTP
            const first$ = firstValueFrom(service.getEntities());
            expectPostgrestRequest(httpMock, 'schema_entities', mockEntities);
            await first$;

            // Second call - should return from cache without HTTP request
            const cachedEntities = await firstValueFrom(service.getEntities());
            expect(cachedEntities).toEqual(mockEntities);
            // No HTTP request should be made for the second call (httpMock.verify() in afterEach)
            httpMock.expectNone(req => req.url.includes('schema_entities'));
        });
    });

    describe('getEntity()', () => {
        it('should return entity matching the key', async () => {
            const mockEntities: SchemaEntityTable[] = [
                MOCK_ENTITIES.issue,
                MOCK_ENTITIES.status
            ];

            const entity$ = firstValueFrom(service.getEntity('Issue'));

            expectPostgrestRequest(httpMock, 'schema_entities', mockEntities);

            const entity = await entity$;
            expect(entity).toBeDefined();
            expect(entity?.table_name).toBe('Issue');
        });

        it('should resolve through the core client entity() handle', async () => {
            const client = (service as unknown as { client: SchemaClient }).client;
            const entitySpy = vi.spyOn(client, 'entity');

            const entity$ = firstValueFrom(service.getEntity('Issue'));
            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            const entity = await entity$;

            expect(entitySpy).toHaveBeenCalledWith('Issue');
            expect(entity).toBe(client.entity('Issue')?.liveRow);
        });

        it('should return undefined for non-existent entity', async () => {
            const entity$ = firstValueFrom(service.getEntity('NonExistent'));

            expectPostgrestRequest(httpMock, 'schema_entities', []);

            const entity = await entity$;
            expect(entity).toBeUndefined();
        });
    });

    describe('getEntityHandle()', () => {
        it('should resolve the core handle once the entities load', async () => {
            const handle$ = firstValueFrom(service.getEntityHandle('Issue'));
            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue, MOCK_ENTITIES.status]);

            const handle = await handle$;
            expect(handle?.name).toBe('Issue');
            expect(handle?.liveRow?.table_name).toBe('Issue');
        });

        it('should share the load already in flight', async () => {
            const entities$ = firstValueFrom(service.getEntities());
            const handle$ = firstValueFrom(service.getEntityHandle('Issue'));
            // expectOne fails if the handle issued a second schema_entities request
            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);

            expect((await entities$).length).toBe(1);
            expect((await handle$)?.name).toBe('Issue');
        });

        it('should emit synchronously when the entities are warm', async () => {
            const warm$ = firstValueFrom(service.getEntities());
            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            await warm$;

            let emitted: unknown = 'none';
            service.getEntityHandle('Issue').subscribe(h => emitted = h?.name);
            expect(emitted).toBe('Issue');
        });

        it('should resolve undefined for an unknown entity', async () => {
            const handle$ = firstValueFrom(service.getEntityHandle('NonExistent'));
            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);

            expect(await handle$).toBeUndefined();
        });

        it('should resolve undefined when the entities fail to load', async () => {
            const handle$ = firstValueFrom(service.getEntityHandle('Issue'));
            httpMock.expectOne(req => req.url.includes('schema_entities'))
                .flush({ message: 'boom' }, { status: 500, statusText: 'Server Error' });

            expect(await handle$).toBeUndefined();
        });
    });

    describe('getProperties()', () => {
        it('should fetch properties from PostgREST', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ column_name: 'name', udt_name: 'varchar' }),
                createMockProperty({ column_name: 'count', udt_name: 'int4' })
            ];

            const props$ = firstValueFrom(service.getProperties());

            expectPostgrestRequest(httpMock, 'schema_entities', []);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(2);
            // Equal sort_order: ties break by column name, whatever order the server served
            expect(props[0].column_name).toBe('count');
            // Should have type calculated
            expect(props[1].type).toBe(EntityPropertyType.TextShort);
        });

        it('should cache properties on first call', async () => {
            const mockProps = structuredClone([MOCK_PROPERTIES.textShort]);

            const first$ = firstValueFrom(service.getProperties());
            expectPostgrestRequest(httpMock, 'schema_entities', []);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);
            await first$;

            const cachedProps = await firstValueFrom(service.getProperties());
            expect(cachedProps).toEqual(expect.arrayContaining([
                expect.objectContaining({ column_name: 'name' })
            ]));
        });
    });

    describe('getInverseRelationships() - previewMode derivation', () => {
        /** Build the schema_properties rows for three FK-bearing source tables
         *  with different column shapes, all pointing at target table 'Issue'. */
        const fkTo = (table: string) => createMockProperty({
            table_name: table,
            column_name: 'issue_id',
            udt_name: 'int8',
            join_schema: 'public',
            join_table: 'Issue',
            join_column: 'id'
        });
        const col = (table: string, column: string) => createMockProperty({
            table_name: table,
            column_name: column
        });

        it('should derive previewMode from the source table columns', async () => {
            const mockProps: SchemaEntityProperty[] = [
                // work_details: has id + display_name
                col('work_details', 'id'), col('work_details', 'display_name'), fkTo('work_details'),
                // step_records: has id, no display_name
                col('step_records', 'id'), fkTo('step_records'),
                // team_rosters: composite PK, neither id nor display_name
                fkTo('team_rosters'), col('team_rosters', 'member_id')
            ];

            const rels$ = firstValueFrom(service.getInverseRelationships('Issue'));

            expectPostgrestRequest(httpMock, 'schema_entities', []);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const rels = await rels$;
            const byTable = new Map(rels.map(r => [r.sourceTable, r]));
            expect(byTable.get('work_details')?.previewMode).toBe('display_name');
            expect(byTable.get('step_records')?.previewMode).toBe('id');
            expect(byTable.get('team_rosters')?.previewMode).toBe('count');
        });
    });

    describe('getPropertyType() - Type Detection Logic', () => {
        it('should detect TextShort for varchar', () => {
            const prop = createMockProperty({ udt_name: 'varchar' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.TextShort);
        });

        it('should detect TextLong for text', () => {
            const prop = createMockProperty({ udt_name: 'text' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.TextLong);
        });

        it('should detect Boolean for bool', () => {
            const prop = createMockProperty({ udt_name: 'bool' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Boolean);
        });

        it('should detect IntegerNumber for int4', () => {
            const prop = createMockProperty({ udt_name: 'int4', join_column: null as any });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.IntegerNumber);
        });

        it('should detect IntegerNumber for int8', () => {
            const prop = createMockProperty({ udt_name: 'int8', join_column: null as any });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.IntegerNumber);
        });

        it('should detect Money for money', () => {
            const prop = createMockProperty({ udt_name: 'money' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Money);
        });

        it('should detect Date for date', () => {
            const prop = createMockProperty({ udt_name: 'date' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Date);
        });

        it('should detect DateTime for timestamp', () => {
            const prop = createMockProperty({ udt_name: 'timestamp' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.DateTime);
        });

        it('should detect DateTimeLocal for timestamptz', () => {
            const prop = createMockProperty({ udt_name: 'timestamptz' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.DateTimeLocal);
        });

        it('should detect ForeignKeyName for int4 with join_column', () => {
            const prop = createMockProperty({
                udt_name: 'int4',
                join_table: 'parents',
                join_column: 'id'
            });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.ForeignKeyName);
        });

        it('should detect ForeignKeyName for int8 with join_column', () => {
            const prop = createMockProperty({
                udt_name: 'int8',
                join_table: 'parents',
                join_column: 'id'
            });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.ForeignKeyName);
        });

        it('should detect User for uuid with civic_os_users join_table', () => {
            const prop = createMockProperty({
                udt_name: 'uuid',
                join_table: 'civic_os_users',
                join_column: 'id'
            });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.User);
        });

        it('should detect GeoPoint for geography Point', () => {
            const prop = createMockProperty({
                udt_name: 'geography',
                geography_type: 'Point'
            });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.GeoPoint);
        });

        it('should detect GeoPolygon for geography Polygon', () => {
            const prop = createMockProperty({
                udt_name: 'geography',
                geography_type: 'Polygon'
            });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.GeoPolygon);
        });

        it('should detect Color for hex_color', () => {
            const prop = createMockProperty({ udt_name: 'hex_color' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Color);
        });

        it('should detect Email for email_address domain', () => {
            const prop = createMockProperty({ udt_name: 'email_address' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Email);
        });

        it('should detect Telephone for phone_number domain', () => {
            const prop = createMockProperty({ udt_name: 'phone_number' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Telephone);
        });

        it('should detect Markdown for markdown domain', () => {
            const prop = createMockProperty({ udt_name: 'markdown' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Markdown);
        });

        it('should return Unknown for unrecognized types', () => {
            const prop = createMockProperty({ udt_name: 'unknown_type' });
            expect(service['getPropertyType'](prop)).toBe(EntityPropertyType.Unknown);
        });

        it('should prioritize ForeignKeyName over IntegerNumber', () => {
            // int4 alone should be IntegerNumber
            const intProp = createMockProperty({ udt_name: 'int4', join_column: null as any });
            expect(service['getPropertyType'](intProp)).toBe(EntityPropertyType.IntegerNumber);

            // int4 with join_column should be ForeignKeyName
            const fkProp = createMockProperty({ udt_name: 'int4', join_table: 'parents', join_column: 'id' });
            expect(service['getPropertyType'](fkProp)).toBe(EntityPropertyType.ForeignKeyName);
        });

        it('should prioritize Color over TextShort', () => {
            // hex_color domain should be Color (even though it's based on varchar)
            const colorProp = createMockProperty({ udt_name: 'hex_color' });
            expect(service['getPropertyType'](colorProp)).toBe(EntityPropertyType.Color);

            // varchar alone should be TextShort
            const varcharProp = createMockProperty({ udt_name: 'varchar' });
            expect(service['getPropertyType'](varcharProp)).toBe(EntityPropertyType.TextShort);
        });
    });

    describe('propertyToSelectString() - PostgREST Query Building', () => {
        it('should return column_name for simple types', () => {
            expect(SchemaService.propertyToSelectString(MOCK_PROPERTIES.textShort))
                .toBe('name');
            expect(SchemaService.propertyToSelectString(MOCK_PROPERTIES.integer))
                .toBe('count');
            expect(SchemaService.propertyToSelectString(MOCK_PROPERTIES.boolean))
                .toBe('is_active');
        });

        it('should build embedded select for ForeignKeyName', () => {
            const result = SchemaService.propertyToSelectString(MOCK_PROPERTIES.foreignKey);
            expect(result).toBe('status_id:Status!status_id(id,display_name)');
        });

        it('should build special select for User type', () => {
            const result = SchemaService.propertyToSelectString(MOCK_PROPERTIES.user);
            expect(result).toBe('assigned_to:civic_os_users!assigned_to(id,display_name,full_name,phone,email)');
        });

        it('should build computed field select for GeoPoint', () => {
            const result = SchemaService.propertyToSelectString(MOCK_PROPERTIES.geoPoint);
            expect(result).toBe('location:location_text');
        });

        it('should build computed field select for GeoPolygon', () => {
            const result = SchemaService.propertyToSelectString(MOCK_PROPERTIES.geoPolygon);
            expect(result).toBe('boundary:boundary_text');
        });

        it('should handle properties without join_schema gracefully', () => {
            const prop = createMockProperty({
                type: EntityPropertyType.ForeignKeyName,
                column_name: 'status_id',
                join_schema: '',
                join_table: 'Status',
                join_column: 'id'
            });
            const result = SchemaService.propertyToSelectString(prop);
            // Should not build embedded select if join_schema is not 'public'
            expect(result).toBe('status_id');
        });
    });

    describe('propertyToSelectStringForEdit() - Edit Form Query Building', () => {
        it('should return column_name for ForeignKeyName types', () => {
            const result = SchemaService.propertyToSelectStringForEdit(MOCK_PROPERTIES.foreignKey);
            expect(result).toBe('status_id');
        });

        it('should return column_name for User types', () => {
            const result = SchemaService.propertyToSelectStringForEdit(MOCK_PROPERTIES.user);
            expect(result).toBe('assigned_to');
        });

        it('should return computed field select for GeoPoint', () => {
            const result = SchemaService.propertyToSelectStringForEdit(MOCK_PROPERTIES.geoPoint);
            expect(result).toBe('location:location_text');
        });

        it('should return computed field select for GeoPolygon', () => {
            const result = SchemaService.propertyToSelectStringForEdit(MOCK_PROPERTIES.geoPolygon);
            expect(result).toBe('boundary:boundary_text');
        });

        it('should return column_name for simple types', () => {
            expect(SchemaService.propertyToSelectStringForEdit(MOCK_PROPERTIES.textShort))
                .toBe('name');
            expect(SchemaService.propertyToSelectStringForEdit(MOCK_PROPERTIES.integer))
                .toBe('count');
            expect(SchemaService.propertyToSelectStringForEdit(MOCK_PROPERTIES.boolean))
                .toBe('is_active');
        });
    });

    describe('getPropsForList()', () => {
        it('should filter out hidden fields based on show_on_list flag', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'id', udt_name: 'int4', show_on_list: false }),
                createMockProperty({ table_name: 'Issue', column_name: 'name', udt_name: 'varchar', show_on_list: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'created_at', udt_name: 'timestamp', show_on_list: false }),
                createMockProperty({ table_name: 'Issue', column_name: 'updated_at', udt_name: 'timestamp', show_on_list: false })
            ];

            const props$ = firstValueFrom(service.getPropsForList(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(1);
            expect(props[0].column_name).toBe('name');
            expect(props.find(p => p.column_name === 'id')).toBeUndefined();
            expect(props.find(p => p.column_name === 'created_at')).toBeUndefined();
            expect(props.find(p => p.column_name === 'updated_at')).toBeUndefined();
        });

        it('should only return properties for the specified table', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'issue_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'Status', column_name: 'status_name', udt_name: 'varchar' })
            ];

            const props$ = firstValueFrom(service.getPropsForList(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(1);
            expect(props[0].column_name).toBe('issue_name');
        });

        it('should include map property even if hidden from list when map is enabled', async () => {
            const entityWithMap: SchemaEntityTable = {
                ...MOCK_ENTITIES.issue,
                show_map: true,
                map_property_name: 'location'
            };

            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'name', udt_name: 'varchar', show_on_list: true }),
                createMockProperty({
                    table_name: 'Issue',
                    column_name: 'location',
                    udt_name: 'geography',
                    geography_type: 'Point',
                    show_on_list: false // Hidden from list view
                })
            ];

            const props$ = firstValueFrom(service.getPropsForList(entityWithMap));

            expectPostgrestRequest(httpMock, 'schema_entities', [entityWithMap]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(2);
            expect(props.find(p => p.column_name === 'name')).toBeDefined();
            expect(props.find(p => p.column_name === 'location')).toBeDefined();
        });

        it('should not duplicate map property if already visible in list', async () => {
            const entityWithMap: SchemaEntityTable = {
                ...MOCK_ENTITIES.issue,
                show_map: true,
                map_property_name: 'location'
            };

            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'name', udt_name: 'varchar', show_on_list: true }),
                createMockProperty({
                    table_name: 'Issue',
                    column_name: 'location',
                    udt_name: 'geography',
                    geography_type: 'Point',
                    show_on_list: true // Already visible
                })
            ];

            const props$ = firstValueFrom(service.getPropsForList(entityWithMap));

            expectPostgrestRequest(httpMock, 'schema_entities', [entityWithMap]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(2);
            expect(props.filter(p => p.column_name === 'location').length).toBe(1);
        });
    });

    describe('getPropsForCreate()', () => {
        it('should filter out generated and identity columns', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'id', is_identity: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'name', is_updatable: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'computed', is_generated: true })
            ];

            const props$ = firstValueFrom(service.getPropsForCreate(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(1);
            expect(props[0].column_name).toBe('name');
        });

        it('should filter out non-updatable columns', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'name', is_updatable: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'readonly', is_updatable: false })
            ];

            const props$ = firstValueFrom(service.getPropsForCreate(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(1);
            expect(props[0].column_name).toBe('name');
        });

        it('should filter out hidden fields (id, created_at, updated_at)', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'name', is_updatable: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'created_at', is_updatable: false }),
                createMockProperty({ table_name: 'Issue', column_name: 'updated_at', is_updatable: false })
            ];

            const props$ = firstValueFrom(service.getPropsForCreate(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(1);
            expect(props[0].column_name).toBe('name');
        });

        it('should filter based on show_on_create flag', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'name', udt_name: 'varchar', is_updatable: true, show_on_create: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'internal_notes', udt_name: 'text', is_updatable: true, show_on_create: false }),
                createMockProperty({ table_name: 'Issue', column_name: 'status', udt_name: 'varchar', is_updatable: true, show_on_create: true })
            ];

            const props$ = firstValueFrom(service.getPropsForCreate(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(2);
            expect(props[0].column_name).toBe('name');
            expect(props[1].column_name).toBe('status');
            expect(props.find(p => p.column_name === 'internal_notes')).toBeUndefined();
        });
    });

    describe('getPropsForEdit()', () => {
        it('should use same logic as getPropsForCreate', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'name', is_updatable: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'id', is_identity: true })
            ];

            const props$ = firstValueFrom(service.getPropsForEdit(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(1);
            expect(props[0].column_name).toBe('name');
        });

        it('should filter out fields with show_on_edit=false', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'title', udt_name: 'varchar', is_updatable: true, show_on_edit: true }),
                createMockProperty({ table_name: 'Issue', column_name: 'calculated_field', udt_name: 'varchar', is_updatable: true, show_on_edit: false }),
                createMockProperty({ table_name: 'Issue', column_name: 'description', udt_name: 'text', is_updatable: true, show_on_edit: true })
            ];

            const props$ = firstValueFrom(service.getPropsForEdit(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(2);
            expect(props.find(p => p.column_name === 'title')).toBeDefined();
            expect(props.find(p => p.column_name === 'calculated_field')).toBeUndefined();
            expect(props.find(p => p.column_name === 'description')).toBeDefined();
        });
    });

    describe('Property Sorting', () => {
        describe('getPropsForList()', () => {
            it('should return properties sorted by sort_order', async () => {
                const mockProps: SchemaEntityProperty[] = [
                    createMockProperty({ table_name: 'Issue', column_name: 'name', sort_order: 2 }),
                    createMockProperty({ table_name: 'Issue', column_name: 'status', sort_order: 0 }),
                    createMockProperty({ table_name: 'Issue', column_name: 'count', sort_order: 1 })
                ];

                const props$ = firstValueFrom(service.getPropsForList(MOCK_ENTITIES.issue));

                expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
                expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
                flushM2mMetadata(httpMock);

                const props = await props$;
                expect(props.length).toBe(3);
                expect(props[0].column_name).toBe('status'); // sort_order: 0
                expect(props[1].column_name).toBe('count'); // sort_order: 1
                expect(props[2].column_name).toBe('name'); // sort_order: 2
            });
        });

        describe('getPropsForDetail()', () => {
            it('should return properties sorted by sort_order', async () => {
                const mockProps: SchemaEntityProperty[] = [
                    createMockProperty({ table_name: 'Issue', column_name: 'description', sort_order: 5 }),
                    createMockProperty({ table_name: 'Issue', column_name: 'title', sort_order: 3 })
                ];

                const props$ = firstValueFrom(service.getPropsForDetail(MOCK_ENTITIES.issue));

                expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
                expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
                flushM2mMetadata(httpMock);

                const props = await props$;
                expect(props[0].column_name).toBe('title'); // sort_order: 3
                expect(props[1].column_name).toBe('description'); // sort_order: 5
            });

            it('should filter out fields with show_on_detail=false', async () => {
                const mockProps: SchemaEntityProperty[] = [
                    createMockProperty({ table_name: 'Issue', column_name: 'title', udt_name: 'varchar', show_on_detail: true }),
                    createMockProperty({ table_name: 'Issue', column_name: 'internal_id', udt_name: 'int4', show_on_detail: false }),
                    createMockProperty({ table_name: 'Issue', column_name: 'created_at', udt_name: 'timestamptz', show_on_detail: true }),
                    createMockProperty({ table_name: 'Issue', column_name: 'updated_at', udt_name: 'timestamptz', show_on_detail: true })
                ];

                const props$ = firstValueFrom(service.getPropsForDetail(MOCK_ENTITIES.issue));

                expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
                expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
                flushM2mMetadata(httpMock);

                const props = await props$;
                expect(props.length).toBe(3);
                expect(props.find(p => p.column_name === 'title')).toBeDefined();
                expect(props.find(p => p.column_name === 'internal_id')).toBeUndefined();
                expect(props.find(p => p.column_name === 'created_at')).toBeDefined();
                expect(props.find(p => p.column_name === 'updated_at')).toBeDefined();
            });
        });

        describe('getPropsForCreate()', () => {
            it('should return properties sorted by sort_order', async () => {
                const mockProps: SchemaEntityProperty[] = [
                    createMockProperty({ table_name: 'Issue', column_name: 'field_a', sort_order: 10, is_updatable: true }),
                    createMockProperty({ table_name: 'Issue', column_name: 'field_b', sort_order: 5, is_updatable: true }),
                    createMockProperty({ table_name: 'Issue', column_name: 'field_c', sort_order: 7, is_updatable: true })
                ];

                const props$ = firstValueFrom(service.getPropsForCreate(MOCK_ENTITIES.issue));

                expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
                expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
                flushM2mMetadata(httpMock);

                const props = await props$;
                expect(props[0].column_name).toBe('field_b'); // sort_order: 5
                expect(props[1].column_name).toBe('field_c'); // sort_order: 7
                expect(props[2].column_name).toBe('field_a'); // sort_order: 10
            });
        });

        describe('getPropsForEdit()', () => {
            it('should return properties sorted by sort_order (inherits from getPropsForCreate)', async () => {
                const mockProps: SchemaEntityProperty[] = [
                    createMockProperty({ table_name: 'Issue', column_name: 'last', sort_order: 99, is_updatable: true }),
                    createMockProperty({ table_name: 'Issue', column_name: 'first', sort_order: 1, is_updatable: true })
                ];

                const props$ = firstValueFrom(service.getPropsForEdit(MOCK_ENTITIES.issue));

                expectPostgrestRequest(httpMock, 'schema_entities', [MOCK_ENTITIES.issue]);
                expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
                flushM2mMetadata(httpMock);

                const props = await props$;
                expect(props[0].column_name).toBe('first'); // sort_order: 1
                expect(props[1].column_name).toBe('last'); // sort_order: 99
            });
        });
    });

    describe('getFormValidatorsForProperty()', () => {
        it('should add required validator for non-nullable columns', () => {
            const prop = createMockProperty({ is_nullable: false });
            const validators = SchemaService.getFormValidatorsForProperty(prop);

            expect(validators.length).toBe(1);
            expect(validators).toContain(Validators.required);
        });

        it('should not add validators for nullable columns', () => {
            const prop = createMockProperty({ is_nullable: true });
            const validators = SchemaService.getFormValidatorsForProperty(prop);

            expect(validators.length).toBe(0);
        });
    });

    describe('getDefaultValueForProperty()', () => {
        it('should return false for Boolean type', () => {
            const result = SchemaService.getDefaultValueForProperty(MOCK_PROPERTIES.boolean);
            expect(result).toBe(false);
        });

        it('should return null for all other types', () => {
            expect(SchemaService.getDefaultValueForProperty(MOCK_PROPERTIES.textShort)).toBeNull();
            expect(SchemaService.getDefaultValueForProperty(MOCK_PROPERTIES.integer)).toBeNull();
            expect(SchemaService.getDefaultValueForProperty(MOCK_PROPERTIES.foreignKey)).toBeNull();
            expect(SchemaService.getDefaultValueForProperty(MOCK_PROPERTIES.geoPoint)).toBeNull();
        });
    });

    describe('getColumnSpan()', () => {
        it('should return custom column_width when set', () => {
            const property = createMockProperty({ column_width: 4 });
            expect(SchemaService.getColumnSpan(property)).toBe(4);
        });

        it('should return 2 for TextLong type', () => {
            const property = createMockProperty({
                type: EntityPropertyType.TextLong,
                column_width: undefined
            });
            expect(SchemaService.getColumnSpan(property)).toBe(2);
        });

        it('should return 2 for GeoPoint type', () => {
            const property = createMockProperty({
                type: EntityPropertyType.GeoPoint,
                column_width: undefined
            });
            expect(SchemaService.getColumnSpan(property)).toBe(2);
        });

        it('should return 2 for GeoPolygon type', () => {
            const property = createMockProperty({
                type: EntityPropertyType.GeoPolygon,
                column_width: undefined
            });
            expect(SchemaService.getColumnSpan(property)).toBe(2);
        });

        it('should return 1 for other types by default', () => {
            const property = createMockProperty({
                type: EntityPropertyType.TextShort,
                column_width: undefined
            });
            expect(SchemaService.getColumnSpan(property)).toBe(1);
        });

        it('should prefer custom column_width over type defaults', () => {
            const property = createMockProperty({
                type: EntityPropertyType.TextLong,
                column_width: 3
            });
            expect(SchemaService.getColumnSpan(property)).toBe(3);
        });
    });

    describe('getPropertiesForEntityFresh()', () => {
        it('should fetch fresh properties from PostgREST, bypassing cache', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'title', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'Issue', column_name: 'description', udt_name: 'text' })
            ];

            const props$ = firstValueFrom(service.getPropertiesForEntityFresh(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(2);
            expect(props[0].column_name).toBe('title');
            expect(props[0].type).toBe(EntityPropertyType.TextShort);
            expect(props[1].type).toBe(EntityPropertyType.TextLong);
        });

        it('should filter properties by table name', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'title', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'Status', column_name: 'name', udt_name: 'varchar' })
            ];

            const props$ = firstValueFrom(service.getPropertiesForEntityFresh(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(1);
            expect(props[0].table_name).toBe('Issue');
            expect(props[0].column_name).toBe('title');
        });

        it('should make HTTP request every time (not use cache)', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'title', udt_name: 'varchar' })
            ];

            // First call
            const first$ = firstValueFrom(service.getPropertiesForEntityFresh(MOCK_ENTITIES.issue));
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);
            const props = await first$;
            expect(props.length).toBe(1);

            // Second call - should make another HTTP request
            const second$ = firstValueFrom(service.getPropertiesForEntityFresh(MOCK_ENTITIES.issue));
            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);
            const props2 = await second$;
            expect(props2.length).toBe(1);
        });

        it('should return empty array for entity with no properties', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'OtherTable', column_name: 'name', udt_name: 'varchar' })
            ];

            const props$ = firstValueFrom(service.getPropertiesForEntityFresh(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props.length).toBe(0);
        });

        it('should calculate property types for all properties', async () => {
            const mockProps: SchemaEntityProperty[] = [
                createMockProperty({ table_name: 'Issue', column_name: 'name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'Issue', column_name: 'count', udt_name: 'int4', join_column: null as any }),
                createMockProperty({ table_name: 'Issue', column_name: 'active', udt_name: 'bool' })
            ];

            const props$ = firstValueFrom(service.getPropertiesForEntityFresh(MOCK_ENTITIES.issue));

            expectPostgrestRequest(httpMock, 'schema_properties', mockProps);
            flushM2mMetadata(httpMock);

            const props = await props$;
            expect(props[0].type).toBe(EntityPropertyType.TextShort);
            expect(props[1].type).toBe(EntityPropertyType.IntegerNumber);
            expect(props[2].type).toBe(EntityPropertyType.Boolean);
        });
    });

    describe('refreshCache()', () => {
        it('should eagerly refresh schema but lazily invalidate properties and constraint messages', () => {
            service.refreshCache();

            // refreshCache() eagerly calls getSchema() for sidebar rendering,
            // but properties and constraint messages are only invalidated (not re-fetched)
            // so the next consumer triggers a fresh fetch with the correct locale.
            const requests = httpMock.match(req => req.url.includes('schema_entities'));
            expect(requests.length).toBeGreaterThan(0);

            // Properties and constraint messages should NOT be eagerly fetched
            httpMock.expectNone(req => req.url.includes('schema_properties'));
            httpMock.expectNone(req => req.url.includes('constraint_messages'));

            // Flush schema requests
            requests.forEach(req => req.flush([]));
        });
    });

    describe('refreshEntitiesCache()', () => {
        it('should trigger background refresh of schema entities only', () => {
            service.refreshEntitiesCache();

            // refreshEntitiesCache() only calls getSchema()
            const req = httpMock.expectOne(req => req.url.includes('schema_entities'));
            req.flush([]);

            // Should NOT make properties request
            httpMock.expectNone(req => req.url.includes('schema_properties'));
        });
    });

    describe('refreshPropertiesCache()', () => {
        it('should clear properties cache and trigger refresh', () => {
            service.refreshPropertiesCache();

            // refreshPropertiesCache() calls getProperties()
            // which internally calls getEntities()
            const entitiesReq = httpMock.expectOne(req => req.url.includes('schema_entities'));
            const propsReq = httpMock.expectOne(req => req.url.includes('schema_properties'));

            entitiesReq.flush([]);
            propsReq.flush([]);
        });
    });

    describe('In-Flight Request Tracking', () => {
        it('should prevent concurrent getEntities() calls from triggering duplicate HTTP requests', async () => {
            const mockEntities = [MOCK_ENTITIES.issue, MOCK_ENTITIES.status];

            // Simulate 3 components all calling getEntities() simultaneously
            const results$ = Promise.all([
                firstValueFrom(service.getEntities()),
                firstValueFrom(service.getEntities()),
                firstValueFrom(service.getEntities())
            ]);

            // Should only make ONE HTTP request despite 3 subscriptions
            const requests = httpMock.match(req => req.url.includes('schema_entities'));
            expect(requests.length).toBe(1);

            // Flush the single request
            requests[0].flush(mockEntities);

            // All subscribers should receive the data
            const results = await results$;
            results.forEach(entities => expect(entities).toEqual(mockEntities));
        });

        it('should prevent concurrent getProperties() calls from triggering duplicate HTTP requests', async () => {
            const mockEntities = [MOCK_ENTITIES.issue];
            // Clone: getProperties() sets `type` on response objects in place and MOCK_* fixtures are frozen
            const mockProperties = structuredClone([MOCK_PROPERTIES.textShort, MOCK_PROPERTIES.integer]);

            // First ensure entities are loaded (getProperties depends on getEntities)
            const entities$ = firstValueFrom(service.getEntities());
            const entitiesReq = httpMock.expectOne(req => req.url.includes('schema_entities'));
            entitiesReq.flush(mockEntities);
            await entities$;

            // Now simulate 3 components calling getProperties() simultaneously
            const results$ = Promise.all([
                firstValueFrom(service.getProperties()),
                firstValueFrom(service.getProperties()),
                firstValueFrom(service.getProperties())
            ]);

            // Should only make ONE HTTP request for properties despite 3 subscriptions
            const requests = httpMock.match(req => req.url.includes('schema_properties'));
            expect(requests.length).toBe(1);

            // Flush the single request (M:M metadata is requested alongside)
            requests[0].flush(mockProperties);
            flushM2mMetadata(httpMock);

            // All subscribers should receive the processed data
            const results = await results$;
            results.forEach(props => expect(props.length).toBe(2));
        });

        it('should allow refreshCache() to trigger new requests after initial load completes', async () => {
            const mockEntities = [MOCK_ENTITIES.issue];
            const mockProperties = structuredClone([MOCK_PROPERTIES.textShort]);
            const mockConstraintMessages: any[] = [];

            // Initial load
            const initial$ = firstValueFrom(service.getEntities());
            const req1 = httpMock.expectOne(req => req.url.includes('schema_entities'));
            req1.flush(mockEntities);
            await initial$;

            // Refresh cache
            service.refreshCache();

            // Should make a new schema_entities request (eagerly refreshed)
            const entitiesRequests = httpMock.match(req => req.url.includes('schema_entities'));
            expect(entitiesRequests.length).toBe(1);

            // Properties and constraint messages are lazily invalidated, NOT eagerly fetched
            httpMock.expectNone(req => req.url.includes('schema_properties'));
            httpMock.expectNone(req => req.url.includes('constraint_messages'));

            entitiesRequests.forEach(req => req.flush(mockEntities));

            // After refreshCache, calling getProperties() should trigger a new request
            const props$ = firstValueFrom(service.getProperties());
            const propsReq = httpMock.expectOne(req => req.url.includes('schema_properties'));
            propsReq.flush(mockProperties);
            flushM2mMetadata(httpMock);
            await props$;

            // Same for constraint messages
            const constraints$ = firstValueFrom(service.getConstraintMessages());
            const constraintReq = httpMock.expectOne(req => req.url.includes('constraint_messages'));
            constraintReq.flush(mockConstraintMessages);
            await constraints$;
        });
    });

    // =========================================================================
    // STATUS OPTIONS CACHING TESTS (v0.24.0+)
    // =========================================================================
    describe('Status Options Caching', () => {
        const mockStatusOptions = [
            { id: 1, display_name: 'Pending', color: '#fbbf24' },
            { id: 2, display_name: 'Approved', color: '#22c55e' },
            { id: 3, display_name: 'Denied', color: '#ef4444' }
        ];

        describe('getStatusesForEntity()', () => {
            it('should fetch statuses via RPC for given entity type', async () => {
                const statuses$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'reservation_request');
                expect(req.request.method).toBe('POST');
                req.flush(mockStatusOptions);

                const statuses = await statuses$;
                expect(statuses.length).toBe(3);
                expect(statuses[0].display_name).toBe('Pending');
                expect(statuses[1].display_name).toBe('Approved');
                expect(statuses[2].display_name).toBe('Denied');
            });

            it('should cache status options per entity type', async () => {
                // First call
                const first$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req.flush(mockStatusOptions);
                await first$;

                // Second call - should return from cache
                const cachedStatuses = await firstValueFrom(service.getStatusesForEntity('reservation_request'));
                expect(cachedStatuses.length).toBe(3);
                // No second HTTP request should be made
                httpMock.expectNone(req => req.url.includes('rpc/get_statuses_for_entity'));
            });

            it('should maintain separate caches for different entity types', async () => {
                const issueStatuses = [
                    { id: 10, display_name: 'Open', color: '#3b82f6' },
                    { id: 11, display_name: 'Closed', color: '#6b7280' }
                ];

                // Load reservation_request statuses
                const reservation$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const reservationReq = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'reservation_request');
                reservationReq.flush(mockStatusOptions);
                await reservation$;

                // Load issue statuses (different entity type)
                const issue$ = firstValueFrom(service.getStatusesForEntity('issue'));
                const issueReq = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'issue');
                issueReq.flush(issueStatuses);

                const statuses = await issue$;
                expect(statuses.length).toBe(2);
                expect(statuses[0].display_name).toBe('Open');
            });

            it('should handle HTTP errors gracefully', async () => {
                const statuses$ = firstValueFrom(service.getStatusesForEntity('invalid_entity'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req.error(new ProgressEvent('error'), { status: 404, statusText: 'Not Found' });

                const statuses = await statuses$;
                expect(statuses).toEqual([]);
            });

            it('should populate signal cache when data loads', async () => {
                // Initially, signal cache should be empty
                expect(service.getStatusOptionsSync('reservation_request')).toEqual([]);

                const load$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req.flush(mockStatusOptions);
                await load$;

                // After load, signal cache should have data
                const cached = service.getStatusOptionsSync('reservation_request');
                expect(cached.length).toBe(3);
                expect(cached[0].display_name).toBe('Pending');
            });

            it('should prevent duplicate concurrent requests', async () => {
                // Simulate multiple components calling simultaneously
                const results$ = Promise.all([
                    firstValueFrom(service.getStatusesForEntity('reservation_request')),
                    firstValueFrom(service.getStatusesForEntity('reservation_request')),
                    firstValueFrom(service.getStatusesForEntity('reservation_request'))
                ]);

                // Should only make ONE HTTP request
                const requests = httpMock.match(req => req.url.includes('rpc/get_statuses_for_entity'));
                expect(requests.length).toBe(1);

                requests[0].flush(mockStatusOptions);

                const results = await results$;
                results.forEach(statuses => expect(statuses.length).toBe(3));
            });
        });

        describe('getStatusOptionsSync()', () => {
            it('should return empty array when entity type not loaded', () => {
                const result = service.getStatusOptionsSync('unloaded_entity');
                expect(result).toEqual([]);
            });

            it('should return cached options after load completes', async () => {
                const load$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req.flush(mockStatusOptions);
                await load$;

                const result = service.getStatusOptionsSync('reservation_request');
                expect(result.length).toBe(3);
                expect(result[0].id).toBe(1);
                expect(result[0].display_name).toBe('Pending');
                expect(result[0].color).toBe('#fbbf24');
            });

            it('should return options for specific entity type only', async () => {
                const issueStatuses = [{ id: 10, display_name: 'Open', color: '#3b82f6' }];

                // Load both entity types
                const reservation$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const reservationReq = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'reservation_request');
                reservationReq.flush(mockStatusOptions);
                await reservation$;

                const issue$ = firstValueFrom(service.getStatusesForEntity('issue'));
                const issueReq = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'issue');
                issueReq.flush(issueStatuses);
                await issue$;

                // Each entity type should have its own cached options
                const reservationOptions = service.getStatusOptionsSync('reservation_request');
                const issueOptions = service.getStatusOptionsSync('issue');

                expect(reservationOptions.length).toBe(3);
                expect(issueOptions.length).toBe(1);
                expect(reservationOptions[0].display_name).toBe('Pending');
                expect(issueOptions[0].display_name).toBe('Open');
            });
        });

        describe('ensureStatusOptionsLoaded()', () => {
            it('should trigger HTTP request when entity type not cached', () => {
                service.ensureStatusOptionsLoaded('reservation_request');

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'reservation_request');
                expect(req).toBeTruthy();
                req.flush(mockStatusOptions);
            });

            it('should not trigger HTTP request when already cached', async () => {
                // First, load the data
                const result$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req.flush(mockStatusOptions);
                await result$;

                // Now call ensureStatusOptionsLoaded - should NOT make another request
                service.ensureStatusOptionsLoaded('reservation_request');

                // Verify no additional requests were made
                httpMock.expectNone(req => req.url.includes('rpc/get_statuses_for_entity'));
            });

            it('should not trigger duplicate request when already loading', () => {
                // Start loading
                service.ensureStatusOptionsLoaded('reservation_request');

                // Call again while still loading - should NOT make another request
                service.ensureStatusOptionsLoaded('reservation_request');
                service.ensureStatusOptionsLoaded('reservation_request');

                // Should only have ONE request
                const requests = httpMock.match(req => req.url.includes('rpc/get_statuses_for_entity'));
                expect(requests.length).toBe(1);

                requests[0].flush(mockStatusOptions);
            });
        });

        describe('invalidateStatusCache()', () => {
            it('should clear cache for specific entity type', async () => {
                // Load data first
                const result$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req1.flush(mockStatusOptions);
                await result$;

                // Verify data is cached
                expect(service.getStatusOptionsSync('reservation_request').length).toBe(3);

                // Invalidate cache
                service.invalidateStatusCache('reservation_request');

                // Signal cache should be cleared
                expect(service.getStatusOptionsSync('reservation_request')).toEqual([]);
            });

            it('should allow fresh HTTP request after invalidation', async () => {
                // Load data first
                const load1$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req1.flush(mockStatusOptions);
                await load1$;

                // Invalidate cache
                service.invalidateStatusCache('reservation_request');

                // Next request should trigger fresh HTTP
                const statuses$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));

                const req2 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req2.flush(mockStatusOptions);

                const statuses = await statuses$;
                expect(statuses.length).toBe(3);
            });

            it('should clear all status caches when no entity type specified', async () => {
                const issueStatuses = [{ id: 10, display_name: 'Open', color: '#3b82f6' }];

                // Load reservation_request
                const load1$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'reservation_request');
                req1.flush(mockStatusOptions);
                await load1$;

                // Load issue
                const load2$ = firstValueFrom(service.getStatusesForEntity('issue'));
                const req2 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'issue');
                req2.flush(issueStatuses);
                await load2$;

                // Verify both are cached
                expect(service.getStatusOptionsSync('reservation_request').length).toBe(3);
                expect(service.getStatusOptionsSync('issue').length).toBe(1);

                // Invalidate ALL caches
                service.invalidateStatusCache();

                // Both should be cleared
                expect(service.getStatusOptionsSync('reservation_request')).toEqual([]);
                expect(service.getStatusOptionsSync('issue')).toEqual([]);
            });

            it('should not affect other entity types when invalidating specific one', async () => {
                const issueStatuses = [{ id: 10, display_name: 'Open', color: '#3b82f6' }];

                // Load reservation_request
                const load1$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'reservation_request');
                req1.flush(mockStatusOptions);
                await load1$;

                // Load issue
                const load2$ = firstValueFrom(service.getStatusesForEntity('issue'));
                const req2 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity') &&
                    req.body.p_entity_type === 'issue');
                req2.flush(issueStatuses);
                await load2$;

                // Invalidate only reservation_request
                service.invalidateStatusCache('reservation_request');

                // reservation_request should be cleared
                expect(service.getStatusOptionsSync('reservation_request')).toEqual([]);

                // issue should still be cached
                expect(service.getStatusOptionsSync('issue').length).toBe(1);
            });
        });

        describe('refreshStatusesCache()', () => {
            it('should clear both observable and signal caches', async () => {
                // Load data first
                const result$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req1.flush(mockStatusOptions);
                await result$;

                // Verify data is cached
                expect(service.getStatusOptionsSync('reservation_request').length).toBe(3);

                // Refresh cache
                service.refreshStatusesCache();

                // Signal cache should be cleared
                expect(service.getStatusOptionsSync('reservation_request')).toEqual([]);
            });

            it('should allow fresh HTTP request after refresh', async () => {
                // Load data first
                const load1$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req1.flush(mockStatusOptions);
                await load1$;

                // Refresh cache
                service.refreshStatusesCache();

                // Next request should trigger fresh HTTP
                const statuses$ = firstValueFrom(service.getStatusesForEntity('reservation_request'));

                const req2 = httpMock.expectOne(req => req.url.includes('rpc/get_statuses_for_entity'));
                req2.flush(mockStatusOptions);

                const statuses = await statuses$;
                expect(statuses.length).toBe(3);
            });
        });
    });

    // =========================================================================
    // TYPE OPTIONS CACHING TESTS (v0.34.0+)
    // =========================================================================
    describe('resolveWidgetFilters()', () => {
        const properties = [
            createMockProperty({ column_name: 'status_id', udt_name: 'int4', join_table: 'statuses', join_column: 'id', status_entity_type: 'issue' }),
            createMockProperty({ column_name: 'tool_category', udt_name: 'int4', join_table: 'categories', join_column: 'id', category_entity_type: 'tool' })
        ];
        const statusFilter = { column: 'status_id.status_key', operator: 'eq', value: 'open' };
        const categoryFilter = { column: 'tool_category.category_key', operator: 'eq', value: 'hand' };
        const statuses = [{ id: 5, display_name: 'Open', color: '#000000', status_key: 'open' }];
        const categories = [{ id: 9, display_name: 'Hand', color: '#000000', category_key: 'hand' }];
        const isStatusRpc = (req: { url: string }) => req.url.includes('rpc/get_statuses_for_entity');
        const isCategoryRpc = (req: { url: string }) => req.url.includes('rpc/get_categories_for_entity');

        it('should emit plain filters synchronously, untouched and with no request', () => {
            const filters = [{ column: 'status_id', operator: 'eq', value: 5 }];
            const emissions: unknown[] = [];

            service.resolveWidgetFilters(filters, properties).subscribe(value => emissions.push(value));

            expect(emissions).toEqual([filters]);
            expect(emissions[0]).toBe(filters);
            httpMock.expectNone(isStatusRpc);
        });

        it('should emit an empty list for missing filters', () => {
            const emissions: unknown[] = [];
            service.resolveWidgetFilters(undefined, properties).subscribe(value => emissions.push(value));
            expect(emissions).toEqual([[]]);
        });

        it('should resolve status and category keys to ids', async () => {
            const resolved$ = firstValueFrom(service.resolveWidgetFilters([statusFilter, categoryFilter], properties));
            httpMock.expectOne(isStatusRpc).flush(statuses);
            httpMock.expectOne(isCategoryRpc).flush(categories);

            await expect(resolved$).resolves.toEqual([
                { column: 'status_id', operator: 'eq', value: 5 },
                { column: 'tool_category', operator: 'eq', value: 9 }
            ]);
        });

        it('should make one RPC for three widgets on one type, and none once cached', async () => {
            const first = [1, 2, 3].map(() => firstValueFrom(service.resolveWidgetFilters([statusFilter], properties)));
            httpMock.expectOne(isStatusRpc).flush(statuses);
            await Promise.all(first);

            await firstValueFrom(service.resolveWidgetFilters([statusFilter], properties));
            httpMock.expectNone(isStatusRpc);
        });

        it('should see a value added after the cache is invalidated', async () => {
            const first$ = firstValueFrom(service.resolveWidgetFilters([statusFilter], properties));
            httpMock.expectOne(isStatusRpc).flush(statuses);
            await first$;

            service.refreshStatusesCache();

            const added = { column: 'status_id.status_key', operator: 'eq', value: 'closed' };
            const second$ = firstValueFrom(service.resolveWidgetFilters([added], properties));
            httpMock.expectOne(isStatusRpc).flush([...statuses, { id: 6, display_name: 'Closed', color: '#000000', status_key: 'closed' }]);
            await expect(second$).resolves.toEqual([{ column: 'status_id', operator: 'eq', value: 6 }]);
        });

        it('should report a failed status load as unavailable, then recover with the signal cache filled', async () => {
            vi.spyOn(console, 'error').mockReturnValue(undefined);
            const failed$ = firstValueFrom(service.resolveWidgetFilters([statusFilter], properties)).catch(error => error);
            httpMock.expectOne(isStatusRpc).flush({ message: 'boom' }, { status: 500, statusText: 'Server Error' });
            const error = await failed$;
            expect(error).toBeInstanceOf(KeyFilterError);
            expect(error.reason).toBe('unavailable');

            const retried$ = firstValueFrom(service.resolveWidgetFilters([statusFilter], properties));
            httpMock.expectOne(isStatusRpc).flush(statuses);
            await expect(retried$).resolves.toEqual([{ column: 'status_id', operator: 'eq', value: 5 }]);

            const options$ = firstValueFrom(service.getStatusesForEntity('issue'));
            await options$;
            httpMock.expectNone(isStatusRpc);
            expect(service.getStatusOptionsSync('issue').map(option => option.id)).toEqual([5]);
        });

        it('should report a failed category load as unavailable, then recover with the signal cache filled', async () => {
            vi.spyOn(console, 'error').mockReturnValue(undefined);
            const failed$ = firstValueFrom(service.resolveWidgetFilters([categoryFilter], properties)).catch(error => error);
            httpMock.expectOne(isCategoryRpc).flush({ message: 'boom' }, { status: 500, statusText: 'Server Error' });
            expect((await failed$).reason).toBe('unavailable');

            const retried$ = firstValueFrom(service.resolveWidgetFilters([categoryFilter], properties));
            httpMock.expectOne(isCategoryRpc).flush(categories);
            await expect(retried$).resolves.toEqual([{ column: 'tool_category', operator: 'eq', value: 9 }]);

            await firstValueFrom(service.getCategoriesForEntity('tool'));
            expect(service.getCategoryOptionsSync('tool').map(option => option.id)).toEqual([9]);
        });

        it('should send no lookup for bad config', async () => {
            const error = await firstValueFrom(
                service.resolveWidgetFilters([{ column: 'status.status_key', operator: 'eq', value: 'open' }], properties)
            ).catch(caught => caught);

            expect(error.reason).toBe('not_status_or_category');
            httpMock.expectNone(isStatusRpc);
        });
    });

    describe('Category Options Caching', () => {
        const mockCategoryOptions = [
            { id: 1, display_name: 'Clock In', color: '#22c55e' },
            { id: 2, display_name: 'Clock Out', color: '#6b7280' }
        ];

        describe('getCategoriesForEntity()', () => {
            it('should fetch categories via RPC for given entity type', async () => {
                const types$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity') &&
                    req.body.p_entity_type === 'time_entry');
                expect(req.request.method).toBe('POST');
                req.flush(mockCategoryOptions);

                const types = await types$;
                expect(types.length).toBe(2);
                expect(types[0].display_name).toBe('Clock In');
                expect(types[1].display_name).toBe('Clock Out');
            });

            it('should cache category options per entity type', async () => {
                const first$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));
                const req = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req.flush(mockCategoryOptions);
                await first$;

                const cachedTypes = await firstValueFrom(service.getCategoriesForEntity('time_entry'));
                expect(cachedTypes.length).toBe(2);
                // Served from cache: no second request
                httpMock.expectNone(req => req.url.includes('rpc/get_categories_for_entity'));
            });

            it('should maintain separate caches for different entity types', async () => {
                const buildingCategories = [
                    { id: 10, display_name: 'Commercial', color: '#3b82f6' },
                    { id: 11, display_name: 'Residential', color: '#8b5cf6' }
                ];

                const timeEntry$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));
                const timeEntryReq = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity') &&
                    req.body.p_entity_type === 'time_entry');
                timeEntryReq.flush(mockCategoryOptions);
                await timeEntry$;

                const building$ = firstValueFrom(service.getCategoriesForEntity('building'));
                const buildingReq = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity') &&
                    req.body.p_entity_type === 'building');
                buildingReq.flush(buildingCategories);

                const categories = await building$;
                expect(categories.length).toBe(2);
                expect(categories[0].display_name).toBe('Commercial');
            });

            it('should handle HTTP errors gracefully', async () => {
                const categories$ = firstValueFrom(service.getCategoriesForEntity('invalid_entity'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req.error(new ProgressEvent('error'), { status: 404, statusText: 'Not Found' });

                const categories = await categories$;
                expect(categories).toEqual([]);
            });

            it('should populate signal cache when data loads', async () => {
                expect(service.getCategoryOptionsSync('time_entry')).toEqual([]);

                const load$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req.flush(mockCategoryOptions);
                await load$;

                const cached = service.getCategoryOptionsSync('time_entry');
                expect(cached.length).toBe(2);
                expect(cached[0].display_name).toBe('Clock In');
            });

            it('should prevent duplicate concurrent requests', async () => {
                const results$ = Promise.all([
                    firstValueFrom(service.getCategoriesForEntity('time_entry')),
                    firstValueFrom(service.getCategoriesForEntity('time_entry')),
                    firstValueFrom(service.getCategoriesForEntity('time_entry'))
                ]);

                const requests = httpMock.match(req => req.url.includes('rpc/get_categories_for_entity'));
                expect(requests.length).toBe(1);

                requests[0].flush(mockCategoryOptions);

                const results = await results$;
                results.forEach(categories => expect(categories.length).toBe(2));
            });
        });

        describe('getCategoryOptionsSync()', () => {
            it('should return empty array when entity type not loaded', () => {
                const result = service.getCategoryOptionsSync('unloaded_entity');
                expect(result).toEqual([]);
            });

            it('should return cached options after load completes', async () => {
                const load$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req.flush(mockCategoryOptions);
                await load$;

                const result = service.getCategoryOptionsSync('time_entry');
                expect(result.length).toBe(2);
                expect(result[0].id).toBe(1);
                expect(result[0].display_name).toBe('Clock In');
                expect(result[0].color).toBe('#22c55e');
            });
        });

        describe('ensureCategoryOptionsLoaded()', () => {
            it('should trigger HTTP request when entity type not cached', () => {
                service.ensureCategoryOptionsLoaded('time_entry');

                const req = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity') &&
                    req.body.p_entity_type === 'time_entry');
                expect(req).toBeTruthy();
                req.flush(mockCategoryOptions);
            });

            it('should not trigger HTTP request when already cached', async () => {
                const result$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));
                const req = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req.flush(mockCategoryOptions);
                await result$;

                service.ensureCategoryOptionsLoaded('time_entry');

                httpMock.expectNone(req => req.url.includes('rpc/get_categories_for_entity'));
            });

            it('should not trigger duplicate request when already loading', () => {
                service.ensureCategoryOptionsLoaded('time_entry');
                service.ensureCategoryOptionsLoaded('time_entry');
                service.ensureCategoryOptionsLoaded('time_entry');

                const requests = httpMock.match(req => req.url.includes('rpc/get_categories_for_entity'));
                expect(requests.length).toBe(1);

                requests[0].flush(mockCategoryOptions);
            });
        });

        describe('invalidateCategoryCache()', () => {
            it('should clear cache for specific entity type', async () => {
                const result$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req1.flush(mockCategoryOptions);
                await result$;

                expect(service.getCategoryOptionsSync('time_entry').length).toBe(2);

                service.invalidateCategoryCache('time_entry');

                expect(service.getCategoryOptionsSync('time_entry')).toEqual([]);
            });

            it('should allow fresh HTTP request after invalidation', async () => {
                const load1$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req1.flush(mockCategoryOptions);
                await load1$;

                service.invalidateCategoryCache('time_entry');

                const categories$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));

                const req2 = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity'));
                req2.flush(mockCategoryOptions);

                const categories = await categories$;
                expect(categories.length).toBe(2);
            });

            it('should clear all category caches when no entity type specified', async () => {
                const buildingCategories = [{ id: 10, display_name: 'Commercial', color: '#3b82f6' }];

                const load1$ = firstValueFrom(service.getCategoriesForEntity('time_entry'));
                const req1 = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity') &&
                    req.body.p_entity_type === 'time_entry');
                req1.flush(mockCategoryOptions);
                await load1$;

                const load2$ = firstValueFrom(service.getCategoriesForEntity('building'));
                const req2 = httpMock.expectOne(req => req.url.includes('rpc/get_categories_for_entity') &&
                    req.body.p_entity_type === 'building');
                req2.flush(buildingCategories);
                await load2$;

                expect(service.getCategoryOptionsSync('time_entry').length).toBe(2);
                expect(service.getCategoryOptionsSync('building').length).toBe(1);

                service.invalidateCategoryCache();

                expect(service.getCategoryOptionsSync('time_entry')).toEqual([]);
                expect(service.getCategoryOptionsSync('building')).toEqual([]);
            });
        });
    });

    describe('Many-to-Many Detection', () => {
        it('should detect junction table with exactly 2 FKs and only metadata columns', () => {
            const tables = [createMockEntity({ table_name: 'issue_tags' })];
            const junctionProps = [
                createMockProperty({ table_name: 'Issue', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'tags', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'issue_id',
                    udt_name: 'int8',
                    join_schema: 'public',
                    join_table: 'Issue',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'tag_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'tags',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'created_at',
                    udt_name: 'timestamptz',
                    is_generated: true,
                    is_updatable: false,
                    type: EntityPropertyType.DateTimeLocal
                })
            ];

            const result = (service as any).detectJunctionTables(tables, junctionProps);
            // Should detect issue_tags as a junction table (returns M:M metadata for both sides)
            expect(result.size).toBeGreaterThan(0);
            expect(result.has('Issue') || result.has('tags')).toBe(true);
        });

        it('should not detect junction table with only 1 FK', () => {
            const tables = [createMockEntity({ table_name: 'Issue' })];
            const props = [
                createMockProperty({
                    table_name: 'Issue',
                    column_name: 'status_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'statuses',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                createMockProperty({
                    table_name: 'Issue',
                    column_name: 'name',
                    udt_name: 'varchar',
                    type: EntityPropertyType.TextShort
                })
            ];

            const result = (service as any).detectJunctionTables(tables, props);
            // Should not detect Issue as a junction table (only 1 FK)
            expect(result.size).toBe(0);
        });

        it('should not detect junction table with 3+ FKs', () => {
            const tables = [createMockEntity({ table_name: 'assignment' })];
            const props = [
                createMockProperty({
                    table_name: 'assignment',
                    column_name: 'user_id',
                    udt_name: 'uuid',
                    join_schema: 'public',
                    join_table: 'civic_os_users',
                    join_column: 'id',
                    type: EntityPropertyType.User
                }),
                createMockProperty({
                    table_name: 'assignment',
                    column_name: 'role_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'roles',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                createMockProperty({
                    table_name: 'assignment',
                    column_name: 'granted_by',
                    udt_name: 'uuid',
                    join_schema: 'public',
                    join_table: 'civic_os_users',
                    join_column: 'id',
                    type: EntityPropertyType.User
                })
            ];

            const result = (service as any).detectJunctionTables(tables, props);
            // Should not detect assignment as a junction table (3 FKs)
            expect(result.size).toBe(0);
        });

        it('should detect junction table with 2 public FKs despite having metadata schema FK (cross-schema bug fix)', () => {
            // Regression test for v0.8.2 fix: schema_relations_func() was incorrectly matching FKs
            // across schemas when table names collided (e.g., public.projects vs metadata.projects).
            // This caused junction tables to have 3+ FKs (2 public + 1 phantom metadata), breaking detection.
            const tables = [createMockEntity({ table_name: 'project_broader_impact_categories' })];
            const props = [
                // Related table display_name columns (required for M:M direction creation)
                createMockProperty({ table_name: 'projects', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'broader_impact_categories', column_name: 'display_name', udt_name: 'varchar' }),
                // Valid public schema FK #1
                createMockProperty({
                    table_name: 'project_broader_impact_categories',
                    column_name: 'project_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'projects',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                // Valid public schema FK #2
                createMockProperty({
                    table_name: 'project_broader_impact_categories',
                    column_name: 'broader_impact_category_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'broader_impact_categories',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                // Phantom metadata schema FK (should be filtered out by detectJunctionTables)
                // This simulates the bug where schema_relations_func() incorrectly matched metadata.projects.project
                createMockProperty({
                    table_name: 'project_broader_impact_categories',
                    column_name: 'project_id',
                    udt_name: 'int4',
                    join_schema: 'metadata', // Wrong schema!
                    join_table: 'projects',
                    join_column: 'project',
                    type: EntityPropertyType.ForeignKeyName
                }),
                // Metadata column (required for junction detection)
                createMockProperty({
                    table_name: 'project_broader_impact_categories',
                    column_name: 'created_at',
                    udt_name: 'timestamptz',
                    is_generated: true,
                    is_updatable: false,
                    type: EntityPropertyType.DateTimeLocal
                })
            ];

            const result = (service as any).detectJunctionTables(tables, props);
            // Should detect as junction table (only counts 2 public schema FKs, ignores metadata FK)
            expect(result.size).toBeGreaterThan(0);
            expect(result.has('projects') || result.has('broader_impact_categories')).toBe(true);
        });

        it('should not detect junction table with extra business columns', () => {
            const tables = [createMockEntity({ table_name: 'user_roles' })];
            const props = [
                createMockProperty({
                    table_name: 'user_roles',
                    column_name: 'user_id',
                    udt_name: 'uuid',
                    join_schema: 'public',
                    join_table: 'civic_os_users',
                    join_column: 'id',
                    type: EntityPropertyType.User
                }),
                createMockProperty({
                    table_name: 'user_roles',
                    column_name: 'role_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'roles',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                createMockProperty({
                    table_name: 'user_roles',
                    column_name: 'notes',
                    udt_name: 'text',
                    type: EntityPropertyType.TextLong
                }),
                createMockProperty({
                    table_name: 'user_roles',
                    column_name: 'granted_at',
                    udt_name: 'timestamptz',
                    type: EntityPropertyType.DateTimeLocal
                })
            ];

            const result = (service as any).detectJunctionTables(tables, props);
            // Should not detect user_roles as a junction table (has extra business columns)
            expect(result.size).toBe(0);
        });

        it('should accept id column as metadata (for backwards compatibility)', () => {
            const tables = [createMockEntity({ table_name: 'issue_tags' })];
            const props = [
                createMockProperty({ table_name: 'Issue', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'tags', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'id',
                    udt_name: 'int4',
                    is_identity: true,
                    type: EntityPropertyType.IntegerNumber
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'issue_id',
                    udt_name: 'int8',
                    join_schema: 'public',
                    join_table: 'Issue',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'tag_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'tags',
                    join_column: 'id',
                    type: EntityPropertyType.ForeignKeyName
                })
            ];

            const result = (service as any).detectJunctionTables(tables, props);
            // Should detect issue_tags as a junction table (id column is allowed metadata)
            expect(result.size).toBeGreaterThan(0);
            expect(result.has('Issue') || result.has('tags')).toBe(true);
        });

        it('should generate ManyToMany property for each side of relationship', async () => {
            const entities: SchemaEntityTable[] = [
                createMockEntity({ table_name: 'Issue', display_name: 'Issues' }),
                createMockEntity({ table_name: 'tags', display_name: 'Tags' }),
                createMockEntity({ table_name: 'issue_tags', display_name: 'Issue Tags' })
            ];

            const issueProps = [
                createMockProperty({ table_name: 'Issue', column_name: 'id', udt_name: 'int8' }),
                createMockProperty({ table_name: 'Issue', column_name: 'display_name', udt_name: 'varchar' })
            ];

            const tagProps = [
                createMockProperty({ table_name: 'tags', column_name: 'id', udt_name: 'int4' }),
                createMockProperty({ table_name: 'tags', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'tags', column_name: 'color', udt_name: 'varchar' })
            ];

            const junctionProps = [
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'issue_id',
                    udt_name: 'int8',
                    join_schema: 'public',
                    join_table: 'Issue',
                    join_column: 'id'
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'tag_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'tags',
                    join_column: 'id'
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'created_at',
                    udt_name: 'timestamptz',
                    is_generated: true
                })
            ];

            const allProps = [...issueProps, ...tagProps, ...junctionProps];

            // Call getPropertiesForEntity for Issue (triggers M:M enrichment)
            const props$ = firstValueFrom(service.getPropertiesForEntity(entities[0]));

            expectPostgrestRequest(httpMock, 'schema_properties', allProps);
            flushM2mMetadata(httpMock);
            expectPostgrestRequest(httpMock, 'schema_entities', entities);

            const props = await props$;
            // Find the M:M property
            const m2mProp = props.find(p => p.type === EntityPropertyType.ManyToMany);

            expect(m2mProp).toBeDefined();
            expect(m2mProp?.column_name).toBe('issue_tags_m2m');
            expect(m2mProp?.display_name).toBe('Tags');
            expect(m2mProp?.many_to_many_meta).toBeDefined();
            expect(m2mProp?.many_to_many_meta?.junctionTable).toBe('issue_tags');
            expect(m2mProp?.many_to_many_meta?.sourceTable).toBe('Issue');
            expect(m2mProp?.many_to_many_meta?.targetTable).toBe('tags');
            expect(m2mProp?.many_to_many_meta?.sourceColumn).toBe('issue_id');
            expect(m2mProp?.many_to_many_meta?.targetColumn).toBe('tag_id');
            expect(m2mProp?.many_to_many_meta?.relatedTableHasColor).toBe(true);
        });

        it('should generate bidirectional M:M properties', async () => {
            const entities: SchemaEntityTable[] = [
                createMockEntity({ table_name: 'Issue', display_name: 'Issues' }),
                createMockEntity({ table_name: 'tags', display_name: 'Tags' }),
                createMockEntity({ table_name: 'issue_tags', display_name: 'Issue Tags' })
            ];

            const allProps = [
                createMockProperty({ table_name: 'Issue', column_name: 'id', udt_name: 'int8' }),
                createMockProperty({ table_name: 'Issue', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'tags', column_name: 'id', udt_name: 'int4' }),
                createMockProperty({ table_name: 'tags', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'issue_id',
                    udt_name: 'int8',
                    join_schema: 'public',
                    join_table: 'Issue',
                    join_column: 'id'
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'tag_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'tags',
                    join_column: 'id'
                })
            ];

            // Get properties for tags table (triggers M:M enrichment)
            const props$ = firstValueFrom(service.getPropertiesForEntity(entities[1]));

            expectPostgrestRequest(httpMock, 'schema_properties', allProps);
            flushM2mMetadata(httpMock);
            expectPostgrestRequest(httpMock, 'schema_entities', entities);

            const props = await props$;
            const m2mProp = props.find(p => p.type === EntityPropertyType.ManyToMany);

            expect(m2mProp).toBeDefined();
            expect(m2mProp?.column_name).toBe('issue_tags_m2m');
            expect(m2mProp?.display_name).toBe('Issues');
            expect(m2mProp?.many_to_many_meta?.junctionTable).toBe('issue_tags');
            expect(m2mProp?.many_to_many_meta?.sourceTable).toBe('tags');
            expect(m2mProp?.many_to_many_meta?.targetTable).toBe('Issue');
            expect(m2mProp?.many_to_many_meta?.sourceColumn).toBe('tag_id');
            expect(m2mProp?.many_to_many_meta?.targetColumn).toBe('issue_id');
        });

        it('should set relatedTableHasColor=true when related table has color column', async () => {
            const entities: SchemaEntityTable[] = [
                createMockEntity({ table_name: 'Issue', display_name: 'Issues' }),
                createMockEntity({ table_name: 'tags', display_name: 'Tags' }),
                createMockEntity({ table_name: 'issue_tags', display_name: 'Issue Tags' })
            ];

            const allProps = [
                createMockProperty({ table_name: 'Issue', column_name: 'id', udt_name: 'int8' }),
                createMockProperty({ table_name: 'Issue', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'tags', column_name: 'id', udt_name: 'int4' }),
                createMockProperty({ table_name: 'tags', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'tags', column_name: 'color', udt_name: 'varchar' }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'issue_id',
                    udt_name: 'int8',
                    join_schema: 'public',
                    join_table: 'Issue',
                    join_column: 'id'
                }),
                createMockProperty({
                    table_name: 'issue_tags',
                    column_name: 'tag_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'tags',
                    join_column: 'id'
                })
            ];

            const props$ = firstValueFrom(service.getPropertiesForEntity(entities[0]));

            expectPostgrestRequest(httpMock, 'schema_properties', allProps);
            flushM2mMetadata(httpMock);
            expectPostgrestRequest(httpMock, 'schema_entities', entities);

            const props = await props$;
            const m2mProp = props.find(p => p.type === EntityPropertyType.ManyToMany);
            expect(m2mProp?.many_to_many_meta?.relatedTableHasColor).toBe(true);
        });

        it('should set relatedTableHasColor=false when related table has no color column', async () => {
            const entities: SchemaEntityTable[] = [
                createMockEntity({ table_name: 'Issue', display_name: 'Issues' }),
                createMockEntity({ table_name: 'categories', display_name: 'Categories' }),
                createMockEntity({ table_name: 'issue_categories', display_name: 'Issue Categories' })
            ];

            const allProps = [
                createMockProperty({ table_name: 'Issue', column_name: 'id', udt_name: 'int8' }),
                createMockProperty({ table_name: 'Issue', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({ table_name: 'categories', column_name: 'id', udt_name: 'int4' }),
                createMockProperty({ table_name: 'categories', column_name: 'display_name', udt_name: 'varchar' }),
                createMockProperty({
                    table_name: 'issue_categories',
                    column_name: 'issue_id',
                    udt_name: 'int8',
                    join_schema: 'public',
                    join_table: 'Issue',
                    join_column: 'id'
                }),
                createMockProperty({
                    table_name: 'issue_categories',
                    column_name: 'category_id',
                    udt_name: 'int4',
                    join_schema: 'public',
                    join_table: 'categories',
                    join_column: 'id'
                })
            ];

            const props$ = firstValueFrom(service.getPropertiesForEntity(entities[0]));

            expectPostgrestRequest(httpMock, 'schema_properties', allProps);
            flushM2mMetadata(httpMock);
            expectPostgrestRequest(httpMock, 'schema_entities', entities);

            const props = await props$;
            const m2mProp = props.find(p => p.type === EntityPropertyType.ManyToMany);
            expect(m2mProp?.many_to_many_meta?.relatedTableHasColor).toBe(false);
        });

        it('should build PostgREST select string for M:M properties', () => {
            const m2mProp = createMockProperty({
                column_name: 'tags',
                display_name: 'Tags',
                type: EntityPropertyType.ManyToMany,
                many_to_many_meta: {
                    junctionTable: 'issue_tags',
                    sourceTable: 'Issue',
                    targetTable: 'tags',
                    sourceColumn: 'issue_id',
                    targetColumn: 'tag_id',
                    relatedTable: 'tags',
                    relatedTableDisplayName: 'Tags',
                    showOnSource: true,
                    showOnTarget: true,
                    displayOrder: 100,
                    relatedTableHasColor: true,
                    extraColumns: []
                }
            });

            const result = SchemaService.propertyToSelectString(m2mProp);
            // Format: column_name:junctionTable!sourceColumn(relatedTable!targetColumn(fields))
            expect(result).toBe('tags:issue_tags!issue_id(tags!tag_id(id,display_name,color))');
        });

        it('should build PostgREST select string for M:M without color', () => {
            const m2mProp = createMockProperty({
                column_name: 'categories',
                display_name: 'Categories',
                type: EntityPropertyType.ManyToMany,
                many_to_many_meta: {
                    junctionTable: 'issue_categories',
                    sourceTable: 'Issue',
                    targetTable: 'categories',
                    sourceColumn: 'issue_id',
                    targetColumn: 'category_id',
                    relatedTable: 'categories',
                    relatedTableDisplayName: 'Categories',
                    showOnSource: true,
                    showOnTarget: true,
                    displayOrder: 100,
                    relatedTableHasColor: false,
                    extraColumns: []
                }
            });

            const result = SchemaService.propertyToSelectString(m2mProp);
            // Format: column_name:junctionTable!sourceColumn(relatedTable!targetColumn(fields))
            expect(result).toBe('categories:issue_categories!issue_id(categories!category_id(id,display_name))');
        });

        it('should build nested PostgREST select string for M:M with parent hops', () => {
            const m2mProp = createMockProperty({
                column_name: 'tool_reservation_tool_items_m2m',
                display_name: 'Tool Reservations',
                type: EntityPropertyType.ManyToMany,
                many_to_many_meta: {
                    junctionTable: 'tool_reservation_tool_items',
                    sourceTable: 'tool_types',
                    targetTable: 'tool_reservation_tools',
                    sourceColumn: 'tool_type_id',
                    targetColumn: 'tool_reservation_tools_id',
                    relatedTable: 'tool_reservations',
                    relatedTableDisplayName: 'Tool Reservations',
                    showOnSource: true,
                    showOnTarget: true,
                    displayOrder: 100,
                    relatedTableHasColor: false,
                    extraColumns: [],
                    parentHops: [{ table: 'tool_reservations', fkColumn: 'tool_reservation_id' }]
                }
            });

            const result = SchemaService.propertyToSelectString(m2mProp);
            // Format: col:junction!sourceCol(intermediate!targetCol(grandparent!fkCol(fields)))
            expect(result).toBe('tool_reservation_tool_items_m2m:tool_reservation_tool_items!tool_type_id(tool_reservation_tools!tool_reservation_tools_id(tool_reservations!tool_reservation_id(id,display_name)))');
        });

        it('should detect parent hops when intermediate table lacks display_name', () => {
            // Simulates: tool_types ← junction(tool_reservation_tool_items) → tool_reservation_tools → tool_reservations
            const tables = [
                createMockEntity({ table_name: 'tool_reservation_tool_items' })
            ];
            const props = [
                // tool_reservation_tools has NO display_name (guided form step table)
                createMockProperty({ table_name: 'tool_reservation_tools', column_name: 'id', type: EntityPropertyType.IntegerNumber }),
                createMockProperty({ table_name: 'tool_reservation_tools', column_name: 'tool_reservation_id', udt_name: 'int4', join_schema: 'public', join_table: 'tool_reservations', join_column: 'id', type: EntityPropertyType.ForeignKeyName }),
                // tool_reservations HAS display_name (the grandparent we want to reach)
                createMockProperty({ table_name: 'tool_reservations', column_name: 'id', type: EntityPropertyType.IntegerNumber }),
                createMockProperty({ table_name: 'tool_reservations', column_name: 'display_name', type: EntityPropertyType.TextShort }),
                // tool_types HAS display_name
                createMockProperty({ table_name: 'tool_types', column_name: 'id', type: EntityPropertyType.IntegerNumber }),
                createMockProperty({ table_name: 'tool_types', column_name: 'display_name', type: EntityPropertyType.TextShort }),
                // Junction table FKs
                createMockProperty({ table_name: 'tool_reservation_tool_items', column_name: 'tool_type_id', udt_name: 'int4', join_schema: 'public', join_table: 'tool_types', join_column: 'id', type: EntityPropertyType.ForeignKeyName }),
                createMockProperty({ table_name: 'tool_reservation_tool_items', column_name: 'tool_reservation_tools_id', udt_name: 'int4', join_schema: 'public', join_table: 'tool_reservation_tools', join_column: 'id', type: EntityPropertyType.ForeignKeyName }),
            ];

            const result = (service as any).detectJunctionTables(tables, props);
            // Should create M:M on tool_types with parent hops to tool_reservations
            expect(result.has('tool_types')).toBe(true);
            const metas = result.get('tool_types');
            expect(metas.length).toBe(1);
            expect(metas[0].targetTable).toBe('tool_reservation_tools');
            expect(metas[0].relatedTable).toBe('tool_reservations');
            expect(metas[0].parentHops).toEqual([{ table: 'tool_reservations', fkColumn: 'tool_reservation_id' }]);
        });

        it('should skip parent hop detection when intermediate has multiple FK candidates', () => {
            // Ambiguous: intermediate has 2 FKs to tables with display_name
            const tables = [
                createMockEntity({ table_name: 'ambiguous_junction' })
            ];
            const props = [
                // intermediate has NO display_name
                createMockProperty({ table_name: 'intermediate', column_name: 'id', type: EntityPropertyType.IntegerNumber }),
                createMockProperty({ table_name: 'intermediate', column_name: 'parent_a_id', udt_name: 'int4', join_schema: 'public', join_table: 'parent_a', join_column: 'id', type: EntityPropertyType.ForeignKeyName }),
                createMockProperty({ table_name: 'intermediate', column_name: 'parent_b_id', udt_name: 'int4', join_schema: 'public', join_table: 'parent_b', join_column: 'id', type: EntityPropertyType.ForeignKeyName }),
                // Both parents have display_name → ambiguous
                createMockProperty({ table_name: 'parent_a', column_name: 'display_name', type: EntityPropertyType.TextShort }),
                createMockProperty({ table_name: 'parent_b', column_name: 'display_name', type: EntityPropertyType.TextShort }),
                // source table
                createMockProperty({ table_name: 'source_table', column_name: 'id', type: EntityPropertyType.IntegerNumber }),
                createMockProperty({ table_name: 'source_table', column_name: 'display_name', type: EntityPropertyType.TextShort }),
                // Junction table FKs
                createMockProperty({ table_name: 'ambiguous_junction', column_name: 'source_id', udt_name: 'int4', join_schema: 'public', join_table: 'source_table', join_column: 'id', type: EntityPropertyType.ForeignKeyName }),
                createMockProperty({ table_name: 'ambiguous_junction', column_name: 'intermediate_id', udt_name: 'int4', join_schema: 'public', join_table: 'intermediate', join_column: 'id', type: EntityPropertyType.ForeignKeyName }),
            ];

            const result = (service as any).detectJunctionTables(tables, props);
            // Should NOT create M:M for source_table → intermediate because hop is ambiguous
            expect(result.has('source_table')).toBe(false);
        });
    });

    describe('getReports()', () => {
        const reports = [{ report_key: 'tool_borrowers', view_name: 'report_tool_borrowers', measures: [], axes: [] }];

        it('fetches the registry once and serves it from memory after', async () => {
            const first$ = firstValueFrom(service.getReports());
            expectPostgrestRequest(httpMock, 'schema_report_views', reports);
            expect(await first$).toEqual(reports);

            expect(await firstValueFrom(service.getReports())).toEqual(reports);
            httpMock.expectNone(req => req.url.includes('schema_report_views'));
        });

        it('refetches after refreshReportsCache()', async () => {
            const first$ = firstValueFrom(service.getReports());
            expectPostgrestRequest(httpMock, 'schema_report_views', reports);
            await first$;

            service.refreshReportsCache();
            const second$ = firstValueFrom(service.getReports());
            expectPostgrestRequest(httpMock, 'schema_report_views', []);
            expect(await second$).toEqual([]);
        });
    });

    describe('getConstraintMessages()', () => {
        it('should fetch constraint messages from PostgREST on first call', async () => {
            const mockMessages = [
                {
                    constraint_name: 'no_overlapping_reservations',
                    table_name: 'reservations',
                    column_name: 'time_slot',
                    error_message: 'This time slot is already booked.'
                },
                {
                    constraint_name: 'price_positive',
                    table_name: 'products',
                    column_name: 'price',
                    error_message: 'Price must be greater than zero.'
                }
            ];

            const messages$ = firstValueFrom(service.getConstraintMessages());

            expectPostgrestRequest(httpMock, 'constraint_messages', mockMessages);

            const messages = await messages$;
            expect(messages).toEqual(mockMessages);
            expect(messages.length).toBe(2);
        });

        it('should cache constraint messages and return from memory on subsequent calls', async () => {
            const mockMessages = [
                {
                    constraint_name: 'test_constraint',
                    table_name: 'test_table',
                    column_name: 'test_column',
                    error_message: 'Test error message'
                }
            ];

            // First call - fetches from HTTP
            const first$ = firstValueFrom(service.getConstraintMessages());
            expectPostgrestRequest(httpMock, 'constraint_messages', mockMessages);
            await first$;

            // Second call - should return from cache without HTTP request
            const cachedMessages = await firstValueFrom(service.getConstraintMessages());
            expect(cachedMessages).toEqual(mockMessages);
            // No HTTP request should be made for the second call
            httpMock.expectNone(req => req.url.includes('constraint_messages'));
        });

        it('should handle HTTP errors gracefully and return empty array', async () => {
            const messages$ = firstValueFrom(service.getConstraintMessages());

            const req = httpMock.expectOne(req => req.url.includes('constraint_messages'));
            req.error(new ProgressEvent('error'), { status: 500, statusText: 'Server Error' });

            const messages = await messages$;
            expect(messages).toEqual([]);
        });

        it('should prevent duplicate HTTP requests when called multiple times before response', async () => {
            const mockMessages = [
                {
                    constraint_name: 'test_constraint',
                    table_name: 'test_table',
                    column_name: null,
                    error_message: 'Test error'
                }
            ];

            // Call getConstraintMessages() three times in quick succession
            const results$ = Promise.all([
                firstValueFrom(service.getConstraintMessages()),
                firstValueFrom(service.getConstraintMessages()),
                firstValueFrom(service.getConstraintMessages())
            ]);

            // Should only make ONE HTTP request despite three subscriptions
            expectPostgrestRequest(httpMock, 'constraint_messages', mockMessages);

            const results = await results$;
            results.forEach(messages => expect(messages).toEqual(mockMessages));
        });
    });

    describe('refreshCache()', () => {
        it('should clear constraint messages cache and reload on next call', async () => {
            const firstMessages = [
                {
                    constraint_name: 'constraint_v1',
                    table_name: 'table1',
                    column_name: 'col1',
                    error_message: 'Version 1 message'
                }
            ];
            const secondMessages = [
                {
                    constraint_name: 'constraint_v2',
                    table_name: 'table2',
                    column_name: 'col2',
                    error_message: 'Version 2 message'
                }
            ];

            // First load
            const first$ = firstValueFrom(service.getConstraintMessages());
            expectPostgrestRequest(httpMock, 'constraint_messages', firstMessages);
            await first$;

            // Refresh cache - lazily invalidates properties and constraint messages
            service.refreshCache();

            // Flush schema request (eagerly triggered)
            const entitiesRequests = httpMock.match(req => req.url.includes('schema_entities'));
            entitiesRequests.forEach(req => req.flush([]));

            // Properties and constraint messages are NOT eagerly fetched
            httpMock.expectNone(req => req.url.includes('schema_properties'));
            httpMock.expectNone(req => req.url.includes('constraint_messages'));

            // Next call to getConstraintMessages() should trigger a new fetch
            const second$ = firstValueFrom(service.getConstraintMessages());

            const constraintMsgsReq = httpMock.expectOne(req => req.url.includes('constraint_messages'));
            constraintMsgsReq.flush(secondMessages);
            await second$;

            expect(service.constraintMessages).toEqual(secondMessages);
        });
    });

    // =========================================================================
    // STATIC TEXT TESTS (v0.17.0+)
    // =========================================================================
    describe('Static Text Methods', () => {
        const mockStaticTexts = [
            {
                itemType: 'static_text' as const,
                id: 1,
                table_name: 'Issue',
                content: '# Instructions\n\nPlease fill out the form.',
                sort_order: 5,
                column_width: 2,
                show_on_detail: true,
                show_on_create: true,
                show_on_edit: false
            },
            {
                itemType: 'static_text' as const,
                id: 2,
                table_name: 'Issue',
                content: '---\n\n## Terms and Conditions',
                sort_order: 999,
                column_width: 2,
                show_on_detail: true,
                show_on_create: false,
                show_on_edit: false
            },
            {
                itemType: 'static_text' as const,
                id: 3,
                table_name: 'Status',
                content: '# Status Help',
                sort_order: 10,
                column_width: 1,
                show_on_detail: true,
                show_on_create: false,
                show_on_edit: false
            }
        ];

        describe('getStaticText()', () => {
            it('should fetch static text from PostgREST', async () => {
                const staticTexts$ = firstValueFrom(service.getStaticText());

                expectPostgrestRequest(httpMock, 'static_text', mockStaticTexts);

                const staticTexts = await staticTexts$;
                expect(staticTexts).toEqual(mockStaticTexts);
                expect(staticTexts.length).toBe(3);
            });

            it('should cache static text on subsequent calls', async () => {
                // First call - fetches from HTTP
                const first$ = firstValueFrom(service.getStaticText());
                expectPostgrestRequest(httpMock, 'static_text', mockStaticTexts);
                await first$;

                // Second call - should return from cache
                const cachedStaticTexts = await firstValueFrom(service.getStaticText());
                expect(cachedStaticTexts).toEqual(mockStaticTexts);
                httpMock.expectNone(req => req.url.includes('static_text'));
            });
        });

        describe('getStaticTextForEntity()', () => {
            it('should filter static text by table_name', async () => {
                const staticTexts$ = firstValueFrom(service.getStaticTextForEntity('Issue'));

                expectPostgrestRequest(httpMock, 'static_text', mockStaticTexts);

                const staticTexts = await staticTexts$;
                expect(staticTexts.length).toBe(2);
                expect(staticTexts.every(st => st.table_name === 'Issue')).toBe(true);
            });

            it('should return empty array for entity with no static text', async () => {
                const staticTexts$ = firstValueFrom(service.getStaticTextForEntity('NonExistentEntity'));

                expectPostgrestRequest(httpMock, 'static_text', mockStaticTexts);

                const staticTexts = await staticTexts$;
                expect(staticTexts.length).toBe(0);
            });
        });

        describe('refreshStaticTextCache()', () => {
            it('should clear cached static text and fetch fresh data', async () => {
                const updatedStaticTexts = [
                    { ...mockStaticTexts[0], content: 'Updated content' }
                ];

                // First load
                const first$ = firstValueFrom(service.getStaticText());
                expectPostgrestRequest(httpMock, 'static_text', mockStaticTexts);
                await first$;

                // Refresh cache
                service.refreshStaticTextCache();

                // Next call should fetch fresh data
                const refreshed$ = firstValueFrom(service.getStaticText());
                expectPostgrestRequest(httpMock, 'static_text', updatedStaticTexts);

                const refreshedStaticTexts = await refreshed$;
                expect(refreshedStaticTexts).toEqual(updatedStaticTexts);
            });
        });

        // Note: getDetailRenderables, getCreateRenderables, and getEditRenderables
        // have complex dependencies on entity caching and property filtering.
        // These are implicitly tested through integration tests in page specs.
        // Direct unit tests would require extensive mocking of all dependencies.
    });

    describe('getRenderableColumnSpan()', () => {
        it('should return column_width for static text', () => {
            const staticText = {
                itemType: 'static_text' as const,
                id: 1,
                table_name: 'Issue',
                content: 'Test',
                sort_order: 10,
                column_width: 1,
                show_on_detail: true,
                show_on_create: false,
                show_on_edit: false
            };

            expect(SchemaService.getRenderableColumnSpan(staticText)).toBe(1);
        });

        it('should return full width (2) for static text with column_width=2', () => {
            const staticText = {
                itemType: 'static_text' as const,
                id: 1,
                table_name: 'Issue',
                content: 'Test',
                sort_order: 10,
                column_width: 2,
                show_on_detail: true,
                show_on_create: false,
                show_on_edit: false
            };

            expect(SchemaService.getRenderableColumnSpan(staticText)).toBe(2);
        });

        it('should return property column span for property items', () => {
            const property = createMockProperty({ column_name: 'title', column_width: 1 });
            const propertyItem = { ...property, itemType: 'property' as const };

            // Properties with column_width should use that value
            expect(SchemaService.getRenderableColumnSpan(propertyItem)).toBe(1);
        });
    });

    describe('Locale-aware cache invalidation', () => {
        it('should not trigger refreshCache on initial locale', () => {
            // The service was created with locale='en' (default from mock).
            // No HTTP requests should have been made for schema_entities since
            // we haven't called init() or getEntities(). The initial locale
            // should NOT trigger a refresh.
            httpMock.expectNone(req => req.url.includes('schema_entities'));
        });

        it('should trigger refreshCache when locale changes', () => {
            const localeService = TestBed.inject(LocaleService);

            // Flush the initial effect execution (reads locale signal, sets initial=true→false)
            TestBed.flushEffects();

            // Change locale to trigger the effect
            (localeService.locale as any).set('es');
            TestBed.flushEffects();

            // refreshCache() triggers getSchema(), getProperties(), and getConstraintMessages()
            const schemaReq = httpMock.match(req => req.url.includes('schema_entities'));
            expect(schemaReq.length).toBeGreaterThanOrEqual(1);
            schemaReq.forEach(r => r.flush([]));

            const propsReq = httpMock.match(req => req.url.includes('schema_properties'));
            propsReq.forEach(r => r.flush([]));

            const constraintReq = httpMock.match(req => req.url.includes('constraint_messages'));
            constraintReq.forEach(r => r.flush([]));
        });

        it('should clear category caches on refreshCache', async () => {
            // Pre-populate category cache
            const load1$ = firstValueFrom(service.getCategoriesForEntity('test_type'));
            const firstCatReq = httpMock.match(req => req.url.includes('get_categories_for_entity'));
            expect(firstCatReq.length).toBe(1);
            firstCatReq.forEach(r => r.flush([]));
            await load1$;

            // Call refreshCache directly
            service.refreshCache();

            // Verify categories are cleared by checking that a new request is needed
            const load2$ = firstValueFrom(service.getCategoriesForEntity('test_type'));

            // Should see new HTTP requests for schema + categories
            const schemaReq = httpMock.match(req => req.url.includes('schema_entities'));
            schemaReq.forEach(r => r.flush([]));

            const propsReq = httpMock.match(req => req.url.includes('schema_properties'));
            propsReq.forEach(r => r.flush([]));

            const constraintReq = httpMock.match(req => req.url.includes('constraint_messages'));
            constraintReq.forEach(r => r.flush([]));

            const catReq = httpMock.match(req => req.url.includes('categories'));
            expect(catReq.length).toBeGreaterThanOrEqual(1);
            catReq.forEach(r => r.flush([]));
            await load2$;
        });
    });

    describe('getDomainVersion', () => {
        it('reads schema_domain_version through the core client and camelCases it', async () => {
            const info$ = firstValueFrom(service.getDomainVersion());
            expectPostgrestRequest(httpMock, 'schema_domain_version', [{
                framework_version: '0.77.0', domain_version: '1.0.0', min_client_domain_version: null,
                set_by_migration: 'v1-0-0-x', decision_id: 3, contract_hash: 'h'
            }]);
            expect(await info$).toEqual({
                frameworkVersion: '0.77.0', domainVersion: '1.0.0', minClientDomainVersion: null,
                setByMigration: 'v1-0-0-x', decisionId: 3, contractHash: 'h'
            });
        });

        it('resolves undefined on an instance without the view', async () => {
            const info$ = firstValueFrom(service.getDomainVersion());
            httpMock.expectOne(req => req.url.includes('schema_domain_version'))
                .flush({ code: 'PGRST205' }, { status: 404, statusText: 'Not Found' });
            expect(await info$).toBeUndefined();
        });
    });

    describe('getMenu()', () => {
        const node = (key: string, o: Record<string, unknown> = {}) => ({
            node_key: key, node_kind: 'entity', target_key: key, display_name: null, icon: null,
            parent_node_key: null, sort_order: null, is_hidden: false, collapsed_by_default: false, ...o
        });
        const flushFragment = (fragment: string, body: any, status = 200) =>
            httpMock.match(r => r.url.includes(fragment)).forEach(r =>
                status === 200 ? r.flush(structuredClone(body)) : r.flush({ code: 'X' }, { status, statusText: 'Error' }));
        const entities = () => [
            { ...MOCK_ENTITIES.issue, table_name: 'a', display_name: 'A' },
            { ...MOCK_ENTITIES.issue, table_name: 'b', display_name: 'B' },
        ];
        const emissions = (): { states: any[] } => {
            const holder = { states: [] as any[] };
            service.getMenu().subscribe(st => holder.states.push(st));
            return holder;
        };
        // Requests follow one another across microtasks, so flush in rounds until the chain is quiet.
        const flushAll = async (nodes: unknown[], nodesStatus = 200) => {
            for (let i = 0; i < 5; i++) {
                flushFragment('schema_entities', entities());
                flushFragment('schema_properties', []);
                flushFragment('schema_m2m_properties', []);
                flushFragment('schema_dimensions', []);
                flushFragment('schema_menu_nodes', nodes, nodesStatus);
                await settle();
            }
        };

        it('starts loading, then builds the menu from entities and nodes', async () => {
            const held = emissions();
            expect(held.states.length).toBe(0);
            await flushAll([node('b', { sort_order: -1 })]);
            const last = held.states.at(-1);
            expect(last.status).toBe('ready');
            expect(last.entries.map((e: any) => e.key)).toEqual(['b', 'a']);
        });

        it('leaves out an entity whose node is hidden', async () => {
            const held = emissions();
            await flushAll([node('a', { is_hidden: true })]);
            expect(held.states.at(-1).entries.map((e: any) => e.key)).toEqual(['b']);
        });

        it('sends one schema_menu_nodes request for many subscribers and navigations', async () => {
            const heldA = emissions();
            for (let i = 0; i < 6; i++) emissions();
            const reqs = httpMock.match(r => r.url.includes('schema_menu_nodes'));
            expect(reqs.length).toBe(1);
            reqs[0].flush([]);
            await flushAll([]);
            expect(heldA.states.at(-1).status).toBe('ready');
            // already cached: a later subscriber sends nothing
            emissions();
            httpMock.expectNone(r => r.url.includes('schema_menu_nodes'));
        });

        it('reports an error state, never an unfiltered entity list, when the nodes fail', async () => {
            vi.spyOn(console, 'error').mockReturnValue(undefined);
            const held = emissions();
            await flushAll([], 500);
            expect(held.states.at(-1)).toEqual({ status: 'error' });
        });

        it('retries through refreshMenuCache without refetching entities', async () => {
            vi.spyOn(console, 'error').mockReturnValue(undefined);
            const held = emissions();
            await flushAll([], 500);
            expect(held.states.at(-1).status).toBe('error');

            service.refreshMenuCache();
            httpMock.expectNone(r => r.url.includes('schema_entities'));
            await settle();
            flushFragment('schema_menu_nodes', [node('a')]);
            await settle();
            expect(held.states.at(-1).status).toBe('ready');
            expect(held.states.at(-1).entries.map((e: any) => e.key)).toEqual(['a', 'b']);
        });
    });
});
