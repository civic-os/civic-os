// Copyright (C) 2023-2026 Civic OS, L3C. Licensed under AGPL-3.0-or-later.

package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log"
	"net/url"
	"os"
	"path"
	"strings"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/service/s3"
	"github.com/aws/smithy-go"
	"github.com/jackc/pgx/v5/pgxpool"
)

// ============================================================================
// File Reconcile Cron (issue #141, v0.87.0; deleted files, issue #165, v0.97.0)
//
// A file attached on a Create page is uploaded before its record exists, so it is
// staged as {entity_type}/_new/{file_id}/... with metadata.files.entity_id = ''. Each
// tick this job:
//   1. claims staged files that a record references: copies the original and its
//      thumbnails to {entity_type}/{entity_id}/{file_id}/, claims the row in one guarded
//      statement (metadata.claim_file), then deletes the old objects;
//   2. deletes staged files nothing has referenced for FILE_ORPHAN_TTL (row first, then
//      objects);
//   3. deletes linked photo galleries that no column holds any more, a day after their last
//      change (metadata.delete_orphaned_galleries); their image rows cascade;
//   4. marks deleted (reason unreferenced) the claimed files that no foreign key holds any
//      more (metadata.mark_unreferenced_files): a replaced or cleared file, the files of a
//      deleted record, or the images of a gallery step 3 deleted. Their rows stay as
//      soft-deleted records;
//   5. deletes the objects of deleted files: reason 'deleted' at once, others after
//      FILE_ORPHAN_TTL (metadata.files_to_purge), then records the purge
//      (metadata.mark_file_purged) only when every key is gone;
//   6. sweeps objects left under {type}/_new/ by interrupted moves or failed uploads;
//   7. deletes metadata.file_upload_requests rows older than 24 hours.
//
// Like GalleryCleanupCron, a Go ticker in the consolidated worker only, not a River
// periodic job. Design: docs/notes/FILE_RECONCILE_DESIGN.md.
// ============================================================================

const (
	defaultFileReconcileInterval = 5 * time.Minute
	defaultFileOrphanTTL         = 7 * 24 * time.Hour
	minFileOrphanTTL             = time.Hour
	fileReconcileBatch           = 100
	strayObjectScanLimit         = 1000
	staleUploadRequestAge        = 24 * time.Hour
	markUnreferencedBatch        = 500
	orphanedGalleryBatch         = 500
)

// fileReconcileConfig reads FILE_RECONCILE_INTERVAL (Go duration, "0" disables) and FILE_ORPHAN_TTL
// (Go duration, at least 1h). An unreadable value falls back to its default and is logged.
func fileReconcileConfig(getenv func(string) string) (interval, ttl time.Duration) {
	interval = defaultFileReconcileInterval
	if v := strings.TrimSpace(getenv("FILE_RECONCILE_INTERVAL")); v != "" {
		if v == "0" {
			interval = 0
		} else if d, err := time.ParseDuration(v); err != nil || d < 0 {
			log.Printf("[FileReconcile] Invalid FILE_RECONCILE_INTERVAL %q, using %s", v, defaultFileReconcileInterval)
		} else {
			interval = d
		}
	}
	ttl = defaultFileOrphanTTL
	if v := strings.TrimSpace(getenv("FILE_ORPHAN_TTL")); v != "" {
		if d, err := time.ParseDuration(v); err != nil || d < minFileOrphanTTL {
			log.Printf("[FileReconcile] Invalid FILE_ORPHAN_TTL %q (a duration of at least %s), using %s", v, minFileOrphanTTL, defaultFileOrphanTTL)
		} else {
			ttl = d
		}
	}
	return interval, ttl
}

// fileKeys are a file's object keys: the original and up to three thumbnails ("" when absent).
type fileKeys struct {
	Original, Small, Medium, Large string
}

func (k fileKeys) list() []string {
	out := []string{}
	for _, key := range []string{k.Original, k.Small, k.Medium, k.Large} {
		if key != "" {
			out = append(out, key)
		}
	}
	return out
}

// claimedKeys maps a staged file's keys to its record's folder, keeping each object's
// name: Issue/_new/f1/original.png -> Issue/42/f1/original.png, and the legacy id-less
// Issue//f1/thumb-small.jpg -> Issue/42/f1/thumb-small.jpg.
func claimedKeys(entityType, entityID, fileID string, keys fileKeys) fileKeys {
	move := func(key string) string {
		if key == "" {
			return ""
		}
		return fmt.Sprintf("%s/%s/%s/%s", entityType, entityID, fileID, path.Base(key))
	}
	return fileKeys{move(keys.Original), move(keys.Small), move(keys.Medium), move(keys.Large)}
}

// stagedFileID returns the file id of an object under {type}/_new/{file_id}/...
func stagedFileID(key string) (string, bool) {
	parts := strings.Split(key, "/")
	if len(parts) < 4 || parts[1] != stagedEntityID || parts[2] == "" || parts[0] == "" {
		return "", false
	}
	return parts[2], true
}

// copySource is the x-amz-copy-source value: bucket/key with each segment URL-escaped.
func copySource(bucket, key string) string {
	segments := strings.Split(key, "/")
	for i, s := range segments {
		segments[i] = url.PathEscape(s)
	}
	return url.PathEscape(bucket) + "/" + strings.Join(segments, "/")
}

// stagedEntityID is the key segment for a file uploaded before its record exists (a Create page).
// The file's metadata.files row keeps entity_id ” until it is claimed for its record (issue #141,
// docs/notes/FILE_RECONCILE_DESIGN.md). The key is built by metadata._file_object_key() since v0.88.0.
const stagedEntityID = "_new"

// unclaimedReference is one row of metadata.unclaimed_file_references().
type unclaimedReference struct {
	FileID, Table, Column, EntityID, Bucket string
	Keys                                    fileKeys
	SeenUpdatedAt                           time.Time
}

// orphanedFile is one row deleted by metadata.delete_orphaned_staged_files().
type orphanedFile struct {
	FileID, Bucket string
	Keys           fileKeys
}

// fileToPurge is one row of metadata.files_to_purge(): a deleted file whose objects are due for deletion.
type fileToPurge struct {
	FileID, Bucket string
	Keys           fileKeys
}

// stagedObject is an object found under {type}/_new/.
type stagedObject struct {
	Key          string
	LastModified time.Time
}

// fileReconcileDB is the job's database side (metadata.* functions of v0-87-0-file-reconcile and
// v0-97-0-file-soft-delete).
type fileReconcileDB interface {
	UnclaimedReferences(ctx context.Context, limit int) ([]unclaimedReference, error)
	ClaimFile(ctx context.Context, ref unclaimedReference, keys fileKeys) (string, error)
	DeleteOrphanedStagedFiles(ctx context.Context, ttl time.Duration, limit int) ([]orphanedFile, error)
	StagedFileStates(ctx context.Context, ids []string) (map[string]bool, error)
	DeleteStaleUploadRequests(ctx context.Context, age time.Duration) (int, error)
	DeleteOrphanedGalleries(ctx context.Context, limit int) (int, error)
	MarkUnreferencedFiles(ctx context.Context, limit int) (int, error)
	FilesToPurge(ctx context.Context, grace time.Duration, limit int) ([]fileToPurge, error)
	MarkFilePurged(ctx context.Context, fileID, originalKey string) (bool, error)
}

// fileObjectStore is the job's S3 side. Delete succeeds for a key that is already gone.
type fileObjectStore interface {
	Copy(ctx context.Context, bucket, from, to string) error
	Delete(ctx context.Context, bucket, key string) error
	ListStaged(ctx context.Context, bucket string, limit int) ([]stagedObject, error)
}

// FileReconcileCron claims staged files for their records and cleans up orphans.
type FileReconcileCron struct {
	db       fileReconcileDB
	store    fileObjectStore
	bucket   string
	interval time.Duration
	ttl      time.Duration
	now      func() time.Time
	done     chan bool
}

// NewFileReconcileCron builds the job over the worker's pool and S3 client.
func NewFileReconcileCron(dbPool *pgxpool.Pool, s3Client *s3.Client, bucket string, interval, ttl time.Duration) *FileReconcileCron {
	return &FileReconcileCron{
		db:       &pgFileReconcileDB{pool: dbPool},
		store:    &s3FileObjectStore{client: s3Client},
		bucket:   bucket,
		interval: interval,
		ttl:      ttl,
		now:      time.Now,
	}
}

// Start runs one tick at once, then one every interval. An interval of 0 disables the job.
func (c *FileReconcileCron) Start(ctx context.Context) {
	if c.interval <= 0 {
		log.Println("[FileReconcile] Disabled (FILE_RECONCILE_INTERVAL=0)")
		return
	}
	// The goroutine keeps its own copy: Stop nils c.done after closing it.
	done := make(chan bool)
	c.done = done
	go func() {
		c.RunTick(ctx)
		ticker := time.NewTicker(c.interval)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				c.RunTick(ctx)
			case <-done:
				return
			case <-ctx.Done():
				return
			}
		}
	}()
	log.Printf("[FileReconcile] Started - every %s, orphan TTL %s", c.interval, c.ttl)
}

// Stop ends the ticker goroutine.
func (c *FileReconcileCron) Stop() {
	if c.done != nil {
		close(c.done)
		c.done = nil
	}
	log.Println("[FileReconcile] Stopped")
}

// runFileReconcile is `consolidated-worker file-reconcile [--dry-run]`: it runs one tick with the
// worker's FILE_ORPHAN_TTL, S3 and database settings, prints what it did, and exits 1 when a step
// failed (a delete that will be retried is not a failure). FILE_RECONCILE_INTERVAL does not apply.
// --dry-run changes nothing: it counts the galleries a tick would delete, the files it would mark
// unreferenced and the files whose objects are due for deletion, in a transaction it rolls back, and
// touches no object.
func runFileReconcile(args []string) int {
	fs := flag.NewFlagSet("file-reconcile", flag.ContinueOnError)
	dryRun := fs.Bool("dry-run", false, "count what a tick would mark and purge without changing anything")
	if err := fs.Parse(args); err != nil || fs.NArg() > 0 {
		fmt.Fprintln(os.Stderr, "usage: consolidated-worker file-reconcile [--dry-run]")
		return 2
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, getEnv("DATABASE_URL", ""))
	if err != nil {
		log.Printf("[file-reconcile] database: %v", err)
		return 1
	}
	defer pool.Close()

	_, ttl := fileReconcileConfig(os.Getenv)
	if *dryRun {
		galleries, marked, due, err := fileReconcileDryRun(ctx, pool, ttl)
		if err != nil {
			log.Printf("[file-reconcile] dry run: %v", err)
			return 1
		}
		fmt.Fprintf(os.Stdout, "dry_run=true would_delete_galleries=%d would_mark_unreferenced=%d would_purge=%d\n", galleries, marked, due)
		return 0
	}
	cron := NewFileReconcileCron(pool, initializeS3Client(ctx).S3Client, getEnv("S3_BUCKET", "civic-os-files"), 0, ttl)
	st := cron.RunTick(ctx)
	fmt.Fprintf(os.Stdout, "claimed=%d claimed_elsewhere=%d stale=%d unreferenced=%d copy_failed=%d orphans_deleted=%d galleries_deleted=%d marked_unreferenced=%d purged=%d purge_failed=%d stray_objects_deleted=%d upload_requests_deleted=%d errors=%d\n",
		st.Claimed, st.ClaimedElsewhere, st.Stale, st.Unreferenced, st.CopyFailed, st.OrphansDeleted,
		st.GalleriesDeleted, st.MarkedUnreferenced, st.Purged, st.PurgeFailed, st.StrayObjectsDeleted, st.UploadRequestsDeleted, st.Errors)
	if st.Errors > 0 {
		return 1
	}
	return 0
}

// fileReconcileDryRun counts, inside a transaction it always rolls back, the linked galleries no
// column holds (which a tick deletes), the claimed files no foreign key holds once they are gone
// (which a tick marks unreferenced; all of them, not one batch) and the deleted files whose objects
// a tick would delete now: explicit deletes, and automatic ones past the grace. Files it would newly
// mark are not counted as due: they wait out the grace first.
func fileReconcileDryRun(ctx context.Context, pool *pgxpool.Pool, grace time.Duration) (int, int, int, error) {
	tx, err := pool.Begin(ctx)
	if err != nil {
		return 0, 0, 0, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	var galleries, marked, due int
	if err := tx.QueryRow(ctx, `SELECT metadata.delete_orphaned_galleries(2147483647)`).Scan(&galleries); err != nil {
		return 0, 0, 0, err
	}
	if err := tx.QueryRow(ctx, `SELECT metadata.mark_unreferenced_files(2147483647)`).Scan(&marked); err != nil {
		return 0, 0, 0, err
	}
	if err := tx.QueryRow(ctx,
		`SELECT count(*) FROM metadata.files_to_purge(make_interval(secs => $1), 2147483647)`,
		grace.Seconds()).Scan(&due); err != nil {
		return 0, 0, 0, err
	}
	return galleries, marked, due, nil
}

// tickStats counts what one tick did, for its log line.
type tickStats struct {
	Claimed, ClaimedElsewhere, Stale, Unreferenced, CopyFailed int
	OrphansDeleted, StrayObjectsDeleted, UploadRequestsDeleted int
	GalleriesDeleted, MarkedUnreferenced, Purged, PurgeFailed  int
	Errors                                                     int
}

// RunTick runs the seven steps once. Each step logs and skips its own failures, so one
// bad file or an S3 outage never stops the others.
func (c *FileReconcileCron) RunTick(ctx context.Context) tickStats {
	var st tickStats

	refs, err := c.db.UnclaimedReferences(ctx, fileReconcileBatch)
	if err != nil {
		log.Printf("[FileReconcile] Error reading unclaimed file references: %v", err)
		st.Errors++
	}
	for _, ref := range refs {
		switch outcome := c.claimOne(ctx, ref); outcome {
		case "claimed":
			st.Claimed++
		case "claimed_elsewhere":
			st.ClaimedElsewhere++
		case "stale":
			st.Stale++
		case "unreferenced":
			st.Unreferenced++
		case "copy_failed":
			st.CopyFailed++
		default:
			st.Errors++
		}
	}

	orphans, err := c.db.DeleteOrphanedStagedFiles(ctx, c.ttl, fileReconcileBatch)
	if err != nil {
		log.Printf("[FileReconcile] Error deleting orphaned staged files: %v", err)
		st.Errors++
	}
	for _, o := range orphans {
		c.deleteKeys(ctx, o.Bucket, o.Keys.list())
		st.OrphansDeleted++
	}

	// Before the mark: a deleted gallery's images lose their junction rows, so this tick marks them.
	st.GalleriesDeleted, err = c.db.DeleteOrphanedGalleries(ctx, orphanedGalleryBatch)
	if err != nil {
		log.Printf("[FileReconcile] Error deleting orphaned galleries: %v", err)
		st.Errors++
	}

	st.MarkedUnreferenced, err = c.db.MarkUnreferencedFiles(ctx, markUnreferencedBatch)
	if err != nil {
		log.Printf("[FileReconcile] Error marking unreferenced files: %v", err)
		st.Errors++
	}

	due, err := c.db.FilesToPurge(ctx, c.ttl, fileReconcileBatch)
	if err != nil {
		log.Printf("[FileReconcile] Error reading files to purge: %v", err)
		st.Errors++
	}
	for _, f := range due {
		switch c.purgeOne(ctx, f) {
		case "purged":
			st.Purged++
		case "delete_failed":
			st.PurgeFailed++
		case "error":
			st.Errors++
		}
	}

	st.StrayObjectsDeleted, err = c.sweepStrayObjects(ctx)
	if err != nil {
		log.Printf("[FileReconcile] Error sweeping staged objects: %v", err)
		st.Errors++
	}

	st.UploadRequestsDeleted, err = c.db.DeleteStaleUploadRequests(ctx, staleUploadRequestAge)
	if err != nil {
		log.Printf("[FileReconcile] Error deleting stale upload requests: %v", err)
		st.Errors++
	}

	if st != (tickStats{}) {
		log.Printf("[FileReconcile] Tick: claimed %d, claimed elsewhere %d, stale %d, unreferenced %d, copy failed %d; orphans deleted %d; galleries deleted %d, marked unreferenced %d, purged %d, purge failed %d; stray objects deleted %d, upload requests deleted %d; errors %d",
			st.Claimed, st.ClaimedElsewhere, st.Stale, st.Unreferenced, st.CopyFailed,
			st.OrphansDeleted, st.GalleriesDeleted, st.MarkedUnreferenced, st.Purged, st.PurgeFailed,
			st.StrayObjectsDeleted, st.UploadRequestsDeleted, st.Errors)
	}
	return st
}

// claimOne moves one staged file to its record: copy, claim, then delete the old objects.
// It returns claim_file's outcome, "copy_failed", or "error".
func (c *FileReconcileCron) claimOne(ctx context.Context, ref unclaimedReference) string {
	target := claimedKeys(ref.Table, ref.EntityID, ref.FileID, ref.Keys)
	from, to := ref.Keys.list(), target.list()

	copied := []string{}
	for i := range from {
		if err := c.store.Copy(ctx, ref.Bucket, from[i], to[i]); err != nil {
			log.Printf("[FileReconcile] File %s: copy %s -> %s failed: %v", ref.FileID, from[i], to[i], err)
			c.deleteKeys(ctx, ref.Bucket, copied)
			return "copy_failed"
		}
		copied = append(copied, to[i])
	}

	outcome, err := c.db.ClaimFile(ctx, ref, target)
	if err != nil {
		log.Printf("[FileReconcile] File %s: claim failed: %v", ref.FileID, err)
		c.deleteKeys(ctx, ref.Bucket, copied)
		return "error"
	}
	switch outcome {
	case "claimed":
		c.deleteKeys(ctx, ref.Bucket, from)
		log.Printf("[FileReconcile] File %s claimed for %s %s (%s)", ref.FileID, ref.Table, ref.EntityID, ref.Column)
	case "claimed_elsewhere":
		// Another worker moved it to the same keys: the copies are the live objects.
	default: // stale, unreferenced
		c.deleteKeys(ctx, ref.Bucket, copied)
	}
	return outcome
}

// purgeOne deletes a deleted file's objects, then records the purge. A key that fails to delete
// leaves the row unpurged, so the next tick tries every key again (a key already gone counts as
// deleted). It returns "purged", "changed" (the row's keys changed since it was read: the next
// tick reads them again), "delete_failed", or "error".
func (c *FileReconcileCron) purgeOne(ctx context.Context, f fileToPurge) string {
	for _, key := range f.Keys.list() {
		if err := c.store.Delete(ctx, f.Bucket, key); err != nil {
			log.Printf("[FileReconcile] File %s: delete %s failed, purge retried next tick: %v", f.FileID, key, err)
			return "delete_failed"
		}
	}
	ok, err := c.db.MarkFilePurged(ctx, f.FileID, f.Keys.Original)
	if err != nil {
		log.Printf("[FileReconcile] File %s: recording the purge failed: %v", f.FileID, err)
		return "error"
	}
	if !ok {
		log.Printf("[FileReconcile] File %s: keys changed or restored before the purge was recorded", f.FileID)
		return "changed"
	}
	log.Printf("[FileReconcile] File %s: objects deleted", f.FileID)
	return "purged"
}

// sweepStrayObjects deletes objects under {type}/_new/ that no staged row owns: those of
// claimed rows at once (an interrupted move), and those without a row once older than the
// TTL (an upload whose row was never created, or an orphan whose objects failed to delete).
func (c *FileReconcileCron) sweepStrayObjects(ctx context.Context) (int, error) {
	objects, err := c.store.ListStaged(ctx, c.bucket, strayObjectScanLimit)
	if err != nil || len(objects) == 0 {
		return 0, err
	}
	ids := []string{}
	seen := map[string]bool{}
	for _, o := range objects {
		if id, ok := stagedFileID(o.Key); ok && !seen[id] {
			seen[id] = true
			ids = append(ids, id)
		}
	}
	states, err := c.db.StagedFileStates(ctx, ids)
	if err != nil {
		return 0, err
	}
	cutoff := c.now().Add(-c.ttl)
	deleted := 0
	for _, o := range objects {
		id, ok := stagedFileID(o.Key)
		if !ok {
			continue
		}
		claimed, hasRow := states[id]
		if hasRow && !claimed {
			continue // still staged: its row owns it
		}
		if !hasRow && !o.LastModified.Before(cutoff) {
			continue // an upload may still be creating its row
		}
		if err := c.store.Delete(ctx, c.bucket, o.Key); err != nil {
			log.Printf("[FileReconcile] Delete %s failed: %v", o.Key, err)
			continue
		}
		deleted++
	}
	return deleted, nil
}

func (c *FileReconcileCron) deleteKeys(ctx context.Context, bucket string, keys []string) {
	for _, key := range keys {
		if err := c.store.Delete(ctx, bucket, key); err != nil {
			log.Printf("[FileReconcile] Delete %s failed: %v", key, err)
		}
	}
}

// ============================================================================
// PostgreSQL side
// ============================================================================

type pgFileReconcileDB struct {
	pool *pgxpool.Pool
}

func (p *pgFileReconcileDB) UnclaimedReferences(ctx context.Context, limit int) ([]unclaimedReference, error) {
	rows, err := p.pool.Query(ctx, `
		SELECT file_id::text, table_name::text, column_name::text, entity_id, s3_bucket, s3_original_key,
		       COALESCE(s3_thumbnail_small_key, ''), COALESCE(s3_thumbnail_medium_key, ''),
		       COALESCE(s3_thumbnail_large_key, ''), seen_updated_at
		FROM metadata.unclaimed_file_references($1)`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []unclaimedReference{}
	for rows.Next() {
		var r unclaimedReference
		if err := rows.Scan(&r.FileID, &r.Table, &r.Column, &r.EntityID, &r.Bucket, &r.Keys.Original,
			&r.Keys.Small, &r.Keys.Medium, &r.Keys.Large, &r.SeenUpdatedAt); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

func nullIfEmpty(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

func (p *pgFileReconcileDB) ClaimFile(ctx context.Context, ref unclaimedReference, keys fileKeys) (string, error) {
	var outcome string
	err := p.pool.QueryRow(ctx,
		`SELECT metadata.claim_file($1::uuid, $2::name, $3::name, $4, $5, $6, $7, $8, $9)`,
		ref.FileID, ref.Table, ref.Column, ref.EntityID, ref.SeenUpdatedAt,
		keys.Original, nullIfEmpty(keys.Small), nullIfEmpty(keys.Medium), nullIfEmpty(keys.Large),
	).Scan(&outcome)
	return outcome, err
}

func (p *pgFileReconcileDB) DeleteOrphanedStagedFiles(ctx context.Context, ttl time.Duration, limit int) ([]orphanedFile, error) {
	rows, err := p.pool.Query(ctx, `
		SELECT file_id::text, s3_bucket, s3_original_key, COALESCE(s3_thumbnail_small_key, ''),
		       COALESCE(s3_thumbnail_medium_key, ''), COALESCE(s3_thumbnail_large_key, '')
		FROM metadata.delete_orphaned_staged_files(make_interval(secs => $1), $2)`, ttl.Seconds(), limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []orphanedFile{}
	for rows.Next() {
		var o orphanedFile
		if err := rows.Scan(&o.FileID, &o.Bucket, &o.Keys.Original, &o.Keys.Small, &o.Keys.Medium, &o.Keys.Large); err != nil {
			return nil, err
		}
		out = append(out, o)
	}
	return out, rows.Err()
}

func (p *pgFileReconcileDB) StagedFileStates(ctx context.Context, ids []string) (map[string]bool, error) {
	states := map[string]bool{}
	valid := []string{}
	for _, id := range ids {
		if isUUID(id) {
			valid = append(valid, id)
		}
	}
	if len(valid) == 0 {
		return states, nil
	}
	rows, err := p.pool.Query(ctx, `SELECT file_id::text, claimed FROM metadata.staged_file_states($1::uuid[])`, valid)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		var claimed bool
		if err := rows.Scan(&id, &claimed); err != nil {
			return nil, err
		}
		states[id] = claimed
	}
	return states, rows.Err()
}

func (p *pgFileReconcileDB) DeleteStaleUploadRequests(ctx context.Context, age time.Duration) (int, error) {
	var n int
	err := p.pool.QueryRow(ctx, `SELECT metadata.delete_stale_upload_requests(make_interval(secs => $1))`, age.Seconds()).Scan(&n)
	return n, err
}

func (p *pgFileReconcileDB) DeleteOrphanedGalleries(ctx context.Context, limit int) (int, error) {
	var n int
	err := p.pool.QueryRow(ctx, `SELECT metadata.delete_orphaned_galleries($1)`, limit).Scan(&n)
	return n, err
}

func (p *pgFileReconcileDB) MarkUnreferencedFiles(ctx context.Context, limit int) (int, error) {
	var n int
	err := p.pool.QueryRow(ctx, `SELECT metadata.mark_unreferenced_files($1)`, limit).Scan(&n)
	return n, err
}

func (p *pgFileReconcileDB) FilesToPurge(ctx context.Context, grace time.Duration, limit int) ([]fileToPurge, error) {
	rows, err := p.pool.Query(ctx, `
		SELECT file_id::text, s3_bucket, s3_original_key, COALESCE(s3_thumbnail_small_key, ''),
		       COALESCE(s3_thumbnail_medium_key, ''), COALESCE(s3_thumbnail_large_key, '')
		FROM metadata.files_to_purge(make_interval(secs => $1), $2)`, grace.Seconds(), limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []fileToPurge{}
	for rows.Next() {
		var f fileToPurge
		if err := rows.Scan(&f.FileID, &f.Bucket, &f.Keys.Original, &f.Keys.Small, &f.Keys.Medium, &f.Keys.Large); err != nil {
			return nil, err
		}
		out = append(out, f)
	}
	return out, rows.Err()
}

func (p *pgFileReconcileDB) MarkFilePurged(ctx context.Context, fileID, originalKey string) (bool, error) {
	var ok bool
	err := p.pool.QueryRow(ctx, `SELECT metadata.mark_file_purged($1::uuid, $2)`, fileID, originalKey).Scan(&ok)
	return ok, err
}

// isUUID accepts the canonical 8-4-4-4-12 hex form, so a stray object name never reaches a uuid cast.
func isUUID(s string) bool {
	if len(s) != 36 {
		return false
	}
	for i, r := range s {
		switch i {
		case 8, 13, 18, 23:
			if r != '-' {
				return false
			}
		default:
			if !strings.ContainsRune("0123456789abcdefABCDEF", r) {
				return false
			}
		}
	}
	return true
}

// ============================================================================
// S3 side
// ============================================================================

type s3FileObjectStore struct {
	client *s3.Client
}

// Copy copies an object, keeping its content type. The copy is private (the default ACL): only
// staged Create-page uploads are copied, and those are never public files (static assets are uploaded
// with their record's id, so they are never staged). Since v0.88.0; before, every copy was public-read.
func (s *s3FileObjectStore) Copy(ctx context.Context, bucket, from, to string) error {
	_, err := s.client.CopyObject(ctx, reconcileCopyInput(bucket, from, to))
	return err
}

func reconcileCopyInput(bucket, from, to string) *s3.CopyObjectInput {
	return &s3.CopyObjectInput{
		Bucket:     aws.String(bucket),
		CopySource: aws.String(copySource(bucket, from)),
		Key:        aws.String(to),
	}
}

// Delete deletes an object. A key that is already gone counts as deleted: S3 answers 204 for it,
// and a store that reports NoSuchKey or NotFound instead is treated the same.
func (s *s3FileObjectStore) Delete(ctx context.Context, bucket, key string) error {
	_, err := s.client.DeleteObject(ctx, &s3.DeleteObjectInput{Bucket: aws.String(bucket), Key: aws.String(key)})
	if isMissingObject(err) {
		return nil
	}
	return err
}

func isMissingObject(err error) bool {
	var apiErr smithy.APIError
	return errors.As(err, &apiErr) && (apiErr.ErrorCode() == "NoSuchKey" || apiErr.ErrorCode() == "NotFound")
}

// ListStaged lists objects under every {type}/_new/ prefix, up to limit objects.
func (s *s3FileObjectStore) ListStaged(ctx context.Context, bucket string, limit int) ([]stagedObject, error) {
	out := []stagedObject{}
	top := s3.NewListObjectsV2Paginator(s.client, &s3.ListObjectsV2Input{Bucket: aws.String(bucket), Delimiter: aws.String("/")})
	for top.HasMorePages() && len(out) < limit {
		page, err := top.NextPage(ctx)
		if err != nil {
			return out, err
		}
		for _, p := range page.CommonPrefixes {
			if p.Prefix == nil {
				continue
			}
			staged := s3.NewListObjectsV2Paginator(s.client, &s3.ListObjectsV2Input{
				Bucket: aws.String(bucket),
				Prefix: aws.String(*p.Prefix + stagedEntityID + "/"),
			})
			for staged.HasMorePages() && len(out) < limit {
				sp, err := staged.NextPage(ctx)
				if err != nil {
					return out, err
				}
				for _, o := range sp.Contents {
					if o.Key == nil || len(out) >= limit {
						continue
					}
					var modified time.Time
					if o.LastModified != nil {
						modified = *o.LastModified
					}
					out = append(out, stagedObject{Key: *o.Key, LastModified: modified})
				}
			}
			if len(out) >= limit {
				break
			}
		}
	}
	return out, nil
}
