#!/usr/bin/env bash
# Installs the test build on the running emulator or phone, uses the app the way a person would (SmokeTest.kt) and
# keeps the pictures it takes in out/shots. Fails when a step does.
set -euo pipefail
cd "$(dirname "$0")/.."
apks="${1:-out}"
app="$(find "$apks" -name '*-debug.apk' | head -1)"
tests="$(find "$apks" -name '*-debug-androidTest.apk' | head -1)"
package="$(sed -n 's/^contrail.applicationId=//p' gradle.properties).debug"

# A slow emulator's own launcher may stop answering; its dialog must not cover the app.
adb shell settings put global hide_error_dialogs 1
adb install -r -g "$app"
adb install -r -g "$tests"
mkdir -p out/shots
adb logcat -c
adb shell am instrument -w "$package.test/androidx.test.runner.AndroidJUnitRunner" | tee out/smoke.txt || true
adb pull "/sdcard/Android/data/$package/files/shots/." out/shots || true
adb logcat -d -b crash | tee out/shots/crash.txt | head -80
# `am instrument` ends with success even when a test failed, so its words decide.
grep -q '^OK (' out/smoke.txt
