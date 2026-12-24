// Just enough X.509 to check the certificate chain Apple puts in a signed transaction, with WebCrypto and no library.
// Strict on purpose: anything that isn't the plain ECDSA shape Apple uses is refused.

import { toHex, sha256 } from "../crypto";

interface Tlv {
  tag: number;
  /** The whole element, header included. */
  raw: Uint8Array;
  value: Uint8Array;
}

/** Reads one DER element at `at`. Only definite, minimal lengths up to 64 KB. */
function read(buf: Uint8Array, at: number): { tlv: Tlv; next: number } {
  if (at + 2 > buf.length) throw new Error("der");
  const tag = buf[at];
  // Multi-byte tags never appear in these certificates.
  if ((tag & 0x1f) === 0x1f) throw new Error("der");
  let len = buf[at + 1];
  let head = 2;
  if (len === 0x81) {
    len = buf[at + 2];
    head = 3;
    if (len === undefined || len < 0x80) throw new Error("der");
  } else if (len === 0x82) {
    if (at + 4 > buf.length) throw new Error("der");
    len = (buf[at + 2] << 8) | buf[at + 3];
    head = 4;
    if (len < 0x100) throw new Error("der");
  } else if (len >= 0x80) throw new Error("der");
  const end = at + head + len;
  if (end > buf.length) throw new Error("der");
  return { tlv: { tag, raw: buf.subarray(at, end), value: buf.subarray(at + head, end) }, next: end };
}

function children(value: Uint8Array): Tlv[] {
  const out: Tlv[] = [];
  let at = 0;
  while (at < value.length) {
    const { tlv, next } = read(value, at);
    out.push(tlv);
    at = next;
  }
  return out;
}

function one(buf: Uint8Array, tag: number): Tlv {
  const { tlv, next } = read(buf, 0);
  if (next !== buf.length || tlv.tag !== tag) throw new Error("der");
  return tlv;
}

function expect(t: Tlv | undefined, tag: number): Tlv {
  if (!t || t.tag !== tag) throw new Error("der");
  return t;
}

function oid(value: Uint8Array): string {
  const parts: number[] = [];
  let n = 0;
  for (let i = 0; i < value.length; i++) {
    n = n * 128 + (value[i] & 0x7f);
    if (n > Number.MAX_SAFE_INTEGER / 128) throw new Error("der");
    if (!(value[i] & 0x80)) {
      if (parts.length === 0) {
        const first = Math.min(2, Math.floor(n / 40));
        parts.push(first, n - first * 40);
      } else parts.push(n);
      n = 0;
    }
  }
  return parts.join(".");
}

/** UTCTime or GeneralizedTime, to unix seconds. */
function time(t: Tlv): number {
  const s = new TextDecoder().decode(t.value);
  let m: RegExpExecArray | null;
  if (t.tag === 0x17 && (m = /^(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)Z$/.exec(s))) {
    const yy = Number(m[1]);
    return Date.UTC(yy < 50 ? 2000 + yy : 1900 + yy, Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]), Number(m[6])) / 1000;
  }
  if (t.tag === 0x18 && (m = /^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)Z$/.exec(s))) {
    return Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]), Number(m[6])) / 1000;
  }
  throw new Error("der");
}

const EC_KEY = "1.2.840.10045.2.1";
const CURVES: Record<string, { name: "P-256" | "P-384"; size: number }> = {
  "1.2.840.10045.3.1.7": { name: "P-256", size: 32 },
  "1.3.132.0.34": { name: "P-384", size: 48 },
};
const HASHES: Record<string, string> = {
  "1.2.840.10045.4.3.2": "SHA-256",
  "1.2.840.10045.4.3.3": "SHA-384",
  "1.2.840.10045.4.3.4": "SHA-512",
};
const BASIC_CONSTRAINTS = "2.5.29.19";

export interface Certificate {
  raw: Uint8Array;
  tbs: Uint8Array;
  hash: string;
  signature: Uint8Array;
  issuer: Uint8Array;
  subject: Uint8Array;
  notBefore: number;
  notAfter: number;
  spki: Uint8Array;
  curve: { name: "P-256" | "P-384"; size: number };
  extensions: Set<string>;
  isCA: boolean;
}

/** Parses one certificate; throws on anything unexpected. */
export function parseCertificate(raw: Uint8Array): Certificate {
  const [tbsT, algT, sigT, ...rest] = children(one(raw, 0x30).value);
  if (rest.length) throw new Error("der");
  const alg = oid(expect(children(expect(algT, 0x30).value)[0], 0x06).value);
  const hash = HASHES[alg];
  if (!hash) throw new Error("algorithm");
  const sig = expect(sigT, 0x03).value;
  if (sig[0] !== 0) throw new Error("der");

  const f = children(expect(tbsT, 0x30).value);
  // [0] version, serial, signature algorithm, issuer, validity, subject, public key, then optional fields. Version 3 only.
  expect(f[0], 0xa0);
  expect(f[1], 0x02);
  if (oid(expect(children(expect(f[2], 0x30).value)[0], 0x06).value) !== alg) throw new Error("algorithm");
  const issuer = expect(f[3], 0x30).raw;
  const validity = children(expect(f[4], 0x30).value);
  if (validity.length !== 2) throw new Error("der");
  const subject = expect(f[5], 0x30).raw;
  const spki = expect(f[6], 0x30);
  const keyAlg = children(expect(children(spki.value)[0], 0x30).value);
  if (oid(expect(keyAlg[0], 0x06).value) !== EC_KEY) throw new Error("algorithm");
  const curve = CURVES[oid(expect(keyAlg[1], 0x06).value)];
  if (!curve) throw new Error("algorithm");

  const extensions = new Set<string>();
  let isCA = false;
  const extT = f.slice(7).find((t) => t.tag === 0xa3);
  if (extT) {
    for (const e of children(one(extT.value, 0x30).value)) {
      const parts = children(expect(e, 0x30).value);
      const id = oid(expect(parts[0], 0x06).value);
      if (extensions.has(id)) throw new Error("der");
      extensions.add(id);
      if (id === BASIC_CONSTRAINTS) {
        const inner = children(one(expect(parts[parts.length - 1], 0x04).value, 0x30).value);
        isCA = inner[0]?.tag === 0x01 && inner[0].value.length === 1 && inner[0].value[0] !== 0;
      }
    }
  }
  return {
    raw, tbs: tbsT.raw, hash, signature: sig.subarray(1), issuer, subject, notBefore: time(validity[0]), notAfter: time(validity[1]),
    spki: spki.raw, curve, extensions, isCA,
  };
}

/** A DER ECDSA signature (SEQUENCE of two INTEGERs) as the fixed-width r || s WebCrypto takes. */
export function rawSignature(der: Uint8Array, size: number): Uint8Array {
  const parts = children(one(der, 0x30).value);
  if (parts.length !== 2) throw new Error("der");
  const out = new Uint8Array(size * 2);
  parts.forEach((p, i) => {
    let v = expect(p, 0x02).value;
    while (v.length > 1 && v[0] === 0) v = v.subarray(1);
    if (v.length === 0 || v.length > size) throw new Error("der");
    out.set(v, size * (i + 1) - v.length);
  });
  return out;
}

export function publicKey(c: Certificate): Promise<CryptoKey> {
  return crypto.subtle.importKey("spki", c.spki, { name: "ECDSA", namedCurve: c.curve.name }, false, ["verify"]);
}

/** True when `issuer` signed `cert` and is allowed to. */
export async function signedBy(cert: Certificate, issuer: Certificate): Promise<boolean> {
  if (!issuer.isCA || toHex(cert.issuer) !== toHex(issuer.subject)) return false;
  return crypto.subtle.verify({ name: "ECDSA", hash: cert.hash }, await publicKey(issuer), rawSignature(cert.signature, issuer.curve.size), cert.tbs);
}

export async function fingerprint(c: Certificate): Promise<string> {
  return toHex(await sha256(c.raw));
}
