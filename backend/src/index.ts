// Contrail's optional backend: one Worker on the Cloudflare Workers free plan.
//   fetch     the app's API (encrypted sync, flight-status feed, email inbox, flight feed of photos)
//   scheduled Cron Trigger that checks watched flights and cleans up
//   email     Email Routing hands booking emails sent to trips+<code>@<domain> to this handler

import { handleFetch } from "./api";
import type { Env } from "./env";
import { handleEmail } from "./email";
import { cleanup, pollDue } from "./poller";
import { cleanupSocial } from "./social";
import { refreshTrendingIfDue } from "./ranking";
import { cleanupActivity } from "./activity";

export default {
  fetch(req: Request, env: Env, ctx?: ExecutionContext): Promise<Response> {
    return handleFetch(req, env, ctx);
  },

  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    const now = Math.floor(Date.now() / 1000);
    await pollDue(env, now);
    // The slow-moving clean-ups (rate rows, old sync data) run once an hour; they read whole tables.
    await cleanup(env, now, now % 3600 < 600);
    if (env.FEED_SECRET) await cleanupSocial(env, now);
    if (env.FEED_SECRET) await refreshTrendingIfDue(env, now);
    if (env.FEED_SECRET) await cleanupActivity(env, now);
  },

  email(message: ForwardableEmailMessage, env: Env): Promise<void> {
    return handleEmail(message, env);
  },
} satisfies ExportedHandler<Env>;
