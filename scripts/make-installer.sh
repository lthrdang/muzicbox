#!/usr/bin/env bash
# Builds a macOS installer package: build/MuzicBox-<version>.pkg → installs MuzicBox.app into /Applications.
# Usage: scripts/make-installer.sh            (builds the release app first)
#        scripts/make-installer.sh --no-build (packages the existing build/MuzicBox.app)
#
# Install:   open build/MuzicBox-<version>.pkg            (Installer app, asks for an admin password)
#       or:  sudo installer -pkg build/MuzicBox-<version>.pkg -target /
#
# The package is unsigned (no Apple Developer account); a locally built .pkg carries no quarantine flag,
# so Installer opens it directly. Copied to another Mac it needs right-click → Open.
# Support/installer/preinstall quits a running MuzicBox first so the new copy replaces it cleanly, and
# removes a pre-rename (LiveMic) bundle; postinstall moves the app back if Installer diverted it to
# /Applications/MuzicBox.localized because of that old bundle.
set -euo pipefail
cd "$(dirname "$0")/.."

[[ "${1:-}" == "--no-build" ]] || scripts/build-app.sh release

APP="build/MuzicBox.app"
[[ -d "$APP" ]] || { echo "missing $APP" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"

WORK="build/pkg"
rm -rf "$WORK"
mkdir -p "$WORK/root/Applications"
ditto "$APP" "$WORK/root/Applications/MuzicBox.app"

# Not relocatable: otherwise Installer "upgrades" any other copy with the same bundle id it finds
# (e.g. build/MuzicBox.app in this repo) instead of installing into /Applications.
pkgbuild --analyze --root "$WORK/root" "$WORK/component.plist" >/dev/null
/usr/libexec/PlistBuddy -c 'Delete :0:BundleIsRelocatable' "$WORK/component.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :0:BundleIsRelocatable bool false' "$WORK/component.plist"
# Not version-checked: reinstalling the same version (a fresh build) always replaces the app.
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsVersionChecked false' "$WORK/component.plist"

pkgbuild --root "$WORK/root" \
  --component-plist "$WORK/component.plist" \
  --identifier "$BUNDLE_ID.pkg" \
  --version "$VERSION" \
  --install-location / \
  --scripts Support/installer \
  "$WORK/MuzicBox-component.pkg"

# Product archive: gives the Installer app a title, checks the macOS version, installs system-wide.
cat > "$WORK/distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>MuzicBox $VERSION</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
    <domains enable_localSystem="true"/>
    <volume-check>
        <allowed-os-versions><os-version min="14.2"/></allowed-os-versions>
    </volume-check>
    <choices-outline><line choice="default"><line choice="$BUNDLE_ID.pkg"/></line></choices-outline>
    <choice id="default"/>
    <choice id="$BUNDLE_ID.pkg" visible="false"><pkg-ref id="$BUNDLE_ID.pkg"/></choice>
    <pkg-ref id="$BUNDLE_ID.pkg" version="$VERSION" onConclusion="none">MuzicBox-component.pkg</pkg-ref>
</installer-gui-script>
EOF

OUT="build/MuzicBox-$VERSION.pkg"
productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" "$OUT"
rm -rf "$WORK"
echo "Built $OUT"
