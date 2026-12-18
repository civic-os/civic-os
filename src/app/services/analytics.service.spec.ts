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
import { provideHttpClient, withXhr } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { AnalyticsService } from './analytics.service';
import { MatomoInitializerService, MatomoTracker } from 'ngx-matomo-client';
import { ConfigService } from './config.service';

describe('AnalyticsService', () => {
    let service: AnalyticsService;
    let mockTracker: any;
    let originalDoNotTrack: string | null;

    beforeEach(() => {
        // Save original DNT value
        originalDoNotTrack = navigator.doNotTrack;

        // Mock MatomoTracker
        mockTracker = {
            trackPageView: vi.fn().mockName("MatomoTracker.trackPageView"),
            trackEvent: vi.fn().mockName("MatomoTracker.trackEvent"),
            setUserId: vi.fn().mockName("MatomoTracker.setUserId"),
            resetUserId: vi.fn().mockName("MatomoTracker.resetUserId"),
            optUserOut: vi.fn().mockName("MatomoTracker.optUserOut"),
            forgetUserOptOut: vi.fn().mockName("MatomoTracker.forgetUserOptOut"),
            setCustomUrl: vi.fn().mockName("MatomoTracker.setCustomUrl")
        };

        // Clear localStorage
        localStorage.clear();

        // Mock runtime configuration with Matomo enabled
        (window as any).civicOsConfig = {
            matomo: {
                url: 'https://stats.civic-os.org',
                siteId: '7',
                enabled: true
            }
        };

        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                AnalyticsService,
                { provide: MatomoTracker, useValue: mockTracker }
            ]
        });

        service = TestBed.inject(AnalyticsService);
    });

    afterEach(() => {
        // Restore original DNT value
        Object.defineProperty(navigator, 'doNotTrack', {
            value: originalDoNotTrack,
            configurable: true
        });

        // Clean up mock
        delete (window as any).civicOsConfig;
        localStorage.clear();
    });

    describe('Service Setup', () => {
        it('should be created', () => {
            expect(service).toBeTruthy();
        });
    });

    describe('isEnabled()', () => {
        it('should return true when all conditions are met', () => {
            expect(service.isEnabled()).toBe(true);
        });

        it('should return false when user has opted out', () => {
            localStorage.setItem('analytics_enabled', 'false');
            expect(service.isEnabled()).toBe(false);
        });

        it('should return false when browser DNT is set to "1"', () => {
            Object.defineProperty(navigator, 'doNotTrack', {
                value: '1',
                configurable: true
            });
            expect(service.isEnabled()).toBe(false);
        });

        it('should return true when localStorage is not set (defaults to enabled)', () => {
            localStorage.removeItem('analytics_enabled');
            expect(service.isEnabled()).toBe(true);
        });

        it('should return true when localStorage is explicitly set to "true"', () => {
            localStorage.setItem('analytics_enabled', 'true');
            expect(service.isEnabled()).toBe(true);
        });
    });

    describe('setEnabled()', () => {
        it('should set localStorage to "true" when enabling', () => {
            service.setEnabled(true);
            expect(localStorage.getItem('analytics_enabled')).toBe('true');
        });

        it('should set localStorage to "false" when disabling', () => {
            service.setEnabled(false);
            expect(localStorage.getItem('analytics_enabled')).toBe('false');
        });

        it('should call forgetUserOptOut() when enabling', () => {
            service.setEnabled(true);
            expect(mockTracker.forgetUserOptOut).toHaveBeenCalled();
        });

        it('should call optUserOut() when disabling', () => {
            service.setEnabled(false);
            expect(mockTracker.optUserOut).toHaveBeenCalled();
        });

    });

    describe('getUserPreference()', () => {
        it('should return true when localStorage is not set (defaults to enabled)', () => {
            localStorage.removeItem('analytics_enabled');
            expect(service.getUserPreference()).toBe(true);
        });

        it('should return true when localStorage is "true"', () => {
            localStorage.setItem('analytics_enabled', 'true');
            expect(service.getUserPreference()).toBe(true);
        });

        it('should return false when localStorage is "false"', () => {
            localStorage.setItem('analytics_enabled', 'false');
            expect(service.getUserPreference()).toBe(false);
        });
    });

    describe('trackPageView()', () => {
        it('should call tracker.trackPageView() when enabled', () => {
            service.trackPageView();
            expect(mockTracker.trackPageView).toHaveBeenCalled();
        });

        it('should call tracker.trackPageView() with custom title', () => {
            service.trackPageView('/issues');
            expect(mockTracker.trackPageView).toHaveBeenCalledWith('/issues');
        });

        it('should not call tracker when disabled (user opt-out)', () => {
            localStorage.setItem('analytics_enabled', 'false');
            service.trackPageView();
            expect(mockTracker.trackPageView).not.toHaveBeenCalled();
        });

        it('should not call tracker when DNT is set', () => {
            Object.defineProperty(navigator, 'doNotTrack', {
                value: '1',
                configurable: true
            });
            service.trackPageView();
            expect(mockTracker.trackPageView).not.toHaveBeenCalled();
        });

    });

    describe('trackEvent()', () => {
        it('should call tracker.trackEvent() with all parameters', () => {
            service.trackEvent('Entity', 'Create', 'issues', 1);
            expect(mockTracker.trackEvent).toHaveBeenCalledWith('Entity', 'Create', 'issues', 1);
        });

        it('should call tracker.trackEvent() without optional parameters', () => {
            service.trackEvent('Entity', 'Create');
            expect(mockTracker.trackEvent).toHaveBeenCalledWith('Entity', 'Create', undefined, undefined);
        });

        it('should call tracker.trackEvent() with name only', () => {
            service.trackEvent('Search', 'Query', 'issues');
            expect(mockTracker.trackEvent).toHaveBeenCalledWith('Search', 'Query', 'issues', undefined);
        });

        it('should not call tracker when disabled', () => {
            localStorage.setItem('analytics_enabled', 'false');
            service.trackEvent('Entity', 'Create', 'issues');
            expect(mockTracker.trackEvent).not.toHaveBeenCalled();
        });

        it('should report an invitation page without its token', () => {
            const before = window.location.pathname + window.location.search + window.location.hash;
            history.replaceState(null, '', '/invite/' + 'a'.repeat(64) + '?state=x#code=y');
            try {
                service.trackEvent('Auth', 'Login');
                expect(mockTracker.setCustomUrl).toHaveBeenCalledWith(window.location.origin + '/invite/:token');
                expect(mockTracker.setCustomUrl.mock.invocationCallOrder[0])
                    .toBeLessThan(mockTracker.trackEvent.mock.invocationCallOrder[0]);
            } finally {
                history.replaceState(null, '', before);
            }
        });

        it('should leave other pages to the browser address', () => {
            service.trackEvent('Entity', 'Create', 'issues');
            expect(mockTracker.setCustomUrl).not.toHaveBeenCalled();
        });

    });

    describe('trackError()', () => {
        it('should call trackEvent() with Error category and Application action', () => {
            vi.spyOn(service, 'trackEvent').mockReturnValue(undefined);
            service.trackError('Failed to load issues', 500);
            expect(service.trackEvent).toHaveBeenCalledWith('Error', 'Application', 'Failed to load issues', 500);
        });

        it('should call trackEvent() without status code', () => {
            vi.spyOn(service, 'trackEvent').mockReturnValue(undefined);
            service.trackError('Validation failed');
            expect(service.trackEvent).toHaveBeenCalledWith('Error', 'Application', 'Validation failed', undefined);
        });
    });

    describe('setUserId()', () => {
        it('should call tracker.setUserId() when enabled', () => {
            service.setUserId('user-123');
            expect(mockTracker.setUserId).toHaveBeenCalledWith('user-123');
        });

        it('should not call tracker when disabled', () => {
            localStorage.setItem('analytics_enabled', 'false');
            service.setUserId('user-123');
            expect(mockTracker.setUserId).not.toHaveBeenCalled();
        });

    });

    describe('resetUserId()', () => {
        it('should call tracker.resetUserId() when enabled', () => {
            service.resetUserId();
            expect(mockTracker.resetUserId).toHaveBeenCalled();
        });

        it('should not call tracker when disabled', () => {
            localStorage.setItem('analytics_enabled', 'false');
            service.resetUserId();
            expect(mockTracker.resetUserId).not.toHaveBeenCalled();
        });

    });

    describe('Matomo tracker initialization (deferred mode)', () => {
        const CONFIG_URL = /instance_config\?select=config_key,config_value&config_key=in\.\(/;
        let initializer: { initializeTracker: ReturnType<typeof vi.fn> };
        let httpMock: HttpTestingController;
        let config: ConfigService;

        function setup(blob?: Record<string, string>) {
            initializer = { initializeTracker: vi.fn() };
            TestBed.resetTestingModule();
            localStorage.clear();
            if (blob) localStorage.setItem('civic-os-config', JSON.stringify({ values: blob }));
            TestBed.configureTestingModule({
                providers: [
                    provideZonelessChangeDetection(),
                    provideHttpClient(withXhr()),
                    provideHttpClientTesting(),
                    { provide: MatomoTracker, useValue: mockTracker },
                    { provide: MatomoInitializerService, useValue: initializer }
                ]
            });
            httpMock = TestBed.inject(HttpTestingController);
            TestBed.inject(AnalyticsService);
            config = TestBed.inject(ConfigService);
            TestBed.tick();
        }

        function respond(rows: { config_key: string; config_value: string | null }[]) {
            httpMock.expectOne(r => CONFIG_URL.test(r.urlWithParams)).flush(rows);
            TestBed.tick();
        }

        it('does not initialize before the first response, even when ENV says enabled', () => {
            setup();
            config.load();
            TestBed.tick();
            expect(initializer.initializeTracker).not.toHaveBeenCalled();
            respond([{ config_key: 'matomo_enabled', config_value: 'true' }]);
            expect(initializer.initializeTracker).toHaveBeenCalledTimes(1);
            expect(initializer.initializeTracker).toHaveBeenCalledWith({
                siteId: '7',
                trackerUrl: 'https://stats.civic-os.org/matomo.php',
                scriptUrl: 'https://stats.civic-os.org/matomo.js'
            });
        });

        it('never initializes when the DB response says false (no blob)', () => {
            setup();
            config.load();
            respond([{ config_key: 'matomo_enabled', config_value: 'false' }]);
            expect(initializer.initializeTracker).not.toHaveBeenCalled();
        });

        it('never initializes when a stale blob says true but the DB now says false', () => {
            setup({ matomo_enabled: 'true' });
            config.load();
            TestBed.tick();
            expect(initializer.initializeTracker).not.toHaveBeenCalled();
            respond([{ config_key: 'matomo_enabled', config_value: 'false' }]);
            expect(initializer.initializeTracker).not.toHaveBeenCalled();
        });

        it('falls back to ENV on an HTTP error and initializes once', () => {
            vi.spyOn(console, 'warn').mockImplementation(() => undefined);
            setup();
            config.load();
            httpMock.expectOne(r => CONFIG_URL.test(r.urlWithParams)).error(new ProgressEvent('error'));
            TestBed.tick();
            expect(initializer.initializeTracker).toHaveBeenCalledTimes(1);
        });

        it('initializes only once across later loads and flag flips', () => {
            setup();
            config.load();
            respond([{ config_key: 'matomo_enabled', config_value: 'true' }]);
            config.load();
            respond([{ config_key: 'matomo_enabled', config_value: 'false' }]);
            config.load();
            respond([{ config_key: 'matomo_enabled', config_value: 'true' }]);
            expect(initializer.initializeTracker).toHaveBeenCalledTimes(1);
        });

        it('does not initialize when the flag turns on after the first load (queued views would replay)', () => {
            setup();
            config.load();
            respond([{ config_key: 'matomo_enabled', config_value: 'false' }]);
            config.load();
            respond([{ config_key: 'matomo_enabled', config_value: 'true' }]);
            expect(config.matomoEnabled()).toBe(true);
            expect(initializer.initializeTracker).not.toHaveBeenCalled();
        });
    });
});
