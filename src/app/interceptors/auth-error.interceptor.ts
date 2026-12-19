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

import { HttpErrorResponse, HttpInterceptorFn, HttpRequest } from '@angular/common/http';
import { inject } from '@angular/core';
import { tap } from 'rxjs';
import Keycloak from 'keycloak-js';
import { AuthService } from '../services/auth.service';
import { getPostgrestUrl } from '../config/runtime';

let isRedirecting = false;

/**
 * Safety-net interceptor that catches 401 responses from PostgREST
 * and redirects authenticated users to re-login.
 *
 * This handles the "zombie auth" scenario where the app thinks the user
 * is logged in but the token has silently expired (e.g., after OS sleep).
 * That reaches PostgREST in one of two shapes: the expired token is still
 * attached (PostgREST rejects the JWT, a PGRST30x code), or the refresh failed
 * and the bearer interceptor sent no token, so the request ran as web_anon and
 * was refused (42501).
 *
 * A permission refusal for a live session also comes back as 401, not 403:
 * Keycloak tokens carry no role claim, so PostgREST takes every caller for
 * anonymous and metadata.check_jwt() switches the role afterwards (#211). A
 * 42501 on a request that carried a bearer token is therefore a refusal, not
 * an expired session: PostgREST accepted the token, so the caller ran as
 * `authenticated`. Those pass through to the page, which shows the permission
 * error, instead of sending the user to log in again.
 *
 * Registered AFTER includeBearerTokenInterceptor and impersonationInterceptor,
 * so the request seen here carries the Authorization header that was sent.
 */
export const authErrorInterceptor: HttpInterceptorFn = (req, next) => {
  const authService = inject(AuthService);
  const keycloak = inject(Keycloak);
  const postgrestUrl = getPostgrestUrl();

  return next(req).pipe(
    tap({
      error: (error) => {
        if (
          error.status === 401 &&
          req.url.startsWith(postgrestUrl) &&
          authService.authenticated() &&
          !isPermissionRefusal(req, error) &&
          !isRedirecting
        ) {
          isRedirecting = true;
          keycloak.login().finally(() => {
            isRedirecting = false;
          });
        }
      }
    })
  );
};

/** A 42501 for a request that carried a bearer token: the session is live, the caller lacks permission. */
function isPermissionRefusal(req: HttpRequest<unknown>, error: unknown): boolean {
  return req.headers.has('Authorization') &&
    error instanceof HttpErrorResponse &&
    postgresErrorCode(error.error) === '42501';
}

/** The PostgreSQL code in a PostgREST error body, parsed (JSON requests) or raw (text requests). */
function postgresErrorCode(body: unknown): string | undefined {
  if (typeof body === 'string') {
    try {
      body = JSON.parse(body);
    } catch {
      return undefined;
    }
  }
  const code = (body as { code?: unknown } | null)?.code;
  return typeof code === 'string' ? code : undefined;
}
