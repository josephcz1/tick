#!/bin/bash
#
# Assemble a real Tick.app around the SPM binary and install it in /Applications, where
# Launchpad, Spotlight and Finder's Applications list all find it.
#
# A SwiftUI `@main App` misbehaves when run as a bare SPM executable: the process has no
# bundle, so NSApplication gets the wrong activation policy and never installs a menu bar.
# Wrapping the same binary in a bundle with Resources/Info.plist fixes both.
#
# Usage: Scripts/make-app.sh [--no-install] [--open]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Tick"
BUILD_CONFIG="release"
STAGE_DIR="$REPO_ROOT/.build/bundle"
APP_BUNDLE="$STAGE_DIR/$APP_NAME.app"
INSTALL_DIR="/Applications"
INSTALL_PATH="$INSTALL_DIR/$APP_NAME.app"
# Where earlier versions of this script installed Tick. A copy left there would show up
# as a second Tick in Spotlight, so installing removes it.
LEGACY_INSTALL_PATH="$HOME/Applications/$APP_NAME.app"

DO_INSTALL=1
DO_OPEN=0
for arg in "$@"; do
	case "$arg" in
		--no-install) DO_INSTALL=0 ;;
		--open) DO_OPEN=1 ;;
		*) echo "unknown option: $arg" >&2; exit 2 ;;
	esac
done

# Universal, so a build one Mac publishes for Tick's self-update runs on the other
# whichever chip it has. Each architecture is built on its own and joined with lipo:
# Swift 6.0's multi-architecture build goes through a build system that rejects the
# package's Swift 6 language mode.
ARCHS=(arm64 x86_64)
SLICES=()
for arch in "${ARCHS[@]}"; do
	echo "==> swift build -c $BUILD_CONFIG --arch $arch"
	swift build --package-path "$REPO_ROOT" -c "$BUILD_CONFIG" --arch "$arch"
	slice="$(swift build --package-path "$REPO_ROOT" -c "$BUILD_CONFIG" --arch "$arch" --show-bin-path)/$APP_NAME"
	if [[ ! -x "$slice" ]]; then
		echo "error: built binary not found at $slice" >&2
		exit 1
	fi
	SLICES+=("$slice")
done
BIN_DIR="$(swift build --package-path "$REPO_ROOT" -c "$BUILD_CONFIG" --arch arm64 --show-bin-path)"
BIN_PATH="$REPO_ROOT/.build/universal/$APP_NAME"
mkdir -p "$(dirname "$BIN_PATH")"
lipo -create -output "$BIN_PATH" "${SLICES[@]}"

echo "==> assembling $APP_NAME.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$REPO_ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# The build number counts main's own commits (first parents only), which only goes up
# along main, so any two builds of main compare. Only a clean build of a commit on
# origin/main's own line may publish itself to the other Mac: never a feature branch,
# not even one merged long ago, and never uncommitted work.
if ! HEAD_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null)"; then
	echo "error: Tick is built from a git checkout; the build number comes from its history" >&2
	exit 1
fi
BUILD_NUMBER="$(git -C "$REPO_ROOT" rev-list --count --first-parent HEAD)"
MAIN_FIRST_PARENTS="$(git -C "$REPO_ROOT" rev-list --first-parent origin/main 2>/dev/null || true)"
PUBLISHABLE=false
if [[ -z "$(git -C "$REPO_ROOT" status --porcelain)" ]] \
	&& grep -qx "$HEAD_COMMIT" <<<"$MAIN_FIRST_PARENTS"; then
	PUBLISHABLE=true
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :TickPublishable bool $PUBLISHABLE" "$APP_BUNDLE/Contents/Info.plist"
echo "==> build $BUILD_NUMBER, publishable: $PUBLISHABLE"
# Drawn by Scripts/make-icon.swift; rerun that after changing the icon.
cp "$REPO_ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# Carry any SPM resource bundles (GRDB ships none today, but this keeps the
# bundle correct if a target ever gains resources).
while IFS= read -r -d '' resource_bundle; do
	cp -R "$resource_bundle" "$APP_BUNDLE/Contents/Resources/"
done < <(find "$BIN_DIR" -maxdepth 1 -name '*.bundle' -print0)

echo "==> ad-hoc signing"
codesign --force --sign - --timestamp=none "$APP_BUNDLE"
codesign --verify --verbose=1 "$APP_BUNDLE"

if [[ "$DO_INSTALL" -eq 1 ]]; then
	echo "==> installing to $INSTALL_PATH"
	mkdir -p "$INSTALL_DIR"
	rm -rf "$INSTALL_PATH"
	cp -R "$APP_BUNDLE" "$INSTALL_PATH"
	if [[ -d "$LEGACY_INSTALL_PATH" ]]; then
		echo "==> removing the old copy at $LEGACY_INSTALL_PATH"
		rm -rf "$LEGACY_INSTALL_PATH"
	fi
	# Tell Launch Services about the new copy now, so Spotlight and the Dock pick up
	# the icon without waiting for a rescan.
	/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALL_PATH"
	echo "installed: $INSTALL_PATH"
else
	echo "built: $APP_BUNDLE"
fi

if [[ "$DO_OPEN" -eq 1 ]]; then
	if [[ "$DO_INSTALL" -eq 1 ]]; then
		open "$INSTALL_PATH"
	else
		open "$APP_BUNDLE"
	fi
fi
