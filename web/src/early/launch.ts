// Scrolls the launch page's scenes. Native scrolling throughout: each scene is a tall section whose content sticks to
// the screen, and this turns how far you are through it into one number, --p, that the styles and the canvas use.
// Without motion (the system's setting, the page's own switch, or no script) every scene is an ordinary section.
import "./launch.css";
import { follow, LEG_COUNT, totals, World, type Shot } from "./world";

const $ = <T extends Element = HTMLElement>(id: string) => document.getElementById(id) as unknown as T;
const root = document.documentElement, clamp = (x: number, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, x)), mix = (a: number, b: number, t: number) => a + (b - a) * t;
interface Scene { name: string; el: HTMLElement; pin: HTMLElement; top: number; span: number; p: number; flat: boolean }
const scenes: Scene[] = [...document.querySelectorAll<HTMLElement>("[data-scene]")].map((el) => ({ name: el.dataset.scene!, el, pin: el.querySelector<HTMLElement>(".pin")!, top: 0, span: 1, p: -1, flat: false }));
const scene = (n: string) => scenes.find((s) => s.name === n)!;
const calm = [...document.querySelectorAll<HTMLElement>(".calm, .s-aisle")];
const world = new World($<HTMLCanvasElement>("world"));
const dawn = document.querySelector<HTMLElement>(".sky.dawn")!, bar = document.querySelector<HTMLElement>(".bar")!;

const quiet = matchMedia("(prefers-reduced-motion: reduce)");
const KEY = "contrail.launch.motion";
let off = false;
try { off = localStorage.getItem(KEY) === "off"; } catch { /* storage is blocked: motion stays on */ }
const moving = () => !off && !quiet.matches;

// --- What each scene does with its progress ---------------------------------------------------------------------------
const pane = document.querySelector<HTMLElement>(".pane")!, wall = document.querySelector<HTMLElement>(".wall")!, view = document.querySelector<HTMLElement>(".outside img")!, pitch = document.querySelector<HTMLElement>(".pitch")!;
let box = { x: 0, y: 0, fit: 1, cover: 1 };
function throughTheWindow(p: number): void {
  // The wall rushes past. The view, far away, grows more slowly, but never less than the opening shows; then, with the
  // wall gone, it settles in the middle of the screen.
  const z = clamp((p - 0.06) / 0.58), e = z * z * (3 - 2 * z), near = Math.exp(e * 2.5), r = clamp((p - 0.62) / 0.2), rest = r * r * (3 - 2 * r);
  const grown = Math.min(box.cover, Math.max(Math.exp(mix(Math.log(box.fit), Math.log(box.cover), e)), box.fit * near * 0.95)), s = mix(grown, 1, rest);
  wall.style.transform = `scale(${near.toFixed(4)})`; wall.style.opacity = String(clamp((0.98 - z) / 0.16)); wall.style.visibility = z >= 0.98 ? "hidden" : "visible";
  pitch.classList.toggle("gone", p > 0.15);
  view.style.transform = `translate(-50%, -50%) translate(${(box.x * (1 - rest)).toFixed(1)}px, ${(box.y * (1 - rest)).toFixed(1)}px) scale(${s.toFixed(4)})`;
}

const steps = [...$("steps").children] as HTMLElement[], arc = $<SVGPathElement>("arc"), arcPlane = $<SVGGElement>("arc-plane"), arcLength = arc.getTotalLength();
let step = -1;
const clock = (secs: number) => `${Math.floor(secs / 3600)}:${String(Math.floor(secs / 60) % 60).padStart(2, "0")}:${String(Math.floor(secs) % 60).padStart(2, "0")}`;
function gateToGate(p: number): void {
  const n = Math.min(steps.length - 1, Math.floor(clamp((p - 0.04) / 0.92) * steps.length)), t = clamp((p - 0.36) / 0.42);
  arc.style.strokeDashoffset = String(1 - t);
  const a = arc.getPointAtLength(arcLength * t), b = arc.getPointAtLength(arcLength * Math.min(1, t + 0.01)), c = t > 0.99 ? arc.getPointAtLength(arcLength * 0.99) : a;
  arcPlane.setAttribute("transform", `translate(${a.x.toFixed(1)} ${a.y.toFixed(1)}) rotate(${((Math.atan2(b.y - c.y, b.x - c.x) * 180) / Math.PI + 90).toFixed(1)})`);
  if (n === 3 || n === 2) $("count-down").textContent = clock(mix(25_701, 705, clamp((p - 0.36) / 0.32)));
  if (n === step) return;
  step = n;
  steps.forEach((s, i) => { s.classList.toggle("on", i === n); s.classList.toggle("done", i < n); });
  const d = steps[n]!.dataset;
  $("status").textContent = d.status!; $("status").dataset.step = String(n); $("count-word").textContent = d.label!;
  if (n !== 3 && n !== 2) $("count-down").textContent = d.value!;
  const gate = n === 0 ? ["2", "–"] : n < 4 ? ["2", "B22"] : ["8", "14"], tile = $("gate-tile");
  if ($("gate-no").textContent !== gate[1]) { tile.querySelector("b")!.textContent = gate[0]!; $("gate-no").textContent = gate[1]!; tile.classList.remove("flip"); void tile.offsetWidth; tile.classList.add("flip"); }
}

function logbook(p: number): void {
  const t = totals(trip(p));
  $("t-flights").textContent = String(t.flights); $("t-km").textContent = t.km.toLocaleString("en"); $("t-airports").textContent = String(t.airports); $("t-countries").textContent = String(t.countries);
}
const trip = (p: number) => clamp((p - 0.05) / 0.87);

const planes = [...document.querySelectorAll<SVGGElement>(".ac")].map((g) => ({ g, from: g.dataset.from!.split(",").map(Number), to: g.dataset.to!.split(",").map(Number) }));
function sky(p: number): void { planes.forEach(({ g, from, to }) => g.setAttribute("transform", `translate(${mix(from[0]!, to[0]!, p).toFixed(1)} ${mix(from[1]!, to[1]!, p).toFixed(1)})`)); }

const track = $("windows");
let along = 0;
function aisle(p: number): void { track.style.transform = `translate3d(${(-along * clamp((p - 0.05) / 0.9)).toFixed(1)}px, 0, 0)`; }

const screens = [...$("screens").children] as HTMLElement[], feats = [...$("feats").children] as HTMLElement[];
let feat = -1;
function pocket(p: number): void {
  const n = Math.min(feats.length - 1, Math.floor(clamp((p - 0.03) / 0.94) * feats.length));
  if (n === feat) return;
  feat = n;
  feats.forEach((f, i) => { f.classList.toggle("on", i === n); f.querySelector("button")!.setAttribute("aria-current", String(i === n)); });
  screens.forEach((s, i) => { s.classList.toggle("on", i === n); s.classList.toggle("past", i < n); });
}
const act: Record<string, (p: number) => void> = { window: throughTheWindow, gate: gateToGate, logbook, sky, aisle, pocket };

// --- The camera -------------------------------------------------------------------------------------------------------
type Key = Shot & { y: number };
let keys: Key[] = [], vh = 1;
function plan(w: number, h: number): void {
  const big = Math.max(w, h), wide = w >= 940, k = wide ? Math.min(w * 0.25, h * 0.38) : Math.min(w * 0.42, h * (h < 760 ? 0.195 : 0.23)), home = follow(0);
  const base: Shot = { lat: 47, lon: -4, k: big * 2.1, top: 0.66, cx: 0.5, dawn: 1, stars: 0.35, routes: 0, runway: 0 };
  const key = (name: string, p: number, s: Partial<Shot>): Key => { const c = scene(name); return { ...base, ...s, y: c.top + c.span * p }; };
  const globe: Partial<Shot> = { ...home, k, top: ((wide ? 0.53 : h < 760 ? 0.545 : 0.52) * h - k) / h, cx: wide ? 0.72 : 0.5, dawn: 0, stars: 1 };
  keys = [
    key("window", 0, {}), key("window", 1, {}),
    key("gate", 0, { lat: 49, lon: 2, top: 0.68 }), key("gate", 0.5, { lat: 52, lon: -38, k: big * 1.7, top: 0.74, dawn: 0.75, stars: 0.6 }), key("gate", 1, { lat: 42, lon: -72, k: big * 1.3, top: 0.8, dawn: 0.35, stars: 0.9 }),
    key("logbook", 0, { ...globe, routes: 1 }), key("logbook", 0.93, { ...globe, routes: 1 }), key("logbook", 1, { ...globe, routes: 1 }),
    key("sky", 0, { ...globe, routes: 0, k: k * 1.3, top: 1.15 }), key("sky", 1, { ...globe, routes: 0, k: k * 1.3, top: 1.2 }),
    key("ways", 0, { lat: 18, lon: 60, k: big * 1.8, top: 0.98, dawn: 0, stars: 1 }), key("ways", 1, { lat: 22, lon: 84, k: big * 1.8, top: 0.94, dawn: 0.25, stars: 0.9 }),
    key("landing", 0, { top: 1.2, dawn: 0, stars: 1, runway: 0 }), key("landing", 0.9, { top: 1.2, dawn: 0.6, stars: 0.4, runway: 1 }), key("landing", 1, { top: 1.2, dawn: 0.6, stars: 0.4, runway: 1 }),
  ];
}
function shot(y: number): Shot {
  let i = keys.findIndex((k) => k.y > y); if (i < 0) i = keys.length;
  const a = keys[Math.max(0, i - 1)]!, b = keys[Math.min(keys.length - 1, i)]!, r = b.y > a.y ? clamp((y - a.y) / (b.y - a.y)) : 0, t = r * r * (3 - 2 * r), turn = ((b.lon - a.lon + 540) % 360) - 180;
  const s: Shot = { lat: mix(a.lat, b.lat, t), lon: a.lon + turn * t, k: Math.exp(mix(Math.log(a.k), Math.log(b.k), t)), top: mix(a.top, b.top, t), cx: mix(a.cx, b.cx, t), dawn: mix(a.dawn, b.dawn, t), stars: mix(a.stars, b.stars, t), routes: mix(a.routes, b.routes, t), runway: mix(a.runway, b.runway, r) };
  const l = scene("logbook"), p = (y - l.top) / l.span;
  return p > 0 && p < 1 ? { ...s, ...follow(trip(p)) } : s;
}

// --- The loop ---------------------------------------------------------------------------------------------------------
let y = scrollY, last = 0, asked = 0, drawn = "", slow = 0, busy = 0;
/** Frame times while something moved, for the smoothness check in e2e/launch.spec.ts. */
const frames: number[] = [];
function frame(now: number): void {
  asked = 0;
  if (!moving()) return;
  const gap = last ? now - last : 16.7, dt = Math.min(gap, 250), away = scrollY - y;
  last = now;
  // Glides the last few pixels, so a mouse wheel's steps don't show. The scrolling itself is never touched.
  y = Math.abs(away) < 0.4 || Math.abs(away) > vh * 2.5 ? scrollY : y + away * (1 - Math.exp(-dt / 70));
  for (const s of scenes) {
    if (s.flat) continue;
    const p = clamp((y - s.top) / s.span);
    if (p === s.p) continue;
    s.p = p; s.pin.style.setProperty("--p", p.toFixed(4)); act[s.name]?.(p);
  }
  bar.style.setProperty("--far", clamp(y / Math.max(1, root.scrollHeight - vh)).toFixed(4));
  const hidden = calm.some((c) => { const r = c.getBoundingClientRect(); return r.top <= 0 && r.bottom >= vh; });
  if (!hidden) {
    const v = shot(y), l = scene("logbook"), t = trip(clamp((y - l.top) / l.span)), mark = `${y.toFixed(1)}`;
    if (mark !== drawn) { drawn = mark; world.draw(v, t); dawn.style.opacity = v.dawn.toFixed(3); }
  }
  if (gap < 250) { frames.push(gap); if (frames.length > 2000) frames.shift(); slow = mix(slow, gap, 0.08); if (++busy > 30 && slow > 24) { busy = 0; slow = 16; world.ease(); drawn = ""; ask(); } }
  if (y !== scrollY) ask(); else last = 0;
}
function ask(): void {
  if (asked) return;
  const mine = asked = requestAnimationFrame(frame);
  // Safari's engine can drop a frame asked for while the page is still loading; without this the scenes would wait for it for good.
  setTimeout(() => { if (asked === mine) { cancelAnimationFrame(mine); frame(performance.now()); } }, 400);
}

const main = document.querySelector("main")!;
let tall = 0, later: ReturnType<typeof setTimeout> | undefined;
/** Works out where everything is. A scene whose words don't fit the screen (large text, a phone on its side) stops sticking. */
function measure(): void {
  const on = moving();
  root.classList.toggle("moving", on);
  for (const s of scenes) { s.flat = false; s.el.classList.remove("flat"); }
  vh = innerHeight;
  if (on) for (const s of scenes) {
    s.flat = [...s.pin.querySelectorAll<HTMLElement>(".wrap")].some((e) => e.scrollHeight > Math.max(e.clientHeight, 1) + 6 || e.offsetTop + e.offsetHeight > s.pin.clientHeight + 6);
    s.el.classList.toggle("flat", s.flat);
  }
  for (const s of scenes) { s.top = s.el.getBoundingClientRect().top + scrollY; s.span = Math.max(1, s.el.offsetHeight - vh); s.p = -1; }
  const live = on && !scene("window").flat, r = pane.offsetParent ? { w: pane.offsetWidth, h: pane.offsetHeight, x: pane.offsetLeft, y: pane.offsetTop } : null;
  if (live && r) {
    const W = wall.offsetWidth, H = wall.offsetHeight, x = r.x, z = r.y; // offsets ignore the -50% that centres it
    const dx = x - W / 2, dy = z - H / 2;
    // `fit` fills the window; `cover` fills the whole screen from where the window is.
    box = { x: dx, y: dy, fit: 1.12 * Math.max(r.h / view.offsetHeight, r.w / view.offsetWidth), cover: 1.01 * Math.max((W + 2 * Math.abs(dx)) / view.offsetWidth, (H + 2 * Math.abs(dy)) / view.offsetHeight) };
    wall.style.transformOrigin = `${x}px ${z}px`;
    throughTheWindow(clamp((scrollY - scene("window").top) / scene("window").span)); // right from the first paint
  } else { wall.removeAttribute("style"); view.style.transform = ""; pitch.classList.remove("gone"); }
  const slide = on && !scene("aisle").flat;
  track.tabIndex = slide ? -1 : 0; if (slide) track.scrollLeft = 0; else track.style.transform = "";
  along = Math.max(0, track.scrollWidth - innerWidth);
  if (!on || scene("gate").flat) { step = -1; gateToGate(0.55); steps.forEach((s) => s.classList.remove("on", "done")); }
  if (!on || scene("logbook").flat) logbook(1);
  if (!on || scene("sky").flat) sky(0.5);
  if (!on || scene("pocket").flat) { feat = -1; pocket(0); }
  tall = main.offsetHeight;
  world.size(); plan(innerWidth, vh); drawn = ""; y = scrollY; last = 0;
  if (on) ask(); else { const h = keys.find((k) => k.routes === 1)!; world.draw({ ...h, cx: innerWidth >= 940 ? 0.74 : 0.5 }, 1); dawn.style.opacity = "0"; }
}

let width = innerWidth, height = innerHeight;
const soon = () => { clearTimeout(later); later = setTimeout(measure, 120); };
addEventListener("scroll", ask, { passive: true });
addEventListener("resize", () => {
  // A phone's address bar sliding away changes the height a little, many times: not worth starting over for.
  if (innerWidth === width && Math.abs(innerHeight - height) < 130) return;
  width = innerWidth; height = innerHeight; soon();
});
// Anything that makes the page itself taller or shorter moves the scenes: a computer window losing a little height, an error under the form.
if ("ResizeObserver" in window) new ResizeObserver(() => { if (Math.abs(main.offsetHeight - tall) > 1) soon(); }).observe(main);
quiet.addEventListener("change", () => { label(); measure(); });

// The switches, under the sign-up and at the foot of the page. The system's own setting always wins.
const switches = [...document.querySelectorAll<HTMLButtonElement>("[data-motion]")], label = () => switches.forEach((b) => { b.hidden = quiet.matches; b.textContent = off ? "Turn motion on" : "Turn motion off"; });
switches.forEach((b) => b.addEventListener("click", () => {
  off = !off; try { localStorage.setItem(KEY, off ? "off" : "on"); } catch { /* it still works for this visit */ }
  label(); measure(); b.scrollIntoView({ block: "center" }); b.focus({ preventScroll: true });
}));

// --- Keyboard and clicks ----------------------------------------------------------------------------------------------
const goTo = (s: Scene, p: number) => scrollTo({ top: s.top + s.span * p });
/** Nothing you tab to is ever out of sight: the page moves to where that thing shows. */
document.addEventListener("focusin", (e) => {
  if (!moving()) return;
  const t = e.target as HTMLElement, s = scenes.find((x) => !x.flat && x.el.contains(t)); if (!s) return;
  // Only for the keyboard: moving the page under a finger would lose its tap.
  if (!t.matches(":focus-visible")) return;
  if (s.name === "window" && clamp((scrollY - s.top) / s.span) > 0.12) goTo(s, 0);
  if (s.name === "ways" && clamp((scrollY - s.top) / s.span) < 0.5) goTo(s, 0.9);
  const i = feats.findIndex((f) => f.contains(t)); if (i >= 0 && t.matches(":focus-visible")) goTo(s, 0.03 + (0.94 * (i + 0.5)) / feats.length);
});
feats.forEach((f, i) => f.addEventListener("click", () => { const s = scene("pocket"); if (moving() && !s.flat) goTo(s, 0.03 + (0.94 * (i + 0.5)) / feats.length); else { feat = -1; pocket(0.03 + (0.94 * (i + 0.5)) / feats.length); } }));

// The one sign-up form moves into a dialog when a button asks for it, and back when it closes.
const dialog = $<HTMLDialogElement>("join-dialog"), join = $("join"), home = $("join-home");
function openJoin(): boolean {
  if (!dialog.showModal) return false;
  // Focus has to leave the form before it moves, so that closing the dialog has somewhere to put it back.
  if (!dialog.open && join.contains(document.activeElement)) document.querySelector<HTMLElement>(".bar [data-join]")!.focus({ preventScroll: true });
  if (!dialog.open) { home.style.minHeight = `${home.offsetHeight}px`; dialog.append(join); dialog.showModal(); }
  ($("joined").hidden ? $("email") : $("joined-title")).focus();
  return true;
}
for (const b of document.querySelectorAll<HTMLElement>("[data-join]")) b.addEventListener("click", (e) => { if (openJoin()) e.preventDefault(); });
// Someone who joined on the first screen gets the next question here too: that screen has no room for it.
document.addEventListener("contrail:joined", openJoin);
dialog.addEventListener("close", () => { home.append(join); home.style.minHeight = ""; });
dialog.addEventListener("click", (e) => { if (e.target === dialog) dialog.close(); });
$("join-close").addEventListener("click", () => dialog.close());
$("your-email").querySelector("h2")!.tabIndex = -1;
join.addEventListener("click", (e) => { if ((e.target as HTMLElement).closest('a[href="#your-email"]') && dialog.open) dialog.close(); });

label(); measure();
void document.fonts?.ready.then(measure);
addEventListener("load", measure);
const saving = (navigator as Navigator & { connection?: { saveData?: boolean } }).connection?.saveData;
const start = () => void (saving ? Promise.reject(new Error("saving data")) : world.load()).then(() => { drawn = ""; if (moving()) ask(); else measure(); }, () => undefined);
if ("requestIdleCallback" in window) requestIdleCallback(start, { timeout: 1200 }); else setTimeout(start, 300);
Object.assign(window, { launch: { frames, world, legs: LEG_COUNT } });
