// The launch page (early-access.html): what works with or without motion. The moving story is in story.ts and is only
// loaded where it will run.
import "./launch.css";
import "./join";

const $ = <T extends HTMLElement = HTMLElement>(q: string, el: ParentNode = document) => el.querySelector<T>(q)!;
const $$ = <T extends HTMLElement = HTMLElement>(q: string, el: ParentNode = document) => [...el.querySelectorAll<T>(q)];
const root = document.documentElement, still = () => root.classList.contains("still");

// ---- Letters: each heading keeps one readable copy, and a second one made of letters that can move ----
if (!still()) {
  for (const el of $$("[data-split]")) {
    let i = 0; const said = document.createElement("span"), show = document.createElement("span");
    said.className = "sr"; said.textContent = [...el.childNodes].map((n) => (n.nodeName === "BR" ? " " : n.textContent!.trim())).join(""); show.setAttribute("aria-hidden", "true");
    for (const n of el.childNodes) {
      if (n.nodeName === "BR") { show.append(document.createElement("br")); continue; }
      n.textContent!.trim().split(/\s+/).forEach((word, k) => {
        if (k) show.append(" ");
        const w = document.createElement("span"); w.className = "w";
        for (const ch of word) { const s = document.createElement("span"); s.textContent = ch; s.style.setProperty("--i", String(i++)); w.append(s); }
        show.append(w);
      });
    }
    el.replaceChildren(said, show);
  }
  for (const el of $$("[data-lines]")) {
    const lines = [...el.childNodes].filter((n) => n.nodeName !== "BR").map((n, i) => { const l = document.createElement("span"), s = document.createElement("span"); l.className = "l"; s.style.setProperty("--i", String(i)); s.textContent = n.textContent!.trim(); l.append(s, " "); return l; });
    el.replaceChildren(...lines);
  }
}
// The two strips that roll need a second copy to roll into; a page without motion shows each picture once.
if (!still()) for (const strip of $$("[data-twice]")) for (const n of [...strip.children]) { const again = n.cloneNode(true) as HTMLElement; again.setAttribute("aria-hidden", "true"); strip.append(again); }

// The name is as large as its place allows, whatever its length.
const name = $("h1"), fit = () => { name.style.fontSize = ""; const r = document.createRange(); r.selectNodeContents(name.lastElementChild ?? name); const wide = r.getBoundingClientRect().width, room = name.parentElement!.clientWidth; if (wide > room) name.style.fontSize = `${Math.floor((parseFloat(getComputedStyle(name).fontSize) * room) / wide)}px`; };
void document.fonts.ready.then(fit); addEventListener("resize", fit);
$("#load-skip").addEventListener("click", () => root.classList.replace("loading", "still"));

// ---- The sign-up window ----
const dialog = $<HTMLDialogElement>("#join"), email = $<HTMLInputElement>("#email");
const openJoin = (plan = "") => { if (dialog.open) return; if (plan) $<HTMLInputElement>(`#join-form [value="${plan}"]`).checked = true; dialog.showModal(); if (!$("#join-form").hidden) email.focus(); };
for (const b of $$("[data-join]")) b.addEventListener("click", () => openJoin((b as HTMLElement).dataset.join));
$("#join-close").addEventListener("click", () => dialog.close());
// Only a press that starts and ends outside closes it: selecting text in the field and letting go outside doesn't.
let outside = false;
dialog.addEventListener("pointerdown", (e) => { outside = e.target === dialog; });
dialog.addEventListener("click", (e) => { if (e.target === dialog && outside) dialog.close(); });
$("a[href='#your-email']", dialog).addEventListener("click", () => dialog.close());
if (location.hash === "#join") openJoin();

// ---- The menu ----
const menu = $<HTMLDetailsElement>("#menu");
addEventListener("click", (e) => { const t = e.target as Element; if (!menu.contains(t) || t.closest("nav a, nav button")) menu.open = false; });
addEventListener("keydown", (e) => { if (e.key === "Escape" && menu.open) { menu.open = false; $("summary", menu).focus(); } });

// ---- The cards ----
const cards = $("#cards"), all = $$(".card"), dots = $$("#dots i"), prev = $<HTMLButtonElement>("#prev"), next = $<HTMLButtonElement>("#next"); let current = -1;
const middle = (c: HTMLElement) => c.offsetLeft + c.offsetWidth / 2;
const mark = () => {
  const m = cards.scrollLeft + cards.clientWidth / 2, n = all.reduce((b, c, i) => (Math.abs(middle(c) - m) < Math.abs(middle(all[b]!) - m) ? i : b), 0);
  if (n === current) return;
  current = n; all.forEach((c, i) => c.classList.toggle("on", i === n)); dots.forEach((d, i) => d.classList.toggle("on", i === n));
  prev.setAttribute("aria-disabled", String(n === 0)); next.setAttribute("aria-disabled", String(n === all.length - 1));
};
const show = (n: number, smooth = true) => { const c = all[Math.min(all.length - 1, Math.max(0, n))]!; cards.scrollTo({ left: middle(c) - cards.clientWidth / 2, behavior: smooth && !still() ? "smooth" : "instant" }); };
cards.addEventListener("scroll", mark, { passive: true });
prev.addEventListener("click", () => show(current - 1)); next.addEventListener("click", () => show(current + 1));
cards.addEventListener("keydown", (e) => { if (e.key === "ArrowRight" || e.key === "ArrowLeft") { e.preventDefault(); show(current + (e.key === "ArrowRight" ? 1 : -1)); } });
for (const c of all) $(".play", c).addEventListener("click", (e) => { const held = c.classList.toggle("hold"), name = $("h3", c).textContent; (e.currentTarget as HTMLElement).setAttribute("aria-label", `${held ? "Play" : "Pause"}: ${name}`); });
show(2, false); mark(); let wide = innerWidth;
addEventListener("resize", () => { if (innerWidth !== wide) { wide = innerWidth; show(current, false); } });

// ---- Everything it does, by version ----
const rows = $$("#everything li"), said = $("#shown"), picks = $$<HTMLButtonElement>("[data-only]");
const only = (which: string) => {
  let n = 0;
  for (const r of rows) { r.hidden = which !== "all" && !r.dataset.on!.split(" ").includes(which); if (!r.hidden) n++; }
  for (const b of picks) b.setAttribute("aria-pressed", String(b.dataset.only === which));
  said.textContent = which === "all" ? `${n} in all` : `${n} of ${rows.length}`;
};
for (const b of picks) b.addEventListener("click", () => only(b.dataset.only!));
only("all"); $("#filter").hidden = false;

// ---- Motion on or off, kept for next time ----
const quiet = matchMedia("(prefers-reduced-motion: reduce)"), KEY = "early.motion";
const wanted = () => { try { return localStorage.getItem(KEY) !== "off"; } catch { return true; } };
const kept = (() => { try { localStorage.setItem("early.try", "1"); localStorage.removeItem("early.try"); return true; } catch { return false; } })();
for (const b of $$("[data-motion]")) {
  // Nothing to switch where the system asks for less motion, or where this browser couldn't run it.
  const label = () => { b.hidden = !kept || quiet.matches || (still() && wanted()); }; label(); new MutationObserver(label).observe(root, { attributes: true, attributeFilter: ["class"] });
  b.textContent = wanted() ? "Turn motion off" : "Turn motion on";
  b.addEventListener("click", () => { try { localStorage.setItem(KEY, wanted() ? "off" : "on"); } catch { return; } history.replaceState(null, "", location.pathname); scrollTo(0, 0); location.reload(); });
}

// The header follows the ground it stands on.
const head = $("#head"), light = $("#light"), ground = () => { const b = light.getBoundingClientRect(); head.classList.toggle("day", b.top < 44 && b.bottom > 44); };
addEventListener("scroll", ground, { passive: true }); addEventListener("resize", ground); ground();

if (!still()) import("./story").then((s) => s.start()).catch(() => root.classList.replace("loading", "still"));
