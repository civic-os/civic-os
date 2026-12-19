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

import { HttpClient } from '@angular/common/http';
import { DestroyRef, effect, inject, Injectable, signal, untracked } from '@angular/core';
import { toObservable } from '@angular/core/rxjs-interop';
import { BehaviorSubject, Observable, combineLatest, defer, filter, map, of, tap, finalize, catchError, take } from 'rxjs';
import { EntityPropertyType, SchemaEntityProperty, SchemaEntityTable, InverseRelationshipMeta, ManyToManyMeta, StatusValue, CategoryValue, StaticText, RenderableItem, isProperty, EntityAction } from '../interfaces/entity';
import { GuidedFormDefinition, GuidedFormStep } from '../interfaces/guided-form';
import { ValidatorFn } from '@angular/forms';
import { getPostgrestUrl } from '../config/runtime';
import { ConstraintMessage } from '../interfaces/api';
import { LocaleService } from './locale.service';
import type { M2mPropertyMetadata, StatusOption, CategoryOption, SchemaResource, DomainVersionInfo, EntityHandle, FilterCriteria, MenuEntry, MenuNodeRow, ReportView, SchemaDimension } from '@civic-os/core';
import { buildMenu, hasKeyFilters, resolveKeyFilters, SchemaClient } from '@civic-os/core';
import { angularHttpTransport } from '../sdk/angular-http-transport';
import { fromCore } from '../sdk/from-core';
import { validatorForRule } from '../sdk/validators';
import { toLegacyError } from '../sdk/legacy-error';
import { validationRules, inverseRelationships, getJunctionTableNamesFromProperties as coreGetJunctionTableNamesFromProperties, detectJunctionTables as coreDetectJunctionTables, enrichPropertiesWithManyToMany as coreEnrichPropertiesWithManyToMany, propsForList, propsForDetail, propsForCreate, propsForEdit, propsForFilter, getDefaultValueForProperty as coreGetDefaultValueForProperty, compareBySortOrder, getColumnSpan as coreGetColumnSpan, getRenderableColumnSpan as coreGetRenderableColumnSpan, resolvePlan, getPropertyType as coreGetPropertyType, propertyToSelectString as corePropertyToSelectString, propertyToSelectStringForEdit as corePropertyToSelectStringForEdit, propertyToSelectStringForList as corePropertyToSelectStringForList } from '@civic-os/core';

export type { M2mPropertyMetadata, StatusOption, CategoryOption } from '@civic-os/core';

/**
 * The sidebar menu as the app sees it:
 * - `loading`: the entities or menu nodes have not arrived yet.
 * - `ready`: the built, visible tree (may be empty).
 * - `error`: the menu nodes failed to load. The host shows a retry notice and no entity
 *   links, because a flat entity list would expose entities a menu node hides.
 */
export type MenuState =
  | { status: 'loading' }
  | { status: 'ready'; entries: readonly MenuEntry[] }
  | { status: 'error' };

@Injectable({
  providedIn: 'root'
})
export class SchemaService {
  private readonly localeService = inject(LocaleService);

  /**
   * Metadata I/O and caching live in the core SchemaClient, over the app's
   * HttpClient (so the interceptor chain applies). It is never switched with
   * `use()`: the locale reaches PostgREST through `localeInterceptor`, and a
   * locale or identity change is `refreshCache()` (clear plus eager refetch).
   */
  private readonly client = new SchemaClient({
    transport: angularHttpTransport(inject(HttpClient)),
    apiUrl: getPostgrestUrl(),
    onError: (resource, error, detail) => this.reportLoadError(resource, error, detail),
  });

  public properties?: SchemaEntityProperty[];
  public constraintMessages?: ConstraintMessage[];
  private tables = signal<SchemaEntityTable[] | undefined>(undefined);
  /** The loaded entity rows; a schema refresh (a locale change) sets a new array once the rows reload. */
  readonly entityRows = this.tables.asReadonly();

  // Resources whose last load failed (the client degrades them to [] and caches that).
  // Keyed `<resource>:<detail>`; the app-side mirrors (signals, public fields) skip them, as before.
  private failedLoads = new Set<string>();

  // Entities in the client store feed the `tables` signal. A cold or invalidated
  // store (undefined) leaves the signal at its previous value, as a refresh always has.
  private readonly entitiesStoreSync = (() => {
    const store = this.client.entitiesStore;
    const unsubscribe = store.subscribe(() => {
      const snapshot = store.getSnapshot();
      if (snapshot !== undefined) {
        this.tables.set(snapshot);
      }
    });
    inject(DestroyRef).onDestroy(unsubscribe);
  })();

  // Menu nodes (`schema_menu_nodes`): the client caches and deduplicates the request; this subject
  // mirrors its store plus the last load failure. A cold or invalidated store keeps the previous
  // nodes (like entities) so the sidebar does not flash while a refetch is in flight.
  private readonly menuNodeState$ = new BehaviorSubject<MenuNodeRow[] | 'loading' | 'error'>('loading');
  private menuLoadFailed = false;
  private menuWanted = false;
  private readonly menuNodesStoreSync = (() => {
    const store = this.client.menuNodesStore;
    const unsubscribe = store.subscribe(() => {
      const snapshot = store.getSnapshot();
      if (snapshot !== undefined) {
        this.menuLoadFailed = false;
        this.menuNodeState$.next(snapshot);
      }
    });
    inject(DestroyRef).onDestroy(unsubscribe);
  })();

  // Status cache: keyed by entity_type (e.g., 'reservation_request', 'issue')
  // Signal-based cache for synchronous access without subscriptions (v0.24.0)
  // This prevents infinite loops when effects read status options
  private statusOptionsCache = signal<Map<string, StatusOption[]>>(new Map());

  // Category cache: keyed by entity_type (e.g., 'time_entry', 'building_type')
  // Signal-based cache for synchronous access (mirrors status pattern, v0.34.0)
  private categoryOptionsCache = signal<Map<string, CategoryOption[]>>(new Map());

  // Guards getEntities() against issuing a second fetch while one is in flight
  private loadingEntities = false;

  // Observable from signal - created once in injection context
  private tables$ = toObservable(this.tables).pipe(
    filter(tables => tables !== undefined),
    map(tables => tables!)
  );

  // Re-fetch schema data when locale changes (VIEWs return locale-aware text via t())
  // IMPORTANT: refreshCache() clears and re-reads caches — must use untracked()
  // to prevent those signal reads from becoming tracked dependencies (infinite loop).
  private localeEffect = (() => {
    let initial = true;
    return effect(() => {
      this.localeService.locale(); // Track the signal
      if (initial) {
        initial = false;
        return;
      }
      untracked(() => this.refreshCache());
    });
  })();

  /** Today's `console.error` per resource that degrades to an empty list; entities and properties reject instead. */
  private reportLoadError(resource: SchemaResource, error: unknown, detail?: string): void {
    if (resource === 'm2m_properties' || resource === 'domain_version') {
      return; // silent: m2m as before; domain_version is absent on instances older than v0.77.0
    }
    this.failedLoads.add(`${resource}:${detail ?? ''}`);
    const err = toLegacyError(error);
    switch (resource) {
      case 'constraint_messages': console.error('Failed to load constraint messages:', err); break;
      case 'statuses': console.error(`Failed to load statuses for entity type '${detail}':`, err); break;
      case 'categories': console.error(`Failed to load categories for entity type '${detail}':`, err); break;
      case 'guided_forms': console.error('Failed to load guided form definitions:', err); break;
      case 'guided_form_steps': console.error('Failed to load guided form steps:', err); break;
      case 'static_text': console.error('Failed to load static text:', err); break;
      case 'entity_actions': console.error('Failed to load entity actions:', err); break;
    }
  }

  private didLoadFail(resource: SchemaResource, detail?: string): boolean {
    return this.failedLoads.has(`${resource}:${detail ?? ''}`);
  }

  private forgetFailedLoads(resource: SchemaResource, detail?: string): void {
    if (detail !== undefined) {
      this.failedLoads.delete(`${resource}:${detail}`);
      return;
    }
    for (const key of [...this.failedLoads]) {
      if (key.startsWith(`${resource}:`)) {
        this.failedLoads.delete(key);
      }
    }
  }

  /**
   * A warm client cache emits synchronously; a cold one loads (the core issues
   * the request inside `subscribe`) and concurrent subscribers share that one
   * load. Failures reach subscribers as the `HttpErrorResponse` they always did.
   */
  private cached$<T>(peek: () => T | undefined, load: () => Promise<T>): Observable<T> {
    return defer(() => {
      const warm = peek();
      return warm !== undefined ? of(warm) : fromCore(() => load());
    }).pipe(
      catchError(err => { throw toLegacyError(err); })
    );
  }

  /** Loads entities into the client (which feeds the `tables` signal); a failure is unhandled, as `getSchema().subscribe()` was. */
  private loadEntities(): void {
    this.cached$(() => this.client.peekEntities(), () => this.client.getEntities())
      .pipe(
        finalize(() => {
          // Reset loading flag when the load completes (success or error)
          this.loadingEntities = false;
        })
      )
      .subscribe();
  }

  public init() {
    // Load schema on init
    this.loadEntities();
    // Preload constraint messages for error handling
    this.getConstraintMessages().subscribe();
  }

  public refreshCache() {
    // Drop the locale-dependent resources (and any response still in flight) to force fresh
    // HTTP requests. Guided form definitions and steps survive, as they always have; only
    // invalidateGuidedFormCache() drops them.
    this.client.invalidateEntities();
    this.client.invalidateProperties();
    this.client.invalidateConstraintMessages();
    this.client.invalidateStaticText();
    this.client.invalidateStatuses();
    this.client.invalidateCategories();
    this.client.invalidateMenuNodes();
    this.client.invalidateReports();
    // Clear processed cache (properties must be cleared so next fetch uses new locale)
    this.properties = undefined;
    this.constraintMessages = undefined;
    this.failedLoads.clear();
    // Clear status and category option signals (keyed by entity_type)
    this.statusOptionsCache.set(new Map());
    this.categoryOptionsCache.set(new Map());
    // Reset loading flag to allow a new fetch
    this.loadingEntities = false;
    // Refresh schema eagerly (entities drive sidebar rendering).
    // Properties and constraint messages are NOT eagerly re-fetched here;
    // clearing their processed caches (above) ensures the next consumer
    // triggers a fresh fetch with the correct Accept-Language header,
    // while avoiding unnecessary form rebuilds across the app.
    this.loadEntities();
    // Menu labels are translated server-side; refetch them only once something shows the menu.
    if (this.menuWanted) this.loadMenuNodes();
  }

  /**
   * Refresh only the menu nodes (the `menu` cache version changed). Entities are not refetched.
   * Also the retry for a failed menu load.
   */
  public refreshMenuCache(): void {
    this.client.invalidateMenuNodes();
    this.menuLoadFailed = false;
    this.loadMenuNodes();
  }

  /**
   * Forget the report registry (the `reports` cache version changed, v0.99.0). Nothing is refetched here:
   * stat cards read {@link getReports} when they next load.
   */
  public refreshReportsCache(): void {
    this.client.invalidateReports();
  }

  /**
   * The report registry (`schema_report_views`, v0.99.0) with translated labels, cached until the `reports`
   * or `translations` version moves. Empty on an instance older than v0.99.0.
   */
  public getReports(): Observable<ReportView[]> {
    return this.cached$(() => this.client.peekReports(), () => this.client.getReports());
  }

  /** Loads the menu nodes into the client (which feeds `menuNodes`); a failure sets the error state. */
  private loadMenuNodes(): void {
    this.cached$(() => this.client.peekMenuNodes(), () => this.client.getMenuNodes())
      .subscribe({
        error: err => {
          console.error('Failed to load menu nodes:', err);
          this.menuLoadFailed = true;
          this.menuNodeState$.next('error');
        }
      });
  }

  /**
   * Refresh only the statuses cache.
   * Use when metadata.statuses or metadata.status_types change.
   */
  public refreshStatusesCache(): void {
    this.client.invalidateStatuses();
    this.forgetFailedLoads('statuses');
    this.statusOptionsCache.set(new Map());
  }

  /**
   * Refresh only the entities cache.
   * Use when metadata.entities, metadata.permissions, or metadata.roles change.
   */
  public refreshEntitiesCache(): void {
    // Forget the cached entities to force a fresh HTTP request
    this.client.invalidateEntities();
    // Reset loading flag to allow new fetch
    this.loadingEntities = false;
    this.loadEntities();
  }

  /**
   * Refresh only the properties cache.
   * Use when metadata.properties or metadata.validations change.
   */
  public refreshPropertiesCache(): void {
    // Clear both the processed cache and the client's raw rows
    this.properties = undefined;
    this.client.invalidateProperties();
    // Trigger fetch - will re-enrich with M:M data
    this.getProperties().subscribe();
  }

  public getEntities(): Observable<SchemaEntityTable[]> {
    // Only trigger fetch if not already loaded AND not currently loading
    if (!this.tables() && !this.loadingEntities) {
      this.loadingEntities = true;
      this.loadEntities();
    }

    // Return pre-created observable that updates when signal changes
    return this.tables$;
  }
  public getEntity(key: string): Observable<SchemaEntityTable | undefined> {
    // Resolved through a core entity handle. `rows` is the snapshot this emission carries: an
    // invalidation can land between the signal write and this operator, which would make the live
    // handle report absence for an entity the page was just handed, so the snapshot answers then.
    return this.getEntities().pipe(map(rows => {
      return this.client.entity(key)?.liveRow ?? rows.find(x => x.table_name == key);
    }));
  }
  /**
   * The core handle for entity `key` once the entities have loaded: `undefined` for an unknown entity,
   * and also when the entities fail to load, so a caller that waits on this (the route resolver) never
   * blocks; the page then shows the state it always showed. Shares an in-flight load, and emits
   * synchronously when the entities are warm.
   */
  public getEntityHandle(key: string): Observable<EntityHandle | undefined> {
    return this.cached$(() => this.client.peekEntities(), () => this.client.getEntities()).pipe(
      map(() => this.client.entity(key)),
      catchError(() => of(undefined))
    );
  }
  public getProperties(): Observable<SchemaEntityProperty[]> {
    // Return cached properties if available
    if (this.properties) {
      return of(this.properties);
    }

    // Fetch both properties and tables to enable M:M enrichment.
    // The raw rows and the M:M metadata VIEW are cached by the client (cleared alongside each other).
    // Note: getEntities() returns a signal-derived observable that never completes.
    // We use take(1) to complete after first emission, enabling use with forkJoin/combineLatest.
    return combineLatest([
      this.cached$(() => this.client.peekProperties(), () => this.client.getProperties()),
      this.getEntities().pipe(take(1)),
      this.cached$(() => this.client.peekM2mMetadata(), () => this.client.getM2mMetadata()),
      this.getDimensions(),
    ]).pipe(
      map(([props, tables, m2mMetadata, dimensions]) => {
        // First, set property types (a BIGINT FK to a registered dimension is a Dimension, v0.86.0)
        const typedProps = props.map(p => {
          p.type = this.getPropertyType(p, dimensions);
          return p;
        });

        // Then enrich with M:M virtual properties (including metadata flags) and sort
        const enriched = this.enrichPropertiesWithManyToMany(typedProps, tables, m2mMetadata);
        return enriched.sort(compareBySortOrder);
      }),
      tap(enrichedProps => {
        this.properties = enrichedProps;
      })
    );
  }

  /**
   * The real column names of an entity, read synchronously from the property
   * store without any request (virtual many-to-many properties are left out).
   * Undefined when the store is cold or the entity has no properties in it, so
   * callers fall back to their schema-less behaviour (Q-01, Q-11).
   */
  public getLoadedColumnNames(tableName: string): string[] | undefined {
    if (!this.properties) {
      return undefined;
    }
    const columns = this.properties
      .filter(p => p.table_name === tableName && p.type !== EntityPropertyType.ManyToMany)
      .map(p => p.column_name);
    return columns.length > 0 ? columns : undefined;
  }

  // v0.44.0 getM2mOptionsSourceRpc() removed in v0.46.0.
  // M:M metadata (options_source_rpc, fk_search_modal, show_inline) is now
  // batch-loaded from schema_m2m_properties VIEW during getProperties()
  // and applied to synthetic properties in enrichPropertiesWithManyToMany().

  /**
   * Fetches constraint error messages from the database.
   * Used by ErrorService to display user-friendly error messages
   * instead of PostgreSQL constraint violation codes.
   * Results are cached and preloaded on app initialization.
   */
  public getConstraintMessages(): Observable<ConstraintMessage[]> {
    // Return cached messages if available
    if (this.constraintMessages) {
      return of(this.constraintMessages);
    }

    // A failed load degrades to an empty list (reported by reportLoadError); it is not mirrored into the field
    return this.cached$(() => this.client.peekConstraintMessages(), () => this.client.getConstraintMessages()).pipe(
      tap(messages => {
        if (!this.didLoadFail('constraint_messages')) {
          this.constraintMessages = messages;
        }
      })
    );
  }

  /**
   * Get statuses for a specific entity type from metadata.statuses.
   * Results are cached per entity_type to avoid redundant RPC calls.
   *
   * @param entityType The status_entity_type value (e.g., 'reservation_request', 'issue')
   * @returns Observable of StatusOption array sorted by sort_order
   */
  public getStatusesForEntity(entityType: string): Observable<StatusOption[]> {
    // Call RPC to get statuses filtered by entity_type (cached per type by the client)
    return this.cached$(() => this.client.peekStatuses(entityType), () => this.client.getStatuses(entityType)).pipe(
      // untracked: on a warm cache this runs synchronously inside the caller's reactive context
      tap(statuses => untracked(() => {
        // Also update signal cache for synchronous access (v0.24.0)
        if (this.didLoadFail('statuses', entityType) || this.statusOptionsCache().get(entityType) === statuses) {
          return;
        }
        this.statusOptionsCache.update(cache => {
          const newCache = new Map(cache);
          newCache.set(entityType, statuses);
          return newCache;
        });
      }))
    );
  }

  /**
   * Get cached status options synchronously. Returns empty array if not loaded.
   * Use ensureStatusOptionsLoaded() to trigger loading if needed.
   *
   * @param entityType The status_entity_type value
   * @returns Cached StatusOption array or empty array
   */
  public getStatusOptionsSync(entityType: string): StatusOption[] {
    return this.statusOptionsCache().get(entityType) || [];
  }

  /**
   * Ensure status options are loaded for an entity type.
   * This triggers loading if not already cached or loading.
   * Use with getStatusOptionsSync() for subscription-free access in effects.
   *
   * @param entityType The status_entity_type value
   */
  public ensureStatusOptionsLoaded(entityType: string): void {
    // Check signal cache first
    if (this.statusOptionsCache().has(entityType)) {
      return;
    }
    // Trigger load (will update signal cache via tap in getStatusesForEntity)
    this.getStatusesForEntity(entityType).subscribe();
  }

  /**
   * Invalidate status options cache.
   * Call when statuses are modified to force reload on next access.
   *
   * @param entityType Optional - invalidate specific entity type, or all if not provided
   */
  public invalidateStatusCache(entityType?: string): void {
    this.client.invalidateStatuses(entityType);
    this.forgetFailedLoads('statuses', entityType);
    if (entityType) {
      // Invalidate specific entity type
      this.statusOptionsCache.update(cache => {
        const newCache = new Map(cache);
        newCache.delete(entityType);
        return newCache;
      });
    } else {
      // Invalidate all
      this.statusOptionsCache.set(new Map());
    }
  }

  // ===========================================================================
  // CATEGORY CACHE (v0.34.0) - mirrors Status cache pattern
  // ===========================================================================

  /**
   * Get categories for a specific entity type from metadata.categories.
   * Results are cached per entity_type to avoid redundant RPC calls.
   */
  public getCategoriesForEntity(entityType: string): Observable<CategoryOption[]> {
    return this.cached$(() => this.client.peekCategories(entityType), () => this.client.getCategories(entityType)).pipe(
      // untracked: on a warm cache this runs synchronously inside the caller's reactive context
      tap(categories => untracked(() => {
        if (this.didLoadFail('categories', entityType) || this.categoryOptionsCache().get(entityType) === categories) {
          return;
        }
        this.categoryOptionsCache.update(cache => {
          const newCache = new Map(cache);
          newCache.set(entityType, categories);
          return newCache;
        });
      }))
    );
  }

  /**
   * Get cached category options synchronously. Returns empty array if not loaded.
   * Use ensureCategoryOptionsLoaded() to trigger loading if needed.
   */
  public getCategoryOptionsSync(entityType: string): CategoryOption[] {
    return this.categoryOptionsCache().get(entityType) || [];
  }

  /**
   * Ensure category options are loaded for an entity type.
   * Triggers loading if not already cached or loading.
   */
  public ensureCategoryOptionsLoaded(entityType: string): void {
    if (this.categoryOptionsCache().has(entityType)) {
      return;
    }
    this.getCategoriesForEntity(entityType).subscribe();
  }

  /**
   * Replace the `<column>.status_key` and `<column>.category_key` filters of a dashboard widget with
   * the real column and ids, read through core's cache. Emits synchronously when no filter names a
   * key, so a widget with plain filters keeps its request order.
   *
   * Invalidation goes through this service, not only the client: a failed load leaves a `failedLoads`
   * entry that would otherwise keep the signal caches from filling after the retry succeeds.
   *
   * @param properties The properties of the filtered entity
   * @throws KeyFilterError Through the Observable's error channel
   */
  public resolveWidgetFilters(filters: FilterCriteria[] | undefined, properties: SchemaEntityProperty[]): Observable<FilterCriteria[]> {
    if (!hasKeyFilters(filters)) return of(filters ?? []);
    return fromCore(() => resolveKeyFilters(filters, properties, {
      getStatuses: entityType => this.client.getStatuses(entityType),
      getCategories: entityType => this.client.getCategories(entityType),
      invalidateStatuses: entityType => this.invalidateStatusCache(entityType),
      invalidateCategories: entityType => this.invalidateCategoryCache(entityType),
    }));
  }

  /**
   * Invalidate category options cache.
   */
  public invalidateCategoryCache(entityType?: string): void {
    this.client.invalidateCategories(entityType);
    this.forgetFailedLoads('categories', entityType);
    if (entityType) {
      this.categoryOptionsCache.update(cache => {
        const newCache = new Map(cache);
        newCache.delete(entityType);
        return newCache;
      });
    } else {
      this.categoryOptionsCache.set(new Map());
    }
  }

  // ===========================================================================
  // GUIDED FORM SUPPORT (v0.48.0)
  // ===========================================================================

  public getGuidedFormDefinitions(): Observable<GuidedFormDefinition[]> {
    return this.cached$(() => this.client.peekGuidedFormDefinitions(), () => this.client.getGuidedFormDefinitions());
  }

  public getGuidedFormSteps(): Observable<GuidedFormStep[]> {
    return this.cached$(() => this.client.peekGuidedFormSteps(), () => this.client.getGuidedFormSteps());
  }

  public getEntityGuidedFormKey(tableName: string): string | undefined {
    const entities = this.tables();
    if (!entities) return undefined;
    const entity = entities.find(e => e.table_name === tableName);
    return entity?.guided_form_key || undefined;
  }

  public getGuidedFormForEntity(table: SchemaEntityTable): Observable<{ definition: GuidedFormDefinition | null, steps: GuidedFormStep[] }> {
    if (!table.guided_form_key) {
      return of({ definition: null, steps: [] });
    }
    return combineLatest([
      this.getGuidedFormDefinitions(),
      this.getGuidedFormSteps()
    ]).pipe(
      map(([definitions, steps]) => ({
        definition: definitions.find(d => d.guided_form_key === table.guided_form_key) || null,
        steps: steps.filter(s => s.guided_form_key === table.guided_form_key)
      }))
    );
  }

  public invalidateGuidedFormCache(): void {
    this.client.invalidateGuidedForms();
    this.forgetFailedLoads('guided_forms');
    this.forgetFailedLoads('guided_form_steps');
  }

  public getPropertiesForEntity(table: SchemaEntityTable): Observable<SchemaEntityProperty[]> {
    return this.getProperties().pipe(map(props => {
      return props.filter(p =>
        p.table_name == table.table_name
      );
    }));
  }
  public getPropertiesForEntityFresh(table: SchemaEntityTable): Observable<SchemaEntityProperty[]> {
    // Fetch fresh from database, bypass cache
    return fromCore(() => this.client.fetchPropertiesFresh())
      .pipe(
        catchError(err => { throw toLegacyError(err); }),
        map(props => {
          return props
            .filter(p => p.table_name == table.table_name)
            .map(p => {
              p.type = this.getPropertyType(p, this.client.peekDimensions());
              return p;
            });
        })
      );
  }
  private getPropertyType(val: SchemaEntityProperty, dimensions?: readonly SchemaDimension[]): EntityPropertyType {
    return coreGetPropertyType(val, dimensions);
  }

  /**
   * The dimensions registry (`schema_dimensions`, v0.86.0), cached with the properties and forgotten with
   * them. Empty on an instance older than v0.85.0.
   */
  public getDimensions(): Observable<SchemaDimension[]> {
    return this.cached$(() => this.client.peekDimensions(), () => this.client.getDimensions());
  }
  public static propertyToSelectString(prop: SchemaEntityProperty): string {
    return corePropertyToSelectString(prop);
  }

  /**
   * Returns the PostgREST select string for a property in edit forms.
   * For FK fields, returns only the column name (raw ID) instead of embedded objects.
   * Edit forms need primitive IDs for form controls, not display objects.
   */
  public static propertyToSelectStringForEdit(prop: SchemaEntityProperty): string {
    return corePropertyToSelectStringForEdit(prop);
  }

  /**
   * Returns a lightweight PostgREST select string optimized for list pages.
   * PhotoGallery fetches only file IDs (for client-side count) instead of full file metadata.
   * All other types delegate to propertyToSelectString().
   */
  public static propertyToSelectStringForList(prop: SchemaEntityProperty): string {
    return corePropertyToSelectStringForList(prop);
  }

  public getPropsForList(table: SchemaEntityTable): Observable<SchemaEntityProperty[]> {
    return this.getPropertiesForEntity(table)
      .pipe(map(props => propsForList(table, props)));
  }
  public getPropsForDetail(table: SchemaEntityTable): Observable<SchemaEntityProperty[]> {
    return this.getPropertiesForEntity(table)
      .pipe(map(props => propsForDetail(props)));
  }
  public getPropsForCreate(table: SchemaEntityTable): Observable<SchemaEntityProperty[]> {
    return this.getPropertiesForEntity(table)
      .pipe(map(props => propsForCreate(props)));
  }
  public getPropsForEdit(table: SchemaEntityTable): Observable<SchemaEntityProperty[]> {
    return this.getPropertiesForEntity(table)
      .pipe(map(props => propsForEdit(props)));
  }
  public getPropsForFilter(table: SchemaEntityTable): Observable<SchemaEntityProperty[]> {
    return this.getPropertiesForEntity(table)
      .pipe(map(props => propsForFilter(props)));
  }
  public static getFormValidatorsForProperty(prop: SchemaEntityProperty): ValidatorFn[] {
    // The rules (which apply, in what order) come from core; this maps each onto Angular's Validators.
    return validationRules(prop).map(validatorForRule);
  }
  public static getDefaultValueForProperty(prop: SchemaEntityProperty): any {
    return coreGetDefaultValueForProperty(prop);
  }

  /**
   * Get the column span for a property based on custom width or type-based defaults
   */
  public static getColumnSpan(property: SchemaEntityProperty): number {
    return coreGetColumnSpan(property);
  }

  /**
   * Get all inverse relationships for a given entity.
   * Returns tables that have foreign keys pointing to this entity.
   *
   * Example: For entity 'issue_statuses', finds all tables with FK to issue_statuses
   * (e.g., issues.status -> issue_statuses.id)
   */
  public getInverseRelationships(targetTable: string, excludeTables?: Set<string>): Observable<InverseRelationshipMeta[]> {
    return this.getProperties().pipe(
      map(props => inverseRelationships(props, this.tables(), targetTable, excludeTables))
    );
  }

  /**
   * Derive junction table names from enriched properties.
   * Looks for virtual M:M properties and extracts their junction table names.
   * This is cheaper than re-detecting from scratch since M:M properties are already identified.
   */
  private getJunctionTableNamesFromProperties(props: SchemaEntityProperty[]): Set<string> {
    return coreGetJunctionTableNamesFromProperties(props);
  }

  /**
   * Detect junction tables using structural heuristics.
   * A junction table must have exactly 2 FKs to 'public' schema and only metadata columns.
   *
   * @param tables All entity tables in the schema
   * @param properties All properties across all tables
   * @returns Map of junction table name to array of M:M metadata (bidirectional)
   */
  private detectJunctionTables(
    tables: SchemaEntityTable[],
    properties: SchemaEntityProperty[]
  ): Map<string, ManyToManyMeta[]> {
    return coreDetectJunctionTables(tables, properties);
  }

  /**
   * Enrich properties with virtual M:M properties based on detected junctions.
   * Creates synthetic properties for each M:M relationship.
   *
   * @param properties Original properties from database
   * @param tables All entity tables
   * @returns Properties array with added virtual M:M properties
   */
  private enrichPropertiesWithManyToMany(
    properties: SchemaEntityProperty[],
    tables: SchemaEntityTable[],
    m2mMetadata: M2mPropertyMetadata[] = []
  ): SchemaEntityProperty[] {
    return coreEnrichPropertiesWithManyToMany(properties, tables, m2mMetadata);
  }

  /**
   * Get M:M relationships for a given table.
   * Public method for components to check if table has M:M relationships.
   *
   * @param tableName The table to get M:M relationships for
   * @returns Observable of M:M metadata array (may be empty)
   */
  public getManyToManyRelationships(tableName: string): Observable<ManyToManyMeta[]> {
    return this.getProperties().pipe(
      map(props => {
        // Properties are already enriched, just filter for M:M on this table
        return props
          .filter(p => p.table_name === tableName && p.type === EntityPropertyType.ManyToMany)
          .map(p => p.many_to_many_meta!)
          .filter(meta => meta !== undefined);
      })
    );
  }

  /**
   * Get all detected junction tables.
   * Used by ERD service to hide junction tables from diagram.
   *
   * @returns Observable of Set of junction table names
   */
  public getDetectedJunctionTables(): Observable<Set<string>> {
    return this.getProperties().pipe(
      map(props => this.getJunctionTableNamesFromProperties(props))
    );
  }

  /**
   * The sidebar menu: the non-junction entities and the cached menu nodes passed through core
   * `buildMenu` (hidden nodes, ordering and placement are core's rules). Emits `loading` until
   * both have arrived, `error` when the nodes fail to load (never an unfiltered entity list),
   * then `ready`. Subscribing starts the node load if nothing is cached; core caches and shares
   * the one in-flight request, so any number of subscribers and navigations send one request.
   * A new emission follows a refresh ({@link refreshMenuCache}) or locale change.
   */
  public getMenu(): Observable<MenuState> {
    return defer(() => {
      this.menuWanted = true;
      if (this.client.peekMenuNodes() === undefined && !this.menuLoadFailed) {
        this.loadMenuNodes();
      }
      return combineLatest([
        this.getEntities(),
        this.getDetectedJunctionTables(),
        this.menuNodeState$
      ]);
    }).pipe(
      map(([allTables, junctions, nodes]): MenuState => {
        if (nodes === 'error') return { status: 'error' };
        if (nodes === 'loading') return { status: 'loading' };
        const eligible = allTables.filter(t => !junctions.has(t.table_name));
        return { status: 'ready', entries: buildMenu(eligible, nodes) };
      })
    );
  }

  /**
   * Get entities for the Entity Management admin page.
   * Excludes junction tables but includes entities the menu hides.
   */
  public getEntitiesForManagement(): Observable<SchemaEntityTable[]> {
    return combineLatest([
      this.getEntities(),
      this.getDetectedJunctionTables()
    ]).pipe(
      map(([allTables, junctions]) =>
        allTables.filter(t => !junctions.has(t.table_name))
      )
    );
  }

  // ===========================================================================
  // STATIC TEXT SYSTEM (v0.17.0)
  // ===========================================================================

  /**
   * Fetch all static text entries from the database.
   * Results are cached with shareReplay to avoid redundant HTTP requests.
   *
   * @returns Observable of all StaticText entries with itemType discriminator
   */
  public getStaticText(): Observable<StaticText[]> {
    return this.cached$(() => this.client.peekStaticText(), () => this.client.getStaticText());
  }

  /**
   * Get static text entries for a specific entity.
   *
   * @param tableName The entity table name (e.g., 'reservation_requests')
   * @returns Observable of StaticText entries for that table
   */
  public getStaticTextForEntity(tableName: string): Observable<StaticText[]> {
    return this.getStaticText().pipe(
      map(items => items.filter(item => item.table_name === tableName))
    );
  }

  /**
   * Refresh only the static text cache.
   * Use when metadata.static_text changes.
   */
  public refreshStaticTextCache(): void {
    this.client.invalidateStaticText();
    this.forgetFailedLoads('static_text');
  }

  /**
   * Resolves the metadata render plan (no overlay) and maps it back to renderable items.
   * Same combineLatest source as the former per-mode pipelines, so emission timing is unchanged.
   */
  private renderablesFor(table: SchemaEntityTable, mode: 'detail' | 'create' | 'edit'): Observable<RenderableItem[]> {
    return combineLatest([
      this.getPropertiesForEntity(table),
      this.getStaticTextForEntity(table.table_name)
    ]).pipe(
      map(([properties, staticTexts]) =>
        resolvePlan({ properties, staticTexts }, mode).items.map(i => i.kind === 'property' ? i.property : i.block))
    );
  }

  /**
   * Get all renderable items (properties + static text) for Detail page.
   * Merges properties and static text, then sorts by sort_order.
   *
   * @param table The entity to get renderables for
   * @returns Observable of RenderableItem[] sorted by sort_order
   */
  public getDetailRenderables(table: SchemaEntityTable): Observable<RenderableItem[]> {
    return this.renderablesFor(table, 'detail');
  }

  /**
   * Get all renderable items (properties + static text) for Create page.
   * Merges properties and static text, then sorts by sort_order.
   *
   * @param table The entity to get renderables for
   * @returns Observable of RenderableItem[] sorted by sort_order
   */
  public getCreateRenderables(table: SchemaEntityTable): Observable<RenderableItem[]> {
    return this.renderablesFor(table, 'create');
  }

  /**
   * Get all renderable items (properties + static text) for Edit page.
   * Merges properties and static text, then sorts by sort_order.
   *
   * @param table The entity to get renderables for
   * @returns Observable of RenderableItem[] sorted by sort_order
   */
  public getEditRenderables(table: SchemaEntityTable): Observable<RenderableItem[]> {
    return this.renderablesFor(table, 'edit');
  }

  /**
   * Get the column span for any renderable item (property or static text).
   * Static text uses column_width directly; properties use type-based defaults.
   *
   * @param item The renderable item
   * @returns Column span (1 = half width, 2 = full width)
   */
  public static getRenderableColumnSpan(item: RenderableItem): number {
    return coreGetRenderableColumnSpan(item);
  }

  // ===========================================================================
  // ENTITY ACTIONS SYSTEM (v0.18.0)
  // ===========================================================================

  /**
   * Get entity actions for a specific table.
   * Returns actions that the current user has permission to see (can_execute = true).
   * Actions are sorted by sort_order.
   *
   * NOTE: This method does NOT cache results because:
   * 1. Actions include can_execute which depends on current user's JWT
   * 2. JWT roles can change between requests (login/logout)
   * 3. Actions are only fetched on Detail page load (low frequency)
   *
   * @param tableName The entity table name (e.g., 'reservation_requests')
   * @returns Observable of EntityAction[] sorted by sort_order
   */
  public getEntityActions(tableName: string): Observable<EntityAction[]> {
    // A failure is reported by reportLoadError and degrades to an empty list (graceful degradation)
    return fromCore(() => this.client.getEntityActions(tableName));
  }

  /**
   * The instance's domain and framework versions (`schema_domain_version`), or
   * `undefined` on an instance older than v0.77.0. Never cached; read when the
   * about modal opens.
   */
  public getDomainVersion(): Observable<DomainVersionInfo | undefined> {
    return fromCore(() => this.client.getDomainVersion());
  }
}
