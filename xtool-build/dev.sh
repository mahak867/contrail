#!/usr/bin/env bash
# Build Keepsky with xtool and install it on the connected iPhone.
# Usage: ./dev.sh            build + install + launch
#        ./dev.sh build      build only (no device needed)
#        ./dev.sh --paid     sign with Keepsky.paid.entitlements (adds Time Sensitive notifications;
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
  sed -i 's|^entitlementsPath: Keepsky.entitlements$|entitlementsPath: Keepsky.paid.entitlements|' xtool.yml
  grep -q '^entitlementsPath: Keepsky.paid.entitlements$' xtool.yml || { echo "dev.sh: could not switch xtool.yml to the paid entitlements" >&2; exit 1; }
fi
ROOT=..

# SwiftPM can't share one source folder between two targets, so copy the app's
# sources in fresh each time. Edit the originals in ../Keepsky, ../Shared and ../KeepskyWidgets.
rm -rf Sources
mkdir -p Sources/Keepsky Sources/KeepskyWidgets
# Every source folder under Keepsky/ except resources (Resources, Assets.xcassets), so new folders are not missed.
for d in "$ROOT"/Keepsky/*/; do
  case "$(basename "$d")" in Resources|Assets.xcassets) continue ;; esac
  cp -R "$d" Sources/Keepsky/
done
for f in "$ROOT"/Keepsky/*.swift; do [ -e "$f" ] && cp "$f" Sources/Keepsky/; done
cp -R "$ROOT/Shared" Sources/Keepsky/Shared
cp "$ROOT"/KeepskyWidgets/*.swift Sources/KeepskyWidgets/
cp -R "$ROOT/Shared" Sources/KeepskyWidgets/Shared
cp "$ROOT/Keepsky/Resources/airports.json" airports.json

# Translations. SwiftPM on Linux can't compile String Catalogs (xcstringstool is macOS-only), and
# strings inside a package bundle aren't seen by Text("…") anyway, so convert the catalogs to
# classic .lproj tables that xtool.yml copies into the app and widget bundles.
rm -rf loc
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/Keepsky/Localizable.xcstrings" loc/app
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/Keepsky/InfoPlist.xcstrings" loc/app InfoPlist
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/Keepsky/AppShortcuts.xcstrings" loc/app AppShortcuts
python3 "$ROOT/tools/xcstrings_to_lproj.py" "$ROOT/KeepskyWidgets/Localizable.xcstrings" loc/widgets
cp "$ROOT/Keepsky/Assets.xcassets/AppIcon.appiconset/AppIcon.png" AppIcon.png

# No exec here: the EXIT trap has to restore xtool.yml afterwards.
xtool dev ${args[@]+"${args[@]}"}
