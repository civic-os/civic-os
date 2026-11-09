# Multi-Language (i18n) System Design

> Phase 1 (v0.57.0): Foundation + Angular system strings

## Overview

Civic OS serves municipalities with diverse populations. The i18n system enables framework UI strings (buttons, labels, error messages) to display in the user's preferred language. Instance-specific metadata translations (entity names, property labels) are deferred to Phase 2.

## Architecture

### Three-Layer Translation Stack

```
┌─────────────────────────────────────────────────────────┐
│  Angular Frontend                                       │
│  ┌───────────────┐  ┌──────────────┐  ┌──────────────┐ │
│  │ TranslatePipe  │→│ Translation  │→│ Locale       │ │
│  │ {{ key |      │  │ Service      │  │ Service      │ │
│  │   translate }} │  │ (cache+fetch)│  │ (signal)     │ │
│  └───────────────┘  └──────┬───────┘  └──────┬───────┘ │
│                            │                  │         │
│  ┌─────────────────────────┼──────────────────┼───────┐ │
│  │ Locale HTTP Interceptor │                  │       │ │
│  │ Adds Accept-Language    │                  │       │ │
│  └─────────────────────────┼──────────────────┼───────┘ │
└────────────────────────────┼──────────────────┼─────────┘
                             │                  │
┌────────────────────────────┼──────────────────┼─────────┐
│  PostgREST                 │                  │         │
│  Accept-Language header → GUC variable        │         │
│  request.header.accept-language               │         │
└────────────────────────────┼──────────────────┼─────────┘
                             │                  │
┌────────────────────────────┼──────────────────┼─────────┐
│  PostgreSQL                │                  │         │
│  ┌──────────────────┐   ┌─┴──────────────┐   │         │
│  │ metadata.         │   │ metadata.t()    │   │         │
│  │ translations      │   │ (lookup fn)     │   │         │
│  │ (source, key,     │   │ locale→text     │   │         │
│  │  locale, text)    │   │ fallback chain  │   │         │
│  └──────────────────┘   └────────────────┘   │         │
│                                               │         │
│  ┌────────────────────────────────────────┐   │         │
│  │ civic_os_users_private.locale          │←──┘         │
│  │ (persisted preference)                 │             │
│  └────────────────────────────────────────┘             │
└─────────────────────────────────────────────────────────┘
```

### Translation Fallback Chain

When `TranslationService.get(key)` is called:

1. **Cached locale translations** — fetched from DB via `get_translations_for_locale` RPC
2. **Bundled English fallback** — static import of `en.translations.ts` (synchronous, zero-latency)
3. **Raw key name** — last resort (e.g., `nav.home`) indicating a missing translation

### Locale Resolution Priority

Locale resolution happens in two phases because the JWT isn't available at service init time (Keycloak auth flow hasn't completed yet).

**Phase 1 — Immediate (in `resolveInitialLocale()`, before auth):**

1. `localStorage['civic-os-locale']` — cached from last explicit choice (fast bootstrap, avoids flash of wrong language)
2. `navigator.language` — browser preference (first two-letter segment, e.g., `en-US` → `en`)
3. Instance `defaultLocale` from runtime config (falls back to `'en'` if unset)

**Phase 2 — After auth (in `initFromJwt()`):**

4. JWT `locale` claim (synced from `civic_os_users_private.locale` via Keycloak) — overrides Phase 1 result and syncs back to localStorage

**Dual-write on `setLocale()`:** When the user explicitly changes their language in Settings, it writes to both `localStorage` (for fast bootstrap on next page load) and `civic_os_users_private.locale` via PostgREST PATCH (canonical source of truth for authenticated users). This keeps the two in sync so Phase 1 and Phase 2 agree on next visit.

## Key Design Decisions

### Static TypeScript Import vs HTTP Fetch

**Decision**: English fallback strings are bundled via static TypeScript import, not fetched via HTTP.

**Rationale**: The original design used `HttpClient.get('assets/i18n/en.json')` but this caused problems:
- Unflushed HTTP requests in tests (every component importing `TranslatePipe` triggered a background fetch)
- Race condition between fallback load and first `get()` call
- No benefit to async loading for the default language (always needed, always the same)

The `en.translations.ts` file is the single source of truth. It's ~10KB, well within acceptable bundle overhead for eliminating an entire class of async timing issues.

### No ngx-translate Dependency

**Decision**: Custom `TranslationService` + `TranslatePipe` (~200 lines total) instead of ngx-translate.

**Rationale**:
- Our translations live in PostgreSQL, not JSON files — ngx-translate's file-based loaders don't fit
- Signal-based reactivity integrates naturally with Angular's zoneless architecture
- The translation logic is simple: key lookup + `{{param}}` interpolation + fallback chain
- No maintenance burden tracking a third-party library's Angular version compatibility

### English Short-Circuit in `metadata.t()`

**Decision**: The database `t()` function returns the default text immediately when locale is `'en'`, skipping all table lookups.

**Rationale**: Most Civic OS instances are English-only. The `t()` function will be used in Phase 2 to wrap schema VIEW columns. Zero overhead for the default case means no performance regression for instances that don't use i18n.

**Amendment (v0.82.2)**: The short-circuit compares against `'en'` exactly, so it only holds if `current_locale()` returns exactly `'en'` for English requests. Until v0.82.2 it returned the raw header, and the browser's own `en-US,en;q=0.9` missed the short-circuit. See [Locale Normalization (v0.82.2)](#locale-normalization-v0822).

### `Accept-Language` Header for Locale Transport

**Decision**: The Angular locale interceptor adds `Accept-Language: {locale}` to all PostgREST requests. PostgreSQL reads it via `current_setting('request.header.accept-language', true)`.

**Rationale**: This reuses PostgREST's existing GUC variable mechanism (same pattern as JWT claims). No schema changes, no session state — the locale travels with each request. The interceptor follows the exact same pattern as `impersonation.interceptor.ts`.

**Amendment (v0.82.2)**: The header is sent for every locale, `en` included. Until v0.82.2 the interceptor, and core's `SchemaClient` after it, skipped it for English to save request overhead, so the browser's own header reached PostgREST. A user whose browser preferred a language the instance does not offer (say `fr-FR,fr;q=0.9`, with `fr` not in `supportedLocales`) saw an English UI with any French metadata translations, and paid a translations lookup per string. A regional-English browser (`en-US,en;q=0.9`) missed `t()`'s English short-circuit the same way; [Locale Normalization (v0.82.2)](#locale-normalization-v0822) fixes that in the database for every client, and the explicit header fixes it for the app and the SDK on any core version. The MCP server sends `Accept-Language: en` as a transport default: Node's `fetch` otherwise sends `*`.

### Conditional Language Tab

**Decision**: The Language tab in Settings only appears when `supportedLocales.length > 1`.

**Rationale**: English-only instances (the majority) shouldn't see a useless Language tab. The tab appears automatically when an instance adds a second locale to its runtime config.

## Database Schema

### `metadata.translations` Table

```sql
CREATE TABLE metadata.translations (
  id SERIAL PRIMARY KEY,
  source_type VARCHAR(50) NOT NULL,  -- 'ui', 'entity', 'property', etc.
  source_key TEXT NOT NULL,           -- 'nav.home', 'error.forbidden'
  locale VARCHAR(10) NOT NULL,        -- 'en', 'es', 'es-MX'
  translated_text TEXT NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE (source_type, source_key, locale)
);
```

- **RLS**: `web_anon` and `authenticated` can SELECT. Only admin can INSERT/UPDATE/DELETE.
- **`source_type`**: Discriminator for Phase 2 (entity names, property labels, status labels, etc.). Phase 1 uses `'ui'` exclusively.

### RPCs

| Function | Access | Purpose |
|----------|--------|---------|
| `get_translations_for_locale(p_locale)` | All roles | Bulk fetch all UI translations for a locale |
| `upsert_translations(p_translations JSONB)` | Admin only | Bulk insert/update translations |
| `get_missing_translations(p_target_locale)` | Admin only | Coverage report: keys without translations |

### `metadata.t()` Function

```sql
metadata.t(p_source_type TEXT, p_source_key TEXT, p_default_text TEXT) → TEXT
```

- Reads locale from `request.header.accept-language` GUC
- Short-circuits for `'en'` → returns `p_default_text` (zero overhead)
- Fallback: exact locale (`es-MX`) → base language (`es`) → `p_default_text`
- Marked `STABLE` for query plan caching

## Frontend Services

### LocaleService (`src/app/services/locale.service.ts`)

Signal-based service following the `ThemeService` pattern:
- `locale: Signal<string>` — current locale (readonly)
- `supportedLocales: LocaleInfo[]` — configured locales with display names
- `setLocale(code)` — updates signal + persists to `civic_os_users_private`
- `effect()` sets `document.documentElement.lang` and `dir` attributes

### TranslationService (`src/app/services/translation.service.ts`)

- Fetches translations via `get_translations_for_locale` RPC on locale change
- Caches in `Map<string, string>` per locale
- `get(key, params?)` — lookup with `{{param}}` interpolation
- `version: Signal<number>` — increments on each fetch to trigger pipe re-evaluation
- Strings written outside a template (DOM attributes, third-party library options, such as Leaflet marker and cluster names) must be re-applied in an `effect()` that reads `version()`, not `locale()`: `version` moves only once the new locale's strings have loaded, while `locale` moves before. `GeoPointMapComponent.relabelMarkers()` is the reference (v0.81.4)

### TranslatePipe (`src/app/pipes/translate.pipe.ts`)

- Impure pipe that reads `translationService.version()` signal to re-evaluate on locale change
- Usage: `{{ 'nav.home' | translate }}` or `{{ 'form.min_value' | translate:{ min: 5 } }}`

### Locale Interceptor (`src/app/interceptors/locale.interceptor.ts`)

- Adds `Accept-Language: {locale}` to all PostgREST requests, `en` included (since v0.82.2), so the browser's own header never reaches `metadata.t()`
- Skips non-PostgREST URLs
- Core's `SchemaClient` sends the same header from its `locale` option (default `en`), and the MCP server sends `en`
- Follows `impersonation.interceptor.ts` pattern exactly

## Testing

### `provideTranslationTesting()` Utility

Shared test utility at `src/app/testing/translation-testing.ts` that provides mock `LocaleService` and `TranslationService`. Returns English text from bundled `EN_TRANSLATIONS` so existing test assertions work without changes.

Required in any spec file where components import `TranslatePipe`.

## Phase 2: Metadata Translations (v0.58.0)

Phase 2 wraps instance-specific metadata text (entity names, property labels, status names, etc.) with `metadata.t()` in 7 public VIEWs. The `Accept-Language` header — already sent by the locale interceptor — drives translation lookup at query time.

### Source Types and Key Conventions

Each metadata type uses a unique `source_type` and hierarchical dot-notation `source_key`:

| Source Type | Key Pattern | Example |
|-------------|-------------|---------|
| `entity` | `{table_name}.display_name` | `Issue.display_name` |
| `entity` | `{table_name}.description` | `Issue.description` |
| `property` | `{table_name}.{column_name}.display_name` | `Issue.street_address.display_name` |
| `property` | `{table_name}.{column_name}.description` | `Issue.description.description` |
| `status` | `{entity_type}.{status_key}.display_name` | `issue.new.display_name` |
| `status` | `{entity_type}.{status_key}.description` | `issue.new.description` |
| `category` | `{entity_type}.{category_key}.display_name` | `time_entry.billable.display_name` |
| `static_text` | `{table_name}.{id}` | `Issue.42` |
| `action` | `{table_name}.{action_name}.{column}` | `Issue.approve.display_name` |
| `action_param` | `{table_name}.{action_name}.{param_name}.{column}` | `Issue.approve.reason.display_name` |
| `guided_form_step` | `{guided_form_key}.{step_key}.display_name` | `building_use.contact_info.display_name` |
| `instance_config` | `{config_key}.display_name`, `{config_key}.description` | `app_title.display_name` |
| `instance_config_group` | `{group_key}.display_name`, `{group_key}.description` | `appearance.display_name` |

**Key design choice**: Status and category keys use `status_key`/`category_key` (not `display_name`) for stability across renames.

### VIEWs Modified

All 7 VIEWs are recreated with `metadata.t()` wrapping on translatable text columns:

1. `schema_entities` — `display_name`, `description`
2. `schema_properties` — `display_name`, `description`
3. `statuses` — `display_name`, `description`
4. `categories` — `display_name`, `description`
5. `static_text` — `content`
6. `schema_entity_actions` — `display_name`, `description`, `confirmation_message`, `disabled_tooltip`, `default_success_message` + embedded param `display_name`, `placeholder`
7. `schema_guided_form_steps` — `display_name`, `description`

### PostgREST 13 Header Handling

PostgREST 13+ stores request headers in a single `request.headers` JSON GUC, not individual `request.header.<name>` GUCs. Hyphenated header names like `accept-language` can never be individual GUCs because PostgreSQL identifiers don't support hyphens. The `metadata.current_locale()` function was updated to read from the JSON blob with a legacy fallback:

```sql
SELECT COALESCE(
  NULLIF(current_setting('request.headers', true)::json->>'accept-language', ''),
  NULLIF(current_setting('request.header.accept-language', true), ''),
  'en'
);
```

### Locale Normalization (v0.82.2)

**Problem**: The locale interceptor (and core's schema client) sends no `Accept-Language` header when the locale is `en`, to save request overhead. The browser then sends its own header, for example `en-US,en;q=0.9`. `current_locale()` returned that raw string, so `t()` missed its English short-circuit and ran two translations lookups per string that could never match: the whole header, then the base language `en` (`split_part` on `-`). On the mottpark example, `GET /schema_properties` (268 rows, as `testadmin`) took about 5.8 s with `Accept-Language: en-US,en;q=0.9` and about 0.5 s without the header. Every instance and every regional-English browser was affected.

**Decision**: `current_locale()` (plpgsql, still `STABLE`, same sources: the `request.headers` JSON blob, then the legacy GUC) returns one normalized language tag:

| Header | `current_locale()` |
|---|---|
| none, empty, `*`, or not a language tag | `en` |
| `en`, `en-US,en;q=0.9`, `EN-gb`, `en_AU` | `en` |
| `es`, `es;q=0.8` | `es` |
| `es-mx,es;q=0.9` | `es-MX` |
| `zh-hant-tw` | `zh-Hant-TW` |
| `fr-FR,fr;q=0.9,en;q=0.8` | `fr-FR` |

Only the first language range counts (browsers list ranges in preference order), its quality value is dropped and `_` is read as `-`. A tag must match `^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$`, else it is `en`.

**Casing, not lowercasing**: The language subtag is lowercased, a 2-letter region uppercased and a 4-letter script title-cased. `metadata.translations.locale` stores tags like `es-MX` and `t()` compares them with `=`, so lowercasing the whole tag would have broken exact regional matches that worked before.

**Regional fallback stays in `t()`**: Non-English regional tags keep their region. `t()` already tries the exact tag and then the base language (`es-AR` → `es`), so `current_locale()` does not drop the region. Only English collapses to `en`, because English has no translation rows for metadata (the defaults are the English text) and `t()` returns the default for `en` without a lookup.

**Behavior changes**:
- A regional-English request no longer sees `en` rows from `metadata.translations` through `t()`. Before, its base-language fallback could find them; now it gets the default text, as a plain `en` request always did. Core seeds `en` rows only for `ui` strings, which `get_translations_for_locale` serves to the app directly, not through `t()`.
- A request whose first range is not a language tag (for example `*`) is English rather than a lookup for `*`.
- A session that has used `request.headers` before reads `''` from it rather than NULL; `current_locale()` now treats that as no header instead of failing to cast `''` to JSON.

**Unchanged**: `get_translation_defaults()` forces `{"accept-language":"en"}`, which still gives `en`. RTL locales (`ar`, `he`, `fa`, `ur`, `ps`, `prs`) are plain language subtags and pass through as they are. The frontend's `supportedLocales` holds the codes the interceptor sends, which normalize to themselves when they follow BCP 47 casing. `translate_widget_config()` and the other short-circuits that compare `current_locale()` with `'en'` benefit the same way. The function keeps its ACL (`CREATE OR REPLACE`), and `web_anon` keeps EXECUTE because `t()` runs inside anonymously readable views.

**Clients**: Normalization covers every client, but it cannot tell a browser's own header from a chosen locale. The same release has the app, core's `SchemaClient` and the MCP server always send their locale, `en` included (see the [header transport amendment](#accept-language-header-for-locale-transport)), so a browser preferring a language the instance does not offer no longer gets that language's metadata under an English UI.

**Real non-English requests**: Normalization does not speed up a request that needs translations (`es` stayed at about 3 s on that load). The cause was the lookup's collation, fixed in the same release; see [Lookup Collation](#lookup-collation-v0822).

**Tests**: `tests/functional/v0-82-2-current-locale-test.sh` covers the header table above, the `''` GUC case, translations resolving through `t()` and `schema_properties` (`es`, `es-MX`, lowercase `es-mx`, `es-AR` falling back to `es`, `ar`), the English default with an `en` row present, `get_translation_defaults()`, `STABLE` and the API role grants.

### Lookup Collation (v0.82.2)

**Problem**: A PL/pgSQL function's parameters and local variables take the collation of the arguments it is called with. `schema_properties` passes `information_schema` names (type `sql_identifier`, collation `"C"`) to `t()`, so `t()` compared `source_type`, `source_key` and `locale` under `"C"`. The `(source_type, source_key, locale)` btree index on `metadata.translations` is built under the database default collation, and an index only serves comparisons under its own collation, so every `t()` call scanned the whole table sequentially. On mottpark (about 4,000 translation rows) each call cost about 2 ms, and `GET /schema_properties` (268 rows, as `testadmin`) took about 3.1 s with `Accept-Language: es` against about 0.5 s with `en`.

**Decision**: Migration `v0-82-2-translation-lookup-collation` adds `COLLATE "default"` to the parameter and variable side of both lookups. Equality under `"C"` and under the default (deterministic) collation agree, so results do not change; only the plan does. The same `es` request now takes about 0.6 s, on par with English.

**Rule for new lookup functions**: A PL/pgSQL or SQL function that looks rows up by text arguments, and can be called with `information_schema` names or other `"C"`-collated values, should compare under `COLLATE "default"` (or the index's collation) so its index stays usable. `EXPLAIN` of the view does not show the problem, because the scan happens inside the function; `pg_stat_xact_user_tables.seq_scan`, or `auto_explain` with `log_nested_statements`, does.

**Tests**: The same functional test disables sequential scans, calls `t()` with `"C"`-collated keys and asserts that `metadata.translations` was not scanned sequentially in the transaction. It fails against the v0.57.0 body.

### VIEW Recreation (Collation)

VIEWs wrapped with `metadata.t()` must use `DROP VIEW IF EXISTS ... CASCADE` + `CREATE VIEW`, not `CREATE OR REPLACE VIEW`. The `t()` function returns `TEXT` with collation `"C"`, while original columns use collation `"default"` — PostgreSQL rejects collation changes via `CREATE OR REPLACE`. The `schema_entity_dependencies` VIEW (depends on `schema_properties`) must be explicitly recreated after the CASCADE drop.

### Frontend Cache Invalidation

When the user changes locale, the frontend must re-fetch schema metadata because VIEWs return different text based on `Accept-Language`. Both `SchemaService` and `DashboardService` use an `effect()` watching `LocaleService.locale()` that calls `refreshCache()` on changes (skipping the initial emission).

**Bug fix**: `SchemaService.refreshCache()` was missing category cache clearing — status caches were cleared but categories were not.

**Translation edits in other browsers (v0.81.1).** A locale change is local; a translation edit is not. Since v0.81.1 the `translations` row of `schema_cache_versions` reads `metadata.translations_version`, a singleton stamped with `clock_timestamp()` by statement-level `AFTER INSERT OR UPDATE OR DELETE` and `AFTER TRUNCATE` triggers on `metadata.translations` (the `metadata.menu_version` pattern). Before, the row was `MAX(updated_at)`, which a delete never moves, and nothing in the app read it.

- `VersionService` reports `translationsNeedsRefresh` when the row moves, and `schemaVersionGuard` then drops every translated cache: `TranslationService.clearCache()`, `SchemaService.refreshCache()`, `SchemaService.invalidateGuidedFormCache()`, `DashboardService.refreshCache()` and `ProfileService.invalidateCache()` (profile extension labels go through `metadata.t('entity', ...)`; `ConfigService` fetches values without labels, so it is left alone). It skips the narrower entity, property, status, category and menu refreshes in that case, since `refreshCache()` covers them, so one navigation sends one round of requests.
- The translations admin drops the same four after its own saves.
- Core's `SchemaClient.applyVersions()` reports the same flag and invalidates every locale-dependent slot (entities, properties, constraint messages, static text, statuses, categories, menu nodes, guided forms) in every identity and locale bucket. UI strings stay the host's concern. The MCP server picks this up through `checkVersions`.
- The stamp function is `SECURITY DEFINER` with a pinned `search_path` and no EXECUTE for API roles; the table has no grants. Statement-level triggers stamp once per statement (`upsert_translations()` loops, so it stamps once per row; clients compare only the last value). Unlike `menu_version`, a statement that changes no row does not stamp: every signed-in user holds DELETE on `public.translations` and RLS filters it to nothing, so an empty statement would let anyone force a refresh in every open browser. The INSERT, UPDATE and DELETE triggers carry a transition table (`changed_rows`) and the function returns early when it is empty; TRUNCATE always stamps (no API role holds it).

### Circular Dependency: `Injector.get()` Pattern

Adding `LocaleService` to `SchemaService` (for locale-aware cache invalidation) created a circular DI chain: `SchemaService` → `LocaleService` → `AuthService` → `SchemaService`. The fix: `LocaleService` uses `inject(Injector)` instead of `inject(AuthService)`, then lazily resolves `AuthService` via `this.injector.get(AuthService)` only inside `setLocale()`. This breaks the cycle because Angular's DI doesn't try to resolve `AuthService` during `LocaleService` construction.

### Deferred to Future Phases

- **Admin page string translation** — Admin pages (Permissions, Entity/Property Management, Status/Category Admin, File Admin, Gallery Admin, Translation Admin) contain many hardcoded English strings in headings, labels, and messages. These should be wrapped with `{{ key | translate }}` and seeded. Lower priority since admin pages are used by technical staff, but important for fully bilingual deployments.
- **Notification template translation** — Templates use Go template syntax with JSONB entity snapshots. The `t()` function can resolve per-locale template text if the Go worker sets `request.header.accept-language` before querying. Entity *data* in notifications (addresses, names) is user-entered content, not translatable. **Prerequisite**: the locale persistence gap (below) must be fixed first so the worker has a reliable locale for each recipient.
- **Locale persistence gap** — `civic_os_users_private.locale` is only written when a user explicitly picks a language in Settings > Language (via `set_user_locale()` RPC). Three sources that *could* write locale currently do not:
  1. **Browser language auto-persist**: `resolveInitialLocale()` detects `navigator.language` and uses it for the Angular signal, but never persists it to the DB. Fix: on first authenticated page load, if `locale IS NULL` in the user's profile, call `set_user_locale()` with the resolved browser locale. One-time backfill per user.
  2. **`refresh_current_user()` login sync**: Syncs `display_name`, `email`, `phone`, and roles from JWT on every login — but ignores Keycloak's `locale` user attribute. Fix: add a `locale` JWT mapper in Keycloak config and read it in `refresh_current_user()`.
  3. **`initFromJwt()` dead code**: `LocaleService.initFromJwt()` was built to read a locale JWT claim and override the Angular signal, but is never called from production code (only mocked in tests). Fix: call it from `AppComponent` or `AuthService` after JWT decode.
  The simplest fix is option 1 (browser auto-persist) — no Keycloak config changes needed. This should be implemented alongside notification template translation so the Go worker always has a locale to query.
- `schema_decisions` translation (developer-facing, not user-facing)
- **Admin language management UI** — Self-service locale add/remove from the `LOCALE_DISPLAY_NAMES` registry. Currently locale config is deploy-time only (`SUPPORTED_LOCALES` env var via Docker).

## Phase 3: Dashboard Translations + Admin Translation UI (v0.62.0)

### Dashboard RPC Translation

Unlike Phase 2 (which modified VIEWs), dashboards are served via RPC functions (`get_dashboards()`, `get_dashboard()`). Phase 3 modifies these function bodies to wrap translatable fields with `metadata.t()`.

**`get_dashboards()`** — Wraps `display_name` and `description` with `metadata.t('dashboard', ...)`. Since `RETURNS TABLE` defines `display_name` as `VARCHAR(100)`, the `t()` result (which returns `TEXT`) is cast back: `metadata.t(...)::VARCHAR(100)`.

**`get_dashboard()`** — Three layers of translation:
1. **Dashboard-level**: `display_name`, `description` wrapped with `metadata.t('dashboard', ...)`
2. **Widget title**: Each widget's `title` wrapped with `metadata.t('dashboard', ...)`
3. **Widget config JSONB**: Delegated to `metadata.translate_widget_config()` helper

### Widget Config JSONB Translation

Widget config is JSONB — not a simple text column. The `metadata.translate_widget_config(widget_type, dashboard_id, widget_id, config)` helper function introspects the widget type to determine which JSON paths contain translatable text:

| Widget Type | Translatable Paths |
|---|---|
| `markdown` | `config.content` |
| `nav_buttons` | `config.header`, `config.description`, `config.buttons[].text` |
| `dashboard_navigation` | `config.backward.text`, `config.forward.text`, `config.chips[].text` |
| `filtered_list` | `config.emptyMessage` (v0.80.2) |
| Other types | No translatable config text |

The function uses `jsonb_set()` to replace specific paths in the JSONB, preserving all other config properties. Short-circuits for English locale (zero overhead).

**Keep `get_translation_defaults()` in step.** The admin page's English defaults, Missing tab and coverage come from `get_translation_defaults()` (and `get_missing_translations()` built on it), which has its own branch per path. A path added here without one translates, but never shows in the admin. `emptyMessage` shipped that way in v0.80.2 and got its branch in v0.81.3 (#96); the branch uses the same `jsonb_typeof(...) = 'string'` guard, so the two functions agree on which values count.

### Dashboard Source Key Conventions

| Source Type | Key Pattern | Example |
|---|---|---|
| `dashboard` | `dashboard.{id}.display_name` | `dashboard.1.display_name` |
| `dashboard` | `dashboard.{id}.description` | `dashboard.1.description` |
| `dashboard` | `dashboard.{id}.widget.{widget_id}.title` | `dashboard.1.widget.3.title` |
| `widget_config` | `dashboard.{id}.widget.{widget_id}.{path}` | `dashboard.1.widget.5.content` |
| `widget_config` | `dashboard.{id}.widget.{widget_id}.buttons.{i}.text` | `dashboard.1.widget.5.buttons.0.text` |

**Design choice**: Keys use numeric IDs (not display names) because dashboard/widget names aren't unique identifiers and may change.

### Admin Translation Management UI

New page at `/admin/translations` for non-developer translators to manage translations without SQL access.

**Architecture**: Follows the admin-categories pattern (signal-based state, `OnPush` change detection, DaisyUI 5 components, lazy-loaded route with `authGuard`).

**Features**:
- **Locale selector**: Dropdown of non-English supported locales
- **Source type filter**: Filter by `ui`, `entity`, `property`, `status`, etc. Some filter entries cover several source types through `SOURCE_TYPE_GROUPS` in `TranslationAdminService`: Dashboard is `dashboard` and `widget_config`, and Configuration (v0.81.1) is `instance_config` and `instance_config_group`. The Translations tab sends `source_type=in.(...)` and the Missing tab filters by the same groups.
- **Search**: Free-text search across source_key and translated_text
- **Translations tab**: Browse existing translations with edit/delete actions
- **Missing tab**: Shows keys that have English text but no translation for the selected locale, with an "Add" button for quick entry
- **Live preview**: After save, `TranslationService.clearCache()` + `SchemaService.refreshCache()` + `SchemaService.invalidateGuidedFormCache()` + `DashboardService.refreshCache()` are called so changes appear immediately without page reload. Other open browsers pick the change up on their next navigation through the `translations` cache version (v0.81.1, see Frontend Cache Invalidation)

**Visibility**: Sidebar link appears only when `isAdmin() && supportedLocales.length > 1` (same condition as the Language tab in Settings).

**Service**: `TranslationAdminService` uses PostgREST REST for CRUD on the `translations` VIEW plus existing RPCs (`get_missing_translations`, `upsert_translations`).

## Phase 4: RTL Layout Support (v0.64.0)

Phase 4 adds right-to-left language support across the entire framework, plus Arabic as the first RTL language with ~279 seeded UI translations.

### RTL Locale Detection

`LocaleService` maintains a `RTL_LOCALES` constant (`Set<string>`) covering Arabic, Hebrew, Persian, Urdu, Pashto, and Dari. The `isRtl` computed signal derives from the active locale. An `effect()` in the constructor sets `document.documentElement.dir` to `'rtl'` or `'ltr'` whenever the locale changes. DaisyUI 5 and Tailwind CSS automatically mirror layout when `dir="rtl"` is present on the root element.

### CSS Logical Property Strategy

All Tailwind utility classes and CSS custom properties use **logical** (start/end) instead of **physical** (left/right) direction keywords. This is a zero-risk change for LTR users — `ms-2` resolves identically to `ml-2` in `dir="ltr"`.

Conversion scope: ~63 physical direction classes across 27 HTML templates, plus 5 component CSS files. See `docs/development/ANGULAR.md` (RTL Support section) for the full mapping table and conventions.

### Component-Level RTL Adaptations

- **Boolean toggle** (`edit-property.component.css`): `[dir="rtl"]` CSS overrides reverse the `translateX` slide animation
- **Gallery lightbox** (`gallery-lightbox.component`): Chevron icons swap via `isRtl()` conditional — `chevron_left`↔`chevron_right` for prev/next
- **FullCalendar** (`time-slot-calendar.component`): `api.setOption('direction', 'rtl')` synced via effect when locale changes

### Arabic Translation Seeds

Migration `v0-64-0-add-arabic-translations.sql` seeds ~279 Arabic UI translations (formal Modern Standard Arabic) covering all keys from `en.translations.ts`. Uses `ON CONFLICT DO NOTHING` for safe re-running.

### Out of Scope

- Admin page icon swaps (pagination chevrons) — cosmetic, admin-only
- Schema Editor (JointJS canvas) — admin-only, canvas-based, not affected by text direction
- `arrow_back`/`arrow_forward` icons in system pages — follow-up item

### Development Environment

The `environment.ts` `supportedLocales` array was expanded to include all locales in `LOCALE_DISPLAY_NAMES` (16 total), so dev environments can test any locale without runtime config overrides.

## Phase Roadmap

| Phase | Version | Scope |
|-------|---------|-------|
| Phase 1 | v0.57.0 | Foundation tables, Angular UI strings (~250 keys), locale service, settings Language tab |
| Phase 2 | v0.58.0 | Metadata translations — wrap 7 VIEWs with `t()`, locale-aware cache invalidation, pothole Spanish seeds |
| Phase 3 | v0.62.0 | Dashboard RPC translations, widget config JSONB translation, admin translation management UI |
| **Phase 4** | v0.64.0 | RTL layout support, CSS logical properties, Arabic UI translations |

## File Reference

| File | Purpose |
|------|---------|
| `postgres/migrations/deploy/v0-57-0-add-i18n.sql` | Phase 1: tables, functions, UI string seeds |
| `postgres/migrations/deploy/v0-58-0-metadata-translations.sql` | Phase 2: VIEW rewrites, metadata seeds |
| `postgres/migrations/deploy/v0-62-0-dashboard-translations.sql` | Phase 3: RPC rewrites, widget config helper, `get_translation_defaults()` RPC, updated `get_missing_translations()` |
| `postgres/migrations/deploy/v0-64-0-add-arabic-translations.sql` | Phase 4: Arabic UI translation seeds (~279 keys) |
| `src/app/i18n/en.translations.ts` | Single source of truth for English strings |
| `src/app/services/locale.service.ts` | Signal-based locale management |
| `src/app/services/translation.service.ts` | Translation lookup + cache |
| `src/app/services/translation-admin.service.ts` | Admin translation CRUD service |
| `src/app/pages/admin-translations/admin-translations.page.ts` | Admin translation management page |
| `src/app/pipes/translate.pipe.ts` | Template translation pipe |
| `src/app/interceptors/locale.interceptor.ts` | Accept-Language header injection |
| `src/app/testing/translation-testing.ts` | Shared test mock utility |

## New Feature i18n Checklist

Every feature that adds user-visible strings must ship with i18n support. This checklist prevents the common failure mode where English works but translations show raw keys or "—" defaults.

### Core vs Instance Translations — Layering Rule

**Core migrations** (`postgres/migrations/`) seed ONLY `source_type = 'ui'` translations (framework strings like "Home", "Search", "Filters"). These are the same for every Civic OS deployment.

**Instance-specific translations** (entity names, property labels, status values) go in `examples/<name>/init-scripts/` or in the instance's own deployment scripts. These vary per deployment and must never pollute core migrations.

### UI Strings (Angular templates)

1. **Add English keys** to `src/app/i18n/en.translations.ts` using dot-notation namespace (e.g., `sidebar.translations`, `form.new_field`)
2. **Use `{{ key | translate }}` pipe** in templates instead of hardcoded English text
3. **Seed all six core locales** (`en`, `es`, `fr`, `de`, `ar`, `ps`) in the **core migration** via `INSERT INTO metadata.translations`. The English row is needed for the `get_translation_defaults()` RPC (admin coverage reports), and the others so the feature translates in every shipped language, LTR and RTL. Each `en` row must match `en.translations.ts`. Generating the TypeScript block and the seed from one key table, as v0.81.3 did for `admin_translations.*`, keeps them equal.
4. **Use `ON CONFLICT DO NOTHING`** on seed INSERTs to make migrations re-runnable

### Instance Metadata (new translatable metadata types)

If the feature adds a new metadata table whose values should be translatable:

1. **Wrap the VIEW/RPC output** with `metadata.t(source_type, key, default_text)` using a consistent key format
2. **Add the source table** to `get_translation_defaults()` RPC (in the UNION chain) so the admin page shows English defaults from the source table, not just from `metadata.translations`. If the new source type should share a filter entry with another, add it to `SOURCE_TYPE_GROUPS`; otherwise add it to the page's `SOURCE_TYPES` and `sourceTypeLabel()`
3. **`get_missing_translations()`** automatically picks up new sources because it delegates to `get_translation_defaults()`
4. **Document the key format** in the table at the top of this file (Phase 2 Key Formats section)

### Verification

1. Switch to Spanish in Settings > Language
2. Verify the new UI strings display in Spanish (not raw keys)
3. Visit `/admin/translations` > Missing tab — new metadata keys should appear if untranslated
4. Visit `/admin/translations` > filter by source type — "English Default" column should show actual text, not "—"
