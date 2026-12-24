// Every feed request goes through here, so a deleted account or a server without the feed is noticed wherever it shows.
import { api, ApiError } from "../data/api";
import { account, setMe } from "../store/account";

export async function call<T>(method: "GET" | "POST" | "PUT" | "DELETE", path: string, body?: unknown, key?: string): Promise<T> {
  try {
    return await api<T>(method, "/v1/social" + path, body, key ? { "idempotency-key": key } : undefined);
  } catch (e) {
    if (e instanceof ApiError && e.code === "no_account") setMe(null);
    if (e instanceof ApiError && e.code === "social_disabled") account.set({ status: "off" });
    throw e;
  }
}
/** True when a failed write may have reached the server anyway: no answer, or a fault on its side. */
export const mayHaveLanded = (e: unknown): boolean => !(e instanceof ApiError) || e.status === 0 || e.status >= 500 || e.code === "bad_answer" || e.code === "request_in_progress";
/** For writes that carry a key: waits for the first try with the same key when the server is still busy with it. */
export async function callOnce<T>(method: "POST", path: string, body: unknown, key: string): Promise<T> {
  for (let i = 0; ; i++) {
    try { return await call<T>(method, path, body, key); } catch (e) {
      if (i >= 4 || !(e instanceof ApiError) || e.code !== "request_in_progress") throw e;
      await new Promise((r) => setTimeout(r, 1500));
    }
  }
}
