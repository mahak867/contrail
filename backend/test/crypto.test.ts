import { describe, expect, it } from "vitest";
import {
  aesOpen,
  aesSeal,
  fromBase64,
  fromHex,
  hkdf,
  idForToken,
  importX25519Private,
  openFromServer,
  sealToDevice,
  toBase64,
  toHex,
  unwrapSecret,
  wrapSecret,
  x25519PublicRaw,
} from "../src/crypto";

const enc = new TextEncoder();
const dec = new TextDecoder();

// The app derives everything from the 32-byte sync key with HKDF-SHA256 (salt "contrail-sync-v1").
// These helpers restate that derivation so the fixed vectors below can be checked in both languages:
// BackendClientTests.swift asserts the very same values.
const SALT = enc.encode("contrail-sync-v1");
const B32 = "abcdefghijklmnopqrstuvwxyz234567";
function base32(bytes: Uint8Array): string {
  let bits = 0, value = 0, out = "";
  for (const b of bytes) {
    value = (value << 8) | b;
    bits += 8;
    while (bits >= 5) {
      out += B32[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31];
  return out;
}
async function derive(key: Uint8Array) {
  const auth = await hkdf(key, SALT, "auth");
  return {
    token: toHex(auth),
    id: await idForToken(toHex(auth)),
    enc: await hkdf(key, SALT, "enc"),
    inbox: await hkdf(key, SALT, "inbox"),
    mail: base32(await hkdf(key, SALT, "mail", 8)).slice(0, 12),
  };
}

// Sync key 00 01 02 ... 1f.
const KEY = Uint8Array.from({ length: 32 }, (_, i) => i);


describe("encoding helpers", () => {
  it("round-trips hex and base64 and rejects junk", () => {
    const b = Uint8Array.from([0, 1, 254, 255]);
    expect(toHex(b)).toBe("0001feff");
    expect(fromHex("0001feff")).toEqual(b);
    expect(fromHex("xyz")).toBeNull();
    expect(toBase64(b)).toBe("AAH+/w==");
    expect(fromBase64("AAH+/w==")).toEqual(b);
    expect(fromBase64("not base64!")).toBeNull();
  });

  it("only accepts 64 lowercase hex digits as a token", async () => {
    expect(await idForToken("ab")).toBeNull();
    expect(await idForToken("Z".repeat(64))).toBeNull();
    expect(await idForToken("0".repeat(64))).toMatch(/^[0-9a-f]{64}$/);
  });
});

describe("derivation vectors shared with the Swift tests", () => {
  it("derives the same token, id, mail code and inbox key as the app", async () => {
    const d = await derive(KEY);
    const pub = await x25519PublicRaw(await importX25519Private(d.inbox));
    expect({ token: d.token, id: d.id, mail: d.mail, enc: toHex(d.enc), inboxPub: toBase64(pub) }).toMatchSnapshot();
  });
});

describe("AES-GCM", () => {
  it("round-trips with associated data and fails on tampering", async () => {
    const k = crypto.getRandomValues(new Uint8Array(32));
    const box = await aesSeal(k, enc.encode("hello"), enc.encode("aad"));
    expect(dec.decode((await aesOpen(k, box, enc.encode("aad")))!)).toBe("hello");
    expect(await aesOpen(k, box, enc.encode("other"))).toBeNull();
    box[box.length - 1] ^= 1;
    expect(await aesOpen(k, box, enc.encode("aad"))).toBeNull();
    expect(await aesOpen(k, new Uint8Array(10))).toBeNull();
  });

  it("matches a fixed sync-document vector the app can open", async () => {
    const d = await derive(KEY);
    const box = await aesSeal(d.enc, enc.encode('{"v":1}'), enc.encode("contrail-sync-v1"), new Uint8Array(12).fill(7));
    expect(toBase64(box)).toMatchSnapshot();
  });
});

describe("sealing to a device (email inbox)", () => {
  it("round-trips through a random ephemeral key", async () => {
    const devicePriv = crypto.getRandomValues(new Uint8Array(32));
    const pub = await x25519PublicRaw(await importX25519Private(devicePriv));
    const box = await sealToDevice(pub, enc.encode("flights"));
    expect(box.v).toBe(1);
    expect(dec.decode((await openFromServer(devicePriv, box))!)).toBe("flights");
    // Another device's key can't open it.
    expect(await openFromServer(crypto.getRandomValues(new Uint8Array(32)), box)).toBeNull();
  });

  it("matches a fixed vector the app can open", async () => {
    const d = await derive(KEY);
    const pub = await x25519PublicRaw(await importX25519Private(d.inbox));
    const eph = Uint8Array.from({ length: 32 }, (_, i) => 255 - i);
    const box = await sealToDevice(pub, enc.encode('{"v":1,"candidates":[]}'), eph, new Uint8Array(12).fill(9));
    expect(box).toMatchSnapshot();
    expect(dec.decode((await openFromServer(d.inbox, box))!)).toBe('{"v":1,"candidates":[]}');
  });

  it("refuses a malformed public key", async () => {
    await expect(sealToDevice(new Uint8Array(31), enc.encode("x"))).rejects.toThrow();
  });
});

describe("provider key wrapping", () => {
  it("round-trips and is bound to its owner", async () => {
    const w = await wrapSecret("server-secret", "my-api-key-123", "owner-a");
    expect(w).not.toContain("my-api-key");
    expect(await unwrapSecret("server-secret", w, "owner-a")).toBe("my-api-key-123");
    expect(await unwrapSecret("server-secret", w, "owner-b")).toBeNull();
    expect(await unwrapSecret("other-secret", w, "owner-a")).toBeNull();
  });
});
