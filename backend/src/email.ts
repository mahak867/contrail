// Email Worker: Email Routing hands every message for trips+<code>@<domain> to this handler. The message
// is parsed in memory, the flights found are sealed to the device that owns <code>, and the email itself
// is never stored or logged.

import PostalMime from "postal-mime";
import { sealToDevice, fromBase64 } from "./crypto";
import type { Env } from "./env";
import { htmlToText, parseText, type DateOrder, type EmailCandidate } from "./importParser";
import { allow, limits } from "./ratelimit";

/** Mail bigger than this is refused: booking confirmations are far smaller, attachments aside. */
export const MAX_MAIL_BYTES = 2_000_000;
/** Text read from one message. */
const MAX_TEXT = 300_000;
/** Items kept per sync key before the oldest are dropped. */
export const MAX_INBOX_ITEMS = 20;

/** The import code in "trips+abc234def567@example.com", or nil when the address isn't ours. */
export function codeFromAddress(to: string, local: string, domain: string): string | null {
  const m = /^([^@\s]+)@([^@\s]+)$/.exec(to.trim().toLowerCase());
  if (!m || m[2] !== domain.toLowerCase()) return null;
  const [base, code] = m[1].split("+", 2);
  if (base !== local.toLowerCase() || !code || !/^[a-z2-7]{12}$/.test(code)) return null;
  return code;
}

export function senderAllowed(from: string, list: string | undefined): boolean {
  if (!list?.trim()) return true;
  const sender = from.trim().toLowerCase();
  return list.split(",").map((s) => s.trim().toLowerCase()).filter(Boolean).includes(sender);
}

async function readRaw(stream: ReadableStream<Uint8Array>, limit: number): Promise<Uint8Array | null> {
  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel();
      return null;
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

/** Readable text of a message: the plain part, else the HTML part, plus any forwarded message attached whole. */
export async function messageText(raw: Uint8Array | string): Promise<string> {
  const mail = await PostalMime.parse(raw);
  const parts: string[] = [];
  const body = (m: { text?: string; html?: string }) => (m.text?.trim() ? m.text : m.html ? htmlToText(m.html) : "");
  parts.push(body(mail));
  for (const a of mail.attachments ?? []) {
    if (a.mimeType === "message/rfc822" && a.content) {
      const inner = await PostalMime.parse(a.content as ArrayBuffer);
      parts.push(body(inner));
    }
  }
  if (mail.subject) parts.unshift(mail.subject);
  return parts.join("\n").slice(0, MAX_TEXT);
}

export async function candidatesFromMail(raw: Uint8Array | string, now: Date, order: DateOrder): Promise<EmailCandidate[]> {
  return parseText(await messageText(raw), { now, dateOrder: order, limit: 12 });
}

export async function handleEmail(message: ForwardableEmailMessage, env: Env): Promise<void> {
  const domain = env.EMAIL_DOMAIN?.trim();
  if (!domain) return message.setReject("Email import is not set up");
  const code = codeFromAddress(message.to, env.EMAIL_LOCAL?.trim() || "trips", domain);
  if (!code) return message.setReject("Unknown address");
  if (!senderAllowed(message.from, env.ALLOWED_SENDERS)) return message.setReject("Sender not allowed");
  if (message.rawSize > MAX_MAIL_BYTES) return message.setReject("Message too large");
  const now = Math.floor(Date.now() / 1000);
  if (!(await allow(env.DB, `mail:${code}`, limits(env).mailPerDay, 86400, now))) return message.setReject("Too many messages today");
  const inbox = await env.DB.prepare("SELECT id, public_key FROM inboxes WHERE code = ?1").bind(code).first<{ id: string; public_key: string }>();
  if (!inbox) return message.setReject("Unknown address");
  const raw = await readRaw(message.raw, MAX_MAIL_BYTES);
  if (!raw) return message.setReject("Message too large");

  const order: DateOrder = env.DATE_ORDER?.toUpperCase() === "MDY" ? "MDY" : "DMY";
  let candidates: EmailCandidate[] = [];
  try {
    candidates = await candidatesFromMail(raw, new Date(), order);
  } catch {
    candidates = [];
  }
  await storeCandidates(env, inbox.id, inbox.public_key, candidates, Date.now());
}

/** Seals the candidates to the device and keeps at most MAX_INBOX_ITEMS per key. An empty list is stored too, so the app can say "no flights found". */
export async function storeCandidates(env: Env, id: string, publicKey: string, candidates: EmailCandidate[], receivedAt: number): Promise<string> {
  const pub = fromBase64(publicKey);
  if (!pub) throw new Error("bad key");
  const plain = new TextEncoder().encode(JSON.stringify({ v: 1, receivedAt, candidates }));
  const box = await sealToDevice(pub, plain);
  const itemId = crypto.randomUUID();
  await env.DB.batch([
    env.DB.prepare("INSERT INTO inbox_items (item_id, id, received_at, box) VALUES (?1, ?2, ?3, ?4)").bind(itemId, id, receivedAt, JSON.stringify(box)),
    env.DB.prepare(
      "DELETE FROM inbox_items WHERE id = ?1 AND item_id NOT IN (SELECT item_id FROM inbox_items WHERE id = ?1 ORDER BY received_at DESC LIMIT ?2)",
    ).bind(id, MAX_INBOX_ITEMS),
  ]);
  return itemId;
}
