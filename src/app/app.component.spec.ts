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
import { computed, provideZonelessChangeDetection, signal } from '@angular/core';
import { provideRouter, Router } from '@angular/router';
import { provideHttpClient, withXhr } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { AppComponent } from './app.component';
import { ConfigService } from './services/config.service';
import { SchemaService } from './services/schema.service';
import { AuthService } from './services/auth.service';
import { MaintenanceService } from './services/maintenance.service';
import { ThemeService } from './services/theme.service';
import { AnalyticsService } from './services/analytics.service';
import { ImpersonationService } from './services/impersonation.service';
import { SwUpdate } from '@angular/service-worker';
import { Location } from '@angular/common';
import { of, Subject } from 'rxjs';
import { settle } from './testing/await-http';

const LATE_REQUEST_URLS = /\/(schema_properties|schema_m2m_properties|schema_dimensions|schema_menu_nodes|notification_preferences|rpc\/get_dashboards)(\?|$)/;

describe('AppComponent', () => {
    let mockAuthService: any;
    let mockMaintenanceService: any;
    let mockThemeService: any;
    let mockAnalyticsService: any;
    let mockImpersonationService: any;
    let httpMock: HttpTestingController;

    beforeEach(async () => {
        mockAuthService = {
            isAdmin: vi.fn().mockName("AuthService.isAdmin"),
            hasRole: vi.fn().mockName("AuthService.hasRole"),
            authenticated: vi.fn().mockName("AuthService.authenticated"),
            hasPermission: vi.fn().mockName("AuthService.hasPermission"),
            isRealAdmin: vi.fn().mockName("AuthService.isRealAdmin"),
            // The settings modal reads notification preferences for the current user (#127).
            getCurrentUserId: vi.fn().mockName("AuthService.getCurrentUserId").mockReturnValue(of(null)),
            permissionsLoaded: signal(true),
            userRefreshed: signal(true),
            userRoles: []
        };
        // Like the real permission(): tracked, and re-read when the permissions load. Tests set
        // hasPermission's implementation and flip permissionsLoaded.
        mockAuthService.permission = (table: string, permission: string) => computed(() => {
            mockAuthService.permissionsLoaded();
            return mockAuthService.hasPermission(table, permission);
        });
        mockAuthService.authenticated.mockReturnValue(false);
        // Default hasPermission to return false (synchronous boolean)
        mockAuthService.hasPermission.mockReturnValue(false);
        // Default isRealAdmin to return false
        mockAuthService.isRealAdmin.mockReturnValue(false);

        // Mock ThemeService with signal
        const themeSignal = signal('corporate');
        mockThemeService = {
            setTheme: vi.fn().mockName("ThemeService.setTheme"),
            getMapTileConfig: vi.fn().mockName("ThemeService.getMapTileConfig"),
            theme: themeSignal,
            isDark: signal(false)
        };

        // Mock AnalyticsService
        mockAnalyticsService = {
            trackPageView: vi.fn().mockName("AnalyticsService.trackPageView"),
            trackEvent: vi.fn().mockName("AnalyticsService.trackEvent"),
            getUserPreference: vi.fn().mockName("AnalyticsService.getUserPreference")
        };
        mockAnalyticsService.getUserPreference.mockReturnValue(true);

        // Mock ImpersonationService with signal
        mockImpersonationService = {
            startImpersonation: vi.fn().mockName("ImpersonationService.startImpersonation"),
            stopImpersonation: vi.fn().mockName("ImpersonationService.stopImpersonation"),
            isActive: signal(false),
            impersonatedRoles: signal<string[]>([]),
            headerValue: signal<string | null>(null)
        };

        // Mock MaintenanceService with signals
        mockMaintenanceService = {
            mode: signal('off'),
            message: signal(null),
            isReadOnly: signal(false),
            isFullMaintenance: signal(false),
            isActive: signal(false),
            isAdminBypassing: signal(false),
            updateFromHeader: vi.fn(),
            updateFromError: vi.fn()
        };

        await TestBed.configureTestingModule({
            imports: [AppComponent],
            providers: [
                provideZonelessChangeDetection(),
                provideRouter([]),
                provideHttpClient(withXhr()),
                provideHttpClientTesting(),
                { provide: AuthService, useValue: mockAuthService },
                { provide: MaintenanceService, useValue: mockMaintenanceService },
                { provide: ThemeService, useValue: mockThemeService },
                { provide: AnalyticsService, useValue: mockAnalyticsService },
                { provide: ImpersonationService, useValue: mockImpersonationService },
                { provide: SwUpdate, useValue: { isEnabled: false, versionUpdates: new Subject() } }
            ]
        }).compileComponents();

        httpMock = TestBed.inject(HttpTestingController);
    });

    afterEach(async () => {
        // The core delivers responses a few microtasks after flush(), and the zoneless render scheduled by
        // createComponent() runs in that gap, so the menu, dashboard selector and settings modal subscribe and
        // issue the requests below after the test body ended. They are answered by URL so their promises settle;
        // any other outstanding request still fails verify().
        await settle();
        httpMock.match(r => LATE_REQUEST_URLS.test(r.url)).forEach(r => r.flush([]));
        await settle();
        httpMock.verify();
        // Clean up data-theme attribute to prevent test pollution
        document.documentElement.removeAttribute('data-theme');
    });

    it('should create the app', () => {
        const fixture = TestBed.createComponent(AppComponent);
        const app = fixture.componentInstance;

        // Handle HTTP requests made during component initialization (may be multiple)
        const schemaEntitiesReqs = httpMock.match(req => req.url.includes('schema_entities'));
        schemaEntitiesReqs.forEach(req => req.flush([]));

        // Handle version check request (VersionService.init())
        const versionReqs = httpMock.match(req => req.url.includes('schema_cache_versions'));
        versionReqs.forEach(req => req.flush([
            { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
            { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
            { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
        ]));

        // Handle dashboard requests from DashboardSelectorComponent
        const dashboardReqs = httpMock.match(req => req.url.includes('rpc/get_dashboards'));
        dashboardReqs.forEach(req => req.flush([]));

        // Handle constraint messages request (SchemaService.init())
        const constraintMsgsReqs = httpMock.match(req => req.url.includes('constraint_messages'));
        constraintMsgsReqs.forEach(req => req.flush([]));

        expect(app).toBeTruthy();
    });

    it(`should have the default app title`, () => {
        const fixture = TestBed.createComponent(AppComponent);
        const app = fixture.componentInstance;

        // Handle HTTP requests made during component initialization (may be multiple)
        const schemaEntitiesReqs = httpMock.match(req => req.url.includes('schema_entities'));
        schemaEntitiesReqs.forEach(req => req.flush([]));

        // Handle version check request (VersionService.init())
        const versionReqs = httpMock.match(req => req.url.includes('schema_cache_versions'));
        versionReqs.forEach(req => req.flush([
            { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
            { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
            { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
        ]));

        // Handle dashboard requests from DashboardSelectorComponent
        const dashboardReqs = httpMock.match(req => req.url.includes('rpc/get_dashboards'));
        dashboardReqs.forEach(req => req.flush([]));

        // Handle constraint messages request (SchemaService.init())
        const constraintMsgsReqs = httpMock.match(req => req.url.includes('constraint_messages'));
        constraintMsgsReqs.forEach(req => req.flush([]));

        expect(app.appTitle()).toEqual('Civic OS');
    });

    describe('document.title follows the configured app title', () => {
        function createAndSettle() {
            const fixture = TestBed.createComponent(AppComponent);
            httpMock.match(() => true).forEach(req => {
                if (!req.cancelled) req.flush([]);
            });
            TestBed.tick();
            return fixture;
        }

        it('should replace the whole title when it is the bare app title', () => {
            createAndSettle();
            const config = TestBed.inject(ConfigService) as any;
            document.title = 'Civic OS';
            config.values.set({ app_title: 'Springfield Portal' });
            TestBed.tick();
            expect(document.title).toBe('Springfield Portal');
        });

        it('should replace only the suffix of a page title', () => {
            createAndSettle();
            const config = TestBed.inject(ConfigService) as any;
            document.title = 'Issues - Civic OS';
            config.values.set({ app_title: 'Springfield Portal' });
            TestBed.tick();
            expect(document.title).toBe('Issues - Springfield Portal');
        });

        it('should leave an unrelated title alone', () => {
            createAndSettle();
            const config = TestBed.inject(ConfigService) as any;
            document.title = 'Something else';
            config.values.set({ app_title: 'Springfield Portal' });
            TestBed.tick();
            expect(document.title).toBe('Something else');
        });
    });

    describe('menu refresh on role changes', () => {
        it('refetches the menu when impersonation starts or stops, not on the first run', async () => {
            TestBed.createComponent(AppComponent);
            httpMock.match(() => true).forEach(req => {
                if (!req.cancelled) req.flush([]);
            });
            const schema = TestBed.inject(SchemaService);
            const refresh = vi.spyOn(schema, 'refreshMenuCache').mockImplementation(() => undefined);
            TestBed.tick();
            expect(refresh).not.toHaveBeenCalled();
            mockImpersonationService.headerValue.set('user');
            TestBed.tick();
            expect(refresh).toHaveBeenCalledTimes(1);
            mockImpersonationService.headerValue.set(null);
            TestBed.tick();
            expect(refresh).toHaveBeenCalledTimes(2);
            // The role change also refetches the dashboard list (DashboardService), cancelling the earlier fetch
            await settle();
            httpMock.match(() => true).forEach(req => {
                if (!req.cancelled) req.flush([]);
            });
        });
    });

    describe('Theme Integration', () => {
        it('should inject ThemeService', () => {
            const fixture = TestBed.createComponent(AppComponent);
            const app = fixture.componentInstance;

            // Handle HTTP requests
            const schemaEntitiesReqs = httpMock.match(req => req.url.includes('schema_entities'));
            schemaEntitiesReqs.forEach(req => req.flush([]));
            const versionReqs = httpMock.match(req => req.url.includes('schema_cache_versions'));
            versionReqs.forEach(req => req.flush([
                { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
            ]));
            const dashboardReqs = httpMock.match(req => req.url.includes('rpc/get_dashboards'));
            dashboardReqs.forEach(req => req.flush([]));
            const constraintMsgsReqs = httpMock.match(req => req.url.includes('constraint_messages'));
            constraintMsgsReqs.forEach(req => req.flush([]));

            expect(app.themeService).toBe(mockThemeService);
        });

        it('should render palette icon button for theme picker', () => {
            const fixture = TestBed.createComponent(AppComponent);
            fixture.detectChanges();

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            const compiled = fixture.nativeElement as HTMLElement;
            const paletteButton = compiled.querySelector('button[aria-label="Change theme"]');

            expect(paletteButton).toBeTruthy();
            // Old theme dropdown should no longer exist
            expect(compiled.querySelectorAll('.theme-controller').length).toBe(0);
        });

        it('should open settings modal on Colors tab when palette button is clicked', () => {
            const fixture = TestBed.createComponent(AppComponent);
            const app = fixture.componentInstance;
            fixture.detectChanges();

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            const compiled = fixture.nativeElement as HTMLElement;
            const paletteButton = compiled.querySelector('button[aria-label="Change theme"]') as HTMLButtonElement;

            paletteButton.click();

            expect(app.showSettingsModal()).toBe(true);
            expect(app.settingsInitialTab()).toBe('colors');
        });

        it('should default settingsInitialTab to preferences', () => {
            const fixture = TestBed.createComponent(AppComponent);
            const app = fixture.componentInstance;

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            expect(app.settingsInitialTab()).toBe('preferences');

            // Profile menu "Preferences" keeps the default
            app.openSettings();
            expect(app.settingsInitialTab()).toBe('preferences');
        });
    });

    /**
     * Helper to create component with specific initial router URL
     */
    function createComponentWithUrl(url: string) {
        const router = TestBed.inject(Router);
        vi.spyOn(router, 'url', 'get').mockReturnValue(url);

        const fixture = TestBed.createComponent(AppComponent);
        const app = fixture.componentInstance;

        // Handle HTTP requests
        const schemaEntitiesReqs = httpMock.match(req => req.url.includes('schema_entities'));
        schemaEntitiesReqs.forEach(req => req.flush([]));
        const versionReqs = httpMock.match(req => req.url.includes('schema_cache_versions'));
        versionReqs.forEach(req => req.flush([
            { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
            { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
            { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
        ]));
        const dashboardReqs = httpMock.match(req => req.url.includes('rpc/get_dashboards'));
        dashboardReqs.forEach(req => req.flush([]));
        const constraintMsgsReqs = httpMock.match(req => req.url.includes('constraint_messages'));
        constraintMsgsReqs.forEach(req => req.flush([]));

        return { fixture, app };
    }

    describe('isDashboardRoute detection', () => {

        it('should set isDashboardRoute to true when on home page', () => {
            const { app } = createComponentWithUrl('/');
            expect(app.isDashboardRoute()).toBe(true);
        });

        it('should set isDashboardRoute to true when on dashboard page', () => {
            const { app } = createComponentWithUrl('/dashboard/42');
            expect(app.isDashboardRoute()).toBe(true);
        });

        it('should set isDashboardRoute to false when on entity list page', () => {
            const { app } = createComponentWithUrl('/view/issues');
            expect(app.isDashboardRoute()).toBe(false);
        });

        it('should set isDashboardRoute to false when on management page', () => {
            const { app } = createComponentWithUrl('/entity-management');
            expect(app.isDashboardRoute()).toBe(false);
        });

        it('should set isDashboardRoute to false when on detail page', () => {
            const { app } = createComponentWithUrl('/view/issues/123');
            expect(app.isDashboardRoute()).toBe(false);
        });

        it('should set isDashboardRoute to false when on edit page', () => {
            const { app } = createComponentWithUrl('/edit/issues/123');
            expect(app.isDashboardRoute()).toBe(false);
        });
    });

    describe('isRouteActive', () => {
        describe('Home route', () => {
            it('should match home page', () => {
                const { app } = createComponentWithUrl('/');
                expect(app.isRouteActive('/')).toBe(true);
            });

            it('should match dashboard pages', () => {
                const { app } = createComponentWithUrl('/dashboard/42');
                expect(app.isRouteActive('/')).toBe(true);
            });

            it('should not match other routes', () => {
                const { app } = createComponentWithUrl('/view/issues');
                expect(app.isRouteActive('/')).toBe(false);
            });
        });

        describe('Entity routes', () => {
            it('should match list page (exact)', () => {
                const { app } = createComponentWithUrl('/view/issues');
                expect(app.isRouteActive('/view/issues')).toBe(true);
            });

            it('should match detail page (with ID)', () => {
                const { app } = createComponentWithUrl('/view/issues/123');
                expect(app.isRouteActive('/view/issues')).toBe(true);
            });

            it('should match create page for same entity', () => {
                const { app } = createComponentWithUrl('/create/issues');
                expect(app.isRouteActive('/view/issues')).toBe(true);
            });

            it('should match edit page for same entity', () => {
                const { app } = createComponentWithUrl('/edit/issues/123');
                expect(app.isRouteActive('/view/issues')).toBe(true);
            });

            it('should not match different entity', () => {
                const { app } = createComponentWithUrl('/view/users');
                expect(app.isRouteActive('/view/issues')).toBe(false);
            });

            it('should not match different entity create page', () => {
                const { app } = createComponentWithUrl('/create/users');
                expect(app.isRouteActive('/view/issues')).toBe(false);
            });

            it('should not match different entity edit page', () => {
                const { app } = createComponentWithUrl('/edit/users/456');
                expect(app.isRouteActive('/view/issues')).toBe(false);
            });
        });

        describe('Admin routes', () => {
            it('should match schema-erd page', () => {
                const { app } = createComponentWithUrl('/schema-erd');
                expect(app.isRouteActive('/schema-erd')).toBe(true);
            });

            it('should match entity-management page', () => {
                const { app } = createComponentWithUrl('/entity-management');
                expect(app.isRouteActive('/entity-management')).toBe(true);
            });

            it('should match property-management page', () => {
                const { app } = createComponentWithUrl('/property-management');
                expect(app.isRouteActive('/property-management')).toBe(true);
            });

            it('should match permissions page', () => {
                const { app } = createComponentWithUrl('/permissions');
                expect(app.isRouteActive('/permissions')).toBe(true);
            });

            it('should not match partial admin route names', () => {
                const { app } = createComponentWithUrl('/permissions');
                expect(app.isRouteActive('/entity-management')).toBe(false);
            });
        });
    });

    describe('Profile Menu Integration', () => {
        it('should expose getKeycloakAccountUrl helper to template', () => {
            const fixture = TestBed.createComponent(AppComponent);
            const app = fixture.componentInstance;

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            expect(app.getKeycloakAccountUrl).toBeDefined();
            expect(typeof app.getKeycloakAccountUrl).toBe('function');
        });

        it('should render Account Settings link when authenticated', () => {
            // Set authenticated to true
            mockAuthService.authenticated.mockReturnValue(true);

            const fixture = TestBed.createComponent(AppComponent);
            fixture.detectChanges();

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            const compiled = fixture.nativeElement as HTMLElement;
            const accountLink = compiled.querySelector('a[href*="/account"]') as HTMLAnchorElement;

            expect(accountLink).toBeTruthy();
            expect(accountLink.textContent).toContain('Account Settings');
        });

        it('should include referrer_uri parameter in Account Settings link', () => {
            mockAuthService.authenticated.mockReturnValue(true);

            const fixture = TestBed.createComponent(AppComponent);
            fixture.detectChanges();

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            const compiled = fixture.nativeElement as HTMLElement;
            const accountLink = compiled.querySelector('a[href*="/account"]') as HTMLAnchorElement;

            expect(accountLink).toBeTruthy();
            expect(accountLink.href).toContain('referrer_uri=');
        });

        it('should NOT render Account Settings link when not authenticated', () => {
            mockAuthService.authenticated.mockReturnValue(false);

            const fixture = TestBed.createComponent(AppComponent);
            fixture.detectChanges();

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            const compiled = fixture.nativeElement as HTMLElement;
            const accountLink = compiled.querySelector('a[href*="/account"]') as HTMLAnchorElement;

            // Should not find Account Settings link for unauthenticated users
            expect(accountLink).toBeNull();
        });

        it('should show Login link when not authenticated', () => {
            mockAuthService.authenticated.mockReturnValue(false);

            const fixture = TestBed.createComponent(AppComponent);
            fixture.detectChanges();

            // Handle HTTP requests
            const allReqs = httpMock.match(() => true);
            allReqs.forEach(req => {
                if (req.request.url.includes('schema_entities')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_properties')) {
                    req.flush([]);
                }
                else if (req.request.url.includes('schema_cache_versions')) {
                    req.flush([
                        { cache_name: 'entities', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'properties', version: '2025-01-01T00:00:00Z' },
                        { cache_name: 'constraint_messages', version: '2025-01-01T00:00:00Z' }
                    ]);
                }
                else if (req.request.url.includes('rpc/get_dashboards')) {
                    req.flush([]);
                } else if (/\/(constraint_messages|schema_m2m_properties|schema_dimensions|schema_menu_nodes)(\?|$)/.test(req.request.url)) {
                    req.flush([]);
                } else {
                    throw new Error('Unexpected request ' + req.request.url);
                }
            });

            const compiled = fixture.nativeElement as HTMLElement;
            // Look for the dropdown menu content (login is a pure-action <button>)
            const menuItems = compiled.querySelectorAll('.menu a, .menu button');
            const loginLink = Array.from(menuItems).find(link => link.textContent?.includes('Log In'));

            expect(loginLink).toBeTruthy();
        });
    });

    describe('Sidebar menu', () => {
        function flushStartup(menuStatus: number, entities: unknown[] = []) {
            httpMock.match(r => /\/(schema_cache_versions|rpc\/get_dashboards|constraint_messages|schema_properties|schema_m2m_properties|schema_dimensions)(\?|$)/.test(r.url))
                .forEach(r => r.flush([]));
            httpMock.match(r => r.url.includes('schema_entities')).forEach(r => r.flush(entities));
            httpMock.match(r => r.url.includes('schema_menu_nodes')).forEach(r =>
                menuStatus === 200 ? r.flush([]) : r.flush({ code: 'X' }, { status: menuStatus, statusText: 'Error' }));
        }

        it('renders Home and About, a retry notice and no entity links when the menu fails to load', async () => {
            vi.spyOn(console, 'error').mockReturnValue(undefined);
            const fixture = TestBed.createComponent(AppComponent);
            fixture.detectChanges();
            flushStartup(500, [{ table_name: 'secret', display_name: 'Secret', sort_order: 0 }]);
            await settle();
            fixture.detectChanges();

            const nav = (fixture.nativeElement as HTMLElement).querySelector('nav[aria-label="Sidebar"]') as HTMLElement;
            expect(nav).toBeTruthy();
            expect(nav.querySelector('a[href="/"]')).toBeTruthy();
            expect(nav.querySelector('a[href="/schema-editor"]')).toBeTruthy();
            expect(nav.querySelector('[role="alert"] button')).toBeTruthy();
            expect(nav.querySelector('a[href="/view/secret"]')).toBeNull();
        });

        it('renders entity links and the Data title when the menu has no heading', async () => {
            const fixture = TestBed.createComponent(AppComponent);
            fixture.detectChanges();
            flushStartup(200, [{ table_name: 'issue', display_name: 'Issue', sort_order: 0 }]);
            await settle();
            fixture.detectChanges();

            const nav = (fixture.nativeElement as HTMLElement).querySelector('nav[aria-label="Sidebar"]') as HTMLElement;
            expect(nav.querySelector('a[href="/view/issue"]')).toBeTruthy();
            expect(nav.textContent).toContain('Data');
            expect(nav.querySelector('[role="alert"]')).toBeNull();
        });

        describe('menu editor link', () => {
            async function sidebarFor(admin: boolean, permissions: string[]) {
                mockAuthService.isAdmin.mockReturnValue(admin);
                mockAuthService.hasPermission.mockImplementation(
                    (table: string, permission: string) => permissions.includes(`${table}:${permission}`));
                const fixture = TestBed.createComponent(AppComponent);
                fixture.detectChanges();
                flushStartup(200);
                await settle();
                fixture.detectChanges();
                return {
                    component: fixture.componentInstance,
                    link: (fixture.nativeElement as HTMLElement).querySelector('a[href="/admin/menu"]')
                };
            }

            it('shows for admins', async () => {
                const { component, link } = await sidebarFor(true, []);
                expect(link).toBeTruthy();
                expect(component.hasMenuAdminPermission()).toBe(true);
            });

            it('shows for a role granted metadata.menu_nodes:update, with the Admin section', async () => {
                const { component, link } = await sidebarFor(false, ['metadata.menu_nodes:update']);
                expect(link).toBeTruthy();
                expect(component.showAdminSection()).toBe(true);
            });

            it('is absent for a plain user', async () => {
                const { component, link } = await sidebarFor(false, []);
                expect(link).toBeNull();
                expect(component.showAdminSection()).toBe(false);
            });

            it('appears when the permissions load after the first render', async () => {
                const granted: string[] = [];
                mockAuthService.permissionsLoaded.set(false);
                const { component } = await sidebarFor(false, granted);
                expect(component.hasMenuAdminPermission()).toBe(false);

                granted.push('metadata.menu_nodes:update');
                mockAuthService.permissionsLoaded.set(true);
                expect(component.hasMenuAdminPermission()).toBe(true);
                expect(component.showAdminSection()).toBe(true);
            });
        });

        // Issue #148: each link rendered before the permissions arrived stayed hidden for the life of the app.
        describe('permission-gated admin links appear when the permissions load after the first render', () => {
            const entities = [
                { table_name: 'booking', display_name: 'Booking', sort_order: 0, payment_initiation_rpc: 'pay', supports_recurring: true }
            ];
            const cases: [string, string][] = [
                ['time_slot_series:read', '/admin/recurring-schedules'],
                ['payment_transactions:read', '/admin/payments'],
                ['files:read', '/admin/files'],
                ['metadata.statuses:update', '/admin/statuses'],
                ['metadata.instance_config:update', '/admin/config'],
                ['metadata.categories:update', '/admin/categories'],
                ['civic_os_users_private:update', '/admin/users'],
                ['static_assets:create', '/admin/static-assets'],
            ];

            for (const [grant, href] of cases) {
                it(`${href} (${grant})`, async () => {
                    const granted: string[] = [];
                    mockAuthService.isAdmin.mockReturnValue(false);
                    mockAuthService.permissionsLoaded.set(false);
                    mockAuthService.hasPermission.mockImplementation(
                        (table: string, permission: string) => granted.includes(`${table}:${permission}`));
                    const fixture = TestBed.createComponent(AppComponent);
                    fixture.detectChanges();
                    flushStartup(200, entities);
                    await settle();
                    fixture.detectChanges();
                    const link = () => (fixture.nativeElement as HTMLElement).querySelector(`a[href="${href}"]`);
                    expect(link()).toBeNull();

                    granted.push(grant);
                    mockAuthService.permissionsLoaded.set(true);
                    await fixture.whenStable();
                    fixture.detectChanges();
                    expect(link()).toBeTruthy();
                });
            }
        });
    });
});
