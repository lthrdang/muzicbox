#!/usr/bin/env bash
# Builds MuzicBox.app into ./build. Usage: scripts/build-app.sh [debug|release] [--run]
# Optional: MUZICBOX_VERSION=X.Y.Z and MUZICBOX_BUILD=N stamp CFBundleShortVersionString and
# CFBundleVersion into the bundle's copy of Info.plist (the release workflow sets them).
# Unset, the values in Support/Info.plist are used as they are.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/MuzicBox.app"

# Validate before building, so a bad value fails fast and never reaches PlistBuddy.
if [[ -n "${MUZICBOX_VERSION:-}" && ! "$MUZICBOX_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "MUZICBOX_VERSION must be MAJOR.MINOR.PATCH, got '$MUZICBOX_VERSION'" >&2; exit 1
fi
if [[ -n "${MUZICBOX_BUILD:-}" && ! "$MUZICBOX_BUILD" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "MUZICBOX_BUILD must be up to three dot-separated integers, got '$MUZICBOX_BUILD'" >&2; exit 1
fi

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/MuzicBox"

rm -rf "$APP" build/LiveMic.app  # also drop the stale pre-rename bundle
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MuzicBox"
cp Support/Info.plist "$APP/Contents/Info.plist"
if [[ -n "${MUZICBOX_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MUZICBOX_VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${MUZICBOX_BUILD:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $MUZICBOX_BUILD" "$APP/Contents/Info.plist"
fi
# App icon. Regenerate with scripts/make-icon.sh (draws Support/AppIcon.png, then builds the .icns).
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature (no Apple developer account needed). The explicit designated requirement
# (bundle identifier instead of the default per-build cdhash) lets macOS keep the microphone
# permission across rebuilds instead of asking again after every build.
codesign --force --sign - \
  -r='designated => identifier "local.muzicbox.MuzicBox"' \
  --entitlements Support/MuzicBox.entitlements "$APP"
echo "Built $APP"

if [[ "${2:-}" == "--run" ]]; then
  open "$APP"
fi
