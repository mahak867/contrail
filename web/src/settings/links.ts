// Devices on the same feed account (backend/src/links.ts).
import { api, ApiError, claimLink } from "../data/api";
import { loadMe, setMe, type Me } from "../store/account";
import { loadPlan } from "../premium/plan";

/** `kind` is "device" for the account's first device, the only one that may sign others out, and "linked" for the rest. */
export interface Device { id: string; name: string; kind: string; createdAt: number; current: boolean }
export const CODE_LENGTH = 8;
/** "k7qm 3xvd" becomes "K7QM-3XVD" while typing. */
export function tidyCode(raw: string): string {
  const s = raw.toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, CODE_LENGTH);
  return s.length > 4 ? `${s.slice(0, 4)}-${s.slice(4)}` : s;
}
/** "Safari on Mac": a name for this browser in the device list. Nothing more exact than the kind of machine is sent. */
export function browserName(ua = navigator.userAgent, touch = navigator.maxTouchPoints > 1): string {
  const b = /Edg(A|iOS)?\//.test(ua) ? "Edge" : /OPR\//.test(ua) ? "Opera" : /SamsungBrowser/.test(ua) ? "Samsung Internet" : /Firefox|FxiOS/.test(ua) ? "Firefox" : /Chrome|CriOS/.test(ua) ? "Chrome" : /Safari/.test(ua) ? "Safari" : "Browser";
  const os = /iPhone/.test(ua) ? "iPhone" : /iPad/.test(ua) || (/Macintosh/.test(ua) && touch) ? "iPad" : /Android/.test(ua) ? "Android" : /Mac OS X/.test(ua) ? "Mac" : /Windows/.test(ua) ? "Windows" : /CrOS/.test(ua) ? "Chromebook" : /Linux/.test(ua) ? "Linux" : "";
  return os ? `${b} on ${os}` : b;
}
export const makeCode = (): Promise<{ code: string; expiresAt: number }> => api("POST", "/v1/social/links");
export const listDevices = async (): Promise<Device[]> => (await api<{ devices: Device[] }>("GET", "/v1/social/links")).devices;
export const removeDevice = (id: string): Promise<unknown> => api("DELETE", `/v1/social/links/${encodeURIComponent(id)}`);
/** Joins this browser to the account behind `code`, then picks up its plan. */
export async function enterCode(code: string, deleteOld = false): Promise<{ oldLeft: boolean }> {
  const { account, oldDeleted } = await claimLink(code, browserName(), deleteOld);
  setMe({ createdAt: Date.now(), ...account } as Me);
  await Promise.allSettled([loadMe(), loadPlan(true)]);
  return { oldLeft: deleteOld && oldDeleted === false };
}
export function linkProblem(e: unknown): string | null {
  if (!(e instanceof ApiError)) return null;
  switch (e.code) {
    case "link_code_invalid": return "That code didn't work. Codes last 5 minutes and work once, so make a new one on your phone.";
    case "first_device_only": return "Only the first device on this account can sign out the others.";
    case "too_many_devices": return "That account already has 10 devices. Sign one out on your phone first.";
    case "not_found": return "This server can't link devices yet.";
    default: return null;
  }
}
