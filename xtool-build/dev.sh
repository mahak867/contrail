#!/usr/bin/env bash
# Build Contrail with xtool and install it on the connected iPhone.
# Usage: ./dev.sh            build + install + launch
#        ./dev.sh build      build only (no device needed)
set -euo pipefail
cd "$(dirname "$0")"
ROOT=..

# SwiftPM can't share one source folder between two targets, so copy the app's
# sources in fresh each time. Edit the originals in ../Contrail, ../Shared and ../ContrailWidgets.
rm -rf Sources
mkdir -p Sources/Contrail Sources/ContrailWidgets
for d in App Data Services Views Intents; do cp -R "$ROOT/Contrail/$d" Sources/Contrail/; done
cp -R "$ROOT/Shared" Sources/Contrail/Shared
cp "$ROOT"/ContrailWidgets/*.swift Sources/ContrailWidgets/
cp -R "$ROOT/Shared" Sources/ContrailWidgets/Shared
cp "$ROOT/Contrail/Resources/airports.json" airports.json
cp "$ROOT/Contrail/Assets.xcassets/AppIcon.appiconset/AppIcon.png" AppIcon.png

exec xtool dev "$@"
