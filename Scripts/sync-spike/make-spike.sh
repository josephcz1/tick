#!/bin/bash
#
# Build Tick Sync Spike.app, a throwaway iCloud Drive probe for slice 0 of
# docs/plans/2026-10-08-mac-sync.md. It is a universal binary (Apple silicon and Intel)
# signed ad hoc exactly as Scripts/make-app.sh signs Tick, so it meets the same
# Gatekeeper and privacy prompts Tick will. Zipped for AirDrop, which keeps the bundle
# intact.
#
# Usage: Scripts/sync-spike/make-spike.sh

set -euo pipefail

SPIKE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SPIKE_DIR/../.." && pwd)"
OUT_DIR="$REPO_ROOT/.build/sync-spike"
APP="$OUT_DIR/Tick Sync Spike.app"

rm -rf "$OUT_DIR"
mkdir -p "$APP/Contents/MacOS" "$OUT_DIR/obj"

for arch in arm64 x86_64; do
	echo "==> swiftc $arch"
	swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" \
		-o "$OUT_DIR/obj/spike-$arch" "$SPIKE_DIR/main.swift"
done
lipo -create -output "$APP/Contents/MacOS/TickSyncSpike" "$OUT_DIR/obj/spike-arm64" "$OUT_DIR/obj/spike-x86_64"
cp "$SPIKE_DIR/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> ad-hoc signing"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --verbose=1 "$APP"

(cd "$OUT_DIR" && ditto -c -k --keepParent "Tick Sync Spike.app" "Tick Sync Spike.zip")
echo "built: $APP"
echo "zipped for AirDrop: $OUT_DIR/Tick Sync Spike.zip"
