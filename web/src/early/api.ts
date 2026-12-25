export class ApiError extends Error { constructor(public status: number, public code: string, public wait = 0) { super(code); } }

export async function call(path: string, init: RequestInit): Promise<unknown> {
  const r = await fetch(path, { ...init, signal: AbortSignal.timeout(20_000) }), body = (await r.json().catch(() => null)) as { error?: string } | null;
  if (!r.ok) throw new ApiError(r.status, body?.error ?? "error", Number(r.headers.get("retry-after")) || 0);
  return body;
}
export const post = (path: string, body: object) => call(path, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });

export function sayWhy(e: unknown): string {
  if (e instanceof ApiError && e.code === "bad_email") return "That doesn't look like an email address. Check it and try again.";
  if (e instanceof ApiError && e.status === 429) return e.wait > 5400 ? "Too many tries from this network today. Try again tomorrow." : `Too many tries from this network. Try again in ${Math.max(1, Math.ceil(e.wait / 60))} min.`;
  if (e instanceof ApiError) return "Something went wrong on our side. Try again in a minute.";
  return "That didn't go through. Check your connection and try again.";
}
