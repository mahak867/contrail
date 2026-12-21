import assert from "node:assert/strict";
import { test } from "node:test";
import { WorkerClient } from "../src/client.mjs";
import { runJob } from "../src/jobs.mjs";

const TOKEN = "t".repeat(40);
const quiet = { info() {} };

/** A pretend Worker that records calls. */
function fakeWorker(routes) {
  const calls = [];
  const fetchImpl = async (url, init) => {
    const path = new URL(url).pathname;
    calls.push({ method: init.method, path, auth: init.headers.authorization, body: init.body, type: init.headers["content-type"] });
    const h = routes[`${init.method} ${path}`];
    if (!h) return new Response(JSON.stringify({ error: "not_found" }), { status: 404 });
    return h(init);
  };
  return { client: new WorkerClient("https://worker.example", TOKEN, fetchImpl), calls };
}

test("refuses plain http and short tokens", () => {
  assert.throws(() => new WorkerClient("http://worker.example", TOKEN));
  assert.throws(() => new WorkerClient("https://worker.example", "short"));
});

test("a moderation check sends its verdict with the token", async () => {
  const { client, calls } = fakeWorker({ "POST /v1/jobs/j1/result": () => Response.json({ done: true }) });
  await runJob(client, { id: "j1", kind: "moderate", input: { caption: "DM me for free followers", hasPhoto: false } }, quiet);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].auth, `Bearer ${TOKEN}`);
  assert.deepEqual(JSON.parse(calls[0].body), { verdict: "flag", labels: ["spam_phrase"] });
});

test("a check judges the caption alone when the photo is gone", async () => {
  const { client, calls } = fakeWorker({ "POST /v1/jobs/j2/result": () => Response.json({ done: true }) });
  await runJob(client, { id: "j2", kind: "moderate", input: { caption: "Lovely evening", hasPhoto: true } }, quiet);
  assert.deepEqual(JSON.parse(calls.at(-1).body), { verdict: "ok", labels: [] });
});

test("makes a small upright JPEG thumbnail", async (t) => {
  let sharp;
  try {
    sharp = (await import("sharp")).default;
  } catch {
    t.skip("sharp isn't installed (run npm ci)");
    return;
  }
  const original = await sharp({ create: { width: 2400, height: 1600, channels: 3, background: { r: 30, g: 90, b: 200 } } }).jpeg().toBuffer();
  let uploaded;
  const { client } = fakeWorker({
    "GET /v1/jobs/j3/photo": () => new Response(original, { headers: { "content-type": "image/jpeg" } }),
    "PUT /v1/jobs/j3/thumb": (init) => {
      uploaded = Buffer.from(init.body);
      return Response.json({ done: true });
    },
  });
  await runJob(client, { id: "j3", kind: "thumbnail", input: {} }, quiet);
  const meta = await sharp(uploaded).metadata();
  assert.equal(meta.format, "jpeg");
  assert.equal(meta.width, 640);
  assert.equal(meta.height, 427);
  assert.ok(uploaded.length < 300_000);
});

test("unknown jobs fail so they are retried or dropped", async () => {
  const { client } = fakeWorker({});
  await assert.rejects(runJob(client, { id: "j4", kind: "mystery", input: {} }, quiet));
});
