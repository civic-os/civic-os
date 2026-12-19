package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/riverqueue/river"
)

// ProvisionUserArgs defines the job arguments
type ProvisionUserArgs struct {
	ProvisionID int64 `json:"provision_id"`
}

func (ProvisionUserArgs) Kind() string { return "provision_keycloak_user" }

func (ProvisionUserArgs) InsertOpts() river.InsertOpts {
	return river.InsertOpts{
		Queue:       "user_provisioning",
		MaxAttempts: 5,
		Priority:    1,
	}
}

// UserProvisionWorker provisions users in Keycloak
type UserProvisionWorker struct {
	river.WorkerDefaults[ProvisionUserArgs]
	dbPool         *pgxpool.Pool
	keycloakClient *KeycloakClient
	siteURL        string
}

// provisionRequest holds data from metadata.user_provisioning
type provisionRequest struct {
	ID               int64
	Email            string
	FirstName        string
	LastName         string
	Phone            *string
	InitialRoles     []string
	SendWelcomeEmail bool
	SendWelcomeSMS   bool
	Status           string
	KeycloakUserID   *string
	RequestedBy      *string // UUID of admin who created the invite
}

func (w *UserProvisionWorker) Work(ctx context.Context, job *river.Job[ProvisionUserArgs]) error {
	startTime := time.Now()
	provisionID := job.Args.ProvisionID
	log.Printf("[Job %d] Starting user provisioning (attempt %d/%d): provision_id=%d",
		job.ID, job.Attempt, job.MaxAttempts, provisionID)

	// 1. Fetch provision request
	req, err := w.fetchProvisionRequest(ctx, provisionID)
	if err != nil {
		return w.handleError(ctx, provisionID, job.ID, "fetch request", err)
	}

	// Skip if already completed
	if req.Status == "completed" {
		log.Printf("[Job %d] Provision request %d already completed, skipping", job.ID, provisionID)
		return nil
	}

	// 2. Update status to processing
	if err := w.updateStatus(ctx, provisionID, "processing", nil); err != nil {
		return fmt.Errorf("failed to update status: %w", err)
	}

	// 3. Check Keycloak for existing user (idempotency for retries)
	var keycloakUserID string
	existingUser, err := w.keycloakClient.GetUserByEmail(ctx, req.Email)
	if err != nil {
		return w.handleError(ctx, provisionID, job.ID, "search user", err)
	}

	if existingUser != nil {
		keycloakUserID = existingUser.ID
		log.Printf("[Job %d] User %s already exists in Keycloak (ID: %s), using existing",
			job.ID, req.Email, keycloakUserID)
	} else {
		// 4. Create user in Keycloak
		phone := ""
		if req.Phone != nil {
			phone = *req.Phone
		}
		keycloakUserID, err = w.keycloakClient.CreateUser(ctx, req.Email, req.FirstName, req.LastName, phone)
		if err != nil {
			return w.handleError(ctx, provisionID, job.ID, "create user", err)
		}
		log.Printf("[Job %d] Created user %s in Keycloak (ID: %s)", job.ID, req.Email, keycloakUserID)
	}

	// 5. Assign realm roles
	if len(req.InitialRoles) > 0 {
		if err := w.keycloakClient.AssignRealmRoles(ctx, keycloakUserID, req.InitialRoles); err != nil {
			return w.handleError(ctx, provisionID, job.ID, "assign roles", err)
		}
		log.Printf("[Job %d] Assigned roles %v to user %s", job.ID, req.InitialRoles, keycloakUserID)
	}

	// 6. Insert into civic_os_users and civic_os_users_private
	if err := w.insertUserRecords(ctx, keycloakUserID, req); err != nil {
		return w.handleError(ctx, provisionID, job.ID, "insert user records", err)
	}

	// 7. Insert user roles
	if err := w.insertUserRoles(ctx, keycloakUserID, req.InitialRoles); err != nil {
		return w.handleError(ctx, provisionID, job.ID, "insert user roles", err)
	}

	// 8. Send welcome notification if requested (via Civic OS notification system)
	if req.SendWelcomeEmail || req.SendWelcomeSMS {
		if err := w.sendWelcomeNotification(ctx, keycloakUserID, req); err != nil {
			// Don't fail the whole job for welcome notification - log and continue
			log.Printf("[Job %d] Warning: failed to send welcome notification: %v", job.ID, err)
		} else {
			log.Printf("[Job %d] Queued welcome notification for %s", job.ID, req.Email)
		}
	}

	// 9. Mark as completed
	if err := w.markCompleted(ctx, provisionID, keycloakUserID); err != nil {
		return fmt.Errorf("failed to mark completed: %w", err)
	}

	// 10. Link the record a staff member created this account from, if any
	// (provision_record_person()). The account exists either way, so a failure
	// is logged and never fails the job. An account someone registered earlier
	// without verifying the address proves nothing about who holds it, so the
	// record stays unlinked: it links at sign-in once the address is verified.
	var linked int
	if !shouldLinkProvisionedRecord(existingUser) {
		log.Printf("[Job %d] Not linking a record: the existing account's email is not verified", job.ID)
	} else if err := w.dbPool.QueryRow(ctx,
		`SELECT metadata.link_provisioned_record($1::bigint)`, provisionID,
	).Scan(&linked); err != nil {
		log.Printf("[Job %d] Warning: failed to link the provisioned record: %v", job.ID, err)
	} else if linked > 0 {
		log.Printf("[Job %d] Linked %d record(s) to the new account", job.ID, linked)
	}

	duration := time.Since(startTime)
	log.Printf("[Job %d] User %s provisioned successfully in %v (Keycloak ID: %s)",
		job.ID, req.Email, duration, keycloakUserID)

	return nil
}

func (w *UserProvisionWorker) fetchProvisionRequest(ctx context.Context, id int64) (*provisionRequest, error) {
	var req provisionRequest
	var rolesJSON json.RawMessage

	err := w.dbPool.QueryRow(ctx, `
		SELECT id, email::TEXT, first_name, last_name, phone::TEXT,
		       to_json(initial_roles) AS initial_roles,
		       send_welcome_email, send_welcome_sms,
		       status, keycloak_user_id::TEXT,
		       requested_by::TEXT
		FROM metadata.user_provisioning
		WHERE id = $1
	`, id).Scan(
		&req.ID, &req.Email, &req.FirstName, &req.LastName, &req.Phone,
		&rolesJSON, &req.SendWelcomeEmail, &req.SendWelcomeSMS,
		&req.Status, &req.KeycloakUserID,
		&req.RequestedBy,
	)
	if err != nil {
		return nil, fmt.Errorf("provision request %d not found: %w", id, err)
	}

	if err := json.Unmarshal(rolesJSON, &req.InitialRoles); err != nil {
		return nil, fmt.Errorf("failed to parse initial_roles: %w", err)
	}

	return &req, nil
}

func (w *UserProvisionWorker) updateStatus(ctx context.Context, id int64, status string, errMsg *string) error {
	if errMsg != nil {
		_, err := w.dbPool.Exec(ctx, `
			UPDATE metadata.user_provisioning
			SET status = $2, error_message = $3
			WHERE id = $1
		`, id, status, *errMsg)
		return err
	}

	_, err := w.dbPool.Exec(ctx, `
		UPDATE metadata.user_provisioning
		SET status = $2
		WHERE id = $1
	`, id, status)
	return err
}

func (w *UserProvisionWorker) insertUserRecords(ctx context.Context, keycloakUserID string, req *provisionRequest) error {
	// Format display name using the same logic as format_public_display_name()
	displayName := formatPublicDisplayName(req.FirstName, req.LastName)
	fullName := req.FirstName + " " + req.LastName

	// Insert into civic_os_users (ON CONFLICT for idempotency)
	_, err := w.dbPool.Exec(ctx, `
		INSERT INTO metadata.civic_os_users (id, display_name)
		VALUES ($1, $2)
		ON CONFLICT (id) DO UPDATE SET
		    display_name = EXCLUDED.display_name,
		    updated_at = NOW()
	`, keycloakUserID, displayName)
	if err != nil {
		return fmt.Errorf("insert civic_os_users failed: %w", err)
	}

	// Insert into civic_os_users_private
	// This triggers auto-creation of notification_preferences
	phone := ""
	if req.Phone != nil {
		phone = *req.Phone
	}

	if phone != "" {
		_, err = w.dbPool.Exec(ctx, `
			INSERT INTO metadata.civic_os_users_private (id, display_name, email, phone, first_name, last_name)
			VALUES ($1, $2, $3::email_address, $4::phone_number, $5, $6)
			ON CONFLICT (id) DO UPDATE SET
			    display_name = EXCLUDED.display_name,
			    email = EXCLUDED.email,
			    phone = EXCLUDED.phone,
			    first_name = EXCLUDED.first_name,
			    last_name = EXCLUDED.last_name,
			    updated_at = NOW()
		`, keycloakUserID, fullName, req.Email, phone, req.FirstName, req.LastName)
	} else {
		_, err = w.dbPool.Exec(ctx, `
			INSERT INTO metadata.civic_os_users_private (id, display_name, email, first_name, last_name)
			VALUES ($1, $2, $3::email_address, $4, $5)
			ON CONFLICT (id) DO UPDATE SET
			    display_name = EXCLUDED.display_name,
			    email = EXCLUDED.email,
			    first_name = EXCLUDED.first_name,
			    last_name = EXCLUDED.last_name,
			    updated_at = NOW()
		`, keycloakUserID, fullName, req.Email, req.FirstName, req.LastName)
	}
	if err != nil {
		return fmt.Errorf("insert civic_os_users_private failed: %w", err)
	}

	return nil
}

func (w *UserProvisionWorker) insertUserRoles(ctx context.Context, keycloakUserID string, roleNames []string) error {
	for _, roleName := range roleNames {
		_, err := w.dbPool.Exec(ctx, `
			INSERT INTO metadata.user_roles (user_id, role_id, synced_at)
			SELECT $1, r.id, NOW()
			FROM metadata.roles r
			WHERE r.role_key = $2
			ON CONFLICT (user_id, role_id) DO UPDATE SET synced_at = NOW()
		`, keycloakUserID, roleName)
		if err != nil {
			return fmt.Errorf("insert user_role '%s' failed: %w", roleName, err)
		}
	}
	return nil
}

func (w *UserProvisionWorker) markCompleted(ctx context.Context, id int64, keycloakUserID string) error {
	_, err := w.dbPool.Exec(ctx, `
		UPDATE metadata.user_provisioning
		SET status = 'completed',
		    keycloak_user_id = $2,
		    completed_at = NOW()
		WHERE id = $1
	`, id, keycloakUserID)
	return err
}

// sendWelcomeNotification inserts a notification using the user_welcome template.
// This replaces the Keycloak "set password" email with a Civic OS notification
// that links to the login page (where social login buttons are visible).
func (w *UserProvisionWorker) sendWelcomeNotification(ctx context.Context, keycloakUserID string, req *provisionRequest) error {
	// Look up invited_by display name
	var invitedBy string
	if req.RequestedBy != nil {
		err := w.dbPool.QueryRow(ctx, `
			SELECT display_name FROM metadata.civic_os_users WHERE id = $1
		`, *req.RequestedBy).Scan(&invitedBy)
		if err != nil {
			// Non-fatal: template will render without invited_by
			log.Printf("[UserProvision] Warning: could not look up invited_by display name for %s: %v", *req.RequestedBy, err)
		}
	}

	// Build entity_data JSONB
	entityData := map[string]interface{}{
		"first_name":   req.FirstName,
		"last_name":    req.LastName,
		"display_name": formatPublicDisplayName(req.FirstName, req.LastName),
		"email":        req.Email,
	}
	if req.Phone != nil && *req.Phone != "" {
		entityData["phone"] = *req.Phone
	}
	if invitedBy != "" {
		entityData["invited_by"] = invitedBy
	}

	entityDataJSON, err := json.Marshal(entityData)
	if err != nil {
		return fmt.Errorf("failed to marshal entity data: %w", err)
	}

	// Build channels array based on which welcome options were selected
	var channels []string
	if req.SendWelcomeEmail {
		channels = append(channels, "email")
	}
	if req.SendWelcomeSMS {
		channels = append(channels, "sms")

		// Force-enable SMS notification preference for new user.
		// New users default to enabled=false, which would cause the
		// NotificationWorker to silently skip the SMS. Since the admin
		// explicitly checked "Send welcome SMS" and the user was just
		// created (no chance to set preferences yet), this is safe.
		_, err = w.dbPool.Exec(ctx, `
			UPDATE metadata.notification_preferences
			SET enabled = true
			WHERE user_id = $1 AND channel = 'sms'
		`, keycloakUserID)
		if err != nil {
			log.Printf("[UserProvision] Warning: failed to enable SMS preference for %s: %v", keycloakUserID, err)
			// Continue anyway - the notification will be inserted
		}
	}

	channelsLiteral := "{" + strings.Join(channels, ",") + "}"

	// INSERT directly into metadata.notifications
	// The enqueue_notification_job_trigger auto-enqueues the River job
	_, err = w.dbPool.Exec(ctx, `
		INSERT INTO metadata.notifications (
			user_id, template_name, entity_data, channels
		) VALUES (
			$1, 'user_welcome', $2::JSONB, $3::TEXT[]
		)
	`, keycloakUserID, string(entityDataJSON), channelsLiteral)
	if err != nil {
		return fmt.Errorf("failed to insert welcome notification: %w", err)
	}

	return nil
}

func (w *UserProvisionWorker) handleError(ctx context.Context, provisionID int64, jobID int64, step string, err error) error {
	errMsg := fmt.Sprintf("%s: %v", step, err)
	log.Printf("[Job %d] Error in step '%s' for provision %d: %v", jobID, step, provisionID, err)
	_ = w.updateStatus(ctx, provisionID, "failed", &errMsg)
	return fmt.Errorf("%s: %w", step, err) // Return error for retry
}

// formatPublicDisplayName formats "First Last" -> "First L."
// Mirrors the PostgreSQL format_public_display_name() function
// shouldLinkProvisionedRecord reports whether a record may be linked to the
// account a provisioning job used: one it created (CreateUser marks the email
// verified), or an existing account whose email Keycloak has verified.
func shouldLinkProvisionedRecord(existing *KeycloakUser) bool {
	return existing == nil || existing.EmailVerified
}

func formatPublicDisplayName(firstName, lastName string) string {
	firstName = strings.TrimSpace(firstName)
	lastName = strings.TrimSpace(lastName)

	if firstName == "" && lastName == "" {
		return "User"
	}
	if lastName == "" {
		return firstName
	}
	if firstName == "" {
		return string([]rune(strings.ToUpper(lastName))[0:1]) + "."
	}

	// Take first character of last name
	lastInitial := string([]rune(strings.ToUpper(lastName))[0:1])
	return firstName + " " + lastInitial + "."
}
