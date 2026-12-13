import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { fromBase64, idForToken, importX25519Private, openFromServer, toBase64, x25519PublicRaw } from "../src/crypto";
import { MAX_INBOX_ITEMS, codeFromAddress, handleEmail, messageText, senderAllowed, storeCandidates } from "../src/email";
import type { Env } from "../src/env";

const plainMail = [
  "From: Airline <noreply@airline.example>",
  "To: trips+abcdefgh2345@example.com",
  "Subject: Your trip to Tokyo",
  "MIME-Version: 1.0",
  'Content-Type: multipart/alternative; boundary="b1"',
  "",
  "--b1",
  "Content-Type: text/plain; charset=utf-8",
  "Content-Transfer-Encoding: quoted-printable",
  "",
  "Booking reference: QX7Y2B",
  "Wednesday, 15 January 2030",
  "Flight UA 841 San Francisco (SFO) 11:10 =E2=86=92 Tokyo (NRT) 15:25",
  "--b1",
  "Content-Type: text/html; charset=utf-8",
  "",
  "<p>ignored when there is a text part</p>",
  "--b1--",
  "",
].join("\r\n");

const htmlOnly = [
  "From: a@b.example",
  "To: trips+abcdefgh2345@example.com",
  "Subject: Itinerary",
  "Content-Type: text/html; charset=utf-8",
  "Content-Transfer-Encoding: base64",
  "",
  btoa("<table><tr><td>Flight</td><td>BA 117</td><td>LHR</td><td>JFK</td><td>3 Feb 2030 09:40</td></tr></table>"),
  "",
].join("\r\n");

function fakeMessage(raw: string, to = "trips+abcdefgh2345@example.com", from = "me@home.example") {
  const bytes = new TextEncoder().encode(raw);
  const state: { rejected?: string } = {};
  const message = {
    from,
    to,
    rawSize: bytes.length,
    raw: new ReadableStream({ start(c) { c.enqueue(bytes); c.close(); } }),
    headers: new Headers(),
    setReject(reason: string) { state.rejected = reason; },
    forward: async () => {},
    reply: async () => {},
  };
  return { message: message as unknown as ForwardableEmailMessage, state };
}

async function registerInbox(code: string) {
  const priv = crypto.getRandomValues(new Uint8Array(32));
  const pub = await x25519PublicRaw(await importX25519Private(priv));
  const id = (await idForToken(crypto.getRandomValues(new Uint8Array(32)).reduce((s, b) => s + b.toString(16).padStart(2, "0"), "")))!;
  await env.DB.prepare("INSERT INTO inboxes (code, id, public_key, created_at) VALUES (?1, ?2, ?3, 0)").bind(code, id, toBase64(pub)).run();
  return { priv, id };
}

async function itemsFor(id: string, priv: Uint8Array) {
  const rows = await env.DB.prepare("SELECT box FROM inbox_items WHERE id = ?1 ORDER BY received_at").bind(id).all<{ box: string }>();
  const out = [];
  for (const r of rows.results) out.push(JSON.parse(new TextDecoder().decode((await openFromServer(priv, JSON.parse(r.box)))!)));
  return out;
}

describe("addresses", () => {
  it("reads the code from the plus part", () => {
    expect(codeFromAddress("trips+abcdefgh2345@example.com", "trips", "example.com")).toBe("abcdefgh2345");
    expect(codeFromAddress("Trips+ABCDEFGH2345@Example.com", "trips", "example.com")).toBe("abcdefgh2345");
    expect(codeFromAddress("trips@example.com", "trips", "example.com")).toBeNull();
    expect(codeFromAddress("trips+abcdefgh2345@other.com", "trips", "example.com")).toBeNull();
    expect(codeFromAddress("sales+abcdefgh2345@example.com", "trips", "example.com")).toBeNull();
    expect(codeFromAddress("trips+short@example.com", "trips", "example.com")).toBeNull();
  });

  it("applies the optional sender list", () => {
    expect(senderAllowed("x@y.com", undefined)).toBe(true);
    expect(senderAllowed("x@y.com", "")).toBe(true);
    expect(senderAllowed("X@Y.com", "a@b.com, x@y.com")).toBe(true);
    expect(senderAllowed("z@y.com", "a@b.com, x@y.com")).toBe(false);
  });
});

describe("message text", () => {
  it("prefers the plain part and decodes quoted-printable", async () => {
    const text = await messageText(plainMail);
    expect(text).toContain("UA 841");
    expect(text).toContain("→");
    expect(text).not.toContain("ignored");
  });
  it("falls back to HTML", async () => {
    expect(await messageText(htmlOnly)).toContain("BA 117");
  });
});

describe("handleEmail", () => {
  it("parses, seals and stores the flights for the device", async () => {
    const { priv, id } = await registerInbox("abcdefgh2345");
    const { message, state } = fakeMessage(plainMail);
    await handleEmail(message, env as Env);
    expect(state.rejected).toBeUndefined();
    const [item] = await itemsFor(id, priv);
    expect(item.v).toBe(1);
    expect(item.candidates).toEqual([
      { number: "UA 841", date: "2030-01-15", time: "11:10", arrivalTime: "15:25", from: "SFO", to: "NRT", bookingCode: "QX7Y2B" },
    ]);
    // Nothing in the stored row is readable.
    const raw = await env.DB.prepare("SELECT box FROM inbox_items WHERE id = ?1").bind(id).first<{ box: string }>();
    expect(raw?.box).not.toContain("UA 841");
    expect(raw?.box).not.toContain("QX7Y2B");
  });

  it("reads an HTML-only message", async () => {
    const { priv, id } = await registerInbox("htmlonly2345");
    const { message } = fakeMessage(htmlOnly, "trips+htmlonly2345@example.com");
    await handleEmail(message, env as Env);
    const [item] = await itemsFor(id, priv);
    expect(item.candidates[0]).toMatchObject({ number: "BA 117", from: "LHR", to: "JFK", date: "2030-02-03", time: "09:40" });
  });

  it("stores an empty result so the app can say nothing was found", async () => {
    const { priv, id } = await registerInbox("nothing23456");
    const { message } = fakeMessage("Subject: hi\r\n\r\nJust saying hello", "trips+nothing23456@example.com");
    await handleEmail(message, env as Env);
    expect((await itemsFor(id, priv))[0].candidates).toEqual([]);
  });

  it("rejects unknown addresses, blocked senders, oversized mail and missing setup", async () => {
    let m = fakeMessage(plainMail, "trips+unknown23456@example.com");
    await handleEmail(m.message, env as Env);
    expect(m.state.rejected).toBe("Unknown address");

    await registerInbox("blocked23456");
    m = fakeMessage(plainMail, "trips+blocked23456@example.com", "stranger@spam.example");
    await handleEmail(m.message, { ...(env as Env), ALLOWED_SENDERS: "me@home.example" });
    expect(m.state.rejected).toBe("Sender not allowed");

    m = fakeMessage("x".repeat(2_000_100), "trips+blocked23456@example.com");
    await handleEmail(m.message, env as Env);
    expect(m.state.rejected).toBe("Message too large");

    m = fakeMessage(plainMail);
    await handleEmail(m.message, { ...(env as Env), EMAIL_DOMAIN: "" });
    expect(m.state.rejected).toBe("Email import is not set up");
  });

  it("limits mail per address per day", async () => {
    await registerInbox("flooded23456");
    let last: string | undefined;
    for (let i = 0; i < 27; i++) {
      const m = fakeMessage("Subject: x\r\n\r\nx", "trips+flooded23456@example.com");
      await handleEmail(m.message, env as Env);
      last = m.state.rejected;
    }
    expect(last).toBe("Too many messages today");
  });

  it("keeps only the newest items", async () => {
    const { id, priv } = await registerInbox("keepnewest23");
    const pub = await x25519PublicRaw(await importX25519Private(priv));
    for (let i = 0; i < MAX_INBOX_ITEMS + 3; i++) {
      await storeCandidates(env as Env, id, toBase64(pub), [{ number: `UA ${i + 1}` }], 1000 + i);
    }
    const items = await itemsFor(id, priv);
    expect(items).toHaveLength(MAX_INBOX_ITEMS);
    expect(items[0].candidates[0].number).toBe("UA 4");
    expect(fromBase64(toBase64(pub))).toEqual(pub);
  });
});
