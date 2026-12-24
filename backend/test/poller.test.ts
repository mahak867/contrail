import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { wrapSecret } from "../src/crypto";
import type { Env } from "../src/env";
import { CLAIM_SECONDS, MAX_POLLS_PER_RUN, cleanup, pollDue } from "../src/poller";
import { allow } from "../src/ratelimit";

const NOW = 2_000_000_000;
const H = 3600;

function answer(gate: string) {
  return JSON.stringify([{ number: "UA 841", status: "Expected", departure: { airport: { iata: "SFO" }, gate }, arrival: { airport: { iata: "NRT" } } }]);
}

async function watch(id: string, key: string, dep: number, arr: number) {
  await env.DB.batch([
    env.DB.prepare("INSERT INTO watches (id, fkey, dep, arr) VALUES (?1, ?2, ?3, ?4)").bind(id, key, dep, arr),
    env.DB.prepare("INSERT OR IGNORE INTO statuses (fkey, dep, arr, next_poll) VALUES (?1, ?2, ?3, ?4)").bind(key, dep, arr, NOW),
  ]);
}

beforeEach(async () => {
  await env.DB.batch(["watches", "statuses", "provider_keys", "budgets", "inbox_items", "rate"].map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
});

describe("pollDue", () => {
  it("fetches with the owner's key, caches one copy and schedules the next check", async () => {
    await watch("dev-a", "UA841|2033-05-18", NOW + H, NOW + 10 * H);
    await watch("dev-b", "UA841|2033-05-18", NOW + H, NOW + 10 * H);
    const calls: Array<{ url: string; key: string | null }> = [];
    const e = { ...(env as Env), AERODATABOX_KEY: "owner-key" };
    const report = await pollDue(e, NOW, async (url, init) => {
      calls.push({ url, key: new Headers(init.headers).get("x-rapidapi-key") });
      return new Response(answer("G1"));
    });
    expect(report).toEqual({ checked: 1, changed: 1, skipped: 0, bytes: answer("G1").length });
    expect(calls).toEqual([{ url: "https://aerodatabox.p.rapidapi.com/flights/number/UA841/2033-05-18?withAircraftImage=false&withLocation=true&dateLocalRole=Departure", key: "owner-key" }]);
    const row = await env.DB.prepare("SELECT data, fetched_at, changed_at, next_poll FROM statuses").first<any>();
    expect(row.data).toBe(answer("G1"));
    expect(row.fetched_at).toBe(NOW * 1000);
    expect(row.next_poll).toBe(NOW + 15 * 60);

    // Same answer later: fetched again, but not marked changed.
    await env.DB.prepare("UPDATE statuses SET next_poll = ?1").bind(NOW + 900).run();
    const again = await pollDue(e, NOW + 900, async () => new Response(answer("G1")));
    expect(again.changed).toBe(0);
    const row2 = await env.DB.prepare("SELECT fetched_at, changed_at FROM statuses").first<any>();
    expect(row2.fetched_at).toBe((NOW + 900) * 1000);
    expect(row2.changed_at).toBe(NOW * 1000);
  });

  it("uses a key a watcher shared, and respects the daily budget", async () => {
    await watch("dev-a", "UA841|2033-05-18", NOW + H, NOW + 10 * H);
    await env.DB.prepare("INSERT INTO provider_keys (id, wrapped) VALUES ('dev-a', ?1)").bind(await wrapSecret(env.KEY_WRAP_SECRET!, "shared-key", "dev-a")).run();
    const e = { ...(env as Env), DAILY_POLL_BUDGET: "1" };
    const seen: Array<string | null> = [];
    await pollDue(e, NOW, async (_u, init) => {
      seen.push(new Headers(init.headers).get("x-rapidapi-key"));
      return new Response(answer("G1"));
    });
    expect(seen).toEqual(["shared-key"]);
    await env.DB.prepare("UPDATE statuses SET next_poll = ?1").bind(NOW).run();
    const r = await pollDue(e, NOW + 60, async () => new Response(answer("G2")));
    expect(r).toEqual({ checked: 0, changed: 0, skipped: 1, bytes: 0 });
    expect(await env.DB.prepare("SELECT next_poll FROM statuses").first("next_poll")).toBe(NOW + 60 + H);
  });

  it("skips flights nobody has a key for", async () => {
    await watch("dev-a", "UA841|2033-05-18", NOW + H, NOW + 10 * H);
    const r = await pollDue(env as Env, NOW, async () => { throw new Error("must not fetch"); });
    expect(r.skipped).toBe(1);
  });

  it("does nothing when the server has neither key option", async () => {
    await watch("dev-a", "UA841|2033-05-18", NOW + H, NOW + 10 * H);
    const r = await pollDue({ ...(env as Env), KEY_WRAP_SECRET: undefined }, NOW, async () => { throw new Error("must not fetch"); });
    expect(r).toEqual({ checked: 0, changed: 0, skipped: 0, bytes: 0 });
  });

  it("backs off after a rate-limit answer and caps calls per run", async () => {
    for (let i = 0; i < MAX_POLLS_PER_RUN + 3; i++) await watch("dev-a", `UA${800 + i}|2033-05-18`, NOW + H, NOW + 10 * H);
    let n = 0;
    await pollDue({ ...(env as Env), AERODATABOX_KEY: "k", DAILY_POLL_BUDGET: "100" }, NOW, async () => {
      n++;
      return new Response("slow down", { status: 429 });
    });
    expect(n).toBe(MAX_POLLS_PER_RUN);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM statuses WHERE next_poll = ?1").bind(NOW + 1800).first("n")).toBe(MAX_POLLS_PER_RUN);
  });

  it("drops finished flights", async () => {
    await watch("dev-a", "UA841|2033-05-18", NOW - 12 * H, NOW - 5 * H);
    await pollDue({ ...(env as Env), AERODATABOX_KEY: "k" }, NOW, async () => new Response(answer("G1")));
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM statuses").first("n")).toBe(0);
  });
});

describe("cleanup", () => {
  it("removes old watches, orphan statuses and old inbox items", async () => {
    await watch("dev-a", "OLD1|2033-05-10", NOW - 20 * H, NOW - 10 * H);
    await watch("dev-a", "NEW1|2033-05-20", NOW + H, NOW + 5 * H);
    await env.DB.prepare("INSERT INTO statuses (fkey, dep, arr, next_poll) VALUES ('ORPHAN|2033-05-20', ?1, ?2, ?1)").bind(NOW + H, NOW + 5 * H).run();
    await env.DB.prepare("INSERT INTO inbox_items (item_id, id, received_at, box) VALUES ('x', 'dev-a', ?1, '{}')").bind((NOW - 40 * 86400) * 1000).run();
    await cleanup(env as Env, NOW);
    expect((await env.DB.prepare("SELECT fkey FROM watches").all<any>()).results.map((r) => r.fkey)).toEqual(["NEW1|2033-05-20"]);
    expect((await env.DB.prepare("SELECT fkey FROM statuses").all<any>()).results.map((r) => r.fkey)).toEqual(["NEW1|2033-05-20"]);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM inbox_items").first("n")).toBe(0);
  });

  it("drops rate-limit rows of every window size once they are two days old", async () => {
    await allow(env.DB, "ip:old-minute", 10, 60, NOW - 3 * 86400);
    await allow(env.DB, "inbox:old-hour", 10, 3600, NOW - 3 * 86400);
    await allow(env.DB, "mail:old-day", 10, 86400, NOW - 4 * 86400);
    await allow(env.DB, "ip:fresh", 10, 60, NOW - 60);
    await allow(env.DB, "mail:today", 10, 86400, NOW);
    await cleanup(env as Env, NOW);
    const left = (await env.DB.prepare("SELECT bucket FROM rate WHERE bucket IN ('ip:old-minute','inbox:old-hour','mail:old-day','ip:fresh','mail:today') ORDER BY bucket").all<any>()).results.map((r) => r.bucket);
    expect(left).toEqual(["ip:fresh", "mail:today"]);
  });
});

describe("overlapping runs", () => {
  it("never checks the same flight twice when two runs overlap", async () => {
    await watch("dev-a", "UA841|2033-05-18", NOW + H, NOW + 10 * H);
    await watch("dev-a", "UA842|2033-05-18", NOW + H, NOW + 10 * H);
    const e = { ...(env as Env), AERODATABOX_KEY: "k", DAILY_POLL_BUDGET: "100" };
    const calls: string[] = [];
    let release!: () => void;
    const gate = new Promise<void>((r) => (release = r));
    let firstCall!: () => void;
    const started = new Promise<void>((r) => (firstCall = r));
    // The first run stalls inside its first provider call; the second run starts meanwhile.
    const slow = pollDue(e, NOW, async (url) => {
      calls.push(url);
      firstCall();
      await gate;
      return new Response(answer("G1"));
    });
    await started;
    const second = await pollDue(e, NOW + 30, async (url) => {
      calls.push(url);
      return new Response(answer("G1"));
    });
    release();
    const first = await slow;
    expect(second.checked).toBe(0);
    expect(first.checked).toBe(2);
    expect(calls.length).toBe(2);
    expect(new Set(calls).size).toBe(2);
    // Each flight got its real next check, not the claim.
    const next = (await env.DB.prepare("SELECT next_poll FROM statuses ORDER BY fkey").all<any>()).results.map((r) => r.next_poll);
    expect(next).toEqual([NOW + 15 * 60, NOW + 15 * 60]);
  });

  it("a run that died midway gives its flights back after the claim runs out", async () => {
    await watch("dev-a", "UA841|2033-05-18", NOW + 30 * H, NOW + 40 * H);
    await env.DB.prepare("UPDATE statuses SET next_poll = ?1").bind(NOW + CLAIM_SECONDS).run();
    let n = 0;
    const fetcher = async () => { n++; return new Response(answer("G1")); };
    await pollDue({ ...(env as Env), AERODATABOX_KEY: "k" }, NOW + 60, fetcher);
    expect(n).toBe(0);
    await pollDue({ ...(env as Env), AERODATABOX_KEY: "k" }, NOW + CLAIM_SECONDS, fetcher);
    expect(n).toBe(1);
  });
});
