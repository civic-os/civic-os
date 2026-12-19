package main

import (
	"context"
	"log"
	"log/slog"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/h2non/bimg"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/riverqueue/river"
	"github.com/riverqueue/river/riverdriver/riverpgxv5"
)

var (
	// version is set at compile time via -ldflags -X
	version = "dev"
)

func main() {
	// Operator commands (v0.88.0): consolidated-worker privatize-acls [flags]
	if len(os.Args) > 1 && os.Args[1] == "privatize-acls" {
		os.Exit(runPrivatizeACLs(os.Args[2:]))
	}
	// consolidated-worker file-reconcile (v0.97.0): one reconcile tick, for operators and tests
	if len(os.Args) > 1 && os.Args[1] == "file-reconcile" {
		os.Exit(runFileReconcile(os.Args[2:]))
	}
	// consolidated-worker recurring-sweep [--dry-run] (v0.89.0)
	if len(os.Args) > 1 && os.Args[1] == "recurring-sweep" {
		os.Exit(runRecurringSweep(os.Args[2:]))
	}

	log.Println("========================================")
	log.Println("  Civic OS - Consolidated Worker")
	log.Printf("  Version: %s", version)
	log.Println("========================================")
	log.Println("  Combines:")
	log.Println("    - Thumbnail Worker")
	log.Println("    - Notification Worker")
	log.Println("    - Recurring Series Worker")
	log.Println("    - Scheduled Jobs Worker")
	log.Println("    - Source Code Parser")
	log.Println("    - User Provisioning Worker (Keycloak)")
	log.Println("    - Gallery Cleanup Cron")
	log.Println("    - File Reconcile Cron")
	log.Println("    - Recurring Sweep Cron")
	log.Println("    - Tracking HTTP Server")
	log.Println("========================================")

	ctx := context.Background()

	// ===========================================================================
	// 1. Load Configuration from Environment
	// ===========================================================================
	databaseURL := getEnv("DATABASE_URL", "postgres://authenticator:password@localhost:5432/civic_os")

	// S3 Configuration (thumbnails, file reconcile, the S3 config publisher)
	s3Bucket := getEnv("S3_BUCKET", "civic-os-files")

	// Thumbnail Worker Configuration
	thumbnailMaxWorkers := getEnvInt("THUMBNAIL_MAX_WORKERS", 3)

	// Notification Worker Configuration
	siteURL := getEnv("SITE_URL", "http://localhost:4200")
	siteName := getEnv("APP_TITLE", "Civic OS")          // Fallback when instance_config.app_title is NULL or unavailable
	apiURL := getEnv("API_URL", "http://localhost:3000") // PostgREST base URL for tracking pixels / API callbacks
	notificationTimezone := getEnv("NOTIFICATION_TIMEZONE", "America/New_York")

	// SMTP Configuration
	smtpHost := getEnv("SMTP_HOST", "email-smtp.us-east-1.amazonaws.com")
	smtpPort := getEnv("SMTP_PORT", "587")
	smtpUsername := getEnv("SMTP_USERNAME", "")
	smtpPassword := getEnv("SMTP_PASSWORD", "")
	smtpFrom := getEnv("SMTP_FROM", "noreply@civic-os.org")
	smtpReplyTo := getEnv("SMTP_REPLY_TO", "") // Optional Reply-To address
	skipTestEmails := getEnvBool("SKIP_TEST_EMAILS", false)

	// SMS Configuration (Telnyx)
	smsEnabled := getEnvBool("SMS_ENABLED", false)
	smsFakeMode := getEnvBool("SMS_FAKE_MODE", false)
	telnyxAPIKey := getEnv("TELNYX_API_KEY", "")
	telnyxFromNumber := getEnv("TELNYX_FROM_NUMBER", "")

	// Keycloak Service Account Configuration (optional - backward compatible)
	keycloakAdminURL := getEnv("KEYCLOAK_ADMIN_URL", "")
	keycloakRealm := getEnv("KEYCLOAK_REALM", "civic-os-dev")
	keycloakServiceClientID := getEnv("KEYCLOAK_SERVICE_CLIENT_ID", "civic-os-service-account")
	keycloakServiceClientSecret := getEnv("KEYCLOAK_SERVICE_CLIENT_SECRET", "")
	// Recurring Series Configuration
	// Open-ended series are kept this many days ahead; bounded series (COUNT or
	// UNTIL) are expanded to their end, at most RECURRING_SERIES_MAX_DAYS ahead.
	recurringSeriesHorizonDays := getEnvInt("RECURRING_SERIES_HORIZON_DAYS", defaultRecurringSeriesHorizonDays)
	recurringSeriesMaxDays := getEnvInt("RECURRING_SERIES_MAX_DAYS", defaultRecurringSeriesMaxDays)

	// Tracking Server Configuration
	trackingURL := getEnv("TRACKING_URL", "http://localhost:8090")
	trackingPort := getEnv("TRACKING_PORT", "8090")
	trackingEnabled := getEnvBool("NOTIFICATION_TRACKING_ENABLED", true)

	// Validate SMTP_FROM at startup (fail-fast)
	_, envelopeFrom := parseEmailAddress(smtpFrom)
	if !isValidEmail(envelopeFrom) {
		log.Fatalf("[Init] Invalid SMTP_FROM '%s': must contain valid email address (e.g., 'noreply@example.com' or '\"Display Name\" <noreply@example.com>')", smtpFrom)
	}

	// Validate SMTP_REPLY_TO if provided
	if smtpReplyTo != "" && !isValidEmail(smtpReplyTo) {
		log.Fatalf("[Init] Invalid SMTP_REPLY_TO '%s': must be valid email address", smtpReplyTo)
	}

	// Connection Pool Configuration (CRITICAL for connection reduction)
	dbMaxConns := getEnvInt("DB_MAX_CONNS", 4)
	dbMinConns := getEnvInt("DB_MIN_CONNS", 1)

	log.Printf("[Init] Configuration loaded:")
	log.Printf("[Init]   Database: %s", maskPassword(databaseURL))
	log.Printf("[Init]   S3 Bucket: %s", s3Bucket)
	log.Printf("[Init]   Thumbnail Max Workers: %d", thumbnailMaxWorkers)
	log.Printf("[Init]   Site URL: %s", siteURL)
	log.Printf("[Init]   Notification Timezone: %s", notificationTimezone)
	log.Printf("[Init]   SMTP Host: %s:%s", smtpHost, smtpPort)
	log.Printf("[Init]   SMTP From: %s", smtpFrom)
	if smtpReplyTo != "" {
		log.Printf("[Init]   SMTP Reply-To: %s", smtpReplyTo)
	}
	log.Printf("[Init]   SMTP Auth: %v", smtpUsername != "")
	log.Printf("[Init]   Skip Test Emails: %v", skipTestEmails)
	if smsEnabled {
		if smsFakeMode {
			log.Printf("[Init]   SMS: enabled (FAKE MODE — logs to stdout)")
		} else {
			log.Printf("[Init]   SMS: enabled (Telnyx from=%s)", telnyxFromNumber)
		}
	} else {
		log.Printf("[Init]   SMS: disabled")
	}
	if keycloakAdminURL != "" {
		log.Printf("[Init]   Keycloak Admin URL: %s", keycloakAdminURL)
		log.Printf("[Init]   Keycloak Realm: %s", keycloakRealm)
		log.Printf("[Init]   Keycloak Service Client: %s", keycloakServiceClientID)
	} else {
		log.Println("[Init]   Keycloak: disabled (KEYCLOAK_ADMIN_URL not set)")
	}
	log.Printf("[Init]   DB Max Connections: %d", dbMaxConns)
	log.Printf("[Init]   DB Min Connections: %d", dbMinConns)
	log.Printf("[Init]   Recurring Series Horizon Days: %d (bounded series: their end, at most %d)", recurringSeriesHorizonDays, recurringSeriesMaxDays)
	if trackingEnabled {
		log.Printf("[Init]   Tracking Server: %s (port %s)", trackingURL, trackingPort)
	} else {
		log.Printf("[Init]   Tracking Server: disabled")
	}

	// Maintenance mode check
	maintenanceMode := getEnv("MAINTENANCE_MODE", "off")
	log.Printf("[Init]   Maintenance Mode: %s", maintenanceMode)
	if maintenanceMode != "off" {
		log.Printf("[Init] ⚠ Maintenance mode active: %s — worker will not start job processing", maintenanceMode)
		log.Println("[Init] Waiting for maintenance mode to end (restart worker when ready)...")
		// Block until signal received
		maintSigChan := make(chan os.Signal, 1)
		signal.Notify(maintSigChan, syscall.SIGINT, syscall.SIGTERM)
		<-maintSigChan
		log.Println("[Shutdown] Signal received during maintenance mode, exiting.")
		os.Exit(0)
	}

	// Load timezone for notification worker
	timezone, err := time.LoadLocation(notificationTimezone)
	if err != nil {
		log.Fatalf("[Init] Invalid timezone '%s': %v", notificationTimezone, err)
	}

	// ===========================================================================
	// 2. Initialize PostgreSQL Connection Pool (SINGLE POOL FOR ALL WORKERS)
	// ===========================================================================
	log.Println("[Init] Configuring PostgreSQL connection pool...")

	poolConfig, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		log.Fatalf("[Init] Failed to parse database URL: %v", err)
	}

	// Set application name for PostgreSQL connection identification
	poolConfig.ConnConfig.RuntimeParams["application_name"] = "CivicOS-Worker " + version

	// CRITICAL: Explicit connection pool limits to reduce connections
	// Default pgxpool.New() would use 4 * runtime.NumCPU() = ~16 connections
	// With explicit limits, we use only 4 connections for ALL three workers
	poolConfig.MaxConns = int32(dbMaxConns)
	poolConfig.MinConns = int32(dbMinConns)
	poolConfig.MaxConnLifetime = 1 * time.Hour
	poolConfig.MaxConnIdleTime = 5 * time.Minute
	poolConfig.HealthCheckPeriod = 1 * time.Minute

	dbPool, err := pgxpool.NewWithConfig(ctx, poolConfig)
	if err != nil {
		log.Fatalf("[Init] Failed to create database pool: %v", err)
	}
	defer dbPool.Close()

	if err := dbPool.Ping(ctx); err != nil {
		log.Fatalf("[Init] Failed to ping database: %v", err)
	}
	log.Printf("[Init] ✓ Database connection pool established (max: %d, min: %d)", dbMaxConns, dbMinConns)

	// ===========================================================================
	// 3. Initialize S3 Client (thumbnails, file reconcile; upload URLs are signed in the database since v0.88.0)
	// ===========================================================================
	log.Println("[Init] Initializing S3 clients...")
	s3Clients := initializeS3Client(ctx)
	log.Println("[Init] ✓ S3 clients initialized")

	// Publish the S3 values this worker signs with, so the database's URL signer uses the same key
	// pair (v0.88.0). Startup only; retries while the migrations have not run yet.
	go publishS3SigningConfig(ctx, poolConfigPublisher(dbPool), s3PublishRetryInterval)

	// ===========================================================================
	// 4. Verify Dependencies (Thumbnail Worker)
	// ===========================================================================
	log.Println("[Init] Checking dependencies...")

	// Check for pdftoppm (required for PDF thumbnail processing)
	if _, err := exec.LookPath("pdftoppm"); err != nil {
		log.Fatal("[Init] pdftoppm not found - please install poppler-utils")
	}
	log.Println("[Init] ✓ pdftoppm found")

	// Check bimg/libvips (image processing library)
	log.Printf("[Init] ✓ bimg version: %s, libvips version: %s", bimg.Version, bimg.VipsVersion)

	// ===========================================================================
	// 5. Initialize Notification Worker Components
	// ===========================================================================
	log.Println("[Init] Initializing notification components...")

	// SMTP Configuration
	smtpConfig := &SMTPConfig{
		Host:           smtpHost,
		Port:           smtpPort,
		Username:       smtpUsername,
		Password:       smtpPassword,
		From:           smtpFrom,
		ReplyTo:        smtpReplyTo,
		SkipTestEmails: skipTestEmails,
	}
	log.Println("[Init] ✓ SMTP configuration loaded")

	// Construct S3 base URL for staticAsset template function
	// Must use public endpoint so email image URLs are reachable from the recipient's browser
	s3PublicEndpoint := getEnv("S3_PUBLIC_ENDPOINT", "")
	if s3PublicEndpoint == "" {
		s3PublicEndpoint = getEnv("S3_ENDPOINT", "")
	}
	var s3BaseURL string
	if s3PublicEndpoint != "" && s3Bucket != "" {
		s3BaseURL = strings.TrimRight(s3PublicEndpoint, "/") + "/" + s3Bucket
		log.Printf("[Init]   S3 Base URL (for templates): %s", s3BaseURL)
	}

	// Template Renderer
	renderer := NewRenderer(siteURL, siteName, apiURL, timezone, dbPool, s3BaseURL)
	log.Println("[Init] ✓ Template renderer initialized")

	// Telnyx SMS Client (optional)
	var telnyxClient *TelnyxClient
	if smsEnabled && !smsFakeMode {
		if telnyxAPIKey == "" || telnyxFromNumber == "" {
			log.Fatal("[Init] SMS_ENABLED=true with SMS_FAKE_MODE=false requires TELNYX_API_KEY and TELNYX_FROM_NUMBER")
		}
		telnyxClient = NewTelnyxClient(telnyxAPIKey, telnyxFromNumber)
		log.Printf("[Init] ✓ Telnyx SMS client initialized (from=%s)", telnyxFromNumber)
	}

	// ===========================================================================
	// 5b. Initialize Keycloak Client (optional)
	// ===========================================================================
	var keycloakClient *KeycloakClient
	if keycloakAdminURL != "" {
		keycloakClient = NewKeycloakClient(keycloakAdminURL, keycloakRealm, keycloakServiceClientID, keycloakServiceClientSecret)
		log.Println("[Init] ✓ Keycloak client configured")
	} else {
		log.Println("[Init] ⚠ Keycloak client not configured (user provisioning disabled)")
	}

	// ===========================================================================
	// 5c. Initialize Tracking Injector (for bulk email tracking)
	// ===========================================================================
	var trackingInjector *TrackingInjector
	if trackingEnabled {
		trackingInjector = NewTrackingInjector(dbPool, trackingURL)
		log.Println("[Init] ✓ Tracking injector configured")
	} else {
		log.Println("[Init] ⚠ Tracking injector disabled (NOTIFICATION_TRACKING_ENABLED=false)")
	}

	// ===========================================================================
	// 6. Register All River Workers
	// ===========================================================================
	log.Println("[Init] Registering River workers...")
	workers := river.NewWorkers()

	// Thumbnail Worker (thumbnails queue)
	river.AddWorker(workers, &ThumbnailWorker{
		s3Client: s3Clients.S3Client,
		dbPool:   dbPool,
	})
	log.Println("[Init] ✓ ThumbnailWorker registered (queue: thumbnails)")

	// Notification Worker (notifications queue, priority 1)
	river.AddWorker(workers, &NotificationWorker{
		dbPool:           dbPool,
		renderer:         renderer,
		smtpConfig:       smtpConfig,
		trackingInjector: trackingInjector,
		telnyxClient:     telnyxClient,
		smsFakeMode:      smsFakeMode,
		smsFromNumber:    telnyxFromNumber, // populated even in fake mode for log display
	})
	log.Println("[Init] ✓ NotificationWorker registered (queue: notifications, priority 1)")

	// Send Email Worker (notifications queue, priority 2 — multi-recipient email)
	river.AddWorker(workers, &SendEmailWorker{
		dbPool:           dbPool,
		renderer:         renderer,
		smtpConfig:       smtpConfig,
		trackingInjector: trackingInjector,
	})
	log.Println("[Init] ✓ SendEmailWorker registered (queue: notifications, priority 2)")

	// Validation Worker (notifications queue, priority 4)
	river.AddWorker(workers, &ValidationWorker{
		dbPool:   dbPool,
		renderer: renderer,
	})
	log.Println("[Init] ✓ ValidationWorker registered (queue: notifications, priority 4)")

	// Preview Worker (notifications queue, priority 4)
	river.AddWorker(workers, &PreviewWorker{
		dbPool:   dbPool,
		renderer: renderer,
		siteURL:  siteURL,
	})
	log.Println("[Init] ✓ PreviewWorker registered (queue: notifications, priority 4)")

	// Expand Recurring Series Worker (recurring queue)
	river.AddWorker(workers, &ExpandRecurringSeriesWorker{
		dbPool:                     dbPool,
		recurringSeriesHorizonDays: recurringSeriesHorizonDays,
		recurringSeriesMaxDays:     recurringSeriesMaxDays,
	})
	log.Println("[Init] ✓ ExpandRecurringSeriesWorker registered (queue: recurring)")

	// Scheduled Jobs Execute Worker (executes SQL functions)
	river.AddWorker(workers, &ScheduledJobExecuteWorker{
		dbPool: dbPool,
	})
	log.Println("[Init] ✓ ScheduledJobExecuteWorker registered (queue: scheduled_jobs)")

	// Source Code Parser Worker (source_parsing queue)
	river.AddWorker(workers, &ParseAllSourceCodeWorker{
		dbPool: dbPool,
	})
	log.Println("[Init] ✓ ParseAllSourceCodeWorker registered (queue: source_parsing)")

	// User Provisioning Workers (only if Keycloak is configured)
	if keycloakClient != nil {
		river.AddWorker(workers, &UserProvisionWorker{
			dbPool:         dbPool,
			keycloakClient: keycloakClient,
			siteURL:        siteURL,
		})
		log.Println("[Init] ✓ UserProvisionWorker registered (queue: user_provisioning)")

		river.AddWorker(workers, &SyncKeycloakRoleWorker{
			dbPool:         dbPool,
			keycloakClient: keycloakClient,
		})
		log.Println("[Init] ✓ SyncKeycloakRoleWorker registered (queue: user_provisioning)")

		river.AddWorker(workers, &AssignKeycloakRoleWorker{
			dbPool:         dbPool,
			keycloakClient: keycloakClient,
		})
		log.Println("[Init] ✓ AssignKeycloakRoleWorker registered (queue: user_provisioning)")

		river.AddWorker(workers, &RevokeKeycloakRoleWorker{
			dbPool:         dbPool,
			keycloakClient: keycloakClient,
		})
		log.Println("[Init] ✓ RevokeKeycloakRoleWorker registered (queue: user_provisioning)")

		river.AddWorker(workers, &UpdateKeycloakUserWorker{
			dbPool:         dbPool,
			keycloakClient: keycloakClient,
		})
		log.Println("[Init] ✓ UpdateKeycloakUserWorker registered (queue: user_provisioning)")
	}

	// Scheduled Jobs Scheduler - uses internal Go ticker, not River periodic jobs
	// This ensures only consolidated-worker runs the scheduler (not payment-worker)
	scheduledJobScheduler := &ScheduledJobScheduler{
		dbPool: dbPool,
	}
	log.Println("[Init] ✓ ScheduledJobScheduler initialized (Go ticker, every minute)")

	// Gallery Cleanup Cron - deletes orphaned draft galleries daily at ~3 AM
	galleryCleanupCron := &GalleryCleanupCron{
		dbPool: dbPool,
	}
	log.Println("[Init] ✓ GalleryCleanupCron initialized (daily at ~3:00 AM)")

	// Recurring Sweep Cron - queues expansions for active series missing future dates (v0.89.0)
	recurringSweepInterval := recurringSweepConfig(os.Getenv)
	recurringSweepCron := NewRecurringSweepCron(dbPool, expansionConfig{HorizonDays: recurringSeriesHorizonDays, MaxDays: recurringSeriesMaxDays}, recurringSweepInterval)
	log.Printf("[Init] ✓ RecurringSweepCron initialized (every %s)", recurringSweepInterval)

	// File Reconcile Cron - claims staged Create-page uploads for their records and deletes orphans (issue #141)
	fileReconcileInterval, fileOrphanTTL := fileReconcileConfig(os.Getenv)
	fileReconcileCron := NewFileReconcileCron(dbPool, s3Clients.S3Client, s3Bucket, fileReconcileInterval, fileOrphanTTL)
	log.Printf("[Init] ✓ FileReconcileCron initialized (every %s, orphan TTL %s)", fileReconcileInterval, fileOrphanTTL)

	// ===========================================================================
	// 7. Create River Client (SINGLE CLIENT WITH MULTIPLE QUEUES)
	// ===========================================================================
	log.Println("[Init] Starting River client...")

	riverClient, err := river.NewClient(riverpgxv5.New(dbPool), &river.Config{
		Queues: map[string]river.QueueConfig{
			"thumbnails":        {MaxWorkers: thumbnailMaxWorkers}, // CPU-bound, configurable
			"notifications":     {MaxWorkers: 30},                  // I/O-bound (SMTP), many workers
			"recurring":         {MaxWorkers: 5},                   // Series expansion jobs
			"scheduled_jobs":    {MaxWorkers: 5},                   // Scheduled SQL function execution
			"source_parsing":    {MaxWorkers: 1},                   // Serial — one parse at a time
			"user_provisioning": {MaxWorkers: 5},                   // Keycloak user provisioning + role sync
		},
		Workers: workers,
		Logger:  slog.Default(),
		Schema:  "metadata", // River tables in metadata schema
	})
	if err != nil {
		log.Fatalf("[Init] Failed to create River client: %v", err)
	}

	// ===========================================================================
	// 8. Start River Client and Scheduled Job Scheduler
	// ===========================================================================
	if err := riverClient.Start(ctx); err != nil {
		log.Fatalf("[Init] Failed to start River client: %v", err)
	}
	log.Println("[Init] ✓ River client started")

	// Start the source code listener (LISTEN on pgrst channel)
	StartSourceCodeListener(ctx, databaseURL, func(ctx context.Context) error {
		_, err := riverClient.Insert(ctx, ParseAllSourceCodeArgs{}, nil)
		return err
	})
	log.Println("[Init] ✓ Source code listener started (LISTEN pgrst)")

	// Insert initial parse job to populate table on startup
	if _, err := riverClient.Insert(ctx, ParseAllSourceCodeArgs{}, nil); err != nil {
		log.Printf("[Init] Warning: failed to insert initial parse job: %v", err)
	}

	// Start the scheduled job scheduler (Go ticker, not River periodic); it queues
	// executions through the River client so River's unique jobs dedupe them
	scheduledJobScheduler.inserter = riverClient
	scheduledJobScheduler.Start(ctx)

	// Start the gallery cleanup cron (daily at ~3 AM)
	galleryCleanupCron.Start(ctx)

	// Start the file reconcile cron (FILE_RECONCILE_INTERVAL, 0 disables)
	fileReconcileCron.Start(ctx)

	// Start the recurring sweep (RECURRING_SWEEP_INTERVAL, 0 disables); it queues
	// expansions through the River client so River's unique jobs dedupe them
	recurringSweepCron.inserter = riverClient
	recurringSweepCron.Start(ctx)

	// Start the tracking HTTP server (for open/click/unsubscribe callbacks)
	var trackingServer *TrackingServer
	if trackingEnabled {
		trackingServer = NewTrackingServer(dbPool, trackingURL, trackingPort)
		go trackingServer.Start()
	}

	log.Println("")
	log.Println("========================================")
	log.Println("🚀 Consolidated Worker is running!")
	log.Println("========================================")
	log.Println("")
	log.Println("Registered job kinds:")
	log.Println("  - thumbnail_generate (queue: thumbnails,", thumbnailMaxWorkers, "workers)")
	log.Println("  - send_notification (queue: notifications, 30 workers)")
	log.Println("  - send_email (queue: notifications)")
	log.Println("  - validate_template_parts (queue: notifications)")
	log.Println("  - preview_template_parts (queue: notifications)")
	log.Println("  - expand_recurring_series (queue: recurring, 5 workers)")
	log.Println("  - scheduled_job_scheduler (Go ticker, every minute)")
	log.Println("  - scheduled_job_execute (queue: scheduled_jobs, 5 workers)")
	log.Println("  - gallery_cleanup_cron (Go ticker, daily ~3:00 AM)")
	log.Println("  - parse_all_source_code (queue: source_parsing, 1 worker)")
	if keycloakClient != nil {
		log.Println("  - provision_keycloak_user (queue: user_provisioning, 5 workers)")
		log.Println("  - sync_keycloak_role (queue: user_provisioning)")
		log.Println("  - assign_keycloak_role (queue: user_provisioning)")
		log.Println("  - revoke_keycloak_role (queue: user_provisioning)")
		log.Println("  - update_keycloak_user (queue: user_provisioning)")
	}
	log.Println("  - pgrst LISTEN (dedicated connection)")
	if trackingEnabled {
		log.Printf("  - tracking_server (HTTP :%s)", trackingPort)
	}
	log.Println("")
	log.Printf("Database connections: %d max, %d min (+1 LISTEN)", dbMaxConns, dbMinConns)
	log.Println("Press Ctrl+C to shutdown gracefully...")
	log.Println("========================================")

	// ===========================================================================
	// 9. Graceful Shutdown
	// ===========================================================================
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)
	<-sigChan

	log.Println("")
	log.Println("[Shutdown] Signal received, stopping gracefully...")

	// Use 30 second timeout (thumbnail jobs can be slow)
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	// Stop tracking server first (so no new requests come in)
	if trackingServer != nil {
		trackingServer.Shutdown(shutdownCtx)
	}

	// Stop cron jobs
	galleryCleanupCron.Stop()
	fileReconcileCron.Stop()
	recurringSweepCron.Stop()
	scheduledJobScheduler.Stop()

	if err := riverClient.Stop(shutdownCtx); err != nil {
		log.Printf("[Shutdown] Error stopping River client: %v", err)
	}

	log.Println("[Shutdown] ✓ River client stopped")
	log.Println("[Shutdown] ✓ Shutdown complete")
}

// ============================================================================
// Utilities
// ============================================================================

// getEnv retrieves environment variable or returns default value
func getEnv(key, defaultValue string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return defaultValue
}

// getEnvInt retrieves environment variable as integer with fallback to default value
func getEnvInt(key string, defaultValue int) int {
	if value := os.Getenv(key); value != "" {
		if intValue, err := strconv.Atoi(value); err == nil {
			return intValue
		}
		log.Printf("⚠️  WARNING: Invalid integer value for %s: %s, using default: %d", key, value, defaultValue)
	}
	return defaultValue
}

// getEnvBool retrieves environment variable as boolean with fallback to default value
func getEnvBool(key string, defaultValue bool) bool {
	if value := os.Getenv(key); value != "" {
		if boolValue, err := strconv.ParseBool(value); err == nil {
			return boolValue
		}
		log.Printf("⚠️  WARNING: Invalid boolean value for %s: %s, using default: %v", key, value, defaultValue)
	}
	return defaultValue
}

// maskPassword masks the password in a database URL for logging
func maskPassword(dbURL string) string {
	// Parse the URL to safely extract and mask the password
	parsedURL, err := url.Parse(dbURL)
	if err != nil {
		// If parsing fails, return generic masked string to avoid leaking anything
		return "[invalid-url]"
	}

	// If there's no user info, return as-is (no password to mask)
	if parsedURL.User == nil {
		return dbURL
	}

	// Get username and check if password exists
	username := parsedURL.User.Username()
	if _, hasPassword := parsedURL.User.Password(); !hasPassword {
		return dbURL
	}

	// Manually reconstruct URL with masked password to avoid URL encoding asterisks
	var result string
	if parsedURL.Scheme != "" {
		result = parsedURL.Scheme + "://"
	}

	// Add username:**** (not URL-encoded)
	result += username + ":****@"

	// Add host
	result += parsedURL.Host

	// Add path
	result += parsedURL.Path

	// Add query parameters
	if parsedURL.RawQuery != "" {
		result += "?" + parsedURL.RawQuery
	}

	// Add fragment
	if parsedURL.Fragment != "" {
		result += "#" + parsedURL.Fragment
	}

	return result
}
