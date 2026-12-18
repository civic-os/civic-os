# Civic OS - Production Deployment Guide

This guide covers deploying Civic OS to production environments using Docker containers.

**Audience**: DevOps engineers, system administrators, and deployment engineers setting up Civic OS in production.

**Related Documentation**:
- `docs/INTEGRATOR_GUIDE.md` - Metadata configuration, database patterns, and system administration
- `CLAUDE.md` - Developer quick-reference for building applications
- `docs/AUTHENTICATION.md` - Keycloak setup and RBAC configuration

**License**: This project is licensed under the GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later). Copyright (C) 2023-2026 Civic OS, L3C. See the LICENSE file for full terms.

---

## Table of Contents

1. [Overview](#overview)
2. [Prerequisites](#prerequisites)
3. [Deployment Architecture](#deployment-architecture)
4. [Environment Configuration](#environment-configuration)
5. [Docker Compose Deployment](#docker-compose-deployment)
6. [Kubernetes Deployment](#kubernetes-deployment)
7. [Database Migrations](#database-migrations)
8. [SSL/TLS Configuration](#ssltls-configuration)
9. [Database Backups](#database-backups)
10. [Monitoring & Logging](#monitoring--logging)
11. [Security Best Practices](#security-best-practices)
12. [Troubleshooting](#troubleshooting)

---

## Overview

Civic OS uses a containerized architecture with five main components:

1. **Frontend** - Angular SPA served by nginx
2. **PostgREST** - REST API layer with JWT authentication
3. **Migrations** - Sqitch-based database schema migrations (runs before PostgREST)
4. **PostgreSQL** - Database with PostGIS extensions
5. **Consolidated Worker** - Go microservice combining:
   - S3 settings published for in-database URL signing (v0.88.0), thumbnails
   - Thumbnail generation for images and PDFs
   - File reconcile: moves files staged on Create pages to their record's folder and deletes unreferenced ones (v0.87.0)
   - Email/SMS notification delivery
   - Stripe payment processing with HTTP webhook endpoint (port 8080, optional — requires `STRIPE_API_KEY` and `STRIPE_WEBHOOK_SECRET`)
   - User provisioning via Keycloak service account

All components are configured via environment variables, enabling the same container images to run across dev, staging, and production environments.

**Version Compatibility**: The migrations container version MUST match the frontend/postgrest versions to ensure schema compatibility with the application.

---

## Prerequisites

### Required
- **Docker** 20.10+ with Docker Compose
- **PostgreSQL** database (or use provided container)
- **Keycloak** instance for authentication
- **Domain name** with DNS configured
- **SSL/TLS certificates** (Let's Encrypt recommended)

### Recommended
- **Reverse proxy** (nginx, Traefik, or Caddy)
- **Container orchestration** (Kubernetes, Docker Swarm)
- **Monitoring stack** (Prometheus + Grafana)
- **Backup solution** (pg_dump automated backups)

### Database Setup

Before deploying Civic OS, the PostgreSQL database must have the `authenticator` role:

```bash
# Connect to your database
psql postgres://superuser:password@db.example.com:5432/postgres

# Create the authenticator role (required once per cluster)
DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticator') THEN
    CREATE ROLE authenticator NOINHERIT LOGIN PASSWORD 'your-secure-password';
  END IF;
END $$;

# Grant connection to your application database
GRANT CONNECT ON DATABASE civic_os_prod TO authenticator;
```

**Security Best Practices:**
- Generate strong password: `openssl rand -base64 32`
- Store password in secrets manager (AWS Secrets Manager, HashiCorp Vault, etc.)
- Use connection pooling (PgBouncer) in production
- The `web_anon` and `authenticated` roles are created automatically by migrations

**Multi-Tenant Note:** If running multiple Civic OS instances on the same PostgreSQL cluster, the `authenticator`, `web_anon`, and `authenticated` roles are shared. Create the authenticator role once, then run migrations for each database/schema.

---

## Deployment Architecture

### Basic Architecture (Docker Compose)

```
┌─────────────────────────────────────┐
│  Internet / Stripe Webhooks         │
└──────────────┬──────────────────────┘
               │
         ┌─────▼─────┐
         │  nginx    │  (Reverse Proxy + SSL)
         │  Port 443 │
         └─────┬─────┘
               │
      ┌────────┴────────────────┐
      │                 │       │
┌─────▼─────┐    ┌─────▼─────┐ │
│ Frontend  │    │ PostgREST │ │
│ Port 80   │    │ Port 3000 │ │
└───────────┘    └─────┬─────┘ │
                       │       │
                ┌──────▼───────▼──────┐
                │ PostgreSQL          │
                │ Port 5432           │
                └──────┬──────────────┘
                       │
                      │
        ┌─────▼──────────┐
        │Consolidated    │
        │Worker (Go)     │
        │Port 8080       │
        │(webhooks)      │
        └────────────────┘
```
**Note**: Payment webhook endpoint on the consolidated worker is optional and only active when Stripe credentials are configured.

### High-Availability Architecture (Kubernetes)

```
┌────────────────────────────────────────┐
│  Load Balancer (Ingress)              │
│  SSL Termination                       │
└────────────┬───────────────────────────┘
             │
    ┌────────┴────────────────┐
    │         │                │
┌───▼────┐  ┌▼────────┐
│Frontend│  │PostgREST│
│ (3x)   │  │  (3x)   │
└────────┘  └────┬────┘
                 │
          ┌──────▼──────────────┐
          │ PostgreSQL          │
          │ (StatefulSet + PVC) │
          └──────┬──────────────┘
                 │
          ┌──────▼──────────┐
          │Consolidated     │
          │Worker (3x)      │
          │(+ webhook HTTP) │
          └─────────────────┘
```
**Note**: Payment webhook endpoint on consolidated worker is optional and only active when Stripe credentials are configured.

---

## Environment Configuration

### Required Environment Variables

Create a `.env` file with the following configuration:

```bash
# ======================================
# Database Configuration
# ======================================
POSTGRES_DB=civic_os_prod
POSTGRES_PASSWORD=CHANGEME_SECURE_PASSWORD_HERE
POSTGRES_PORT=5432

# ======================================
# PostgREST Configuration
# ======================================
POSTGREST_PORT=3000
POSTGREST_PUBLIC_URL=https://api.yourdomain.com
POSTGREST_LOG_LEVEL=warn

# ======================================
# Keycloak Configuration
# ======================================
KEYCLOAK_URL=https://auth.yourdomain.com
KEYCLOAK_REALM=production
KEYCLOAK_CLIENT_ID=civic-os-prod

# ======================================
# Frontend Configuration
# ======================================
FRONTEND_PORT=80
FRONTEND_POSTGREST_URL=https://api.yourdomain.com/
SWAGGER_URL=https://api.yourdomain.com:8080  # Swagger UI for API docs link in About modal

# Tier 2 values (v0.79.0+): SMS_CONFIGURED, DEFAULT_THEME, APP_TITLE,
# DEFAULT_LOCALE, SUPPORTED_LOCALES, MAP_DEFAULT_*, MATOMO_ENABLED and
# STRIPE_PUBLISHABLE_KEY are fallbacks. An admin can override each one at
# /admin/config (stored in metadata.instance_config), and the stored value wins.
# Pass the same variables to the migrations service: after each deploy it
# copies them into the database, into empty rows only, so an admin's edit is
# never overwritten. See docs/INTEGRATOR_GUIDE.md (Instance Configuration).

# SMS UI Configuration (Optional, v0.35.0+)
# Set to true if SMS notifications are enabled on the consolidated-worker
# When false, the SMS preferences section is hidden in the Settings modal
SMS_CONFIGURED=false

# Theme Configuration (Optional)
# Sets the default DaisyUI color theme for new users (before they pick their own).
# Users can always change via Settings > Colors. All 35 DaisyUI 5 themes available.
# See docker/README.md for the full list of light and dark theme names.
DEFAULT_THEME=corporate

# Application Branding (Optional)
# APP_TITLE sets the name shown in the browser tab, navbar, and modals.
# FAVICON_URL overrides the built-in favicon (leave empty to use default).
APP_TITLE=Civic OS
FAVICON_URL=

# Locale Configuration (Optional, v0.62.0+)
# DEFAULT_LOCALE sets the initial language for new users (before they choose their own).
# SUPPORTED_LOCALES is a comma-separated list of locale codes (e.g., en,es).
# When only one locale is listed, the Language tab in Settings and the
# Translation Administration page are hidden automatically.
DEFAULT_LOCALE=en
SUPPORTED_LOCALES=en

# Map Configuration (Optional)
MAP_DEFAULT_LAT=43.0125
MAP_DEFAULT_LNG=-83.6875
MAP_DEFAULT_ZOOM=13

# ======================================
# S3 / File Storage Configuration
# (Required for v0.10.0+ file upload features)
# ======================================
# Browser-facing S3 endpoint, path-style: the base of every upload and file URL the database signs
# (v0.88.0: the consolidated worker publishes it with the key pair at startup)
S3_PUBLIC_ENDPOINT=https://s3.yourdomain.com
S3_BUCKET=civic-os-files-prod

# AWS SDK configuration (for consolidated-worker microservice)
S3_ACCESS_KEY_ID=your-access-key
S3_SECRET_ACCESS_KEY=your-secret-key
S3_REGION=us-east-1
S3_ENDPOINT=  # Leave empty for real AWS S3, set for S3-compatible storage such as RustFS, MinIO or DigitalOcean Spaces

# Thumbnail Worker Configuration
THUMBNAIL_MAX_WORKERS=5  # Concurrent workers (tune based on CPU/memory)
# Tuning: Low memory (512Mi)=2-3, Medium (1Gi)=5-7, High (2Gi)=10-12

# File Reconcile (v0.87.0): claims files staged on Create pages for their records, deletes
# unreferenced staged files after the TTL. Needs s3:DeleteObject in the worker's IAM policy.
FILE_RECONCILE_INTERVAL=5m  # Go duration; 0 disables
FILE_ORPHAN_TTL=168h        # at least 1h

# Recurring series (v0.89.0): bounded series expand to their end (capped), open-ended ones
# on a rolling horizon; the sweep queues missing future dates of active series.
RECURRING_SERIES_HORIZON_DAYS=180
RECURRING_SERIES_MAX_DAYS=730
RECURRING_SWEEP_INTERVAL=6h  # Go duration; 0 disables

# ======================================
# Notification Configuration
# (Required for v0.11.0+ notification features)
# ======================================
SITE_URL=https://app.yourdomain.com  # Public URL for notification email links
SMTP_HOST=email-smtp.us-east-1.amazonaws.com  # AWS SES or your SMTP provider
SMTP_PORT=587
SMTP_USERNAME=your-ses-smtp-username
SMTP_PASSWORD=your-ses-smtp-password
SMTP_FROM=notifications@yourdomain.com  # Must be verified with your SMTP provider
NOTIFICATION_TIMEZONE=America/New_York  # Optional, default: UTC

# ======================================
# SMS Configuration (Optional, v0.35.0+)
# Required only if using SMS notification channel via Telnyx
# ======================================
SMS_ENABLED=false                        # Set to true to activate SMS delivery
SMS_FAKE_MODE=false                      # Set to true for dev mode (logs to stdout instead of sending)
TELNYX_API_KEY=KEY...                    # From https://portal.telnyx.com
TELNYX_FROM_NUMBER=+18005551234          # Your Telnyx origination number (E.164 format, toll-free recommended)

# ======================================
# Payment Worker Configuration (Optional)
# Required only if using payment processing features
# ======================================
# Stripe API credentials (get from https://dashboard.stripe.com/apikeys)
STRIPE_API_KEY=sk_live_your_secret_key  # CRITICAL: Use live keys in production
STRIPE_WEBHOOK_SECRET=whsec_your_webhook_secret  # From Stripe webhook configuration

# Payment processing configuration
PAYMENT_CURRENCY=USD  # Default: USD
PAYMENT_INSTANCE_KEY=your-instance  # v0.81.4+: sent as civic_os_instance metadata on Stripe objects; short, stable, never renamed
# SITE_URL (Notification Configuration above) also reaches the payment worker (v0.81.4+): the base of
# civic_os_record_url, the paid record's link on Stripe objects; the key is omitted when unset
PAYMENT_WORKER_COUNT=1  # River workers for payment intent creation
PAYMENT_WORKER_DB_MAX_CONNS=4  # Database connection pool size

# Webhook HTTP server configuration
WEBHOOK_PORT=8080  # Internal port for Stripe webhook callbacks

# Processing fee configuration (v0.21.0+, optional)
# Enable to transparently pass credit card fees to customers
# Formula: total = base + (base * percent/100) + flat_cents/100
PROCESSING_FEE_ENABLED=false  # Set to true to enable fee pass-through
PROCESSING_FEE_PERCENT=2.9    # Percentage fee (e.g., 2.9 for 2.9%)
PROCESSING_FEE_FLAT_CENTS=30  # Flat fee in cents (e.g., 30 for $0.30)
PROCESSING_FEE_REFUNDABLE=false  # false = fee kept on refund, true = fee refundable

# ======================================
# Keycloak Service Account (v0.31.0+)
# Required for user provisioning and role sync features
# ======================================
KEYCLOAK_SERVICE_ACCOUNT_CLIENT_ID=civic-os-service-account
KEYCLOAK_SERVICE_ACCOUNT_CLIENT_SECRET=CHANGEME_SERVICE_SECRET  # From Keycloak client credentials

# ======================================
# Container Registry
# ======================================
GITHUB_ORG=your-github-org
VERSION=0.15.0  # Pin to specific version for stability
```

### Security Considerations

**CRITICAL**: Change these before production deployment:
- `POSTGRES_PASSWORD` - Use a strong, randomly generated password (32+ characters)
- `KEYCLOAK_CLIENT_ID` - Create a production-specific client
- `KEYCLOAK_REALM` - Use a dedicated production realm

**Generate secure passwords:**
```bash
# Generate 32-character random password
openssl rand -base64 32
```

---

## Docker Compose Deployment

> **Version Note:** Examples in this guide use placeholder versions (e.g., `v0.X.0`). Replace with the [latest release version](https://github.com/civic-os/civic-os-frontend/releases) or use `latest` tag for non-production environments.

### Step 1: Prepare Environment

```bash
# Clone repository
git clone https://github.com/your-org/civic-os-frontend.git
cd civic-os-frontend

# Create production environment file
cp .env.example .env
nano .env  # Edit with production values
```

### Step 2: Initialize Database

```bash
# Create init-scripts directory for your schema
mkdir -p production/init-scripts

# Copy core Civic OS scripts
cp -r postgres production/

# Add your application schema
cp your-schema.sql production/init-scripts/01_schema.sql
cp your-permissions.sql production/init-scripts/02_permissions.sql
```

### Step 3: Pull Container Images

```bash
# Pull specific version (recommended for production)
docker pull ghcr.io/civic-os/frontend:latest
docker pull ghcr.io/civic-os/postgrest:latest

# Or build locally
docker build -t civic-os-frontend:latest -f docker/frontend/Dockerfile .
docker build -t civic-os-postgrest:latest -f docker/postgrest/Dockerfile .
```

### Step 4: Start Services

```bash
# Start all services
docker-compose -f docker-compose.prod.yml up -d

# Check logs
docker-compose -f docker-compose.prod.yml logs -f

# Verify health
curl http://localhost/health  # Frontend
curl http://localhost:3000/   # PostgREST
```

### Step 5: Configure Reverse Proxy

See [SSL/TLS Configuration](#ssltls-configuration) below.

---

## Kubernetes Deployment

### Prerequisites

- Kubernetes cluster (1.25+)
- kubectl configured
- Persistent storage class
- Ingress controller (nginx-ingress recommended)
- cert-manager for SSL certificates

### Step 1: Create Namespace

```bash
kubectl create namespace civic-os-prod
```

### Step 2: Create ConfigMap

**configmap.yaml:**
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: civic-os-config
  namespace: civic-os-prod
data:
  POSTGREST_URL: "https://api.yourdomain.com/"
  SWAGGER_URL: "https://api.yourdomain.com:8080"
  KEYCLOAK_URL: "https://auth.yourdomain.com"
  KEYCLOAK_REALM: "production"
  KEYCLOAK_CLIENT_ID: "civic-os-prod"
  MAP_DEFAULT_LAT: "43.0125"
  MAP_DEFAULT_LNG: "-83.6875"
  MAP_DEFAULT_ZOOM: "13"
  S3_ENDPOINT: "https://s3.yourdomain.com"
  S3_BUCKET: "civic-os-files-prod"
  SMS_CONFIGURED: "false"
  DEFAULT_THEME: "corporate"
```

### Step 3: Create Secrets

```bash
# Create database password secret
kubectl create secret generic postgres-credentials \
  --from-literal=password='YOUR_SECURE_PASSWORD' \
  -n civic-os-prod

# Create Stripe credentials (only if using payment processing)
kubectl create secret generic stripe-credentials \
  --from-literal=api-key='sk_live_YOUR_STRIPE_SECRET_KEY' \
  --from-literal=webhook-secret='whsec_YOUR_WEBHOOK_SECRET' \
  -n civic-os-prod
```

### Step 4: Deploy PostgreSQL

**postgres-statefulset.yaml:**
```yaml
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: postgres
  namespace: civic-os-prod
spec:
  serviceName: postgres
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
      - name: postgres
        image: postgis/postgis:17-3.7-alpine
        env:
        - name: POSTGRES_DB
          value: civic_os_prod
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: postgres-credentials
              key: password
        ports:
        - containerPort: 5432
        volumeMounts:
        - name: postgres-storage
          mountPath: /var/lib/postgresql/data
  volumeClaimTemplates:
  - metadata:
      name: postgres-storage
    spec:
      accessModes: ["ReadWriteOnce"]
      resources:
        requests:
          storage: 50Gi  # Adjust based on needs
```

### Step 5: Deploy PostgREST

**postgrest-deployment.yaml:**
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: postgrest
  namespace: civic-os-prod
spec:
  replicas: 3
  selector:
    matchLabels:
      app: postgrest
  template:
    metadata:
      labels:
        app: postgrest
    spec:
      containers:
      - name: postgrest
        image: ghcr.io/civic-os/postgrest:latest  # Pin to specific version for reproducible builds
        env:
        - name: PGRST_DB_URI
          value: postgres://authenticator:$(POSTGRES_PASSWORD)@postgres:5432/civic_os_prod
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: postgres-credentials
              key: password
        - name: KEYCLOAK_URL
          valueFrom:
            configMapKeyRef:
              name: civic-os-config
              key: KEYCLOAK_URL
        - name: KEYCLOAK_REALM
          valueFrom:
            configMapKeyRef:
              name: civic-os-config
              key: KEYCLOAK_REALM
        ports:
        - containerPort: 3000
```

### Step 6: Deploy Frontend

**frontend-deployment.yaml:**
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: civic-os-prod
spec:
  replicas: 3
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      containers:
      - name: frontend
        image: ghcr.io/civic-os/frontend:latest  # Pin to specific version for reproducible builds
        envFrom:
        - configMapRef:
            name: civic-os-config
        ports:
        - containerPort: 80
```

### Step 7: Deploy Consolidated Worker

The consolidated worker handles file storage (thumbnails, file reconcile, publishing the S3 settings the database signs URLs with), notifications, user provisioning, and optionally payment processing. If using payments, add the Stripe environment variables below.

**consolidated-worker-deployment.yaml:**
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: consolidated-worker
  namespace: civic-os-prod
spec:
  replicas: 2  # For high availability
  selector:
    matchLabels:
      app: consolidated-worker
      component: consolidated-worker
  template:
    metadata:
      labels:
        app: consolidated-worker
        component: consolidated-worker
    spec:
      containers:
      - name: consolidated-worker
        image: ghcr.io/civic-os/consolidated-worker:latest  # Pin to specific version for reproducible builds
        env:
        # Database Configuration
        - name: DATABASE_URL
          value: postgres://postgres:$(POSTGRES_PASSWORD)@postgres:5432/civic_os_prod
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: postgres-credentials
              key: password
        - name: DB_MAX_CONNS
          value: "4"
        - name: DB_MIN_CONNS
          value: "1"

        # S3 / File Storage Configuration
        - name: S3_BUCKET
          valueFrom:
            configMapKeyRef:
              name: civic-os-config
              key: S3_BUCKET
        - name: S3_REGION
          value: "us-east-1"

        # Notification Configuration
        - name: SMTP_HOST
          value: "email-smtp.us-east-1.amazonaws.com"
        - name: SMTP_PORT
          value: "587"

        # Stripe Configuration (OPTIONAL — omit if not using payments)
        - name: STRIPE_API_KEY
          valueFrom:
            secretKeyRef:
              name: stripe-credentials
              key: api-key
              optional: true
        - name: STRIPE_WEBHOOK_SECRET
          valueFrom:
            secretKeyRef:
              name: stripe-credentials
              key: webhook-secret
              optional: true

        # Worker Configuration
        - name: PAYMENT_CURRENCY
          value: "USD"
        - name: RIVER_WORKER_COUNT
          value: "1"
        - name: WEBHOOK_PORT
          value: "8080"
        - name: THUMBNAIL_MAX_WORKERS
          value: "4"

        ports:
        - name: webhook
          containerPort: 8080
          protocol: TCP

        # Resource limits (tune based on traffic — see Performance section)
        resources:
          requests:
            cpu: 500m
            memory: 768Mi
          limits:
            cpu: 2000m
            memory: 1536Mi

        # Health checks
        livenessProbe:
          httpGet:
            path: /health
            port: webhook
          initialDelaySeconds: 10
          periodSeconds: 30
        readinessProbe:
          httpGet:
            path: /health
            port: webhook
          initialDelaySeconds: 5
          periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: consolidated-worker
  namespace: civic-os-prod
spec:
  selector:
    app: consolidated-worker
  ports:
  - name: webhook
    port: 8080
    targetPort: webhook
    protocol: TCP
  type: ClusterIP
```

**Apply consolidated worker:**
```bash
kubectl apply -f consolidated-worker-deployment.yaml
```

### Step 8: Create Ingress

**ingress.yaml:**
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: civic-os-ingress
  namespace: civic-os-prod
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod
    nginx.ingress.kubernetes.io/ssl-redirect: "true"
    # Increase body size limit for webhook payloads (default 1m)
    nginx.ingress.kubernetes.io/proxy-body-size: "1m"
spec:
  tls:
  - hosts:
    - app.yourdomain.com
    - api.yourdomain.com
    secretName: civic-os-tls
  rules:
  - host: app.yourdomain.com
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: frontend
            port:
              number: 80
  - host: api.yourdomain.com
    http:
      paths:
      # Stripe webhook endpoint (must be BEFORE /rpc catch-all)
      - path: /webhooks/stripe
        pathType: Exact
        backend:
          service:
            name: consolidated-worker
            port:
              number: 8080
      # PostgREST API (all other requests)
      - path: /
        pathType: Prefix
        backend:
          service:
            name: postgrest
            port:
              number: 3000
```

**SECURITY NOTE**: The webhook endpoint is publicly accessible (required for Stripe to deliver events). Security is enforced through:
1. **Signature verification** - Only requests with valid HMAC signatures are processed
2. **TLS termination** - Ingress enforces HTTPS (Stripe requires TLS 1.2+)
3. **Request size limits** - 1MB max payload size prevents abuse
4. **Idempotency protection** - Duplicate events are rejected at database level

### Apply Manifests

```bash
kubectl apply -f configmap.yaml
kubectl apply -f postgres-statefulset.yaml
kubectl apply -f postgrest-deployment.yaml
kubectl apply -f frontend-deployment.yaml
kubectl apply -f consolidated-worker-deployment.yaml
kubectl apply -f ingress.yaml
```

### Stripe Webhook Configuration (Production)

After deploying the consolidated-worker service with Stripe credentials, configure Stripe to send webhooks to your production endpoint:

**Step 1: Create Webhook Endpoint in Stripe Dashboard**
1. Go to https://dashboard.stripe.com/webhooks
2. Click "Add endpoint"
3. Enter URL: `https://api.yourdomain.com/webhooks/stripe`
4. Select events to listen for:
   - `payment_intent.succeeded`
   - `payment_intent.payment_failed`
   - `payment_intent.canceled`
5. Click "Add endpoint"

**Step 2: Update Webhook Secret**

Stripe will generate a webhook signing secret (starts with `whsec_`). Update your Kubernetes secret:

```bash
# Update webhook secret with production value
kubectl create secret generic stripe-credentials \
  --from-literal=api-key='sk_live_YOUR_STRIPE_SECRET_KEY' \
  --from-literal=webhook-secret='whsec_YOUR_PRODUCTION_WEBHOOK_SECRET' \
  --dry-run=client -o yaml | kubectl apply -n civic-os-prod -f -

# Restart consolidated-worker to pick up new secret
kubectl rollout restart deployment/consolidated-worker -n civic-os-prod
```

**Step 3: Test Webhook Delivery**

After deployment, use Stripe Dashboard to send a test webhook:
1. Go to your webhook endpoint in Stripe Dashboard
2. Click "Send test webhook"
3. Select `payment_intent.succeeded`
4. Check consolidated-worker logs: `kubectl logs -l app=consolidated-worker -n civic-os-prod`
5. Verify 200 OK response in Stripe Dashboard

---

## Database Migrations

Civic OS uses **Sqitch** for database schema migrations. The migration system ensures safe, versioned schema upgrades across environments.

### Migration Container

The migrations container (`ghcr.io/civic-os/migrations`) is automatically run as an init container before PostgREST starts. It applies all pending migrations and verifies the schema.

**Critical**: Migration container version MUST match frontend/postgrest versions:
```yaml
services:
  migrations:
    image: ghcr.io/civic-os/migrations:latest  # or pin to specific version
  postgrest:
    image: ghcr.io/civic-os/postgrest:latest
  frontend:
    image: ghcr.io/civic-os/frontend:latest
```

### Initial Deployment

For first-time deployments, the migration container will set up the complete schema:

```bash
# Pull versioned images (use latest or specific version)
docker pull ghcr.io/civic-os/migrations:latest
docker pull ghcr.io/civic-os/postgrest:latest
docker pull ghcr.io/civic-os/frontend:latest

# Start database
docker-compose -f docker-compose.prod.yml up -d postgres

# Run migrations (automatic with docker-compose)
docker-compose -f docker-compose.prod.yml up migrations

# Start application
docker-compose -f docker-compose.prod.yml up -d postgrest frontend
```

### Upgrading to New Version

When upgrading Civic OS to a new version:

```bash
# 1. Update docker-compose.prod.yml with new version
# Change VERSION=v0.13.0 to VERSION=v0.14.0 in .env (example versions)

# 2. Pull new images
docker-compose -f docker-compose.prod.yml pull

# 3. Run migrations
docker-compose -f docker-compose.prod.yml up migrations

# 4. Restart application services
docker-compose -f docker-compose.prod.yml up -d postgrest frontend
```

#### Upgrading to v0.97.0 (deleted files)

A deleted file now keeps its `metadata.files` row and the consolidated worker deletes its objects. The reconcile tick also marks every claimed file that no foreign key holds `unreferenced` (a file replaced or cleared on an Edit page, or one whose record was deleted) and deletes its objects `FILE_ORPHAN_TTL` later (default 7 days). Before v0.97.0 such files were kept forever, so the first tick after the upgrade marks every one of them the instance has ever had. On an instance with years of uploads:

1. Deploy the worker with `FILE_RECONCILE_INTERVAL=0` (staged uploads from Create pages wait unclaimed meanwhile, so keep this window short).
2. Run `consolidated-worker file-reconcile --dry-run` in the worker image. It prints how many orphaned photo galleries a tick would delete, how many files it would mark unreferenced (their images included) and how many deleted files' objects are due now, in a transaction it rolls back.
3. If the count is unexpected, check what holds those files (an integrator column without a foreign key to `metadata.files(id)` is not seen), and add the foreign key or keep the job off. Otherwise restore the interval. Until the purge, clearing `deleted_at` and `deleted_reason_id` on a row undoes the mark (`docs/development/FILE_STORAGE.md`, Deleting Files).

`delete_file_record()` no longer deletes the row: an SPA loaded before the upgrade keeps working against it.

#### Upgrading to v0.91.0 (PostgreSQL 17.12, CVE-2026-6460)

The database image moves from `postgis/postgis:17-3.5-alpine` (PostgreSQL 17.11) to `17-3.7-alpine` (17.12, PostGIS 3.7), which fixes CVE-2026-6460, and migration `v0-91-0-revoke-public-temp` revokes `TEMPORARY` on the database from `PUBLIC`. Civic OS does not need the new image, but the CVE does: upgrade any self-hosted database to 17.12 or later. On an existing volume, follow `docs/notes/CVE_2026_6460_RESPONSE.md` (Upgrading an Existing Database). In short:

1. Stop the application services, snapshot the volume, change the image, and restart `postgres` alone.
2. As a superuser, update PostGIS in each database that has it (the runbook's block finds whether it lives in `postgis` or `public`). Without it the 3.7 library runs over the 3.5 catalog with no error.
3. Only if the volume was created on a Debian (non-Alpine) image: reindex for the new glibc before anything writes. Alpine images need no reindex.
4. Start the application and run migrations as usual. The revoke needs the database owner or a superuser; another role gets a failed deploy with the command to run. From v0.91.0 on, migrations that create temporary tables (several older ones do) also need the owner or a superuser: deploy as one.

On a managed database, apply the provider's minor update to 17.12 or later (check with `SELECT version();`) and step 2; on DigitalOcean-created databases `PUBLIC` already lacks `TEMPORARY`, so the migration changes nothing.

#### Upgrading to v0.89.0 (recurring series sweep)

The consolidated worker now expands bounded recurring series to their end (at most `RECURRING_SERIES_MAX_DAYS`, default 730 days) and open-ended ones `RECURRING_SERIES_HORIZON_DAYS` ahead (default now 180, was 90), and starts a sweep (every `RECURRING_SWEEP_INTERVAL`, default `6h`) that queues the missing future dates of every active series. Its first tick runs at startup and inserts records unattended, so on instances with recurring series:

1. Deploy the worker with `RECURRING_SWEEP_INTERVAL=0`.
2. Run `docker compose run --rm --no-deps consolidated-worker ./consolidated-worker recurring-sweep --dry-run` (Kubernetes: the same command in a one-off pod from the worker image). It prints each series it would extend and the dates. End or pause any series that should not grow (for example one that overlaps a newer schedule) before enabling the sweep.
3. Remove the override (or set `6h`) and restart the worker.

The sweep never creates an occurrence before today or on a date that already has one (cancelled included), and skips paused, `needs_attention` and ended series. Migration `v0-89-0-rrule-until-local` changes how new series end dates are written (`UNTIL=<date>T235959`, no `Z`); existing rules keep their meaning. Rollback: `RECURRING_SWEEP_INTERVAL=0` stops the sweep; occurrences it created are ordinary records.

#### Upgrading to v0.88.0 (signed file URLs, private files)

Files become private: the database signs every upload and read URL with the S3 key pair the consolidated worker publishes at startup, and RLS decides who gets a URL. Static assets stay public. See `docs/development/FILE_STORAGE.md` (Signed URLs and Private Files).

1. **Before upgrading: CORS.** Add `GET` and `HEAD` to the bucket's CORS rule for the app's origin (keep `PUT`). The static-assets cropper loads images into a canvas. On DigitalOcean Spaces this is in the Space's settings (`infrastructure/vps/README.md`, step 6).
2. **Upgrade** (migrations, then the worker and frontend, together). Old objects keep `public-read` and keep working at their old URLs; new uploads of non-public files are private. A browser tab opened before the upgrade can still upload through the deprecated RPC shims. Between the migrations and the new worker's first start the database has no S3 settings: uploads are refused (`file_storage_not_configured`) and the new frontend shows file placeholders (an older frontend still shows images, since the objects are still public), so roll the worker out with the migrations.
3. **Check:**
   - The worker log shows `[S3Config] published s3 config: changed [...]` (or `unchanged` on a later restart).
   - `/admin/config` → File storage shows all five values as Set.
   - As a normal user and signed out, images and PDFs load, downloads save under the file's name, and an upload works. Network requests to the bucket carry `X-Amz-Signature`.
   - If the log shows `not publishing S3 signing config` or a WARNING, fix the worker's `S3_*` variables and restart it. Until then file URLs are empty and uploads say file storage is not set up.
4. **Make old objects private.** Run `docker compose run --rm --no-deps consolidated-worker /app/consolidated-worker privatize-acls --dry-run` (Kubernetes: `kubectl exec deploy/consolidated-worker -- /app/consolidated-worker privatize-acls --dry-run`), then without `--dry-run`. It walks this instance's own `metadata.files` rows, so on a bucket shared by several instances it touches only this instance's objects. It skips static assets and can be re-run; `--after <file id>` resumes where it stopped. The worker's key needs `s3:PutObjectAcl` (already required). Afterwards, an old unsigned URL to a private file returns 403.
5. **Rollback:** `privatize-acls --acl public-read` puts the old ACL back; reverting the migrations needs the v0.87 worker (which signs uploads again).

**Rotating the S3 key:** create the new key, put it in the deployment's secret store (`.env`, `civic-os-secrets`), restart the consolidated worker (it publishes within seconds), wait at least 20 minutes (the longest URL lifetime), then revoke the old key. After restoring a database backup, restart the worker so it publishes the current key. Dumps and backups now contain the storage secret: treat them as secrets.

**Shared buckets:** instances that share a bucket and a key can sign URLs for each other's objects. Give each instance its own key limited to its bucket, or its own bucket, where the provider allows it.

#### Upgrading to v0.87.0 (file reconcile)

The consolidated worker starts a file reconcile job (every `FILE_RECONCILE_INTERVAL`, default `5m`). Before upgrading on AWS S3, add `s3:DeleteObject` on `arn:aws:s3:::<bucket>/*` to the worker's IAM policy (see `docs/development/FILE_STORAGE.md`, IAM Permissions); without it the job still claims files but cannot delete the staged copies or orphans, and logs each failure. The first ticks also repair files attached on Create pages before v0.87.0 (rows with `entity_id = ''`), and delete staged files no record references that are older than `FILE_ORPHAN_TTL` (default 7 days). To hold that cleanup back, set `FILE_RECONCILE_INTERVAL=0` and enable it later.

#### Upgrading to v0.76.9 from v0.76.8 or earlier (recurring schedules)

v0.76.9 stores `time_slot_instances.occurrence_date` as the occurrence's **local** date (it was the UTC date). Migration `v0-76-9-occurrence-date-local` converts the existing rows once, inside its transaction. It takes row locks only, so readers are never blocked. It needs about **50 seconds per 100,000 instances** (measured: 100,000 instances in 1,000 series took 47 s, the pre-flight 24 s and the revert 12 s). It never guesses: a row it cannot decide keeps its date, and its series is paused until an admin decides (step 5).

1. **Pre-flight**, on the current database before upgrading. It changes nothing: it plans the conversion with the migration's own code in a transaction it rolls back.

   ```bash
   psql "$DATABASE_URL" -f postgres/migrations/scripts/v0-76-9-occurrence-date-preflight.sql
   # or from the migrations image:
   docker run --rm --entrypoint psql ghcr.io/civic-os/migrations:v0.76.9 "$DATABASE_URL" \
     -f /migrations/postgres/migrations/scripts/v0-76-9-occurrence-date-preflight.sql
   ```

   Its NOTICEs list what the upgrade will not decide by itself:
   - **Rule not evaluated**: series using an RRULE part the conversion does not evaluate, such as BYSETPOS, BYWEEKNO or BYYEARDAY. Every row of these series needs a date from an admin.
   - **Undecided**: a tie without evidence (two occurrences share a UTC date around a DST change, and the row has no booking to say which it is, typically a cancellation), or a row no occurrence explains (e.g. a schedule edited in place).
   - **Booked twice**: occurrences an earlier split booked twice. The upgrade keeps the current version's booking linked and detaches the other, which stays as a standalone record. Decide whether to cancel it.
   - Counts of possibly orphaned bookings it will re-link, split boundaries it will move, and series it will pause.
2. **Stop the consolidated worker** before running the migrations. `MAINTENANCE_MODE` is read only when the worker starts, so either stop the worker, or set it and restart the worker. An old worker running during or after the migration keys new rows the old way and books occurrences twice.
3. Run the migrations, then start the **v0.76.9** worker. The migration prints a summary NOTICE, and one NOTICE per detached, undecided or re-linked row.
4. **Check the result:**

   ```sql
   SELECT status, count(*) FROM metadata.time_slot_date_repair GROUP BY 1;
   -- Undecided rows (their series are paused), with the dates they can take
   SELECT series_id, instance_id, utc_date AS stored, candidates, note
   FROM metadata.time_slot_instance_date_repair WHERE status = 'unresolved' ORDER BY 1, 2;
   -- Detached and re-linked bookings, moved boundaries
   SELECT series_id, detail FROM metadata.time_slot_date_repair
   WHERE detail ?| ARRAY['detached', 'relinked_orphans', 'boundary_moved'];
   ```

5. **Remedy for undecided rows**: as a database administrator (or an app admin), give each row its local date. The function accepts only one of the row's `candidates` that is free in its series. It then re-links the other candidate's orphaned booking, and resumes the series (restoring its previous status) once nothing in its group is undecided.

   ```sql
   SELECT metadata.resolve_occurrence_date(<instance_id>, '<one of the candidates>');
   ```

   For a series whose rule was not evaluated, if its bookings were never moved "this only", each booked row can take its booking's local date. Rows without a booking still need a date each:

   ```sql
   SELECT metadata.resolve_occurrence_date(r.instance_id, (lower(e.time_slot) AT TIME ZONE s.timezone)::date)
   FROM metadata.time_slot_instance_date_repair r
   JOIN metadata.time_slot_instances i ON i.id = r.instance_id
   JOIN metadata.time_slot_series s ON s.id = i.series_id
   JOIN public.<entity_table> e ON e.id = i.entity_id   -- use the series' time_slot_property for time_slot
   WHERE r.series_id = <series_id> AND r.status = 'unresolved'
   ORDER BY r.instance_id;
   ```

   If several unlinked bookings matched an orphaned occurrence, the upgrade added a `conflict_skipped` placeholder row naming them (`exception_reason`). To link one, set the row's `entity_id`, `is_exception = false` and `exception_type = NULL`.

The migration's revert restores the UTC dates, the moved boundaries and the paused series' statuses. On a collision, rows that existed before the upgrade keep their date, and detached rows are re-linked when their date is free. Stop the worker before reverting too.

### Manual Migration Execution

For manual control or non-Docker Compose deployments:

```bash
# Deploy migrations (replace VERSION with your target version)
./scripts/migrate-production.sh VERSION postgres://user:pass@host:5432/civic_os

# Check migration status
docker run --rm \
  -e PGRST_DB_URI="postgres://user:pass@host:5432/civic_os" \
  ghcr.io/civic-os/migrations:latest \
  status

# Deploy (sqitch verify runs after deploy by default)
docker run --rm \
  -e PGRST_DB_URI="postgres://user:pass@host:5432/civic_os" \
  ghcr.io/civic-os/migrations:latest
```

**Instance config seeding (v0.79.0+).** After a successful deploy, the container copies the Tier 2 variables it was given into `metadata.instance_config`, into empty rows only. `docker-compose.prod.yml` and the VPS compose file pass them, and the Kubernetes `migrations` initContainer reads them from the `civic-os-config` config map and `civic-os-secrets` secret (`envFrom`, both optional). `scripts/migrate-production.sh` passes them only when you give it `--env-file <path>`; without it nothing is seeded and the log says so. `scripts/setup-hosted-db.sh` only consolidates example SQL and prints how to seed. The frontend keeps reading its own variables, but `get_config()` and notification templates see those keys as NULL until they are seeded or set on `/admin/config`. To seed on a manual run, use `--env-file` (or pass the variables with `-e`). `docker run --env-file` takes values literally, so write `APP_TITLE=Foo`, not `APP_TITLE="Foo"` (the quotes would be seeded):

```bash
./scripts/migrate-production.sh --env-file .env.prod latest "$DATABASE_URL"

# or, directly
docker run --rm \
  -e PGRST_DB_URI="postgres://user:pass@host:5432/civic_os" \
  -e APP_TITLE="Pothole Tracker" -e DEFAULT_THEME=corporate -e SUPPORTED_LOCALES=en,es \
  ghcr.io/civic-os/migrations:latest
```

The log lists each key as `seeded`, `kept (already set)` or `skipped`, and a WARNING for a value the database rejects; the deploy still succeeds. If no Tier 2 variable is set it logs `no Tier 2 variables set, nothing to seed`. The connecting role must be the `metadata.instance_config` owner or have `BYPASSRLS` (the migration role is); a role that cannot see the table's rows gets one WARNING naming the role and nothing is seeded, still with exit 0. See `docker/migrations/README.md` (Instance Config Seeding).

### Rollback Procedure

If issues arise after upgrading:

```bash
# 1. Stop application services
docker-compose -f docker-compose.prod.yml stop postgrest frontend

# 2. Revert database migrations (use the NEW version's container for revert)
docker run --rm \
  -e PGRST_DB_URI="postgres://user:pass@host:5432/civic_os" \
  ghcr.io/civic-os/migrations:latest \
  revert --to @HEAD^

# 3. Downgrade container versions in docker-compose.prod.yml
# Change VERSION to previous version (e.g., v0.14.0 back to v0.13.0)

# 4. Restart with old versions
docker-compose -f docker-compose.prod.yml up -d postgrest frontend
```

### Kubernetes Migrations

For Kubernetes deployments, use an init container:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: civic-os-api
spec:
  template:
    spec:
      initContainers:
        - name: migrations
          image: ghcr.io/civic-os/migrations:latest  # Pin to specific version for reproducible builds
          env:
            - name: PGRST_DB_URI
              valueFrom:
                secretKeyRef:
                  name: database-credentials
                  key: uri
      containers:
        - name: postgrest
          image: ghcr.io/civic-os/postgrest:latest  # Pin to specific version for reproducible builds
          # ... postgrest configuration
```

### Migration Monitoring

Monitor migration execution in production:

```bash
# View migration container logs
docker logs civic_os_migrations

# Check migration status after deployment
docker run --rm \
  -e PGRST_DB_URI="..." \
  ghcr.io/civic-os/migrations:latest \
  status

# View migration history
docker run --rm \
  -e PGRST_DB_URI="..." \
  ghcr.io/civic-os/migrations:latest \
  log
```

### Troubleshooting Migrations

**Migration Fails:**
- Check container logs: `docker logs civic_os_migrations`
- Verify database connectivity and credentials
- Check if manual schema changes conflict with migrations
- Review migration SQL files for errors

**Schema Drift Detected:**
- Compare actual vs expected schema
- Identify source of manual changes
- Create new migration to reconcile differences

**Version Mismatch:**
- Ensure all containers use same version tag
- Check GitHub Container Registry for available versions
- Verify `package.json` version matches deployed containers

For comprehensive migration documentation, see:
- `postgres/migrations/README.md` - Complete migration system guide
- `docker/migrations/README.md` - Container usage documentation

---

## SSL/TLS Configuration

### Option 1: Let's Encrypt with Certbot (Docker Compose)

```bash
# Install certbot
sudo apt install certbot python3-certbot-nginx

# Obtain certificate
sudo certbot --nginx -d app.yourdomain.com -d api.yourdomain.com

# Auto-renewal (crontab)
0 0 * * * /usr/bin/certbot renew --quiet
```

### Option 2: cert-manager (Kubernetes)

**Install cert-manager:**
```bash
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.13.0/cert-manager.yaml
```

**Create ClusterIssuer:**
```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: admin@yourdomain.com
    privateKeySecretRef:
      name: letsencrypt-prod
    solvers:
    - http01:
        ingress:
          class: nginx
```

---

## Database Backups

### Automated Backups (Cron + pg_dump)

**backup-script.sh:**
```bash
#!/bin/bash
# Civic OS Database Backup Script

BACKUP_DIR="/backups/civic-os"
DATE=$(date +%Y%m%d_%H%M%S)
BACKUP_FILE="$BACKUP_DIR/civic_os_backup_$DATE.sql.gz"

# Create backup directory
mkdir -p $BACKUP_DIR

# Backup database
docker exec civic_os_postgres pg_dump -U postgres civic_os_prod | gzip > $BACKUP_FILE

# Delete backups older than 30 days
find $BACKUP_DIR -name "*.sql.gz" -mtime +30 -delete

echo "Backup completed: $BACKUP_FILE"
```

**Crontab (daily at 2 AM):**
```bash
0 2 * * * /path/to/backup-script.sh >> /var/log/civic-os-backup.log 2>&1
```

### Restore from Backup

```bash
# Stop services
docker-compose down

# Restore database
gunzip -c backup_file.sql.gz | docker exec -i civic_os_postgres psql -U postgres -d civic_os_prod

# Restart services
docker-compose up -d
```

---

## Monitoring & Logging

### Health Check Endpoints

**Frontend:**
```bash
curl http://localhost/health
# Expected: "healthy"
```

**PostgREST:**
```bash
curl http://localhost:3000/
# Expected: OpenAPI JSON schema
```

**PostgreSQL:**
```bash
docker exec civic_os_postgres pg_isready -U postgres
# Expected: "postgres:5432 - accepting connections"
```

### Prometheus Metrics (Kubernetes)

Add ServiceMonitor for PostgREST and nginx metrics.

### Logging Best Practices

**Centralized Logging:**
- Use ELK Stack (Elasticsearch, Logstash, Kibana)
- Or Loki + Grafana
- Configure Docker to use json-file driver with rotation

**Docker logging configuration:**
```yaml
services:
  frontend:
    logging:
      driver: "json-file"
      options:
        max-size: "10m"
        max-file: "3"
```

---

## Security Best Practices

### 1. Network Security

- **Use private networks** for database connections
- **Firewall rules** - Only expose ports 80, 443
- **Rate limiting** on nginx/ingress
- **DDoS protection** via Cloudflare or AWS Shield

### 2. Database Security

- **Strong passwords** (32+ characters, random)
- **SSL/TLS connections** to PostgreSQL
- **Row-Level Security** enabled on all tables
- **Regular security updates** to PostgreSQL: apply minor releases promptly (pull the image and restart; the data directory is unchanged)
- **No temporary objects for non-owner roles**: v0.91.0 revokes `TEMPORARY` from `PUBLIC` on the Civic OS database; as a superuser, revoke it on the cluster's other databases too. See `docs/notes/CVE_2026_6460_RESPONSE.md`

### 3. Application Security

- **CSP headers** configured in nginx
- **CORS** properly configured in PostgREST
- **JWT expiration** enforced in Keycloak
- **Regular security scanning** of container images

### 4. Secret Management

- **Never commit secrets** to version control
- **Use Kubernetes Secrets** or Docker Swarm secrets
- **Rotate credentials** regularly
- **Use managed secret services** (AWS Secrets Manager, HashiCorp Vault)

### 5. Container Security

- **Scan images** with Trivy or Clair
- **Run as non-root** (already configured)
- **Read-only filesystems** where possible
- **Resource limits** on all containers

### 6. Payment Webhook Security (if using payment processing)

**CRITICAL**: The payment webhook endpoint is publicly accessible by design (Stripe must be able to send events). Security is enforced through multiple layers:

**Signature Verification (Primary Defense):**
- All webhook requests **MUST** have valid HMAC-SHA256 signatures
- Signatures are verified using `STRIPE_WEBHOOK_SECRET` before processing
- Requests with invalid/missing signatures are rejected with 400 Bad Request
- Prevents unauthorized webhook submissions and replay attacks

**TLS/HTTPS Requirements:**
- Stripe requires TLS 1.2 or higher for all webhook deliveries
- Configure TLS termination at ingress/load balancer level
- Never expose HTTP webhook endpoints (port 8080) directly to internet
- Use cert-manager or similar for automatic certificate renewal

**Request Size Limits:**
- Webhook payloads are limited to 64KB (enforced by consolidated-worker)
- Ingress should enforce 1MB limit to prevent abuse
- Prevents memory exhaustion attacks

**Idempotency Protection:**
- Duplicate webhook events are rejected at database level
- `UNIQUE (provider, provider_event_id)` constraint in `metadata.webhooks` table
- Prevents double-processing of events from Stripe retries; an event whose processing failed keeps its `error_message`, stays `processed = FALSE`, and is reprocessed on Stripe's next retry
- PaymentIntents and refunds are created with Stripe idempotency keys derived from the Civic OS row id, so a worker retry cannot create a second charge or refund

**Network Isolation:**
- Consolidated-worker should NOT have direct internet access (only database + Stripe API + S3 + SMTP)
- Use egress firewall rules to restrict outbound connections
- Only allow connections to Stripe API endpoints (api.stripe.com)

**Monitoring & Alerting:**
- Monitor failed signature verifications (potential attack indicator)
- Alert on high volume of webhook requests (DDoS/abuse detection)
- Track webhook processing errors in application logs
- Set up alerts for Stripe API errors

**Example nginx configuration for webhook endpoint:**
```nginx
location /webhooks/stripe {
    # Rate limiting (100 requests/minute per IP)
    limit_req zone=webhook_limit burst=10 nodelay;

    # Size limits
    client_max_body_size 1m;

    # Timeouts
    proxy_connect_timeout 5s;
    proxy_send_timeout 5s;
    proxy_read_timeout 10s;

    # Forward to consolidated-worker
    proxy_pass http://consolidated-worker:8080;
}
```

**Stripe IP Whitelisting (Optional):**
- Stripe publishes webhook IP ranges: https://stripe.com/files/ips/ips_webhooks.txt
- Can configure ingress to only allow requests from Stripe IPs
- Adds defense-in-depth but signature verification is still required

---

## Troubleshooting

### Frontend not loading

**Check nginx logs:**
```bash
docker logs civic_os_frontend
```

**Verify config.js was generated:**
```bash
docker exec civic_os_frontend cat /usr/share/nginx/html/assets/config.js
```

### PostgREST connection errors

**Check PostgREST logs:**
```bash
docker logs civic_os_postgrest
```

**Verify JWKS fetch:**
```bash
docker exec civic_os_postgrest cat /etc/postgrest/jwt-secret.jwks
```

### Database connection issues

**Check PostgreSQL is healthy:**
```bash
docker exec civic_os_postgres pg_isready -U postgres
```

**Verify permissions:**
```bash
docker exec -it civic_os_postgres psql -U postgres -d civic_os_prod -c "\du"
```

### Performance issues

**Check resource usage:**
```bash
docker stats
```

**Consolidated Worker Resource Tuning:**

The consolidated worker combines thumbnail generation, file reconcile and notifications in a single service. Resources scale primarily with `THUMBNAIL_MAX_WORKERS` (image processing is CPU/memory intensive).

**Resource Formula:**
```
Memory needed = (THUMBNAIL_MAX_WORKERS × 150MB) + 200MB baseline
CPU needed (burst) = THUMBNAIL_MAX_WORKERS × 250m
```

**Tier-Based Configuration:**

| Deployment Scale | Upload Volume | CPU Request | Memory Request | CPU Limit | Memory Limit | THUMBNAIL_MAX_WORKERS | DB_MAX_CONNS |
|------------------|---------------|-------------|----------------|-----------|--------------|----------------------|--------------|
| **Development** | <10/day | 200m | 384Mi | 1000m | 768Mi | 2 | 4 |
| **Small Production** | <100/day | 500m | 768Mi | 2000m | 1536Mi | 3-4 | 4 |
| **Medium Production** | 100-500/day | 1000m | 1536Mi | 4000m | 3Gi | 6-8 | 8 |
| **Large (Horizontal)** | >500/day | 500m × N | 768Mi × N | 2000m × N | 1536Mi × N | 4 per replica | 4 |

**Tuning Steps:**

1. **Calculate your needs:**
   ```bash
   # Determine container memory limit (e.g., 1536Mi = 1536MB)
   # Calculate max workers: floor((memory_limit - 200MB) / 150MB)
   # Example: floor((1536 - 200) / 150) = 8 workers
   ```

2. **Update environment variables:**
   ```bash
   # Edit .env or ConfigMap
   THUMBNAIL_MAX_WORKERS=4  # Adjust based on calculation above
   DB_MAX_CONNS=6           # Rule: THUMBNAIL_MAX_WORKERS + 2

   # Restart service
   docker-compose restart consolidated-worker
   # OR for Kubernetes:
   kubectl rollout restart deployment/consolidated-worker -n civic-os
   ```

3. **Monitor performance:**
   ```bash
   # Watch memory usage
   docker stats consolidated-worker
   # OR for Kubernetes:
   kubectl top pod -l component=consolidated-worker -n civic-os

   # Check for memory pressure
   kubectl describe pod <pod-name> -n civic-os | grep -A 5 "Events:"
   ```

**When to Scale Horizontally:**

For high traffic (>500 uploads/day), **prefer multiple replicas** over increasing resources:

```yaml
spec:
  replicas: 3  # Scale out instead of up
  template:
    spec:
      containers:
      - name: consolidated-worker
        env:
        - name: THUMBNAIL_MAX_WORKERS
          value: "4"  # Moderate per-replica
        - name: DB_MAX_CONNS
          value: "4"
        resources:
          requests:
            cpu: 500m
            memory: 768Mi
          limits:
            cpu: 2000m
            memory: 1536Mi
```

**Benefits of horizontal scaling:**
- Better fault tolerance (jobs redistribute if pod fails)
- More consistent performance (avoid CPU throttling)
- River queue handles distribution automatically
- Total capacity: 3 replicas × 4 workers = 12 concurrent jobs

**Troubleshooting:**

**Memory issues (OOMKilled):**
- Reduce `THUMBNAIL_MAX_WORKERS` by 2
- Increase container memory limit
- Check for large file uploads (>10MB images, complex PDFs)

**High CPU usage:**
- Normal during image processing (expect 80-100% CPU during jobs)
- If sustained high CPU with empty queue, check for worker thrashing

**Connection pool exhausted:**
- Increase `DB_MAX_CONNS` (rule: `THUMBNAIL_MAX_WORKERS + 2`)
- Check for connection leaks in logs

**Analyze slow queries:**
```sql
-- Enable query logging
ALTER SYSTEM SET log_min_duration_statement = 1000;  -- Log queries > 1s
SELECT pg_reload_conf();
```

### Payment Processing Issues (if using payments)

**Webhook 400 errors in Stripe Dashboard:**
```bash
# Check consolidated-worker logs for signature verification failures
docker logs consolidated-worker
# OR for Kubernetes:
kubectl logs -l app=consolidated-worker -n civic-os-prod

# Common causes:
# 1. Wrong webhook secret (test vs live mode mismatch)
# 2. API version mismatch (check IgnoreAPIVersionMismatch setting)
# 3. Missing Stripe-Signature header
```

**Webhook 500 errors:**
```bash
# Check for database connection issues
docker exec -it consolidated-worker /bin/sh -c 'echo "SELECT 1" | psql $DATABASE_URL'

# Check for missing payment records (webhook received for non-existent payment)
docker exec -it postgres_db psql -U postgres -d civic_os_prod -c \
  "SELECT id, provider_payment_id, status FROM public.payment_transactions ORDER BY created_at DESC LIMIT 10;"
```

**Payment intent creation timing out:**
```bash
# Check River job queue for stalled jobs
docker exec -it postgres_db psql -U postgres -d civic_os_prod -c \
  "SELECT id, kind, state, errors FROM metadata.river_job WHERE kind = 'create_payment_intent' ORDER BY created_at DESC LIMIT 10;"

# Check Stripe API connectivity
docker exec -it consolidated-worker /bin/sh -c 'curl -s https://api.stripe.com/healthcheck'
```

**Health check failing:**
```bash
# Test health endpoint directly
curl http://localhost:8081/health
# OR for Kubernetes:
kubectl port-forward svc/consolidated-worker 8080:8080 -n civic-os-prod
curl http://localhost:8080/health

# Expected: {"status":"healthy"}
```

**Monitoring payment processing:**
```sql
-- View recent payment transactions
SELECT id, user_id, amount, currency, status,
       provider_payment_id, created_at
FROM public.payment_transactions
WHERE created_at > NOW() - INTERVAL '1 hour'
ORDER BY created_at DESC;

-- View recent webhook events
SELECT id, provider, event_type, signature_verified,
       processed, received_at, error_message
FROM metadata.webhooks
WHERE received_at > NOW() - INTERVAL '1 hour'
ORDER BY received_at DESC;

-- Check for failed webhooks
SELECT event_type, COUNT(*) as failed_count,
       MAX(received_at) as last_failure
FROM metadata.webhooks
WHERE processed = FALSE AND error_message IS NOT NULL
GROUP BY event_type;
```

---

## Support & Resources

- **Main Documentation**: [README.md](../../README.md)
- **Docker Documentation**: [docker/README.md](../../docker/README.md)
- **Authentication Guide**: [AUTHENTICATION.md](../AUTHENTICATION.md)
- **Troubleshooting Guide**: [TROUBLESHOOTING.md](../TROUBLESHOOTING.md)

---

**License**: This project is licensed under the GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later). Copyright (C) 2023-2026 Civic OS, L3C.
