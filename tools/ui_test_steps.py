#!/usr/bin/env python3
"""Prints the steps (XCTest activities) of each failing test in a result bundle, with the seconds since the test
started, so a CI log shows where a UI test spent its time or which step failed.

    python3 tools/ui_test_steps.py ui-iphone.xcresult
"""
import json
import subprocess
import sys

MAX_LINES = 150
MAX_DEPTH = 3


def xcresult(*args):
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", *args],
                         capture_output=True, text=True, check=True).stdout
    return json.loads(out)


def walk(activities, start, depth, lines):
    for a in activities:
        if len(lines) >= MAX_LINES:
            return
        t = a.get("startTime")
        offset = f"{t - start:7.1f}s" if isinstance(t, (int, float)) and start is not None else "        "
        mark = " !!" if a.get("isAssociatedWithFailure") else ""
        lines.append(f"{offset} {'  ' * depth}{a.get('title', '?')}{mark}")
        if depth + 1 < MAX_DEPTH:
            walk(a.get("childActivities", []), start, depth + 1, lines)


def main(path):
    failures = xcresult("summary", "--path", path).get("testFailures", [])
    seen = set()
    for f in failures:
        test_id = f.get("testIdentifierString")
        if not test_id or test_id in seen:
            continue
        seen.add(test_id)
        print(f"== {test_id}: {f.get('failureText', '')}")
        try:
            runs = xcresult("activities", "--path", path, "--test-id", test_id).get("testRuns", [])
        except (subprocess.CalledProcessError, json.JSONDecodeError) as e:
            print(f"   (no steps: {e})")
            continue
        for run in runs:
            acts = run.get("activities", [])
            start = next((a["startTime"] for a in acts if isinstance(a.get("startTime"), (int, float))), None)
            lines = []
            walk(acts, start, 0, lines)
            print("\n".join(lines))


if __name__ == "__main__":
    main(sys.argv[1])
