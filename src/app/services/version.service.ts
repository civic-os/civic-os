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

import { Injectable, inject } from '@angular/core';
import { HttpClient } from '@angular/common/http';
import { Observable, map } from 'rxjs';
import { getPostgrestUrl } from '../config/runtime';

export interface CacheVersion {
  cache_name: 'entities' | 'properties' | 'constraint_messages' | 'profile_extensions' | 'instance_config' | 'statuses' | 'categories' | 'menu' | 'reports' | 'translations' | 'roles';
  /** Opaque: compare for equality only. Timestamps for most rows; `roles` is a per-caller hash (v0.101.0, v0.101.1). */
  version: string;
}

export interface CacheUpdateCheck {
  entitiesNeedsRefresh: boolean;
  propertiesNeedsRefresh: boolean;
  constraintMessagesNeedsRefresh: boolean;
  profileExtensionsNeedsRefresh: boolean;
  instanceConfigNeedsRefresh: boolean;
  statusesNeedsRefresh: boolean;
  categoriesNeedsRefresh: boolean;
  menuNeedsRefresh: boolean;
  /** The report registry changed (v0.99.0): a report was registered, replaced or unregistered. */
  reportsNeedsRefresh: boolean;
  /** A translation was added, edited or deleted: every translated cache is stale. */
  translationsNeedsRefresh: boolean;
  /**
   * The caller's roles row moved: they gained or lost a role (a derived role from their profile
   * extension records, v0.101.0) or a grant of one of their roles changed (v0.101.1), so
   * permissions, entity flags, menu and dashboards are stale.
   */
  rolesNeedsRefresh: boolean;
  hasChanges: boolean;
}

@Injectable({
  providedIn: 'root'
})
export class VersionService {
  private http = inject(HttpClient);

  // In-memory cache versions
  private entitiesVersion: string | null = null;
  private propertiesVersion: string | null = null;
  private constraintMessagesVersion: string | null = null;
  private profileExtensionsVersion: string | null = null;
  private instanceConfigVersion: string | null = null;
  private statusesVersion: string | null = null;
  private categoriesVersion: string | null = null;
  private menuVersion: string | null = null;
  private reportsVersion: string | null = null;
  private translationsVersion: string | null = null;
  private rolesVersion: string | null = null;

  /**
   * Initialize version tracking by fetching current versions from database.
   * Should be called once on app initialization.
   */
  public init(): Observable<void> {
    return this.fetchVersions().pipe(
      map(versions => {
        this.updateLocalVersions(versions);
      })
    );
  }

  /**
   * Check if any caches need to be refreshed.
   * Compares current database versions with locally stored versions.
   *
   * @returns Observable with flags indicating which caches need refresh
   */
  public checkForUpdates(): Observable<CacheUpdateCheck> {
    return this.fetchVersions().pipe(
      map(versions => {
        const result: CacheUpdateCheck = {
          entitiesNeedsRefresh: false,
          propertiesNeedsRefresh: false,
          constraintMessagesNeedsRefresh: false,
          profileExtensionsNeedsRefresh: false,
          instanceConfigNeedsRefresh: false,
          statusesNeedsRefresh: false,
          categoriesNeedsRefresh: false,
          menuNeedsRefresh: false,
          reportsNeedsRefresh: false,
          translationsNeedsRefresh: false,
          rolesNeedsRefresh: false,
          hasChanges: false
        };

        const dbEntitiesVersion = versions.find(v => v.cache_name === 'entities')?.version;
        const dbPropertiesVersion = versions.find(v => v.cache_name === 'properties')?.version;
        const dbConstraintMessagesVersion = versions.find(v => v.cache_name === 'constraint_messages')?.version;
        const dbProfileExtensionsVersion = versions.find(v => v.cache_name === 'profile_extensions')?.version;
        const dbInstanceConfigVersion = versions.find(v => v.cache_name === 'instance_config')?.version;
        const dbStatusesVersion = versions.find(v => v.cache_name === 'statuses')?.version;
        const dbCategoriesVersion = versions.find(v => v.cache_name === 'categories')?.version;
        const dbMenuVersion = versions.find(v => v.cache_name === 'menu')?.version;
        const dbReportsVersion = versions.find(v => v.cache_name === 'reports')?.version;
        const dbTranslationsVersion = versions.find(v => v.cache_name === 'translations')?.version;
        const dbRolesVersion = versions.find(v => v.cache_name === 'roles')?.version;

        // Check entities cache
        if (dbEntitiesVersion && this.entitiesVersion && dbEntitiesVersion !== this.entitiesVersion) {
          result.entitiesNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check properties cache
        if (dbPropertiesVersion && this.propertiesVersion && dbPropertiesVersion !== this.propertiesVersion) {
          result.propertiesNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check constraint_messages cache
        if (dbConstraintMessagesVersion && this.constraintMessagesVersion && dbConstraintMessagesVersion !== this.constraintMessagesVersion) {
          result.constraintMessagesNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check profile_extensions cache
        if (dbProfileExtensionsVersion && this.profileExtensionsVersion && dbProfileExtensionsVersion !== this.profileExtensionsVersion) {
          result.profileExtensionsNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check instance_config cache
        if (dbInstanceConfigVersion && this.instanceConfigVersion && dbInstanceConfigVersion !== this.instanceConfigVersion) {
          result.instanceConfigNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check statuses cache
        if (dbStatusesVersion && this.statusesVersion && dbStatusesVersion !== this.statusesVersion) {
          result.statusesNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check categories cache
        if (dbCategoriesVersion && this.categoriesVersion && dbCategoriesVersion !== this.categoriesVersion) {
          result.categoriesNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check menu cache (menu nodes only; entities are unaffected)
        if (dbMenuVersion && this.menuVersion && dbMenuVersion !== this.menuVersion) {
          result.menuNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check reports cache (the report registry; an instance older than v0.99.0 has no row)
        if (dbReportsVersion && this.reportsVersion && dbReportsVersion !== this.reportsVersion) {
          result.reportsNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check translations cache (moves on every insert, update, delete or truncate since v0.81.1)
        if (dbTranslationsVersion && this.translationsVersion && dbTranslationsVersion !== this.translationsVersion) {
          result.translationsNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Check the caller's roles (a per-caller hash; an instance older than v0.101.0 has no row)
        if (dbRolesVersion && this.rolesVersion && dbRolesVersion !== this.rolesVersion) {
          result.rolesNeedsRefresh = true;
          result.hasChanges = true;
        }

        // Update local versions after check
        this.updateLocalVersions(versions);

        return result;
      })
    );
  }

  /**
   * Get current versions from database.
   * @returns Observable of cache versions array
   */
  private fetchVersions(): Observable<CacheVersion[]> {
    return this.http.get<CacheVersion[]>(
      getPostgrestUrl() + 'schema_cache_versions'
    );
  }

  /**
   * Update locally stored versions from database response.
   */
  private updateLocalVersions(versions: CacheVersion[]): void {
    const entitiesVersion = versions.find(v => v.cache_name === 'entities');
    const propertiesVersion = versions.find(v => v.cache_name === 'properties');
    const constraintMessagesVersion = versions.find(v => v.cache_name === 'constraint_messages');
    const profileExtensionsVersion = versions.find(v => v.cache_name === 'profile_extensions');
    const instanceConfigVersion = versions.find(v => v.cache_name === 'instance_config');
    const statusesVersion = versions.find(v => v.cache_name === 'statuses');
    const categoriesVersion = versions.find(v => v.cache_name === 'categories');
    const menuVersion = versions.find(v => v.cache_name === 'menu');
    const reportsVersion = versions.find(v => v.cache_name === 'reports');
    const translationsVersion = versions.find(v => v.cache_name === 'translations');
    const rolesVersion = versions.find(v => v.cache_name === 'roles');

    if (entitiesVersion) {
      this.entitiesVersion = entitiesVersion.version;
    }

    if (propertiesVersion) {
      this.propertiesVersion = propertiesVersion.version;
    }

    if (constraintMessagesVersion) {
      this.constraintMessagesVersion = constraintMessagesVersion.version;
    }

    if (profileExtensionsVersion) {
      this.profileExtensionsVersion = profileExtensionsVersion.version;
    }

    if (instanceConfigVersion) {
      this.instanceConfigVersion = instanceConfigVersion.version;
    }

    if (statusesVersion) {
      this.statusesVersion = statusesVersion.version;
    }

    if (categoriesVersion) {
      this.categoriesVersion = categoriesVersion.version;
    }

    if (menuVersion) {
      this.menuVersion = menuVersion.version;
    }

    if (reportsVersion) {
      this.reportsVersion = reportsVersion.version;
    }

    if (translationsVersion) {
      this.translationsVersion = translationsVersion.version;
    }

    if (rolesVersion) {
      this.rolesVersion = rolesVersion.version;
    }
  }

  /**
   * Reset version tracking (useful for testing or forced refresh).
   */
  public reset(): void {
    this.entitiesVersion = null;
    this.propertiesVersion = null;
    this.constraintMessagesVersion = null;
    this.profileExtensionsVersion = null;
    this.instanceConfigVersion = null;
    this.statusesVersion = null;
    this.categoriesVersion = null;
    this.menuVersion = null;
    this.reportsVersion = null;
    this.translationsVersion = null;
    this.rolesVersion = null;
  }

  /**
   * Get current stored versions (for debugging).
   */
  public getCurrentVersions(): { entities: string | null; properties: string | null } {
    return {
      entities: this.entitiesVersion,
      properties: this.propertiesVersion
    };
  }
}
