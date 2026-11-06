#!/usr/bin/env bash
# Runs unit tests. With only the Command Line Tools installed, SwiftPM does not load the
# swift-testing macro plugin by itself, so we pass it explicitly when it exists.
set -euo pipefail
cd "$(dirname "$0")/.."
PLUGIN="$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ -f "$PLUGIN" ]]; then
  swift test -Xswiftc -load-plugin-library -Xswiftc "$PLUGIN" "$@"
else
  swift test "$@"
fi
