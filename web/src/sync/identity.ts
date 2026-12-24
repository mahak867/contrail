// The sync key a person's devices share, and everything derived from it. The same as SyncIdentity and SyncCrypto in
// Contrail/Services/BackendClient.swift; test/sync.test.ts checks the vectors both sides use. Flights are sealed
// here before they leave the browser: the server stores ciphertext and never sees the key.

const enc = new TextEncoder();
const SALT = enc.encode("contrail-sync-v1");
export type Bytes = Uint8Array<ArrayBuffer>;

export const toHex = (b: Uint8Array): string => Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
export function toBase64(b: Uint8Array): string {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s);
}
export const fromBase64 = (s: string): Bytes => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
export const toBase64URL = (b: Uint8Array): string => toBase64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");
export function fromBase64URL(s: string): Bytes | null {
  if (!/^[A-Za-z0-9_-]*$/.test(s)) return null;
  try { return fromBase64(s.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(s.length / 4) * 4, "=")); } catch { return null; }
}
const sha = async (b: Bytes): Promise<Bytes> => new Uint8Array(await crypto.subtle.digest("SHA-256", b));

export interface Identity {
  /** Bearer token for the server, 64 hex digits. */
  token: string;
  encKey: CryptoKey;
  /** "CS1-…": the key as text, for a QR code or a paste. */
  exported: string;
}

async function build(key: Bytes): Promise<Identity> {
  const root = await crypto.subtle.importKey("raw", key, "HKDF", false, ["deriveBits"]);
  const derive = async (info: string): Promise<Bytes> => new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: SALT, info: enc.encode(info) }, root, 256));
  const check = (await sha(key)).subarray(0, 2);
  return {
    token: toHex(await derive("auth")),
    encKey: await crypto.subtle.importKey("raw", await derive("enc"), "AES-GCM", false, ["encrypt", "decrypt"]),
    exported: "CS1-" + toBase64URL(new Uint8Array([...key, ...check])),
  };
}
export const generateIdentity = (): Promise<Identity> => build(crypto.getRandomValues(new Uint8Array(32)));
/** Reads a pasted or scanned key. Null when it isn't one, or was cut short or mistyped. */
export async function parseIdentity(raw: string): Promise<Identity | null> {
  const s = raw.replace(/\s/g, "");
  if (!/^cs1-/i.test(s)) return null;
  const b = fromBase64URL(s.slice(4));
  if (!b || b.length !== 34) return null;
  const key = b.slice(0, 32), sum = await sha(key);
  return sum[0] === b[32] && sum[1] === b[33] ? build(key) : null;
}

/** AES-256-GCM, base64 of nonce + ciphertext + tag (CryptoKit's combined form). `nonce` is only fixed in tests. */
export async function seal(text: string, id: Identity, nonce: Bytes = crypto.getRandomValues(new Uint8Array(12))): Promise<string> {
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce, additionalData: SALT }, id.encKey, enc.encode(text)));
  const out = new Uint8Array(12 + ct.length);
  out.set(nonce); out.set(ct, 12);
  return toBase64(out);
}
export async function open(blob: string, id: Identity): Promise<string> {
  const b = fromBase64(blob);
  return new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-GCM", iv: b.slice(0, 12), additionalData: SALT }, id.encKey, b.slice(12)));
}
