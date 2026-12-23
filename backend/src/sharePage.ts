// The live page served at /s/<id>. One static document for every share: it reads the key from the link's
// #fragment (never sent to the server), fetches the ciphertext from /s/<id>/data, decrypts it with WebCrypto
// and draws the flight. Inline CSS and JS only, allowed by hash in a strict Content-Security-Policy:
// no external scripts, styles, fonts or images, no cookies, no analytics, no third parties.
//
// The map is drawn on a canvas from the coastline this same Worker serves (shareMap.ts), never from map tiles, so no
// other site learns who is following which flight. It shows the planned great circle, the path the plane actually
// flew (when the app sent its recorded track), the airports and the plane. Between the app's uploads the plane is
// moved on along the route at its last ground speed and marked "Estimated".
//
// Colours follow the app's Theme (FMS magenta route, cyan live data, amber and red cautions), light and dark.
// All text is set with textContent, never as HTML.
//
// The summary's fields (all optional except v, number, dep and arr, so pages made by older apps still open):
//   number, airline, airlineCode, status (a FlightPhase), updated (ms)
//   dep / arr: code, city, tz, sched, est, act (ms), terminal, gate, delay (min), lat, lon; arr.belt
//   pos: lat, lon, alt (ft), kt, hdg, at (ms)      ldg: best-known landing time (ms)
//   trk: [[lat, lon], ...] the recorded track, thinned   eta: { at (ms), km } landing worked out from speed and distance
//   div: the code of the airport it diverted to

const CSS = String.raw`
:root{--route:#C2187A;--sky:#0B7DA3;--ok:#1A7F4B;--warn:#9A5B00;--bad:#C62F2F;--card:#FFFFFF;--ground:#EEF1F5;--line:#D5DBE3;--muted:#5A6678;--ink:#0B1220;--tile:#0B1220;--tileInk:#FFFFFF;--sea:#DCE6F1;--land:#F8FAFC;--coast:#B4C1D1}
@media (prefers-color-scheme:dark){:root{--route:#FF4FB8;--sky:#4FD2FF;--ok:#3CCF8E;--warn:#FFB547;--bad:#FF6B6B;--card:#111A27;--ground:#070B12;--line:#223044;--muted:#8B98AB;--ink:#EEF2F7;--tile:#F2F5FA;--tileInk:#070B12;--sea:#08111D;--land:#18253A;--coast:#2C3F5C}}
@media (prefers-contrast:more){:root{--muted:#38424F;--line:#9AA5B4;--coast:#6E7C8E}}
@media (prefers-contrast:more) and (prefers-color-scheme:dark){:root{--muted:#C3CCD8;--line:#4A5D78;--coast:#7D8FA8}}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%;text-size-adjust:100%}
body{margin:0;min-height:100vh;background:var(--ground);color:var(--ink);font:16px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif;padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)}
main{max-width:560px;margin:0 auto;padding:20px 16px 32px}
.rounded,h1,.iata,.big,dd,.badge,.mark,.count{font-family:ui-rounded,"SF Pro Rounded",-apple-system,BlinkMacSystemFont,system-ui,sans-serif}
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
.track-flown{position:absolute;left:0;top:11px;height:2px;width:calc(var(--p) * 100%);border-radius:1px;background:var(--route);transition:width .6s ease}
.plane{position:absolute;top:0;left:calc(var(--p) * 100% - 12px);width:24px;height:24px;fill:var(--route);transform:rotate(90deg);transition:left .6s ease}
.delay{margin:12px 0 0;font-weight:700}
.count{margin:4px 0 0;font-size:22px;font-weight:800;font-variant-numeric:tabular-nums}
.times{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin-top:16px}
.side{background:var(--ground);border-radius:16px;padding:14px;min-width:0}
h2{margin:0 0 6px;font-size:12px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:var(--muted)}
.kind{font-size:13px;color:var(--muted)}
.big{font-size:30px;font-weight:700;line-height:1.1;font-variant-numeric:tabular-nums}
.was{font-size:14px;color:var(--muted);text-decoration:line-through;font-variant-numeric:tabular-nums}
dl{display:flex;flex-wrap:wrap;gap:6px 18px;margin:12px 0 0}
dt{font-size:12px;color:var(--muted)}
dd{margin:0;font-size:20px;font-weight:700;line-height:1.2}
.eta{margin:14px 0 0;padding:12px 14px;border-radius:14px;background:color-mix(in srgb,var(--sky) 12%,transparent)}
.eta p{margin:0}
.eta strong{font-variant-numeric:tabular-nums}
.pos{margin-top:14px}
.pos p{margin:0}
.mapwrap{position:relative;border-radius:16px;overflow:hidden;background:var(--sea)}
canvas{display:block;width:100%;height:240px}
.legend{display:flex;flex-wrap:wrap;gap:6px 16px;margin:10px 0 0;padding:0;list-style:none;font-size:13px;color:var(--muted)}
.legend li{display:flex;align-items:center;gap:6px}
.sw{display:inline-block;width:20px;height:0}
.sw.flown{border-top:3px solid var(--route)}
.sw.plan{border-top:2px dashed var(--route)}
.sw.dot{width:10px;height:10px;border-radius:50%;background:var(--sky)}
.sw.dot.est{background:transparent;border:2px dashed var(--sky)}
.note{margin:8px 0 0}
.msg p{margin:0;text-align:center}
.err{color:var(--warn)}
.stale{text-align:center;font-weight:600;margin:0 0 14px}
footer{text-align:center;font-size:14px}
footer p{margin:4px 0}
[hidden]{display:none!important}
@media (max-width:360px){.times{grid-template-columns:1fr}.iata{font-size:30px}}
@media (prefers-reduced-motion:reduce){.live::before{animation:none}.track-flown,.plane{transition:none}}
`;

const JS = String.raw`
(function () {
  "use strict";
  var LABELS = { scheduled: "Scheduled", checkIn: "Check-in open", boarding: "Boarding", gateClosed: "Gate closed", taxiOut: "Taxiing", enRoute: "In the air", landed: "Landed", arrived: "Arrived", cancelled: "Cancelled", diverted: "Diverted", unknown: "Unknown" };
  var DEPARTED = ["taxiOut", "enRoute", "landed", "arrived", "diverted"];
  var REFRESH_MS = 60000;
  var LAND_PATH = "/s/map/land-v1.json";
  var PLANE = "M12 1.5c.8 0 1.3.9 1.3 2.2v5.2l8.2 4.6v2.1l-8.2-2.4v5l2.4 1.8v1.6L12 20.7l-3.7.9V20l2.4-1.8v-5l-8.2 2.4v-2.1l8.2-4.6V3.7c0-1.3.5-2.2 1.3-2.2z";
  var RAD = Math.PI / 180, EARTH_KM = 6371;
  // The sharer's unit when the app sends one (summary.units), else the viewer's language.
  var LOCALE_MILES = /^en-(US|LR)|^my\b/i.test(navigator.language || "");
  var MILES = LOCALE_MILES;
  var path = location.pathname.replace(/\/+$/, "");
  var match = /\/s\/([A-Za-z0-9_-]{22})$/.exec(path);
  var id = match ? match[1] : null;
  var key = null, summary = null, meta = null, lastLoad = 0, failed = false, stopped = false, timers = [];
  var land = null, landAsked = false;

  function $(x) { return document.getElementById(x); }
  function text(el, s) { el.textContent = s == null ? "" : String(s); }
  function num(x) { return typeof x === "number" && isFinite(x); }
  function bytes(b64) {
    var s = atob(b64.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((b64.length + 3) % 4));
    var out = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  }
  function fmt(ms, tz, opts) {
    if (!num(ms)) return "";
    try {
      if (tz) opts.timeZone = tz;
      return new Intl.DateTimeFormat(undefined, opts).format(new Date(ms));
    } catch (e) {
      delete opts.timeZone;
      return new Intl.DateTimeFormat(undefined, opts).format(new Date(ms));
    }
  }
  function clock(ms, tz) { return fmt(ms, tz, { hour: "numeric", minute: "2-digit" }); }
  // "EST", "BST", "GMT", or the place ("Delhi time") where the browser only has an offset like "GMT+5:30".
  function zoneName(ms, tz, city) {
    if (!num(ms) || !tz) return "";
    var name = "";
    try {
      var parts = new Intl.DateTimeFormat(undefined, { timeZone: tz, timeZoneName: "short" }).formatToParts(new Date(ms));
      for (var i = 0; i < parts.length; i++) if (parts[i].type === "timeZoneName") name = parts[i].value;
    } catch (e) {}
    if (!name || !/^(GMT|UTC)?[+\-\u2212]/.test(name)) return name;
    if (/^(GMT|UTC)[+\-\u2212]0?0?(:?00)?$/.test(name)) return "GMT";
    var place = city || (tz.indexOf("/") > 0 && tz.indexOf("Etc/") !== 0 ? tz.slice(tz.lastIndexOf("/") + 1).replace(/_/g, " ") : "");
    return place ? place + " time" : name;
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
  function distance(km) {
    var v = MILES ? km / 1.609344 : km;
    return Math.round(v).toLocaleString() + (MILES ? " mi" : " km");
  }
  // Ground speed in the same system as the distances: mph with miles, km/h otherwise.
  function speed(kt) {
    return Math.round(MILES ? kt * 1.150779 : kt * 1.852).toLocaleString() + (MILES ? " mph" : " km/h");
  }
  function best(e) { return e.act || e.est || e.sched; }
  function landed(s) { return s.status === "landed" || s.status === "arrived"; }
  function departed(s) { return DEPARTED.indexOf(s.status) >= 0; }
  function inAir(s) { return s.status === "enRoute" || s.status === "taxiOut"; }
  function hasPlace(e) { return !!e && num(e.lat) && num(e.lon) && !(e.lat === 0 && e.lon === 0); }
  // When it lands: the estimate from its speed and distance, else the landing time the app sent, else the gate time.
  function landingTime(s) {
    if (s.eta && num(s.eta.at)) return s.eta.at;
    if (num(s.ldg)) return s.ldg;
    return best(s.arr);
  }

  // Geometry: points are [lat, lon] in degrees.

  function distKm(a, b) {
    var p1 = a[0] * RAD, p2 = b[0] * RAD, dp = p2 - p1, dl = (b[1] - a[1]) * RAD;
    var h = Math.sin(dp / 2) * Math.sin(dp / 2) + Math.cos(p1) * Math.cos(p2) * Math.sin(dl / 2) * Math.sin(dl / 2);
    return 2 * EARTH_KM * Math.asin(Math.min(1, Math.sqrt(h)));
  }
  function toXYZ(p) { var la = p[0] * RAD, lo = p[1] * RAD; return [Math.cos(la) * Math.cos(lo), Math.cos(la) * Math.sin(lo), Math.sin(la)]; }
  // The point a fraction f of the way along the great circle from a to b.
  function along(a, b, f) {
    var A = toXYZ(a), B = toXYZ(b);
    var d = Math.acos(Math.max(-1, Math.min(1, A[0] * B[0] + A[1] * B[1] + A[2] * B[2])));
    if (d < 1e-9) return [a[0], a[1]];
    var s = Math.sin(d), u = Math.sin((1 - f) * d) / s, v = Math.sin(f * d) / s;
    var x = u * A[0] + v * B[0], y = u * A[1] + v * B[1], z = u * A[2] + v * B[2];
    return [Math.atan2(z, Math.sqrt(x * x + y * y)) / RAD, Math.atan2(y, x) / RAD];
  }
  function greatCircle(a, b) {
    var n = Math.max(8, Math.min(128, Math.ceil(distKm(a, b) / 80))), out = [];
    for (var i = 0; i <= n; i++) out.push(along(a, b, i / n));
    return out;
  }
  function bearing(a, b) {
    var p1 = a[0] * RAD, p2 = b[0] * RAD, dl = (b[1] - a[1]) * RAD;
    var y = Math.sin(dl) * Math.cos(p2), x = Math.cos(p1) * Math.sin(p2) - Math.sin(p1) * Math.cos(p2) * Math.cos(dl);
    return (Math.atan2(y, x) / RAD + 360) % 360;
  }
  function wrapNear(lon, ref) {
    while (lon - ref > 180) lon -= 360;
    while (lon - ref < -180) lon += 360;
    return lon;
  }
  function mercY(lat) {
    lat = Math.max(-82, Math.min(82, lat));
    return Math.log(Math.tan(Math.PI / 4 + lat * RAD / 2));
  }

  // Where to draw the plane, and whether that is a live fix or an estimate. Between uploads it moves on from the last
  // fix along the great circle to the destination at its last ground speed (at most 45 minutes on); with no fix at
  // all, it sits where the timetable puts it.
  function planeAt(s, now) {
    if (!departed(s) || landed(s) || s.status === "diverted" || !hasPlace(s.dep) || !hasPlace(s.arr)) return null;
    var dep = [s.dep.lat, s.dep.lon], arr = [s.arr.lat, s.arr.lon];
    var p = s.pos;
    if (p && num(p.lat) && num(p.lon) && num(p.at)) {
      var here = [p.lat, p.lon], age = Math.max(0, now - p.at);
      var hdg = num(p.hdg) ? p.hdg : bearing(here, arr);
      if (age <= 180000 || !num(p.kt) || p.kt < 100 || age > 45 * 60000) {
        return { at: here, hdg: hdg, live: age <= 180000, fix: p.at };
      }
      var left = distKm(here, arr), moved = Math.min(left - 5, p.kt * 1.852 * age / 3600000);
      if (moved <= 0 || left <= 5) return { at: here, hdg: hdg, live: false, fix: p.at };
      var to = along(here, arr, moved / left);
      return { at: to, hdg: bearing(to, arr), live: false, fix: p.at, from: here };
    }
    if (s.status !== "enRoute") return null;
    var start = best(s.dep), end = landingTime(s);
    if (!num(start) || !num(end) || end <= start) return null;
    var f = Math.max(0.02, Math.min(0.98, (now - start) / (end - start)));
    var q = along(dep, arr, f);
    return { at: q, hdg: bearing(q, arr), live: false, fix: null };
  }

  // Map

  function loadLand() {
    if (landAsked) return;
    landAsked = true;
    fetch(LAND_PATH, { credentials: "omit", headers: { accept: "application/json" } })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) {
        if (!j || !Array.isArray(j.rings) || !num(j.unit)) return;
        var rings = [];
        for (var i = 0; i < j.rings.length; i++) {
          var flat = j.rings[i], x = 0, y = 0, ring = [];
          for (var k = 0; k + 1 < flat.length; k += 2) {
            x += flat[k]; y += flat[k + 1];
            ring.push([y * j.unit, x * j.unit]);
          }
          if (ring.length > 2) rings.push(ring);
        }
        land = rings;
        if (summary && !stopped) drawMap();
      })
      .catch(function () {});
  }

  function css(name) { return getComputedStyle(document.documentElement).getPropertyValue(name).trim() || "#888888"; }

  function drawMap() {
    var s = summary;
    var card = $("mapCard");
    if (!s || !hasPlace(s.dep) || !hasPlace(s.arr)) { card.hidden = true; return; }
    card.hidden = false;
    loadLand();
    var canvas = $("map");
    var ctx = canvas.getContext ? canvas.getContext("2d") : null;
    var now = Date.now();
    var dep = [s.dep.lat, s.dep.lon], arr = [s.arr.lat, s.arr.lon];
    var plane = planeAt(s, now);
    var trk = [];
    if (Array.isArray(s.trk) && departed(s)) {
      for (var i = 0; i < s.trk.length; i++) {
        var t = s.trk[i];
        if (t && num(t[0]) && num(t[1])) trk.push([t[0], t[1]]);
      }
    }
    var done = landed(s);
    var flown = [], ahead = [];
    if (s.status === "cancelled" || !departed(s)) {
      ahead = greatCircle(dep, arr);
    } else if (done || s.status === "diverted") {
      flown = trk.length > 1 ? trk : (done ? greatCircle(dep, arr) : []);
      if (!flown.length) ahead = greatCircle(dep, arr);
    } else {
      var tip = plane ? (plane.from || plane.at) : null;
      flown = trk.length > 1 ? trk.slice() : (tip ? greatCircle(dep, tip) : []);
      if (tip && trk.length > 1) flown.push(tip);
      ahead = greatCircle(plane ? plane.at : dep, arr);
    }
    var guess = plane && plane.from ? [plane.from, plane.at] : [];

    // Legend and words first: they matter more than the picture, and need no canvas.
    $("lgFlown").hidden = flown.length < 2;
    $("lgPlan").hidden = ahead.length < 2;
    $("lgLive").hidden = !(plane && plane.live);
    $("lgEst").hidden = !(plane && !plane.live);
    var note;
    if (s.status === "cancelled") note = "The planned route. This flight is cancelled.";
    else if (!departed(s)) note = "The planned route. The plane shows here once it takes off.";
    else if (s.status === "diverted") note = s.div ? "The flight was diverted to " + s.div + "." : "The flight was diverted to another airport.";
    else if (done) note = trk.length > 1 ? "The path the plane flew." : "The route it flew.";
    else if (!plane) note = "The planned route. No position yet.";
    else if (plane.live) note = "Live position as of " + clock(plane.fix) + " (" + ago(plane.fix) + ").";
    else if (plane.fix) note = "Estimated: moved on from its last position at " + clock(plane.fix) + " (" + ago(plane.fix) + ") at its last speed.";
    else note = "Estimated from the timetable. No live position yet.";
    if (plane && !done) note += " " + distance(distKm(plane.at, arr)) + " to " + s.arr.code + ".";
    text($("mapNote"), note);
    canvas.setAttribute("aria-label", "Map of the route from " + s.dep.code + " to " + s.arr.code + ". " + note);
    if (!ctx) return;

    // Size: the card's width, a bit wider than tall, sharp on high-density screens.
    var w = Math.max(200, Math.round($("mapWrap").clientWidth || 320));
    var h = Math.round(Math.max(200, Math.min(360, w * 0.62)));
    var dpr = Math.min(3, window.devicePixelRatio || 1);
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
      canvas.style.height = h + "px";
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    // Fit everything drawn into the view (Web Mercator around the route, across the date line too).
    var all = [dep, arr].concat(flown, ahead, guess);
    var refLon = dep[1], minLon = Infinity, maxLon = -Infinity, minY = Infinity, maxY = -Infinity;
    for (var a = 0; a < all.length; a++) {
      refLon = wrapNear(all[a][1], refLon);
      if (refLon < minLon) minLon = refLon;
      if (refLon > maxLon) maxLon = refLon;
      var my = mercY(all[a][0]);
      if (my < minY) minY = my;
      if (my > maxY) maxY = my;
    }
    var cx = (minLon + maxLon) / 2 * RAD, cy = (minY + maxY) / 2, centerLon = cx / RAD;
    var spanX = Math.max((maxLon - minLon) * RAD, 0.07), spanY = Math.max(maxY - minY, 0.05);
    var scale = Math.min((w * 0.82) / spanX, (h * 0.72) / spanY);
    var viewHalf = (w / 2) / scale / RAD;
    function X(lon) { return w / 2 + (lon * RAD - cx) * scale; }
    function Y(lat) { return h / 2 - (mercY(lat) - cy) * scale; }
    function px(p) { return [X(wrapNear(p[1], centerLon)), Y(p[0])]; }

    ctx.clearRect(0, 0, w, h);
    ctx.fillStyle = css("--sea");
    ctx.fillRect(0, 0, w, h);

    if (land) {
      ctx.beginPath();
      for (var r = 0; r < land.length; r++) {
        var ring = land[r], lon = wrapNear(ring[0][1], centerLon), xs = [lon], lo = lon, hi = lon, north = ring[0][0], south = ring[0][0];
        for (var k = 1; k < ring.length; k++) {
          lon = wrapNear(ring[k][1], lon);
          xs.push(lon);
          if (lon < lo) lo = lon;
          if (lon > hi) hi = lon;
          if (ring[k][0] > north) north = ring[k][0];
          if (ring[k][0] < south) south = ring[k][0];
        }
        if (Y(south) < -4 || Y(north) > h + 4) continue;
        for (var off = -360; off <= 360; off += 360) {
          if (hi + off < centerLon - viewHalf - 1 || lo + off > centerLon + viewHalf + 1) continue;
          for (var m = 0; m < ring.length; m++) {
            if (m === 0) ctx.moveTo(X(xs[m] + off), Y(ring[m][0])); else ctx.lineTo(X(xs[m] + off), Y(ring[m][0]));
          }
          ctx.closePath();
        }
      }
      ctx.fillStyle = css("--land");
      ctx.fill();
      ctx.lineWidth = 0.8;
      ctx.strokeStyle = css("--coast");
      ctx.stroke();
    }

    var route = css("--route"), cardColour = css("--card"), ink = css("--ink"), sky = css("--sky");
    function trace(pts) {
      ctx.beginPath();
      var lon = wrapNear(pts[0][1], centerLon);
      ctx.moveTo(X(lon), Y(pts[0][0]));
      for (var i = 1; i < pts.length; i++) {
        lon = wrapNear(pts[i][1], lon);
        ctx.lineTo(X(lon), Y(pts[i][0]));
      }
    }
    function line(pts, width, colour, dash, halo) {
      if (pts.length < 2) return;
      ctx.save();
      ctx.lineJoin = "round";
      ctx.lineCap = "round";
      if (halo) {
        trace(pts);
        ctx.setLineDash([]);
        ctx.lineWidth = width + 4;
        ctx.strokeStyle = cardColour;
        ctx.globalAlpha = 0.85;
        ctx.stroke();
        ctx.globalAlpha = 1;
      }
      trace(pts);
      ctx.setLineDash(dash || []);
      ctx.lineWidth = width;
      ctx.strokeStyle = colour;
      ctx.stroke();
      ctx.restore();
    }
    line(ahead, 2, route, [6, 6], false);
    line(flown, 3, route, null, true);
    line(guess, 2.5, route, [2, 5], false);

    function airport(p, code) {
      var q = px(p);
      ctx.save();
      ctx.beginPath();
      ctx.arc(q[0], q[1], 5, 0, Math.PI * 2);
      ctx.fillStyle = cardColour;
      ctx.fill();
      ctx.lineWidth = 2.5;
      ctx.strokeStyle = ink;
      ctx.stroke();
      ctx.font = "800 13px ui-rounded, -apple-system, BlinkMacSystemFont, system-ui, sans-serif";
      ctx.textBaseline = "middle";
      var left = q[0] > w - 60;
      ctx.textAlign = left ? "right" : "left";
      var tx = left ? q[0] - 9 : q[0] + 9, ty = Math.max(10, Math.min(h - 10, q[1] - 12));
      ctx.lineJoin = "round";
      ctx.lineWidth = 4;
      ctx.strokeStyle = cardColour;
      ctx.strokeText(code, tx, ty);
      ctx.fillStyle = ink;
      ctx.fillText(code, tx, ty);
      ctx.restore();
    }
    airport(dep, s.dep.code);
    airport(arr, s.arr.code);

    if (plane) {
      var q = px(plane.at);
      ctx.save();
      ctx.beginPath();
      ctx.arc(q[0], q[1], 17, 0, Math.PI * 2);
      ctx.fillStyle = sky;
      ctx.globalAlpha = 0.16;
      ctx.fill();
      ctx.globalAlpha = 1;
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = sky;
      if (!plane.live) ctx.setLineDash([3, 3]);
      ctx.stroke();
      ctx.setLineDash([]);
      ctx.translate(q[0], q[1]);
      ctx.rotate(plane.hdg * RAD);
      ctx.translate(-12, -12);
      if (typeof Path2D === "function") {
        var shape = new Path2D(PLANE);
        ctx.lineJoin = "round";
        ctx.lineWidth = 2.5;
        ctx.strokeStyle = cardColour;
        ctx.stroke(shape);
        ctx.fillStyle = route;
        ctx.fill(shape);
      } else {
        ctx.beginPath();
        ctx.arc(12, 12, 5, 0, Math.PI * 2);
        ctx.fillStyle = route;
        ctx.fill();
      }
      ctx.restore();
    }
  }

  // Page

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
    $("mapCard").hidden = true;
    $("stale").hidden = true;
    $("updated").hidden = true;
    $("ends").hidden = true;
    message(s, isError);
  }

  function side(el, e, isDep) {
    var q = function (f) { return el.querySelector('[data-f="' + f + '"]'); };
    var b = best(e);
    text(q("kind"), e.act ? (isDep ? "Departed" : "Arrived") : e.est ? "Expected" : "Scheduled");
    text(q("time"), clock(b, e.tz));
    var moved = num(e.sched) && num(b) && Math.abs(b - e.sched) >= 60000;
    text(q("was"), moved ? clock(e.sched, e.tz) : "");
    q("was").hidden = !moved;
    var zone = zoneName(b, e.tz, e.city);
    text(q("date"), fmt(b, e.tz, { weekday: "short", day: "numeric", month: "short" }) + (zone ? " · " + zone : ""));
    text(q("terminal"), e.terminal || "-");
    text(q("gate"), e.gate || "-");
    var belt = q("belt");
    if (belt) {
      text(belt, e.belt || "");
      belt.parentNode.hidden = !e.belt;
    }
  }

  function countdown(s, now) {
    if (s.status === "cancelled" || s.status === "diverted") return "";
    if (!departed(s)) {
      var d = best(s.dep);
      if (!num(d)) return "";
      return d - now > 60000 ? "Departs in " + duration((d - now) / 60000) : "Departing now";
    }
    if (!landed(s)) {
      var l = landingTime(s);
      if (!num(l)) return "";
      var about = s.eta && num(s.eta.at) ? "about " : "";
      return l - now > 60000 ? "Lands in " + about + duration((l - now) / 60000) : "Landing now";
    }
    if (s.status === "arrived") return "At the gate";
    var when = num(s.ldg) ? s.ldg : best(s.arr);
    return num(when) && now - when < 6 * 3600000 ? "Landed " + ago(when) : "Landed";
  }

  function render() {
    var s = summary, now = Date.now();
    MILES = s.units === "mi" ? true : s.units === "km" ? false : LOCALE_MILES;
    var gone = departed(s);
    var delay = Math.round((gone ? s.arr.delay : s.dep.delay) || 0);
    var tone = s.status === "cancelled" || s.status === "diverted" ? "bad" : delay >= 15 ? "warn" : inAir(s) ? "sky" : "ok";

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
    else if (gone && s.status !== "diverted") {
      var a = best(s.dep), z = landingTime(s);
      p = z > a ? (now - a) / (z - a) : 0;
    }
    $("track").style.setProperty("--p", String(Math.min(1, Math.max(0, p))));

    var d = $("delay");
    if (s.status === "cancelled") { text(d, "This flight is cancelled."); d.className = "delay bad"; }
    else if (s.status === "diverted") { text(d, s.div ? "This flight was diverted to " + s.div + "." : "This flight was diverted."); d.className = "delay bad"; }
    else {
      var lead = landed(s) ? "Landed" : gone ? "Arriving" : "Departing";
      if (Math.abs(delay) < 5) { text(d, lead + " on time"); d.className = "delay ok"; }
      else if (delay > 0) { text(d, lead + " " + duration(delay) + " late"); d.className = "delay " + (delay >= 15 ? "warn" : ""); }
      else { text(d, lead + " " + duration(delay) + " early"); d.className = "delay ok"; }
    }
    var c = countdown(s, now);
    text($("count"), c);
    $("count").hidden = !c;

    side($("dep"), s.dep, true);
    side($("arr"), s.arr, false);

    // The landing worked out from the plane's own speed and distance, beside the airline's time when they differ.
    var eta = s.eta;
    if (eta && num(eta.at) && gone && !landed(s) && s.status !== "diverted") {
      text($("etaTime"), clock(eta.at, s.arr.tz));
      // One distance for the whole page: the same "to go" figure as the position line when the plane's place is known.
      var left = s.pos && num(s.pos.lat) && num(s.pos.lon) && hasPlace(s.arr) ? distKm([s.pos.lat, s.pos.lon], [s.arr.lat, s.arr.lon]) : eta.km;
      var why = "From its speed and distance" + (num(left) ? ", " + distance(left) + " to go" : "") + ".";
      if (num(s.ldg) && Math.abs(s.ldg - eta.at) > 10 * 60000) why += " The airline's time is " + clock(s.ldg, s.arr.tz) + ".";
      text($("etaWhy"), why);
      $("eta").hidden = false;
    } else {
      $("eta").hidden = true;
    }

    var pos = s.pos;
    if (pos && num(pos.lat) && num(pos.lon) && !landed(s)) {
      var parts = [];
      if (num(pos.alt)) parts.push(Math.round(pos.alt).toLocaleString() + " ft");
      if (num(pos.kt)) parts.push(speed(pos.kt));
      if (hasPlace(s.arr)) parts.push(distance(distKm([pos.lat, pos.lon], [s.arr.lat, s.arr.lon])) + " to go");
      else parts.push(Math.abs(pos.lat).toFixed(2) + "°" + (pos.lat >= 0 ? "N" : "S") + ", " + Math.abs(pos.lon).toFixed(2) + "°" + (pos.lon >= 0 ? "E" : "W"));
      if (num(pos.at)) parts.push("seen " + ago(pos.at));
      text($("posText"), parts.join(" · "));
      $("pos").hidden = false;
    } else {
      $("pos").hidden = true;
    }

    document.title = s.number + " " + s.dep.code + " to " + s.arr.code + " · Contrail";
    $("flight").hidden = false;
    drawMap();

    var updated = num(s.updated) ? s.updated : meta.updatedAt;
    text($("updated"), (failed ? "Couldn't refresh just now. " : "") + "Updated " + ago(updated));
    $("updated").className = failed ? "err" : "";
    $("updated").hidden = false;
    var quiet = meta && num(meta.updatedAt) ? now - meta.updatedAt : 0;
    if (quiet > 30 * 60000 && !landed(s) && s.status !== "cancelled") {
      text($("stale"), "No news from the sharer's phone for " + duration(quiet / 60000) + ". Times may have changed since.");
      $("stale").hidden = false;
    } else {
      $("stale").hidden = true;
    }
    if (meta && num(meta.expiresAt)) {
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
    // Between loads the countdown, the "ago" labels and the estimated plane move on by themselves.
    timers.push(setInterval(function () { if (summary && !stopped && !document.hidden) render(); }, 15000));
    document.addEventListener("visibilitychange", function () {
      if (!document.hidden && !stopped && Date.now() - lastLoad >= REFRESH_MS) load();
    });
    var resizing = 0;
    window.addEventListener("resize", function () {
      clearTimeout(resizing);
      resizing = setTimeout(function () { if (summary && !stopped) drawMap(); }, 150);
    });
    if (window.matchMedia) {
      var scheme = window.matchMedia("(prefers-color-scheme: dark)");
      if (scheme.addEventListener) scheme.addEventListener("change", function () { if (summary && !stopped) drawMap(); });
    }
    window.addEventListener("hashchange", function () { location.reload(); });
  }

  start();
})();
`;

function sideHTML(id: string, title: string, belt: boolean): string {
  const beltHTML = belt ? `<div hidden><dt>Belt</dt><dd data-f="belt"></dd></div>` : "";
  return `<div class="side" id="${id}"><h2>${title}</h2><div class="kind" data-f="kind"></div><div class="big" data-f="time"></div><div class="was" data-f="was" hidden></div><div class="muted" data-f="date"></div><dl><div><dt>Terminal</dt><dd data-f="terminal"></dd></div><div><dt>Gate</dt><dd data-f="gate"></dd></div>${beltHTML}</dl></div>`;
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
<div class="route"><div class="end"><div class="iata" id="fromCode"></div><div class="muted" id="fromCity"></div></div><div class="track" id="track" aria-hidden="true"><div class="track-flown"></div><svg class="plane" viewBox="0 0 24 24"><path d="M12 1.5c.8 0 1.3.9 1.3 2.2v5.2l8.2 4.6v2.1l-8.2-2.4v5l2.4 1.8v1.6L12 20.7l-3.7.9V20l2.4-1.8v-5l-8.2 2.4v-2.1l8.2-4.6V3.7c0-1.3.5-2.2 1.3-2.2z"/></svg></div><div class="end right"><div class="iata" id="toCode"></div><div class="muted" id="toCity"></div></div></div>
<p class="delay" id="delay"></p>
<p class="count" id="count" hidden></p>
<div class="times">${sideHTML("dep", "Departure", false)}${sideHTML("arr", "Arrival", true)}</div>
<div class="eta" id="eta" hidden><p>Landing estimate <strong id="etaTime"></strong></p><p class="muted" id="etaWhy"></p></div>
<div class="pos" id="pos" hidden><h2>Position</h2><p id="posText"></p></div>
</section>
<section class="card" id="mapCard" hidden>
<h2>Map</h2>
<div class="mapwrap" id="mapWrap"><canvas id="map" role="img" aria-label="Map of the route"></canvas></div>
<ul class="legend"><li id="lgFlown" hidden><span class="sw flown"></span>Flown</li><li id="lgPlan" hidden><span class="sw plan"></span>Still to fly</li><li id="lgLive" hidden><span class="sw dot"></span>Live position</li><li id="lgEst" hidden><span class="sw dot est"></span>Estimated position</li></ul>
<p class="muted note" id="mapNote"></p>
</section>
<p class="stale err" id="stale" hidden></p>
<footer>
<p id="updated" hidden></p>
<p class="muted">This page checks for news every minute.</p>
<p class="muted" id="ends" hidden></p>
<p class="muted">Encrypted on the sharer's device. The server that hosts this page can't read it.</p>
<p class="muted">Map: Natural Earth.</p>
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
