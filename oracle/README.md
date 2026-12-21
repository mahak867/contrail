# Contrail helper (optional)

A small background service for the [Contrail server](../backend/README.md). It runs on a free Oracle Cloud VM and does the work that doesn't fit a Cloudflare Worker's 10 ms of CPU:

- **Feed thumbnails.** Shrinks each new feed photo to a 640-pixel JPEG without metadata, so the feed scrolls fast and uses less data.
- **Post checks.** Looks at each new post for spam patterns (contact details, "DM me", shouting, repetition) and checks the photo decodes. A flagged post is held for you to review in the moderation queue; nothing is ever deleted by the helper.
- **Later:** a good home for flight-track polling and an image classifier (see `helper/src/checks.mjs`).

## How it fits

```
iPhone app ──HTTPS──▶ Cloudflare Worker (backend/) ◀──HTTPS, polls── helper on Oracle VM (this folder)
                       D1 + R2: posts, photos, queue                    thumbnails, checks
```

- **Cloudflare stays the front.** The app only ever talks to the Worker. The helper takes no incoming connections (no open ports); it asks the Worker for work every 20 seconds with its own secret (`JOBS_TOKEN`) and sends results back.
- **The app works when the VM is down.** Jobs wait in the queue (up to 3 days, then they're dropped). Until a thumbnail exists the app shows the full photo, and an unchecked post simply stays up; reports and the word filter in the Worker still work.
- **Without a helper at all,** leave `JOBS_TOKEN` unset on the Worker: no jobs are queued.

## Files

| File | What it is |
| --- | --- |
| `INSTALL.md` | Step-by-step setup on an Oracle Cloud Always Free ARM VM. |
| `deploy.sh` | One command from your computer: copies this folder to the VM, installs Docker the first time, starts the helper. |
| `docker-compose.yml` | The service: read-only container, no ports, no extra privileges, 1 GB memory cap. |
| `.env.example` | `CONTRAIL_URL` and `JOBS_TOKEN`. Copy to `.env`. |
| `helper/` | The Node.js 22 service (`sharp` for images). `npm test` runs its unit tests. |

## Run it on your own computer instead

Any machine with Docker works the same way: fill in `.env`, then `docker compose up -d --build`. With Node 22: `cd helper && npm ci && CONTRAIL_URL=... JOBS_TOKEN=... npm start`.
