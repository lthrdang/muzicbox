#!/usr/bin/env bash
# Builds MuzicBox.app (release) and wraps it in an installer package that puts it in /Applications.
# Output: build/MuzicBox-<version>.pkg. Install by double-clicking it, or:
#   sudo installer -pkg build/MuzicBox-<version>.pkg -target /
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh release

APP="build/MuzicBox.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
WORK="build/pkg"
OUT="build/MuzicBox-$VERSION.pkg"

rm -rf "$WORK" "$OUT"
mkdir -p "$WORK/root"
ditto "$APP" "$WORK/root/MuzicBox.app"

# Not relocatable: otherwise Installer "upgrades" whatever copy it finds (e.g. build/MuzicBox.app)
# instead of installing into /Applications.
pkgbuild --analyze --root "$WORK/root" "$WORK/component.plist" >/dev/null
# Not version-checked: reinstalling the same version (a fresh build) always replaces the app.
/usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" \
  -c "Set :0:BundleIsVersionChecked false" "$WORK/component.plist"

pkgbuild --root "$WORK/root" \
  --component-plist "$WORK/component.plist" \
  --install-location /Applications \
  --scripts Support/installer \
  --identifier local.livemic.MuzicBox.pkg \
  --version "$VERSION" \
  "$WORK/MuzicBox-component.pkg"

cat > "$WORK/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>MuzicBox $VERSION</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check><allowed-os-versions><os-version min="14.2"/></allowed-os-versions></volume-check>
    <choices-outline><line choice="default"/></choices-outline>
    <choice id="default" title="MuzicBox"><pkg-ref id="local.livemic.MuzicBox.pkg"/></choice>
    <pkg-ref id="local.livemic.MuzicBox.pkg" version="$VERSION" onConclusion="none">MuzicBox-component.pkg</pkg-ref>
</installer-gui-script>
XML

productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" "$OUT"
rm -rf "$WORK"
echo "Installer: $OUT"
