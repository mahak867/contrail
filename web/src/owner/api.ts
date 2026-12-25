// The owner's requests. The key goes only into the Authorization header, this browser's own cookie stays out of it, and it
// follows no redirect to anywhere else.
import { ApiError, call, sayWhy } from "../early/api";

export interface SignUp { email: string; price: string | null; currency: string | null; joinedAt: number }
export interface SignUps { count: number; answers: { price: string | null; currency: string | null; people: number }[]; people: SignUp[] }
export interface Report { reason: string; note: string | null; createdAt: number }
export interface Author { id: string; displayName: string; suspended: boolean }
export interface HeldPost { id: string; author: Author; caption: string; hasPhoto: boolean; flight: string | null; heldBecause: string | null; createdAt: number; reports: Report[] }
export interface HeldComment { id: string; postId: string; author: Author; text: string; createdAt: number; reports: Report[] }
export interface ReportedAccount { id: string; displayName: string; suspended: boolean; bio: string; hasAvatar: boolean; avatarHeld: boolean; firstReportAt: number; reports: Report[] }
export interface Queue { posts: HeldPost[]; comments: HeldComment[]; accounts: ReportedAccount[]; nextPosts: string | null; nextComments: string | null; nextAccounts: string | null }

/** The two parts a key can open, each with a secret of its own on the server. */
export type Part = "signups" | "reports";
export const SECRET: Record<Part, string> = { signups: "EARLY_LIST_KEY", reports: "MOD_TOKEN" };

function options(key: string, init: RequestInit = {}): RequestInit {
  // Anything else can't be a key, and the browser would refuse to send it.
  if (!/^[\x21-\x7e]+$/.test(key)) throw new ApiError(401, "unauthorized");
  return { ...init, cache: "no-store", credentials: "omit", redirect: "error", headers: { ...init.headers, authorization: `Bearer ${key}` } };
}
const get = async <T>(path: string, key: string): Promise<T> => (await call(path, options(key))) as T;
export const getSignUps = (key: string): Promise<SignUps> => get("/v1/early/list", key);
export const getQueue = (key: string, after = ""): Promise<Queue> => get(`/v1/mod/queue${after && `?${after}`}`, key);
export async function send(path: "review" | "suspend", key: string, body: object): Promise<void> {
  await call(`/v1/mod/${path}`, options(key, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }));
}
/** A queued picture's bytes, held in this page only. Nothing but a photo type is ever turned into something to show. */
export async function getPicture(key: string, of: "post" | "avatar", id: string, small = false): Promise<Blob> {
  const r = await fetch(`/v1/mod/photo?${new URLSearchParams({ [of]: id, ...(small ? { size: "thumb" } : {}) })}`, options(key));
  if (!r.ok) throw new ApiError(r.status, "error", Number(r.headers.get("retry-after")) || 0);
  const type = r.headers.get("content-type") ?? "";
  if (!/^image\/(jpeg|png|webp)$/.test(type)) throw new ApiError(502, "bad_answer");
  return new Blob([await r.arrayBuffer()], { type });
}

/** What came of asking for a part: its data, or why it didn't open. */
export type View<T> = { is: "ready"; data: T } | { is: "refused" } | { is: "missing" } | { is: "failed"; why: string };
export async function look<T>(ask: () => Promise<T>): Promise<View<T>> {
  try { return { is: "ready", data: await ask() }; } catch (e) {
    if (e instanceof ApiError && e.status === 401) return { is: "refused" };
    if (e instanceof ApiError && e.status === 404) return { is: "missing" };
    return { is: "failed", why: sayWhy(e) };
  }
}
const NAME: Record<Part, string> = { signups: "the sign-ups", reports: "the reports" };
/** Why a key opened neither part, or null when it opened one. */
export function whyLocked(views: Record<Part, View<unknown>>): string | null {
  const parts = Object.keys(views) as Part[], all = parts.map((p) => views[p]);
  if (all.some((v) => v.is === "ready")) return null;
  const failed = all.find((v) => v.is === "failed");
  if (failed) return failed.why;
  if (all.every((v) => v.is === "refused")) return "That key isn't right.";
  if (all.every((v) => v.is === "missing")) return `Nothing here is set up on the server yet. Add the secrets ${SECRET.signups} and ${SECRET.reports}, each 32 characters or longer.`;
  const no = parts.find((p) => views[p].is === "refused")!, unset = parts.find((p) => views[p].is === "missing")!;
  return `This key doesn't open ${NAME[no]}, and ${NAME[unset]} aren't set up on the server yet: add the secret ${SECRET[unset]}.`;
}
