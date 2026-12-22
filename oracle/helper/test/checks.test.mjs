import assert from "node:assert/strict";
import { test } from "node:test";
import { backoffSeconds, captionLabels, normalise, thumbSize, verdictFor } from "../src/checks.mjs";

test("ordinary captions pass", () => {
  for (const c of ["Sunrise over the Alps from 12A", "Finally flew the A350! Smooth landing in Delhi 🙌", "", "Gate 42, 7 min late"]) {
    assert.deepEqual(captionLabels(c), [], c);
  }
  assert.equal(verdictFor([]), "ok");
});

test("spam phrases, contact details, shouting and repetition are flagged", () => {
  assert.deepEqual(captionLabels("DM me for cheap tickets!!"), ["spam_phrase"]);
  assert.deepEqual(captionLabels("Whats-app me: +91 98765 43210"), ["contact"]);
  assert.deepEqual(captionLabels("write to deals@example.com"), ["contact"]);
  assert.deepEqual(captionLabels("THIS IS THE BEST AIRLINE IN THE WORLD"), ["shouting"]);
  assert.deepEqual(captionLabels("wowwwwwwwwwwwww"), ["repetition"]);
  assert.deepEqual(captionLabels("buy buy buy buy buy buy buy buy now"), ["repetition"]);
  assert.equal(verdictFor(["contact"]), "flag");
});

test("matching ignores accents and punctuation", () => {
  assert.equal(normalise("Gíveaway!!! Crypto…"), "giveaway crypto");
  assert.deepEqual(captionLabels("Gíveaway time"), ["spam_phrase"]);
});

test("thumbnail sizes keep the shape and never enlarge", () => {
  assert.deepEqual(thumbSize(4000, 3000), { width: 640, height: 480 });
  assert.deepEqual(thumbSize(1200, 1600), { width: 480, height: 640 });
  assert.deepEqual(thumbSize(300, 200), { width: 300, height: 200 });
  assert.equal(thumbSize(0, 10), null);
});

test("backs off when the Worker can't be reached", () => {
  assert.equal(backoffSeconds(0), 20);
  assert.equal(backoffSeconds(1), 40);
  assert.equal(backoffSeconds(3), 160);
  assert.equal(backoffSeconds(20), 300);
});
