// The hidden page on the old address: hands what is saved here to the new address, and to nobody else (shared.ts).
import { ACCOUNT, COPIED, FLIGHTS, NEW_ADDRESS, SYNC_STATE, type Ask, type Given, type SignedOut } from "./shared";

async function account(): Promise<Given["account"]> {
  if ((localStorage.getItem(ACCOUNT) ?? "null") === "null") return "none";
  try {
    const r = await fetch("/v1/social/links", { method: "POST" });
    if (r.ok) return { code: ((await r.json()) as { code: string }).code };
    // 403: the account is gone or suspended. Anything else may work next time, once there is room for a device too.
    return r.status === 403 ? "none" : "failed";
  } catch { return "failed"; }
}

addEventListener("message", (e: MessageEvent<Ask>) => {
  if (e.origin !== NEW_ADDRESS || e.source !== parent || parent === window) return;
  if (e.data?.move === "signed-in") {
    // The new address has its own sign-in to the account now, so this one leaves the list of devices.
    void fetch("/v1/social/links/current", { method: "DELETE", keepalive: true }).then((r) => {
      // 403: it had left already.
      if (r.ok || r.status === 403) parent.postMessage({ move: "signed-out" } satisfies SignedOut, NEW_ADDRESS);
    }, () => undefined);
    return;
  }
  if (e.data?.move !== "ask") return;
  const ask = e.data;
  void (async () => {
    const saved: Given["saved"] = {};
    let given: Given = { move: "given", saved, account: "none" };
    try {
      for (const k of [...COPIED, FLIGHTS, SYNC_STATE]) { const v = localStorage.getItem(k); if (v !== null) saved[k] = v; }
      given = { ...given, account: ask.account ? await account() : "not-asked" };
    } catch { /* storage is switched off, so nothing is saved here */ }
    parent.postMessage(given, NEW_ADDRESS);
  })();
});
