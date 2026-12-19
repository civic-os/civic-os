package main

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/service/s3"
	"github.com/aws/aws-sdk-go-v2/service/s3/types"
	"github.com/h2non/bimg"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/riverqueue/river"
)

// ============================================================================
// Job Definition: Thumbnail Generation
// ============================================================================

// ThumbnailArgs defines the arguments for generating thumbnails
// Only contains file_id; worker queries metadata.files for all file metadata
type ThumbnailArgs struct {
	FileID string `json:"file_id"`
}

// Kind returns the job type identifier for River routing
func (ThumbnailArgs) Kind() string {
	return "thumbnail_generate"
}

// InsertOpts specifies River job insertion options
func (ThumbnailArgs) InsertOpts() river.InsertOpts {
	return river.InsertOpts{
		Queue:       "thumbnails",
		MaxAttempts: 25,
		Priority:    1,
	}
}

// ============================================================================
// Thumbnail Configuration
// ============================================================================

// ThumbnailSize defines a thumbnail size configuration
type ThumbnailSize struct {
	Name    string // "small", "medium", "large"
	Width   int
	Height  int
	Quality int
}

var thumbnailSizes = []ThumbnailSize{
	{Name: "small", Width: 150, Height: 150, Quality: 80},
	{Name: "medium", Width: 400, Height: 400, Quality: 85},
	{Name: "large", Width: 800, Height: 800, Quality: 90},
}

// ============================================================================
// Worker Implementation: Thumbnail Worker
// ============================================================================

// ThumbnailWorker implements River's Worker interface for thumbnail generation
type ThumbnailWorker struct {
	river.WorkerDefaults[ThumbnailArgs]
	s3Client *s3.Client
	dbPool   *pgxpool.Pool
}

// Work executes the thumbnail generation job
func (w *ThumbnailWorker) Work(ctx context.Context, job *river.Job[ThumbnailArgs]) error {
	startTime := time.Now()
	log.Printf("[Job %d] Starting thumbnail generation job (attempt %d/%d)", job.ID, job.Attempt, job.MaxAttempts)

	// Query database for file metadata (single source of truth)
	var bucket, s3Key, fileType string
	var isPublic, deleted bool
	query := `SELECT s3_bucket, s3_original_key, file_type, is_public, deleted_at IS NOT NULL FROM metadata.files WHERE id = $1`
	err := w.dbPool.QueryRow(ctx, query, job.Args.FileID).Scan(&bucket, &s3Key, &fileType, &isPublic, &deleted)
	if err != nil {
		log.Printf("[Job %d] Error querying file metadata: %v", job.ID, err)
		return fmt.Errorf("failed to query file metadata from database: %w", err)
	}
	// A deleted file needs no thumbnails; its purge waits for this job to end (v0.97.0).
	if deleted {
		log.Printf("[Job %d] File %s is deleted, no thumbnails generated", job.ID, job.Args.FileID)
		return nil
	}
	log.Printf("[Job %d] File: %s (type: %s, bucket: %s)", job.ID, s3Key, fileType, bucket)

	// Download original file from S3
	log.Printf("[Job %d] Downloading original from S3...", job.ID)
	fileData, err := w.downloadFromS3(ctx, bucket, s3Key)
	if err != nil {
		log.Printf("[Job %d] Error downloading file: %v", job.ID, err)
		return fmt.Errorf("failed to download file from S3: %w", err)
	}
	log.Printf("[Job %d] ✓ Downloaded %d bytes", job.ID, len(fileData))

	// Generate thumbnails based on file type
	var thumbnailKeys map[string]string
	if isPDFType(fileType) {
		thumbnailKeys, err = w.generatePDFThumbnails(ctx, job.ID, fileData, s3Key, bucket, isPublic)
	} else {
		thumbnailKeys, err = w.generateImageThumbnails(ctx, job.ID, fileData, s3Key, bucket, isPublic)
	}

	if err != nil {
		log.Printf("[Job %d] Error generating thumbnails: %v", job.ID, err)
		// River retries the job; only the last attempt records the failure. ('error' is not an allowed
		// status, so this used to fail silently and leave the file 'pending' for good.)
		if job.Attempt >= job.MaxAttempts {
			if uerr := w.updateThumbnailStatus(ctx, job.Args.FileID, "failed", nil); uerr != nil {
				log.Printf("[Job %d] Error recording failed status: %v", job.ID, uerr)
			}
		}
		return fmt.Errorf("failed to generate thumbnails: %w", err)
	}

	// Update database with thumbnail keys and completed status
	err = w.updateThumbnailStatus(ctx, job.Args.FileID, "completed", thumbnailKeys)
	if err != nil {
		log.Printf("[Job %d] Error updating database: %v", job.ID, err)
		return fmt.Errorf("failed to update database: %w", err)
	}

	duration := time.Since(startTime)
	log.Printf("[Job %d] ✓ Completed successfully in %v", job.ID, duration)

	return nil
}

// isPDFType checks if a file type string represents a PDF.
// The database stores full MIME types from the browser (e.g., "application/pdf")
// but we also handle the short name "pdf" for robustness.
func isPDFType(fileType string) bool {
	ft := strings.ToLower(strings.TrimSpace(fileType))
	return ft == "application/pdf" || ft == "application/x-pdf" || ft == "pdf"
}

// generateImageThumbnails creates thumbnails for image files using bimg (libvips)
func (w *ThumbnailWorker) generateImageThumbnails(ctx context.Context, jobID int64, imageData []byte, originalKey, bucket string, isPublic bool) (map[string]string, error) {
	thumbnailKeys := make(map[string]string)
	basePath := filepath.Dir(originalKey)

	for _, size := range thumbnailSizes {
		log.Printf("[Job %d] Generating %s thumbnail (%dx%d)...", jobID, size.Name, size.Width, size.Height)

		// Generate thumbnail with proper centering and background handling
		options := bimg.Options{
			Width:      size.Width,
			Height:     size.Height,
			Embed:      true,                               // Maintain aspect ratio, center within dimensions
			Gravity:    bimg.GravityCentre,                 // Center the image
			Background: bimg.Color{R: 255, G: 255, B: 255}, // White background for transparent areas
			Type:       bimg.JPEG,
			Quality:    size.Quality,
		}

		thumbnail, err := bimg.NewImage(imageData).Process(options)
		if err != nil {
			return nil, fmt.Errorf("failed to generate %s thumbnail: %w", size.Name, err)
		}

		// Upload to S3
		// Expected format: {entity_type}/{entity_id}/{file_id}/thumb-{size}.jpg
		thumbnailKey := fmt.Sprintf("%s/thumb-%s.jpg", basePath, size.Name)
		err = w.uploadToS3(ctx, bucket, thumbnailKey, thumbnail, isPublic)
		if err != nil {
			return nil, fmt.Errorf("failed to upload %s thumbnail: %w", size.Name, err)
		}

		thumbnailKeys[fmt.Sprintf("thumbnail_%s_key", size.Name)] = thumbnailKey
		log.Printf("[Job %d] ✓ %s thumbnail uploaded: %s", jobID, size.Name, thumbnailKey)
	}

	return thumbnailKeys, nil
}

// generatePDFThumbnails creates thumbnails for PDF files (first page only)
func (w *ThumbnailWorker) generatePDFThumbnails(ctx context.Context, jobID int64, pdfData []byte, originalKey, bucket string, isPublic bool) (map[string]string, error) {
	log.Printf("[Job %d] Converting PDF first page to image...", jobID)

	// Write PDF to temp file
	tempPDF, err := os.CreateTemp("", "pdf-*.pdf")
	if err != nil {
		return nil, fmt.Errorf("failed to create temp PDF file: %w", err)
	}
	defer os.Remove(tempPDF.Name())
	defer tempPDF.Close()

	if _, err := tempPDF.Write(pdfData); err != nil {
		return nil, fmt.Errorf("failed to write temp PDF: %w", err)
	}
	tempPDF.Close()

	// Use pdftoppm to convert first page to PNG image
	// PNG is used instead of PPM because bimg/libvips on Alpine may not
	// include a PPM loader, whereas PNG is universally supported.
	tempImage := tempPDF.Name() + ".png"
	defer os.Remove(tempImage)

	cmd := exec.Command("pdftoppm", "-png", "-f", "1", "-l", "1", "-singlefile", "-r", "300", tempPDF.Name(), tempPDF.Name())
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("failed to run pdftoppm: %w", err)
	}

	// Read the converted image
	imageData, err := os.ReadFile(tempImage)
	if err != nil {
		return nil, fmt.Errorf("failed to read converted image: %w", err)
	}

	log.Printf("[Job %d] ✓ PDF converted to image (%d bytes)", jobID, len(imageData))

	// Generate PDF thumbnails with proportional resize (no letterboxing).
	// Unlike image thumbnails which use Embed (square with white background),
	// PDF pages are typically portrait/landscape and look better without padding.
	// Output as PNG to preserve transparency for non-white page backgrounds.
	thumbnailKeys := make(map[string]string)
	basePath := filepath.Dir(originalKey)

	for _, size := range thumbnailSizes {
		log.Printf("[Job %d] Generating %s thumbnail (%dx%d)...", jobID, size.Name, size.Width, size.Height)

		options := bimg.Options{
			Width:   size.Width,
			Height:  size.Height,
			Type:    bimg.PNG,
			Quality: size.Quality,
		}

		thumbnail, err := bimg.NewImage(imageData).Process(options)
		if err != nil {
			return nil, fmt.Errorf("failed to generate %s thumbnail: %w", size.Name, err)
		}

		thumbnailKey := fmt.Sprintf("%s/thumb-%s.png", basePath, size.Name)
		err = w.uploadToS3(ctx, bucket, thumbnailKey, thumbnail, isPublic)
		if err != nil {
			return nil, fmt.Errorf("failed to upload %s thumbnail: %w", size.Name, err)
		}

		thumbnailKeys[fmt.Sprintf("thumbnail_%s_key", size.Name)] = thumbnailKey
		log.Printf("[Job %d] ✓ %s thumbnail uploaded: %s", jobID, size.Name, thumbnailKey)
	}

	return thumbnailKeys, nil
}

// downloadFromS3 retrieves a file from S3
func (w *ThumbnailWorker) downloadFromS3(ctx context.Context, bucket, key string) ([]byte, error) {
	result, err := w.s3Client.GetObject(ctx, &s3.GetObjectInput{
		Bucket: aws.String(bucket),
		Key:    aws.String(key),
	})
	if err != nil {
		return nil, fmt.Errorf("failed to get object from S3: %w", err)
	}
	defer result.Body.Close()

	data, err := io.ReadAll(result.Body)
	if err != nil {
		return nil, fmt.Errorf("failed to read S3 object body: %w", err)
	}

	return data, nil
}

// uploadToS3 uploads a thumbnail with the same visibility as its file
func (w *ThumbnailWorker) uploadToS3(ctx context.Context, bucket, key string, data []byte, isPublic bool) error {
	_, err := w.s3Client.PutObject(ctx, thumbnailPutInput(bucket, key, data, isPublic))
	return err
}

// thumbnailPutInput builds the upload of one thumbnail: content type from the key extension, and the
// public-read ACL only for a public file (static assets, metadata.files.is_public). Private files'
// thumbnails are read through signed URLs (v0.88.0).
func thumbnailPutInput(bucket, key string, data []byte, isPublic bool) *s3.PutObjectInput {
	contentType := "image/jpeg"
	if strings.HasSuffix(key, ".png") {
		contentType = "image/png"
	}
	input := &s3.PutObjectInput{
		Bucket:      aws.String(bucket),
		Key:         aws.String(key),
		Body:        bytes.NewReader(data),
		ContentType: aws.String(contentType),
	}
	if isPublic {
		input.ACL = types.ObjectCannedACLPublicRead
	}
	return input
}

// updateThumbnailStatus updates the database with thumbnail keys and status. A file deleted while the
// job ran still records its keys, so the purge that waits for this job deletes the thumbnails too; a
// purged file is left alone (v0.97.0).
func (w *ThumbnailWorker) updateThumbnailStatus(ctx context.Context, fileID, status string, thumbnailKeys map[string]string) error {
	var smallKey, mediumKey, largeKey *string

	if thumbnailKeys != nil {
		if key, ok := thumbnailKeys["thumbnail_small_key"]; ok {
			smallKey = &key
		}
		if key, ok := thumbnailKeys["thumbnail_medium_key"]; ok {
			mediumKey = &key
		}
		if key, ok := thumbnailKeys["thumbnail_large_key"]; ok {
			largeKey = &key
		}
	}

	query := `
		UPDATE metadata.files
		SET thumbnail_status = $1,
		    s3_thumbnail_small_key = $2,
		    s3_thumbnail_medium_key = $3,
		    s3_thumbnail_large_key = $4,
		    updated_at = NOW()
		WHERE id = $5
		  AND objects_purged_at IS NULL
	`

	_, err := w.dbPool.Exec(ctx, query, status, smallKey, mediumKey, largeKey, fileID)
	return err
}
