// Contrail launch demo. The page scrolls natively (Lenis only smooths the wheel); GSAP turns the scroll into one
// progress number for the dark part, and three.js draws the phone. Without WebGL or motion it is an ordinary page.
import { gsap, ScrollTrigger, Lenis } from './vendor.js';
import { createPhone } from './phone.js';

const $ = (q, el = document) => el.querySelector(q), $$ = (q, el = document) => [...el.querySelectorAll(q)];
const root = document.documentElement, still = () => root.classList.contains('still');
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

// ---- What the lower sections show ------------------------------------------------------------------------------------
const CARDS = [
  { img: 'weather', alt: 'Airport conditions and the weather outlook for a flight from San Francisco to Chicago', name: 'Weather at both ends', bio: "Each airport's own forecast, on one timeline.", facts: [['Dense fog in San Francisco', '4:25 to 7:25 PM'], ['You take off', '5:45 PM'], ['Departures there', '24 min late']], on: 'Built in the iPhone app' },
  { img: 'guide', alt: "The airport guide for Chicago O'Hare, with a map of the way between two gates", name: 'The walk between gates', bio: 'And what is close to the next one.', facts: [['From C18 to M11', 'About 18 min'], ['Close to the gate', '1 lounge, 3 to eat'], ['Phone charging', '2 min away']], on: 'Built in the iPhone app' },
  { img: 'passport', alt: "The Passport screen with a globe of sample routes and the logbook's totals", name: 'A globe of your own', bio: 'Every line on it is a flight you took.', facts: [['Flights', '9'], ['Distance', '36,081 km'], ['Airports', '13']], on: 'Works in the web preview today' },
  { img: 'radar', alt: 'A map of nine sample planes around San Francisco, inside range rings', name: "What's that plane?", bio: 'The planes around you, by height and size.', facts: [['In this sample', '9 planes'], ['Within', '46 km'], ['Colour shows', 'Height']], on: "Needs live flight data, which isn't on yet" },
  { img: 'recap', alt: 'The year in review: nine flights, 36,081 km, 13 airports and 10 countries', name: 'Your year in the air', bio: 'One card to keep, or to send to a friend.', facts: [['Hours', '46'], ['Countries', '10'], ['Longest flight', 'LHR to SFO']], on: 'Built in the iPhone app' },
];
const VIEWS = [['Himalaya', 'himalaya'], ['Nile delta', 'nile'], ['Andes', 'andes'], ['Red Sea', 'redsea'], ['Alps', 'alps'], ['Bahamas', 'bahamas']];
const FAQS = [
  ['What works today?', 'The web preview: flights you add by hand, the globe, the logbook, the feed and linked devices. The iPhone app is built and the Android app runs in testing, but neither is in a store yet.'],
  ['Can it follow my flight live?', "Not yet. Live positions and finding a flight by its number need a paid flight data source, and that isn't switched on."],
  ['What does it cost?', 'The web preview is free. A Premium plan is planned and nothing is on sale yet. People who join early get a founder discount.'],
  ['What happens to my email?', "We only write about first access and the discount. You can remove your email on the page at any time."],
  ['Who makes Contrail?', 'One student. This page has no ads and no trackers.'],
];
$('#cards').innerHTML = CARDS.map((c) => `<article class="card"><div class="reelbox"><img src="a/${c.img}.webp" alt="${c.alt}" width="780" height="1695" loading="lazy"><button class="play" type="button" aria-label="Pause"></button></div><div class="side"><h3>${c.name}</h3><p>${c.bio}</p><dl>${c.facts.map(([k, v]) => `<div><dt>${k}</dt><dd>${v}</dd></div>`).join('')}</dl><small>${c.on}</small></div></article>`).join('');
$('#dots').innerHTML = CARDS.map(() => '<i></i>').join('');
const reel = VIEWS.map(([n, f]) => `<h3>${n},</h3><img src="a/${f}.webp" alt="" width="352" height="284">`).join('');
$('#reel').innerHTML = `<div>${reel}${still() ? '' : reel.replaceAll('<h3>', '<h3 aria-hidden="true">')}</div>`;
$('#faqs').innerHTML = FAQS.map(([q, a]) => `<details name="faq"><summary>${q}</summary><p>${a}</p></details>`).join('');
const phones = ['flights', 'guide', 'recap', 'passport', 'weather', 'radar'].map((f) => `<img src="a/${f}.webp" alt="" width="780" height="1695">`).join('');
$('#column').innerHTML = phones + (still() ? '' : phones);

// ---- Letters ---------------------------------------------------------------------------------------------------------
for (const el of $$('[data-split]')) {
  let i = 0; const said = document.createElement('span'); said.className = 'sr'; said.textContent = el.innerHTML.replace(/<br>/g, ' ');
  const show = document.createElement('span'); show.setAttribute('aria-hidden', 'true');
  el.childNodes.forEach((n) => {
    if (n.nodeName === 'BR') { show.append(document.createElement('br')); return; }
    n.textContent.trim().split(/\s+/).forEach((word, k) => { if (k) show.append(' '); const w = document.createElement('span'); w.className = 'w'; for (const ch of word) { const s = document.createElement('span'); s.textContent = ch; s.style.setProperty('--i', i++); w.append(s); } show.append(w); });
  });
  el.replaceChildren(said, show);
}
for (const el of $$('[data-lines]')) el.innerHTML = el.innerHTML.split('<br>').map((t, i) => `<span class="l"><span style="--i:${i}">${t.trim()}</span></span>`).join('');

// ---- Sign-up is off here, and says so --------------------------------------------------------------------------------
const dialog = $('#join');
$$('[data-join]').forEach((b) => b.addEventListener('click', () => dialog.showModal()));
$('#join-x').addEventListener('click', () => dialog.close()); dialog.addEventListener('click', (e) => { if (e.target === dialog) dialog.close(); });
const menu = $('#menu'); addEventListener('click', (e) => { if (!menu.contains(e.target) || e.target.closest('nav a')) menu.open = false; }); addEventListener('keydown', (e) => { if (e.key === 'Escape' && menu.open) { menu.open = false; $('summary', menu).focus(); } });

// ---- The cards -------------------------------------------------------------------------------------------------------
const cards = $('#cards'), all = $$('.card'), dots = $$('#dots i'); let current = -1;
const nearest = () => { const m = cards.scrollLeft + cards.clientWidth / 2; return all.reduce((b, c, i) => { const d = Math.abs(c.offsetLeft + c.offsetWidth / 2 - m); return d < b[1] ? [i, d] : b; }, [0, 1e9])[0]; };
const mark = () => { const n = nearest(); if (n === current) return; current = n; all.forEach((c, i) => c.classList.toggle('on', i === n)); dots.forEach((d, i) => d.classList.toggle('on', i === n)); };
const show = (n, smooth = true) => { const c = all[Math.min(all.length - 1, Math.max(0, n))]; cards.scrollTo({ left: c.offsetLeft + c.offsetWidth / 2 - cards.clientWidth / 2, behavior: smooth && !still() ? 'smooth' : 'instant' }); };
cards.addEventListener('scroll', mark, { passive: true }); $('#prev').addEventListener('click', () => show(current - 1)); $('#next').addEventListener('click', () => show(current + 1));
cards.addEventListener('keydown', (e) => { if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') { e.preventDefault(); show(current + (e.key === 'ArrowRight' ? 1 : -1)); } });
all.forEach((c) => $('.play', c).addEventListener('click', (e) => { const held = c.classList.toggle('hold'); e.currentTarget.setAttribute('aria-label', held ? 'Play' : 'Pause'); }));
show(2, false); mark(); addEventListener('resize', () => show(current, false));

// ---- Start -----------------------------------------------------------------------------------------------------------
const SCREENS = ['flights', 'guide', 'weather', 'passport', 'recap'];
async function start() {
  if (still()) { plain(); return; }
  let done = 0, shown = 0; const need = SCREENS.length + 1, ring = $('#load-ring'), pct = $('#load-pct');
  const count = setInterval(() => { shown += (Math.min(100, (done / need) * 100) - shown) * 0.14; ring.style.strokeDashoffset = 100 - shown; pct.textContent = `${Math.round(shown)}%`; }, 16);
  const step = (x) => { done++; return x; }, began = performance.now();
  let phone = null;
  try {
    // fetch, not <img>: the phone's screen has to be readable by WebGL inside a sandboxed frame too.
    const picture = async (f) => {
      try { const got = await fetch(`a/${f}.webp`); if (!got.ok) throw new Error(`${got.status}`); return await createImageBitmap(await got.blob(), { imageOrientation: 'flipY' }); }
      catch { const i = new Image(); i.src = `a/${f}.webp`; await i.decode(); return createImageBitmap(i, { imageOrientation: 'flipY' }); } // where fetch isn't allowed, an ordinary picture may be
    };
    const maps = await Promise.all(SCREENS.map(async (f) => step(await picture(f))));
    phone = createPhone($('#phone'), Object.fromEntries(SCREENS.map((f, i) => [f, maps[i]])));
  } catch (e) { console.warn('No 3D phone here:', e.message); }
  await document.fonts.ready; step();
  if (!phone) { clearInterval(count); root.classList.remove('loading'); root.classList.add('still'); plain(); return; }
  await wait(Math.max(0, 1700 - (performance.now() - began))); while (shown < 99.4) await wait(16);
  clearInterval(count);
  run(phone);
}

/** The ordinary page still needs its header to follow the ground it stands on. */
function plain() { const f = () => { const b = $('#light').getBoundingClientRect(); $('#head').classList.toggle('day', b.top < 44 && b.bottom > 44); }; addEventListener('scroll', f, { passive: true }); f(); }

/** The gentle hold, second half: once you've stopped, and only if a scene is already almost in place, it eases in. */
function settle(lenis, stops) {
  let by = '', touching = false, going = false, last = 0, seen = scrollY, way = 1, moved = 0, began = 0;
  const now = () => performance.now(), input = (kind) => (e) => { if (e?.ctrlKey) return; const t = now(); if (t - last > 400) began = t; by = kind; last = t; going = false; };
  addEventListener('wheel', input('wheel'), { passive: true }); addEventListener('touchstart', () => { touching = true; input('touch')(); }, { passive: true });
  for (const n of ['touchend', 'touchcancel']) addEventListener(n, () => { touching = false; last = now(); }, { passive: true });
  // Keys, the scroll bar, the menu and the markers go exactly where they were sent.
  addEventListener('keydown', input('')); addEventListener('pointerdown', (e) => { if (e.pointerType === 'mouse') input('')(e); });
  gsap.ticker.add(() => {
    const y = scrollY, t = now();
    if (Math.abs(y - seen) > 0.5) { way = Math.sign(y - seen); seen = y; moved = t; return; }
    if (going || touching || !by || moved < began || t - last < 170 || t - moved < 130 || lenis.isScrolling || document.hidden) return;
    const reach = innerHeight * (by === 'touch' ? 0.1 : 0.2);
    by = ''; // once for each time you scroll
    const stop = stops().map((s) => s - y).filter((d) => Math.abs(d) <= (Math.sign(d) === way ? reach : reach * 0.5)).sort((a, b) => Math.abs(a) - Math.abs(b))[0];
    if (stop === undefined || Math.abs(stop) < 3) return;
    going = true; lenis.scrollTo(y + stop, { duration: 0.55 + (Math.abs(stop) / innerHeight) * 1.6, easing: (x) => 1 - (1 - x) ** 3, onComplete: () => { going = false; } });
  });
  return { forget() { by = ''; } };
}

function run(phone) {
  gsap.registerPlugin(ScrollTrigger); gsap.ticker.lagSmoothing(0);
  const lenis = new Lenis({ lerp: 0.12 }); lenis.on('scroll', ScrollTrigger.update); gsap.ticker.add((t) => lenis.raf(t * 1000));

  // The loader's line settles into its place in the opening.
  const from = $('#load-tag').getBoundingClientRect(), to = $('#tag').getBoundingClientRect(), hero = $('#hero');
  const top = scrollY < innerHeight * 0.3;
  gsap.set('#tag', { opacity: 0 });
  gsap.timeline({ onComplete: () => { $('#loader').remove(); } })
    .to('.loader .mark, .loader .pct, .loader .word', { opacity: 0, duration: 0.5, ease: 'power2.out' })
    .to('#load-tag', top ? { x: to.left - from.left, y: to.top - from.top, yPercent: 0, duration: 1.1, ease: 'expo.inOut' } : { opacity: 0, duration: 0.4 }, 0.15)
    .to('.loader', { backgroundColor: '#0b0b0c00', duration: 0.6 }, 0.55)
    .set('#tag', { opacity: 1 }).add(() => root.classList.remove('loading'));
  if (top) gsap.from('.hero .sub, .hero .ticker, .name .pill', { opacity: 0, y: 14, duration: 0.8, delay: 0.95, stagger: 0.08, clearProps: 'transform' });
  gsap.delayedCall(0.6, () => $('h1').classList.add('in'));
  gsap.from('.head', { opacity: 0, duration: 0.8, delay: 0.8 });

  // The dark story, in ten beats.
  const pose = phone.pose, wide = () => innerWidth > 700, P = (a, b) => (wide() ? a : b);
  const tl = gsap.timeline({ defaults: { ease: 'power2.inOut' } });
  const at = (t, d, a, b) => tl.to(pose, { ...Object.fromEntries(Object.keys(a).map((k) => [k, () => P(a, b)[k]])), duration: d }, t);
  const base = () => Object.assign(pose, P({ x: 1.04, y: -0.04, s: 1.52, rx: 0.06, ry: -0.44, rz: 0.05 }, { x: 0.04, y: -0.03, s: 0.94, rx: 0.05, ry: -0.36, rz: 0.04 }), { lift: 0 }); base();
  if (top) gsap.from(phone.enter, { y: -0.5, ry: -0.7, o: 0, duration: 1.7, delay: 0.5, ease: 'expo.out', onUpdate: phone.draw });
  tl.to(hero, { opacity: 0, duration: 0.55, ease: 'none' }, 0.35);
  at(0.5, 1.1, { x: 0.86, y: 0.12, s: 1.5, rx: 0.02, ry: 0.3, rz: -0.03 }, { x: 0, y: 0.33, s: 1.06, rx: 0.02, ry: 0.26, rz: -0.02 });
  tl.to(pose, { lift: 1, duration: 0.7 }, 1.75).to(pose, { lift: 0, duration: 0.5 }, 3.0);
  at(3.1, 1.1, { x: 0.94, y: -0.03, s: 1.6, rx: -0.02, ry: -0.27, rz: 0.03 }, { x: 0, y: 0.32, s: 1.12, rx: 0, ry: -0.24, rz: 0.02 });
  tl.to(pose, { lift: 1, duration: 0.45 }, 3.85).to(pose, { lift: 0, duration: 0.3 }, 4.5).to(pose, { lift: 1, duration: 0.45 }, 4.95).to(pose, { lift: 0, duration: 0.3 }, 5.5);
  at(5.5, 1.1, { x: 0.28, y: 0.33, s: 1.34, rx: 0.03, ry: 0.24, rz: -0.03 }, { x: 0, y: 0.36, s: 1.04, rx: 0.02, ry: 0.22, rz: -0.02 });
  tl.to(pose, { lift: 1, duration: 0.7 }, 6.4).to(pose, { lift: 0, duration: 0.5 }, 7.6);
  at(7.8, 1.2, { x: 0, y: -0.05, s: 1.6, rx: 0, ry: 0, rz: 0 }, { x: 0, y: 0.02, s: 1.16, rx: 0, ry: 0, rz: 0 });
  tl.to({}, { duration: 0.01 }, 9.99);

  const steps = $$('.step'), pills = $$('#pills li'), marks = $$('#marks button'), aside = $('#aside'), BEAT = [[1.15, 3.2], [3.45, 5.55], [5.8, 7.9]];
  // Screens change on their own clock, so a stop halfway never leaves two on top of each other.
  const screenAt = (t) => (t < 3.3 ? 'flights' : t < 4.8 ? 'weather' : t < 5.8 ? 'guide' : t < 7.95 ? 'passport' : 'recap'), turn = (to) => { const v = phone.view; if (v.to === to) return; v.from = v.to; v.to = to; v.t = 0; gsap.to(v, { t: 1, duration: 0.45, ease: 'power1.inOut', overwrite: true, onUpdate: phone.draw }); };
  let state = -2;
  const beat = (p) => {
    const t = p * 10, n = t < 1.05 ? -1 : t < 3.3 ? 0 : t < 5.7 ? 1 : t < 7.95 ? 2 : 3;
    if (n >= 0 && n < 3) pills[n].style.setProperty('--f', gsap.utils.clamp(0, 1, (t - BEAT[n][0]) / (BEAT[n][1] - BEAT[n][0])).toFixed(3));
    turn(screenAt(t));
    const back = n === 2 && t > 6.7; aside.classList.toggle('in', back); steps[2].classList.toggle('gone', back);
    if (n === state) return;
    state = n; steps.forEach((s, i) => { s.classList.toggle('in', i === n); $('h2', s).classList.toggle('in', i === n); }); pills.forEach((s, i) => s.classList.toggle('on', i === n)); $('#pills').classList.toggle('on', n >= 0 && n < 3); marks.forEach((m, i) => m.classList.toggle('on', i === n + 1)); hero.style.pointerEvents = n < 0 ? '' : 'none'; hero.inert = n >= 0;
  };
  // The gentle hold, first half: around each scene's best moment the story runs slower than the scroll, so the scene
  // rests under your finger and then lets go. Nothing is stopped: every bit of scrolling still moves something.
  const REST = [0, 2.35, 4.35, 6.95, 10], KNOTS = [[0, 0], [0.45, 0.12], [1.95, 2.1], [2.95, 2.6], [3.95, 4.1], [4.95, 4.6], [6.45, 6.7], [7.45, 7.2], [9.3, 9.85], [10, 10]];
  const through = (v) => { let i = 1; while (i < KNOTS.length - 1 && v > KNOTS[i][0]) i++; const a = KNOTS[i - 1], b = KNOTS[i]; return a[1] + ((v - a[0]) / (b[0] - a[0])) * (b[1] - a[1]); };
  const story = (u) => u + (through(u) - u) * (wide() ? 1 : 0.6);
  let aim = -1, was = wide();
  const tell = (p) => { const t = story(p * 10); beat(t / 10); if (Math.abs(t - aim) > 1e-4) { aim = t; gsap.to(tl, { progress: t / 10, duration: 0.5, ease: 'power3', overwrite: true }); } };
  tl.pause();
  ScrollTrigger.create({ trigger: '#dark', start: 'top top', end: 'bottom bottom', onUpdate: (s) => tell(s.progress), onRefresh: (s) => { if (was !== wide()) { was = wide(); gsap.killTweensOf(tl); tl.progress(0); base(); tl.invalidate(); aim = -1; } tell(s.progress); } });
  tl.eventCallback('onUpdate', phone.draw);
  const span = () => $('#dark').offsetHeight - innerHeight, seat = (t) => { let lo = 0, hi = 10; for (let i = 0; i < 24; i++) { const m = (lo + hi) / 2; if (story(m) < t) lo = m; else hi = m; } return hi; };
  const stopAt = (n) => Math.round((span() * (n === 0 ? 0 : n === 4 ? 10 : seat(REST[n]))) / 10), stops = () => [0, stopAt(1), stopAt(2), stopAt(3), Math.round($('#end').getBoundingClientRect().top + scrollY)];
  const hold = settle(lenis, stops), jump = (to, o) => { hold.forget(); lenis.scrollTo(to, o); };
  marks.forEach((m, i) => m.addEventListener('click', () => jump(stopAt(i), { duration: 1.1 })));
  $$('a[href^="#"]').forEach((a) => a.addEventListener('click', (e) => { const id = a.getAttribute('href'); e.preventDefault(); const to = id === '#steps' ? stopAt(1) : id === '#top' ? 0 : $(id); jump(to, { duration: 1.4, onComplete: () => { const t = $(id); t.tabIndex = -1; t.focus({ preventScroll: true }); } }); }));
  gsap.from('#band', { y: 90, opacity: 0, ease: 'power2.out', scrollTrigger: { trigger: '#dark', start: 'bottom-=75% bottom', end: 'bottom bottom', scrub: 0.4 } });
  ScrollTrigger.create({ trigger: '#dark', start: 'bottom-=22% bottom', end: 'max', toggleClass: { targets: '.band p', className: 'in' } });
  // Only a slight turn towards the pointer, and only where there is one.
  if (matchMedia('(hover: hover)').matches) { const tx = gsap.quickTo(phone.lean, 'x', { duration: 0.9, ease: 'power3', onUpdate: phone.draw }), ty = gsap.quickTo(phone.lean, 'y', { duration: 0.9, ease: 'power3' }); addEventListener('pointermove', (e) => { if (scrollY < $('#dark').offsetHeight) { tx((e.clientX / innerWidth - 0.5) * 0.09); ty((e.clientY / innerHeight - 0.5) * 0.06); } }); }

  // The header follows the ground it stands on.
  const head = $('#head'); ScrollTrigger.create({ trigger: '#light', start: 'top 44', end: 'bottom 44', toggleClass: { targets: head, className: 'day' } });
  ScrollTrigger.create({ trigger: '#light', start: 'top 70%', end: 'max', toggleClass: { targets: '#marks', className: 'off' } });
  for (const r of $$('.rule')) ScrollTrigger.create({ trigger: r, start: 'top 85%', once: true, onEnter: () => r.animate([{ transform: 'scaleX(0)' }, { transform: 'none' }], { duration: 1400, easing: 'cubic-bezier(.2,.7,.1,1)', pseudoElement: '::before' }) });
  $$('[data-split], [data-lines]').filter((e) => !e.closest('.stage, .band')).forEach((e) => ScrollTrigger.create({ trigger: e, start: 'top 86%', once: true, onEnter: () => e.classList.add('in') }));
  gsap.fromTo('#lift', { y: 190 }, { y: -70, ease: 'none', scrollTrigger: { trigger: '.panel', start: 'top bottom', end: 'bottom top', scrub: 0.5 } });
  $$('[data-count]').forEach((e) => { const n = { v: 0 }, end = Number(e.dataset.count); gsap.to(n, { v: end, duration: end > 10 ? 1.6 : 0.8, ease: 'power3.out', onStart: () => { e.textContent = '0'; }, onUpdate: () => { e.textContent = Math.round(n.v).toLocaleString('en'); }, scrollTrigger: { trigger: e, start: 'top 90%', once: true } }); });
  gsap.fromTo('.sky img', { y: 0 }, { y: -60, ease: 'none', scrollTrigger: { trigger: '.hold', start: 'top bottom', end: 'bottom bottom', scrub: 0.5 } });
  addEventListener('resize', () => { phone.size(); phone.draw(); }); $$('img[loading]').forEach((i) => i.addEventListener('load', () => ScrollTrigger.refresh(), { once: true }));
  phone.draw(); window.demo = { lenis, ScrollTrigger, phone, stops };
}
start();
