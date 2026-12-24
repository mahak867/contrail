#!/usr/bin/env node
// Load test of the flight feed, entirely on this computer: no request leaves the machine.
//
// It bundles the real Worker (src/index.ts, wrapped by scripts/loadtest-worker.mjs so D1's own rows_read and
// rows_written come back per request), runs it in Miniflare (the workerd runtime with a local, in-memory D1), seeds a
// realistic feed straight into that D1, then:
//   1. profile  one action at a time, to measure what each request costs (D1 rows, queries, SQL time, CPU, latency)
//   2. ramp     a mix of virtual users at rising concurrency (p50/p95/p99, errors, 429s, throughput)
//   3. abuse    one client hammering likes, to check the limits answer 429 and what a refused request costs
// and prints Markdown tables plus what that means on Cloudflare's free plan. See LOADTEST.md.
//
//   npm run loadtest                       # 5,000 accounts, 50,000 posts, 1/4/16/64 virtual users, 20 s each
//   npm run loadtest -- --quick            # a 1-minute smoke run on a small feed
//   npm run loadtest -- --levels 1,8,32 --seconds 30 --cache on --json /tmp/lt.json
//
// Options: --accounts N --posts N --seconds S --levels a,b,c --profile N (requests per action in phase 1)
//          --cache on|off (default off: the live server is on workers.dev, where the Cache API stores nothing)
//          --limiters on|off (default off: per-minute limits counted in D1; on: the Workers Rate Limiting bindings
//          from wrangler.toml, which write nothing to D1)
//          --json FILE (raw results) --seed N (random seed; the same seed gives the same feed)

import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { performance } from "node:perf_hooks";
import { build } from "esbuild";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
// Requests go to Miniflare's own loopback server; the host name is never resolved.
const ORIGIN = "http://contrail.loadtest.local";
const DAY = 86_400_000;

// MARK: Options

function options(argv) {
  const o = { accounts: 5000, posts: 50000, seconds: 20, levels: [1, 4, 16, 64], profile: 150, cache: "off", limiters: "off", json: null, seed: 7, quick: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const v = () => argv[++i];
    if (a === "--quick") o.quick = true;
    else if (a === "--accounts") o.accounts = Number(v());
    else if (a === "--posts") o.posts = Number(v());
    else if (a === "--seconds") o.seconds = Number(v());
    else if (a === "--levels") o.levels = v().split(",").map(Number);
    else if (a === "--profile") o.profile = Number(v());
    else if (a === "--cache") o.cache = v();
    else if (a === "--limiters") o.limiters = v();
    else if (a === "--json") o.json = v();
    else if (a === "--seed") o.seed = Number(v());
    else throw new Error(`unknown option ${a}`);
  }
  if (o.quick) Object.assign(o, { accounts: Math.min(o.accounts, 500), posts: Math.min(o.posts, 5000), seconds: Math.min(o.seconds, 5), levels: [1, 8, 32], profile: Math.min(o.profile, 40) });
  return o;
}

// MARK: Deterministic randomness

function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** Picks 0..n-1 with weight 1 / (rank + 1)^s: a few items get most of the picks (popular accounts, busy routes). */
function zipf(n, s, rand) {
  const cum = new Float64Array(n);
  let sum = 0;
  for (let i = 0; i < n; i++) cum[i] = sum += 1 / Math.pow(i + 1, s);
  return () => {
    const x = rand() * sum;
    let lo = 0;
    let hi = n - 1;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (cum[mid] < x) lo = mid + 1;
      else hi = mid;
    }
    return lo;
  };
}

/** Pareto-distributed whole number with the given minimum scale and shape, capped. */
function pareto(rand, scale, shape, cap) {
  return Math.min(cap, Math.floor(scale / Math.pow(1 - rand(), 1 / shape)));
}

const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
function idFrom(rand) {
  let s = "";
  for (let i = 0; i < 22; i++) s += B64[Math.floor(rand() * 64)];
  return s;
}

/** A lower-case UUID-shaped key, as the app sends (its outbox item's id). */
function keyFrom(rand) {
  const h = Array.from({ length: 32 }, () => "0123456789abcdef"[Math.floor(rand() * 16)]).join("");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

function tokenFor(i) {
  return createHash("sha256").update(`contrail-loadtest-token-${i}`).digest("hex");
}

/** What the Worker stores for a bearer token: SHA-256 of its 32 bytes (src/crypto.ts idForToken). */
function keyIdFor(token) {
  return createHash("sha256").update(Buffer.from(token, "hex")).digest("hex");
}

// MARK: Worker

async function startWorker(opt) {
  const dir = mkdtempSync(join(tmpdir(), "contrail-loadtest-"));
  await build({
    entryPoints: [join(ROOT, "scripts/loadtest-worker.mjs")],
    bundle: true,
    format: "esm",
    platform: "neutral",
    target: "es2022",
    conditions: ["workerd", "worker", "browser"],
    mainFields: ["module", "main"],
    external: ["cloudflare:*", "node:*"],
    outfile: join(dir, "worker.mjs"),
    logLevel: "warning",
  });
  const toml = readFileSync(join(ROOT, "wrangler.toml"), "utf8");
  const compatibilityDate = /compatibility_date\s*=\s*"([^"]+)"/.exec(toml)?.[1] ?? "2026-12-01";
  const mf = new Miniflare(
    convertV4MiniflareOptions({
      modules: true,
      modulesRoot: dir,
      scriptPath: join(dir, "worker.mjs"),
      compatibilityDate,
      d1Databases: ["DB"],
      cacheAPI: opt.cache === "on",
      // The same namespaces and limits as the commented-out [[ratelimits]] blocks in wrangler.toml.
      ...(opt.limiters === "on"
        ? {
            ratelimits: {
              IP_LIMITER: { namespace_id: "1001", simple: { limit: 120, period: 60 } },
              KEY_LIMITER: { namespace_id: "1002", simple: { limit: 60, period: 60 } },
              PHOTO_LIMITER: { namespace_id: "1003", simple: { limit: 600, period: 60 } },
            },
          }
        : {}),
      bindings: {
        FEED_SECRET: "loadtest-feed-secret-not-real-0123456789",
        FEED_CACHE_SECONDS: opt.cache === "on" ? "30" : "0",
        REPORT_HIDE_THRESHOLD: "3",
      },
    }),
  );
  const db = await mf.getD1Database("DB");
  for (const f of readdirSync(join(ROOT, "migrations")).filter((f) => f.endsWith(".sql")).sort()) {
    for (const s of statements(readFileSync(join(ROOT, "migrations", f), "utf8"))) await db.prepare(s).run();
  }
  return { mf, db, dir };
}

/**
 * A migration file's statements, one per entry. A statement ends with ";" at the end of a line, except inside a
 * trigger's BEGIN ... END, whose body has statements of its own.
 */
export function statements(sql) {
  const out = [];
  let cur = [];
  let inBody = false;
  for (const raw of sql.replace(/--.*$/gm, "").split("\n")) {
    const line = raw.trimEnd();
    if (!line.trim()) continue;
    cur.push(line);
    if (/^\s*BEGIN\s*$/i.test(line)) inBody = true;
    if (inBody ? /^\s*END\s*;\s*$/i.test(line) : /;\s*$/.test(line)) {
      out.push(cur.join("\n").trim().replace(/;$/, ""));
      cur = [];
      inBody = false;
    }
  }
  if (cur.join("").trim()) out.push(cur.join("\n").trim());
  return out;
}

/** The workerd processes Miniflare started (Linux only; elsewhere CPU is reported as n/a). */
function workerdPids() {
  try {
    const pids = [];
    const parents = new Map();
    for (const p of readdirSync("/proc")) {
      if (!/^\d+$/.test(p)) continue;
      try {
        const stat = readFileSync(`/proc/${p}/stat`, "utf8");
        const close = stat.lastIndexOf(")");
        const comm = stat.slice(stat.indexOf("(") + 1, close);
        const ppid = Number(stat.slice(close + 2).split(" ")[1]);
        parents.set(Number(p), { comm, ppid });
      } catch {}
    }
    const mine = (pid) => {
      for (let p = pid, i = 0; p > 1 && i < 10; i++) {
        p = parents.get(p)?.ppid ?? 0;
        if (p === process.pid) return true;
      }
      return false;
    };
    for (const [pid, { comm }] of parents) if (comm.startsWith("workerd") && mine(pid)) pids.push(pid);
    return pids;
  } catch {
    return [];
  }
}

/** CPU seconds (user + system) used so far by the given processes, or null where /proc isn't there. */
function cpuSeconds(pids) {
  if (pids.length === 0) return null;
  let ticks = 0;
  for (const pid of pids) {
    try {
      const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
      const f = stat.slice(stat.lastIndexOf(")") + 2).split(" ");
      ticks += Number(f[11]) + Number(f[12]);
    } catch {}
  }
  return ticks / 100; // USER_HZ is 100 on Linux
}

// MARK: Seed

const AIRPORTS = ["LHR", "JFK", "DXB", "DEL", "BOM", "SIN", "HND", "LAX", "CDG", "FRA", "AMS", "SFO", "ORD", "ATL", "DFW", "HKG", "ICN", "SYD", "MAD", "BCN",
  "IST", "DOH", "BLR", "MUC", "ZRH", "YYZ", "SEA", "MIA", "BKK", "KUL", "NRT", "MEL", "GRU", "MEX", "CPT", "JNB", "DUB", "CPH", "OSL", "ARN"];
const AIRLINES = [["BA", "British Airways"], ["AI", "Air India"], ["EK", "Emirates"], ["UA", "United"], ["LH", "Lufthansa"], ["SQ", "Singapore Airlines"],
  ["QR", "Qatar Airways"], ["DL", "Delta"], ["AF", "Air France"], ["6E", "IndiGo"], ["NH", "ANA"], ["QF", "Qantas"]];
const AIRCRAFT = ["Boeing 787-9", "Airbus A350-900", "Airbus A320neo", "Boeing 777-300ER", "Airbus A380-800", "Boeing 737 MAX 8", "Airbus A321neo"];
const CAPTIONS = ["Golden hour over the wing", "Window seat, always", "Smooth landing tonight", "First time on the A350", "Clouds for days",
  "Early departure, worth it", "Spotted from the terminal", "Night flight, city lights", "Crew were lovely", "Long haul done", ""];
const COMMENTS = ["Great shot", "Love this view", "Which seat was this?", "Beautiful light", "Safe travels", "Nice registration spot", "Wow", "Same flight last week"];

function routes() {
  const out = [];
  for (let i = 0; i < AIRPORTS.length; i++) for (let j = 0; j < AIRPORTS.length; j++) if (i !== j) out.push([AIRPORTS[i], AIRPORTS[j]]);
  return out;
}

/** Inserts rows (arrays) through one json_each statement per chunk: a few D1 calls for tens of thousands of rows. */
async function bulk(db, table, columns, rows, chunk = 2000) {
  const cols = columns.map((_, i) => `json_extract(value, '$[${i}]')`).join(", ");
  const sql = `INSERT INTO ${table} (${columns.join(", ")}) SELECT ${cols} FROM json_each(?1)`;
  for (let i = 0; i < rows.length; i += chunk) await db.prepare(sql).bind(JSON.stringify(rows.slice(i, i + chunk))).run();
}

async function seed(db, opt) {
  const rand = rng(opt.seed);
  const now = Date.now();
  const n = opt.accounts;
  // Popularity rank → account index, so the most followed accounts are also the busiest posters.
  const accounts = Array.from({ length: n }, (_, i) => ({ i, id: idFrom(rand), token: tokenFor(i), ip: `10.${(i >> 16) & 255}.${(i >> 8) & 255}.${i & 255}` }));
  const byRank = accounts.slice().sort(() => rand() - 0.5);
  const popular = zipf(n, 1.0, rand);
  const posterPick = zipf(n, 0.8, rand);
  await bulk(db, "accounts", ["account_id", "display_name", "created_at", "status"],
    accounts.map((a) => [a.id, `Spotter ${a.i}`, now - 200 * DAY + a.i, a.i % 997 === 13 ? "banned" : "active"]));
  await bulk(db, "account_keys", ["key_id", "account_id", "kind", "created_at"], accounts.map((a) => [keyIdFor(a.token), a.id, "device", now - 200 * DAY]));

  // Follows: out-degree is heavy-tailed (median about 15, a few people follow hundreds), and who gets followed is
  // a power law too. The first five accounts follow the most anyone may (1,000) of the popular accounts; the next
  // five follow 1,000 accounts picked at random, mostly quiet ones: the worst case for "Following".
  const follows = [];
  const followCount = new Map();
  for (const a of accounts) {
    const k = a.i < 10 ? 1000 : Math.min(1000, Math.round(Math.exp(Math.log(15) + 1.1 * gauss(rand))));
    const pick = a.i >= 5 && a.i < 10 ? () => byRank[Math.floor(rand() * n)] : () => byRank[popular()];
    const seen = new Set();
    for (let tries = 0; seen.size < k && tries < k * 4; tries++) {
      const b = pick();
      if (b.i !== a.i) seen.add(b.id);
    }
    for (const b of seen) follows.push([a.id, b, now - Math.floor(rand() * 180 * DAY)]);
    followCount.set(a.id, seen.size);
  }
  await bulk(db, "follows", ["follower", "followee", "created_at"], follows, 4000);
  const blocks = [];
  for (const a of accounts) if (rand() < 0.02) for (let k = 1 + Math.floor(rand() * 3); k > 0; k--) blocks.push([a.id, byRank[Math.floor(rand() * n)].id, now - 10 * DAY]);
  await bulk(db, "blocks", ["blocker", "blocked", "created_at"], dedupe(blocks.filter((b) => b[0] !== b[1]), (b) => b[0] + b[1]));

  // Posts: a power law over authors, newer posts denser than old ones (a growing app), a power law over routes.
  const allRoutes = routes();
  const routePick = zipf(allRoutes.length, 1.1, rand);
  const posts = [];
  const photos = [];
  const blobs = [];
  for (let k = 0; k < opt.posts; k++) {
    const author = byRank[posterPick()];
    const t = now - Math.floor(90 * DAY * Math.pow(rand(), 1.6)) - 60_000;
    const [dep, arr] = allRoutes[routePick()];
    const [code, airline] = AIRLINES[Math.floor(rand() * AIRLINES.length)];
    const tagged = rand() < 0.85;
    const r = rand();
    const status = r < 0.01 ? "held" : r < 0.015 ? "removed" : "visible";
    let photoId = null;
    if (rand() < 0.35) {
      photoId = idFrom(rand);
      const thumb = rand() < 0.5 ? 1 : 0;
      photos.push([photoId, author.id, "attached", "image/jpeg", 1024, 1600, 1200, thumb, "d1", Math.floor(t / 1000)]);
      // Seeded photo bytes are tiny (the feed only needs the rows); photos made during the run are real-sized.
      blobs.push([photoId, "full"]);
      if (thumb) blobs.push([photoId, "thumb"]);
    }
    posts.push({
      row: [idFrom(rand), author.id, CAPTIONS[Math.floor(rand() * CAPTIONS.length)] || "Up in the air", photoId,
        tagged ? `${code} ${100 + Math.floor(rand() * 900)}` : null, tagged ? airline : null, tagged ? dep : null, tagged ? arr : null,
        tagged ? new Date(t).toISOString().slice(0, 10) : null, tagged ? AIRCRAFT[Math.floor(rand() * AIRCRAFT.length)] : null, null, status,
        status === "held" ? "reports" : null, 0, 0, t],
    });
  }
  // Likes and comments: most posts get a few, a few get thousands.
  const likes = [];
  const comments = [];
  for (const p of posts) {
    const [postId, , , , , , , , , , , status, , , , t] = p.row;
    if (status === "removed") continue;
    const L = pareto(rand, 0.6, 1.25, 2500);
    const likers = new Set();
    for (let tries = 0; likers.size < L && tries < L * 3; tries++) likers.add(accounts[Math.floor(rand() * n)].id);
    for (const who of likers) likes.push([postId, who, t + Math.floor(rand() * DAY)]);
    p.row[13] = likers.size;
    const C = pareto(rand, 0.35, 1.3, 400);
    let visible = 0;
    for (let c = 0; c < C; c++) {
      const cs = rand() < 0.01 ? "held" : "visible";
      if (cs === "visible") visible++;
      comments.push([idFrom(rand), postId, accounts[Math.floor(rand() * n)].id, COMMENTS[Math.floor(rand() * COMMENTS.length)], cs, t + Math.floor(rand() * DAY)]);
    }
    p.row[14] = visible;
  }
  await bulk(db, "posts", ["post_id", "author", "caption", "photo_id", "flight_number", "airline", "dep", "arr", "flight_date", "aircraft",
    "registration", "status", "held_reason", "like_count", "comment_count", "created_at"], posts.map((p) => p.row));
  await bulk(db, "photos", ["photo_id", "owner", "status", "content_type", "bytes", "width", "height", "has_thumb", "storage", "created_at"], photos);
  // Tiny JPEG-looking blobs, written by SQL so no bytes cross the loopback.
  for (let i = 0; i < blobs.length; i += 2000) {
    await db.prepare("INSERT INTO photo_blobs (photo_id, variant, data) SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]'), X'FFD8FFE0' || randomblob(1020) FROM json_each(?1)")
      .bind(JSON.stringify(blobs.slice(i, i + 2000))).run();
  }
  await bulk(db, "likes", ["post_id", "account_id", "created_at"], likes, 5000);
  await bulk(db, "comments", ["comment_id", "post_id", "author", "body", "status", "created_at"], comments, 3000);
  await db.prepare("ANALYZE").run();

  const visiblePosts = posts.filter((p) => p.row[11] === "visible").map((p) => ({ id: p.row[0], t: p.row[15], author: p.row[1] }));
  visiblePosts.sort((a, b) => b.t - a.t);
  const active = accounts.filter((a) => a.i % 997 !== 13);
  return {
    accounts: active,
    byRank: byRank.filter((a) => a.i % 997 !== 13),
    heavy: active.filter((a) => a.i < 5),
    quietHeavy: active.filter((a) => a.i >= 5 && a.i < 10),
    followCount,
    visiblePosts,
    allRoutes,
    routePick,
    counts: { accounts: n, posts: posts.length, photos: photos.length, follows: follows.length, blocks: blocks.length, likes: likes.length, comments: comments.length },
  };
}

function gauss(rand) {
  return Math.sqrt(-2 * Math.log(1 - rand())) * Math.cos(2 * Math.PI * rand());
}

function dedupe(rows, key) {
  const seen = new Set();
  return rows.filter((r) => (seen.has(key(r)) ? false : seen.add(key(r))));
}

// MARK: Requests

/** One request to the Worker, with what it cost. */
async function send(mf, kind, method, path, { token, ip, body, raw, type, key } = {}) {
  const headers = { "cf-connecting-ip": ip ?? "10.250.0.1" };
  if (token) headers.authorization = `Bearer ${token}`;
  // Like the app's outbox: new posts, comments and upload tickets carry an Idempotency-Key.
  if (key) headers["idempotency-key"] = key;
  let payload;
  if (raw) {
    payload = raw;
    headers["content-type"] = type ?? "image/jpeg";
  } else if (body !== undefined) {
    payload = JSON.stringify(body);
    headers["content-type"] = "application/json";
  }
  const t0 = performance.now();
  let res;
  let data = null;
  try {
    res = await mf.dispatchFetch(path.startsWith("http") ? path : ORIGIN + path, { method, headers, body: payload });
    const text = await res.text();
    if ((res.headers.get("content-type") ?? "").includes("json")) data = JSON.parse(text);
  } catch (e) {
    return { kind, who: token?.slice(0, 12) ?? null, status: 0, ms: performance.now() - t0, read: 0, written: 0, queries: 0, sqlMs: 0, data: null, error: String(e) };
  }
  const h = (name) => Number(res.headers.get(name) ?? 0);
  return {
    kind,
    who: token?.slice(0, 12) ?? null,
    status: res.status,
    ms: performance.now() - t0,
    read: h("x-lt-rows-read"),
    written: h("x-lt-rows-written"),
    queries: h("x-lt-queries"),
    sqlMs: h("x-lt-sql-ms"),
    data,
  };
}

/** A small JPEG-looking photo (the Worker checks the first bytes, not the pixels). */
function photoBytes(rand, size) {
  const b = new Uint8Array(size);
  for (let i = 0; i < size; i += 4096) b[i] = Math.floor(rand() * 256);
  b.set([0xff, 0xd8, 0xff, 0xe0]);
  return b;
}

function cursorAt(t, rand) {
  return `${Math.floor(t)}_${idFrom(rand)}`;
}

/**
 * The virtual users' world: who they are, what they read and what they act on. Each action is one or more requests;
 * every request is recorded by kind.
 */
function world(mf, seeded, rand) {
  const userPick = zipf(seeded.accounts.length, 0.5, rand);
  const hotPick = zipf(Math.min(5000, seeded.visiblePosts.length), 1.0, rand);
  const popular = zipf(seeded.byRank.length, 1.0, rand);
  const states = new Map();
  const user = () => seeded.accounts[userPick()];
  const hotPost = () => seeded.visiblePosts[hotPick()];
  const state = (u) => {
    let s = states.get(u.id);
    if (!s) {
      const k = 1 + Math.floor(rand() * 8);
      const r = new Set();
      while (r.size < k) r.add(seeded.allRoutes[seeded.routePick()].join("-"));
      s = { next: {}, routes: [...r].join(",") };
      states.set(u.id, s);
    }
    return s;
  };

  const actions = {
    /** One feed page: a scope, then either the next page of what this user was reading, a deep jump or page 1. */
    async feed(rec, forced) {
      const anon = rand() < 0.08;
      const u = user();
      const s = state(u);
      const token = anon ? tokenFor(1_000_000 + Math.floor(rand() * 1000)) : u.token;
      const r = rand();
      const scope = forced ?? (anon ? "all" : r < 0.45 ? "all" : r < 0.75 ? "following" : r < 0.95 ? "routes" : "mine");
      const base = scope === "routes" ? `/v1/social/posts?routes=${s.routes}` : `/v1/social/posts?scope=${scope}`;
      const key = anon ? "anon" : scope;
      let depth = "page 1";
      let path = base;
      const d = rand();
      if (s.next[key] && d < 0.55) {
        path = `${base}&before=${s.next[key].cursor}`;
        depth = s.next[key].page >= 5 ? "page 6+" : "page 2-5";
      } else if (d < 0.6) {
        path = `${base}&before=${cursorAt(Date.now() - (10 + rand() * 75) * DAY, rand)}`;
        depth = "deep jump";
      }
      const res = await send(mf, `feed ${scope}`, "GET", path, { token, ip: u.ip });
      res.depth = depth;
      rec(res);
      if (res.status === 200 && res.data?.next) s.next[key] = { cursor: res.data.next, page: (depth === "page 1" ? 1 : (s.next[key]?.page ?? 1)) + 1 };
      else delete s.next[key];
      return res;
    },
    async like(rec) {
      const u = user();
      const p = hotPost();
      return rec(await send(mf, rand() < 0.85 ? "like" : "unlike", "PUT", `/v1/social/posts/${p.id}/like`, { token: u.token, ip: u.ip }));
    },
    async comment(rec, kind = "comment", key = keyFrom(rand)) {
      const u = user();
      const p = hotPost();
      const r = rec(await send(mf, kind, "POST", `/v1/social/posts/${p.id}/comments`, { token: u.token, ip: u.ip, key, body: { text: COMMENTS[Math.floor(rand() * COMMENTS.length)] } }));
      r.repeat = () => send(mf, `${kind}, repeated with the same key`, "POST", `/v1/social/posts/${p.id}/comments`, { token: u.token, ip: u.ip, key, body: { text: "again" } });
      return r;
    },
    /** Upload ticket, the photo's bytes, then the post: three requests. */
    async post(rec, size) {
      const u = user();
      const bytes = size ?? 30_000 + Math.floor(rand() * 40_000);
      const key = keyFrom(rand);
      const t = await send(mf, "post: upload ticket", "POST", "/v1/social/uploads", { token: u.token, ip: u.ip, key: `${key}-photo`, body: { type: "image/jpeg", bytes, width: 1600, height: 1200 } });
      rec(t);
      if (t.status !== 200) return t;
      const up = await send(mf, "post: photo bytes", "PUT", t.data.uploadURL, { token: u.token, ip: u.ip, raw: photoBytes(rand, bytes) });
      rec(up);
      if (up.status !== 200) return up;
      const [dep, arr] = seeded.allRoutes[seeded.routePick()];
      const p = await send(mf, "post: create", "POST", "/v1/social/posts", {
        token: u.token,
        ip: u.ip,
        key,
        body: { caption: CAPTIONS[Math.floor(rand() * 10)], photoId: t.data.photoId, flight: { number: "BA 142", airline: "British Airways", from: dep, to: arr, date: "2026-12-20", aircraft: "Boeing 787-9" } },
      });
      rec(p);
      if (p.status === 200 && p.data?.post) seeded.visiblePosts.unshift({ id: p.data.post.id, t: p.data.post.createdAt, author: u.id, photo: p.data.post.photo });
      return p;
    },
    async profile(rec) {
      const u = user();
      const other = seeded.byRank[popular()];
      return rec(await send(mf, "profile", "GET", `/v1/social/posts?author=${other.id}`, { token: u.token, ip: u.ip }));
    },
    async comments(rec) {
      const u = user();
      return rec(await send(mf, "comments read", "GET", `/v1/social/posts/${hotPost().id}/comments`, { token: u.token, ip: u.ip }));
    },
    async follow(rec) {
      const u = user();
      const other = seeded.byRank[popular()];
      const off = rand() < 0.2;
      return rec(await send(mf, off ? "unfollow" : "follow", off ? "DELETE" : "PUT", `/v1/social/follows/${other.id}`, { token: u.token, ip: u.ip }));
    },
  };

  /** The mix from the brief: 70% feed, 15% likes, 5% comments, 3% posts with a photo, 5% profile or comments reads, 2% follows. */
  const mix = [
    [0.7, actions.feed],
    [0.15, actions.like],
    [0.05, actions.comment],
    [0.03, actions.post],
    [0.025, actions.profile],
    [0.025, actions.comments],
    [0.02, actions.follow],
  ];
  const pick = () => {
    let x = rand();
    for (const [w, f] of mix) if ((x -= w) < 0) return f;
    return mix[0][1];
  };
  return { actions, pick };
}

// MARK: Statistics

function pct(sorted, p) {
  if (sorted.length === 0) return 0;
  return sorted[Math.min(sorted.length - 1, Math.floor((p / 100) * sorted.length))];
}

function summarise(results) {
  const ms = results.map((r) => r.ms).sort((a, b) => a - b);
  const n = results.length || 1;
  const sum = (f) => results.reduce((s, r) => s + f(r), 0);
  return {
    n: results.length,
    p50: pct(ms, 50),
    p95: pct(ms, 95),
    p99: pct(ms, 99),
    max: ms[ms.length - 1] ?? 0,
    ok: results.filter((r) => r.status >= 200 && r.status < 300).length,
    r429: results.filter((r) => r.status === 429).length,
    r4xx: results.filter((r) => r.status >= 400 && r.status < 500 && r.status !== 429).length,
    r5xx: results.filter((r) => r.status >= 500 || r.status === 0).length,
    read: sum((r) => r.read) / n,
    written: sum((r) => r.written) / n,
    queries: sum((r) => r.queries) / n,
    sqlMs: sum((r) => r.sqlMs) / n,
    readMax: Math.max(0, ...results.map((r) => r.read)),
  };
}

function groupBy(results, key) {
  const m = new Map();
  for (const r of results) {
    const k = key(r);
    if (!m.has(k)) m.set(k, []);
    m.get(k).push(r);
  }
  return m;
}

const f0 = (x) => (x == null ? "n/a" : Math.round(x).toLocaleString("en-US"));
const f1 = (x) => (x == null ? "n/a" : x.toFixed(1));
const f2 = (x) => (x == null ? "n/a" : x.toFixed(2));

function table(head, rows) {
  return [`| ${head.join(" | ")} |`, `| ${head.map(() => "---").join(" | ")} |`, ...rows.map((r) => `| ${r.join(" | ")} |`)].join("\n");
}

// MARK: Phases

async function profilePhase(mf, w, seeded, count, pids) {
  const out = [];
  const run = async (label, fn, n = count) => {
    const results = [];
    const rec = (r) => (results.push(r), r);
    const c0 = cpuSeconds(pids);
    for (let i = 0; i < n; i++) await fn(rec);
    const c1 = cpuSeconds(pids);
    for (const [kind, rs] of groupBy(results, (r) => r.kind)) {
      const share = rs.length / results.length;
      out.push({ label, kind, ...summarise(rs), cpuMs: c0 == null ? null : ((c1 - c0) * 1000 * share) / rs.length });
    }
  };
  await run("feed", (rec) => w.actions.feed(rec, "all"));
  await run("feed", (rec) => w.actions.feed(rec, "following"));
  await run("feed", (rec) => w.actions.feed(rec, "routes"));
  await run("feed", (rec) => w.actions.feed(rec, "mine"));
  // The worst case for "Following": an account that follows the most anyone may (1,000).
  await run("feed", async (rec) => {
    const h = seeded.heavy[Math.floor(Math.random() * seeded.heavy.length)];
    rec(Object.assign(await send(mf, "feed following, 1,000 follows", "GET", "/v1/social/posts?scope=following", { token: h.token, ip: h.ip }), {}));
  }, Math.max(10, Math.floor(count / 3)));
  // ...and one that follows 1,000 accounts picked at random, most of them quiet: the walk rarely finds a page.
  await run("feed", async (rec) => {
    const h = seeded.quietHeavy[Math.floor(Math.random() * seeded.quietHeavy.length)];
    rec(await send(mf, "feed following, 1,000 quiet follows", "GET", "/v1/social/posts?scope=following", { token: h.token, ip: h.ip }));
  }, Math.max(10, Math.floor(count / 3)));
  await run("like", (rec) => w.actions.like(rec));
  await run("comment", (rec) => w.actions.comment(rec));
  // The app repeats a comment whose answer was lost; the server answers with the first one.
  await run("comment repeat", async (rec) => {
    const first = await w.actions.comment((r) => r, "comment");
    if (first.repeat) rec(await first.repeat());
  }, Math.max(10, Math.floor(count / 3)));
  await run("post", (rec) => w.actions.post(rec), Math.max(10, Math.floor(count / 3)));
  await run("profile", (rec) => w.actions.profile(rec));
  await run("comments", (rec) => w.actions.comments(rec));
  await run("follow", (rec) => w.actions.follow(rec));
  // Photos: real-sized ones (300 KB) made through the API, read once each (an edge-cache miss when the cache is off).
  const made = [];
  await run("photo setup", async () => {
    const r = await w.actions.post(() => {}, 300_000);
    if (r.status === 200 && r.data?.post?.photo) made.push(r.data.post.photo.url);
  }, 12);
  await run("photo", async (rec) => {
    const url = made[Math.floor(Math.random() * made.length)];
    if (url) rec(await send(mf, "photo read (300 KB, from D1)", "GET", url, { ip: "10.251.0.1" }));
  }, 40);
  return out;
}

async function rampPhase(mf, w, levels, seconds, pids) {
  const out = [];
  for (const vus of levels) {
    const results = [];
    const rec = (r) => (results.push(r), r);
    const end = performance.now() + seconds * 1000;
    const c0 = cpuSeconds(pids);
    const n0 = process.cpuUsage();
    const t0 = performance.now();
    await Promise.all(
      Array.from({ length: vus }, async () => {
        while (performance.now() < end) await w.pick()(rec);
      }),
    );
    const wall = (performance.now() - t0) / 1000;
    const c1 = cpuSeconds(pids);
    const n1 = process.cpuUsage(n0);
    const all = summarise(results);
    // The load generator is far faster than people: the busiest accounts go over the per-account minute limit.
    const perAccount = [...groupBy(results.filter((r) => r.who), (r) => r.who).values()].map((rs) => rs.length);
    out.push({
      busiestPerMinute: (Math.max(0, ...perAccount) * 60) / wall,
      vus,
      wall,
      rps: results.length / wall,
      ...all,
      cpuMs: c0 == null ? null : ((c1 - c0) * 1000) / results.length,
      cpuCores: c0 == null ? null : (c1 - c0) / wall,
      loadgenCores: (n1.user + n1.system) / 1e6 / wall,
      byKind: Object.fromEntries([...groupBy(results, (r) => r.kind)].map(([k, rs]) => [k, summarise(rs)])),
      byDepth: Object.fromEntries([...groupBy(results.filter((r) => r.depth), (r) => r.depth)].map(([k, rs]) => [k, summarise(rs)])),
    });
    process.stderr.write(`  ${vus} virtual users: ${results.length} requests, ${f1(results.length / wall)}/s, p95 ${f1(all.p95)} ms\n`);
  }
  return out;
}

/** One account on one IP liking as fast as it can: the limits must answer 429, and a 429 should cost little. */
async function abusePhase(mf, seeded) {
  const u = seeded.accounts[seeded.accounts.length - 1];
  const p = seeded.visiblePosts[0];
  const results = [];
  for (let i = 0; i < 200; i++) results.push(await send(mf, "like flood", "PUT", `/v1/social/posts/${p.id}/like`, { token: u.token, ip: "10.252.0.1" }));
  const refused = results.filter((r) => r.status === 429);
  const firstRefusal = results.findIndex((r) => r.status === 429);
  return {
    sent: results.length,
    ok: results.filter((r) => r.status === 200).length,
    refused: refused.length,
    firstRefusal: firstRefusal < 0 ? null : firstRefusal + 1,
    readPer429: refused.length ? refused.reduce((s, r) => s + r.read, 0) / refused.length : 0,
    writtenPer429: refused.length ? refused.reduce((s, r) => s + r.written, 0) / refused.length : 0,
    retryAfter: refused.length ? "yes" : "n/a",
  };
}

// MARK: What it means on Cloudflare

/** Free-plan limits (README.md, "Free plan limits that matter here"). */
const FREE = { requests: 100_000, rowsRead: 5_000_000, rowsWritten: 100_000, cpuMs: 10, dbBytes: 500 * 1024 * 1024, accountBytes: 5 * 1024 ** 3 };

/**
 * A typical person's day in the app, used to turn per-request costs into people. An assumption, not a measurement:
 * change it here and the capacity table follows.
 */
const DAY_OF_USE = {
  "feed pages": 15,
  likes: 4,
  comments: 0.5,
  "posts with a photo": 0.15,
  "profile or comments reads": 2,
  follows: 0.1,
  // Each feed page shows up to 20 posts, about a third with a photo; the app's image cache answers repeats.
  "photo loads (app cache misses)": 25,
};

function costs(profile) {
  const pick = (label) => {
    const rs = profile.filter((x) => x.label === label);
    const n = rs.reduce((s, r) => s + r.n, 0) || 1;
    const avg = (f) => rs.reduce((s, r) => s + f(r) * r.n, 0) / n;
    return { read: avg((r) => r.read), written: avg((r) => r.written), cpu: rs.every((r) => r.cpuMs != null) ? avg((r) => r.cpuMs) : null };
  };
  // Feed pages weighted as in the mix (actions.feed): 8% without an account (all), then 45/30/20/5.
  const share = { "feed all": 0.08 + 0.92 * 0.45, "feed following": 0.92 * 0.3, "feed routes": 0.92 * 0.2, "feed mine": 0.92 * 0.05 };
  const feedRows = profile.filter((x) => x.label === "feed" && share[x.kind] != null);
  const w = (r) => share[r.kind];
  const feed = {
    read: feedRows.reduce((s, r) => s + r.read * w(r), 0),
    written: feedRows.reduce((s, r) => s + r.written * w(r), 0),
    cpu: feedRows.every((r) => r.cpuMs != null) ? feedRows.reduce((s, r) => s + r.cpuMs * w(r), 0) : null,
  };
  const post = profile.filter((x) => x.label === "post");
  const postAction = { read: post.reduce((s, r) => s + r.read, 0), written: post.reduce((s, r) => s + r.written, 0), requests: post.length };
  const prof = pick("profile");
  const com = pick("comments");
  return {
    "feed pages": { requests: 1, ...feed },
    likes: { requests: 1, ...pick("like") },
    comments: { requests: 1, ...pick("comment") },
    "posts with a photo": { requests: postAction.requests, read: postAction.read, written: postAction.written },
    "profile or comments reads": { requests: 1, read: (prof.read + com.read) / 2, written: (prof.written + com.written) / 2 },
    follows: { requests: 1, ...pick("follow") },
    "photo loads (app cache misses)": { requests: 1, ...pick("photo") },
  };
}

function capacity(profile) {
  const c = costs(profile);
  let req = 0;
  let read = 0;
  let written = 0;
  for (const [k, perDay] of Object.entries(DAY_OF_USE)) {
    req += perDay * c[k].requests;
    read += perDay * c[k].read;
    written += perDay * c[k].written;
  }
  const people = { requests: FREE.requests / req, rowsRead: FREE.rowsRead / read, rowsWritten: FREE.rowsWritten / written };
  const first = Object.entries(people).sort((a, b) => a[1] - b[1])[0];
  return { perPerson: { requests: req, read, written }, people, first, perAction: c };
}

// MARK: Report

function report(opt, seeded, seedMs, profile, ramp, abuse, cap) {
  const lines = [];
  const say = (s = "") => lines.push(s);
  say(`## Run: ${new Date().toISOString().slice(0, 10)}, ${opt.accounts.toLocaleString("en-US")} accounts, ${opt.posts.toLocaleString("en-US")} posts, edge cache ${opt.cache}, rate limiting bindings ${opt.limiters}`);
  say();
  say(`Seeded in ${f1(seedMs / 1000)} s: ${Object.entries(seeded.counts).map(([k, v]) => `${v.toLocaleString("en-US")} ${k}`).join(", ")}.`);
  say();
  say("### 1. What one request costs (one at a time)");
  say();
  say(table(["Request", "n", "p50 ms", "p95 ms", "Rows read (avg)", "Rows read (max)", "Rows written (avg)", "D1 queries", "SQL ms", "workerd CPU ms"],
    profile.map((r) => [r.kind, r.n, f1(r.p50), f1(r.p95), f0(r.read), f0(r.readMax), f1(r.written), f1(r.queries), f2(r.sqlMs), f2(r.cpuMs)])));
  say();
  say("### 2. Mixed load at rising concurrency");
  say();
  say(table(["Virtual users", "Requests", "Req/s", "p50 ms", "p95 ms", "p99 ms", "Max ms", "429", "Other 4xx", "5xx", "workerd CPU ms/req", "workerd cores"],
    ramp.map((r) => [r.vus, r.n, f1(r.rps), f1(r.p50), f1(r.p95), f1(r.p99), f0(r.max), r.r429, r.r4xx, r.r5xx, f2(r.cpuMs), f2(r.cpuCores)])));
  say();
  say(`Busiest single account per level (requests a minute; the per-account limit is 60): ${ramp.map((r) => `${r.vus} users ${f0(r.busiestPerMinute)}`).join(", ")}.`);
  say();
  const top = ramp[ramp.length - 1];
  if (top) {
    say(`By request at ${top.vus} virtual users:`);
    say();
    say(table(["Request", "n", "p50 ms", "p95 ms", "p99 ms", "Rows read", "Rows written", "429", "Other 4xx", "5xx"],
      Object.entries(top.byKind).sort((a, b) => b[1].n - a[1].n).map(([k, r]) => [k, r.n, f1(r.p50), f1(r.p95), f1(r.p99), f0(r.read), f1(r.written), r.r429, r.r4xx, r.r5xx])));
    say();
    say(table(["Feed depth", "n", "p50 ms", "p95 ms", "Rows read"], Object.entries(top.byDepth).map(([k, r]) => [k, r.n, f1(r.p50), f1(r.p95), f0(r.read)])));
    say();
  }
  say("### 3. One client flooding likes");
  say();
  say(`${abuse.sent} likes from one account on one IP: ${abuse.ok} accepted, ${abuse.refused} refused with 429 (first at request ${abuse.firstRefusal ?? "none"}). ` +
    `A refused request still costs ${f1(abuse.readPer429)} rows read and ${f1(abuse.writtenPer429)} rows written (the counters themselves).`);
  say();
  say("### 4. Free plan, from these numbers (estimate)");
  say();
  say(table(["Per person per day (assumed)", "Count", "Requests", "Rows read", "Rows written"],
    Object.entries(DAY_OF_USE).map(([k, n]) => [k, n, f1(n * cap.perAction[k].requests), f0(n * cap.perAction[k].read), f1(n * cap.perAction[k].written)])));
  say();
  say(`One such person: ${f0(cap.perPerson.requests)} requests, ${f0(cap.perPerson.read)} rows read, ${f0(cap.perPerson.written)} rows written a day.`);
  say();
  say(table(["Free limit", "Per day", "People a day it allows"], [
    ["Workers requests", "100,000", f0(cap.people.requests)],
    ["D1 rows read", "5,000,000", f0(cap.people.rowsRead)],
    ["D1 rows written", "100,000", f0(cap.people.rowsWritten)],
  ]));
  say();
  say(`First to run out: ${cap.first[0]} (about ${f0(cap.first[1])} people a day).`);
  return lines.join("\n");
}

// MARK: Main

export { startWorker, seed, send, rng, tokenFor };

async function main() {
  const opt = options(process.argv.slice(2));
  process.stderr.write(`Bundling the Worker and starting Miniflare (local only)...\n`);
  const { mf, db, dir } = await startWorker(opt);
  try {
    process.stderr.write(`Seeding ${opt.accounts} accounts and ${opt.posts} posts...\n`);
    const s0 = performance.now();
    const seeded = await seed(db, opt);
    const seedMs = performance.now() - s0;
    const pids = workerdPids();
    if (pids.length === 0) process.stderr.write("  (no /proc here: CPU is reported as n/a)\n");
    const w = world(mf, seeded, rng(opt.seed + 1));
    process.stderr.write(`Phase 1: each request on its own (${opt.profile} of each)...\n`);
    const profile = await profilePhase(mf, w, seeded, opt.profile, pids);
    process.stderr.write(`Phase 2: mixed load, ${opt.seconds} s per level...\n`);
    const ramp = await rampPhase(mf, w, opt.levels, opt.seconds, pids);
    process.stderr.write(`Phase 3: one client flooding likes...\n`);
    const abuse = await abusePhase(mf, seeded);
    // D1 reports the database's size after every statement.
    const size = { bytes: (await db.prepare("SELECT 1").all()).meta.size_after ?? 0 };
    const cap = capacity(profile);
    const md = report(opt, seeded, seedMs, profile, ramp, abuse, cap);
    process.stdout.write(md + `\n\nLocal database after the run: ${f1((size?.bytes ?? 0) / 1048576)} MB.\n`);
    if (opt.json) writeFileSync(opt.json, JSON.stringify({ options: opt, counts: seeded.counts, seedMs, dbBytes: size?.bytes ?? null, profile, ramp, abuse, capacity: cap }, null, 2));
  } finally {
    await mf.dispose();
    rmSync(dir, { recursive: true, force: true });
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  main().catch((e) => {
    console.error(e);
    process.exit(1);
  });
}
