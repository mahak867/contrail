# Put the Contrail helper on Oracle Cloud's Always Free tier

About 30 minutes, once. Everything here stays inside Oracle's **Always Free** resources and Cloudflare's free plan. Nothing in this repository deploys by itself: you run each step.

You need: the Contrail server already deployed with the flight feed on (`../backend/README.md`, "Flight feed"), and a computer with a terminal. On Windows, use **Git Bash** (it comes with Git for Windows and has `ssh`, `tar` and `curl`) or WSL.

## 1. Make an Oracle Cloud account

1. Go to https://www.oracle.com/cloud/free/ and choose **Start for free**.
2. Pick your **home region** carefully: Always Free VMs can only be made there, and it can't be changed later. Choose one near your Cloudflare users (for India, Mumbai or Hyderabad).
3. Oracle asks for a card to check you're a real person. Always Free resources are not charged, and the account stays on the free tier unless you choose **Upgrade to Pay As You Go** yourself. Don't upgrade.

## 2. Make the VM

In the Oracle Cloud console: **☰ > Compute > Instances > Create instance**.

1. **Name:** `contrail-helper`.
2. **Image and shape > Edit:**
   - Image: **Canonical Ubuntu 24.04** (the plain one, not "Minimal").
   - Shape: **Ampere > VM.Standard.A1.Flex**, **1 OCPU and 6 GB memory** is plenty (Always Free allows up to 4 OCPUs and 24 GB in total). Check the **Always Free-eligible** label is shown.
3. **Networking:** keep the defaults (a new virtual cloud network with a public subnet, and **Assign a public IPv4 address**). The helper needs no open ports; the default rules allow only SSH in.
4. **Add SSH keys:** choose **Generate a key pair for me** and **Save private key** (you get a `.key` file), or paste your own public key.
5. **Boot volume:** keep the default (up to 200 GB is free).
6. **Create.** After a minute the instance shows **Running** and its **Public IP address**.

If you see **Out of capacity for shape VM.Standard.A1.Flex**, try another availability domain in the same screen, or try again later; free ARM capacity comes and goes.

Keep the private key safe. On macOS, Linux or Git Bash, make it private: `chmod 600 ~/Downloads/ssh-key-*.key`.

## 3. Check you can log in

```sh
ssh -i ~/Downloads/ssh-key-XXXX.key ubuntu@<public IP>
exit
```

## 4. Give the Worker a jobs key

On your computer, in the repository's `backend/` folder (where you ran the Cloudflare steps):

```sh
openssl rand -hex 32            # copy the output
npx wrangler secret put JOBS_TOKEN    # paste it
```

The Worker starts queueing thumbnails and checks for new posts from now on. (Removing the secret, `npx wrangler secret delete JOBS_TOKEN`, stops that again.)

## 5. Fill in the helper's settings

```sh
cd oracle
cp .env.example .env
```

Open `.env` and set `CONTRAIL_URL` to your Worker's address and `JOBS_TOKEN` to the same value as in step 4. `.env` is never committed.

## 6. Deploy

```sh
./deploy.sh ubuntu@<public IP> ~/Downloads/ssh-key-XXXX.key
```

It checks the Worker accepts the key, copies this folder to the VM, installs Docker from Ubuntu's packages the first time, builds the image on the VM (native ARM64) and starts it. The last lines show the helper's log, starting with `contrail-helper: polling https://...`.

## Day to day

- **Logs:** `ssh -i <key> ubuntu@<ip> 'cd ~/contrail-helper && sudo docker compose logs -f'`
- **Update** after `git pull`: run `./deploy.sh ...` again.
- **Stop:** `ssh -i <key> ubuntu@<ip> 'cd ~/contrail-helper && sudo docker compose down'`. The feed keeps working; jobs wait for up to 3 days.
- **Remove everything:** stop it, then in the console **Terminate** the instance (tick **Permanently delete the attached boot volume**), and `npx wrangler secret delete JOBS_TOKEN`.
- **Security updates:** Ubuntu installs security fixes by itself (unattended-upgrades is on by default). Reboot now and then: `sudo reboot`; Docker starts the helper again.

## Good to know

- **Idle VMs can be reclaimed.** Oracle may reclaim Always Free instances that stay almost idle for a week (very low CPU, network and memory use). The helper is light, so this can happen on a quiet feed; if it does, make a new VM and run `./deploy.sh` again. Nothing is lost: the queue lives in the Worker.
- **What leaves the VM:** only HTTPS calls to your own Worker. The helper keeps no photos; each is processed in memory and dropped.
- **The token is the only key.** Anyone with `JOBS_TOKEN` can take jobs and mark posts for review (never delete them). If it leaks, put a new one in both places (step 4 and `.env`, then `./deploy.sh`).
