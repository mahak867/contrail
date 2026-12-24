// Makes small ECDSA certificate chains and App Store style signed payloads for the plan tests. Only the shape
// src/pay/x509.ts reads.

import { toBase64 } from "../src/crypto";

const cat = (...p: Uint8Array[]): Uint8Array => {
  const out = new Uint8Array(p.reduce((n, x) => n + x.length, 0));
  let at = 0;
  for (const x of p) {
    out.set(x, at);
    at += x.length;
  }
  return out;
};
export function der(tag: number, ...parts: Uint8Array[]): Uint8Array {
  const v = cat(...parts);
  const head = v.length < 128 ? [tag, v.length] : v.length < 256 ? [tag, 0x81, v.length] : [tag, 0x82, v.length >> 8, v.length & 0xff];
  return cat(new Uint8Array(head), v);
}
function oid(text: string): Uint8Array {
  const n = text.split(".").map(Number);
  const out: number[] = [];
  for (const x of [n[0] * 40 + n[1], ...n.slice(2)]) {
    const b = [x & 0x7f];
    for (let y = Math.floor(x / 128); y > 0; y = Math.floor(y / 128)) b.unshift((y & 0x7f) | 0x80);
    out.push(...b);
  }
  return der(0x06, new Uint8Array(out));
}
const text = (s: string) => new TextEncoder().encode(s);
const name = (cn: string) => der(0x30, der(0x31, der(0x30, oid("2.5.4.3"), der(0x0c, text(cn)))));
const utc = (t: number) => der(0x17, text(new Date(t * 1000).toISOString().replace(/^\d\d(\d\d)-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d).*$/, "$1$2$3$4$5$6Z")));

export type Curve = "P-256" | "P-384";
export interface Party {
  cn: string;
  curve: Curve;
  keys: CryptoKeyPair;
  der: Uint8Array;
}
export interface CertOptions {
  curve?: Curve;
  ca?: boolean;
  marks?: string[];
  from?: number;
  to?: number;
  /** The signature is made for the wrong bytes. */
  broken?: boolean;
}

function derSignature(raw: Uint8Array): Uint8Array {
  const half = raw.length / 2;
  const int = (b: Uint8Array) => {
    let i = 0;
    while (i < b.length - 1 && b[i] === 0) i++;
    const v = b.slice(i);
    return der(0x02, v[0] & 0x80 ? cat(new Uint8Array([0]), v) : v);
  };
  return der(0x30, int(raw.slice(0, half)), int(raw.slice(half)));
}

/** A certificate for `cn`, signed by `by` (or by itself). */
export async function certificate(cn: string, by: Party | null, o: CertOptions = {}): Promise<Party> {
  const curve = o.curve ?? "P-256";
  const keys = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: curve }, true, ["sign", "verify"])) as CryptoKeyPair;
  const spki = new Uint8Array((await crypto.subtle.exportKey("spki", keys.publicKey)) as ArrayBuffer);
  const signer = by ?? { cn, curve, keys };
  const [hash, alg] = signer.curve === "P-384" ? ["SHA-384", "1.2.840.10045.4.3.3"] : ["SHA-256", "1.2.840.10045.4.3.2"];
  const algorithm = der(0x30, oid(alg));
  const now = Math.floor(Date.now() / 1000);
  const extensions = [
    ...(o.ca ? [der(0x30, oid("2.5.29.19"), der(0x01, new Uint8Array([0xff])), der(0x04, der(0x30, der(0x01, new Uint8Array([0xff])))))] : []),
    ...(o.marks ?? []).map((m) => der(0x30, oid(m), der(0x04, der(0x05)))),
  ];
  const tbs = der(0x30,
    der(0xa0, der(0x02, new Uint8Array([2]))), der(0x02, new Uint8Array([1])), algorithm, name(signer.cn),
    der(0x30, utc(o.from ?? now - 400 * 86400), utc(o.to ?? now + 400 * 86400)), name(cn), spki,
    ...(extensions.length ? [der(0xa3, der(0x30, ...extensions))] : []));
  const signature = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash }, signer.keys.privateKey, o.broken ? text("other") : tbs));
  return { cn, curve, keys, der: der(0x30, tbs, algorithm, der(0x03, new Uint8Array([0]), derSignature(signature))) };
}

export const LEAF = "1.2.840.113635.100.6.11.1";
export const INTERMEDIATE = "1.2.840.113635.100.6.2.1";

const b64url = (b: Uint8Array) => toBase64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

export async function jws(payload: unknown, chain: Party[], header: Record<string, unknown> = {}): Promise<string> {
  const h = b64url(text(JSON.stringify({ alg: "ES256", x5c: chain.map((c) => toBase64(c.der)), ...header })));
  const body = `${h}.${b64url(text(JSON.stringify(payload)))}`;
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, chain[0].keys.privateKey, text(body)));
  return `${body}.${b64url(sig)}`;
}
