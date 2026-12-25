// Which post the person is looking at, so the globe beside the feed can turn to its flight.
import { useEffect, useState, type RefObject } from "react";
import { createStore } from "../store/store";

export const looking = createStore<{ id: string | null }>({ id: null });

/** Follows one post: true once any of it has been on screen, and `looking` while it crosses the middle. */
export function useInView(ref: RefObject<HTMLElement | null>, id: string): boolean {
  const [seen, setSeen] = useState(!("IntersectionObserver" in window));
  useEffect(() => {
    if (!("IntersectionObserver" in window) || !ref.current) return;
    const el = ref.current;
    const first = new IntersectionObserver((e) => { if (e.some((x) => x.isIntersecting)) { setSeen(true); first.disconnect(); } }, { threshold: 0.35 });
    const middle = new IntersectionObserver((e) => { if (e.at(-1)?.isIntersecting) looking.set({ id }); }, { rootMargin: "-45% 0px -54% 0px" });
    first.observe(el); middle.observe(el);
    return () => { first.disconnect(); middle.disconnect(); };
  }, [ref, id]);
  return seen;
}
