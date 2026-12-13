#!/bin/bash
# Installs a simulator build of Contrail and captures its main screens with demo data.
#   tools/screenshots.sh <simulator UDID> <path to Contrail.app> <output folder>
# Uses the debug-only launch arguments in Contrail/App/ScreenshotScenario.swift.
set -euo pipefail
UDID="$1"; APP="$2"; OUT="$3"
mkdir -p "$OUT"

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
BUNDLE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
xcrun simctl install "$UDID" "$APP"
xcrun simctl privacy "$UDID" grant location "$BUNDLE" || true
xcrun simctl status_bar "$UDID" override --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 || true

# shot <file name> <light|dark> [launch arguments...]
shot() {
  local name="$1" appearance="$2"; shift 2
  xcrun simctl ui "$UDID" appearance "$appearance"
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  sleep 1
  xcrun simctl launch "$UDID" "$BUNDLE" -contrail.shot 1 -onboarding.done YES "$@" >/dev/null
  sleep "${WAIT:-12}"
  xcrun simctl io "$UDID" screenshot --type=png "$OUT/$name.png" >/dev/null
  echo "captured $name"
}

# The first launch seeds the demo flights and lets map tiles load.
WAIT=20 shot 01-my-flights dark -contrail.shot.tab flights
shot 02-in-the-air dark -contrail.shot.tab flights -contrail.shot.flight "VL 12"
shot 03-long-delay-your-rights dark -contrail.shot.tab flights -contrail.shot.flight "HY 702" -contrail.shot.detent full
shot 04-cancelled-your-rights dark -contrail.shot.tab flights -contrail.shot.flight "CB 515" -contrail.shot.detent full -contrail.shot.card rights
shot 09-other-nonstop-flights dark -contrail.shot.tab flights -contrail.shot.flight "CB 515" -contrail.shot.detent full -contrail.shot.card alternates
shot 10-gate-to-gate light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card outgoingConnection
shot 11-trip-helpers light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card helpers
shot 05-tight-connection light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full
shot 06-passport dark -contrail.shot.tab passport
shot 07-friends light -contrail.shot.tab friends
shot 08-my-flights-light light -contrail.shot.tab flights
ls -l "$OUT"
