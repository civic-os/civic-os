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
import { provideZonelessChangeDetection, signal, WritableSignal } from '@angular/core';
import { vi } from 'vitest';
import { RoleRefreshService } from './role-refresh.service';
import { AuthService } from './auth.service';
import { SchemaService } from './schema.service';
import { DashboardService } from './dashboard.service';
import { ImpersonationService } from './impersonation.service';

describe('RoleRefreshService', () => {
    let service: RoleRefreshService;
    let authenticated: WritableSignal<boolean>;
    let header: WritableSignal<string | null>;
    let auth: { authenticated: WritableSignal<boolean>; refreshPermissions: ReturnType<typeof vi.fn> };
    let schema: { refreshEntitiesCache: ReturnType<typeof vi.fn>; refreshMenuCache: ReturnType<typeof vi.fn> };
    let dashboards: { refreshCache: ReturnType<typeof vi.fn> };

    beforeEach(() => {
        authenticated = signal(true);
        header = signal<string | null>(null);
        auth = { authenticated, refreshPermissions: vi.fn() };
        schema = { refreshEntitiesCache: vi.fn(), refreshMenuCache: vi.fn() };
        dashboards = { refreshCache: vi.fn() };

        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                { provide: AuthService, useValue: auth },
                { provide: SchemaService, useValue: schema },
                { provide: DashboardService, useValue: dashboards },
                { provide: ImpersonationService, useValue: { headerValue: header } }
            ]
        });
        service = TestBed.inject(RoleRefreshService);
        TestBed.tick(); // the initial effect run refreshes nothing
    });

    function expectFullRefresh(times: number): void {
        expect(auth.refreshPermissions).toHaveBeenCalledTimes(times);
        expect(schema.refreshEntitiesCache).toHaveBeenCalledTimes(times);
        expect(schema.refreshMenuCache).toHaveBeenCalledTimes(times);
        expect(dashboards.refreshCache).toHaveBeenCalledTimes(times);
    }

    it('refreshes nothing on the first run', () => {
        expectFullRefresh(0);
        expect(service.version()).toBe(0);
    });

    it('reloads the permission cache, entity flags, menu and dashboards when impersonation starts, changes and stops', () => {
        header.set('user');
        TestBed.tick();
        expectFullRefresh(1);

        header.set('editor');
        TestBed.tick();
        expectFullRefresh(2);

        header.set(null);
        TestBed.tick();
        expectFullRefresh(3);
        expect(service.version()).toBe(3);
    });

    it('leaves the permission cache to AuthService on login and logout but reloads the schema caches', () => {
        authenticated.set(false);
        TestBed.tick();
        expect(auth.refreshPermissions).not.toHaveBeenCalled();
        expect(schema.refreshEntitiesCache).toHaveBeenCalledTimes(1);
        expect(schema.refreshMenuCache).toHaveBeenCalledTimes(1);
        expect(dashboards.refreshCache).toHaveBeenCalledTimes(1);
        expect(service.version()).toBe(1);
    });

    it('refresh() reloads everything by default', () => {
        service.refresh();
        expectFullRefresh(1);
        expect(service.version()).toBe(1);
    });

    it('refresh({ schema: false }) reloads only the permission cache', () => {
        service.refresh({ schema: false });
        expect(auth.refreshPermissions).toHaveBeenCalledTimes(1);
        expect(schema.refreshEntitiesCache).not.toHaveBeenCalled();
        expect(schema.refreshMenuCache).not.toHaveBeenCalled();
        expect(dashboards.refreshCache).not.toHaveBeenCalled();
        expect(service.version()).toBe(1);
    });
});
