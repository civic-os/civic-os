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
import { provideZonelessChangeDetection } from '@angular/core';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { VersionService, CacheVersion } from './version.service';
import { firstValueFrom } from 'rxjs';

describe('VersionService', () => {
    let service: VersionService;
    let httpMock: HttpTestingController;
    const testPostgrestUrl = 'http://test-api.example.com/';

    const mockVersions: CacheVersion[] = [
        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'profile_extensions', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'instance_config', version: '2025-01-01T00:00:00Z' }
    ];

    const updatedEntitiesVersion: CacheVersion[] = [
        { cache_name: 'entities', version: '2025-01-02T00:00:00Z' },
        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'profile_extensions', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'instance_config', version: '2025-01-01T00:00:00Z' }
    ];

    const updatedPropertiesVersion: CacheVersion[] = [
        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'properties', version: '2025-01-02T00:00:00Z' },
        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'profile_extensions', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'instance_config', version: '2025-01-01T00:00:00Z' }
    ];

    const updatedBothVersions: CacheVersion[] = [
        { cache_name: 'entities', version: '2025-01-02T00:00:00Z' },
        { cache_name: 'properties', version: '2025-01-02T00:00:00Z' },
        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'profile_extensions', version: '2025-01-01T00:00:00Z' },
        { cache_name: 'instance_config', version: '2025-01-01T00:00:00Z' }
    ];

    beforeEach(() => {
        // Mock runtime configuration
        (window as any).civicOsConfig = {
            postgrestUrl: testPostgrestUrl
        };

        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                VersionService,
                provideHttpClient(withXhr()),
                provideHttpClientTesting()
            ]
        });
        service = TestBed.inject(VersionService);
        httpMock = TestBed.inject(HttpTestingController);
    });

    afterEach(() => {
        httpMock.verify();
        // Clean up mock
        delete (window as any).civicOsConfig;
    });

    it('should be created', () => {
        expect(service).toBeTruthy();
    });

    describe('init()', () => {
        it('should fetch and store versions from database', async () => {
            const result$ = firstValueFrom(service.init());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            expect(req.request.method).toBe('GET');
            req.flush(mockVersions);
            await result$;
            const currentVersions = service.getCurrentVersions();
            expect(currentVersions.entities).toBe('2025-01-01T00:00:00Z');
            expect(currentVersions.properties).toBe('2025-01-01T00:00:00Z');
        });

        it('should initialize with null versions before init', () => {
            const currentVersions = service.getCurrentVersions();
            expect(currentVersions.entities).toBeNull();
            expect(currentVersions.properties).toBeNull();
        });

        it('should handle init with only 2 cache entries (pre-v0.9.0 database)', async () => {
            // Simulate database that doesn't have constraint_messages table yet
            const versionsWithoutConstraintMessages: CacheVersion[] = [
                { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'properties', version: '2025-01-01T00:00:00Z' }
            ];

            const result$ = firstValueFrom(service.init());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(versionsWithoutConstraintMessages);
            await result$;
            const currentVersions = service.getCurrentVersions();
            // Should successfully store the versions that are present
            expect(currentVersions.entities).toBe('2025-01-01T00:00:00Z');
            expect(currentVersions.properties).toBe('2025-01-01T00:00:00Z');
            // constraintMessagesVersion should remain null (graceful degradation)
        });
    });

    describe('checkForUpdates()', () => {
        beforeEach(() => {
            // Initialize service with baseline versions
            service.init().subscribe();
            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(mockVersions);
        });

        it('should detect when entities cache changed', async () => {
            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(updatedEntitiesVersion);
            const result = await result$;
            expect(result.entitiesNeedsRefresh).toBe(true);
            expect(result.propertiesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should detect when properties cache changed', async () => {
            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(updatedPropertiesVersion);
            const result = await result$;
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.propertiesNeedsRefresh).toBe(true);
            expect(result.hasChanges).toBe(true);
        });

        it('should detect when both caches changed', async () => {
            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(updatedBothVersions);
            const result = await result$;
            expect(result.entitiesNeedsRefresh).toBe(true);
            expect(result.propertiesNeedsRefresh).toBe(true);
            expect(result.hasChanges).toBe(true);
        });

        it('should return no changes when versions are identical', async () => {
            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(mockVersions);
            const result = await result$;
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.propertiesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });

        it('should update local versions after check', async () => {
            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(updatedBothVersions);
            await result$;
            const currentVersions = service.getCurrentVersions();
            expect(currentVersions.entities).toBe('2025-01-02T00:00:00Z');
            expect(currentVersions.properties).toBe('2025-01-02T00:00:00Z');
        });

        it('should handle missing constraint_messages entry (backward compatibility)', async () => {
            // Simulate pre-v0.9.0 database that only returns entities and properties
            const versionsWithoutConstraintMessages: CacheVersion[] = [
                { cache_name: 'entities', version: '2025-01-02T00:00:00Z' },
                { cache_name: 'properties', version: '2025-01-02T00:00:00Z' }
            ];

            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(versionsWithoutConstraintMessages);
            const result = await result$;
            // Should detect entities and properties changes, but not fail on missing constraint_messages
            expect(result.entitiesNeedsRefresh).toBe(true);
            expect(result.propertiesNeedsRefresh).toBe(true);
            expect(result.constraintMessagesNeedsRefresh).toBe(false); // Not present, so no refresh
            expect(result.profileExtensionsNeedsRefresh).toBe(false); // Not present, so no refresh
            expect(result.hasChanges).toBe(true);
        });

        it('should detect when only constraint_messages changed', async () => {
            const constraintMessagesChanged: CacheVersion[] = [
                { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'constraint_messages', version: '2025-01-02T00:00:00Z' },
                { cache_name: 'profile_extensions', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'instance_config', version: '2025-01-01T00:00:00Z' }
            ];

            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(constraintMessagesChanged);
            const result = await result$;
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.propertiesNeedsRefresh).toBe(false);
            expect(result.constraintMessagesNeedsRefresh).toBe(true);
            expect(result.profileExtensionsNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should detect when only profile_extensions changed', async () => {
            const profileExtensionsChanged: CacheVersion[] = [
                { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'profile_extensions', version: '2025-01-02T00:00:00Z' }
            ];

            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(profileExtensionsChanged);
            const result = await result$;
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.propertiesNeedsRefresh).toBe(false);
            expect(result.constraintMessagesNeedsRefresh).toBe(false);
            expect(result.profileExtensionsNeedsRefresh).toBe(true);
            expect(result.hasChanges).toBe(true);
        });
        it('should detect when only statuses changed', async () => {
            const statusesChanged: CacheVersion[] = [
                ...mockVersions,
                { cache_name: 'statuses', version: '2025-01-02T00:00:00Z' },
                { cache_name: 'categories', version: '2025-01-01T00:00:00Z' }
            ];
            await seedKeyedVersions();

            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(statusesChanged);
            const result = await result$;
            expect(result.statusesNeedsRefresh).toBe(true);
            expect(result.categoriesNeedsRefresh).toBe(false);
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should detect when only categories changed', async () => {
            const categoriesChanged: CacheVersion[] = [
                ...mockVersions,
                { cache_name: 'statuses', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'categories', version: '2025-01-02T00:00:00Z' }
            ];
            await seedKeyedVersions();

            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(categoriesChanged);
            const result = await result$;
            expect(result.categoriesNeedsRefresh).toBe(true);
            expect(result.statusesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should detect when only the menu changed, leaving entities alone', async () => {
            await seedMenuVersion();

            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush([...mockVersions, { cache_name: 'menu', version: '2025-01-02T00:00:00Z' }]);
            const result = await result$;
            expect(result.menuNeedsRefresh).toBe(true);
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should flag nothing when a database has no menu row yet', async () => {
            await seedMenuVersion();

            const result$ = firstValueFrom(service.checkForUpdates());

            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(mockVersions);
            const result = await result$;
            expect(result.menuNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });

        it('should detect when only the report registry changed', async () => {
            const seed$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush([
                ...mockVersions,
                { cache_name: 'reports', version: '2025-01-01T00:00:00Z' }
            ]);
            await seed$;

            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush([
                ...mockVersions,
                { cache_name: 'reports', version: '2025-01-02T00:00:00Z' }
            ]);
            const result = await result$;
            expect(result.reportsNeedsRefresh).toBe(true);
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.menuNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should flag no report change on an instance without a reports row', async () => {
            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(mockVersions);
            const result = await result$;
            expect(result.reportsNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });

        /** A second check that records the menu version, after the init in beforeEach. */
        async function seedMenuVersion(): Promise<void> {
            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush([
                ...mockVersions,
                { cache_name: 'menu', version: '2025-01-01T00:00:00Z' }
            ]);
            await result$;
        }

        it('should flag nothing when a database has no statuses row yet', async () => {
            await seedKeyedVersions();

            const result$ = firstValueFrom(service.checkForUpdates());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(mockVersions);
            const result = await result$;
            expect(result.statusesNeedsRefresh).toBe(false);
            expect(result.categoriesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });

        /** A second check that records statuses and categories, after the init in beforeEach. */
        async function seedKeyedVersions(): Promise<void> {
            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush([
                ...mockVersions,
                { cache_name: 'statuses', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'categories', version: '2025-01-01T00:00:00Z' }
            ]);
            await result$;
        }
    });

    describe('instance_config tracking', () => {
        it('should detect when only instance_config changed', async () => {
            const init$ = firstValueFrom(service.init());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(mockVersions);
            await init$;

            const changed = mockVersions.map(v =>
                v.cache_name === 'instance_config' ? { ...v, version: '2025-01-02T00:00:00Z' } : v
            );
            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(changed);
            const result = await result$;

            expect(result.instanceConfigNeedsRefresh).toBe(true);
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.profileExtensionsNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should not flag a refresh when the row is absent (older database)', async () => {
            const init$ = firstValueFrom(service.init());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(mockVersions);
            await init$;

            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions')
                .flush(mockVersions.filter(v => v.cache_name !== 'instance_config'));
            const result = await result$;

            expect(result.instanceConfigNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });
    });

    describe('translations tracking', () => {
        const withTranslations = (version: string): CacheVersion[] =>
            [...mockVersions, { cache_name: 'translations', version }];

        async function check(rows: CacheVersion[]) {
            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(rows);
            return result$;
        }

        it('should record the first translations version without flagging it', async () => {
            const init$ = firstValueFrom(service.init());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(mockVersions);
            await init$;

            const result = await check(withTranslations('2025-01-01T00:00:00Z'));

            expect(result.translationsNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });

        it('should flag a translations change alone', async () => {
            const init$ = firstValueFrom(service.init());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(withTranslations('2025-01-01T00:00:00Z'));
            await init$;

            const result = await check(withTranslations('2025-01-02T00:00:00Z'));

            expect(result.translationsNeedsRefresh).toBe(true);
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.menuNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should not flag the same change twice', async () => {
            const init$ = firstValueFrom(service.init());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(withTranslations('2025-01-01T00:00:00Z'));
            await init$;
            await check(withTranslations('2025-01-02T00:00:00Z'));

            const result = await check(withTranslations('2025-01-02T00:00:00Z'));

            expect(result.translationsNeedsRefresh).toBe(false);
        });

        it('should forget the translations version on reset()', async () => {
            const init$ = firstValueFrom(service.init());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(withTranslations('2025-01-01T00:00:00Z'));
            await init$;

            service.reset();
            const result = await check(withTranslations('2025-01-02T00:00:00Z'));

            expect(result.translationsNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });
    });

    describe('derived roles tracking', () => {
        const withRoles = (version: string): CacheVersion[] =>
            [...mockVersions, { cache_name: 'roles', version }];

        async function check(rows: CacheVersion[]) {
            const result$ = firstValueFrom(service.checkForUpdates());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(rows);
            return result$;
        }

        async function initWith(rows: CacheVersion[]) {
            const init$ = firstValueFrom(service.init());
            httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions').flush(rows);
            await init$;
        }

        // md5('') and md5('active_client'): the fingerprint is opaque, never a date
        const NONE = 'd41d8cd98f00b204e9800998ecf8427e';
        const ACTIVE = '5c0b6a4b1f4f9d3c4e0b1a6f2d7c8e91';

        it('should flag a change of the derived role fingerprint alone', async () => {
            await initWith(withRoles(NONE));

            const result = await check(withRoles(ACTIVE));

            expect(result.rolesNeedsRefresh).toBe(true);
            expect(result.entitiesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(true);
        });

        it('should seed the first fingerprint without flagging it', async () => {
            await initWith(mockVersions);

            const result = await check(withRoles(ACTIVE));

            expect(result.rolesNeedsRefresh).toBe(false);
            expect(result.hasChanges).toBe(false);
        });

        it('should flag nothing on an instance without a roles row', async () => {
            await initWith(mockVersions);

            const result = await check(mockVersions);

            expect(result.rolesNeedsRefresh).toBe(false);
        });

        it('should forget the fingerprint on reset()', async () => {
            await initWith(withRoles(NONE));

            service.reset();
            const result = await check(withRoles(ACTIVE));

            expect(result.rolesNeedsRefresh).toBe(false);
        });
    });

    describe('reset()', () => {
        it('should clear cached versions', async () => {
            // Initialize first
            const result$ = firstValueFrom(service.init());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(mockVersions);
            await result$;
            // Verify versions are set
            let currentVersions = service.getCurrentVersions();
            expect(currentVersions.entities).toBe('2025-01-01T00:00:00Z');
            expect(currentVersions.properties).toBe('2025-01-01T00:00:00Z');

            // Reset
            service.reset();

            // Verify versions are cleared
            currentVersions = service.getCurrentVersions();
            expect(currentVersions.entities).toBeNull();
            expect(currentVersions.properties).toBeNull();
        });
    });

    describe('getCurrentVersions()', () => {
        it('should return null versions before initialization', () => {
            const versions = service.getCurrentVersions();
            expect(versions.entities).toBeNull();
            expect(versions.properties).toBeNull();
        });

        it('should return stored versions after initialization', async () => {
            const result$ = firstValueFrom(service.init());

            const req = httpMock.expectOne(testPostgrestUrl + 'schema_cache_versions');
            req.flush(mockVersions);
            await result$;
            const versions = service.getCurrentVersions();
            expect(versions.entities).toBe('2025-01-01T00:00:00Z');
            expect(versions.properties).toBe('2025-01-01T00:00:00Z');
        });
    });
});
