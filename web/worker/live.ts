// Live flight data for the web app. Each source is one entry in a table, chosen by a variable, so changing provider
// is a setting plus a reader in src/data. With nothing set, every route says it is off and the app falls back to
// flights added by hand, flights synced from a phone, and labelled samples.
//
// Terms matter here (docs/DATA-SOURCES.md): a source may be switched on only once its owner allows a public app that
// also sells a plan.
import { json, readKey, type Env } from "./index";

interface FlightSource { name: string; credit: string; request(number: string, day: string, key: string): Request }
const FLIGHTS: Record<string, FlightSource> = {
  aerodatabox: {
    name: "AeroDataBox", credit: "https://aerodatabox.com",
    request: (number, day, key) => new Request(
      `https://aerodatabox.p.rapidapi.com/flights/number/${number}/${day}?dateLocalRole=Departure&withAircraftImage=true&withLocation=true`,
      { headers: { "x-rapidapi-key": key, "x-rapidapi-host": "aerodatabox.p.rapidapi.com" } },
    ),
  },
};

export interface Plane {
  hex: string; callsign: string | null; lat: number; lon: number; altitudeFt: number | null; onGround: boolean; speedKt: number | null; track: number | null;
  climbFpm: number | null; type: string | null; registration: string | null; category: string | null; military: boolean; squawk: string | null; seenAt: number;
}
interface PlaneSource { name: string; credit: string; url(lat: number, lon: number, nm: number): string; read(body: unknown, now: number): Plane[] }
const n = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const s = (v: unknown): string | null => (typeof v === "string" && v.trim() ? v.trim() : null);
const PLANES: Record<string, PlaneSource> = {
  adsbfi: {
    name: "adsb.fi", credit: "https://adsb.fi",
    url: (lat, lon, nm) => `https://opendata.adsb.fi/api/v3/lat/${lat}/lon/${lon}/dist/${nm}`,
    read(body, now) {
      const b = body as { ac?: Record<string, unknown>[]; aircraft?: Record<string, unknown>[] };
      return (b.ac ?? b.aircraft ?? []).flatMap((a): Plane[] => {
        const lat = n(a.lat), lon = n(a.lon), hex = s(a.hex);
        if (lat === null || lon === null || !hex) return [];
        return [{
          hex, callsign: s(a.flight), lat, lon, altitudeFt: a.alt_baro === "ground" ? 0 : (n(a.alt_baro) ?? n(a.alt_geom)), onGround: a.alt_baro === "ground", speedKt: n(a.gs), track: n(a.track),
          climbFpm: n(a.baro_rate) ?? n(a.geom_rate), type: s(a.t), registration: s(a.r), category: s(a.category), military: ((n(a.dbFlags) ?? 0) & 1) === 1, squawk: s(a.squawk), seenAt: now - (n(a.seen_pos) ?? n(a.seen) ?? 0),
        }];
      });
    },
  },
};

/** One upstream request per key for a short while, whoever asks. A no-op on workers.dev, where the edge cache is off. */
async function cached(key: string, seconds: number, ctx: ExecutionContext, make: () => Promise<Response>): Promise<Response> {
  const cache = caches.default, at = new Request(`https://cache.contrail.invalid/${key}`);
  const hit = await cache.match(at);
  if (hit) return new Response(hit.body, { status: hit.status, headers: { ...Object.fromEntries(hit.headers), "cache-control": "no-store" } });
  const r = await make();
  if (r.ok) {
    const copy = new Response(r.clone().body, r);
    copy.headers.set("cache-control", `max-age=${seconds}`);
    ctx.waitUntil(cache.put(at, copy));
  }
  return r;
}
/** Passes on what the reader can act on and nothing the source said. */
function failure(status: number): Response {
  if (status === 404 || status === 204) return json({ error: "not_found" }, 404);
  if (status === 401 || status === 403) return json({ error: "bad_key" }, 403);
  return json({ error: "busy" }, 503);
}

export async function handleLive(req: Request, env: Env, url: URL, ctx: ExecutionContext): Promise<Response> {
  if (req.method !== "GET") return json({ error: "method_not_allowed" }, 405);
  const flights = FLIGHTS[env.FLIGHT_SOURCE ?? ""], planes = PLANES[env.PLANE_SOURCE ?? ""];
  if (url.pathname === "/data/live/config") {
    return json({
      flights: flights ? { id: env.FLIGHT_SOURCE, name: flights.name, credit: flights.credit, needsKey: !(env.FLIGHT_SOURCE_KEY && env.LIVE_LIMIT) } : null,
      planes: planes ? { id: env.PLANE_SOURCE, name: planes.name, credit: planes.credit } : null,
    });
  }
  // Only pages that have opened a session, and only so often from one address: the source counts every request.
  if (url.pathname.startsWith("/data/live/") && (flights || planes)) {
    if (!readKey(req, url)) return json({ error: "no_session" }, 401);
    if (env.LIVE_LIMIT && !(await env.LIVE_LIMIT.limit({ key: req.headers.get("cf-connecting-ip") ?? "unknown" })).success) return json({ error: "busy" }, 429, { "retry-after": "60" });
  }
  if (url.pathname === "/data/live/flights") {
    if (!flights) return json({ error: "off" }, 501);
    const number = url.searchParams.get("number") ?? "", day = url.searchParams.get("day") ?? "";
    if (!/^[A-Z0-9]{2,3}\d{1,4}$/.test(number) || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return json({ error: "bad_request" }, 400);
    // A person's own key goes straight through: never stored, logged or shared through the cache.
    const own = req.headers.get("x-flight-key");
    if (own !== null && !/^[A-Za-z0-9_-]{10,100}$/.test(own)) return json({ error: "bad_key" }, 403);
    // One key for everyone is only used behind the limit, so a script can't spend it.
    const key = own ?? (env.LIVE_LIMIT ? env.FLIGHT_SOURCE_KEY : undefined);
    if (!key) return json({ error: "needs_key" }, 401);
    const ask = async () => {
      const r = await fetch(flights.request(number, day, key), { signal: AbortSignal.timeout(12_000) }).catch(() => null);
      if (!r || r.status === 204 || !r.ok) return failure(r?.status ?? 503);
      return json({ source: env.FLIGHT_SOURCE, items: await r.json() });
    };
    return own ? ask() : cached(`flights/${number}/${day}`, 60, ctx, ask);
  }
  if (url.pathname === "/data/live/planes") {
    if (!planes) return json({ error: "off" }, 501);
    // Rounded to about a kilometre: close enough for the sky, and the source never gets an exact spot.
    const lat = Math.round(Number(url.searchParams.get("lat") ?? NaN) * 100) / 100, lon = Math.round(Number(url.searchParams.get("lon") ?? NaN) * 100) / 100;
    if (!(Math.abs(lat) <= 90) || !(Math.abs(lon) <= 180)) return json({ error: "bad_request" }, 400);
    return cached(`planes/${lat}/${lon}`, 5, ctx, async () => {
      const r = await fetch(planes.url(lat, lon, 25), { signal: AbortSignal.timeout(8_000) }).catch(() => null);
      if (!r?.ok) return failure(r?.status === 429 ? 503 : (r?.status ?? 503));
      return json({ source: env.PLANE_SOURCE, planes: planes.read(await r.json(), Date.now() / 1000) });
    });
  }
  return json({ error: "not_found" }, 404);
}
