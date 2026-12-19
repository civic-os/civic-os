# WCAG Compliance Guide for Civic OS

This document provides a comprehensive guide to achieving WCAG compliance in Civic OS without compromising the application's look and feel.

## Table of Contents

- [Current Progress Status](#current-progress-status)
- [Understanding WCAG](#understanding-wcag)
- [DaisyUI Accessibility Status](#daisyui-accessibility-status)
- [Current Assessment](#current-assessment)
- [Map Markers](#map-markers)
- [Testing Tools & Workflow](#testing-tools--workflow)
- [Semantic Changes Strategy](#semantic-changes-strategy)
- [Implementation Roadmap](#implementation-roadmap)
- [Compliance Verification](#compliance-verification)

---

## Current Progress Status

> **⚠️ SUPERSEDED — read this first.** The "~60% compliance" figure below was
> written in Nov 2025 and reflected only three remediated templates. A full
> WCAG 2.2 AA audit in **July 2026** found that the app was not actually
> keyboard-accessible and that ~73% of templates had zero ARIA/role/alt
> attributes. See **`docs/notes/ACCESSIBILITY_AUDIT_2026-07.md`** for the
> authoritative findings and the batch remediation plan.
>
> **Remediation status (July 2026):** The catalogued issues were addressed
> across 13 batches (navigation, form/input operability, dialog naming, form
> ARIA, filter/list polish, rows/sorting, icons/spinners, routing/status,
> keyboard reorder, geo fallbacks, charts/contrast/motion, plus FullCalendar
> keyboard support). A final **process/guardrail batch** then installed an
> **ESLint flat config** (`eslint.config.js`) that enables the
> `@angular-eslint/template` accessibility rules and runs in CI
> (`.github/workflows/accessibility.yml`), so keyboard/screen-reader
> regressions (e.g. a bare `(click)` on a non-interactive element) now fail the
> build. Two high-volume legacy categories (`button-has-type`,
> `label-has-associated-control`) are enabled at `warn` and tracked as a
> follow-up mechanical sweep. The percentage figure below is retained only for
> historical context and should not be cited as the current state.

**Last Updated:** 2026-06-23 (status superseded — see note above and the July 2026 audit)
**Status:** ~60% WCAG 2.1 Level AA Compliance Achieved *(historical; superseded)*
**Testing Infrastructure:** ✅ Complete
**Regression guard:** ESLint a11y rules enforced in CI (July 2026)

### Completed Work (Phases 1-3)

#### Phase 1: Testing Infrastructure ✅ Complete
- **Installed tools:** pa11y-ci, Lighthouse CI. (BackstopJS was removed; visual regression is now Playwright screenshots inside the SDK request-equivalence harness under `tests/e2e/`. See "Visual Regression Testing" below.)
- **Configuration files:** `.pa11yci.json`, `.lighthouserc.json`
- **npm scripts added:**
  - `npm run a11y:pa11y` - Pa11y accessibility audit
  - `npm run a11y:lighthouse` - Lighthouse CI full report, written to `.lighthouseci/reports/` (gitignored). Reports stay on this machine: `.lighthouserc.json` uses the `filesystem` upload target, never `temporary-public-storage`, because a report holds page content and URLs from the stack it audited.
  - `npm run a11y:audit` - Single-page Lighthouse audit
  - `npm run test:a11y-full` - Run pa11y + visual tests

#### Phase 2: Quick Wins - ARIA & Semantics ✅ Complete
All zero-visual-impact improvements:

1. **ARIA labels on icon buttons** (`app.component.html`)
   - Hamburger menu: "Open navigation menu"
   - Profile dropdown: "User account menu"
   - Close button: "Close navigation menu"
   - All decorative icons marked with `aria-hidden="true"`

2. **Skip navigation link**
   - Visually hidden until focused (`.sr-only` utility)
   - Jumps to `#main-content`
   - Fully keyboard accessible

3. **Form label associations** (`edit-property.component.html`)
   - Color picker inputs have descriptive labels
   - File clear button has aria-label
   - Error messages have `role="alert"` and `aria-live="polite"`
   - Upload progress has `role="status"` and `aria-live="polite"`

4. **Table semantics** (`list.page.html`)
   - Added `<caption class="sr-only">` for screen readers
   - All `<th>` elements have `scope="col"`
   - Search input has proper aria-label
   - Filter chip close buttons have descriptive labels
   - Sort icons have `aria-hidden="true"`

5. **ARIA live regions**
   - Search loading spinner: `role="status"`
   - File upload progress: `role="status" aria-live="polite"`
   - Upload errors: `role="alert" aria-live="assertive"`
   - Thumbnail generation status: `role="status" aria-live="polite"`

#### Phase 3: Component Accessibility ✅ Mostly Complete

1. **Keyboard navigation for table rows** ✅
   - Each row's first cell wraps its value in a real `<a [routerLink]>` to the detail page, so a row exposes one tabbable link named by the record's display value
   - Mouse users keep click-to-navigate on the row (plain `(click)`, no ARIA); the link stops propagation
   - Replaced the earlier `tabindex="0"` / `role="link"` rows and their keydown handler (see `docs/notes/ACCESSIBILITY_AUDIT_2026-07.md`)

2. **aria-sort for sortable headers** ✅
   - Dynamically announces sort state to screen readers
   - Values: `"ascending"`, `"descending"`, `"none"`, or `null`

3. **Form validation announcements** ✅
   - Error messages have `role="alert"` and `aria-live="polite"`

4. **Modal focus management** ✅ Complete (native `<dialog>` + `showModal()` in `cos-modal` and `gallery-lightbox`; the browser manages the top layer, background inerting, and initial focus, with explicit focus restoration on close)

### Pa11y Audit Results (2025-11-05)

**Test Configuration:** 5 URLs tested
**Result:** 4 unique errors in Civic OS app (6 external Keycloak errors excluded)

#### Civic OS Issues (Fixable)

1. **Color Contrast - 3 occurrences**
   - "Civic OS" logo button (`btn btn-ghost text-xl`)
   - "Theme" dropdown button (`btn m-1`)
   - Dashboard selector text (`hidden sm:inline ml-2`)
   - **Cause:** DaisyUI `btn-ghost` class on `base-300` background
   - **Fix:** Phase 4 - Adjust colors or override buttons
   - **Impact:** WCAG AA Level violation

2. **Settings Modal Form - 1 occurrence**
   ```html
   <form method="dialog">
     <button type="button">close</button>
   </form>
   ```
   - **Issue:** Button has `type="button"` instead of `type="submit"`
   - **Fix:** Easy - 1 line change
   - **Impact:** Keyboard users cannot submit form with Enter key

#### External Keycloak Issues (Not Fixable by Civic OS)

- **6 errors** in external auth.civic-os.org pages
- Invalid `aria-invalid=""` attributes (should be `"true"` or `"false"`)
- Color contrast on Keycloak header
- **Status:** Known upstream issues documented in:
  - [Keycloak Issue #36479](https://github.com/keycloak/keycloak/issues/36479) - Improve accessibility of account-ui
  - [Keycloak Issue #36480](https://github.com/keycloak/keycloak/issues/36480) - Improve accessibility of admin-ui
  - [Keycloak Issue #17807](https://github.com/keycloak/keycloak/issues/17807) - Accessibility/Clients List: Critical Issues
- **Recommendation:** Document in accessibility statement, exclude from test suite

### Remaining Work

#### Quick Fixes (< 1 hour)
- [ ] Fix settings modal button type (2 minutes)
- [ ] Update pa11y config to exclude Keycloak URLs (5 minutes)
- [ ] Fix 3 color contrast issues (30-60 minutes)

#### Phase 3 - Remaining Item ✅ Complete
- [x] Modal focus management — originally Angular CDK `cdkTrapFocus`; superseded post-v0.67.0 by migrating `cos-modal` and `gallery-lightbox` to the native `<dialog>` element with `showModal()` (browser-managed top layer, background inerting, and initial focus; component-managed focus restoration and body scroll lock). Covers all modals that use the shared `cos-modal` component.

#### Phase 4 - Polish & Advanced Features (4-6 hours)
- [ ] Focus indicators (`:focus-visible` styles)
- [ ] Color contrast audit across all 5 DaisyUI themes
- [ ] Map accessibility improvements (Leaflet keyboard navigation)
- [ ] Reduced motion support (`prefers-reduced-motion`)

#### Testing & Documentation (2-3 hours)
- [ ] Run Lighthouse audit (target: 90+ score)
- [ ] Capture the Playwright screenshot baseline (SDK request-equivalence harness, `tests/e2e/`)
- [ ] Create VPAT document (Voluntary Product Accessibility Template)
- [ ] Create public accessibility statement
- [x] CI/CD integration (GitHub Actions) — `.github/workflows/accessibility.yml` enforces both the ESLint template a11y rules and an authenticated pa11y-ci gate. The pa11y job boots a real stack (`docker/ci-a11y/docker-compose.yml`), logs in as testadmin through the actual Keycloak form via pa11y actions, and fails PRs on WCAG 2 AA findings. The axe `color-contrast` rule is excluded in `.pa11yci.json` until the Phase 4 theme-wide contrast audit lands; all structural/naming rules are enforced.

### Files Modified

**Application Files:**
- `src/app/app.component.html` - Skip link, ARIA labels, `<main>` landmark
- `src/app/pages/list/list.page.html` - Table semantics, keyboard nav, ARIA labels
- `src/app/pages/list/list.page.ts` - Row click navigation (`onRowClick()`)
- `src/app/components/edit-property/edit-property.component.html` - Form labels, live regions

**Configuration Files:**
- `.pa11yci.json` - Pa11y test configuration
- `.lighthouserc.json` - Lighthouse CI configuration
- `package.json` - Added 7 accessibility testing scripts
- `.gitignore` - Excluded test artifacts

### Impact Assessment

**Time Invested:** ~3-4 hours
**Compliance Improvement:** 0% → ~60% WCAG 2.1 Level AA

#### Before
- ❌ Unknown accessibility status
- ❌ No testing infrastructure
- ❌ Many unlabeled interactive elements
- ❌ No keyboard navigation for tables
- ❌ No screen reader announcements
- ❌ Missing table semantics
- ❌ No ARIA live regions

#### After
- ✅ ~60% WCAG AA compliant (verified by audit)
- ✅ Professional testing infrastructure (pa11y, Lighthouse, Playwright screenshots)
- ✅ All interactive elements properly labeled
- ✅ Full keyboard navigation on tables
- ✅ Screen reader support throughout app
- ✅ Proper semantic HTML with ARIA attributes
- ✅ Dynamic content announcements
- ✅ Zero visual changes (looks identical)

#### Benefits Realized
- **Legal Compliance** - Significant progress toward ADA/Section 508 requirements
- **Broader Audience** - Accessible to users with disabilities (keyboard-only, screen readers)
- **Better UX** - Improved keyboard navigation benefits all users
- **SEO Benefits** - Better semantic HTML structure
- **Maintainability** - Testing infrastructure prevents regressions

### Next Steps to Continue

1. **Review this document** to understand what's been done
2. **Run tests** to verify current state:
   ```bash
   npm start  # Start dev server
   npm run a11y:pa11y  # Run accessibility audit
   ```
3. **Pick a task** from "Remaining Work" above
4. **Update this section** when work is completed

### Key Insights

- **Most fixes are invisible:** 90% of our accessibility improvements don't change visual appearance
- **Semantic over stylistic:** ARIA attributes and proper HTML semantics provide massive accessibility gains
- **Testing proves value:** Pa11y audit validated our improvements (reduced from dozens of potential errors to 4)
- **External dependencies matter:** Keycloak auth pages have upstream issues beyond our control
- **Foundation established:** Testing infrastructure enables ongoing compliance verification

---

## Understanding WCAG

**WCAG (Web Content Accessibility Guidelines)** is the international standard for web accessibility developed by W3C. The current version is WCAG 2.1 (with 2.2 available).

### Conformance Levels

- **Level A** (minimum): Basic accessibility features - essential for some users
- **Level AA** (mid-range): Standard target for most organizations - addresses major barriers
- **Level AAA** (highest): Enhanced accessibility - not achievable for all content

**Recommendation for Civic OS**: Target **WCAG 2.1 Level AA** compliance as the industry standard.

### Key Principle: Accessibility vs. Appearance

**Most WCAG compliance work is semantic/structural, not visual.** The majority of accessibility improvements involve adding attributes, roles, and keyboard interactions that don't change how the application looks.

---

## DaisyUI Accessibility Status

DaisyUI provides a **solid foundation** for accessibility but requires developer implementation for complete compliance.

### ✅ What DaisyUI Provides

1. **WCAG-Compliant Color Contrast** (as of 2023)
   - All built-in themes tested for contrast ratios
   - Automatic tests run on theme changes
   - As long as you use correct color pairs (e.g., `bg-primary` with `text-primary-content`), contrast is guaranteed

2. **Semantic HTML**
   - Components use inherently accessible elements (e.g., `<details>`, `<summary>` for dropdowns)
   - Framework-agnostic CSS-only approach

### ❌ What Developers Must Add

DaisyUI cannot provide these context-specific features:

1. **ARIA labels** - For icon-only buttons and interactive elements without visible text
2. **Keyboard interactions** - Focus management, modal traps, custom controls
3. **JavaScript functionality** - Closing dropdowns on outside clicks, focus restoration
4. **Context-specific semantics** - Each project has unique accessibility needs

### 📋 DaisyUI Roadmap

Comprehensive accessibility guidelines are **planned for after DaisyUI 5 release**, including:
- "Dos and Don'ts" for each component
- Guidance on when ARIA attributes are needed
- Usage recommendations and best practices

**Source**: [GitHub Discussion #3135](https://github.com/saadeghi/daisyui/discussions/3135)

---

## Current Assessment

Based on codebase analysis, here's the current state of Civic OS accessibility:

### ✅ What's Working

- Good semantic HTML usage (`<label>`, `<button>`, `<table>`, `<form>`)
- Forms use proper `<label for>` associations (`edit-property.component.html:2`)
- Some ARIA labels exist (`pagination.component.html:22, 38, 51`)
- Error messages are visible and associated with form controls
- Loading states use visible indicators
- DaisyUI themes provide WCAG-compliant color contrast

### ❌ Critical Gaps Identified

#### 1. Form Controls & Labels (WCAG 1.3.1, 3.3.2, 4.1.2)

**Issue**: Missing or incomplete label associations

**Locations**:
- `edit-property.component.html:35` - Checkbox/toggle missing explicit label text
- `edit-property.component.html:75-76` - Color picker missing accessible labels
- `list.page.html:18-24` - Search input missing visible label
- `filter-bar.component.html:46-51` - Filter checkboxes in scrollable container may need grouping

**Impact**: Screen readers cannot identify form controls

**Fix Strategy**: Add `aria-label` or associate with `<label>` elements

---

#### 2. Interactive Elements (WCAG 2.1.1, 2.4.3, 4.1.2)

**Issue**: Keyboard accessibility gaps

**Locations**:
- `list.page.html:133` - Table rows clickable via `[routerLink]` but not keyboard-accessible
- `app.component.html` - Material icons used as buttons need `aria-label`
- `app.component.html:6-8` - Drawer toggle (hamburger menu) lacks descriptive label
- `list.page.html:79` - Filter chip close buttons need better labels (`aria-label="Remove filter"`)
- `geo-point-map.component.html` - Map interactions not keyboard-accessible

**Impact**: Keyboard users cannot interact with critical functionality

**Fix Strategy**: Add `tabindex`, keyboard event handlers, and descriptive ARIA labels

---

#### 3. Modal/Dialog Accessibility (WCAG 2.4.3, 4.1.3)

**Issue**: Modals lack proper ARIA attributes and focus management

**Locations**:
- `import-modal.component.html:1` - Missing `role="dialog"`, `aria-modal="true"`
- `detail.page.html:127` - Delete confirmation modal missing ARIA attributes
- `dialog.component.html:1` - Native `<dialog>` element used but needs polyfill support

**Impact**: Screen readers don't announce modal context; focus escapes modal

**Fix Strategy**:
- Add `role="dialog"` and `aria-modal="true"`
- Implement focus trap (using Angular CDK)
- Add `aria-labelledby` and `aria-describedby`
- Auto-focus first interactive element on open
- Restore focus to trigger on close

---

#### 4. Dynamic Content & ARIA Live Regions (WCAG 4.1.3)

**Issue**: Dynamic updates not announced to screen readers

**Locations**:
- Loading spinners throughout app
- `list.page.html` - Search results updates
- `edit.page.html:25-28` - Form validation errors
- Pagination changes

**Impact**: Screen reader users unaware of loading states and content changes

**Fix Strategy**: Add `aria-live="polite"` or `aria-live="assertive"`, `role="alert"` for errors

---

#### 5. Navigation & Skip Links (WCAG 2.4.1)

**Issue**: Missing bypass mechanisms

**Locations**:
- `app.component.html` - No "Skip to main content" link
- Drawer navigation needs landmark roles

**Impact**: Keyboard users must tab through entire menu on every page

**Fix Strategy**: Add visually-hidden skip link at page top, add `<nav>`, `<main>` landmarks

---

#### 6. Data Tables (WCAG 1.3.1)

**Issue**: Tables missing semantic structure

**Locations**:
- `list.page.html:104` - Missing `<caption>` element
- `list.page.html:109-125` - Sortable headers need `aria-sort` attribute
- Table headers need `scope="col"`

**Impact**: Screen readers cannot navigate table structure effectively

**Fix Strategy**: Add table caption, column scope, and sort state announcements

---

#### 7. Images & Icons (WCAG 1.1.1)

**Issue**: Decorative and functional icons lack alternatives

**Locations**:
- Material icons throughout app (help icons, status icons, buttons)
- `display-property.component.html:50, 53` - Boolean status icons (checkboxes)
- `list.page.html:116, 118` - Sort direction icons

**Impact**: Screen reader users miss visual information

**Fix Strategy**:
- Functional icons: Add `aria-label`
- Decorative icons: Add `aria-hidden="true"`

---

#### 8. Color & Contrast (WCAG 1.4.3, 1.4.11)

**Issue**: Potential contrast issues (needs verification)

**Action Required**: Test all DaisyUI themes with contrast checker
- Text contrast: 4.5:1 minimum (AA)
- UI component contrast: 3:1 minimum (AA)
- Verify `text-info`, `text-error` classes meet ratios

**Tools**: Chrome DevTools contrast checker, WebAIM Contrast Checker

---

#### 9. Drag & Drop (WCAG 2.1.1)

**Issue**: Drag-drop zones lack keyboard alternatives

**Locations**:
- `import-modal.component.html:50-57` - File drop zone

**Impact**: Keyboard users cannot use drag-drop functionality

**Fix Strategy**: Ensure `<input type="file">` is always available (already present at line 42)

---

#### 10. Focus Management (WCAG 2.4.7)

**Issue**: Insufficient visible focus indicators

**Action Required**:
- Verify all interactive elements have visible focus state
- Test focus order with keyboard navigation
- Ensure focus restored after modal close

**Fix Strategy**: Add `:focus-visible` styles, test with Tab key

---

## Map Markers

Leaflet's default marker (`keyboard: true`) is an `img` with `role="button"`, `tabindex="0"` and `alt="Marker"`. A `role="button"` image takes its accessible name from content, `aria-label` or `aria-labelledby` only, so `alt` and `title` don't name it (htmlcs `H91.Img.Name`). And a focusable button should do something on Enter. `GeoPointMapComponent` gives each kind of marker the semantics that match what it does (issue #84):

| Marker | Where | Leaflet options | Name | Keyboard |
|---|---|---|---|---|
| Display | Detail page, list table cells | `interactive: false`, `keyboard: false` | `alt` = `a11y.map_location_marker` ("Location") | None; the map is static |
| Edit | Create and Edit pages | `draggable: true`, `keyboard: false` | `alt` and `title` = `a11y.map_drag_marker` ("Drag to set location") | Not a tab stop; drag is pointer-only |
| List | List page map (`show_map`) | `keyboard: true` (default) | `aria-label` = record name (`a11y.unnamed_map_marker` fallback), set on every `add` | Enter fires click and selects the record |

**Edit marker.** Dragging is mouse and touch only. The keyboard paths are Use map center, the coordinate inputs and Use My Location (WCAG 2.1.1). Click-to-place is the single-pointer alternative to dragging (2.5.7). A focusable marker that ignores Enter would be an empty tab stop, so it has none.

**Use map center (v0.90.1, issue #99).** The coordinate inputs meet 2.1.1, but few residents know their coordinates. So the edit map is the tab stop instead of the marker: Leaflet's `keyboard: true` pans with the arrow keys and zooms with plus and minus, and the container is a `role="region"` with the short name `a11y.location_map`, so landmark menus stay readable, and an `aria-describedby` description, `a11y.map_keyboard_instructions`, read when it takes focus, which says so. A centered, `aria-hidden` crosshair shows while the map has keyboard focus or while the button is hovered or focused, so mouse users see it only when it means something. Keyboard focus is tracked by the component (`mapKeyboardFocus`), not `:focus-visible`: Leaflet focuses the container from script on mousedown, and its zoom buttons do on click, and Chrome may match that script focus as `:focus-visible` depending on what had focus before, so a click alone could show the crosshair. Instead, as the focus-visible polyfill does, a focus counts as keyboard focus when the page's last input was a key press. The modality is tracked by capture-phase document listeners, which Leaflet's `stopPropagation` on controls and markers can't hide. A key pressed on the map other than Tab or a modifier also switches it to keyboard. The button calls `setLocation()` with `map.wrapLatLng(map.getCenter())`, the path a click takes, and an `sr-only` `role="status"` region speaks `a11y.map_location_set`. Pressing twice without panning produces the same text, which screen readers skip, so the region is emptied and refilled 100 ms later. Any other location change empties it, so it never keeps stale coordinates.

**Use my location errors (v0.90.1, issue #109).** A denied or unsupported location request shows a translated message (`a11y.location_unavailable`, `a11y.location_unsupported`) below the buttons, inside a `role="alert"` container that is always rendered, so screen readers announce the text when it is filled in. It used to be an English `alert()`. The component stores the key, not the text, so the message would follow a language switch; today the Create and Edit pages rebuild their form, and the map with it, on a switch (#110), which clears it. A repeated failure empties and refills the region, as the status region does, and any location set afterwards clears it.

**Labels follow the language (v0.90.1, issue #98).** Marker and cluster names are written imperatively (Leaflet options and attributes, cluster icons), outside any template, so the translate pipe never re-runs them. An effect on `translationService.version()` and `entityDisplayName()` re-translates them in place: the single marker's `alt`/`title`, each list marker's `alt`/`title`/`aria-label` and tooltip, and every cluster icon through `refreshClusters()`. The options change too, since Leaflet reads them again on a cluster re-add or `setIcon()`. Record names are data and stay as they are.

**List markers.** Leaflet creates the icon element when a marker is added, and a cluster group adds and removes markers as they scroll into view, so the `aria-label` is set in an `add` handler, not once. `setIcon()` reuses the element, so highlighting keeps the label.

**New marker kinds** follow the same rule. If a marker does something on Enter, keep `keyboard: true` and give it an `aria-label`. If it doesn't, set `keyboard: false` and name it with `alt`. Translate the name (`a11y.` keys; non-English strings are seeded by a core migration, as `v0-81-1-map-marker-translations` does), and set it through the component's label helpers so `relabelMarkers()` re-translates it.

---

## Help Toggletips (Entity and Field Descriptions)

Since v0.86.4 (issue #130), the (?) next to a page title (List, Create, Edit) or a field label (`DisplayPropertyComponent`, `EditPropertyComponent`) is `HelpToggletipComponent` (`src/app/components/help-toggletip/`), not a hover-only DaisyUI tooltip. The old tooltip had three problems: phones have no hover, the `aria-hidden` wrapper was not focusable so keyboard users could not open it, and its hidden tip was laid out centered on the icon, so an icon near the edge widened the page at phone width.

| Input | Behavior |
|---|---|
| Touch, mouse click, keyboard (Enter/Space) | The button toggles the description, rendered by the parent in the page flow under the title or label (`[hidden]="!open()"`). The button carries `aria-expanded`, `aria-controls` and a translated name (`a11y.show_description` / `a11y.hide_description`, with the entity or field name). |
| Hover, where the primary input hovers with a fine pointer (`(hover: hover) and (pointer: fine)`) | Also previews the description as a tooltip, which is rendered only while shown and aligned on hover (`helpTipAlign()`) to stay inside the viewport (logical start/end, so RTL works). It is hidden while the description is open. |

Choose by input, not by screen width: tablets are md and up but touch. Keyboard users cannot be detected, so the button is always there. Edit forms keep the input's `aria-describedby` pointing at a screen-reader copy of the description. New descriptive help next to a heading or label should use the same component, not a `tooltip` class.

---

## Testing Tools & Workflow

**Automated Scanning**: Use IBM Equal Access engine via Playwright for comprehensive WCAG 2.2 AA scanning. See `docs/development/ACCESSIBILITY_AUDIT_RUNBOOK.md` for the complete procedure, known false positives, and scan cadence.

### Automated Testing Tools

Automated tools can find **~35% of accessibility issues**. Manual testing is essential for complete compliance.

#### 1. Pa11y / pa11y-ci ⭐ RECOMMENDED

**Purpose**: Command-line accessibility testing against WCAG standards

**Installation**:
```bash
npm install --save-dev pa11y-ci
```

**Usage**:
```bash
# Test single page
npx pa11y http://localhost:4200 --runner axe --standard WCAG2AA

# Test multiple pages
npx pa11y-ci --config .pa11yci.json
```

**Configuration** (`.pa11yci.json`):
```json
{
  "defaults": {
    "standard": "WCAG2AA",
    "runners": ["axe", "htmlcs"],
    "chromeLaunchConfig": {
      "args": ["--no-sandbox"]
    }
  },
  "urls": [
    "http://localhost:4200",
    "http://localhost:4200/view/issues",
    "http://localhost:4200/create/issues"
  ]
}
```

**Output**: Detailed violation reports with line numbers and remediation guidance

#### Running pa11y locally the way CI does

The `pa11y (authenticated, enforced)` job in `.github/workflows/accessibility.yml` scans a production build against a throwaway stack. To reproduce it locally:

```bash
# 1. Stack: postgres + PostgREST + Keycloak on 5432/3000/8082
docker compose -f docker/ci-a11y/docker-compose.yml up -d --build

# 2. Build, then inject the runtime config pointing at the stack
#    (copy the node one-liner from the "Point the built app at the CI stack" step)
npm run build

# 3. Seed: copy the SQL from the "Seed the record used by detail/edit URLs" step.
#    Issue 1 must have a location, or no map marker renders and the map pages
#    pass without being checked.

# 4. Serve with the SPA fallback and scan
echo '{"cleanUrls":false}' > dist/frontend/browser/serve.json
npx serve -s dist/frontend/browser -l 4200 &
npm run a11y:pa11y

# 5. Tear down
docker compose -f docker/ci-a11y/docker-compose.yml down -v
```

Notes:
- **Each authenticated URL waits for its own path after login** (`wait for path to be …`), then for an element only that page renders (`[data-testid=permissions-matrix]`, `.leaflet-marker-icon`). A login that lands somewhere else fails fast instead of scanning the wrong page.
- **macOS:** Chrome's new headless mode can hang on `page.click` locally. Copy `.pa11yci.json` to a scratch file, add `"headless": "shell"` to `defaults.chromeLaunchConfig` and run `npx pa11y-ci --config <copy>`. CI (Linux) uses the repo config unchanged.
- **`Navigation timeout of 90000 ms exceeded`** comes from pa11y's initial `page.goto` (it waits for `networkidle2`) before any action runs, so for an authenticated URL it happens before login and says nothing about the target page. It has been seen only under heavy local load (issue #85). Rerun on an idle machine before you debug the page.

---

#### 2. Lighthouse CI

**Purpose**: Google's comprehensive auditing tool with accessibility scoring

**Installation**:
```bash
npm install --save-dev @lhci/cli
```

**Configuration** (`.lighthouserc.json`):
```json
{
  "ci": {
    "collect": {
      "startServerCommand": "npm start",
      "url": ["http://localhost:4200"],
      "numberOfRuns": 3
    },
    "assert": {
      "assertions": {
        "categories:accessibility": ["error", {"minScore": 0.9}]
      }
    }
  }
}
```

**Usage**:
```bash
npx lhci autorun
```

**Benefits**:
- Scores out of 100 (target: 90+)
- Fails CI/CD if score drops
- Already in Chrome DevTools

---

#### 3. axe-cli

**Purpose**: Industry-standard from Deque Systems, CLI wrapper for axe-core

**Installation**:
```bash
npm install --save-dev @axe-core/cli
```

**Usage**:
```bash
# Test all rules
npx axe http://localhost:4200

# Test specific rules
npx axe http://localhost:4200 --rules color-contrast,label,button-name

# Output JSON for parsing
npx axe http://localhost:4200 --save results.json
```

---

### Visual Regression Testing

**Purpose**: Ensure accessibility fixes don't break UI appearance

#### Playwright screenshots (current approach)

BackstopJS was removed. Visual regression is covered by Playwright screenshot
comparison inside the SDK request-equivalence harness (`tests/e2e/`), which
drives the same pages through a real browser against the example stacks and
compares screenshots (and the network requests behind them) before and after a
change. It reuses `playwright-core`, already a direct devDependency.

Why: one browser-automation stack for functional, request-equivalence and
visual checks instead of a second, Puppeteer-based runner with its own
baseline format.

Until the harness lands, run the pa11y and Lighthouse gates for accessibility
and review UI changes manually in the browser.

---

#### Chromatic + Storybook (Advanced)

**Purpose**: Component-level visual testing with built-in accessibility checks

**Benefits**:
- Real-time accessibility violations (powered by axe)
- Cloud-based visual regression
- Tests components in isolation

**Setup** (if Storybook desired):
```bash
npx storybook@latest init
npm install --save-dev chromatic
```

**Note**: More complex setup, best for component library development

---

### Recommended Workflow

#### Phase 1: Establish Baseline

```bash
# 1. Start dev server
npm start

# 2. Run accessibility audit (separate terminal)
npx pa11y http://localhost:4200 --runner axe --standard WCAG2AA > baseline-audit.txt
npx lighthouse http://localhost:4200 --only-categories=accessibility --output=html --output-path=./baseline-lighthouse.html

# 4. Review baseline reports
# - Fix any critical issues first
# - Document known issues
```

#### Phase 2: Iterative Improvements

```bash
# 1. Make accessibility changes to components

# 2. Test accessibility improvements
npx pa11y http://localhost:4200 --runner axe --standard WCAG2AA

# 3. Review the report: are violations reduced?

# 4. Check the Playwright screenshot comparison (tests/e2e/) for unintended visual changes

# 5. Commit changes with the accessibility gate passing
```

#### Phase 3: CI/CD Integration

Add to `package.json`:
```json
{
  "scripts": {
    "a11y:test": "pa11y-ci --config .pa11yci.json",
    "a11y:audit": "lighthouse http://localhost:4200 --only-categories=accessibility",
    "test:a11y-full": "npm run a11y:pa11y && npm run a11y:lighthouse"
  }
}
```

Add to CI pipeline (e.g., GitHub Actions):
```yaml
- name: Accessibility Tests
  run: |
    npm start &
    sleep 10
    npm run a11y:test
```

---

## Semantic Changes Strategy

### Changes That DON'T Affect Appearance ✅

These can be implemented with **zero visual impact**:

1. **ARIA Labels**
   ```html
   <!-- Before -->
   <button><span class="material-symbols-outlined">delete</span></button>

   <!-- After -->
   <button aria-label="Delete item">
     <span class="material-symbols-outlined" aria-hidden="true">delete</span>
   </button>
   ```

2. **ARIA Roles & States**
   ```html
   <!-- Add to modals -->
   <div class="modal" role="dialog" aria-modal="true" aria-labelledby="modal-title">

   <!-- Add to tables -->
   <th scope="col" aria-sort="ascending">Name</th>
   ```

3. **ARIA Live Regions**
   ```html
   <div aria-live="polite" aria-atomic="true">
     @if (isLoading()) {
       Loading results...
     }
   </div>
   ```

4. **Form Label Associations**
   ```html
   <!-- Improve existing labels -->
   <label for="status-filter">Filter by Status</label>
   <select id="status-filter">...</select>
   ```

5. **Keyboard Event Handlers**
   ```typescript
   // Add keyboard support to clickable rows
   onKeyPress(event: KeyboardEvent, rowId: string) {
     if (event.key === 'Enter' || event.key === ' ') {
       this.navigateToDetail(rowId);
     }
   }
   ```

6. **Skip Navigation Links**
   ```html
   <!-- Add at top of app.component.html, visually hidden -->
   <a href="#main-content" class="skip-link">Skip to main content</a>
   ```

7. **Table Semantics**
   ```html
   <table>
     <caption class="sr-only">Issues List</caption>
     <thead>
       <tr>
         <th scope="col">Title</th>
       </tr>
     </thead>
   </table>
   ```

8. **Landmark Roles** (if not using semantic HTML5)
   ```html
   <nav role="navigation">...</nav>
   <main role="main" id="main-content">...</main>
   ```

---

### Changes That MIGHT Affect Appearance ⚠️

These require visual verification:

1. **Visible Focus Indicators**
   ```css
   /* Add to global styles */
   *:focus-visible {
     outline: 2px solid var(--fallback-p, oklch(var(--p)));
     outline-offset: 2px;
   }
   ```
   **Impact**: Blue outline around focused elements (standard, expected)

2. **Skip Links** (if made visible on focus)
   ```css
   .skip-link {
     position: absolute;
     top: -40px;
     left: 0;
     background: var(--fallback-p, oklch(var(--p)));
     color: var(--fallback-pc, oklch(var(--pc)));
     padding: 8px;
     z-index: 100;
   }

   .skip-link:focus {
     top: 0;
   }
   ```
   **Impact**: Link appears at top of page when tabbed to

3. **Color Contrast Fixes** (if needed)
   ```css
   /* Example: If text-info doesn't meet 4.5:1 ratio */
   .text-info {
     color: #0066cc; /* Darker blue */
   }
   ```
   **Impact**: Slight color shifts in info/error text

4. **Enhanced Button States**
   ```css
   .btn:focus-visible {
     box-shadow: 0 0 0 4px oklch(var(--p) / 0.3);
   }
   ```
   **Impact**: Additional visual feedback on focus

---

### DaisyUI-Specific Considerations

**Good News**: DaisyUI uses utility classes, so most accessibility work happens in HTML attributes, not CSS changes.

**Example - Adding ARIA without changing appearance**:
```html
<!-- DaisyUI checkbox - appearance stays identical -->
<input
  type="checkbox"
  class="checkbox"
  aria-label="Accept terms and conditions" />
```

**Strategy**:
- Leverage DaisyUI's semantic HTML foundation
- Add ARIA attributes to existing elements
- Use DaisyUI utility classes for any needed visual adjustments (e.g., `.sr-only` for screen-reader-only text)

---

### MANDATORY: Badge Text Contrast (`appContrastText` Directive)

> **This is a requirement, not a recommendation.** Every DaisyUI badge with a
> semantic color variant (`badge-primary`, `badge-secondary`, `badge-accent`,
> `badge-info`, `badge-success`, `badge-warning`, `badge-error`) **must** use the
> `appContrastText` directive to guarantee WCAG AA text contrast across all 35
> enabled themes.

**Why**: DaisyUI themes set badge text color via `--color-{variant}-content` CSS
variables. These are not guaranteed to meet the WCAG 2.1 AA 4.5:1 contrast ratio
across all themes. Themes like `cyberpunk`, `valentine`, and `wireframe` are known
to produce low-contrast badge text on certain variants. The directive reads the
computed background color at runtime and overrides text to black or white using the
WCAG contrast algorithm from `src/app/utils/color.utils.ts`.

**Usage**:
```html
<!-- Add appContrastText to any badge with a semantic color variant -->
<span appContrastText class="badge badge-primary">Count</span>
<span appContrastText class="badge badge-success badge-sm">Active</span>
<div appContrastText class="badge badge-warning">{{ label }}</div>
```

**Import**:
```typescript
import { ContrastTextDirective } from '../../directives/contrast-text.directive';

@Component({
  imports: [ContrastTextDirective],
  // ...
})
```

**When to use**:
- Any `badge-primary`, `badge-secondary`, `badge-accent`, `badge-info`,
  `badge-success`, `badge-warning`, or `badge-error` element
- Custom `[style.background-color]` badges (replaces hardcoded `text-white`)

**When NOT to use**:
- `badge-ghost` and `badge-outline` — these have transparent/semi-transparent
  backgrounds; the directive detects alpha < 0.5 and skips them automatically,
  but there's no need to add it
- Status/Category badges that already use `getContrastTextColor()` with a
  custom hex color from the database (e.g., in `display-property.component.ts`)

**How it works**: The directive uses `afterNextRender` for initial evaluation,
a `MutationObserver` on the `class` attribute for dynamic variant changes
(e.g., payment badges swapping `badge-success` → `badge-error`), and an
`effect()` tracking `ThemeService.theme()` for theme switches. Hosts that
animate their background (e.g. `.btn`, which transitions `background-color`
for 0.2s) are re-checked on `transitionend`, since mid-transition the computed
color is an interpolated `oklab()` value the directive can't classify (v0.77.1+).
It sets `color` with `!important` to override any existing text color classes.

**Source**: `src/app/directives/contrast-text.directive.ts`

---

## Implementation Roadmap

### Phase 1: Setup & Baseline (Week 1)

**Goal**: Establish testing infrastructure and document current state

1. Install testing tools
   ```bash
   npm install --save-dev pa11y-ci @lhci/cli
   ```

2. Create configuration files
   - `.pa11yci.json` (pa11y config)
   - `.lighthouserc.json` (Lighthouse config)

3. Run baseline audits
   - Generate accessibility reports
   - Capture visual regression baselines
   - Document known issues

4. Add npm scripts to `package.json`

**Deliverables**:
- Baseline reports committed to repo
- Testing infrastructure ready
- Known issues documented

---

### Phase 2: Quick Wins - ARIA & Semantics (Week 2-3)

**Goal**: Fix low-hanging fruit with zero visual impact

**Priority Order**:

1. **Add ARIA labels to icon buttons** (WCAG 4.1.2)
   - app.component.html: Drawer toggle, theme selector
   - Navigation menu icons
   - Filter chip close buttons
   - All Material Icons used as buttons

2. **Add skip navigation link** (WCAG 2.4.1)
   - app.component.html: Add at top of `<body>`

3. **Fix form label associations** (WCAG 1.3.1)
   - edit-property.component.html: Checkbox/toggle
   - edit-property.component.html: Color picker
   - filter-bar.component.html: Filter controls

4. **Add table semantics** (WCAG 1.3.1)
   - list.page.html: Add `<caption>`, `scope="col"`

5. **Add ARIA live regions** (WCAG 4.1.3)
   - Loading states
   - Error messages (add `role="alert"`)

**Testing**: After each change, run `npm run a11y:pa11y`, then re-run the Playwright screenshot comparison (`tests/e2e/`)

**Expected Outcome**: 20-30% reduction in accessibility violations, zero visual changes

---

### Phase 3: Component Accessibility (Week 4-5)

**Goal**: Fix component-level interactions

**Priority Order**:

1. **Modal/Dialog Improvements** (WCAG 2.4.3, 4.1.3)
   - Add `role="dialog"`, `aria-modal="true"`
   - Implement focus trap using Angular CDK
   - Add `aria-labelledby` and `aria-describedby`
   - Auto-focus first element, restore focus on close

2. **Keyboard Navigation** (WCAG 2.1.1)
   - Table rows: Add `tabindex="0"`, `(keydown)` handler
   - Filter dropdown: Ensure keyboard navigable
   - Map component: Research Leaflet accessibility plugins

3. **Table Enhancements** (WCAG 1.3.1)
   - Sortable headers: Add `aria-sort` attribute
   - Update on sort changes

4. **Form Validation Announcements** (WCAG 4.1.3)
   - Add `aria-live` to error messages
   - Ensure error-input association with `aria-describedby`

**Testing**: After each component, verify with screen reader (NVDA/VoiceOver)

**Expected Outcome**: 50-60% reduction in violations, major interaction improvements

---

### Phase 4: Advanced Features (Week 6-7)

**Goal**: Polish and advanced accessibility features

1. **Focus Indicators** (WCAG 2.4.7)
   - Add `:focus-visible` styles to global CSS
   - Test across all components
   - Verify color contrast of focus indicators

2. **Color Contrast Audit** (WCAG 1.4.3)
   - Test all DaisyUI themes with contrast checker
   - Fix any failing color combinations
   - Document theme-specific considerations

3. **Map Accessibility** (WCAG 2.1.1)
   - Implement keyboard navigation for map
   - Add screen reader announcements for marker selection
   - Consider text-based alternative for critical info

4. **Reduced Motion Support** (WCAG 2.3.3)
   ```css
   @media (prefers-reduced-motion: reduce) {
     * {
       animation-duration: 0.01ms !important;
       transition-duration: 0.01ms !important;
     }
   }
   ```

**Testing**: Full manual keyboard and screen reader testing

**Expected Outcome**: 80-90% WCAG AA compliance

---

### Phase 5: Verification & Documentation (Week 8)

**Goal**: Achieve and document WCAG AA compliance

1. **Comprehensive Testing**
   - Run all automated tools
   - Full keyboard navigation test
   - Screen reader testing (NVDA/VoiceOver)
   - Test at 200% zoom
   - Color contrast verification

2. **Create VPAT** (Voluntary Product Accessibility Template)
   - Document conformance level (AA)
   - List known issues (if any)
   - Publish accessibility statement

3. **CI/CD Integration**
   - Add accessibility tests to GitHub Actions
   - Set up automated regression prevention
   - Configure PR checks

4. **Documentation**
   - Update this document with final results
   - Create user-facing accessibility statement
   - Document any limitations

**Deliverables**:
- VPAT document
- Accessibility statement
- Updated testing procedures
- CI/CD integration complete

---

## Compliance Verification

### Automated Testing Targets

**Lighthouse Score**: ≥ 90/100 (accessibility category)

**Pa11y**: 0 errors (WCAG2AA standard)

**axe-core**: 0 violations

### Manual Testing Checklist

> **For a hands-on, step-by-step walkthrough of *how* to perform this manual
> verification** — turning on VoiceOver/NVDA, the keys you need, a keyboard-only
> pass and a scripted screen-reader pass against the pothole example's real flows,
> plus the axe DevTools extension — see
> [`ACCESSIBILITY_MANUAL_TESTING.md`](./ACCESSIBILITY_MANUAL_TESTING.md). The
> checklist below is the *what*; that guide is the *how*.

#### Keyboard Navigation
- [ ] All interactive elements accessible via Tab
- [ ] Tab order is logical
- [ ] No keyboard traps
- [ ] All functionality available without mouse
- [ ] Skip links work correctly
- [ ] Modal focus management works
- [ ] Escape key closes modals

#### Screen Reader Testing
- [ ] NVDA (Windows) or VoiceOver (Mac) testing complete
- [ ] All form controls announced correctly
- [ ] Table structure navigable
- [ ] Loading states announced
- [ ] Error messages announced
- [ ] Modal context announced
- [ ] Dynamic content updates announced

#### Visual Verification
- [ ] Focus indicators visible on all interactive elements
- [ ] 200% zoom: No horizontal scroll, all content accessible
- [ ] Color contrast: All text meets 4.5:1 ratio
- [ ] Color contrast: All UI components meet 3:1 ratio
- [ ] Information not conveyed by color alone
- [ ] Reduced motion preferences respected

#### Forms
- [ ] All inputs have associated labels
- [ ] Error messages associated with inputs
- [ ] Required fields indicated (not by color alone)
- [ ] Validation errors announced
- [ ] Instructions provided where needed

### Documentation Requirements

#### Public Accessibility Statement
Create `docs/ACCESSIBILITY_STATEMENT.md`:
- Conformance level (WCAG 2.1 Level AA)
- Date of last assessment
- Known issues and workarounds
- Contact for accessibility concerns

#### VPAT (Voluntary Product Accessibility Template)
- Download template from [ITI Accessibility](https://www.itic.org/policy/accessibility/vpat)
- Complete for WCAG 2.1 Level AA
- Publish on website or provide on request

---

## Resources

### Official Standards
- [WCAG 2.1 Guidelines](https://www.w3.org/WAI/WCAG21/quickref/)
- [WCAG 2.2 Guidelines](https://www.w3.org/WAI/WCAG22/quickref/) (latest)
- [ARIA Authoring Practices](https://www.w3.org/WAI/ARIA/apg/)

### Testing Tools
- [axe DevTools Browser Extension](https://www.deque.com/axe/devtools/) (Free)
- [WAVE Browser Extension](https://wave.webaim.org/extension/) (Free)
- [WebAIM Contrast Checker](https://webaim.org/resources/contrastchecker/)
- [Pa11y Documentation](https://pa11y.org/)

### DaisyUI Resources
- [DaisyUI GitHub Discussions - Accessibility](https://github.com/saadeghi/daisyui/discussions/3135)
- [Customizing DaisyUI for Accessible Color Contrast](https://chrisvaillancourt.io/posts/customizing-daisyui-themes-for-accessible-color-contrast/)

### Angular-Specific
- [Angular CDK Accessibility](https://material.angular.io/cdk/a11y/overview)
- [Angular A11y Guide](https://angular.dev/best-practices/a11y)

### Screen Readers
- [NVDA](https://www.nvaccess.org/) (Windows, Free)
- [JAWS](https://www.freedomscientific.com/products/software/jaws/) (Windows, Paid)
- VoiceOver (Mac/iOS, Built-in)
- [ChromeVox](https://chrome.google.com/webstore/detail/chromevox-classic-extensi/kgejglhpjiefppelpmljglcjbhoiplfn) (Chrome Extension)

---

## Notes & Considerations

### Angular CDK A11y Module
Consider using Angular CDK's built-in accessibility utilities:

```typescript
import { A11yModule } from '@angular/cdk/a11y';

// Features:
// - FocusTrap directive
// - LiveAnnouncer service
// - Focus monitoring
// - High contrast mode detection
```

### DaisyUI Theme Testing
When adding custom themes, verify color contrast:

```bash
# Test theme in browser with contrast checker
# Chrome DevTools > Elements > Accessibility pane shows contrast ratio
```

### Progressive Enhancement
Follow progressive enhancement principles:
1. Semantic HTML (works without CSS/JS)
2. Add DaisyUI styling
3. Add Angular interactivity
4. Add ARIA for dynamic behavior

This ensures baseline accessibility even if JavaScript fails.

---

## Maintenance Plan

### Ongoing Responsibilities

1. **Every PR**: Run accessibility tests before merge
2. **New Components**: Include accessibility in acceptance criteria
3. **Design Reviews**: Verify contrast ratios in mockups
4. **Quarterly**: Full manual accessibility audit
5. **Annually**: VPAT update and compliance review

### Preventing Regressions

Add to CI/CD pipeline (`.github/workflows/accessibility.yml`):

```yaml
name: Accessibility Tests

on: [pull_request]

jobs:
  a11y:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v3
      - uses: actions/setup-node@v3
      - run: npm ci
      - run: npm start &
      - run: sleep 10
      - run: npm run a11y:test
```

### Team Education

- Share this document with all developers
- Include accessibility in code reviews
- Test with keyboard/screen reader during development
- Follow "shift-left" approach: Fix early, fix often

---

## Summary

**Key Takeaways**:

1. **DaisyUI provides**: Color contrast, semantic HTML foundation
2. **We must add**: ARIA labels, keyboard interactions, focus management
3. **Most fixes are semantic**: No visual changes required
4. **Testing is essential**: Automated tools find ~35%, manual testing finds the rest
5. **Visual regression testing**: Ensures we don't break UI while fixing accessibility
6. **Target**: WCAG 2.1 Level AA compliance

**Next Steps**:
1. Install testing tools (Phase 1)
2. Run baseline audits
3. Start with quick wins (ARIA labels, skip links)
4. Iterate with automated + visual testing
5. Verify with manual keyboard/screen reader testing
6. Document compliance in VPAT

This is a journey, not a destination. Civic OS can achieve WCAG AA compliance while maintaining its current look and feel through careful, test-driven implementation of semantic accessibility improvements.
