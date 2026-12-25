// The web app's own Worker. Static files are served by Cloudflare before this runs; it handles only:
//   /v1/…, /ph/…, /s/…   passed to the Contrail server (backend/) over a service binding, so the browser talks to one
//                         origin and the server keeps refusing every other website
//   /session              the browser's feed key, kept in a cookie that page scripts can't read
//   /data/live/…          live flights and positions from a source the owner switches on (live.ts); off by default
//
// The feed key is what makes this browser "a device" to the server, exactly like the random key in the phone app. It
// is made here and only ever leaves in an HttpOnly cookie, so a script on the page can use it but never read it.
import { handleLive } from "./live";

export interface Env {
  /** The Contrail server (backend/), bound as a service. */
  BACKEND: Fetcher;
  /** Where live flights come from: unset (off) or "aerodatabox". */
  FLIGHT_SOURCE?: string;
  /** Secret, optional. Without it each person uses their own key. */
  FLIGHT_SOURCE_KEY?: string;
  /** Limits live requests per address (wrangler.toml). Needed before FLIGHT_SOURCE_KEY, whose quota everyone shares. */
  LIVE_LIMIT?: { limit(o: { key: string }): Promise<{ success: boolean }> };
  /** Where live positions come from: unset (off) or "adsbfi". Needs the source's permission for a public app. */
  PLANE_SOURCE?: string;
}

const YEAR = 400 * 86400;
const NO_STORE = { "cache-control": "no-store", "x-content-type-options": "nosniff", "referrer-policy": "no-referrer" };
export const json = (body: unknown, status = 200, headers: Record<string, string> = {}): Response =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json; charset=utf-8", ...NO_STORE, ...headers } });

/** __Host- pins the cookie to this exact site over https; plain http only ever happens on a developer's machine. */
const cookieName = (url: URL) => (url.protocol === "https:" ? "__Host-contrail" : "contrail");
export function readKey(req: Request, url: URL): string | null {
  const name = cookieName(url);
  for (const part of (req.headers.get("cookie") ?? "").split(";")) {
    const [k, v] = part.trim().split("=");
    if (k === name && v && /^[0-9a-f]{64}$/.test(v)) return v;
  }
  return null;
}
const setKey = (url: URL, key: string, age = YEAR): Record<string, string> => ({
  "set-cookie": `${cookieName(url)}=${key}; Path=/; HttpOnly; SameSite=Strict; Max-Age=${age}${url.protocol === "https:" ? "; Secure" : ""}`,
});
const newKey = (): string => Array.from(crypto.getRandomValues(new Uint8Array(32)), (b) => b.toString(16).padStart(2, "0")).join("");

/**
 * Only this site's own pages may use these routes. Browsers send Origin on every request that changes something, and
 * Sec-Fetch-Site on all of them; the cookie is SameSite=Strict as well.
 */
export function fromOurPages(req: Request, url: URL): boolean {
  const origin = req.headers.get("origin");
  if (origin !== null) return origin === url.origin;
  if (req.method !== "GET" && req.method !== "HEAD") return false;
  const site = req.headers.get("sec-fetch-site");
  return site === null || site === "same-origin" || site === "none";
}

/** Sends a request on to the server as the phone app would: no Origin, no cookies, the key as a bearer token. */
export function toBackend(req: Request, env: Env, url: URL, key: string | null, init: { path?: string; method?: string; body?: string } = {}): Promise<Response> {
  const headers = new Headers(req.headers);
  for (const h of ["origin", "cookie", "referer"]) headers.delete(h);
  if (key && !headers.has("authorization")) headers.set("authorization", `Bearer ${key}`);
  const target = new URL(init.path ?? url.pathname + url.search, url.origin);
  if (init.body !== undefined) {
    headers.set("content-type", "application/json");
    headers.delete("content-length");
    return env.BACKEND.fetch(target.href, { method: init.method ?? "POST", headers, body: init.body });
  }
  return env.BACKEND.fetch(new Request(target.href, { method: req.method, headers, body: req.body, redirect: "manual" }));
}

async function session(req: Request, env: Env, url: URL, ctx: ExecutionContext): Promise<Response> {
  const key = readKey(req, url);
  if (url.pathname === "/session") {
    // Makes the key on first use. Doing it here, before any feed request, means parallel requests can't each make one.
    if (req.method === "POST") return json({ ok: true, isNew: !key }, 200, setKey(url, key ?? newKey()));
    if (req.method === "DELETE") return json({ ok: true }, 200, setKey(url, "", 0));
    return json({ error: "method_not_allowed" }, 405);
  }
  if (url.pathname === "/session/link" && req.method === "POST") {
    // Joins the account that made the code, under a new key. The page has already asked what to do with an account that
    // lived only here. It is deleted only after the code has worked, so a mistyped one loses nothing. Otherwise the
    // server refuses to take an account's last device off, so it stays as it is.
    let ask: Record<string, unknown>;
    try { ask = (await req.json()) as Record<string, unknown>; } catch { return json({ error: "bad_request" }, 400); }
    const { deleteOld, ...claim } = ask ?? {};
    const old = (method: string, path: string) => toBackend(new Request(req.url, { method, headers: withoutAuth(req) }), env, url, key, { path });
    const idOf = async (r: Response) => ((await r.json().catch(() => null)) as { account?: { id?: string } } | null)?.account?.id;
    const had = key && deleteOld === true ? await old("GET", "/v1/social/me").then(idOf).catch(() => undefined) : undefined;
    const next = newKey(), r = await toBackend(new Request(req.url, { method: "POST", headers: withoutAuth(req) }), env, url, next, { path: "/v1/social/links/claim", body: JSON.stringify(claim) });
    const answer = ((await r.json().catch(() => null)) ?? { error: "error" }) as { account?: { id?: string }; oldDeleted?: boolean };
    if (!r.ok) return json(answer, r.status, retryAfter(r));
    // The same account again (its own code) must never be deleted.
    if (deleteOld === true) {
      answer.oldDeleted = false;
      for (let i = 0; had && had !== answer.account?.id && i < 3 && !answer.oldDeleted; i++) answer.oldDeleted = await old("DELETE", "/v1/social/me").then((x) => x.ok, () => false);
    }
    if (key && !answer.oldDeleted) ctx.waitUntil(old("DELETE", "/v1/social/links/current").catch(() => undefined));
    return json(answer, 200, setKey(url, next));
  }
  return json({ error: "not_found" }, 404);
}
function withoutAuth(req: Request): Headers { const h = new Headers(req.headers); for (const n of ["authorization", "content-length", "content-type"]) h.delete(n); return h; }
function retryAfter(r: Response): Record<string, string> { const v = r.headers.get("retry-after"); return v ? { "retry-after": v } : {}; }

/** What the owner's view (owner.html) may ask of the moderation routes. */
const MOD_ROUTES = new Map([["/v1/mod/queue", "GET"], ["/v1/mod/photo", "GET"], ["/v1/mod/review", "POST"], ["/v1/mod/suspend", "POST"]]);
/** The owner's key has to be in the request itself, put there by the page: a browser never adds that header alone. */
const forModerator = (req: Request, p: string): boolean => MOD_ROUTES.get(p) === req.method && /^Bearer \S+$/.test(req.headers.get("authorization") ?? "");

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(req.url), p = url.pathname;
    // Shared live pages and photos carry their own proof in the address and are open to anyone who has it.
    if (p.startsWith("/s/") || p.startsWith("/ph/")) return toBackend(req, env, url, null);
    // Payment companies call these directly; the server checks their signatures.
    if (p.startsWith("/v1/pay/")) return json({ error: "not_found" }, 404);
    if (!fromOurPages(req, url)) return json({ error: "browser_requests_not_allowed" }, 403);
    if (p === "/session" || p.startsWith("/session/")) return session(req, env, url, ctx);
    if (p.startsWith("/data/live/")) return handleLive(req, env, url, ctx);
    // The background helper's routes have no business in a browser, and of the moderator's only the owner's view's few.
    // Those go on without this browser's own key.
    if (p.startsWith("/v1/mod/") || p.startsWith("/v1/jobs/")) return forModerator(req, p) ? toBackend(req, env, url, null) : json({ error: "not_found" }, 404);
    if (p.startsWith("/v1/")) return toBackend(req, env, url, readKey(req, url));
    return json({ error: "not_found" }, 404);
  },
} satisfies ExportedHandler<Env>;
