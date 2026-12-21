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

import { effect, inject, Injectable, signal, untracked } from '@angular/core';
import { AuthService } from './auth.service';
import { DashboardService } from './dashboard.service';
import { ImpersonationService } from './impersonation.service';
import { SchemaService } from './schema.service';

/** What {@link RoleRefreshService.refresh} reloads. Both default to true. */
export interface RoleRefreshOptions {
  /** Reload the permission cache (`get_current_user_permissions`). */
  permissions?: boolean;
  /** Reload the role-dependent schema caches: entity flags, menu nodes and the dashboard list. */
  schema?: boolean;
}

/**
 * The one place that reloads everything the server computes from the caller's roles: the permission
 * cache, the entity flags in `schema_entities`, the menu nodes and the dashboard list. Pages that show
 * role-dependent content watch {@link version} and reload.
 *
 * It runs on an impersonation start, stop or change, on a login or logout, and when the schema version
 * guard sees a role change in `schema_cache_versions` (issue #305). Before it, an impersonation
 * refreshed only the menu and dashboards, so the permission cache and entity flags kept the admin's own.
 */
@Injectable({
  providedIn: 'root'
})
export class RoleRefreshService {
  private readonly auth = inject(AuthService);
  private readonly schema = inject(SchemaService);
  private readonly dashboards = inject(DashboardService);
  private readonly impersonation = inject(ImpersonationService);

  private readonly _version = signal(0);

  /** Increments after each refresh. */
  readonly version = this._version.asReadonly();

  // AuthService loads and clears the permission cache itself on login and logout, so a change of
  // `authenticated` alone leaves it alone; an impersonation change reloads it.
  private readonly roleEffect = (() => {
    let initial = true;
    let lastHeader: string | null = null;
    return effect(() => {
      const header = this.impersonation.headerValue();
      this.auth.authenticated();
      if (initial) {
        initial = false;
        lastHeader = header;
        return;
      }
      const impersonationChanged = header !== lastHeader;
      lastHeader = header;
      untracked(() => this.refresh({ permissions: impersonationChanged }));
    });
  })();

  /** Reload the role-dependent caches and bump {@link version}. */
  refresh(options: RoleRefreshOptions = {}): void {
    const { permissions = true, schema = true } = options;
    if (permissions) this.auth.refreshPermissions();
    if (schema) {
      this.schema.refreshEntitiesCache();
      this.schema.refreshMenuCache();
      this.dashboards.refreshCache();
    }
    this._version.update(n => n + 1);
  }
}
