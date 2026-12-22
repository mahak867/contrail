// Request plumbing: JSON answers, body size caps, the closed CORS policy and auth.

import { idForToken } from "./crypto";

export class HttpError extends Error {
  /** For 429: seconds until the limit's window ends, sent as Retry-After. */
  constructor(public status: number, public code: string, public retryAfter?: number) {
    super(code);
  }
}

const BASE_HEADERS: Record<string, string> = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
};

export function json(body: unknown, status = 200, extra: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...BASE_HEADERS, ...extra } });
}

export function errorResponse(e: HttpError): Response {
  const extra: Record<string, string> = e.status === 429 ? { "retry-after": String(Math.max(1, Math.ceil(e.retryAfter ?? 60))) } : {};
  return json({ error: e.code }, e.status, extra);
}

/**
 * The app is a native client and sends no Origin. Browsers always send one on cross-origin requests,
 * so refusing any Origin (and every preflight) keeps web pages from calling this API. No
 * Access-Control-Allow-* header is ever sent.
 */
export function checkCors(req: Request, allowSameOrigin = false): void {
  if (req.method === "OPTIONS") throw new HttpError(405, "method_not_allowed");
  const origin = req.headers.get("origin");
  if (origin === null) return;
  // A live page (/s/...) fetches its own data from the same origin; browsers usually send no Origin on a
  // same-origin GET, but some do. Any other origin is still refused.
  if (allowSameOrigin && origin === new URL(req.url).origin) return;
  throw new HttpError(403, "browser_requests_not_allowed");
}

/** Reads at most `limit` bytes of body; anything larger is refused without buffering the rest. */
export async function readBody(req: Request, limit: number): Promise<Uint8Array> {
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > limit) throw new HttpError(413, "too_large");
  if (!req.body) return new Uint8Array();
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel();
      throw new HttpError(413, "too_large");
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.byteLength;
  }
  return out;
}

export async function readJSON(req: Request, limit: number): Promise<Record<string, unknown>> {
  const type = req.headers.get("content-type") ?? "";
  if (!type.toLowerCase().startsWith("application/json")) throw new HttpError(415, "json_only");
  const bytes = await readBody(req, limit);
  try {
    const v = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes));
    if (typeof v !== "object" || v === null || Array.isArray(v)) throw new Error();
    return v as Record<string, unknown>;
  } catch {
    throw new HttpError(400, "bad_json");
  }
}

/** "Authorization: Bearer <64 hex>" → storage id (SHA-256 of the token). */
export async function authId(req: Request): Promise<string> {
  const h = req.headers.get("authorization") ?? "";
  const m = /^Bearer ([0-9a-f]{64})$/.exec(h);
  const id = m ? await idForToken(m[1]) : null;
  if (!id) throw new HttpError(401, "unauthorized");
  return id;
}

export function clientIP(req: Request): string {
  return req.headers.get("cf-connecting-ip") ?? "unknown";
}
