#!/bin/sh
#
#  build-image.sh
#  SecretSantaServer
#
#  Created by Abilash S on 02/12/26.
#
# Builds the server image for Linux servers, x86-64 and arm64 under one tag, without compiling
# on them:
#   1. cross-compiles a static binary per architecture with the swift.org toolchain and the
#      Static Linux SDK,
#   2. strips their debug symbols (kept alongside, for crash reports),
#   3. packs them into one multi-architecture Alpine image with Apple `container`,
#   4. starts each architecture against the local Postgres and checks it answers /v1/health.
#
#   scripts/build-image.sh [image-name]       default: santa-server:<git short sha>
#
# Needs: swiftly's Swift 6.4.3 toolchain and its Static Linux SDK (see README).
set -eu

TOOLCHAIN="${SANTA_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr/bin}"
# Image architecture, and the SDK's name for it.
ARCHITECTURES="amd64:x86_64 arm64:aarch64"

SERVER_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SERVER_DIR"
REVISION="$(git rev-parse --short HEAD)$(git diff --quiet HEAD -- . || echo -dirty)"
IMAGE="${1:-santa-server:$REVISION}"
DIST="$SERVER_DIR/.build-linux/dist"
mkdir -p "$DIST"

BUILD_ARCHES=""
for PAIR in $ARCHITECTURES; do
    ARCH="${PAIR%%:*}"
    TRIPLE="${PAIR##*:}"
    echo "Building santa-server for $TRIPLE ($REVISION)"
    "$TOOLCHAIN/swift" build -c release --swift-sdk "$TRIPLE-swift-linux-musl" --product santa-server --scratch-path .build-linux
    BINARY="$(find .build-linux/out/Products -path "*Release-staticlinux-$TRIPLE*" -name santa-server -type f | head -1)"
    "$TOOLCHAIN/llvm-objcopy" --only-keep-debug "$BINARY" "$DIST/santa-server-$ARCH.debug"
    "$TOOLCHAIN/llvm-objcopy" --strip-all "$BINARY" "$DIST/santa-server-$ARCH"
    echo "Binary ($ARCH): $(du -h "$DIST/santa-server-$ARCH" | cut -f1) (debug symbols in $DIST/santa-server-$ARCH.debug)"
    BUILD_ARCHES="$BUILD_ARCHES --arch $ARCH"
done
cp deploy/Dockerfile "$DIST/Dockerfile"

# shellcheck disable=SC2086 # one --arch per architecture
container build $BUILD_ARCHES -t "$IMAGE" -f "$DIST/Dockerfile" "$DIST"
echo "Built $IMAGE"

# Smoke test: start each architecture against the local Postgres (scripts/db.sh) and wait for a
# health check, so an image that can't start is caught here rather than rolled back on deploy.
DB_HOST="$(container ls | awk '$1 == "santa-postgres" { split($6, ip, "/"); print ip[1] }')"
if [ -z "$DB_HOST" ]; then
    echo "Smoke test skipped: local Postgres isn't running (scripts/db.sh start)" >&2
    exit 0
fi

smoke_test() {
    CHECK="santa-image-smoke-$1-$$"
    container run -d --name "$CHECK" --arch "$1" -e POSTGRES_HOST="$DB_HOST" \
        -e AUTH_SIGNING_KEY="$(openssl rand -base64 32)" -e AUTH_EMAIL_CODE_KEY="$(openssl rand -base64 32)" \
        "$IMAGE" > /dev/null
    for _ in $(seq 1 30); do
        IP="$(container ls | awk -v n="$CHECK" '$1 == n { split($6, ip, "/"); print ip[1] }')"
        if [ -n "$IP" ] && [ "$(curl -s -o /dev/null -w '%{http_code}' "http://$IP:8080/v1/health")" = 204 ]; then
            echo "Smoke test passed: $IMAGE ($1) answers /v1/health"
            container stop "$CHECK" > /dev/null 2>&1; container rm "$CHECK" > /dev/null 2>&1
            return 0
        fi
        sleep 1
    done
    echo "Smoke test FAILED: $IMAGE ($1) didn't become healthy. Its output:" >&2
    container logs "$CHECK" >&2 || true
    container stop "$CHECK" > /dev/null 2>&1; container rm "$CHECK" > /dev/null 2>&1
    return 1
}

for PAIR in $ARCHITECTURES; do
    smoke_test "${PAIR%%:*}"
done
