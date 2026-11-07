#!/usr/bin/env bash
# Builds MuzicBox.app into ./build. Usage: scripts/build-app.sh [debug|release] [--run]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/MuzicBox.app"

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/LiveMic"

rm -rf "$APP" build/LiveMic.app  # also drop the stale pre-rename bundle
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LiveMic"
cp Support/Info.plist "$APP/Contents/Info.plist"
# App icon. Regenerate from the Canva export with scripts/make-icon.swift → Support/AppIcon.png → iconutil.
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature (no Apple developer account needed). The explicit designated requirement
# (bundle identifier instead of the default per-build cdhash) lets macOS keep the microphone
# permission across rebuilds instead of asking again after every build.
codesign --force --sign - \
  -r='designated => identifier "local.livemic.LiveMic"' \
  --entitlements Support/LiveMic.entitlements "$APP"
echo "Built $APP"

if [[ "${2:-}" == "--run" ]]; then
  open "$APP"
fi
