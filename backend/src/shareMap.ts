// The coastline under a live page's map, served from the same Worker so the page needs no map tiles or third
// parties: nobody but this server learns that someone is following a flight, and the page's strict CSP stays as it is
// (connect-src 'self'). The outline is Natural Earth's public-domain 1:50m land, simplified (src/shareLand.ts).
// It is the same for every page and never changes for a given path, so browsers and Cloudflare may cache it.

import { HttpError } from "./http";
import { LAND_JSON } from "./shareLand";

/** Versioned, so a new outline gets a new address instead of a stale cache. */
export const LAND_PATH = "/s/map/land-v1.json";

export function landHeaders(): Record<string, string> {
  return {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "public, max-age=604800, immutable",
    "cross-origin-resource-policy": "same-origin",
    "x-content-type-options": "nosniff",
    "x-robots-tag": "noindex, nofollow",
  };
}

/** GET /s/map/land-v1.json. Nil for any other path, so the caller goes on to the share routes. */
export function handleMapAsset(req: Request, url: URL): Response | null {
  if (url.pathname !== LAND_PATH) return null;
  if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed");
  return new Response(req.method === "HEAD" ? null : LAND_JSON, { headers: landHeaders() });
}
