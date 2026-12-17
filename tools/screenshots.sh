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
# The app writes this file once the requested screen is on show (ScreenshotScenario.markReady).
READY="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Library/Caches/contrail-shot-ready"

# shot <file name> <light|dark> [launch arguments...]
shot() {
  local name="$1" appearance="$2"; shift 2
  xcrun simctl ui "$UDID" appearance "$appearance"
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  sleep 1
  rm -f "$READY"
  xcrun simctl launch --stdout=/tmp/app-out.txt --stderr=/tmp/app-err.txt "$UDID" "$BUNDLE" -contrail.shot 1 -onboarding.done YES "$@" || echo "launch failed: $?"
  # A fixed timer is not enough: on a busy CI runner the app can sit on its white launch screen for well over
  # ten seconds (stalled reading system files). Wait until the app says the screen is ready, then let maps,
  # weather and other data load.
  local waited=0
  while [ ! -f "$READY" ] && [ "$waited" -lt 180 ]; do sleep 1; waited=$((waited + 1)); done
  if [ ! -f "$READY" ]; then
    echo "warning: $name did not report ready within 180 s"
    if [ -z "${DIAG_DONE:-}" ]; then
      DIAG_DONE=1
      echo "---- is the app running? ----"
      xcrun simctl spawn "$UDID" launchctl list 2>/dev/null | grep -i contrail || echo "not running"
      echo "---- crash reports ----"
      for f in $(ls -t ~/Library/Logs/DiagnosticReports/Contrail* 2>/dev/null | head -n 2); do echo "== $f"; head -c 6000 "$f"; echo; done
      echo "---- app stdout/stderr ----"; tail -n 80 /tmp/app-out.txt /tmp/app-err.txt 2>/dev/null || true
      echo "---- all crash reports, newest ----"; ls -lt ~/Library/Logs/DiagnosticReports 2>/dev/null | head -n 8
      for f in $(ls -t ~/Library/Logs/DiagnosticReports/* 2>/dev/null | head -n 1); do echo "== $f"; head -c 8000 "$f"; echo; done
      echo "---- system log about Contrail (last 4 min) ----"
      xcrun simctl spawn "$UDID" log show --last 4m --style compact --predicate 'eventMessage CONTAINS[c] "contrail" OR process == "Contrail"' 2>/dev/null | grep -viE "locationd|tccd" | tail -n 120 || true
      echo "---- app log (last 2 min) ----"
      xcrun simctl spawn "$UDID" log show --last 2m --style compact --predicate 'process == "Contrail"' 2>/dev/null | tail -n 60 || true
    fi
  fi
  sleep "${WAIT:-12}"
  xcrun simctl io "$UDID" screenshot --type=png "$OUT/$name.png" >/dev/null
  echo "captured $name"
}

# The first launch seeds the demo flights and lets map tiles load.
WAIT=20 shot 01-my-flights dark -contrail.shot.tab flights
if [ -n "${DIAG_DONE:-}" ]; then echo "diagnostics printed, stopping"; exit 0; fi
shot 02-in-the-air dark -contrail.shot.tab flights -contrail.shot.flight "VL 12"
shot 03-long-delay-your-rights dark -contrail.shot.tab flights -contrail.shot.flight "HY 702" -contrail.shot.detent full
shot 04-cancelled-your-rights dark -contrail.shot.tab flights -contrail.shot.flight "CB 515" -contrail.shot.detent full -contrail.shot.card rights
shot 09-other-nonstop-flights dark -contrail.shot.tab flights -contrail.shot.flight "CB 515" -contrail.shot.detent full -contrail.shot.card alternates
shot 10-gate-to-gate light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card outgoingConnection
shot 11-trip-helpers light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card helpers
shot 12-weather-outlook dark -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card outlook -contrail.shot.weather YES
shot 13-plane-day light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card inbound
shot 14-window-side dark -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card windowSide
shot 15-on-time-record light -contrail.shot.tab flights -contrail.shot.flight "VL 3" -contrail.shot.detent full -contrail.shot.card history
shot 16-airport-outlook dark -contrail.shot.weather YES -contrail.shot.airport DEL -contrail.shot.section outlook
shot 17-board-at-a-glance light -contrail.shot.airport DEL -contrail.shot.section insights
shot 05-tight-connection light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full
shot 06-passport dark -contrail.shot.tab passport
shot 07-friends light -contrail.shot.tab friends
shot 08-my-flights-light light -contrail.shot.tab flights
# Contrail Prints: the print on a flight that has landed (CB 907), and the gallery opened from Passport.
shot 21-print-card dark -contrail.shot.tab flights -contrail.shot.flight "CB 907" -contrail.shot.detent full -contrail.shot.card history
shot 22-print-gallery dark -contrail.shot.tab passport -contrail.shot.prints YES
shot 23-arrival-weather light -contrail.shot.tab flights -contrail.shot.flight "VL 3" -contrail.shot.detent full -contrail.shot.card arrival -contrail.shot.weather YES
shot 24-leave-directions dark -contrail.shot.tab flights -contrail.shot.flight "HY 88" -contrail.shot.detent full -contrail.shot.card leave
# Badges: the grid (opened over Passport) and the unlock pop-up.
shot badges-01-grid dark -contrail.shot.tab passport -contrail.shot.badges grid
shot badges-02-unlock dark -contrail.shot.tab passport -contrail.shot.badges unlock
# A flight a friend sent by AirDrop: "Follow this flight".
shot follow-01-airdropped-flight dark -contrail.shot.tab flights -contrail.shot.follow YES
shot follow-02-airdropped-flight-light light -contrail.shot.tab flights -contrail.shot.follow YES
# Widgets: the trip widgets' faces (Today's trip, trip countdown, latest print) on a preview page, since simctl can't
# capture a real Home Screen widget.
shot widgets-01-today-trip dark -contrail.shot.tab flights -contrail.shot.widgets trip
shot widgets-02-countdown-print dark -contrail.shot.tab flights -contrail.shot.widgets more
# First run: the welcome, What's new and an empty My Flights (the demo flights come back on the next launch).
shot 18-onboard-welcome dark -contrail.shot.launch welcome
shot 19-onboard-whats-new light -contrail.shot.launch whatsNew
shot 20-onboard-empty-flights dark -contrail.shot.tab flights -contrail.shot.empty YES

# Accessibility: two key screens at a large accessibility text size (Dynamic Type), then back to the default size.
if xcrun simctl ui "$UDID" content_size accessibility-extra-large; then
  WAIT=15 shot a11y-my-flights dark -contrail.shot.tab flights -contrail.shot.detent full
  shot a11y-flight-detail light -contrail.shot.tab flights -contrail.shot.flight "VL 12" -contrail.shot.detent full
  xcrun simctl ui "$UDID" content_size large || true
else
  echo "warning: could not set the text size; skipping the accessibility screenshots"
fi

# iPad: the split view, with the flights list and the open flight side by side, in portrait and landscape.
echo "iPad simulators on this runner:"
xcrun simctl list devices available | grep -i "ipad" || true
IPAD=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
c = [x for r, v in sorted(d.items(), reverse=True) if "iOS" in r for x in v if x["name"].startswith("iPad")]
pick = [x for x in c if "Pro 11" in x["name"]] or [x for x in c if "Air 11" in x["name"]] or [x for x in c if "11" in x["name"]] or c
print(pick[0]["udid"] if pick else "")
')
if [ -n "$IPAD" ]; then
  xcrun simctl shutdown "$UDID" 2>/dev/null || true
  UDID="$IPAD"
  xcrun simctl boot "$UDID" 2>/dev/null || true
  xcrun simctl bootstatus "$UDID" -b
  xcrun simctl install "$UDID" "$APP"
  xcrun simctl privacy "$UDID" grant location "$BUNDLE" || true
  xcrun simctl status_bar "$UDID" override --batteryState charged --batteryLevel 100 --wifiBars 3 || true
  READY="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Library/Caches/contrail-shot-ready"

  WAIT=20 shot ipad-01-flights-portrait-dark dark -contrail.shot.tab flights -contrail.shot.flight "VL 12"
  shot ipad-02-passport-portrait-light light -contrail.shot.tab passport
  shot ipad-03-rights-portrait-light light -contrail.shot.tab flights -contrail.shot.flight "CB 515" -contrail.shot.detent full -contrail.shot.card rights

  # simctl cannot rotate a device, so turn it with the Simulator app's Device menu; the app also asks for
  # landscape itself (-contrail.shot.orientation), in case the menu is out of reach on the runner.
  open -a Simulator --args -CurrentDeviceUDID "$UDID" || true
  sleep 10
  osascript -e 'tell application "Simulator" to activate' -e 'delay 1' \
    -e 'tell application "System Events" to tell process "Simulator" to click menu item "Rotate Left" of menu "Device" of menu bar 1' \
    || echo "warning: could not rotate the iPad from the Simulator menu"
  sleep 3
  shot ipad-04-flights-landscape-light light -contrail.shot.orientation landscape -contrail.shot.tab flights -contrail.shot.flight "VL 12"
  shot ipad-05-connection-landscape-dark dark -contrail.shot.orientation landscape -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card outgoingConnection
  shot ipad-06-friends-landscape-dark dark -contrail.shot.orientation landscape -contrail.shot.tab friends
  for f in "$OUT"/ipad-*.png; do echo "$(basename "$f"): $(sips -g pixelWidth -g pixelHeight "$f" | awk '/pixel/ {printf "%s ", $2}')"; done
else
  echo "warning: no iPad simulator on this runner; skipping the iPad screenshots"
fi
ls -l "$OUT"
