#!/usr/bin/env bash
# One command to put the Contrail helper on your Oracle Cloud VM (or update it):
#
#   ./deploy.sh ubuntu@<vm public ip> [path to ssh private key]
#
# Runs on your own computer (macOS, Linux, or Git Bash / WSL on Windows). Needs ssh and tar, and a filled-in .env
# next to this script. On the VM it installs Docker from Ubuntu's own packages the first time, copies this folder to
# ~/contrail-helper and starts the helper with Docker Compose. Run it again after `git pull` to update.
set -euo pipefail
cd "$(dirname "$0")"

TARGET="${1:-}"
KEY="${2:-}"
if [[ -z "$TARGET" ]]; then
  echo "usage: ./deploy.sh ubuntu@<vm public ip> [ssh private key]" >&2
  exit 2
fi
if [[ ! -f .env ]]; then
  echo "No .env here. Copy .env.example to .env and fill in CONTRAIL_URL and JOBS_TOKEN first." >&2
  exit 2
fi
# shellcheck disable=SC1091
source .env
if [[ "${CONTRAIL_URL:-}" != https://* || ${#JOBS_TOKEN} -lt 32 ]]; then
  echo ".env needs CONTRAIL_URL (https://...) and a JOBS_TOKEN of at least 32 characters." >&2
  exit 2
fi

SSH=(ssh -o StrictHostKeyChecking=accept-new)
[[ -n "$KEY" ]] && SSH+=(-i "$KEY")

echo "→ Checking the Worker answers (${CONTRAIL_URL})"
if command -v curl >/dev/null; then
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer ${JOBS_TOKEN}" -H 'content-type: application/json' \
    -d '{"max":1,"kinds":[]}' "${CONTRAIL_URL%/}/v1/jobs/claim" || true)
  case "$code" in
    400) echo "  ok: the Worker knows this JOBS_TOKEN" ;;
    401) echo "  the Worker refused JOBS_TOKEN: run 'npx wrangler secret put JOBS_TOKEN' with the same value" >&2; exit 1 ;;
    404) echo "  the Worker has no JOBS_TOKEN or FEED_SECRET yet (see INSTALL.md step 4)" >&2; exit 1 ;;
    *) echo "  couldn't check (HTTP $code); going on" ;;
  esac
fi

echo "→ Copying to ${TARGET}:~/contrail-helper"
tar --exclude node_modules --exclude helper/test -czf - docker-compose.yml .env helper | "${SSH[@]}" "$TARGET" \
  'mkdir -p ~/contrail-helper && tar -xzf - -C ~/contrail-helper && chmod 600 ~/contrail-helper/.env'

echo "→ Installing Docker if needed and starting the helper"
"${SSH[@]}" "$TARGET" 'bash -s' <<'REMOTE'
set -euo pipefail
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  sudo apt-get update -qq
  # Ubuntu 24.04 packages: the Docker engine and the Compose v2 plugin.
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io docker-compose-v2
  sudo systemctl enable --now docker
fi
cd ~/contrail-helper
sudo docker compose up -d --build --remove-orphans
sudo docker image prune -f >/dev/null
sleep 5
sudo docker compose ps
sudo docker compose logs --tail 20 helper
REMOTE

echo "Done. Logs any time: ${SSH[*]} $TARGET 'cd ~/contrail-helper && sudo docker compose logs -f'"
