#!/usr/bin/env bash
# Regenerates the app icon: Support/AppIcon.png (1024 master) and Support/AppIcon.icns.
# Usage: scripts/make-icon.sh
set -euo pipefail
cd "$(dirname "$0")/.."

MASTER="Support/AppIcon.png"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"

swift scripts/make-icon.swift "$MASTER"

for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$MASTER" --out "$SET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$MASTER" --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$SET" -o Support/AppIcon.icns
echo "Built Support/AppIcon.icns"
