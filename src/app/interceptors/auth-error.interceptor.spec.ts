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
import { HttpClient, provideHttpClient, withInterceptors, withXhr } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { firstValueFrom } from 'rxjs';
import Keycloak from 'keycloak-js';
import { authErrorInterceptor } from './auth-error.interceptor';
import { AuthService } from '../services/auth.service';
import { getPostgrestUrl } from '../config/runtime';

describe('authErrorInterceptor', () => {
    let http: HttpClient;
    let httpMock: HttpTestingController;
    let mockKeycloak: any;
    let mockAuthService: any;

    beforeEach(() => {
        mockKeycloak = {
            login: vi.fn().mockName("Keycloak.login")
        };
        mockKeycloak.login.mockResolvedValue();

        mockAuthService = {
            authenticated: vi.fn().mockName("AuthService.authenticated")
        };
        mockAuthService.authenticated.mockReturnValue(true);

        TestBed.configureTestingModule({
            providers: [
                provideZonelessChangeDetection(),
                provideHttpClient(withXhr(), withInterceptors([authErrorInterceptor])),
                provideHttpClientTesting(),
                { provide: Keycloak, useValue: mockKeycloak },
                { provide: AuthService, useValue: mockAuthService }
            ]
        });

        http = TestBed.inject(HttpClient);
        httpMock = TestBed.inject(HttpTestingController);
    });

    afterEach(() => {
        httpMock.verify();
    });

    it('should redirect to login on 401 from PostgREST when authenticated', async () => {
        const done = firstValueFrom(http.get(`${getPostgrestUrl()}schema_entities`)).catch(() => undefined);

        const req = httpMock.expectOne(`${getPostgrestUrl()}schema_entities`);
        req.flush({ message: 'JWT expired' }, { status: 401, statusText: 'Unauthorized' });
        await done;

        expect(mockKeycloak.login).toHaveBeenCalled();
    });

    it('should not redirect on 401 when not authenticated', async () => {
        mockAuthService.authenticated.mockReturnValue(false);

        const done = firstValueFrom(http.get(`${getPostgrestUrl()}schema_entities`)).catch(() => undefined);

        const req = httpMock.expectOne(`${getPostgrestUrl()}schema_entities`);
        req.flush({ message: 'Unauthorized' }, { status: 401, statusText: 'Unauthorized' });
        await done;

        expect(mockKeycloak.login).not.toHaveBeenCalled();
    });

    it('should not redirect on non-401 errors', async () => {
        const done = firstValueFrom(http.get(`${getPostgrestUrl()}schema_entities`)).catch(() => undefined);

        const req = httpMock.expectOne(`${getPostgrestUrl()}schema_entities`);
        req.flush({ message: 'Server Error' }, { status: 500, statusText: 'Internal Server Error' });
        await done;

        expect(mockKeycloak.login).not.toHaveBeenCalled();
    });

    it('should not redirect on 401 from non-PostgREST URLs', async () => {
        const done = firstValueFrom(http.get('https://api.example.com/data')).catch(() => undefined);

        const req = httpMock.expectOne('https://api.example.com/data');
        req.flush({ message: 'Unauthorized' }, { status: 401, statusText: 'Unauthorized' });
        await done;

        expect(mockKeycloak.login).not.toHaveBeenCalled();
    });

    describe('permission refusals (42501 sent as 401, #211)', () => {
        const url = () => `${getPostgrestUrl()}rpc/save_menu_tree`;
        const refusal = { code: '42501', message: 'Permission to manage the menu is required' };

        function send(headers: Record<string, string>, responseType: 'json' | 'text' = 'json') {
            return firstValueFrom(http.post(url(), {}, { headers, responseType: responseType as 'json' })).catch(() => undefined);
        }

        it('does not redirect when the request carried a token', async () => {
            const done = send({ Authorization: 'Bearer live-token' });
            httpMock.expectOne(url()).flush(refusal, { status: 401, statusText: 'Unauthorized' });
            await done;

            expect(mockKeycloak.login).not.toHaveBeenCalled();
        });

        it('passes the refusal on to the caller', async () => {
            const result = firstValueFrom(http.post(url(), {}, { headers: { Authorization: 'Bearer live-token' } }));
            httpMock.expectOne(url()).flush(refusal, { status: 401, statusText: 'Unauthorized' });

            await expect(result).rejects.toMatchObject({ status: 401, error: refusal });
        });

        it('does not redirect for a text request whose body is the refusal as a string', async () => {
            const done = send({ Authorization: 'Bearer live-token' }, 'text');
            httpMock.expectOne(url()).flush(JSON.stringify(refusal), { status: 401, statusText: 'Unauthorized' });
            await done;

            expect(mockKeycloak.login).not.toHaveBeenCalled();
        });

        it('redirects on 42501 when no token was sent (refresh failed and the token was cleared)', async () => {
            const done = send({});
            httpMock.expectOne(url()).flush(refusal, { status: 401, statusText: 'Unauthorized' });
            await done;

            expect(mockKeycloak.login).toHaveBeenCalled();
        });

        it('redirects when PostgREST rejects the token itself', async () => {
            const done = send({ Authorization: 'Bearer expired-token' });
            httpMock.expectOne(url()).flush({ code: 'PGRST303', message: 'JWT expired' }, { status: 401, statusText: 'Unauthorized' });
            await done;

            expect(mockKeycloak.login).toHaveBeenCalled();
        });

        it('redirects when a text body is not JSON', async () => {
            const done = send({ Authorization: 'Bearer live-token' }, 'text');
            httpMock.expectOne(url()).flush('Unauthorized', { status: 401, statusText: 'Unauthorized' });
            await done;

            expect(mockKeycloak.login).toHaveBeenCalled();
        });
    });

    it('should pass through successful responses', async () => {
        const response$ = firstValueFrom(http.get(`${getPostgrestUrl()}schema_entities`));

        const req = httpMock.expectOne(`${getPostgrestUrl()}schema_entities`);
        req.flush([{ id: 1, name: 'test' }]);

        const responseData = await response$;
        expect(responseData).toEqual([{ id: 1, name: 'test' }]);
        expect(mockKeycloak.login).not.toHaveBeenCalled();
    });
});
