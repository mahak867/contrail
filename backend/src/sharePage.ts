// The live page served at /s/<id>. One static document for every share: it reads the key from the link's
// #fragment (never sent to the server), fetches the ciphertext from /s/<id>/data, decrypts it with WebCrypto
// and draws the flight. Inline CSS and JS only, allowed by hash in a strict Content-Security-Policy:
// no external scripts, styles, fonts or images, no cookies, no analytics, no third parties.
//
// Colours follow the app's Theme (FMS magenta route, cyan live data, amber and red cautions), light and dark.
// All text is set with textContent, never as HTML.

const CSS = String.raw`
:root{--route:#C2187A;--sky:#0B7DA3;--ok:#1A7F4B;--warn:#9A5B00;--bad:#C62F2F;--card:#FFFFFF;--ground:#EEF1F5;--line:#D5DBE3;--muted:#5A6678;--ink:#0B1220;--tile:#0B1220;--tileInk:#FFFFFF}
@media (prefers-color-scheme:dark){:root{--route:#FF4FB8;--sky:#4FD2FF;--ok:#3CCF8E;--warn:#FFB547;--bad:#FF6B6B;--card:#111A27;--ground:#070B12;--line:#223044;--muted:#8B98AB;--ink:#EEF2F7;--tile:#F2F5FA;--tileInk:#070B12}}
@media (prefers-contrast:more){:root{--muted:#38424F;--line:#9AA5B4}}
@media (prefers-contrast:more) and (prefers-color-scheme:dark){:root{--muted:#C3CCD8;--line:#4A5D78}}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%;text-size-adjust:100%}
body{margin:0;min-height:100vh;background:var(--ground);color:var(--ink);font:16px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif;padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)}
main{max-width:560px;margin:0 auto;padding:20px 16px 32px}
.rounded,h1,.iata,.big,dd,.badge,.mark{font-family:ui-rounded,"SF Pro Rounded",-apple-system,BlinkMacSystemFont,system-ui,sans-serif}
.top{display:flex;align-items:center;justify-content:space-between;margin-bottom:14px}
.mark{font-size:20px;font-weight:800;letter-spacing:-.02em}
.mark::after{content:"";display:inline-block;width:22px;height:2px;margin-left:6px;vertical-align:middle;border-radius:1px;background:linear-gradient(90deg,var(--route),transparent)}
.live{display:inline-flex;align-items:center;gap:6px;font-size:13px;font-weight:700;color:var(--sky)}
.live::before{content:"";width:8px;height:8px;border-radius:50%;background:var(--sky);animation:pulse 2s ease-in-out infinite}
@keyframes pulse{50%{opacity:.3}}
.card{background:var(--card);border:1px solid var(--line);border-radius:22px;padding:18px;margin-bottom:14px}
.head{display:flex;align-items:center;gap:12px}
.badge{flex:none;display:grid;place-items:center;width:46px;height:46px;border-radius:12px;background:var(--tile);color:var(--tileInk);font-size:16px;font-weight:800}
.title{flex:1;min-width:0}
h1{margin:0;font-size:26px;font-weight:800;line-height:1.1;letter-spacing:-.01em}
.title p{margin:2px 0 0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.muted{color:var(--muted);font-size:14px}
.pill{flex:none;padding:6px 11px;border-radius:999px;font-size:13px;font-weight:700;color:var(--muted);background:color-mix(in srgb,currentColor 14%,transparent)}
.pill.sky,.delay.sky{color:var(--sky)}.pill.ok,.delay.ok{color:var(--ok)}.pill.warn,.delay.warn{color:var(--warn)}.pill.bad,.delay.bad{color:var(--bad)}
.route{display:flex;align-items:center;gap:12px;margin:22px 0 6px}
.end{flex:none;min-width:64px;max-width:34%}.end.right{text-align:right}
.end .muted{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.iata{font-size:36px;font-weight:800;line-height:1;letter-spacing:-.02em}
.track{position:relative;flex:1;height:24px;--p:0}
.track::before{content:"";position:absolute;left:0;right:0;top:11px;border-top:2px dashed var(--line)}
.flown{position:absolute;left:0;top:11px;height:2px;width:calc(var(--p) * 100%);border-radius:1px;background:var(--route);transition:width .6s ease}
.plane{position:absolute;top:0;left:calc(var(--p) * 100% - 12px);width:24px;height:24px;fill:var(--route);transform:rotate(90deg);transition:left .6s ease}
.delay{margin:12px 0 0;font-weight:700}
.times{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin-top:16px}
.side{background:var(--ground);border-radius:16px;padding:14px;min-width:0}
h2{margin:0 0 6px;font-size:12px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:var(--muted)}
.kind{font-size:13px;color:var(--muted)}
.big{font-size:30px;font-weight:700;line-height:1.1;font-variant-numeric:tabular-nums}
.was{font-size:14px;color:var(--muted);text-decoration:line-through;font-variant-numeric:tabular-nums}
dl{display:flex;gap:18px;margin:12px 0 0}
dt{font-size:12px;color:var(--muted)}
dd{margin:0;font-size:20px;font-weight:700;line-height:1.2}
.pos p{margin:0}
.msg p{margin:0;text-align:center}
.err{color:var(--warn)}
footer{text-align:center;font-size:14px}
footer p{margin:4px 0}
[hidden]{display:none!important}
@media (max-width:360px){.times{grid-template-columns:1fr}.iata{font-size:30px}}
@media (prefers-reduced-motion:reduce){.live::before{animation:none}.flown,.plane{transition:none}}
`;

const JS = String.raw`
(function () {
  "use strict";
  var LABELS = { scheduled: "Scheduled", checkIn: "Check-in open", boarding: "Boarding", gateClosed: "Gate closed", taxiOut: "Taxiing", enRoute: "In the air", landed: "Landed", arrived: "Arrived", cancelled: "Cancelled", diverted: "Diverted", unknown: "Unknown" };
  var DEPARTED = ["taxiOut", "enRoute", "landed", "arrived", "diverted"];
  var REFRESH_MS = 60000;
  var path = location.pathname.replace(/\/+$/, "");
  var match = /\/s\/([A-Za-z0-9_-]{22})$/.exec(path);
  var id = match ? match[1] : null;
  var key = null, summary = null, meta = null, lastLoad = 0, failed = false, stopped = false, timers = [];

  function $(x) { return document.getElementById(x); }
  function text(el, s) { el.textContent = s == null ? "" : String(s); }
  function bytes(b64) {
    var s = atob(b64.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((b64.length + 3) % 4));
    var out = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  }
  function fmt(ms, tz, opts) {
    if (typeof ms !== "number") return "";
    try {
      if (tz) opts.timeZone = tz;
      return new Intl.DateTimeFormat(undefined, opts).format(new Date(ms));
    } catch (e) {
      delete opts.timeZone;
      return new Intl.DateTimeFormat(undefined, opts).format(new Date(ms));
    }
  }
  function duration(min) {
    min = Math.abs(Math.round(min));
    if (min < 60) return min + " min";
    var h = Math.floor(min / 60), m = min % 60;
    return m ? h + " h " + m + " min" : h + " h";
  }
  function ago(ms) {
    var min = Math.max(0, Math.floor((Date.now() - ms) / 60000));
    return min < 1 ? "just now" : duration(min) + " ago";
  }
  function best(e) { return e.act || e.est || e.sched; }
  function landed(s) { return s.status === "landed" || s.status === "arrived"; }

  function message(s, isError) {
    text($("msgText"), s);
    $("msgText").className = isError ? "err" : "";
    $("msg").hidden = false;
  }
  function finish(s, isError) {
    stopped = true;
    summary = null;
    timers.forEach(clearInterval);
    $("flight").hidden = true;
    $("updated").hidden = true;
    $("ends").hidden = true;
    message(s, isError);
  }

  function side(el, e, isDep) {
    var q = function (f) { return el.querySelector('[data-f="' + f + '"]'); };
    var b = best(e);
    text(q("kind"), e.act ? (isDep ? "Departed" : "Landed") : e.est ? "Expected" : "Scheduled");
    text(q("time"), fmt(b, e.tz, { hour: "numeric", minute: "2-digit" }));
    var moved = typeof e.sched === "number" && typeof b === "number" && Math.abs(b - e.sched) >= 60000;
    text(q("was"), moved ? fmt(e.sched, e.tz, { hour: "numeric", minute: "2-digit" }) : "");
    q("was").hidden = !moved;
    text(q("date"), fmt(b, e.tz, { weekday: "short", day: "numeric", month: "short" }));
    text(q("terminal"), e.terminal || "-");
    text(q("gate"), e.gate || "-");
  }

  function render() {
    var s = summary, now = Date.now();
    var departed = DEPARTED.indexOf(s.status) >= 0;
    var delay = Math.round((departed ? s.arr.delay : s.dep.delay) || 0);
    var tone = s.status === "cancelled" || s.status === "diverted" ? "bad" : delay >= 15 ? "warn" : s.status === "enRoute" || s.status === "taxiOut" ? "sky" : "ok";

    text($("code"), String(s.airlineCode || s.number || "").replace(/\s.*$/, "").slice(0, 3));
    text($("number"), s.number);
    text($("airline"), s.airline);
    text($("status"), LABELS[s.status] || LABELS.unknown);
    $("status").className = "pill " + tone;
    text($("fromCode"), s.dep.code);
    text($("fromCity"), s.dep.city);
    text($("toCode"), s.arr.code);
    text($("toCity"), s.arr.city);

    var p = 0;
    if (landed(s)) p = 1;
    else if (departed && s.status !== "diverted") {
      var a = best(s.dep), z = best(s.arr);
      p = z > a ? (now - a) / (z - a) : 0;
    }
    $("track").style.setProperty("--p", String(Math.min(1, Math.max(0, p))));

    var d = $("delay");
    if (s.status === "cancelled") { text(d, "This flight is cancelled."); d.className = "delay bad"; }
    else if (s.status === "diverted") { text(d, "This flight was diverted."); d.className = "delay bad"; }
    else {
      var lead = landed(s) ? "Landed" : departed ? "Arriving" : "Departing";
      if (Math.abs(delay) < 5) { text(d, lead + " on time"); d.className = "delay ok"; }
      else if (delay > 0) { text(d, lead + " " + duration(delay) + " late"); d.className = "delay " + (delay >= 15 ? "warn" : ""); }
      else { text(d, lead + " " + duration(delay) + " early"); d.className = "delay ok"; }
    }

    side($("dep"), s.dep, true);
    side($("arr"), s.arr, false);

    var pos = s.pos;
    if (pos && typeof pos.lat === "number" && typeof pos.lon === "number" && !landed(s)) {
      var parts = [];
      if (typeof pos.alt === "number") parts.push(Math.round(pos.alt).toLocaleString() + " ft");
      if (typeof pos.kt === "number") parts.push(Math.round(pos.kt) + " kt");
      parts.push(Math.abs(pos.lat).toFixed(2) + "°" + (pos.lat >= 0 ? "N" : "S") + ", " + Math.abs(pos.lon).toFixed(2) + "°" + (pos.lon >= 0 ? "E" : "W"));
      if (typeof pos.at === "number") parts.push("seen " + ago(pos.at));
      text($("posText"), parts.join(" · "));
      $("pos").hidden = false;
    } else {
      $("pos").hidden = true;
    }

    document.title = s.number + " " + s.dep.code + " to " + s.arr.code + " · Contrail";
    $("flight").hidden = false;

    var updated = typeof s.updated === "number" ? s.updated : meta.updatedAt;
    text($("updated"), (failed ? "Couldn't refresh just now. " : "") + "Updated " + ago(updated));
    $("updated").className = failed ? "err" : "";
    $("updated").hidden = false;
    if (meta && typeof meta.expiresAt === "number") {
      text($("ends"), "This page ends " + fmt(meta.expiresAt, null, { weekday: "short", hour: "numeric", minute: "2-digit" }) + ".");
      $("ends").hidden = false;
    }
  }

  function failedLoad() {
    failed = true;
    if (summary) render();
    else message("Couldn't load the flight. Trying again every minute.", true);
  }

  async function load() {
    if (stopped) return;
    lastLoad = Date.now();
    var r, j, s;
    try {
      r = await fetch(path + "/data", { cache: "no-store", credentials: "omit", headers: { accept: "application/json" } });
    } catch (e) { return failedLoad(); }
    if (r.status === 404) return finish("This live page has ended: the flight has landed, or sharing was stopped.", false);
    if (!r.ok) return failedLoad();
    try { j = await r.json(); } catch (e) { return failedLoad(); }
    try {
      var box = bytes(j.blob);
      var aad = new TextEncoder().encode("contrail-share-v1:" + id);
      var plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: box.slice(0, 12), additionalData: aad }, key, box.slice(12));
      s = JSON.parse(new TextDecoder().decode(plain));
      if (!s || s.v !== 1 || !s.dep || !s.arr) throw new Error("format");
    } catch (e) {
      return finish("This link doesn't open the page. Ask for the full link again.", true);
    }
    summary = s;
    meta = j;
    failed = false;
    $("msg").hidden = true;
    render();
  }

  async function start() {
    if (!id) return finish("This isn't a Contrail live page link.", true);
    var raw = location.hash.slice(1), kb = null;
    try { kb = raw ? bytes(raw) : null; } catch (e) { kb = null; }
    if (!kb || kb.length !== 32) return finish("This link is missing its key. Ask for the full link: it ends with # and a long code.", true);
    if (!window.crypto || !crypto.subtle) return finish("This browser can't open encrypted pages. Try a current Safari, Chrome, Firefox or Edge.", true);
    try { key = await crypto.subtle.importKey("raw", kb, "AES-GCM", false, ["decrypt"]); }
    catch (e) { return finish("This browser can't open encrypted pages. Try a current Safari, Chrome, Firefox or Edge.", true); }
    await load();
    if (stopped) return;
    timers.push(setInterval(function () { if (!document.hidden) load(); }, REFRESH_MS));
    timers.push(setInterval(function () { if (summary && !stopped) render(); }, 15000));
    document.addEventListener("visibilitychange", function () {
      if (!document.hidden && !stopped && Date.now() - lastLoad >= REFRESH_MS) load();
    });
    window.addEventListener("hashchange", function () { location.reload(); });
  }

  start();
})();
`;

function sideHTML(id: string, title: string): string {
  return `<div class="side" id="${id}"><h2>${title}</h2><div class="kind" data-f="kind"></div><div class="big" data-f="time"></div><div class="was" data-f="was" hidden></div><div class="muted" data-f="date"></div><dl><div><dt>Terminal</dt><dd data-f="terminal"></dd></div><div><dt>Gate</dt><dd data-f="gate"></dd></div></dl></div>`;
}

export const pageHTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="robots" content="noindex, nofollow">
<meta name="referrer" content="no-referrer">
<meta name="color-scheme" content="light dark">
<meta name="theme-color" content="#EEF1F5" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#070B12" media="(prefers-color-scheme: dark)">
<title>Live flight · Contrail</title>
<link rel="icon" href="data:,">
<style>${CSS}</style>
</head>
<body>
<main>
<header class="top"><span class="mark">contrail</span><span class="live">Live flight</span></header>
<section class="card msg" id="msg"><p id="msgText">Loading the flight…</p></section>
<section class="card" id="flight" hidden>
<div class="head"><span class="badge" id="code" aria-hidden="true"></span><div class="title"><h1 id="number"></h1><p class="muted" id="airline"></p></div><span class="pill" id="status"></span></div>
<div class="route"><div class="end"><div class="iata" id="fromCode"></div><div class="muted" id="fromCity"></div></div><div class="track" id="track" aria-hidden="true"><div class="flown"></div><svg class="plane" viewBox="0 0 24 24"><path d="M12 1.5c.8 0 1.3.9 1.3 2.2v5.2l8.2 4.6v2.1l-8.2-2.4v5l2.4 1.8v1.6L12 20.7l-3.7.9V20l2.4-1.8v-5l-8.2 2.4v-2.1l8.2-4.6V3.7c0-1.3.5-2.2 1.3-2.2z"/></svg></div><div class="end right"><div class="iata" id="toCode"></div><div class="muted" id="toCity"></div></div></div>
<p class="delay" id="delay"></p>
<div class="times">${sideHTML("dep", "Departure")}${sideHTML("arr", "Arrival")}</div>
<div class="pos" id="pos" hidden><h2>Position</h2><p id="posText"></p></div>
</section>
<footer>
<p id="updated" hidden></p>
<p class="muted">This page checks for news every minute.</p>
<p class="muted" id="ends" hidden></p>
<p class="muted">Encrypted on the sharer's device. The server that hosts this page can't read it.</p>
</footer>
</main>
<script>${JS}</script>
</body>
</html>
`;

async function sha256Base64(text: string): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  let s = "";
  for (const x of d) s += String.fromCharCode(x);
  return btoa(s);
}

let csp: Promise<string> | null = null;

/** Only this page's own inline style and script may run; it may talk only to its own origin. */
export function contentSecurityPolicy(): Promise<string> {
  csp ??= (async () =>
    [
      "default-src 'none'",
      `script-src 'sha256-${await sha256Base64(JS)}'`,
      `style-src 'sha256-${await sha256Base64(CSS)}'`,
      "connect-src 'self'",
      "img-src data:",
      "base-uri 'none'",
      "form-action 'none'",
      "frame-ancestors 'none'",
    ].join("; "))();
  return csp;
}

export async function pageHeaders(): Promise<Record<string, string>> {
  return {
    "content-type": "text/html; charset=utf-8",
    "content-security-policy": await contentSecurityPolicy(),
    "cache-control": "no-store",
    "referrer-policy": "no-referrer",
    "x-content-type-options": "nosniff",
    "x-frame-options": "DENY",
    "cross-origin-opener-policy": "same-origin",
    "cross-origin-resource-policy": "same-origin",
    "permissions-policy": "camera=(), microphone=(), geolocation=()",
    "x-robots-tag": "noindex, nofollow",
  };
}
