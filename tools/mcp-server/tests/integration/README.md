# MCP Server Full-Stack Integration Tests

Tests the MCP server against a real PostgreSQL + PostgREST + Keycloak environment using the pothole example schema.

## What's Tested

1. **Keycloak OAuth** — Direct Access Grant to obtain a JWT
2. **JWKS sync** — Keycloak signs JWTs, PostgREST verifies them
3. **Schema cache** — Initializes from real `schema_entities` / `schema_properties` views
4. **list_entities** — Returns pothole example entities
5. **describe_entity** — Resolves display names, shows properties
6. **list_records** — Queries records via PostgREST with FK embedding
7. **search** — Full-text search execution
8. **create_record + get_record** — Write path, then read back the created record
9. **update_record** — Last-write-wins update of the created record
10. **Anonymous access** — web_anon role behavior
11. **HTTP transport** — health, CORS, OAuth discovery, multi-role tool calls
12. **SDK divergence ledger regressions** — mixed-case entity names, empty column lists, User filters by UUID, status-gated actions on embedded Status values, transitions via RPC, strict equality and number-only ordering in conditions, refusing actions on records that cannot be loaded, malformed conditions, empty-result totals, FK names containing `%`/`*`
13. **Derived roles** (v0.101.0, `mcp-derived-role-tests.mjs`) — a profile record given and taken away mid-session changes the session's permissions
14. **Permission cache** (v0.101.1, `mcp-permission-cache-tests.mjs`) — a grant revoked and given back mid-session reaches the next tool call of a session whose user holds the role, while another user's session fetches no schema

`fixtures/derived-role-fixtures.sql` creates the test-only profile extension `mcp_client_profile` whose linked row gives the derived role `mcp_client` (read and update on the table); both scripts use it.

`fixtures/ledger-fixtures.sql` adds test-only entity actions on `Issue` and `Tag` (data only, no DDL); `run-tests.sh` applies it through `psql` in the `mcp_test_postgres` container before the tool tests.

## Running Locally

```bash
# Start the test stack (PostgREST auto-fetches JWKS from Keycloak)
docker compose -f docker-compose.test.yml up -d --build

# Wait for Keycloak to be ready (can take 60-90s on first run)
# Then run tests
./run-tests.sh
```

## Running in CI

```bash
./run-tests.sh --ci
```

The `--ci` flag starts the docker-compose stack, runs tests, and tears everything down automatically.

If host port 25432 is already taken (another Civic OS stack), move the test Postgres with `MCP_TEST_PG_PORT=35432 ./run-tests.sh --ci`; the tests never connect to that port directly.

## Teardown

```bash
docker compose -f docker-compose.test.yml down -v
```
