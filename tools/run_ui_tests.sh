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

status=0
xcodebuild test-without-building \
  -project Contrail.xcodeproj \
  -scheme Contrail \
  -destination "id=$UDID" \
  -derivedDataPath build \
  -only-testing:ContrailUITests \
  -parallel-testing-enabled NO \
  -resultBundlePath "$RESULT" \
  CODE_SIGNING_ALLOWED=NO > "$LOG" 2>&1 || status=$?

grep -E 'error:|Test Case .* (passed|failed|skipped)|Executed [0-9]+ test|TEST (EXECUTE )?(SUCCEEDED|FAILED)' "$LOG" \
  || tail -n 80 "$LOG"

if [ $status -ne 0 ]; then
  echo "---- failing tests ($LABEL) ----"
  grep -E 'failed|recorded an issue|Never appeared|Never went away|✘' "$LOG" | grep -v 'warning:' | tail -n 60 || true
  echo "---- accessibility trees at failure ($LABEL) ----"
  awk '/---- UI tree at failure/{p=1; n=0} p{print; n++} /---- end UI tree ----/{p=0} n>500{p=0}' "$LOG" | head -n 3000 || true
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
