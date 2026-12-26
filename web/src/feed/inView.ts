// Which post the person is looking at, so the globe beside the feed can turn to its flight, and which route lines have
// drawn themselves already.
import { useEffect, useState, type RefObject } from "react";
import { createStore } from "../store/store";

export const looking = createStore<{ id: string | null }>({ id: null });

/** Tells `looking` while this post crosses the middle of the screen. */
export function useLooking(ref: RefObject<HTMLElement | null>, id: string): void {
  useEffect(() => {
    if (!("IntersectionObserver" in window) || !ref.current || !id) return;
    const o = new IntersectionObserver((e) => { if (e.at(-1)?.isIntersecting) looking.set({ id }); }, { rootMargin: "-45% 0px -54% 0px" });
    o.observe(ref.current);
    return () => o.disconnect();
  }, [ref, id]);
}
const drawn = new Set<string>();
/** "wait" until it is on screen, "draw" the first time, "done" ever after: going back doesn't play it again. */
export function useDrawOnce(ref: RefObject<HTMLElement | null>, id: string | undefined): "wait" | "draw" | "done" {
  const [state, setState] = useState<"wait" | "draw" | "done">(() => (!id || drawn.has(id) || !("IntersectionObserver" in window) ? "done" : "wait"));
  useEffect(() => {
    if (state !== "wait" || !ref.current) return;
    const o = new IntersectionObserver((e) => { if (e.some((x) => x.isIntersecting)) { drawn.add(id!); setState("draw"); } }, { threshold: 0.5 });
    o.observe(ref.current);
    return () => o.disconnect();
  }, [ref, id, state]);
  return state;
}
