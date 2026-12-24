// Push notifications for flight feed activity, through Apple's push service (APNs).
//
// APNs needs the paid Apple Developer Program: a signing key (.p8), its key id, the team id and the app's bundle id.
// Push is off by default. It turns on only with the switch PUSH_ENABLED = "1" and all four secrets set; until then no
// device token is stored, nothing is queued and nothing is sent, so the free setup never touches Apple. The sender
// sits behind a small interface so tests (and another provider later) can swap it.
//
//   PUSH_ENABLED      "1" to turn push on (a [vars] entry); anything else, or unset, keeps it off
//   APNS_KEY_ID       the key's 10-character id
//   APNS_TEAM_ID      the developer team id
//   APNS_PRIVATE_KEY  the .p8 file's contents (PEM, PKCS#8)
//   APNS_TOPIC        the app's bundle id
//   APNS_SANDBOX      "1" to send to the development service (builds run from Xcode)

/** The APNs settings, read by name so the main Env type stays as it is. */
export interface PushEnv {
  PUSH_ENABLED?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_PRIVATE_KEY?: string;
  APNS_TOPIC?: string;
  APNS_SANDBOX?: string;
}

/** One notification. `locKey` and `locArgs` let the app show it in the reader's language; `body` is the fallback. */
export interface PushMessage {
  locKey: string;
  locArgs: string[];
  body: string;
  /** The post to open when the notification is tapped, if any. */
  postId?: string;
  /** Groups notifications about the same thing on the lock screen. */
  threadId?: string;
}

/** What one send did: tokens the service says are gone for good (delete them), and whether to try again later. */
export interface PushResult {
  deadTokens: string[];
  retry: boolean;
}

export interface PushSender {
  readonly enabled: boolean;
  send(tokens: string[], message: PushMessage): Promise<PushResult>;
}

/** Sends nothing. Used whenever the APNs secrets are missing. */
export const noPush: PushSender = {
  enabled: false,
  async send(): Promise<PushResult> {
    return { deadTokens: [], retry: false };
  },
};

function settings(env: object): Required<Omit<PushEnv, "APNS_SANDBOX" | "PUSH_ENABLED">> & { sandbox: boolean } | null {
  const e = env as PushEnv;
  if (e.PUSH_ENABLED?.trim() !== "1") return null;
  const keyId = e.APNS_KEY_ID?.trim(), teamId = e.APNS_TEAM_ID?.trim(), key = e.APNS_PRIVATE_KEY?.trim(), topic = e.APNS_TOPIC?.trim();
  if (!keyId || !teamId || !key || !topic) return null;
  return { APNS_KEY_ID: keyId, APNS_TEAM_ID: teamId, APNS_PRIVATE_KEY: key, APNS_TOPIC: topic, sandbox: e.APNS_SANDBOX?.trim() === "1" };
}

/** True once the switch is on and every APNs secret is set. */
export function pushEnabled(env: object): boolean {
  return settings(env) !== null;
}

/** The sender for this Worker: APNs when configured, otherwise one that sends nothing. */
export function pushSender(env: object, fetcher: typeof fetch = fetch): PushSender {
  const s = settings(env);
  return s ? new ApnsSender(s.APNS_KEY_ID, s.APNS_TEAM_ID, s.APNS_PRIVATE_KEY, s.APNS_TOPIC, s.sandbox, fetcher) : noPush;
}

// MARK: APNs

function base64url(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemBody(pem: string): Uint8Array {
  const b64 = pem.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** Apple accepts a provider token for up to an hour; a new one is made after 50 minutes. */
const TOKEN_SECONDS = 50 * 60;
let cachedToken: { key: string; jwt: string; iat: number } | null = null;

/**
 * The ES256 provider token APNs expects. WebCrypto's ECDSA signature is already the raw r||s form a JWT uses.
 * Exported for the tests.
 */
export async function providerToken(keyId: string, teamId: string, pem: string, now: number): Promise<string> {
  const cacheKey = `${keyId}:${teamId}`;
  if (cachedToken && cachedToken.key === cacheKey && now - cachedToken.iat < TOKEN_SECONDS) return cachedToken.jwt;
  const key = await crypto.subtle.importKey("pkcs8", pemBody(pem), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const enc = new TextEncoder();
  const head = base64url(enc.encode(JSON.stringify({ alg: "ES256", kid: keyId })));
  const claims = base64url(enc.encode(JSON.stringify({ iss: teamId, iat: now })));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, enc.encode(`${head}.${claims}`)));
  const jwt = `${head}.${claims}.${base64url(sig)}`;
  cachedToken = { key: cacheKey, jwt, iat: now };
  return jwt;
}

/** The JSON body APNs gets for one message. Exported for the tests. */
export function apnsPayload(m: PushMessage): Record<string, unknown> {
  const aps: Record<string, unknown> = {
    alert: { "loc-key": m.locKey, "loc-args": m.locArgs, body: m.body },
    sound: "default",
  };
  if (m.threadId) aps["thread-id"] = m.threadId;
  return m.postId ? { aps, postId: m.postId } : { aps };
}

class ApnsSender implements PushSender {
  readonly enabled = true;
  constructor(
    private keyId: string,
    private teamId: string,
    private pem: string,
    private topic: string,
    private sandbox: boolean,
    private fetcher: typeof fetch,
  ) {}

  async send(tokens: string[], message: PushMessage): Promise<PushResult> {
    const out: PushResult = { deadTokens: [], retry: false };
    if (tokens.length === 0) return out;
    const jwt = await providerToken(this.keyId, this.teamId, this.pem, Math.floor(Date.now() / 1000));
    const host = this.sandbox ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";
    const body = JSON.stringify(apnsPayload(message));
    let delivered = 0, failed = 0;
    for (const token of tokens) {
      try {
        const r = await this.fetcher(`${host}/3/device/${token}`, {
          method: "POST",
          headers: {
            authorization: `bearer ${jwt}`,
            "apns-topic": this.topic,
            "apns-push-type": "alert",
            "apns-priority": "10",
            "content-type": "application/json",
          },
          body,
          signal: AbortSignal.timeout(5000),
        });
        if (r.status === 200) {
          delivered++;
          continue;
        }
        const reason = ((await r.json().catch(() => ({}))) as { reason?: string }).reason ?? "";
        // 410: the app was removed or turned notifications off. A bad token never works either.
        if (r.status === 410 || reason === "BadDeviceToken" || reason === "Unregistered" || reason === "DeviceTokenNotForTopic") {
          out.deadTokens.push(token);
        } else if (r.status === 429 || r.status >= 500) {
          failed++;
        }
      } catch {
        failed++;
      }
    }
    // Try again later only when no device got it, so nobody is told twice.
    out.retry = failed > 0 && delivered === 0;
    return out;
  }
}
