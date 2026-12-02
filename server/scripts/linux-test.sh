#!/bin/sh
#
#  linux-test.sh
#  SecretSantaServer
#
#  Created by Abilash S on 02/12/26.
#
# Builds the server and runs every test on Linux (Ubuntu 24.04, the official Swift image),
# in Apple `container`, against the local Postgres from scripts/db.sh.
#
#   scripts/linux-test.sh            build and run all tests
#   scripts/linux-test.sh --filter X passes extra arguments to `swift test`
#
# The repository is mounted read-only and the exact versions in Package.resolved are used.
# Build output lives in the `santa-linux-build` volume, so later runs are incremental.
# The first run builds every dependency and takes several minutes.
set -eu

IMAGE="docker.io/library/swift:6.4.3-noble"
VOLUME="santa-linux-build"
DB_CONTAINER="santa-postgres"
CPUS="${LINUX_TEST_CPUS:-6}"
MEMORY="${LINUX_TEST_MEMORY:-8G}"

SERVER_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO_DIR="$(cd "$SERVER_DIR/.." && pwd)"

"$SERVER_DIR/scripts/db.sh" start >/dev/null

# Containers reach each other by IP; the database's published port is only on the host's
# loopback.
DB_HOST="$(container ls | awk -v n="$DB_CONTAINER" '$1 == n { split($6, ip, "/"); print ip[1] }')"
if [ -z "$DB_HOST" ]; then
    echo "Could not find the IP of $DB_CONTAINER" >&2
    exit 1
fi

container volume create "$VOLUME" >/dev/null 2>&1 || true

exec container run --rm \
    -c "$CPUS" -m "$MEMORY" \
    -v "$REPO_DIR:/repo:ro" \
    -v "$VOLUME:/build" \
    -w /repo/server \
    -e POSTGRES_HOST="$DB_HOST" \
    "$IMAGE" \
    swift test --scratch-path /build --force-resolved-versions "$@"
