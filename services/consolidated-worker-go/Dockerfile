# =============================================================================
# Build Stage
# =============================================================================
# Builder pinned to the runtime stage's Alpine release, so the CGO binary is
# built against the same libvips headers and musl it runs with. The floating
# golang:1.26-alpine tag moved to Alpine 3.25 (libvips 8.19) on 2026-12-08,
# which dropped vips/vips7compat.h that bimg includes (issue #199).
FROM golang:1.26-alpine3.22 AS builder

# Install build dependencies
# - vips-dev: libvips headers and development files for bimg (ThumbnailWorker)
# - build-base: gcc, g++, make for CGO compilation
# - git: for go mod download
RUN apk add --no-cache \
    vips-dev \
    build-base \
    git

# Set working directory
WORKDIR /app

# Copy go mod files
COPY go.mod go.sum ./

# Download dependencies
RUN go mod download

# Copy source code
COPY . .

# Accept version as build argument
ARG VERSION=dev

# Build the application with CGO enabled (required for bimg/libvips)
# -ldflags="-w -s" strips debug info for smaller binary
# -X 'main.version' injects version at compile time
RUN CGO_ENABLED=1 GOOS=linux go build \
    -ldflags="-w -s -X 'main.version=${VERSION}'" \
    -o consolidated-worker .

# =============================================================================
# Runtime Stage
# =============================================================================
FROM alpine:3.22

# Install runtime dependencies
# - ca-certificates: for HTTPS requests to AWS S3
# - vips: libvips runtime library for image processing (ThumbnailWorker)
# - poppler-utils: pdftoppm for PDF to image conversion (ThumbnailWorker)
RUN apk --no-cache add \
    ca-certificates \
    vips \
    poppler-utils \
    tzdata

# Create non-root user
RUN addgroup -g 1000 appuser && \
    adduser -D -u 1000 -G appuser appuser

# Set working directory
WORKDIR /app

# Copy binary from builder
COPY --from=builder /app/consolidated-worker .

# Change ownership to non-root user
RUN chown -R appuser:appuser /app

# Switch to non-root user
USER appuser

# Expose tracking server port
EXPOSE 8090

# Health check via tracking server HTTP endpoint
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -q -O- http://localhost:8090/health || exit 1

# Run the service
CMD ["./consolidated-worker"]
