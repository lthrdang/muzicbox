#!/usr/bin/env bash
# Builds LiveMic.app into ./build. Usage: scripts/build-app.sh [debug|release] [--run]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/LiveMic.app"

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/LiveMic"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LiveMic"
cp Support/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature (no Apple developer account needed).
codesign --force --sign - --entitlements Support/LiveMic.entitlements "$APP"
echo "Built $APP"

if [[ "${2:-}" == "--run" ]]; then
  open "$APP"
fi
