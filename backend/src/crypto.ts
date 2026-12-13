// Small WebCrypto helpers. The Worker never sees a sync key: devices send an auth token derived from it,
// and the server keys everything by SHA-256 of that token. Sync documents are sealed on the device.
// Email imports are sealed here to the device's X25519 public key, so stored candidates are ciphertext too.

const enc = new TextEncoder();

export function toHex(bytes: ArrayBuffer | Uint8Array): string {
  const b = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let s = "";
  for (const x of b) s += x.toString(16).padStart(2, "0");
  return s;
}

export function fromHex(hex: string): Uint8Array | null {
  if (!/^(?:[0-9a-f]{2})*$/i.test(hex)) return null;
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

export function toBase64(bytes: Uint8Array): string {
  let s = "";
  for (const x of bytes) s += String.fromCharCode(x);
  return btoa(s);
}

export function fromBase64(b64: string): Uint8Array | null {
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(b64) || b64.length % 4 !== 0) return null;
  try {
    const s = atob(b64);
    const out = new Uint8Array(s.length);
    for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  } catch {
    return null;
  }
}

export async function sha256(bytes: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
}

export async function sha256Hex(text: string): Promise<string> {
  return toHex(await sha256(enc.encode(text)));
}

/** The storage id for an auth token: hex SHA-256 of its 32 bytes. Nil for anything that isn't 64 hex digits. */
export async function idForToken(tokenHex: string): Promise<string | null> {
  if (!/^[0-9a-f]{64}$/.test(tokenHex)) return null;
  return toHex(await sha256(fromHex(tokenHex)!));
}

export async function hkdf(ikm: Uint8Array, salt: Uint8Array, info: string, bytes = 32): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(info) }, key, bytes * 8));
}

async function aesKey(raw: Uint8Array, usages: string[]): Promise<CryptoKey> {
  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, usages);
}

/** AES-GCM, laid out like CryptoKit's `SealedBox.combined`: 12-byte nonce, ciphertext, 16-byte tag. */
export async function aesSeal(keyBytes: Uint8Array, plain: Uint8Array, aad?: Uint8Array, nonce?: Uint8Array): Promise<Uint8Array> {
  const key = await aesKey(keyBytes, ["encrypt"]);
  const iv = nonce ?? crypto.getRandomValues(new Uint8Array(12));
  const params = aad ? { name: "AES-GCM", iv, additionalData: aad } : { name: "AES-GCM", iv };
  const ct = new Uint8Array(await crypto.subtle.encrypt(params, key, plain));
  const out = new Uint8Array(12 + ct.length);
  out.set(iv, 0);
  out.set(ct, 12);
  return out;
}

export async function aesOpen(keyBytes: Uint8Array, combined: Uint8Array, aad?: Uint8Array): Promise<Uint8Array | null> {
  if (combined.length < 28) return null;
  const key = await aesKey(keyBytes, ["decrypt"]);
  const iv = combined.slice(0, 12);
  const params = aad ? { name: "AES-GCM", iv, additionalData: aad } : { name: "AES-GCM", iv };
  try {
    return new Uint8Array(await crypto.subtle.decrypt(params, key, combined.slice(12)));
  } catch {
    return null;
  }
}

export const INBOX_INFO = "contrail-inbox-v1";

/** A sealed inbox item as stored: the ephemeral public key and the AES-GCM combined box, both base64. */
export interface InboxBox {
  v: 1;
  epk: string;
  ct: string;
}

// PKCS#8 header for a raw X25519 private key (RFC 8410), so a fixed key can be imported in tests.
const X25519_PKCS8_PREFIX = fromHex("302e020100300506032b656e04220420")!;

export async function importX25519Private(raw: Uint8Array): Promise<CryptoKey> {
  const der = new Uint8Array(X25519_PKCS8_PREFIX.length + 32);
  der.set(X25519_PKCS8_PREFIX, 0);
  der.set(raw, X25519_PKCS8_PREFIX.length);
  return crypto.subtle.importKey("pkcs8", der, { name: "X25519" }, true, ["deriveBits"]);
}

export async function x25519PublicRaw(priv: CryptoKey): Promise<Uint8Array> {
  const jwk = (await crypto.subtle.exportKey("jwk", priv)) as JsonWebKey;
  return fromBase64(jwk.x!.replace(/-/g, "+").replace(/_/g, "/").padEnd(44, "="))!;
}

async function inboxKey(shared: Uint8Array, epk: Uint8Array, devicePub: Uint8Array): Promise<Uint8Array> {
  const salt = new Uint8Array(64);
  salt.set(epk, 0);
  salt.set(devicePub, 32);
  return hkdf(shared, salt, INBOX_INFO);
}

/**
 * Seals `plain` to a device's X25519 public key (ECIES: ephemeral X25519, HKDF-SHA256, AES-256-GCM).
 * The app opens it with CryptoKit: sharedSecretFromKeyAgreement, then hkdfDerivedSymmetricKey with
 * salt = epk || devicePub and info "contrail-inbox-v1". `ephemeral` and `iv` are only fixed in tests.
 */
export async function sealToDevice(devicePub: Uint8Array, plain: Uint8Array, ephemeral?: Uint8Array, iv?: Uint8Array): Promise<InboxBox> {
  if (devicePub.length !== 32) throw new Error("bad public key");
  let priv: CryptoKey;
  if (ephemeral) {
    priv = await importX25519Private(ephemeral);
  } else {
    const pair = (await crypto.subtle.generateKey({ name: "X25519" }, true, ["deriveBits"])) as CryptoKeyPair;
    priv = pair.privateKey;
  }
  const epk = await x25519PublicRaw(priv);
  const pub = await crypto.subtle.importKey("raw", devicePub, { name: "X25519" }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "X25519", public: pub } as unknown as SubtleCryptoDeriveKeyAlgorithm, priv, 256));
  const key = await inboxKey(shared, epk, devicePub);
  const ct = await aesSeal(key, plain, undefined, iv);
  return { v: 1, epk: toBase64(epk), ct: toBase64(ct) };
}

/** The device side of `sealToDevice`, used by tests to check the round trip. */
export async function openFromServer(devicePriv: Uint8Array, box: InboxBox): Promise<Uint8Array | null> {
  const priv = await importX25519Private(devicePriv);
  const devicePub = await x25519PublicRaw(priv);
  const epk = fromBase64(box.epk), ct = fromBase64(box.ct);
  if (!epk || !ct || epk.length !== 32) return null;
  const pub = await crypto.subtle.importKey("raw", epk, { name: "X25519" }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "X25519", public: pub } as unknown as SubtleCryptoDeriveKeyAlgorithm, priv, 256));
  return aesOpen(await inboxKey(shared, epk, devicePub), ct);
}

/** Wraps a user's provider API key with a key derived from the Worker secret KEY_WRAP_SECRET. */
export async function wrapSecret(secret: string, plain: string, owner: string): Promise<string> {
  const key = await hkdf(enc.encode(secret), enc.encode("contrail-wrap-v1"), "provider-key");
  return toBase64(await aesSeal(key, enc.encode(plain), enc.encode(owner)));
}

export async function unwrapSecret(secret: string, wrapped: string, owner: string): Promise<string | null> {
  const key = await hkdf(enc.encode(secret), enc.encode("contrail-wrap-v1"), "provider-key");
  const bytes = fromBase64(wrapped);
  if (!bytes) return null;
  const plain = await aesOpen(key, bytes, enc.encode(owner));
  return plain ? new TextDecoder().decode(plain) : null;
}
