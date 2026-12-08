#!/usr/bin/env bash
# Build Contrail with xtool and install it on the connected iPhone.
# Usage: ./dev.sh            build + install + launch
#        ./dev.sh build      build only (no device needed)
#        ./dev.sh --paid     sign with Contrail.paid.entitlements (adds Time Sensitive notifications;
#                            needs a paid Apple Developer account, a free Apple ID can't sign it)
#        --paid can be combined with build.
set -euo pipefail
cd "$(dirname "$0")"

PAID=0
args=()
for a in "$@"; do
  if [ "$a" = "--paid" ]; then PAID=1; else args+=("$a"); fi
done
if [ "$PAID" = 1 ]; then
  # xtool.yml is static, so point its app entitlementsPath at the paid file for this run only.
  cp xtool.yml xtool.yml.orig
  trap 'mv -f xtool.yml.orig xtool.yml' EXIT
  sed -i 's|^entitlementsPath: Contrail.entitlements$|entitlementsPath: Contrail.paid.entitlements|' xtool.yml
  grep -q '^entitlementsPath: Contrail.paid.entitlements$' xtool.yml || { echo "dev.sh: could not switch xtool.yml to the paid entitlements" >&2; exit 1; }
fi
ROOT=..

# SwiftPM can't share one source folder between two targets, so copy the app's
# sources in fresh each time. Edit the originals in ../Contrail, ../Shared and ../ContrailWidgets.
rm -rf Sources
mkdir -p Sources/Contrail Sources/ContrailWidgets
# Every source folder under Contrail/ except resources (Resources, Assets.xcassets), so new folders are not missed.
for d in "$ROOT"/Contrail/*/; do
  case "$(basename "$d")" in Resources|Assets.xcassets) continue ;; esac
  cp -R "$d" Sources/Contrail/
done
for f in "$ROOT"/Contrail/*.swift; do [ -e "$f" ] && cp "$f" Sources/Contrail/; done
cp -R "$ROOT/Shared" Sources/Contrail/Shared
cp "$ROOT"/ContrailWidgets/*.swift Sources/ContrailWidgets/
cp -R "$ROOT/Shared" Sources/ContrailWidgets/Shared
cp "$ROOT/Contrail/Resources/airports.json" airports.json

# Translations. SwiftPM on Linux can't compile String Catalogs (xcstringstool is macOS-only), and
# strings inside a package bundle aren't seen by Text("…") anyway, so convert the catalogs to
# classic .lproj tables that xtool.yml copies into the app and widget bundles.
rm -rf loc
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/Contrail/Localizable.xcstrings" loc/app
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/Contrail/InfoPlist.xcstrings" loc/app InfoPlist
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/Contrail/AppShortcuts.xcstrings" loc/app AppShortcuts
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/ContrailWidgets/Localizable.xcstrings" loc/widgets
cp "$ROOT/Contrail/Assets.xcassets/AppIcon.appiconset/AppIcon.png" AppIcon.png

# No exec here: the EXIT trap has to restore xtool.yml afterwards.
xtool dev ${args[@]+"${args[@]}"}
