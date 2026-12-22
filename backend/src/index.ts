// Contrail's optional backend: one Worker on the Cloudflare Workers free plan.
//   fetch     the app's API (encrypted sync, flight-status feed, email inbox, flight feed of photos)
//   scheduled Cron Trigger that checks watched flights and cleans up
//   email     Email Routing hands booking emails sent to trips+<code>@<domain> to this handler

import { handleFetch } from "./api";
import type { Env } from "./env";
import { handleEmail } from "./email";
import { cleanup, pollDue } from "./poller";
import { cleanupSocial } from "./social";

export default {
  fetch(req: Request, env: Env): Promise<Response> {
    return handleFetch(req, env);
  },

  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    const now = Math.floor(Date.now() / 1000);
    await pollDue(env, now);
    await cleanup(env, now);
    if (env.FEED_SECRET) await cleanupSocial(env, now);
  },

  email(message: ForwardableEmailMessage, env: Env): Promise<void> {
    return handleEmail(message, env);
  },
} satisfies ExportedHandler<Env>;
