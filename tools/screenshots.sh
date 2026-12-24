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
# SHOTS, when set, is a bash regex: only the screenshots whose names match it are taken (CI's "shots" input).
shot() {
  local name="$1" appearance="$2"; shift 2
  if [ -n "${SHOTS:-}" ] && ! [[ "$name" =~ $SHOTS ]]; then return 0; fi
  xcrun simctl ui "$UDID" appearance "$appearance"
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  sleep 1
  rm -f "$READY"
  xcrun simctl launch "$UDID" "$BUNDLE" -contrail.shot 1 -onboarding.done YES "$@" >/dev/null
  # A fixed timer is not enough: on a busy CI runner the app can sit on its white launch screen for well over
  # ten seconds (stalled reading system files). Wait until the app says the screen is ready, then let maps,
  # weather and other data load.
  local waited=0
  while [ ! -f "$READY" ] && [ "$waited" -lt 180 ]; do sleep 1; waited=$((waited + 1)); done
  [ -f "$READY" ] || echo "warning: $name did not report ready within 180 s"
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
shot 12-weather-outlook dark -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card outlook -contrail.shot.weather YES
shot 13-plane-day light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card inbound
shot 14-window-side dark -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card windowSide
# Airport guide: the card in the flight details, then the full page (made-up places, AirportGuideSamples).
shot guide-01-card light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card airportGuide
shot guide-02-page dark -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card airportGuide -contrail.shot.guide YES
# Arrival phrasebook (iOS 18 Translation; fixed sample Japanese here, the simulator can't translate) and its full-screen view.
shot phrasebook-01-card dark -contrail.shot.tab flights -contrail.shot.flight "VL 3" -contrail.shot.detent full -contrail.shot.card arrival
shot phrasebook-02-show-to-someone light -contrail.shot.tab flights -contrail.shot.flight "VL 3" -contrail.shot.detent full -contrail.shot.card arrival -contrail.shot.phrasebook large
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
# Trips: the Trips page in Passport and the trip groups in My Flights; route hazards on a flight in the air and one
# before takeoff (made-up SIGMET, G-AIRMET and pilot report, since live hazards come and go).
shot trips-01-passport-trips dark -contrail.shot.tab passport -contrail.shot.trips YES
shot trips-02-my-flights light -contrail.shot.tab flights -contrail.shot.detent full
shot hazards-01-in-the-air dark -contrail.shot.tab flights -contrail.shot.flight "VL 12" -contrail.shot.detent full -contrail.shot.card hazards -contrail.shot.hazards YES
shot hazards-02-before-takeoff light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card hazards -contrail.shot.hazards YES
# Schedule watch: a flight the airline retimed weeks ahead ("Your flight changed", made-up booked schedule), and holding
# plus a go-around on the arrival forecast (made-up approach track).
shot schedule-01-flight-changed dark -contrail.shot.tab flights -contrail.shot.flight "VL 3" -contrail.shot.detent full -contrail.shot.schedule YES
shot holding-01-arrival-forecast light -contrail.shot.tab flights -contrail.shot.flight "VL 12" -contrail.shot.detent full -contrail.shot.card arrivalForecast -contrail.shot.holding YES
# The hazard layer on the flight map (made-up reports), and the replay of a flown flight (made-up recorded track).
shot hazardmap-01-in-the-air dark -contrail.shot.tab flights -contrail.shot.flight "VL 12" -contrail.shot.detent collapsed -contrail.shot.hazards YES -contrail.shot.hazardmap YES
shot hazardmap-02-before-takeoff light -contrail.shot.tab flights -contrail.shot.flight "HY 431" -contrail.shot.detent collapsed -contrail.shot.hazards YES -contrail.shot.hazardmap YES -contrail.shot.hazardlegend YES
shot replay-01-flight-replay dark -contrail.shot.tab flights -contrail.shot.flight "CB 907" -contrail.shot.replay YES
shot replay-02-flight-replay-light light -contrail.shot.tab flights -contrail.shot.flight "CB 907" -contrail.shot.replay YES
shot replay-03-passport-replays light -contrail.shot.tab passport -contrail.shot.replays YES
# A flight a friend sent by AirDrop: "Follow this flight".
shot follow-01-airdropped-flight dark -contrail.shot.tab flights -contrail.shot.follow YES
shot follow-02-airdropped-flight-light light -contrail.shot.tab flights -contrail.shot.follow YES
# "What's that plane?": the planes over you on the sky chart and the list, with made-up planes over San Francisco.
shot sky-01-whats-that-plane dark -contrail.shot.tab flights -contrail.shot.sky YES
shot sky-02-whats-that-plane-light light -contrail.shot.tab flights -contrail.shot.sky YES
# A plane's details from the sky view (the camera view needs a real camera and motion sensors, so it isn't shot here).
shot sky-03-plane-details dark -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail VLA12
shot sky-04-plane-details-light light -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail VLA12
# The same planes on the map around you (range rings, trails, callsigns kept apart), and the list with its details.
shot sky-05-map dark -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skymode map
shot sky-06-map-light light -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skymode map
shot sky-07-list dark -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skylist YES
# The details on a known route (the whole route framed, its progress and times) scrolled to height and speed seen this
# session, then a plane on an unknown route (its path while you watched and a heading arrow) at the top and scrolled.
shot sky-detail-map-01-known-route-history dark -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail VLA12 -contrail.shot.skydetailpart history
shot sky-detail-map-02-unknown-route dark -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail DAL481
shot sky-detail-map-03-unknown-route-history light -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail DAL481 -contrail.shot.skydetailpart history
# Live page, year recap and Siri: the Live page sheet for the flight in the air with a made-up page (nothing is sent),
# the Year in review story on its last card (the year on one card), and what Siri says and shows for the demo trip.
shot share-01-live-page-sheet dark -contrail.shot.tab flights -contrail.shot.livepage YES
shot share-02-live-page-sheet-light light -contrail.shot.tab flights -contrail.shot.livepage YES
shot recap-01-year-in-review dark -contrail.shot.tab passport -contrail.shot.story recap
shot siri-01-answers dark -contrail.shot.tab flights -contrail.shot.siri YES
shot siri-02-answers-light light -contrail.shot.tab flights -contrail.shot.siri YES
shot sky-detail-map-02-looked-up-route dark -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail DAL481
shot sky-detail-map-03-looked-up-route-history light -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail DAL481 -contrail.shot.skydetailpart history
# A plane no route database lists: the path seen while you watched and a heading arrow.
shot sky-detail-map-04-unknown-route dark -contrail.shot.tab flights -contrail.shot.sky YES -contrail.shot.skydetail SWA2210
# Widgets: the trip widgets' faces (Today's trip, trip countdown, latest print) on a preview page, since simctl can't
# capture a real Home Screen widget.
shot widgets-01-today-trip dark -contrail.shot.tab flights -contrail.shot.widgets trip
shot widgets-02-countdown-print dark -contrail.shot.tab flights -contrail.shot.widgets more
# Lock Screen widgets (trip countdown, Today's trip) on a Lock Screen mock-up, in the Lock Screen's one-colour style.
shot widgets-03-lock-screen dark -contrail.shot.tab flights -contrail.shot.widgets lock
shot widgets-04-lock-screen-trip dark -contrail.shot.tab flights -contrail.shot.widgets lockTrip
# Flight feed (Friends > Flight feed) with made-up posts: the feed in dark and light, a post's comments, and a new post
# from one of your flights.
shot feed-01-flight-feed dark -contrail.shot.tab friends -contrail.shot.feed list
shot feed-02-flight-feed-light light -contrail.shot.tab friends -contrail.shot.feed list
shot feed-03-comments dark -contrail.shot.tab friends -contrail.shot.feed comments
shot feed-04-new-post light -contrail.shot.tab friends -contrail.shot.feed compose
# The feed on a bad network: saved posts while offline, with the offline banner, a post waiting to go up and a like
# waiting to be sent (dark); and the server failing with nothing saved, which offers Try again (light).
shot social-offline-01 dark -contrail.shot.tab friends -contrail.shot.feed list -contrail.shot.feednet offline
shot social-error-01 light -contrail.shot.tab friends -contrail.shot.feed list -contrail.shot.feednet error
# For You: the ranked feed with the trending airports and aircraft of the last day above it.
shot social-foryou-01 dark -contrail.shot.tab friends -contrail.shot.feed foryou
# The feed's Activity screen: grouped likes, comments, new followers and mentions, new ones marked, with the badge's
# heart in the feed's toolbar.
shot social-activity-01 dark -contrail.shot.tab friends -contrail.shot.feed activity
# A profile on the flight feed (made-up people): header, travel counts and photo grid.
shot social-profile-01 dark -contrail.shot.tab friends -contrail.shot.feed profile
# Contrail Premium with sample prices (₹149 and ₹999): the paywall, the plan page, the delay forecast's place on the
# free plan, and the row in Settings. Every other screenshot runs with plans off, as the app is without them.
shot premium-01-paywall dark -contrail.shot.tab flights -contrail.shot.plans free -contrail.shot.premium paywall
shot premium-02-paywall-light light -contrail.shot.tab flights -contrail.shot.plans free -contrail.shot.premium paywall
shot premium-03-plan dark -contrail.shot.tab flights -contrail.shot.plans premium -contrail.shot.premium plan
shot premium-04-locked-forecast dark -contrail.shot.tab flights -contrail.shot.plans free -contrail.shot.flight "HY 431" -contrail.shot.detent full -contrail.shot.card forecast
shot premium-05-settings light -contrail.shot.tab flights -contrail.shot.plans free -contrail.shot.premium settings
# Someone else's profile with "Report this person?" open: the same reasons as posts, for their photo, name or bio.
shot social-profile-02-report light -contrail.shot.tab friends -contrail.shot.feed profile-report
# First run: the welcome, What's new and an empty My Flights (the demo flights come back on the next launch).
shot 18-onboard-welcome dark -contrail.shot.launch welcome
shot 19-onboard-whats-new light -contrail.shot.launch whatsNew
shot 20-onboard-empty-flights dark -contrail.shot.tab flights -contrail.shot.empty YES

# Accessibility: two key screens at a large accessibility text size (Dynamic Type), then back to the default size.
if [ -n "${SHOTS:-}" ] && ! [[ "a11y-" =~ $SHOTS ]]; then
  echo "skipping the accessibility screenshots (SHOTS=$SHOTS)"
elif xcrun simctl ui "$UDID" content_size accessibility-extra-large; then
  WAIT=15 shot a11y-my-flights dark -contrail.shot.tab flights -contrail.shot.detent full
  shot a11y-flight-detail light -contrail.shot.tab flights -contrail.shot.flight "VL 12" -contrail.shot.detent full
  xcrun simctl ui "$UDID" content_size large || true
else
  echo "warning: could not set the text size; skipping the accessibility screenshots"
fi

# The paywall at a large accessibility text size, where its buttons scroll with the offer.
if [ -n "${SHOTS:-}" ] && ! [[ "premium-06-paywall-large-text" =~ $SHOTS ]]; then
  echo "skipping the large text paywall (SHOTS=$SHOTS)"
elif xcrun simctl ui "$UDID" content_size accessibility-large; then
  shot premium-06-paywall-large-text dark -contrail.shot.tab flights -contrail.shot.plans free -contrail.shot.premium paywall
  xcrun simctl ui "$UDID" content_size large || true
else
  echo "warning: could not set the text size; skipping the large text paywall"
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
if [ -n "${SHOTS:-}" ] && ! [[ "ipad-" =~ $SHOTS ]]; then
  echo "skipping the iPad screenshots (SHOTS=$SHOTS)"
elif [ -n "$IPAD" ]; then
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
