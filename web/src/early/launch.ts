// Scrolls the launch page's scenes. Native scrolling throughout: a scene is a tall section whose content sticks to the
// screen, and this turns how far you are through it into one number, --p, that the styles and the globe use.
// Without motion (the system's setting, the page's own switch, or no script) every scene is an ordinary section.
import "./launch.css";
import { Globe, type Look } from "./globe";

const $ = <T extends Element = HTMLElement>(id: string) => document.getElementById(id) as unknown as T;
const root = document.documentElement, clamp = (x: number, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, x)), mix = (a: number, b: number, t: number) => a + (b - a) * t;
interface Scene { name: string; el: HTMLElement; pin: HTMLElement; top: number; span: number; p: number; flat: boolean }
const scenes: Scene[] = [...document.querySelectorAll<HTMLElement>("[data-scene]")].map((el) => ({ name: el.dataset.scene!, el, pin: el.querySelector<HTMLElement>(".pin")!, top: 0, span: 1, p: -1, flat: false }));
const scene = (n: string) => scenes.find((s) => s.name === n)!;

const quiet = matchMedia("(prefers-reduced-motion: reduce)");
const KEY = "contrail.launch.motion";
let off = false;
try { off = localStorage.getItem(KEY) === "off"; } catch { /* storage is blocked: motion stays on */ }
const moving = () => !off && !quiet.matches;

// --- What each scene does with its progress ---------------------------------------------------------------------------
const pitch = document.querySelector<HTMLElement>(".pitch")!;
/** The headline steps aside for the second line; the photograph only drifts. */
function opening(p: number): void { pitch.classList.toggle("gone", p > 0.3); }

const rows = [...$("log").children] as HTMLTableRowElement[], legs = rows.map((r) => ({ from: r.dataset.from!, to: r.dataset.to!, km: Number(r.dataset.km), min: Number(r.dataset.min) }));
const COUNTRY: Record<string, string> = { BLR: "IN", BOM: "IN", DEL: "IN", DXB: "AE", LHR: "GB", SIN: "SG", HND: "JP", MLE: "MV" };
const globe = new Globe($<HTMLCanvasElement>("globe"), $<HTMLCanvasElement>("routes"), legs), place = $("earth");
let look: Look = { x: 0, y: 0, r: 1, lat: 20, lon: 74 }, flown = legs.length;
/** Turns a little towards the flight being added, never far or fast. */
function towards(f: number): void {
  const at = clamp(f - 0.5, 0, legs.length - 1), i = Math.floor(at), t = at - i, s = t * t * (3 - 2 * t), a = globe.middle(i), b = globe.middle(i + 1);
  look = { ...look, lat: 18 + 0.3 * (mix(a[0], b[0], s) - 20), lon: 72 + 0.45 * (mix(a[1], b[1], s) - 72) };
}
function logbook(p: number): void {
  flown = clamp((p - 0.05) / 0.85) * legs.length; towards(flown);
  let km = 0, min = 0; const been = new Set<string>();
  legs.forEach((l, i) => { const f = clamp(flown - i); km += l.km * f; min += l.min * f; if (f > 0) been.add(COUNTRY[l.from]!); if (f === 1) been.add(COUNTRY[l.to]!); rows[i]!.className = f === 0 ? "ahead" : f < 1 || i === legs.length - 1 ? "now" : ""; });
  $("t-flights").textContent = String(Math.floor(flown + 1e-6)); $("t-km").textContent = Math.round(km).toLocaleString("en"); $("t-hours").textContent = `${Math.floor(min / 60)} h ${String(Math.floor(min % 60)).padStart(2, "0")} m`; $("t-countries").textContent = String(been.size);
}

const beats = [...$("beats").children] as HTMLElement[], shots = beats.map((b) => b.querySelector<HTMLElement>(".shot")!), pans = shots.map(() => 0);
/** One picture at a time, moving slowly up its own length. */
function close(p: number): void {
  const at = clamp((p - 0.02) / 0.96) * beats.length, n = Math.min(beats.length - 1, Math.floor(at));
  beats.forEach((b, i) => { b.classList.toggle("on", i === n); b.inert = false; const t = clamp((at - i - 0.18) / 0.64); (shots[i]!.firstElementChild as HTMLElement).style.transform = `translate3d(0, ${(-pans[i]! * t * t * (3 - 2 * t)).toFixed(1)}px, 0)`; });
}
const act: Record<string, (p: number) => void> = { window: opening, logbook, close };

// --- The loop ---------------------------------------------------------------------------------------------------------
let y = scrollY, last = 0, asked = 0, drawn = "", slow = 0, busy = 0, vh = 1;
/** Frame times while something moved, for the smoothness check in e2e/smooth.spec.ts. */
const frames: number[] = [];
const near = () => { const s = scene("logbook"), r = s.el.getBoundingClientRect(); return r.top < vh && r.bottom > 0; };
function frame(now: number): void {
  asked = 0;
  if (!moving()) return;
  const gap = last ? now - last : 16.7, away = scrollY - y;
  last = now;
  // Glides the last few pixels, so a mouse wheel's steps don't show. The scrolling itself is never touched.
  y = Math.abs(away) < 0.4 || Math.abs(away) > vh * 2.5 ? scrollY : y + away * (1 - Math.exp(-Math.min(gap, 250) / 90));
  for (const s of scenes) {
    if (s.flat) continue;
    const p = clamp((y - s.top) / s.span);
    if (p === s.p) continue;
    s.p = p; s.pin.style.setProperty("--p", p.toFixed(4)); act[s.name]?.(p);
  }
  if (near()) paint();
  if (gap < 250) { frames.push(gap); if (frames.length > 2000) frames.shift(); slow = mix(slow, gap, 0.08); if (++busy > 30 && slow > 24) { busy = 0; slow = 16; if (globe.ease()) { drawn = ""; ask(); } } }
  if (y !== scrollY) ask(); else last = 0;
}
function paint(): void {
  const mark = `${flown.toFixed(3)} ${look.lon.toFixed(2)} ${look.x} ${look.y} ${look.r} ${globe.ready}`;
  if (mark === drawn) return;
  drawn = mark; globe.draw(look, flown); place.classList.toggle("live", globe.ready);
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
    s.flat = [...s.pin.querySelectorAll<HTMLElement>(".wrap, .tell")].some((e) => e.scrollHeight > Math.max(e.clientHeight, 1) + 6 || (e.classList.contains("wrap") && e.offsetTop + e.offsetHeight > s.pin.clientHeight + 6));
    s.el.classList.toggle("flat", s.flat);
  }
  for (const s of scenes) { s.top = s.el.getBoundingClientRect().top + scrollY; s.span = Math.max(1, s.el.offsetHeight - vh); s.p = -1; }
  shots.forEach((f, i) => { const img = f.firstElementChild as HTMLElement; img.style.transform = ""; pans[i] = on && !scene("close").flat ? Math.max(0, img.offsetHeight - f.clientHeight) : 0; });
  if (!on || scene("window").flat) pitch.classList.remove("gone"); else opening(clamp((scrollY - scene("window").top) / scene("window").span));
  if (!on || scene("logbook").flat) { logbook(1); rows.forEach((r) => (r.className = "")); look = { ...look, lat: 20, lon: 74 }; }
  if (!on || scene("close").flat) beats.forEach((b) => b.classList.remove("on"));
  const pin = scene("logbook").pin.getBoundingClientRect(), box = place.getBoundingClientRect();
  look = { ...look, x: box.left - pin.left + box.width / 2, y: box.top - pin.top + box.height / 2, r: box.width / 2 };
  globe.size(pin.width, pin.height); tall = main.offsetHeight; drawn = ""; y = scrollY; last = 0;
  if (on) ask(); else paint();
}

let width = innerWidth, height = innerHeight;
const soon = () => { clearTimeout(later); later = setTimeout(measure, 120); };
addEventListener("scroll", () => { if (moving()) ask(); }, { passive: true });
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
/** Nothing you tab to is ever out of sight: the page moves back to where the sign-up shows. */
document.addEventListener("focusin", (e) => {
  const t = e.target as HTMLElement, s = scene("window");
  // Only for the keyboard: moving the page under a finger would lose its tap.
  if (!moving() || s.flat || !s.el.contains(t) || !t.matches(":focus-visible")) return;
  if (clamp((scrollY - s.top) / s.span) > 0.12) scrollTo({ top: s.top });
});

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
// The Earth's pictures are the heaviest thing here: they wait until the scene is a screen away, and stay small for phones and for people saving data.
const saving = (navigator as Navigator & { connection?: { saveData?: boolean } }).connection?.saveData;
if (globe.works && !saving && "IntersectionObserver" in window) {
  const watch = new IntersectionObserver((seen) => {
    if (!seen.some((e) => e.isIntersecting)) return;
    watch.disconnect();
    void globe.load(innerWidth * Math.min(devicePixelRatio, 2) > 1300 ? "/early/earth-4096.webp" : "/early/earth-2048.webp", "/early/lights-2048.webp").then(() => { drawn = ""; if (moving()) ask(); else paint(); }, () => undefined);
  }, { rootMargin: "120% 0px" });
  watch.observe(scene("logbook").el);
}
Object.assign(window, { launch: { frames, globe, legs: legs.length } });
