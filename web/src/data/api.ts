// Requests to the Contrail server for the feed, profiles and the plan. The Worker adds this browser's key from its
// cookie, so nothing here handles a secret.

export class ApiError extends Error {
  constructor(readonly status: number, readonly code: string, readonly retryAfter?: number) { super(code); }
  get offline(): boolean { return this.status === 0; }
}

let session: Promise<void> | null = null;
/** Makes sure this browser has its key before the first request that needs one. */
export function ensureSession(): Promise<void> {
  session ??= raw("POST", "/session").then(() => undefined).catch((e) => { session = null; throw e; });
  return session;
}
export function forgetSession(): void { session = null; }

async function raw<T>(method: string, path: string, body?: unknown, headers: Record<string, string> = {}): Promise<T> {
  const binary = body instanceof Blob;
  let r: Response;
  try {
    r = await fetch(path, { method, headers: { ...(body !== undefined ? { "content-type": binary ? body.type : "application/json" } : {}), ...headers }, body: body === undefined ? undefined : binary ? body : JSON.stringify(body) });
  } catch { throw new ApiError(0, "offline"); }
  const text = await r.text();
  let data: unknown;
  try { data = text ? JSON.parse(text) : {}; } catch { throw new ApiError(r.status, "bad_answer"); }
  if (!r.ok) throw new ApiError(r.status, (data as { error?: string }).error ?? "error", Number(r.headers.get("retry-after")) || undefined);
  return data as T;
}
export async function api<T>(method: "GET" | "POST" | "PUT" | "DELETE", path: string, body?: unknown, headers?: Record<string, string>): Promise<T> {
  await ensureSession();
  return raw<T>(method, path, body, headers);
}
/** Joins this browser to the account that made `code`. `deleteOld` deletes the one it had, only once the code has worked. */
export async function claimLink(code: string, name: string, deleteOld = false): Promise<{ account: { id: string; displayName: string }; oldDeleted?: boolean }> {
  const r = await raw<{ account: { id: string; displayName: string }; oldDeleted?: boolean }>("POST", "/session/link", { code, name, deleteOld });
  session = Promise.resolve();
  return r;
}
export async function endSession(): Promise<void> { await raw("DELETE", "/session"); session = null; }

/** What went wrong, in words a person can act on. */
export function explain(e: unknown): string {
  if (!(e instanceof ApiError)) return "Something went wrong. Try again.";
  switch (e.code) {
    case "offline": return "You're offline. Try again when you're connected.";
    case "rate_limited": case "too_many_uploads": return e.retryAfter && e.retryAfter > 90 ? `That's a lot at once. Try again in ${Math.ceil(e.retryAfter / 60)} minutes.` : "That's a lot at once. Try again in a minute.";
    case "bad_name": return "Names are 2 to 30 letters.";
    case "name_not_allowed": return "That name can't be used. Try another.";
    case "account_suspended": return "This account has been suspended.";
    case "social_disabled": return "The flight feed isn't switched on.";
    case "text_not_allowed": case "links_not_allowed": return "That text can't be posted. Remove links or offensive words.";
    default: return e.status >= 500 ? "Contrail's server had a problem. Try again in a minute." : "That didn't work. Try again.";
  }
}
