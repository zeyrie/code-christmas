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
#   3. packs it into a small Alpine image with Apple `container`.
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
