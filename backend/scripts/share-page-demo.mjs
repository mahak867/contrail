// Serves the live page on this computer with made-up, encrypted flights, to look at it in a browser or take
// screenshots of it (the iOS workflow's screenshot job does). Nothing is deployed and no database is used.
//   node scripts/share-page-demo.mjs            serve on http://localhost:8788 and print a link for each flight
//   node scripts/share-page-demo.mjs --list     print the links and stop
// Needs Node 22.18 or later (it reads the page's TypeScript source directly).
import { createServer } from "node:http";
import { webcrypto as crypto } from "node:crypto";
import { pageHTML } from "../src/sharePage.ts";
import { LAND_JSON } from "../src/shareLand.ts";

const PORT = Number(process.env.PORT || 8788);
const now = Date.now();
const MIN = 60_000, H = 60 * MIN;
const R = Math.PI / 180;

function along(a, b, f) {
  const xyz = ([la, lo]) => [Math.cos(la * R) * Math.cos(lo * R), Math.cos(la * R) * Math.sin(lo * R), Math.sin(la * R)];
  const A = xyz(a), B = xyz(b);
  const d = Math.acos(Math.min(1, A[0] * B[0] + A[1] * B[1] + A[2] * B[2]));
  const u = Math.sin((1 - f) * d) / Math.sin(d), v = Math.sin(f * d) / Math.sin(d);
  const x = u * A[0] + v * B[0], y = u * A[1] + v * B[1], z = u * A[2] + v * B[2];
  return [Math.atan2(z, Math.hypot(x, y)) / R, Math.atan2(y, x) / R];
}
const round = (p) => [Math.round(p[0] * 1000) / 1000, Math.round(p[1] * 1000) / 1000];

const SFO = { code: "SFO", city: "San Francisco", tz: "America/Los_Angeles", lat: 37.619, lon: -122.375 };
const NRT = { code: "NRT", city: "Tokyo", tz: "Asia/Tokyo", lat: 35.765, lon: 140.386 };
const LHR = { code: "LHR", city: "London", tz: "Europe/London", lat: 51.47, lon: -0.454 };
const JFK = { code: "JFK", city: "New York", tz: "America/New_York", lat: 40.64, lon: -73.779 };
const BLR = { code: "BLR", city: "Bengaluru", tz: "Asia/Kolkata", lat: 13.199, lon: 77.706 };
const DEL = { code: "DEL", city: "Delhi", tz: "Asia/Kolkata", lat: 28.566, lon: 77.103 };

function inTheAir() {
  const dep = now - 4 * H - 10 * MIN, block = 11 * H;
  const f = 0.42;
  const trk = [];
  for (let i = 0; i <= 60; i++) {
    const g = (i / 60) * f;
    const p = along([SFO.lat, SFO.lon], [NRT.lat, NRT.lon], g);
    // A little off the great circle early on, as real departures are.
    trk.push(round([p[0] + 0.6 * Math.sin(Math.PI * Math.min(1, g * 6)) * (1 - g), p[1]]));
  }
  const pos = trk[trk.length - 1];
  return {
    v: 1, number: "UA 837", airline: "United Airlines", airlineCode: "UA", status: "enRoute",
    dep: { ...SFO, sched: dep - 25 * MIN, act: dep, terminal: "I", gate: "G92", delay: 25 },
    arr: { ...NRT, sched: dep - 25 * MIN + block, est: dep + block - 8 * MIN, terminal: "1", gate: "34", delay: 17 },
    pos: { lat: pos[0], lon: pos[1], alt: 36000, kt: 512, hdg: 292, at: now - 1 * MIN },
    ldg: dep + block - 15 * MIN, eta: { at: dep + block - 19 * MIN, km: 4770 }, trk, updated: now - 1 * MIN,
  };
}

function beforeDeparture() {
  const dep = now + 2 * H + 35 * MIN;
  return {
    v: 1, number: "VS 3", airline: "Virgin Atlantic", airlineCode: "VS", status: "scheduled",
    dep: { ...LHR, sched: dep - 20 * MIN, est: dep, terminal: "3", gate: "14", delay: 20 },
    arr: { ...JFK, sched: dep - 20 * MIN + 8 * H, est: dep + 8 * H - 10 * MIN, terminal: "4", delay: 10 },
    updated: now - 3 * MIN,
  };
}

function landed() {
  const dep = now - 3 * H;
  const trk = [];
  for (let i = 0; i <= 40; i++) trk.push(round(along([BLR.lat, BLR.lon], [DEL.lat, DEL.lon], i / 40)));
  return {
    v: 1, number: "6E 2131", airline: "IndiGo", airlineCode: "6E", status: "arrived",
    dep: { ...BLR, sched: dep, act: dep + 5 * MIN, terminal: "1", gate: "12", delay: 5 },
    arr: { ...DEL, sched: dep + 2 * H + 50 * MIN, act: dep + 2 * H + 41 * MIN, terminal: "1", gate: "28", belt: "7", delay: -9 },
    ldg: dep + 2 * H + 33 * MIN, trk, updated: now - 20 * MIN,
  };
}

const b64url = (u) => Buffer.from(u).toString("base64url");
async function seal(summary, idBytes) {
  const id = b64url(idBytes);
  const raw = crypto.getRandomValues(new Uint8Array(32));
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const box = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: new TextEncoder().encode(`contrail-share-v1:${id}`) },
    key, new TextEncoder().encode(JSON.stringify(summary))));
  const combined = new Uint8Array(12 + box.length);
  combined.set(iv);
  combined.set(box, 12);
  return { id, key: b64url(raw), blob: Buffer.from(combined).toString("base64") };
}

const flights = { "in-the-air": inTheAir(), "before-departure": beforeDeparture(), "landed": landed() };
const shares = {};
let n = 1;
for (const [name, s] of Object.entries(flights)) {
  const idBytes = new Uint8Array(16).fill(n++);
  shares[name] = await seal(s, idBytes);
}
const links = Object.entries(shares).map(([name, x]) => `${name} http://localhost:${PORT}/s/${x.id}#${x.key}`);

if (process.argv.includes("--list")) {
  console.log(links.join("\n"));
  process.exit(0);
}

const byId = Object.fromEntries(Object.values(shares).map((x) => [x.id, x]));
createServer((req, res) => {
  const url = new URL(req.url, `http://localhost:${PORT}`);
  if (url.pathname === "/s/map/land-v1.json") {
    res.writeHead(200, { "content-type": "application/json" });
    return res.end(LAND_JSON);
  }
  const m = /^\/s\/([A-Za-z0-9_-]{22})(\/data)?$/.exec(url.pathname);
  const share = m && byId[m[1]];
  if (!share) { res.writeHead(404); return res.end(); }
  if (m[2]) {
    res.writeHead(200, { "content-type": "application/json" });
    return res.end(JSON.stringify({ v: 1, blob: share.blob, updatedAt: now - 2 * MIN, expiresAt: now + 14 * H }));
  }
  res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
  res.end(pageHTML);
}).listen(PORT, () => console.log(links.join("\n")));
