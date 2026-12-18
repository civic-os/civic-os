# Request-equivalence harness

For the same user actions against the same fresh example instance, the app
must send the same PostgREST requests before and after a refactor. This
directory records those requests per scripted step, commits them as
baselines, and diffs later runs against them. It is the regression gate for
the Frontend SDK program (`docs/notes/FRONTEND_SDK_DESIGN.md` §14). It also
captures a screenshot per step for visual comparison between two git refs;
these replace BackstopJS.

It is a standalone npm package, not a root workspace member, and it runs only
locally. It is not part of CI.

## Setup

```bash
cd tests/e2e
npm ci
npx playwright install chromium
npm run test:lib          # unit tests for the normalizer and comparator
```

The root checkout also needs `npm ci`, because the runner starts `ng serve` from it.

## Running

```bash
tests/e2e/run-equivalence.sh <example> --compare               # the gate
tests/e2e/run-equivalence.sh <example> --compare --approved <file> # pass only on the phase's approved diffs
tests/e2e/run-equivalence.sh <example> --compare --emit-approved <file> # write the observed diffs as a draft (rows null)
tests/e2e/run-equivalence.sh <example> --record                # write baselines (lead only)
tests/e2e/run-equivalence.sh <example> --visual-base <git-ref> # screenshots: <ref>'s app vs this checkout's app
```

`<example>` is one of `pothole`, `neighborhood-hub`, `community-center` or
`client-intake`. Each has a flow file `flows/<example>.spec.ts` and a pinned
compose env file `env/<example>.compose-env` (compose interpolation values
passed with `--env-file`; deliberately not named `*.env`, so no tool loads
it as a dotenv file).

Each run does the following:

1. Acquires the standard-port lock. Set the path with `E2E_STD_LOCK`; it
   defaults to `$TMPDIR/civic-os-e2e-std.lock`. If you already hold the lock,
   set `E2E_LOCK_HELD=1`.
2. Recreates the example stack as compose project `sdk-<example>` with
   `down -v` then `up -d --build`. It starts every service except
   `swagger-ui`, `mcp-server` and `payment-worker`.
3. Waits for PostgREST, the Keycloak realm, and init-time background jobs
   (`metadata.river_job`).
4. Starts `ng serve` from this checkout on exactly `:4200`.
5. Logs each role in through the real Keycloak login page.
6. Runs the flows, normalizes the recordings, and tears everything down
   again, including the lock.

Teardown only removes this project's own services, their anonymous volumes
and its named volumes. A container that merely carries the
`com.docker.compose.project=sdk-<example>` label, for example one started
from an image this project built, is reported and left alone.

On a loaded Docker VM, Postgres init (migrations plus init scripts on the
amd64 image) or Keycloak startup can overrun the compose healthcheck
window. The runner then prints the VM's memory and per-container usage,
waits up to 15 minutes for every healthcheck to report healthy, and starts
the remaining services. If the image build cannot reach the Docker registry
(base image metadata), the runner prints a WARNING and starts the images
this project built earlier. Those images may predate local changes under
`docker/` or `services/`.

If the host loses its network during a run, the app shows its offline
banner and flows fail. That is an environment failure, not a diff: re-run.

Development options:

| Option | Effect |
|---|---|
| `--keep-stack` | Leaves the stack and dev server up, and keeps holding the stack's lock. |
| `--reuse-stack` | Uses a stack left up by `--keep-stack` and takes over its lock. Without `--keep-stack`, tears the stack and dev server down at the end and releases the lock. |
| `--grep <re>` | Runs a subset of flows. |
| `--keep-base` | With `--visual-base`, keeps the base worktree for the next run. |

Never use the first three options for gate runs. `--record` refuses
`--reuse-stack` and `--grep`.

A kept stack holds its lock until it is torn down, so no other run can
recreate a stack on the same ports while you use it. The lock's `owner` file
reads `kept-stack <project> <time>`. Only a `--reuse-stack` run for that same
project takes the lock over; every other run waits. To finish, run once more
with `--reuse-stack` and without `--keep-stack`. To abandon a kept stack by
hand instead, stop the dev server, run `docker compose -p <project> down -v`,
and remove the lock directory.

Outputs go under `tests/e2e/.artifacts/<example>/` (gitignored):
- `compare/compare-report.txt`
- `compare/normalized/`
- `*/raw/`: the un-normalized recordings
- `*/screenshots/`
- `*/test-results/`: `error-context.md` (ARIA snapshot) and a screenshot of
  each failed flow. Tracing is off for the `flows` and `integrity` projects:
  saving a `retain-on-failure` trace in Playwright 1.59.1 stalled some failed
  tests until their timeout.
- `visual/report/report.txt` and its `*.diff.png` files

### Parallel stack

The examples share container names (`postgres_db`, `s3_local` and
others) and host ports, so a standard run cannot start while any other
example stack is up, including one that belongs to another session or
worktree. `E2E_STACK=alt` runs the same modes on a second stack beside it,
and `E2E_STACK=alt2` on a third:

```bash
E2E_STACK=alt tests/e2e/run-equivalence.sh <example> --compare
E2E_STACK=alt tests/e2e/run-equivalence.sh <example> --visual-base <git-ref>
E2E_STACK=alt tests/e2e/run-integrity.sh                  # both examples, one after the other
```

| | Standard | Parallel (`E2E_STACK=alt`) | Third (`E2E_STACK=alt2`) |
|---|---|---|---|
| Compose project | `sdk-<example>` | `sdk-alt-<example>` | `sdk-alt2-<example>` |
| Containers | as in the example | the example's names plus `-alt` | the example's names plus `-alt2` |
| Host ports | as in the example | every published port +10000 (app `:14200`, PostgREST `:13000`, Keycloak `:18082`, S3 `:19000`, Postgres `:25432`) | every published port +20000 (app `:24200`, PostgREST `:23000`, Keycloak `:28082`, S3 `:29000`, Postgres `:35432`) |
| Lock | `E2E_STD_LOCK` | `E2E_ALT_LOCK`, default `$TMPDIR/civic-os-e2e-alt.lock` | `E2E_ALT2_LOCK`, default `$TMPDIR/civic-os-e2e-alt2.lock` |
| Outputs | `.artifacts/<example>/` | `.artifacts/alt/<example>/` | `.artifacts/alt2/<example>/` |
| `--visual-base` worktree | the base path | the base path plus `-alt` | the base path plus `-alt2` |

The raw golden capture's `--alt` slot (`scripts/golden/capture-all.sh --alt`)
is a fourth lane: project `sdk-golden-alt-<example>`, every port +30000, lock
`DOCKER_ALT_LOCK` (default `$TMPDIR/civic-os-golden-alt.lock`). It shares no
project, port or lock with the three above, so it can run beside any of them.

On every run the runner resolves the example's compose file
(`docker compose config --format json`, under the alt project name) and
writes `alt-stack/compose.json` with `lib/cli.mjs alt-stack`. That file
renames each container, shifts each published port, and rewrites
`localhost:<published port>` and `localhost:4200` in service environment
values (for example `SITE_URL`, `S3_PUBLIC_ENDPOINT`). Healthchecks,
commands and in-network URLs (`http://postgres:5432`) are left alone,
because they use container ports. Keycloak imports `alt-stack/realm/`, a
copy of `examples/keycloak` whose app redirect URI and web origin are
`localhost:14200`.

`config.mjs` derives every origin from `E2E_PORT_OFFSET`, which the runner
exports. A recorded context gets an init script that sets
`window.civicOsConfig` (PostgREST, Keycloak and S3 sections; `runtime.ts`
falls back to `environment.ts` for everything else), so the app under test,
and the base app of `--visual-base`, talk to the shifted ports. The
standard stack gets no script. Baselines record paths, never origins, so
both stacks compare against the same baselines. Do not run a standard and
a parallel run from the same checkout at once: both dev servers would share
its `.angular/cache`.

### npm scripts (root)

```bash
npm run e2e:install                            # npm --prefix tests/e2e ci && npx --prefix tests/e2e playwright install chromium
npm run e2e:lib                                # npm --prefix tests/e2e run test:lib
npm run e2e:equivalence -- <example> --compare # tests/e2e/run-equivalence.sh
npm run e2e:integrity                          # tests/e2e/run-integrity.sh: pothole, then community-center (see "Data-integrity suite")
```

### Nightly and PRs

`.github/workflows/nightly.yml` runs the integrity suite (pothole and
community-center, each followed by its full-stack functional tests), then
`--compare` on pothole, neighborhood-hub, community-center and client-intake,
on every pull request (except docs-only ones) and every night, on Linux
runners, one runner and the standard lane per job. A failing night lands in
one tracking issue labeled `nightly-failure`. The compares use the baselines
here as recorded on macOS, so a platform-only difference shows up there
first. See `docs/development/TESTING.md` (Full-stack run) for the jobs,
dispatching and running a job locally.

## Flows

| Example | Flows (role testadmin unless noted) |
|---|---|
| pothole | List with search, sort, page change, page size and a deep-link filter. Create WorkPackage (DateTimeLocal, Status, Money). Create Issue (FK select, user FK search modal, GeoPoint, phone, DateTime `observed_at`), then M:M tags on detail. Edit Issue (FileImage upload, two PhotoGallery uploads, DateTime change, coordinated save). WorkPackage detail with inverse relationship and a FilePDF upload. testeditor: status edit and delete. Spanish: switch to `es` in Preferences, list and detail with `Accept-Language: es` and translated metadata, switch back. anonymous: list, sort, detail. |
| community-center | List with the calendar (clock-pinned week, next week, month view) and sort. Create a reservation request (FK, time-slot range). testeditor: note plus the Approve action (confirmation). Resource create (Money, Color) and delete. Recurring series: "This and future occurrences" split from one occurrence. anonymous: resources list, sort, detail. |
| neighborhood-hub | Tool types hybrid search, sort and last page. Parcels filter bar. testeditor: tool instance create (FK, Status) plus a note. Project create with M:M parcels (search modal), then two gallery uploads. Borrower "Update Address" action with params, then a FileImage upload. Building-use guided form: parent step with per-field autosave, M:M rooms, Event Details step, review, submit. anonymous: tool types list, search, detail. |
| client-intake | Partner list: sort, page change, filter bar. Client create (Category, Date, M:M needs via modal). Client note plus the "Record Consent" action (category, two dates, file param). Newsletter: M:M recipients, Markdown body, DateTimeLocal edit, "Schedule" action (datetime_local param). Service category create and delete. anonymous: partner list, filter, detail. No guided form is configured in this example. |

`DateTime` (`timestamp`) is covered by pothole's `Issue.observed_at` (init
script `15_add_observed_at_timestamp.sql`): typed on create and changed on
edit, so the `:00` the app appends shows in the recorded bodies. The
data-integrity suite below checks the stored values.

The Spanish flow covers the locale interceptor. Switching through
Preferences also persists the choice (`rpc/set_user_locale`), so the flow
runs after the other testadmin flows and switches back to English at the
end.

## What is recorded

The recorder listens passively to the browser context's `request`,
`requestfinished` and `requestfailed` events. Routing is used for one thing
only: aborting every origin outside the local stack. That covers Matomo
(`stats.civic-os.org`), map tiles, Google Fonts, Stripe.js and YouTube.

| Origin | Recorded |
|---|---|
| PostgREST `:3000` | Fully: method, path, decoded query multimap, selected headers, canonical JSON body, response status |
| Keycloak `:8082` | Count of OIDC endpoint calls (`/protocol/openid-connect/*`) per step; bodies never diffed |
| MinIO `:9000` | XHR/fetch only (presigned PUT/GET): method, masked path, status; the presigned query is dropped. `<img>` loads are not recorded |
| App `:4200` | Not recorded |

The recorded headers are `Accept`, `Accept-Language`, `Accept-Profile`,
`Content-Profile`, `Content-Type`, `Prefer`, `Range`, `Range-Unit` and
`X-Impersonate-Roles`. `Authorization` is reduced to `Bearer <present>`.
`Accept` and the profile headers go beyond the minimum because they change
PostgREST semantics: a single-object response, or a different schema.

Every request belongs to the `test.step` that was active when it started. A
PostgREST or MinIO request that starts outside any step (before the first
step, or between two steps, for example from a timer that outlived its step)
is kept as an **unattributed** entry of the flow, addressed by the step it
followed. It fails every comparison, and `--record` refuses to write
baselines that contain one (`cli.mjs normalize --strict`, exit 3): fix the
flow so the request falls inside a step. A `harness.setup()` step is a step
too, named `setup: <name>`: the API seeding it does from Node is never
recorded (it is not the app), but any browser request made while it runs is
recorded under that step and compared like any other. (The alternative, only
flagging such requests under `--strict`, would let a compare run accept
them silently.) Keycloak calls outside steps are token refreshes on
keycloak-js timers and are ignored. A
step ends only when nothing is in flight and nothing new has started for
2 s. The idle window is longer than the 1 s thumbnail poll, the
`debounceTime(300)` chains and the detail page's 1.5 s post-action refresh
timer. Flows also wait explicitly for the UI effect of such timers, for
example the action dialog closing. Inside a step, requests compare as a
multiset, because parallel requests such as `forkJoin` have no fixed order.

The 2 s window and the "dialog closed" waits mirror the app's 1.5 s
auto-close-then-refresh timer after an entity action
(`detail.page.ts` around line 1382, `entity-action-panel.component.ts`
around line 266). That timer is a known app bug. If it changes, revisit
these waits and the window, then re-record.

## Comparison levels

- **Semantic: fails the run.** Compares decoded, param-order-insensitive
  request multisets per step (with counts), Keycloak OIDC call counts, and
  MinIO call patterns. Missing or extra steps and flows also fail.
- **Raw: warns only.** For requests that are semantically equal, compares the
  exact URL as sent (parameter order and percent-encoding) and the body's key
  order.

### Reading a diff

`compare-report.txt` is addressed by flow and step. For example:

```
FAIL [01-list-issues] step "open Issues list"
    CHANGED GET /Issue
        query.select:
          baseline: id,display_name,status:statuses!status(id,display_name,color),...
          current:  id,display_name,status:statuses!status(id,display_name),...
          first difference at char 57: ...
```

The diff lines mean the following:

| Line | Meaning |
|---|---|
| `CHANGED` | Same method and path, but some field differs. The report lists each differing query param, header, body or status. |
| `MISSING` | The baseline sent this request and the current run did not. |
| `EXTRA` | The current run sent a request the baseline did not. |
| `COUNT` | Same request, different number of times. Approvable only for a `GET`. |
| `KEYCLOAK` | Different number of OIDC calls in the step. |
| `MINIO` | Different upload or download calls. |
| `UNATTRIBUTED` | A request started outside any step, in the current run or the baseline. Always a failure. |

`WARN ... RAW` lines show both raw URL lists. A raw-only diff is legal but
worth a look, for example an `in.(...)` list that is now percent-encoded.

### Approved diffs

A phase that changes requests on purpose (one change per approved ledger row)
cannot pass a byte-equal gate. With `--approved <file>` (on
`run-equivalence.sh --compare`, or on `node lib/cli.mjs compare` together with
`--example <name>`), the run passes only when the observed semantic differences
**exactly equal** the file's `harness` entries for this example. Without the
flag nothing changes.

The file is one per phase, `tests/golden/approved-diffs/<phase>.json`, shared
with the golden gate (`scripts/golden/approved-diff.mjs`, whose header documents
the `golden` half):

```json
{
  "phase": "1.3",
  "golden": [],
  "harness": [
    { "row": "F-01", "example": "pothole", "flow": "01-list-issues", "step": "open Issues list",
      "kind": "CHANGED", "method": "GET", "path": "/Issue", "before": { "...": "..." }, "after": { "...": "..." } }
  ]
}
```

- `flow` and `step` are the names in the report header (`[01-list-issues] step "..."`). `kind` is `CHANGED`, `MISSING`, `EXTRA`, `COUNT`, `KEYCLOAK` or `MINIO`, as the report
  names them. `before` and `after` are the normalized entries as the multiset
  compares them (no `raw`, no `n`). `CHANGED` has both, `MISSING` only `before`,
  `EXTRA` only `after`. `KEYCLOAK` and `MINIO` carry `step`, `before` and `after`
  (the counts or call lists) and no `method`/`path`. `COUNT` carries `method`
  (always `GET`), `path`, `request` (the normalized entry) and the two counts as
  `before` and `after`: a read sent a different number of times can be approved,
  a write cannot.
- `CHANGED` pairs are found by the usual similarity heuristic, then both sides
  must equal the entry exactly.
- Every `row` must exist in `tests/golden/ledger.json` with a decision, or the
  run exits 2.
- A matched difference prints as `INFO APPROVED <row> ...`. An unmatched one is
  still `FAIL`. An entry for this example that never occurred is
  `FAIL APPROVED BUT ABSENT <row> ...`. Entries for other examples are ignored.
- The summary line gains `Approved differences: N.`
- A `COUNT` on a write, `step list differs`, `flow has no baseline`, `flow missing`
  and `UNATTRIBUTED` can never be approved.

#### Writing the file: emit a draft, then attribute rows

Hundreds of observed differences cannot be written by hand. The workflow is:

1. **Derive.** Change the app, then run the compare to see the differences (and
   `golden:derive` / `golden:derive:mcp` for the golden trees).
2. **Emit.** `run-equivalence.sh <example> --compare --emit-approved <file>` (or
   `node lib/cli.mjs compare ... --emit-approved <file> --example <name> [--phase <p>]`)
   writes every approvable difference for this example as an entry with
   `"row": null` and prints counts. If `<file>` exists (or `--approved <existing>`
   names one), entries that still match keep their row, and other examples'
   entries and the `golden` entries are carried over untouched; existing entries
   for this example that no longer occur are dropped. Hard failures (step list,
   flow missing, no baseline, `UNATTRIBUTED`, `COUNT` on a write) are not emitted and still
   make the run exit 1. An emit run is never a gate result: drafts print as
   `INFO DRAFT ...` and the verdict line reads `DRAFT EMITTED (not a gate result)`
   in place of `RESULT:`. The golden half is `scripts/golden/approved-diff.mjs --emit`.
3. **Attribute.** Edit the draft and set every `row` to a ledger row id.
4. **Check.** Run with `--approved <file>`. A draft that still has a `"row": null`
   entry is refused with exit 2, `unattributed draft entry`, so an emitted draft
   cannot pass as a gate unedited.
5. **Commit** only on PASS.

## What is masked, and why

Masking only replaces values that differ between two runs of identical code.
Every other value stays exact, and that includes every value a flow types.

| Rule | Replacement | Why |
|---|---|---|
| Keycloak user ids of the test roles, anywhere | `<user:testadmin>`, ... | Keycloak assigns user ids per stack. `auth.setup.ts` captures each test role's id (the JWT `sub`) into `raw/_users.json`, so a request for another user's id (say, the editor picked instead of the admin) is a diff. |
| Other UUIDs anywhere (path, query, headers, body, MinIO path) | `<uuid:N>` | File ids, gallery ids and upload request ids are random per run. They are numbered by first appearance in canonical order, which is independent of network timing, so the same UUID keeps its token across steps and flows. Limit: two such UUIDs that each appear only once, in the same position, compare equal. |
| Ids of rows the run created, only where the position is known to refer to that row's table | `<Table:N>` | Mainly absorbs seed data whose size depends on the date. For example, community-center's init-time series expansion runs to `NOW() + 90 days`, which shifts the ids of every row created later. Each table's created ids are numbered in creation order before anything is masked, so `<Issue:5>` is the fifth Issue the run created, and opening the sixth instead is a diff. See the details below. |
| JWTs | `<jwt>` | Tokens are minted per login. |
| A run-time timestamp, only in a field declared in `RUNTIME_TS_FIELDS` (`lib/normalize.mjs`) | `<runtime-ts:shape>` | No field is declared today, because no flow sends a value generated from `new Date()` or the database's `now()`: every timestamp in a request stays exact. See below. |

**Created ids in detail.** Ids are tracked as `(table, id)` pairs, and a
number is masked only when its position is known to refer to that table.
Two rows with the same number in different tables, such as issue 5 and tag
5, can therefore never be confused.

Sources:
- ids returned by table inserts (`Prefer: return=representation`);
- the mapped result fields of a short allowlist of creating RPCs
  (`CREATING_RPCS` in `lib/recorder.mjs`);
- ids a flow registers with `harness.registerIds(table, ids)`. This covers
  rows created through API setup, or by the worker on the flow's behalf (for
  example, series occurrences).

The position's table is resolved like this:

| Position | Table |
|---|---|
| `/<table>?id=...`, and `id` in a body written to `/<table>` | `<table>` |
| `/<table>?<fk_column>=...`, the same column in a body, and inside `or`/`and` conditions | The FK target from `schema_properties.join_table`, captured from the instance as `raw/_foreign-keys.json` |
| `<prefix>_id` next to `<prefix>_type`, in a query (`entity_notes?entity_id=eq.7&entity_type=eq.Issue`) or in a body | The table named by the type value |
| RPC `*_id` arguments next to `p_entity_type` / `p_entity_table` / `p_table_name` | That table |
| RPC `p_series_id` / `p_group_id` | The recurring-series tables |
| RPC `p_parent_id` next to `p_guided_form_key` | That guided form's parent table, captured from `schema_guided_forms` as `raw/_guided-forms.json` |
| RPC `p_entity_id`, `p_parent_id`, `p_id`, `p_record_id` or `p_edited_entity_id` equal to the id in the page's route (`/view|/edit/:table/:id`) | The route's table |
| MinIO object path `/<bucket>/<Table>/<id>/...`, and object keys `<Table>/<id>/<uuid>/...` inside string values (`p_s3_original_key`) | `<Table>` |

Everything else stays exact. That includes `limit=10`, `severity_level: 3`,
seed ids such as a status or tag id, and ids nested inside JSON arguments.
Tokens are numbered per table in creation order: integer ids by ascending
value (the table's sequence order, which does not depend on the order the
responses were recorded in), other ids in registration order. Every
registered id gets its number, whether or not it ever appears in a request.

**Run-time timestamps.** A timestamp is masked only when all of these hold:
its JSON key or query parameter name is declared in `RUNTIME_TS_FIELDS`; the
whole value is an ISO-8601 date-time in the format declared for that field
(`zoned`: with `Z` or an offset; `wall`: zone-less); and its instant lies
within 5 minutes of one of the run's two clock windows (the fake client
clock, `CLOCK_T0` plus elapsed run time, and the real wall clock of the run).
A zone-less value is read as America/New_York wall time, never as UTC, so a
now-derived wall-clock value sent with UTC digits lands hours outside the
window and shows as a diff. The token keeps the value's shape
(`<runtime-ts:dddd-dd-ddTdd:dd:dd.dddZ>`), so a format change (`Z` versus an
offset, dropped milliseconds) also shows. The list is empty today. Adding a
field needs a written justification here.

Not masked:
- Dates without a time. "Today" is pinned by the fake clock.
- Calendar range bounds derived from the fake clock. They are deterministic.
- Anything typed. Flows type dates in 2031.

**Status classes.** For reads (`GET`, `HEAD`, `OPTIONS`, and a `POST` to an
RPC on the `READ_ONLY_RPCS` allowlist in `lib/normalize.mjs`), a 2xx response
and a request the app cancelled itself (`net::ERR_ABORTED`, from `switchMap`
or a navigation) are both recorded as `2xx|cancelled`. Whether a superseded
read's response arrived before the cancel is a matter of timing, and a read
changes nothing on the server either way. The allowlist names RPCs whose
latest definition is `STABLE` or `IMMUTABLE`; a `get_*` prefix does not
qualify. Writes (`POST`, `PATCH`, `PUT`, `DELETE`, every RPC `POST` not on
the allowlist) keep `2xx` and `cancelled` apart: a
cancelled write may or may not have reached the database, so a write the
app now aborts is a behavior change, never timing. Every other status
stays exact (`404`, `409`, `failed:net::ERR_FAILED`, ...). Two runs of
identical code send identical requests to the same database state, so the
exact 2xx code (`200` vs `206` vs `201`) carries no extra signal. A change
in `Prefer` or `Range` shows up in the recorded headers.

**Collapsed repeats.** These are polling requests whose repetition count
depends on worker timing. Each collapses to one entry with `n: ">=1"`:
- `GET /schema_cache_versions`
- `GET /rpc/get_upload_url`, the presigned-URL retries
- `GET /files?id=eq.<uuid>&select=thumbnail_status`, the thumbnail polling
  of `FileUploadService.waitForThumbnails()`.
- `GET /files?id=eq.<uuid>` with no other parameter: `FileUploadService.getFile()`,
  which `FileThumbnailComponent` calls every second while a shown file's
  thumbnail is pending. Gallery uploads do not wait for thumbnails, so the
  count follows the worker (1 or 2 were seen on pothole). The cost: a
  regression that fetches one file's full row several times instead of once
  is not visible.

Both rules match only that exact shape: a single file id (`eq.<uuid:N>`) and
nothing else, or `select=thumbnail_status` and nothing else. Any other
select, order or filter on `/files` is counted exactly.

Nothing else is collapsed.

## Pinned state

| Pin | Value |
|---|---|
| Browser | Chromium headless shell from `@playwright/test` 1.65.1, viewport 1280x900, DPR 1, light scheme, reduced motion, service workers blocked |
| Timezone / locale | `America/New_York` / `en-US` |
| Clock | `page.clock.install({ time: CLOCK_T0 })`, Tuesday 2026-10-20 09:30 EDT. The clock then advances in real time. |
| Login | A real Keycloak UI login (`#username`, `#password`, `#kc-login`) per role per run, saved as `storageState`. The `anonymous` role is the app opened logged out, with the same localStorage pins. Its requests carry no `Authorization` header (`web_anon`). |
| localStorage (app origin) | `civic-os-locale=en`, `civic_os_list_page_size=10`, `civic-os-theme=corporate`. No `civic_os_impersonation` and no `kc-*` callback keys. |
| Data | A fresh database every run. Flows create the records they need, through the UI or through unrecorded API setup. Otherwise they use only init-script data. No example depends on a faker or `random()` generator. |

**Clock.** The design called for `setFixedTime`. That freezes `Date.now()`,
and RxJS `debounceTime(n > 0)` reschedules forever under a frozen `now()`:
`emitWhenIdle` compares `now()` against `lastTime + dueTime`. Under a frozen
clock, list search, edit-property debounces and guided-form autosave never
fire. Playwright's `install()` starts the fake clock at `CLOCK_T0` and
keeps it flowing in real time; only `pauseAt()` stops timers. "Today" is
therefore fixed, and runtime timestamps fall in the masked window.

**Autosave.** Guided-form drafts autosave 1.5 s after the last change. Flows
wait for each autosave `PATCH` before touching the next field, so the number
of autosaves is deterministic.

**Selectors.** Flows locate elements by role, label or text only, never by
component tag or CSS class. The harness must survive the phase 2 and 3
template changes. There is one exception: a native `input` scoped to a
group located by its text. It applies only where the control has no role
or label, namely date and file inputs among entity-action parameters (see
`actionParam()` in `lib/ui.ts`). The unnamed Markdown editor surface is
reached from its named toolbar (`markdownEditor()`). Both are accessibility
gaps in the app: the action-parameter inputs have no label, and the editor
surface has no name.

## Visual comparison

`--visual-base <ref>`:
1. Checks out `<ref>` into a temporary git worktree and runs `npm ci` there.
2. Serves that worktree's app.
3. Runs the same flows from this checkout. Each capture gets a fresh stack,
   built from this checkout's examples, so only the frontend differs.
4. Pixel-compares each step's full-page screenshot against the current app.

The comparison uses `pixelmatch` with threshold 0.1 and anti-aliased pixels
ignored. Any non-zero diff is reported with a `*.diff.png`. No bitmaps are
committed. `--keep-base` keeps the base worktree (and its `node_modules`)
for the next run against the same ref.

Screenshots are full-page and taken once the step is quiet and the DOM has
not changed for 500 ms (`settleDom()` in `lib/harness.ts`), with the mouse
parked and animations disabled. Network quiet alone is not enough: with
tracing off, a list page could still show its loading spinner 2 s after its
data request finished, until the next call from Playwright reached the
renderer (`settleDom()` polls, which is such a call). Two runs of identical code still differ in
some text. `runtimeTextMasks()` in `lib/harness.ts` finds it:

- dates on the real calendar, ±1 day (server `created_at`/`updated_at`);
- date-times with seconds within ±60 days of the real date (seed rows
  stamped `NOW() ± interval` when the stack starts);
- date-times on the fake clock's day;
- relative times such as "3 minutes ago".

A mask alone is not enough for this text: it keeps the element's box, and
the box is as wide as the text ("13 hours ago" vs "14 hours ago", 9:31 vs
9:32), which moves neighbouring table columns and flex items. So right
before each screenshot the content of every matched element is swapped for
one fixed placeholder, `<runtime-text>`, which is then masked magenta, and
right after the screenshot the original nodes are put back
(`lib/runtime-text.mjs`, unit-tested in `runtime-text.test.mjs`). This
applies to all four kinds above, in every example. The relative times are
the case seen in practice: the fake clock runs about 14 hours ahead of the
real one, so a note created "now" reads "13 hours ago" or "14 hours ago"
depending on when each capture started, and the base and current captures
of a `--visual-base` run could fall on either side of the hour.

**M:M chip rows** are checked, not masked. The detail, review and edit
pages render M:M chips in junction-row order, and the app saves new junction
rows with parallel POSTs, so the chip order depends on which insert commits
first. A flow declares the chips such a row must hold in `harness.chipRows`
(pothole's issue tags in flows 03 and 04, neighborhood-hub's project parcels
in 03 and building-use rooms in 05, client-intake's service needs in 02 and
03). Before every screenshot, each visible row holding any declared chip must
hold exactly the declared multiset: a dropped, duplicated or mislabelled chip
fails the step, in every capture. A row that passes has its chips put in
label order for the screenshot and back afterwards (`lib/chip-rows.mjs`,
`lib/dom-swap.mjs`). Only the order is neutralized; every chip stays visible.

The placeholder and chip-order swaps are one transaction: if one swap fails,
everything already swapped is restored before the error. After the
screenshot the original nodes are put back, and if the page added or removed
a node in a swapped element meanwhile (Angular re-rendering), that node is
kept and the step fails, naming the element.

A flow can add masks through `harness.screenshotMasks`, each with a
written reason. They affect screenshots only, never recordings:

- Community-center masks the "Weekly Yoga Class" series (flow 01): its
  calendar event titles and its list-table rows (rows located by their
  Purpose cell, so the calendar's own grid rows are never masked). The
  worker expands it concurrently with the monthly board meeting series, so
  its request ids ("Request #13") and row order differ between stacks.

A mask cannot hide everything: seed text whose width varies still moves the
neighbouring table columns by a fraction of a pixel. The yoga series used to
start at `NOW() + 1 day` (init script 14), so its time text varied; init
script 23 pins it to 18:00 local time.

Map tiles are blocked, so maps render grey in both runs.

## Rules

- **Only the lead re-records baselines** (`--record`), at a clean commit. The
  lead reviews the baseline diff like code.
- A baseline change is either a bug or a deliberate behavior change. A
  deliberate change must be named in the PR.
- Never edit `baselines/**` by hand. Never loosen a mask or add a collapse
  rule to make a diff go away. A new rule needs a written justification
  above.
- Bump `HARNESS_VERSION` in `lib/config.mjs` when a harness change alters the
  baseline format or content, then re-record every example.
- A flow change requires re-recording that example.
- **Before and after.** A change that must not alter what users or the API
  see is proven against the commit before it, with both modes on each
  example: `--compare` (the full request traffic, reads included, against
  the baselines) and `--visual-base <ref>`, where `<ref>` is the branch the
  change merges into (0 px). Neither alone is enough: `--compare` cannot see
  a field that renders in a different place, and `--visual-base` cannot see
  a request that renders nothing.
- **Re-record after a `main` merge.** When `main` is merged into a
  long-lived branch (such as `sdk/phase-2`), the lead re-records that
  branch's baselines on the merged tree before the next `--compare`, so no
  compare mixes a `main` change into the branch's own diff.

## Data-integrity suite

Request equivalence proves that a refactor sends the same requests. It does
not prove that those requests store the right values. `integrity.spec.ts`
does: it types values through the pothole UI as `testadmin`, reads the stored
values with `psql`, and reopens the edit page to check that the inputs show
what was typed. It is the backstop for the transforms that move into the SDK
core (`transformValuesForApi`, `transformValueForControl`,
`parseDatetimeLocal`) and for Money, GeoPoint and M:M writes.

```bash
tests/e2e/run-integrity.sh                              # pothole, then community-center: a fresh stack each
tests/e2e/run-integrity.sh --example community-center   # one of them
```

The suite has two spec files, one per example, and `run-integrity.sh` runs
both on their own fresh stack, one after the other, and exits non-zero if
either fails:

| Spec | Example | Covers |
|---|---|---|
| `integrity.spec.ts` | pothole | DateTime, DateTimeLocal, Money, GeoPoint and M:M values (the rest of this section) |
| `integrity-series.spec.ts` | community-center | the new series version's `dtstart` after "This and future occurrences" (see "Series splits" below), what a "this and following" delete leaves (see "Series deletes"), and the values series templates store (see "Series templates") |

A pothole run takes about 4 minutes: 2.5 for the fresh stack, 1.2 for the
suite. The community-center run takes about as long.

`run-integrity.sh --example <ex>` is `run-equivalence.sh <ex> --integrity`:
the same lock, fresh `sdk-<example>` stack (`down -v`, then `up`), dev server
on `:4200`, real Keycloak login and teardown. It prepares only the
`testadmin` login and records nothing. `--keep-stack`, `--reuse-stack` and
`--grep` work as above but need `--example`; never use them for gate runs. It
needs a `psql` client on the host (`E2E_PSQL` overrides the binary). The
specs connect to the example's published Postgres port (`localhost:15432` on
the standard stack, `25432` with `E2E_STACK=alt`, which the runner exports as
`E2E_PG_PORT`) as `postgres` on `civic_os_db`, and `E2E_PG_HOST`,
`E2E_PG_PORT`, `E2E_PG_USER`, `E2E_PG_DB` and `E2E_PG_PASSWORD` override that.

**Expected values are derived by hand.** Each expected value in the spec is
written out from the typed input and the time-zone rules, with the derivation
in a comment next to it. No expectation is read from the app's output, so the
suite cannot drift along with a regression. Each browser context checks
first that it really runs under its zone's offsets (`getTimezoneOffset()` in
January and July).

| Area | Typed (context zone) | Stored (psql), derivation | Edit page shows |
|---|---|---|---|
| DateTimeLocal `WorkPackage.quote_due_date` (`timestamptz`) | `2026-11-01T01:30` (NY, fall-back overlap) | `2026-11-01T05:30Z`: a repeated local time resolves to the earlier instant, EDT (UTC-4) | `2026-11-01T01:30` |
| | `2026-03-08T02:30` (NY, spring-forward gap) | `2026-03-08T07:30Z`: a skipped local time takes the pre-transition offset, EST (UTC-5) | `2026-03-08T03:30` (see below) |
| | `2026-07-04T18:45` (NY, EDT) | `2026-07-04T22:45Z` | `2026-07-04T18:45`; in Kolkata `2026-07-05T04:15` |
| | `2026-07-04T09:15` (Kolkata, IST UTC+05:30) | `2026-07-04T03:45Z` | `2026-07-04T09:15` |
| | `2027-01-01T00:10` (Kolkata) | `2026-12-31T18:40Z` | `2027-01-01T00:10` |
| | `2026-07-04T18:45:30`, then `2026-01-15T08:05:09` (NY, 19 characters, F-06) | `2026-07-04T22:45:30Z` (EDT), then `2026-01-15T13:05:09Z` (EST) | minutes only |
| | `2026-07-04T09:15:30`, then `2027-01-01T00:10:20` (Kolkata, 19 characters, F-06) | `2026-07-04T03:45:30Z`, then `2026-12-31T18:40:20Z` | minutes only |
| DateTime `Issue.observed_at` (`timestamp`) | `2026-03-08T02:30` and `2026-11-01T01:30` (NY), `2026-07-04T09:15` and `2027-01-01T00:10` (Kolkata) | exactly as typed, seconds `:00`, in every zone; values typed with seconds (`2026-07-04T18:45:30`, `2026-03-08T02:30:15`, `2026-07-04T09:15:30`, `2027-01-01T00:10:20`) keep their seconds | exactly as typed, also from the other zone |
| Money `WorkPackage.cost` | `1234567.89`, `0.10`, keystrokes `987654321`, `$ 1,000,000.01`, `4321.00` | `cost::numeric` = `1234567.89`, `0.10`, `9876543.21`, `1000000.01`, `4321.00` (financial input mode: all typed digits count, the last two are cents) | |
| GeoPoint `Issue.location` | Latitude `43.0186` / Longitude `-83.6929`, then `42.9634` / `-85.6681` | `ST_AsText` = `POINT(-83.6929 43.0186)`, then `POINT(-85.6681 42.9634)` (x = longitude) | the typed coordinates |
| M:M `issue_tags` | Edit Tags: add Urgent and Road Surface; then remove Urgent, add Drainage | exactly {Road Surface, Urgent}, then {Drainage, Road Surface} | |

Unrelated edits (renaming, changing severity or cost, re-saving from the
other zone) must leave every stored value above unchanged; the spec checks
that too.

**The spring-forward gap.** 02:30 on 2026-03-08 does not exist in New York.
Chromium's `datetime-local` input accepts it as typed; the app then builds a
local `Date` from it, which ECMAScript resolves with the offset in effect
before the transition (EST), giving `07:30Z`. That instant is 03:30 EDT, so
the edit page shows `03:30`, not the `02:30` that was typed. Re-saving does
not move it again. The `timestamp` column stores the gap value exactly as
typed, because no zone is applied.

**Pinned state.** The same as the equivalence flows (locale, viewport,
localStorage, blocked third-party origins, fake clock at `CLOCK_T0`), except
the time zone, which each test sets to `America/New_York` or `Asia/Kolkata`.
The fake clock only fixes "today": every value under test is typed
explicitly.

**Failures.** Each assertion message names its case (for example `NY gap
02:30 -> pre-transition offset (EST)`). A failed test leaves
`error-context.md` (ARIA snapshot) and a screenshot under
`.artifacts/<example>/integrity/test-results/` (`.artifacts/alt/<example>/...` on the parallel stack). Tracing is off for this
project: saving a `retain-on-failure` trace stalled every failed test until
its timeout, with or without the fake clock.

**Order.** The seven pothole tests run in file order. The cross-zone test reopens the
first two New York records in a Kolkata context, so it fails too if an earlier
New York test did not leave its record behind. The two seconds tests
(`19-character values`) create their own records and are independent.

### Series splits

`integrity-series.spec.ts` runs against community-center, the only example
with recurring series. The edit page's "This and future occurrences" scope
splits the series at the edited occurrence; the new version's `dtstart`
(`metadata.time_slot_series.dtstart`, `timestamp without time zone`) must
hold wall-clock time in the **series'** zone, never a UTC ISO string and never
the browser's wall clock. Each case creates its own series (fixed dates, a
unique `purpose`) as `testadmin` through PostgREST with `create_recurring_series`,
as flow 05 does, waits with `psql` until the worker has expanded it, then in a
browser pinned to a zone opens the occurrence, types the edit, saves with
"This and future occurrences" and reads the result with `psql`: the new
version's `dtstart`, `duration` and `timezone`, the original version (ended
the day before, `UNTIL` RRULE), every occurrence's time slot in UTC and
`attendee_count`, and the edited occurrence's inputs when reopened. The split
RPC rewrites the following occurrences itself, so the worker has nothing left
to create for the new version; the cases also check that nothing changes
afterwards.

| Case | Browser, series zone | Typed | New `dtstart` (wrong values the bug classes store) | Duration |
|---|---|---|---|---|
| A | New York, New York | Expected Attendees 9 to 14, time slot untouched; split at Nov 4, after the Nov 1 fall-back | `2026-11-04 18:00:00` (UTC: `23:00:00`; fixed EDT offset: `19:00:00`) | 2 hours |
| B | Kolkata, New York | Start 2026-11-06 07:30, End 09:30 IST = Nov 5 21:00-23:00 EST | `2026-11-05 21:00:00` (UTC: `2026-11-06 02:00:00`; browser: `2026-11-06 07:30:00`) | 2 hours |
| C | New York, Kolkata | Start 2026-11-09 00:30, End 01:30 EST = Nov 9 11:00-12:00 IST | `2026-11-09 11:00:00` (browser: `2026-11-09 00:30:00`; UTC: `2026-11-09 05:30:00`) | 1 hour |
| D | New York, New York | Start 2026-11-01 01:30, End 02:30 (the repeated hour: the browser takes the earlier, EDT) | `2026-11-01 01:30:00` (UTC: `05:30:00`) | 2 hours, not the 1 the wall clocks suggest |

The derivation of every expected row (slots in UTC, versions, `COUNT` of the
new version) is in the comment above each case. The edited occurrence keeps
exactly the slot the page sent; in case D the following occurrence (Nov 8,
01:30 EST) is resolved by PostgreSQL, not the browser. These cases pin the
legacy edit page and must pass unchanged on the facade-backed page.

### Series deletes

Cases E and F (v0.78.1) pin `end_series_from_date`, which the Detail page's
delete dialog sends for "This and future occurrences". Each case creates its
series as above, opens an occurrence's Detail page, deletes with that scope,
and checks with `psql`: the occurrences left (local date, version and UTC
slot), the instance rows and records of the deleted dates gone, one version
left with `effective_until` the day before and the RRULE's `UNTIL` at
`<date-1>T235959Z`, status still `active`, and the page back on the list. It
then runs `expand_series_instances(series, '2027-12-31')`, waits for the
worker's job to complete, and checks that nothing came back: the worker stops
at `UNTIL`, which it compares with wall-clock numbers, so the bound is the
end of that local day in the series' zone.

| Case | Browser, series zone | Series | Deleted from | Left |
|---|---|---|---|---|
| E | New York, New York | Tuesdays 19:30, 4 from 2027-01-05 (00:30Z the next UTC day) | Jan 19 | Jan 5 and 12; `UNTIL=20270118T235959Z` |
| F | New York, New York | Wednesdays 18:00, 5 from 2027-02-03, split at Feb 24 to 17:00 (two versions) | Feb 10, a first-version occurrence | Feb 3 only; the second version and its records deleted |
| E | Kolkata, Kolkata | Daily 01:00, 5 from 2027-01-11 (19:30Z the previous UTC day) | Jan 13 | Jan 11 and 12; `UNTIL=20270112T235959Z` |

Community-center flow 11 pins the same delete's traffic: the dialog's wording,
Cancel sending nothing, and exactly one write,
`POST /rpc/end_series_from_date` with the series id and the occurrence date.

### Series templates

Cases G, H and I (v0.92.1, #216, #217) pin the values a series template
stores. G and H drive the create-series wizard on the Recurring Schedules page
(a Reservation Request with Purpose, a facility, Expected Attendees 12 and a
Review Date, weekly on Tuesdays 18:00-20:00 from 2027-03-16, 3 times), check
that the conflict check and the create call send the same template, and read
the stored template and the created records with `psql`. I creates its series
through PostgREST and edits it on the series page's template tab. Each case
first deletes the groups an earlier run left under its name, with the
reservations their Approved records booked, so the cases rerun on a kept stack.

| Case | Browser, series zone | What is checked |
|---|---|---|
| G | New York, New York | Requested By and Status left blank: step 2 is valid, neither key is in the template, records get testadmin and Pending (the column defaults); Review Date 19:00 is stored as `23:00:00.000Z` |
| H | Kolkata, `Asia/Calcutta` | Status Approved chosen: its id is in the template, records are Approved and booked; Review Date 19:00 is stored as `13:30:00.000Z`, slots at 12:30Z |
| I | New York, New York | A stored `23:00:00.000Z` shows as 19:00 and an unchanged save sends the same instant; a blank checked Purpose blocks Save and sends nothing; 20:00 saves as `2027-03-17T00:00:00.000Z` and the records follow |

Chromium reports Asia/Kolkata as the legacy `Asia/Calcutta`, and the wizard
sends the browser's zone as the series zone, so H also checks that the database
accepts the legacy name: the dev image installs `tzdata-legacy` for that, which
Debian 13 split out of `tzdata` (#220; the Alpine production image has the
names).

## Record links

`record-links.spec.ts` (v0.95.0, #227) drives record linking by verified
email in the client-intake example as `testadmin` and users it
creates through the Keycloak admin API (a `staff` user and three people,
`rl-<name>-<run>`, so reruns on a kept
stack never collide). It needs the client-intake stack with
`33_client_email_link.sql` applied and a dev server on port 4200:

```bash
cd tests/e2e && npx playwright test --project record-links
```

| Test | What is checked |
|---|---|
| 01 | A staff-entered record whose address differs only in case links at the walk-in's first sign-in; with `refresh_current_user` delayed 3 s, the profile check waits and opens the profile instead of the completion form |
| 02 | Staff create a client for an existing user and it links; a second unlinked record with the same address is refused with the translated `record_link_duplicate_email` message in English and in Arabic (RTL) |
| 03 | An admin unlinks a record and moves another from the profile page (the buttons' accessible names are their visible text, described by the section name); a later sign-in does not relink; history names the admin; staff see neither control |

Screenshots go to `.artifacts/record-links/`.

## Record invitations

`record-invitations.spec.ts` (v0.96.0, #225) drives invitations and account
creation from a client record in the client-intake example as a `staff`
user it creates (people are `ri-<name>-<run>`). It needs the client-intake
stack with `33_client_email_link.sql` and `34_client_invitations.sql`
applied, the consolidated worker running, Inbucket on port 9100
(`INBUCKET_ORIGIN` overrides it) and a dev server on port 4200:

```bash
cd tests/e2e && npx playwright test --project record-invitations
```

| Test | What is checked |
|---|---|
| 01 | Staff run Invite to Sign In on a walk-in's record, see "Invitation sent.", and the email carries a `/invite/<token>` link; the record stays unlinked |
| 02 | Signed out, the link offers one Continue to Keycloak's sign-in page; registering there returns to the page, which accepts, and the person reads their own record and reaches their profile; opening the link again still shows the accepted state |
| 03 | Create Account reports that the account is being created, the record links before the person signs in, the welcome email has no invitation link, and the actions disappear once linked |
| 04 | A List page Excel import sends `X-Civic-OS-Import: 1` and the imported client gets no invitation |
| 05 | In Arabic (RTL) the action's result is translated; the signed-out invite page's Continue is translated; a person who already has a record is refused with an alert and the record stays unlinked |
| 06 | Staff create a client at the address of a verified account with no record; the record links on save and the account gets "Your … profile has been updated", naming the address and linking to `/profile`; accepting an invitation (02) sends no such email |

Screenshots and the generated import file go to `.artifacts/record-invitations/`.

## Layout

| Path | Purpose |
|---|---|
| `run-equivalence.sh` | Runner: lock, stack, dev server, Playwright, normalize, compare, visual; `--integrity` mode |
| `run-integrity.sh` | Data-integrity suite runner (`run-equivalence.sh <example> --integrity` for pothole, then community-center) |
| `integrity.spec.ts` | Data-integrity suite, pothole: UI input, `psql` checks, edit-page round trip |
| `integrity-series.spec.ts` | Data-integrity suite, community-center: series splits, `dtstart` in the series' zone; "this and following" deletes; series template values |
| `record-links.spec.ts` | Record linking by verified email, client-intake: sign-in and write-time links, the duplicate refusal, admin unlink and move (see "Record links") |
| `record-invitations.spec.ts` | Record invitations, client-intake: invite and register, create the account, import without inviting, Arabic, the profile updated email (see "Record invitations") |
| `playwright.config.ts` | `auth` setup project, then the `flows` project for `$E2E_EXAMPLE`, or the `integrity` project (that example's spec file); `record-links` runs alone |
| `flows/auth.setup.ts` | Real Keycloak UI login per role → `storageState`; captures the FK map, guided-form parents and role user ids into `raw/_*.json` |
| `flows/<example>.spec.ts` | Flows; one `test()` per flow, steps via `harness.step()` |
| `lib/harness.ts` | Fixtures: pinned context, recorder, `step`, `setup`, `api`, `registerIds` |
| `lib/recorder.mjs` | Passive recording and the quiet detection that ends a step |
| `lib/normalize.mjs` | Masking, canonicalization and collapse rules |
| `lib/compare.mjs` | Semantic and raw comparison, the step-addressed report, and approved-diff matching |
| `lib/visual.mjs` | Pixel comparison |
| `lib/files.mjs` | Deterministic PNG and PDF upload fixtures, generated at run time |
| `baselines/<example>/` | Committed normalized recordings, plus `meta.json` (base SHA, example and migrations tree hashes, harness version) |
