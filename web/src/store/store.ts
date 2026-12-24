import { useSyncExternalStore } from "react";

export interface Store<T> {
  get(): T;
  set(next: Partial<T> | ((s: T) => Partial<T>)): void;
  subscribe(fn: () => void): () => void;
}
/** A small observable object; `useStore` re-renders only when the picked value changes. */
export function createStore<T extends object>(initial: T): Store<T> {
  let state = initial;
  const subs = new Set<() => void>();
  return {
    get: () => state,
    set(next) {
      state = { ...state, ...(typeof next === "function" ? next(state) : next) };
      subs.forEach((f) => f());
    },
    subscribe(f) { subs.add(f); return () => subs.delete(f); },
  };
}
/** `pick` must return a stored value (not a new object), or React would re-render for ever. */
export function useStore<T extends object, U>(s: Store<T>, pick: (s: T) => U): U {
  return useSyncExternalStore(s.subscribe, () => pick(s.get()), () => pick(s.get()));
}

/** JSON in localStorage. Private windows and full disks can refuse: the app then works until the tab closes. */
export function readJSON<T>(key: string, fallback: T): T {
  try { const s = localStorage.getItem(key); return s === null ? fallback : (JSON.parse(s) as T); } catch { return fallback; }
}
export function writeJSON(key: string, value: unknown): boolean {
  try { localStorage.setItem(key, JSON.stringify(value)); return true; } catch { return false; }
}
