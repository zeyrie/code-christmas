#!/bin/sh
#
#  build-image.sh
#  SecretSantaServer
#
#  Created by Abilash S on 02/12/26.
#
# Builds the server image for x86-64 Linux servers without compiling on them:
#   1. cross-compiles a static binary with the swift.org toolchain and the Static Linux SDK,
#   2. strips its debug symbols (kept alongside, for crash reports),
#   3. packs it into a small Alpine image with Apple `container`,
#   4. starts it against the local Postgres and checks it answers /v1/health.
#
#   scripts/build-image.sh [image-name]       default: santa-server:<git short sha>
#
# Needs: swiftly's Swift 6.4.3 toolchain and its Static Linux SDK (see README).
set -eu

TOOLCHAIN="${SANTA_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr/bin}"
SDK="x86_64-swift-linux-musl"

SERVER_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SERVER_DIR"
REVISION="$(git rev-parse --short HEAD)$(git diff --quiet HEAD -- . || echo -dirty)"
IMAGE="${1:-santa-server:$REVISION}"
DIST="$SERVER_DIR/.build-linux/dist"

echo "Building santa-server for $SDK ($REVISION)"
"$TOOLCHAIN/swift" build -c release --swift-sdk "$SDK" --product santa-server --scratch-path .build-linux

mkdir -p "$DIST"
BINARY="$(find .build-linux/out/Products -path '*Release-staticlinux-x86_64*' -name santa-server -type f | head -1)"
"$TOOLCHAIN/llvm-objcopy" --only-keep-debug "$BINARY" "$DIST/santa-server.debug"
"$TOOLCHAIN/llvm-objcopy" --strip-all "$BINARY" "$DIST/santa-server"
cp deploy/Dockerfile "$DIST/Dockerfile"
echo "Binary: $(du -h "$DIST/santa-server" | cut -f1) (debug symbols in $DIST/santa-server.debug)"

container build --platform linux/amd64 -t "$IMAGE" -f "$DIST/Dockerfile" "$DIST"
echo "Built $IMAGE"

# Smoke test: start the image against the local Postgres (scripts/db.sh) and wait for a health
# check, so an image that can't start is caught here rather than rolled back on deploy.
DB_HOST="$(container ls | awk '$1 == "santa-postgres" { split($6, ip, "/"); print ip[1] }')"
if [ -z "$DB_HOST" ]; then
    echo "Smoke test skipped: local Postgres isn't running (scripts/db.sh start)" >&2
    exit 0
fi
CHECK="santa-image-smoke-$$"
container run -d --name "$CHECK" --arch amd64 -e POSTGRES_HOST="$DB_HOST" \
    -e AUTH_SIGNING_KEY="$(openssl rand -base64 32)" -e AUTH_EMAIL_CODE_KEY="$(openssl rand -base64 32)" \
    "$IMAGE" > /dev/null
trap 'container stop "$CHECK" > /dev/null 2>&1; container rm "$CHECK" > /dev/null 2>&1' EXIT
for _ in $(seq 1 30); do
    IP="$(container ls | awk -v n="$CHECK" '$1 == n { split($6, ip, "/"); print ip[1] }')"
    if [ -n "$IP" ] && [ "$(curl -s -o /dev/null -w '%{http_code}' "http://$IP:8080/v1/health")" = 204 ]; then
        echo "Smoke test passed: $IMAGE answers /v1/health"
        exit 0
    fi
    sleep 1
done
echo "Smoke test FAILED: $IMAGE didn't become healthy. Its output:" >&2
container logs "$CHECK" >&2 || true
exit 1
