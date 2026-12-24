// A small router on the History API: paths in, one screen out. Keeps scroll position on Back and moves focus to the
// new screen's heading, so a screen reader announces where it is.
import { useEffect, type AnchorHTMLAttributes, type MouseEvent } from "react";
import { createStore, useStore } from "../store/store";
import { PREVIEW } from "./preview";

const route = createStore<{ path: string; search: string; n: number }>({ path: location.pathname, search: location.search, n: 0 });
const scrolls = new Map<string, number>();
const keyOf = () => (history.state as { k?: string } | null)?.k ?? "first";
if ("scrollRestoration" in history) history.scrollRestoration = "manual";

addEventListener("popstate", () => {
  route.set((s) => ({ path: location.pathname, search: location.search, n: s.n + 1 }));
  const y = scrolls.get(keyOf()) ?? 0;
  requestAnimationFrame(() => requestAnimationFrame(() => scrollTo(0, y)));
});
addEventListener("scroll", () => scrolls.set(keyOf(), scrollY), { passive: true });

export function go(to: string, replace = false): void {
  const u = new URL(to, location.href);
  if (u.pathname + u.search === location.pathname + location.search && !u.hash) return;
  history[replace ? "replaceState" : "pushState"]({ k: Math.random().toString(36).slice(2) }, "", u);
  route.set((s) => ({ path: u.pathname, search: u.search, n: s.n + 1 }));
  if (!replace) scrollTo(0, 0);
}
/** Back to the screen before, or to `fallback` when this one was opened straight from a link. */
export function goBack(fallback: string): void { if (route.get().n > 0 && history.state) history.back(); else go(fallback, true); }
export const usePath = (): string => useStore(route, (s) => s.path);
export const useQuery = (): URLSearchParams => new URLSearchParams(useStore(route, (s) => s.search));

/** "/flights/:id" against a path: the named parts, or null. */
export function match(pattern: string, path: string): Record<string, string> | null {
  const a = pattern.split("/"), b = path.replace(/\/$/, "").split("/");
  if (a.length !== Math.max(b.length, 1)) return null;
  const out: Record<string, string> = {};
  for (let i = 0; i < a.length; i++) {
    if (a[i]!.startsWith(":")) { try { out[a[i]!.slice(1)] = decodeURIComponent(b[i]!); } catch { return null; } }
    else if (a[i] !== (b[i] ?? "")) return null;
  }
  return out;
}
export function Link({ to, onClick, ...p }: AnchorHTMLAttributes<HTMLAnchorElement> & { to: string }) {
  const click = (e: MouseEvent<HTMLAnchorElement>) => {
    onClick?.(e);
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault(); go(to);
  };
  return <a {...p} href={to} onClick={click} />;
}
/** The tab's title for a screen, and focus on its heading after moving there from another one. */
export function useScreen(title: string): void {
  const n = useStore(route, (s) => s.n);
  useEffect(() => { document.title = title === "Contrail" ? title : `${title} · Contrail${PREVIEW ? " preview" : ""}`; }, [title]);
  useEffect(() => {
    if (n === 0 || document.querySelector("dialog[open]")) return;
    const h = document.querySelector<HTMLElement>("main h1");
    if (h) { h.tabIndex = -1; h.style.outline = "none"; h.focus({ preventScroll: true }); }
  }, [n]);
}
