// Keeps the app itself available offline: pages, scripts, fonts and the map and airport data. Never touches the
// server's answers (/v1, /ph, /session, /data/live), so nothing personal is cached here and nothing stale is shown
// as new. scripts/build-sw.mjs fills in the version and the list of files after each build.
const CACHE = "contrail-__VERSION__";
/** Close-up map tiles and satellite pictures: too many to save ahead, so each is kept when it is first seen, until the map itself changes. */
const SEEN = "contrail-tiles-__TILES__";
const FILES = __FILES__;
const TILE = /^\/data\/(map\/[46]|satellite)\/|^\/data\/countries/;
const LIVE = /^\/(v1|ph|s|session|data\/live)(\/|$)/;

self.addEventListener("install", (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(FILES.map((f) => new Request(f, { cache: "reload" })))).then(() => self.skipWaiting()));
});
self.addEventListener("activate", (e) => {
  e.waitUntil(caches.keys().then((ks) => Promise.all(ks.filter((k) => k.startsWith("contrail-") && k !== CACHE && k !== SEEN).map((k) => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== location.origin || LIVE.test(url.pathname)) return;
  if (e.request.mode === "navigate") {
    // The newest page when online, the saved one when not.
    e.respondWith(fetch(e.request).catch(() => caches.match("/")));
    return;
  }
  e.respondWith(caches.match(e.request, { ignoreSearch: true }).then((hit) => hit || fetch(TILE.test(url.pathname) ? new Request(e.request, { cache: "no-cache" }) : e.request).then((r) => {
    if (r.ok && TILE.test(url.pathname) && (r.headers.get("content-type") || "").match(/json|image/)) { const copy = r.clone(); e.waitUntil(caches.open(SEEN).then((c) => c.put(e.request, copy)).catch(() => undefined)); }
    return r;
  })));
});
