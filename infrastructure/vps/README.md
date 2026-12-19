# Civic OS VPS Deployment

Deploy Civic OS to a single VPS (DigitalOcean Droplet) with:
- **Caddy** reverse proxy with automatic HTTPS
- **docker-rollout** for zero-downtime deployments
- **Managed PostgreSQL** for database (external)

> **Note**: Production instance configs (SQL scripts, deployment docs, Keycloak realms) and operational `.env` files are managed in the private `deployments` repository.

## Architecture

```
Internet → Caddy (:80/:443)
              ├── {APP_DOMAIN}/          → Frontend (Angular)
              ├── {APP_DOMAIN}/_/api/    → PostgREST API
              ├── {APP_DOMAIN}/_/docs/   → Swagger UI
              └── (optional) api.{APP_DOMAIN}/webhooks/stripe → Payment Worker

Managed PostgreSQL (external) ← All services
```

All services are accessed through a single domain using path-based routing with the `/_/` prefix. The prefix prevents any overlap with Angular routes. Subdomain-based routing (`api.{APP_DOMAIN}`) is available for backward compatibility and Stripe webhooks.

## Prerequisites

1. **DigitalOcean Account** with:
   - API token (for doctl)
   - Managed PostgreSQL database
   - Spaces bucket (for file storage)

2. **Local Tools**:
   - [doctl](https://docs.digitalocean.com/reference/doctl/how-to/install/) - DigitalOcean CLI
   - SSH key pair

3. **DNS Access** to create A records

4. **Keycloak** realm configured (use shared instance at auth.civic-os.org or your own)

## Quick Start

### 1. Configure SSH Key

Edit `cloud-init.yaml` and replace the SSH key placeholder:

```yaml
ssh_authorized_keys:
  - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5... your-actual-key
```

### 2. Provision Droplet

```bash
# Authenticate doctl (one-time)
doctl auth init

# Create droplet
./provision.sh demo
```

This creates a `civic-os-demo` droplet with Docker and docker-rollout pre-installed.

### 3. Copy Files & Configure

```bash
# Get the droplet IP from provision.sh output
DROPLET_IP=xxx.xxx.xxx.xxx

# Copy deployment files (include conf.d/ if it has instance-specific config)
scp docker-compose.vps.yml Caddyfile deploy.sh .env.example \
    deploy@${DROPLET_IP}:/opt/civic-os/
scp -r conf.d deploy@${DROPLET_IP}:/opt/civic-os/

# SSH in and configure
ssh deploy@${DROPLET_IP}
cd /opt/civic-os
cp .env.example .env
nano .env  # Fill in your configuration
```

### 4. Deploy

```bash
# On the droplet
./deploy.sh

# Or with payment processing enabled
./deploy.sh --payments
```

### 5. Configure DNS

Create a single A record pointing to your droplet IP:

```bash
doctl compute domain records create {domain} \
  --record-type A --record-name {instance} \
  --record-data {DROPLET_IP} --record-ttl 300
```

For example, if your domain is `demo.civic-os.org` and instance is `pothole`:

```
pothole.demo.civic-os.org → 165.227.80.192
```

Caddy will automatically obtain an SSL certificate via Let's Encrypt.

**With Stripe webhooks**: If using payment processing, also create an `api.` subdomain record:

```bash
doctl compute domain records create {domain} \
  --record-type A --record-name api.{instance} \
  --record-data {DROPLET_IP} --record-ttl 300
```

> **Note**: If you have a wildcard DNS record (`*.domain`), Let's Encrypt may have issues with multi-perspective validation until the specific records propagate. Wait 5-10 minutes for DNS caches to update.

### Vanity Domains

To serve a Civic OS instance from a custom domain (e.g., `events.mottpark.org`), create a `.caddy` file in `conf.d/`:

```caddy
# conf.d/vanity-domain.caddy
events.mottpark.org {
    handle_path /_/api/* {
        reverse_proxy postgrest:3000
    }

    redir /_/docs /_/docs/ 308
    handle_path /_/docs/* {
        reverse_proxy swagger-ui:8080
    }

    handle {
        reverse_proxy frontend:80
    }
}
```

Then set `VANITY_DOMAIN` in `.env` to redirect browser traffic from the infrastructure domain to the vanity domain:

```bash
VANITY_DOMAIN=events.mottpark.org
SITE_URL=https://events.mottpark.org
```

The vanity domain's DNS must have a CNAME (or A record) pointing to the droplet. Caddy auto-provisions a Let's Encrypt cert for it.

### 6. Configure S3 CORS (required for file uploads)

File uploads use presigned URLs — the browser PUTs files directly to S3/Spaces — and the static-assets cropper reads images into a canvas. Without CORS, the browser blocks these requests.

In DigitalOcean console → Spaces → your bucket → Settings → CORS Configuration:

| Origin | Allowed Methods | Allowed Headers | Max Age |
|--------|----------------|-----------------|---------|
| `https://{APP_DOMAIN}` | `GET, PUT, HEAD` | `*` | `3600` |

If using a vanity domain, add that origin too. If multiple instances share a bucket, include all origins in one CORS config (S3 replaces, not appends).

### 7. Verify signed file URLs (v0.88.0)

Files are private: the database signs every upload and file URL with the S3 key pair the consolidated worker publishes at startup, and only static assets are `public-read`. `S3_PUBLIC_ENDPOINT` must be the region endpoint (`https://nyc3.digitaloceanspaces.com`), not the bucket's own host name: URLs are path-style (`{endpoint}/{bucket}/{key}`).

**Requirements:**
- The S3 credentials must have `s3:PutObjectAcl` (static assets, `privatize-acls`) — a Spaces key that is not read-only.

**Verify:**
1. `docker compose logs consolidated-worker | grep S3Config` shows `published s3 config`.
2. `/admin/config` → File storage shows all five values as Set.
3. Upload an image through the app: it displays, and the request to the Space carries `X-Amz-Signature`. The same URL without its query string returns 403:

```bash
curl -s -o /dev/null -w "%{http_code}" "https://nyc3.digitaloceanspaces.com/{BUCKET}/{path-to-uploaded-file}"   # 403
```

**After upgrading an existing instance**, make the objects it uploaded before v0.88.0 private. The command walks this instance's own file records, so other instances sharing the bucket are not touched:

```bash
docker compose run --rm --no-deps consolidated-worker /app/consolidated-worker privatize-acls --dry-run
docker compose run --rm --no-deps consolidated-worker /app/consolidated-worker privatize-acls
```

Do **not** set ACLs across the whole bucket (`list-objects` loops): on a bucket several instances share, that would change every instance's objects. See `docs/deployment/PRODUCTION.md` (Upgrading to v0.88.0) for rollback and key rotation.

### 8. Configure Keycloak Realm Email (required for welcome emails and password resets)

Keycloak uses its own SMTP config for all user-facing emails (welcome, password reset, verify email) — this is **separate** from the worker's `SMTP_*` env vars.

In Keycloak admin → your realm → **Realm Settings → Email** tab:
- From / From Display Name matching your app
- SMTP Host, Port, StartTLS, and credentials (can reuse the same SES credentials from `.env`)

Without this, users are created in Keycloak successfully but never receive these emails.

### 9. Configure Database Firewall

DigitalOcean Managed PostgreSQL blocks all connections by default. You must add the VPS IP to the trusted sources:

```bash
# Find your database cluster ID
doctl databases list

# Add VPS IP to firewall (replace {DB_ID} and {DROPLET_IP})
doctl databases firewalls append {DB_ID} --rule ip_addr:{DROPLET_IP}

# Verify the rule was added
doctl databases firewalls list {DB_ID}
```

**Example**:
```bash
doctl databases firewalls append 00888968-a952-430c-9895-1d263de733c2 --rule ip_addr:165.227.80.192
```

### 10. Create MCP Read-Only Role (optional, for Claude Code / AI tooling)

To allow MCP database servers (e.g., `@anthropic/postgres-mcp`) to query the database safely, create a read-only role:

```sql
-- Create the role with a strong password
CREATE ROLE civic_os_mcp_readonly WITH LOGIN PASSWORD 'your-secure-password';

-- Grant read access to all existing tables in metadata and public schemas
GRANT USAGE ON SCHEMA metadata TO civic_os_mcp_readonly;
GRANT SELECT ON ALL TABLES IN SCHEMA metadata TO civic_os_mcp_readonly;
GRANT USAGE ON SCHEMA public TO civic_os_mcp_readonly;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO civic_os_mcp_readonly;

-- Auto-grant read access to future tables
ALTER DEFAULT PRIVILEGES IN SCHEMA metadata GRANT SELECT TO civic_os_mcp_readonly;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT TO civic_os_mcp_readonly;
```

Use this role's connection string in your MCP server configuration. The role has **read-only** access — it cannot insert, update, or delete data.

Read-only grants do not stop a login role from creating temporary tables, which is enough to exploit CVE-2026-6460: PostgreSQL grants `TEMPORARY` on every database to `PUBLIC`. Since v0.91.0 the migrations revoke it on the Civic OS database. As a superuser, revoke it on the other databases the role can connect to (the v0.91.0 deploy prints a notice naming them), and never grant `TEMPORARY` to this role:

```sql
REVOKE TEMPORARY ON DATABASE postgres FROM PUBLIC;   -- add each other database the notice names
```

See `docs/notes/CVE_2026_6460_RESPONSE.md`.

> **Note**: `ALTER DEFAULT PRIVILEGES` applies to tables created by the role that runs it (usually `postgres`). If tables are created by a different role, you may need to re-run the `GRANT SELECT ON ALL TABLES` statements after schema changes.

## Files

| File | Purpose |
|------|---------|
| `docker-compose.vps.yml` | Service definitions (docker-rollout compatible) |
| `Caddyfile` | Reverse proxy with path-based routing |
| `conf.d/` | Per-instance Caddy config (vanity domains, etc.) |
| `deploy.sh` | Zero-downtime deployment script |
| `provision.sh` | Droplet creation via doctl |
| `cloud-init.yaml` | Droplet provisioning (Docker, firewall, etc.) |
| `.env.example` | Environment variable template |

## Updating

To deploy a new version:

```bash
ssh deploy@${DROPLET_IP}
cd /opt/civic-os

# Update VERSION in .env if needed
nano .env

# Deploy with zero-downtime rollout
./deploy.sh
```

## Costs

| Component | Monthly Cost |
|-----------|-------------|
| Droplet (s-1vcpu-2gb) | $12 |
| Managed PostgreSQL (basic) | $15 |
| Spaces (first 250GB) | $5 |
| **Total** | **~$32/mo** |

Note: Droplet backups are optional since services are stateless. All data lives in managed PostgreSQL and Spaces.

## Troubleshooting

### Check Service Health

```bash
docker compose -f docker-compose.vps.yml ps
```

### View Logs

```bash
# All services
docker compose -f docker-compose.vps.yml logs -f

# Specific service
docker compose -f docker-compose.vps.yml logs -f frontend
```

### SSL Certificate Issues

Caddy automatically handles SSL. If certificates aren't working:

1. Verify DNS records are pointing to the droplet
2. Check Caddy logs: `docker compose -f docker-compose.vps.yml logs caddy`
3. Ensure ports 80 and 443 are open: `sudo ufw status`

### Database Connection Issues

1. Verify managed PostgreSQL allows connections from droplet IP
2. Check connection string in `.env`
3. Test with: `docker compose -f docker-compose.vps.yml run --rm migrations`

### docker-rollout Not Working

```bash
# Verify docker-rollout plugin is installed
docker rollout --help

# If missing, install it as a Docker CLI plugin
mkdir -p ~/.docker/cli-plugins
curl -sL https://raw.githubusercontent.com/wowu/docker-rollout/main/docker-rollout \
    -o ~/.docker/cli-plugins/docker-rollout
chmod +x ~/.docker/cli-plugins/docker-rollout
```

### Bundled PostgreSQL: Role Creation Before Migrations

When bundling PostgreSQL in the Docker Compose (instead of using managed PostgreSQL), the `authenticator`, `web_anon`, and `authenticated` database roles must be created **before** running migrations. The baseline migration GRANTs to these roles, and will fail if they don't exist:

```bash
docker compose exec postgres psql -U postgres -d <dbname> -c "
  CREATE ROLE web_anon NOLOGIN;
  CREATE ROLE authenticated NOLOGIN;
  CREATE ROLE authenticator NOINHERIT LOGIN PASSWORD '<password>';
  GRANT web_anon TO authenticator;
  GRANT authenticated TO authenticator;"
```

Then run migrations, then apply instance-specific SQL scripts (tables, permissions, metadata).

### SSH Multiplexing (Recommended)

Deploying via repeated `ssh host 'command'` calls can trigger fail2ban's brute force detection. Configure SSH multiplexing in `~/.ssh/config` to reuse a single connection:

```
Host my-instance
  HostName <droplet-ip>
  User deploy
  ControlMaster auto
  ControlPath ~/.ssh/sockets/%r@%h-%p
  ControlPersist 30m
```

Create the sockets directory: `mkdir -p ~/.ssh/sockets`

### PostgREST JWKS Auto-Fetch

The Civic OS PostgREST image includes an entrypoint script that automatically fetches the JWKS from Keycloak on startup using `KEYCLOAK_URL` and `KEYCLOAK_REALM` environment variables. No volume mount or manual `curl` step is needed — the JWKS is re-fetched on every container restart, which handles Keycloak key rotation automatically.

## Security Notes

- **Firewall**: UFW is configured to allow only ports 22, 80, 443
- **fail2ban**: Enabled for SSH protection
- **SSL**: Automatic via Caddy/Let's Encrypt
- **Secrets**: Stored in `.env` file (not in git)
- **Database**: Uses SSL (`sslmode=require`) for managed PostgreSQL

## Scaling

This setup is designed for single-instance deployments. For scaling:

- **Vertical**: Upgrade droplet size (e.g., s-2vcpu-4gb)
- **Database**: Upgrade managed PostgreSQL tier
- **Multiple instances**: Deploy separate droplets per customer (not multi-tenant)

For true horizontal scaling, consider migrating to Kubernetes.
