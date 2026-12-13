import { createScheduledController, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import worker from "../src/index";
import type { Env } from "../src/env";

describe("worker entry", () => {
  it("serves the API", async () => {
    const r = await worker.fetch(new Request("https://x.example/v1/info"), env as Env);
    expect(r.status).toBe(200);
  });

  it("runs the cron job without a provider key", async () => {
    await worker.scheduled(createScheduledController({ cron: "*/10 * * * *", scheduledTime: Date.now() }), { ...(env as Env), KEY_WRAP_SECRET: undefined });
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM statuses").first("n")).toBe(0);
  });
});
