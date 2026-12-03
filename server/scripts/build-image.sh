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
#   3. packs them into one multi-architecture Alpine image with Apple `container`, labelled
#      and named with the release version,
#   4. starts each architecture against the local Postgres and checks /v1/health answers with
#      that version,
#   5. with --push, pushes every tag to the registry.
#
#   scripts/build-image.sh [--push]
#
# Versions come from git tags `server-v<semver>` (`server-v0.1.0-beta.1`). On a tagged commit
# the image is tagged with the version and with the short commit; between releases, with what
# `git describe` says (`0.1.0-beta.1-3-g4e3f296`: three commits later). Uncommitted changes add
# `-dirty`, and such an image is never pushed. SANTA_IMAGE_REPOSITORY overrides the repository.
#
# Needs: swiftly's Swift 6.4.3 toolchain and its Static Linux SDK (see README).
set -eu

TOOLCHAIN="${SANTA_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr/bin}"
REPOSITORY="${SANTA_IMAGE_REPOSITORY:-registry.zeyrie.link/santa-server}"
TAG_PREFIX="server-v"
# Image architecture, and the SDK's name for it.
ARCHITECTURES="amd64:x86_64 arm64:aarch64"

PUSH=false
case "${1:-}" in
    "") ;;
    --push) PUSH=true ;;
    *) echo "usage: $0 [--push]" >&2; exit 2 ;;
esac

SERVER_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SERVER_DIR"
SHORT="$(git rev-parse --short HEAD)"
REVISION="$(git rev-parse HEAD)"
DIRTY=false
git diff --quiet HEAD || DIRTY=true
if DESCRIBED="$(git describe --tags --match "$TAG_PREFIX*" HEAD 2>/dev/null)"; then
    VERSION="${DESCRIBED#"$TAG_PREFIX"}"
else
    VERSION="0.0.0-g$SHORT"
fi
RELEASE=false
if git describe --tags --exact-match --match "$TAG_PREFIX*" HEAD > /dev/null 2>&1 && [ "$DIRTY" = false ]; then
    RELEASE=true
fi
[ "$DIRTY" = true ] && VERSION="$VERSION-dirty"
if [ "$PUSH" = true ] && [ "$DIRTY" = true ]; then
    echo "Refusing to push: there are uncommitted changes, so the image matches no commit." >&2
    exit 1
fi
IMAGE="$REPOSITORY:$VERSION"
TAGS="$IMAGE"
[ "$RELEASE" = true ] && TAGS="$TAGS $REPOSITORY:$SHORT"
DIST="$SERVER_DIR/.build-linux/dist"
mkdir -p "$DIST"
echo "Building santa-server $VERSION ($SHORT)"

BUILD_ARCHES=""
for PAIR in $ARCHITECTURES; do
    ARCH="${PAIR%%:*}"
    TRIPLE="${PAIR##*:}"
    echo "Building santa-server for $TRIPLE"
    "$TOOLCHAIN/swift" build -c release --swift-sdk "$TRIPLE-swift-linux-musl" --product santa-server --scratch-path .build-linux
    BINARY="$(find .build-linux/out/Products -path "*Release-staticlinux-$TRIPLE*" -name santa-server -type f | head -1)"
    "$TOOLCHAIN/llvm-objcopy" --only-keep-debug "$BINARY" "$DIST/santa-server-$ARCH.debug"
    "$TOOLCHAIN/llvm-objcopy" --strip-all "$BINARY" "$DIST/santa-server-$ARCH"
    echo "Binary ($ARCH): $(du -h "$DIST/santa-server-$ARCH" | cut -f1) (debug symbols in $DIST/santa-server-$ARCH.debug)"
    BUILD_ARCHES="$BUILD_ARCHES --arch $ARCH"
done
cp deploy/Dockerfile "$DIST/Dockerfile"

# shellcheck disable=SC2086 # one --arch per architecture
container build $BUILD_ARCHES --build-arg VERSION="$VERSION" --build-arg REVISION="$REVISION" \
    -t "$IMAGE" -f "$DIST/Dockerfile" "$DIST"
for TAG in $TAGS; do
    [ "$TAG" = "$IMAGE" ] || container image tag "$IMAGE" "$TAG"
done
echo "Built $TAGS"

# Smoke test: start each architecture against the local Postgres (scripts/db.sh) and wait for a
# health check, so an image that can't start is caught here rather than rolled back on deploy.
DB_HOST="$(container ls | awk '$1 == "santa-postgres" { split($6, ip, "/"); print ip[1] }')"
if [ -z "$DB_HOST" ]; then
    echo "Smoke test skipped: local Postgres isn't running (scripts/db.sh start)" >&2
    [ "$PUSH" = false ] || { echo "Refusing to push an image that wasn't smoke-tested." >&2; exit 1; }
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
            REPORTED="$(curl -s -D - -o /dev/null "http://$IP:8080/v1/health" | tr -d '\r' | awk -F': ' 'tolower($1) == "santa-version" { print $2 }')"
            container stop "$CHECK" > /dev/null 2>&1; container rm "$CHECK" > /dev/null 2>&1
            if [ "$REPORTED" != "$VERSION" ]; then
                echo "Smoke test FAILED: $IMAGE ($1) reports version '$REPORTED', not '$VERSION'" >&2
                return 1
            fi
            echo "Smoke test passed: $IMAGE ($1) answers /v1/health as $VERSION"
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

[ "$PUSH" = true ] || exit 0
for TAG in $TAGS; do
    echo "Pushing $TAG"
    # The progress bar redraws one line; only its last state is worth showing.
    if ! container image push "$TAG" > "$DIST/push.log" 2>&1; then
        tr '\r' '\n' < "$DIST/push.log" | grep -v '^[[:space:]]*$' | tail -3 >&2
        echo "Push FAILED: $TAG" >&2
        exit 1
    fi
    tr '\r' '\n' < "$DIST/push.log" | grep -v '^[[:space:]]*$' | tail -1
done
echo "Pushed $TAGS"
