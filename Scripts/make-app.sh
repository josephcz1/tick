#!/bin/bash
#
# Assemble a real Tick.app around the SPM binary and install it in /Applications, where
# Launchpad, Spotlight and Finder's Applications list all find it.
#
# A SwiftUI `@main App` misbehaves when run as a bare SPM executable: the process has no
# bundle, so NSApplication gets the wrong activation policy and never installs a menu bar.
# Wrapping the same binary in a bundle with Resources/Info.plist fixes both.
#
# --preview builds Tick Preview.app instead, for trying a branch beside the real Tick: its
# own bundle id, its own data folder, no sync, no self-update, and Control-Option-Y for
# Quick Capture. It installs to ~/Applications, never /Applications, and is never
# publishable. --seed (with --preview) then copies the real list into it; see
# Scripts/seed-preview.swift. --fresh lets --seed replace an existing preview list.
#
# Usage: Scripts/make-app.sh [--no-install] [--open]
#        Scripts/make-app.sh --preview [--no-install] [--open] [--seed [--fresh]]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The SPM product, whatever the bundle is called.
PRODUCT="Tick"
BUILD_CONFIG="release"
STAGE_DIR="$REPO_ROOT/.build/bundle"

DO_INSTALL=1
DO_OPEN=0
PREVIEW=0
DO_SEED=0
SEED_FRESH=0
for arg in "$@"; do
	case "$arg" in
		--no-install) DO_INSTALL=0 ;;
		--open) DO_OPEN=1 ;;
		--preview) PREVIEW=1 ;;
		--seed) DO_SEED=1 ;;
		--fresh) SEED_FRESH=1 ;;
		*) echo "unknown option: $arg" >&2; exit 2 ;;
	esac
done

if [[ "$PREVIEW" -eq 1 ]]; then
	APP_NAME="Tick Preview"
	BUNDLE_ID="com.josephchen.tick.preview"
	FLAVOR="preview"
	# Never /Applications: that is where the real Tick lives.
	INSTALL_DIR="$HOME/Applications"
	LEGACY_INSTALL_PATH=""
else
	APP_NAME="Tick"
	BUNDLE_ID="com.josephchen.tick"
	FLAVOR=""
	INSTALL_DIR="/Applications"
	# Where earlier versions of this script installed Tick. A copy left there would show
	# up as a second Tick in Spotlight, so installing removes it.
	LEGACY_INSTALL_PATH="$HOME/Applications/Tick.app"
fi
if [[ "$DO_SEED" -eq 1 && "$PREVIEW" -eq 0 ]]; then
	echo "error: --seed only seeds Tick Preview; pass --preview" >&2
	exit 2
fi
if [[ "$SEED_FRESH" -eq 1 && "$DO_SEED" -eq 0 ]]; then
	echo "error: --fresh only applies to --seed" >&2
	exit 2
fi
APP_BUNDLE="$STAGE_DIR/$APP_NAME.app"
INSTALL_PATH="$INSTALL_DIR/$APP_NAME.app"

# Universal, so a build one Mac publishes for Tick's self-update runs on the other
# whichever chip it has. Each architecture is built on its own and joined with lipo:
# Swift 6.0's multi-architecture build goes through a build system that rejects the
# package's Swift 6 language mode.
ARCHS=(arm64 x86_64)
SLICES=()
for arch in "${ARCHS[@]}"; do
	echo "==> swift build -c $BUILD_CONFIG --arch $arch"
	swift build --package-path "$REPO_ROOT" -c "$BUILD_CONFIG" --arch "$arch"
	slice="$(swift build --package-path "$REPO_ROOT" -c "$BUILD_CONFIG" --arch "$arch" --show-bin-path)/$PRODUCT"
	if [[ ! -x "$slice" ]]; then
		echo "error: built binary not found at $slice" >&2
		exit 1
	fi
	SLICES+=("$slice")
done
BIN_DIR="$(swift build --package-path "$REPO_ROOT" -c "$BUILD_CONFIG" --arch arm64 --show-bin-path)"
BIN_PATH="$REPO_ROOT/.build/universal/$PRODUCT"
mkdir -p "$(dirname "$BIN_PATH")"
lipo -create -output "$BIN_PATH" "${SLICES[@]}"

echo "==> assembling $APP_NAME.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# The executable carries the bundle's name, so a running preview is "Tick Preview" to
# pgrep and Activity Monitor and is never mistaken for the real Tick.
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$REPO_ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ "$PREVIEW" -eq 1 ]]; then
	for key in CFBundleExecutable CFBundleName CFBundleDisplayName; do
		/usr/libexec/PlistBuddy -c "Set :$key $APP_NAME" "$APP_BUNDLE/Contents/Info.plist"
	done
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP_BUNDLE/Contents/Info.plist"
	/usr/libexec/PlistBuddy -c "Add :TickFlavor string $FLAVOR" "$APP_BUNDLE/Contents/Info.plist"
fi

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
# A preview is never published to the other Mac, whatever it was built from.
if [[ "$PREVIEW" -eq 0 ]] && [[ -z "$(git -C "$REPO_ROOT" status --porcelain)" ]] \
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
	if [[ -n "$LEGACY_INSTALL_PATH" && -d "$LEGACY_INSTALL_PATH" ]]; then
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

if [[ "$DO_SEED" -eq 1 ]]; then
	# Replacing the list under a running preview would leave it writing to a deleted file.
	if pgrep -x "$APP_NAME" >/dev/null; then
		echo "error: quit $APP_NAME before seeding it" >&2
		exit 1
	fi
	SUPPORT="$HOME/Library/Application Support"
	SEED_ARGS=("$SUPPORT/Tick/tasks.sqlite" "$SUPPORT/Tick Preview/tasks.sqlite" com.josephchen.tick "$BUNDLE_ID")
	if [[ "$SEED_FRESH" -eq 1 ]]; then SEED_ARGS+=(--fresh); fi
	echo "==> seeding $APP_NAME from the real Tick, read-only"
	swift "$REPO_ROOT/Scripts/seed-preview.swift" "${SEED_ARGS[@]}"
fi

if [[ "$DO_OPEN" -eq 1 ]]; then
	if [[ "$DO_INSTALL" -eq 1 ]]; then
		open "$INSTALL_PATH"
	else
		open "$APP_BUNDLE"
	fi
fi
