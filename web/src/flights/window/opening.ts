// Opening a flight: the Keepsky mark comes in from the row that was pressed, grows into the cabin window (they are the
// same shape) and its face goes up like a shade. About a second; any press or key jumps to the end. Closing on a phone
// runs it backwards, shorter. Everything that moves is a transform or an opacity, so it stays off the main thread
// while the next screen is being built. With reduced motion the page simply changes.
import { go } from "../../app/router";
import markPicture from "./shade.svg";

/** The list pales this far behind the mark, and the flight comes up from the same: neither is ever blank. */
const VEIL = 0.68;
const OUT = "cubic-bezier(0.16, 1, 0.3, 1)", THROUGH = "cubic-bezier(0.65, 0, 0.2, 1)";
let busy: { hurry: () => void } | null = null;

/** Plays a group of animations; `hurry` finishes the current one and every later one at once. */
function player() {
  let fast = false, live: Animation[] = [];
  const kept: Animation[] = [];
  return {
    async run(...list: [Element | null | undefined, Keyframe[], KeyframeAnimationOptions][]) {
      live = list.flatMap(([el, frames, o]) => (el ? [el.animate(frames, { fill: "both", ...o })] : []));
      kept.push(...live);
      if (fast) live.forEach((a) => a.finish());
      await Promise.all(live.map((a) => a.finished.catch(() => undefined)));
    },
    hurry() { fast = true; live.forEach((a) => { try { a.finish(); } catch { /* already over */ } }); },
    done() { kept.forEach((a) => a.cancel()); },
  };
}
const still = () => matchMedia("(prefers-reduced-motion: reduce)").matches || !Element.prototype.animate;
const frame = () => new Promise<void>((r) => { let over = false; const f = () => { if (!over) { over = true; r(); } }; requestAnimationFrame(f); setTimeout(f, 60); });
async function find<T extends Element>(selector: string): Promise<T | null> {
  for (let i = 0; i < 40; i++) { const el = document.querySelector<T>(selector); if (el) return el; await frame(); }
  return null;
}
/** One at a time. A press or key while it plays hurries it, and isn't passed on to what lies under it. */
async function play(work: (p: ReturnType<typeof player>) => Promise<void>): Promise<void> {
  const p = player(), hurry = (e: Event) => { if (e.type === "pointerdown" || !["Tab", "Shift"].includes((e as KeyboardEvent).key)) p.hurry(); };
  busy = p; document.documentElement.toggleAttribute("data-opening", true);
  addEventListener("pointerdown", hurry, true); addEventListener("keydown", hurry, true);
  try { await work(p); } finally { p.done(); removeEventListener("pointerdown", hurry, true); removeEventListener("keydown", hurry, true); busy = null; document.documentElement.removeAttribute("data-opening"); }
}

export async function openFlight(id: string, from?: Element | null): Promise<void> {
  const to = `/flights/${id}`;
  if (busy) return busy.hurry();
  if (still() || location.pathname === to) return go(to);
  await play(async (p) => {
    const panel = document.querySelector(".fl-panel")?.getBoundingClientRect(), box = panel ?? new DOMRect(0, 0, innerWidth, innerHeight), row = from?.getBoundingClientRect();
    const host = document.createElement("div"), scrim = document.createElement("i"), mark = document.createElement("span");
    host.className = "open-host"; host.setAttribute("aria-hidden", "true"); mark.className = "open-mark";
    if (panel) Object.assign(host.style, { inset: "auto", left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px`, borderRadius: "24px", overflow: "hidden" });
    // Drawn large and scaled down, so it stays sharp while it grows.
    const W = 260, H = (W * 830) / 610, small = 92 / W, x = box.width / 2, y = panel ? Math.min(box.height * 0.4, 330) : Math.min(box.height * 0.32, 290);
    Object.assign(mark.style, { width: `${W}px`, height: `${H}px` });
    const face = new Image(); face.src = markPicture; face.alt = ""; mark.append(face);
    host.append(scrim, mark); document.body.append(host);
    const place = (cx: number, cy: number, s: number) => `translate(${cx - (W * s) / 2}px, ${cy - (H * s) / 2}px) scale(${s})`;
    const start = row && !panel ? { x: row.left + row.width / 2, y: row.top + row.height / 2 } : { x, y: y + 40 };
    try {
      await p.run(
        [scrim, [{ opacity: 0 }, { opacity: VEIL }], { duration: 300, delay: 50, easing: "ease-in" }],
        [mark, [{ opacity: 0, transform: place(start.x, Math.max(80, Math.min(box.height - 80, start.y)), small * 0.5) }, { opacity: 1, offset: 0.35 }, { opacity: 1, transform: place(x, y, small) }], { duration: 330, easing: OUT }],
      );
      go(to);
      const page = await find<HTMLElement>(`[data-flight="${CSS.escape(id)}"]`), win = page?.querySelector<HTMLElement>(".win"), unit = win?.querySelector<HTMLElement>('[data-window="main"]'), pane = unit?.querySelector(".win-pane")?.getBoundingClientRect();
      if (!page || !win || !unit || !pane) return;
      win.classList.add("shut");
      const text = page.querySelectorAll("[data-rise]"), at = host.getBoundingClientRect(), s = (W * small) / pane.width;
      const from0 = `translate(${at.left + x - (pane.left + pane.width / 2)}px, ${at.top + y - (pane.top + pane.height / 2)}px) scale(${s})`;
      const grow = p.run(
        [unit, [{ transform: from0 }, { transform: "none" }], { duration: 380, easing: THROUGH }],
        [win.querySelector(".win-wall"), [{ opacity: 1 - VEIL }, { opacity: 1 }], { duration: 300, easing: "ease-out" }],
        ...[...win.querySelectorAll(".win-rim")].map((r): [Element, Keyframe[], KeyframeAnimationOptions] => [r, [{ opacity: 0 }, { opacity: 1 }], { duration: 240, delay: 50, easing: "ease-out" }]),
        ...[...win.querySelectorAll('[data-window="side"]')].map((r): [Element, Keyframe[], KeyframeAnimationOptions] => [r, [{ opacity: 0 }, { opacity: 1 }], { duration: 220, delay: 190 }]),
        ...[...text].map((r, i): [Element, Keyframe[], KeyframeAnimationOptions] => [r, [{ opacity: 1 - VEIL, transform: "translateY(14px)" }, { opacity: 1, transform: "none" }], { duration: 380, delay: i * 50, easing: OUT }]),
      );
      // The mark is now the window's own shade, in the same place and size, so the one that floated here can go.
      host.remove();
      const lift = win.animate([{ opacity: 1 }, { opacity: 1 }], 370); lift.finished.then(() => win.classList.remove("shut"), () => undefined);
      await grow;
      lift.cancel(); win.classList.remove("shut");
    } finally { host.remove(); }
  });
}

/** Back to the list on a phone: shade down, window away, list in. */
export async function closeFlight(): Promise<void> {
  if (busy) return busy.hurry();
  const page = document.querySelector<HTMLElement>("[data-flight]"), win = page?.querySelector<HTMLElement>(".win");
  if (still() || !page || !win) return go("/");
  await play(async (p) => {
    win.classList.add("shutting");
    await p.run([win, [{ opacity: 1 }, { opacity: 1 }], { duration: 190 }]);
    await p.run([win.querySelector('[data-window="main"]'), [{ transform: "none", opacity: 1 }, { transform: "scale(0.42)", opacity: 0 }], { duration: 240, easing: THROUGH }], [page, [{ opacity: 1 }, { opacity: 0 }], { duration: 230, easing: "ease-in" }]);
    go("/");
    const home = await find(".fl-phone");
    await p.run([home, [{ opacity: 0 }, { opacity: 1 }], { duration: 220, easing: "ease-out" }]);
  });
}
/** Fetch the pictures ahead, so the first opening has them. */
export function warmUp(list: string[]): void { const load = () => list.forEach((s) => { const i = new Image(); i.src = s; }); if ("requestIdleCallback" in window) requestIdleCallback(load); else setTimeout(load, 800); }
