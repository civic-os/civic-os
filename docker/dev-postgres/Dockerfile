# Development Postgres + PostGIS + Sqitch Image
#
# This image combines PostGIS with Sqitch for running migrations during
# local development. It allows init scripts to run sqitch commands.
#
# Uses Debian-based PostGIS image to leverage apt-get for sqitch installation
#
# Build: docker build -f docker/dev-postgres/Dockerfile -t civic-os-dev-postgres .
# Use: See example/docker-compose.yml

# PostgreSQL 17.12+ (CVE-2026-6460) with PostGIS 3.7 on Debian 13 (trixie).
# The 17-3.5 tags stopped being rebuilt at PostgreSQL 17.5 on Debian 11, so
# v0.91.0 moved here. Upgrading an existing volume needs the PostGIS extension
# update and a reindex (glibc 2.31 -> 2.41): see
# docs/notes/CVE_2026_6460_RESPONSE.md (Upgrading an Existing Database).
FROM postgis/postgis:17-3.7

# Install sqitch from the Debian repositories. tzdata-legacy restores the
# backward-compatible zone names (Asia/Calcutta, US/Eastern) that Debian 13
# split out of tzdata: browsers still report some of them, the Alpine
# production image accepts them, and without it PostgreSQL rejects them (#220).
RUN apt-get update && apt-get install -y --no-install-recommends \
    sqitch \
    libdbd-pg-perl \
    tzdata-legacy \
    && rm -rf /var/lib/apt/lists/*

# Verify sqitch is installed and working
RUN sqitch --version

# The postgres image will use /docker-entrypoint-initdb.d for init scripts
# No additional configuration needed here
