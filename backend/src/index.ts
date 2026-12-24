// Contrail's optional backend: one Worker on the Cloudflare Workers free plan.
//   fetch     the app's API (encrypted sync, flight-status feed, email inbox, flight feed of photos)
//   scheduled Cron Trigger that checks watched flights and cleans up
//   email     Email Routing hands booking emails sent to trips+<code>@<domain> to this handler

import { handleFetch } from "./api";
import type { Env } from "./env";
import { handleEmail } from "./email";
import { runScheduled } from "./cron";

export default {
  fetch(req: Request, env: Env, ctx?: ExecutionContext): Promise<Response> {
    return handleFetch(req, env, ctx);
  },

  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    // See src/cron.ts for what each ten-minute run does.
    await runScheduled(env, Math.floor(Date.now() / 1000));
  },

  email(message: ForwardableEmailMessage, env: Env): Promise<void> {
    return handleEmail(message, env);
  },
} satisfies ExportedHandler<Env>;
