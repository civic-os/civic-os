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
import { computed, effect, provideZonelessChangeDetection, signal, WritableSignal } from '@angular/core';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { AuthService } from './auth.service';
import { DataService } from './data.service';
import { SchemaService } from './schema.service';
import { AnalyticsService } from './analytics.service';
import { ImpersonationService } from './impersonation.service';
import { KEYCLOAK_EVENT_SIGNAL, KeycloakEventType, KeycloakEvent } from 'keycloak-angular';
import Keycloak from 'keycloak-js';
import { of, Subject, throwError } from 'rxjs';
import { settle } from '../testing/await-http';
import { advanceTime, useFakeTimeInEachTest } from '../testing/fake-time';

describe('AuthService', () => {
    // Fixed real-time waits raced debounces, polling and change-detection
    // scheduling under CPU starvation; every test runs on fake time
    // (testing/fake-time.ts) and advances it instead.
    useFakeTimeInEachTest();

    let service: AuthService;
    let keycloakEventSignal: WritableSignal<KeycloakEvent>;
    let mockKeycloak: any;
    let mockAnalytics: any;
    let mockImpersonation: any;

    beforeEach(() => {
        keycloakEventSignal = signal<KeycloakEvent>({ type: KeycloakEventType.KeycloakAngularNotInitialized, args: undefined });

        mockKeycloak = {
            login: vi.fn().mockName("Keycloak.login"),
            logout: vi.fn().mockName("Keycloak.logout"),
            updateToken: vi.fn().mockName("Keycloak.updateToken"),
            tokenParsed: { sub: 'user-123', realm_access: { roles: ['user', 'admin'] } }
        };
        mockKeycloak.updateToken.mockResolvedValue(true);
        mockKeycloak.login.mockResolvedValue();

        mockAnalytics = {
            trackEvent: vi.fn().mockName("AnalyticsService.trackEvent"),
            setUserId: vi.fn().mockName("AnalyticsService.setUserId"),
            resetUserId: vi.fn().mockName("AnalyticsService.resetUserId")
        };

        mockImpersonation = {
            stopImpersonation: vi.fn().mockName("ImpersonationService.stopImpersonation"),
            isActive: signal(false),
            impersonatedRoles: signal([])
        };
        mockImpersonation.stopImpersonation.mockReturnValue(of(true));

        const mockDataService = {
            refreshCurrentUser: vi.fn().mockName("DataService.refreshCurrentUser")
        };
        mockDataService.refreshCurrentUser.mockReturnValue(of({ success: true }));

        const mockSchemaService = {
            refreshCache: vi.fn().mockName("SchemaService.refreshCache")
        };

        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr()),
                provideHttpClientTesting(),
                AuthService,
                { provide: KEYCLOAK_EVENT_SIGNAL, useValue: keycloakEventSignal },
                { provide: Keycloak, useValue: mockKeycloak },
                { provide: DataService, useValue: mockDataService },
                { provide: SchemaService, useValue: mockSchemaService },
                { provide: AnalyticsService, useValue: mockAnalytics },
                { provide: ImpersonationService, useValue: mockImpersonation }
            ]
        });

        service = TestBed.inject(AuthService);
        TestBed.flushEffects();
    });

    it('should be created', () => {
        expect(service).toBeTruthy();
    });

    describe('sign-in refresh (v0.95.0)', () => {
        it('marks the refresh returned once refresh_current_user() answers', () => {
            const data = TestBed.inject(DataService) as any;
            const reply = new Subject<{ success: boolean }>();
            data.refreshCurrentUser.mockReturnValue(reply);

            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            expect(service.userRefreshed()).toBe(false);

            reply.next({ success: true });
            expect(service.userRefreshed()).toBe(true);
        });

        it('loads permissions only after refresh_current_user() answers (derived roles, v0.101.0)', () => {
            const data = TestBed.inject(DataService) as any;
            const reply = new Subject<{ success: boolean }>();
            data.refreshCurrentUser.mockReturnValue(reply);

            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            TestBed.inject(HttpTestingController).expectNone(r => r.url.includes('rpc/get_current_user_permissions'));

            reply.next({ success: true });
            TestBed.inject(HttpTestingController).expectOne(r => r.url.includes('rpc/get_current_user_permissions')).flush([]);
            expect(service.permissionsLoaded()).toBe(true);
        });

        it('still loads permissions when the refresh fails', () => {
            const data = TestBed.inject(DataService) as any;
            data.refreshCurrentUser.mockReturnValue(throwError(() => new Error('network')));
            vi.spyOn(console, 'error').mockImplementation(() => {});

            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();

            TestBed.inject(HttpTestingController).expectOne(r => r.url.includes('rpc/get_current_user_permissions')).flush([]);
        });

        it('marks it returned when the refresh fails, so nothing waits forever', () => {
            const data = TestBed.inject(DataService) as any;
            data.refreshCurrentUser.mockReturnValue(throwError(() => new Error('network')));
            vi.spyOn(console, 'error').mockImplementation(() => {});

            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            expect(service.userRefreshed()).toBe(true);
        });

        it('clears it on logout, so the next sign-in waits again', () => {
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            expect(service.userRefreshed()).toBe(true);

            keycloakEventSignal.set({ type: KeycloakEventType.AuthLogout, args: undefined });
            TestBed.flushEffects();
            expect(service.userRefreshed()).toBe(false);
        });
    });

    describe('AuthRefreshError handler', () => {
        beforeEach(() => {
            // Authenticate the user via Ready event
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            expect(service.authenticated()).toBe(true);
        });

        it('should set authenticated to false on AuthRefreshError', () => {
            keycloakEventSignal.set({ type: KeycloakEventType.AuthRefreshError, args: undefined });
            TestBed.flushEffects();

            expect(service.authenticated()).toBe(false);
        });

        it('should clear realUserRoles on AuthRefreshError', () => {
            expect(service.realUserRoles().length).toBeGreaterThan(0);

            keycloakEventSignal.set({ type: KeycloakEventType.AuthRefreshError, args: undefined });
            TestBed.flushEffects();

            expect(service.realUserRoles()).toEqual([]);
        });

        it('should track RefreshError analytics event', () => {
            keycloakEventSignal.set({ type: KeycloakEventType.AuthRefreshError, args: undefined });
            TestBed.flushEffects();

            expect(mockAnalytics.trackEvent).toHaveBeenCalledWith('Auth', 'RefreshError');
        });

        it('should clear impersonation on AuthRefreshError', () => {
            mockImpersonation.stopImpersonation.mockClear();

            keycloakEventSignal.set({ type: KeycloakEventType.AuthRefreshError, args: undefined });
            TestBed.flushEffects();

            expect(mockImpersonation.stopImpersonation).toHaveBeenCalled();
        });

        it('should NOT call keycloak.login() on AuthRefreshError', () => {
            mockKeycloak.login.mockClear();

            keycloakEventSignal.set({ type: KeycloakEventType.AuthRefreshError, args: undefined });
            TestBed.flushEffects();

            expect(mockKeycloak.login).not.toHaveBeenCalled();
        });
    });

    describe('AuthError handler', () => {
        beforeEach(() => {
            // Authenticate the user via Ready event
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            expect(service.authenticated()).toBe(true);
        });

        it('should set authenticated to false on AuthError', () => {
            keycloakEventSignal.set({ type: KeycloakEventType.AuthError, args: { error: 'invalid_grant', error_description: 'Code not valid' } });
            TestBed.flushEffects();

            expect(service.authenticated()).toBe(false);
        });

        it('should clear realUserRoles on AuthError', () => {
            expect(service.realUserRoles().length).toBeGreaterThan(0);

            keycloakEventSignal.set({ type: KeycloakEventType.AuthError, args: { error: 'invalid_grant', error_description: 'Code not valid' } });
            TestBed.flushEffects();

            expect(service.realUserRoles()).toEqual([]);
        });

        it('should track AuthError analytics event', () => {
            keycloakEventSignal.set({ type: KeycloakEventType.AuthError, args: { error: 'invalid_grant', error_description: 'Code not valid' } });
            TestBed.flushEffects();

            expect(mockAnalytics.trackEvent).toHaveBeenCalledWith('Auth', 'AuthError');
        });

        it('should clear impersonation on AuthError', () => {
            mockImpersonation.stopImpersonation.mockClear();

            keycloakEventSignal.set({ type: KeycloakEventType.AuthError, args: { error: 'invalid_grant', error_description: 'Code not valid' } });
            TestBed.flushEffects();

            expect(mockImpersonation.stopImpersonation).toHaveBeenCalled();
        });

        it('should handle AuthError when user is not yet authenticated', () => {
            // Reset to unauthenticated state
            service.authenticated.set(false);
            service.realUserRoles.set([]);

            keycloakEventSignal.set({ type: KeycloakEventType.AuthError, args: { error: 'invalid_grant', error_description: 'Code not valid' } });
            TestBed.flushEffects();

            expect(service.authenticated()).toBe(false);
            expect(service.realUserRoles()).toEqual([]);
            expect(mockAnalytics.trackEvent).toHaveBeenCalledWith('Auth', 'AuthError');
        });
    });

    describe('visibility change listener', () => {
        beforeEach(() => {
            // Authenticate the user
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
        });

        it('should call updateToken when tab becomes visible and user is authenticated', () => {
            mockKeycloak.updateToken.mockClear();
            vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');

            document.dispatchEvent(new Event('visibilitychange'));

            expect(mockKeycloak.updateToken).toHaveBeenCalledWith(30);
        });

        it('should not call updateToken when tab is hidden', () => {
            mockKeycloak.updateToken.mockClear();
            vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden');

            document.dispatchEvent(new Event('visibilitychange'));

            expect(mockKeycloak.updateToken).not.toHaveBeenCalled();
        });

        it('should not call updateToken when user is not authenticated', () => {
            service.authenticated.set(false);
            mockKeycloak.updateToken.mockClear();
            vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');

            document.dispatchEvent(new Event('visibilitychange'));

            expect(mockKeycloak.updateToken).not.toHaveBeenCalled();
        });

        it('should call login() when token refresh fails on visibility change', async () => {
            mockKeycloak.login.mockClear();
            mockKeycloak.updateToken.mockRejectedValue(new Error('refresh failed'));
            vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');

            document.dispatchEvent(new Event('visibilitychange'));
            await advanceTime(0);

            expect(mockKeycloak.login).toHaveBeenCalled();
        });

        it('should track VisibilityRefreshFailed analytics event on refresh failure', async () => {
            mockKeycloak.updateToken.mockRejectedValue(new Error('refresh failed'));
            vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');

            document.dispatchEvent(new Event('visibilitychange'));
            await advanceTime(0);

            expect(mockAnalytics.trackEvent).toHaveBeenCalledWith('Auth', 'VisibilityRefreshFailed');
        });
    });

    describe('permission cache', () => {
        let httpTesting: HttpTestingController;

        beforeEach(() => {
            httpTesting = TestBed.inject(HttpTestingController);
        });

        afterEach(() => {
            httpTesting.verify();
        });

        it('should load permissions on authenticated Ready event', async () => {
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();

            const req = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));
            req.flush([
                { table_name: 'issues', permission: 'read' },
                { table_name: 'issues', permission: 'create' }
            ]);
            await settle();

            expect(service.hasPermission('issues', 'read')).toBe(true);
            expect(service.hasPermission('issues', 'create')).toBe(true);
            expect(service.hasPermission('issues', 'delete')).toBe(false);
            expect(service.permissionsLoaded()).toBe(true);
        });

        it('should return false for uncached tables', async () => {
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();

            const req = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));
            req.flush([{ table_name: 'issues', permission: 'read' }]);
            await settle();

            expect(service.hasPermission('nonexistent_table', 'read')).toBe(false);
        });

        it('should return false before permissions are loaded', () => {
            expect(service.hasPermission('issues', 'read')).toBe(false);
            expect(service.permissionsLoaded()).toBe(false);
        });

        it('should clear cache on logout', async () => {
            // First authenticate and load permissions
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            const req = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));
            req.flush([{ table_name: 'issues', permission: 'read' }]);
            await settle();
            expect(service.hasPermission('issues', 'read')).toBe(true);

            // Logout
            keycloakEventSignal.set({ type: KeycloakEventType.AuthLogout, args: undefined });
            TestBed.flushEffects();

            expect(service.hasPermission('issues', 'read')).toBe(false);
            expect(service.permissionsLoaded()).toBe(false);
        });

        it('should refresh permissions when refreshPermissions() is called', async () => {
            // First authenticate and load permissions
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            const req1 = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));
            req1.flush([{ table_name: 'issues', permission: 'read' }]);
            await settle();
            expect(service.hasPermission('issues', 'read')).toBe(true);

            // Refresh
            service.refreshPermissions();
            const req2 = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));
            req2.flush([
                { table_name: 'issues', permission: 'read' },
                { table_name: 'issues', permission: 'delete' }
            ]);
            await settle();

            expect(service.hasPermission('issues', 'delete')).toBe(true);
        });

        /**
         * REGRESSION: Reactive loop prevention (v0.40.0 hotfix)
         *
         * Root cause: The Keycloak event effect() called loadPermissions(), which
         * reads permissionsLoading() as a guard check. Without untracked(), Angular
         * registered permissionsLoading as an effect dependency. When loadPermissions()
         * set permissionsLoading(true), the effect re-ran. When the HTTP response
         * arrived and set permissionsLoading(false) + permissionsCache(new Map),
         * the effect re-ran again — firing another HTTP request → infinite loop.
         *
         * Fix: Wrap the entire effect body (after keycloakSignal read) in untracked()
         * so only keycloakSignal changes trigger re-execution.
         */
        it('should NOT re-fire permissions HTTP request when cache updates (regression: reactive loop)', async () => {
            // Trigger Ready → authenticated → loadPermissions fires
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();

            // First request: loadPermissions() fires after Ready event
            const req = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));

            // Flush the response — this writes to permissionsCache, permissionsLoaded, permissionsLoading.
            // In the buggy version, these writes re-triggered the effect → second HTTP request.
            req.flush([{ table_name: 'issues', permission: 'read' }]);
            await settle();
            TestBed.flushEffects();

            // Verify: NO additional permissions requests were fired.
            // If this expectNone fails, the reactive loop bug has regressed.
            httpTesting.expectNone(r => r.url.includes('rpc/get_current_user_permissions'), 'permissions HTTP request should fire exactly once, not loop');
            expect(service.permissionsLoaded()).toBe(true);
        });

        it('hasPermission() should not create reactive dependency when called inside effect()', async () => {
            // Authenticate and load permissions
            keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
            TestBed.flushEffects();
            const req = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));
            req.flush([{ table_name: 'issues', permission: 'read' }]);
            await settle();

            // hasPermission uses untracked() internally, so reading it from within
            // a component's effect() should NOT make permissionsCache a dependency.
            // The returned value is a point-in-time snapshot.
            const result = service.hasPermission('issues', 'read');
            expect(result).toBe(true);

            // Refresh cache to change the underlying signal
            service.refreshPermissions();
            const req2 = httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'));
            req2.flush([]);
            await settle();

            // Value changed, but callers holding the old boolean aren't re-notified
            // (that's by design — callers use computed() for reactivity)
            expect(service.hasPermission('issues', 'read')).toBe(false);
        });

        describe('permission() tracked signal (issue #148)', () => {
            async function loadPermissions(rows: { table_name: string; permission: string }[]) {
                keycloakEventSignal.set({ type: KeycloakEventType.Ready, args: true });
                TestBed.flushEffects();
                httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions')).flush(rows);
                await settle();
            }

            it('updates a computed() created before the permissions load', async () => {
                const canRead = computed(() => service.permission('issues', 'read')());
                expect(canRead()).toBe(false);

                await loadPermissions([{ table_name: 'issues', permission: 'read' }]);

                expect(canRead()).toBe(true);
            });

            it('follows a refresh and a logout', async () => {
                const canDelete = service.permission('issues', 'delete');
                await loadPermissions([{ table_name: 'issues', permission: 'read' }]);
                expect(canDelete()).toBe(false);

                service.refreshPermissions();
                httpTesting.expectOne(r => r.url.includes('rpc/get_current_user_permissions'))
                    .flush([{ table_name: 'issues', permission: 'delete' }]);
                await settle();
                expect(canDelete()).toBe(true);

                keycloakEventSignal.set({ type: KeycloakEventType.AuthLogout, args: undefined });
                TestBed.flushEffects();
                expect(canDelete()).toBe(false);
            });

            it('returns one signal per table and permission', () => {
                expect(service.permission('issues', 'read')).toBe(service.permission('issues', 'read'));
                expect(service.permission('issues', 'read')).not.toBe(service.permission('issues', 'create'));
                expect(service.permission('issues:notes', 'read')).not.toBe(service.permission('issues', 'notes:read'));
            });

            it('does not re-fire the permissions request when an effect reads it', async () => {
                const seen: boolean[] = [];
                const ref = TestBed.runInInjectionContext(() =>
                    effect(() => { seen.push(service.permission('issues', 'read')()); }));
                TestBed.flushEffects();

                await loadPermissions([{ table_name: 'issues', permission: 'read' }]);
                TestBed.flushEffects();

                httpTesting.expectNone(r => r.url.includes('rpc/get_current_user_permissions'));
                expect(seen).toEqual([false, true]);
                ref.destroy();
            });
        });
    });
});
