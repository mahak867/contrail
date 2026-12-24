// Calls to the payment providers' APIs, and the signature helper their webhooks share.

import { toHex } from "../crypto";
import { HttpError } from "../http";
import { sameHex } from "../photos";

const TIMEOUT_MS = 10_000;

/**
 * Sends one request and returns the parsed JSON. 404 and 410 give null and any other failure throws 502, so a webhook is
 * retried by its sender and an app shows "try again". The provider's own message is never passed on: it can hold
 * account details. `on400` lets a caller handle a refusal itself.
 */
export async function call(url: string, init: RequestInit, on400?: () => null): Promise<any> {
  let r: Response;
  try {
    r = await fetch(url, { ...init, redirect: "manual", signal: AbortSignal.timeout(TIMEOUT_MS) });
  } catch {
    throw new HttpError(502, "provider_unavailable");
  }
  if (!r.ok) {
    await r.body?.cancel();
    // 410: Google's answer for a purchase that ended long ago.
    if (r.status === 404 || r.status === 410) return null;
    if (r.status === 400 && on400) return on400();
    throw new HttpError(502, "provider_unavailable");
  }
  const text = await r.text().catch(() => {
    throw new HttpError(502, "provider_unavailable");
  });
  if (!text) return {};
  try {
    return JSON.parse(text);
  } catch {
    throw new HttpError(502, "provider_unavailable");
  }
}

export async function hmacHex(secret: string, message: Uint8Array): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return toHex(await crypto.subtle.sign("HMAC", key, message));
}

/** Compares a signature header with the expected hex, in constant time. */
export function sameSignature(given: string, expected: string): boolean {
  return /^[0-9a-f]{64}$/.test(given) && sameHex(given, expected);
}

/** Only an https address from a provider is ever handed to a browser. */
export function httpsURL(raw: unknown): string {
  if (typeof raw === "string") {
    try {
      const u = new URL(raw);
      if (u.protocol === "https:" && !u.username && !u.password) return u.toString();
    } catch {
      // falls through
    }
  }
  throw new HttpError(502, "provider_unavailable");
}

export function parseJSON(body: Uint8Array): any {
  try {
    const v = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(body));
    if (v && typeof v === "object" && !Array.isArray(v)) return v;
  } catch {
    // falls through
  }
  throw new HttpError(400, "bad_json");
}
