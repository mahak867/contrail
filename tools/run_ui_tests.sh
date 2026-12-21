#!/bin/bash
# Runs ContrailUITests on one simulator from the build in ./build (xcodebuild build-for-testing), and prints what a
# person needs to see a failure without opening the result bundle: the failing lines, the accessibility tree the
# test printed when it failed, and the screenshots (base64 JPEG, decode with scripts that read the log).
#
#   tools/run_ui_tests.sh <simulator udid> <label>
set -u
UDID="$1"
LABEL="$2"
RESULT="ui-$LABEL.xcresult"
LOG="ui-$LABEL.log"
rm -rf "$RESULT"

# Only this simulator runs: the runner is small, and a second booted simulator (or the unit tests' clones) leaves too
# little for the app under test, so every UI query waits out its timeout. Booting it here, rather than before the build,
# also keeps it out of the way of the unit tests, which clone the simulator and need it shut down.
xcrun simctl shutdown all >/dev/null 2>&1 || true
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true

# A fresh simulator does a lot of one-time work on an app's first launch (MapKit's resources, font and shader caches).
# Launching the app once now, before the tests, keeps that out of the first test's time.
# It starts empty so it saves no flights: a test that wants the empty list would otherwise find the demo flights.
APP_PATH="build/Build/Products/Debug-iphonesimulator/Contrail.app"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP_PATH/Info.plist" 2>/dev/null || echo com.example.contrail)
if xcrun simctl install "$UDID" "$APP_PATH" >/dev/null 2>&1; then
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -contrail.uitest 1 -contrail.shot 1 -contrail.shot.empty YES -onboarding.done YES -map.style standard >/dev/null 2>&1 || true
  sleep 45
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
fi

# Progress is printed as it happens, so a run that is stopped still shows how far it got. A test that hangs is
# stopped after 5 minutes.
xcodebuild test-without-building \
  -project Contrail.xcodeproj \
  -scheme Contrail \
  -destination "id=$UDID" \
  -derivedDataPath build \
  -only-testing:ContrailUITests \
  -parallel-testing-enabled NO \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 300 \
  -maximum-test-execution-time-allowance 600 \
  -resultBundlePath "$RESULT" \
  CODE_SIGNING_ALLOWED=NO 2>&1 \
  | tee "$LOG" \
  | grep --line-buffered -E "error:|Test [Cc]ase .*(started|passed|failed|skipped)|Executed [0-9]+ test|TEST (EXECUTE )?(SUCCEEDED|FAILED)|Never appeared|Never went away|exceeded|Restarting|animations complete notification not received|Failed to|Timed out" \
  ; codes=("${PIPESTATUS[@]}")
status=${codes[0]}

if [ $status -ne 0 ]; then
  echo "---- failing tests ($LABEL) ----"
  grep -E 'failed|recorded an issue|Never appeared|Never went away|✘' "$LOG" | grep -v 'warning:' | tail -n 60 || true
  echo "---- accessibility trees at failure ($LABEL) ----"
  awk '/---- UI tree at failure/{p=1; n=0} p{print; n++} /---- end UI tree ----/{p=0} n>500{p=0}' "$LOG" | head -n 3000 || true
  # What each failing test did, step by step with the seconds since it started (where a wait went, which query hung).
  echo "---- steps of the failing tests ($LABEL) ----"
  python3 "$(dirname "$0")/ui_test_steps.py" "$RESULT" || true
  # Screenshots kept with the results (the tests' own and XCTest's on failure), printed so they can be read from the log.
  out="ui-$LABEL-attachments"
  rm -rf "$out"
  if xcrun xcresulttool export attachments --path "$RESULT" --output-path "$out" >/dev/null 2>&1; then
    count=0
    for f in "$out"/*.png "$out"/*.jpg "$out"/*.jpeg; do
      [ -f "$f" ] || continue
      count=$((count + 1))
      [ $count -le 12 ] || break
      n="$LABEL-$(basename "$f" | sed 's/\.[a-z]*$//')"
      sips -s format jpeg -s formatOptions 60 -Z 900 "$f" --out "/tmp/$n.jpg" >/dev/null 2>&1 || continue
      echo "=====BEGIN $n.jpg====="
      base64 -b 76 -i "/tmp/$n.jpg"
      echo "=====END $n.jpg====="
    done
    [ -f "$out/manifest.json" ] && echo "---- attachment manifest ----" && head -c 6000 "$out/manifest.json" && echo
  else
    echo "(no attachments exported)"
  fi
fi
exit $status
