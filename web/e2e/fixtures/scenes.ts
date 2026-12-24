// Six original drawn pictures for made-up posts, as SVG text. Only for tests and screenshots: nothing in src/ may
// import this file, so none of it ships.

export interface Scene { width: number; height: number; tint: string; svg: string }

/** The same "random" numbers every time, so screenshots only change when the drawing does. */
function dice(seed: number): () => number {
  let s = seed >>> 0;
  return () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s / 4294967296; };
}
const n = (v: number) => String(Math.round(v * 10) / 10);
const stops = (list: [number, string, number?][]) => list.map(([o, c, a]) => `<stop offset="${o}" stop-color="${c}"${a === undefined ? "" : ` stop-opacity="${a}"`}/>`).join("");
const down = (id: string, list: [number, string, number?][]) => `<linearGradient id="${id}" x1="0" y1="0" x2="0" y2="1">${stops(list)}</linearGradient>`;
const glow = (id: string, list: [number, string, number?][]) => `<radialGradient id="${id}">${stops(list)}</radialGradient>`;
const blur = (id: string, by: number) => `<filter id="${id}" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="${by}"/></filter>`;
const svg = (w: number, h: number, defs: string, body: string) => `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}"><defs>${defs}</defs>${body}</svg>`;

/** A soft bank of cloud: a wavy top edge filled down to the bottom of the picture. */
function bank(r: () => number, w: number, h: number, y: number, tall: number, step: number, fill: string, extra = ""): string {
  let d = `M-60 ${n(y)}`;
  for (let x = -60; x < w + 60; x += step) {
    const up = tall * (0.35 + r() * 0.65), nx = x + step;
    d += ` C${n(x + step * 0.15)} ${n(y - up)} ${n(x + step * 0.8)} ${n(y - up)} ${n(nx)} ${n(y + (r() - 0.5) * tall * 0.3)}`;
  }
  return `<path d="${d} L${w + 60} ${h} L-60 ${h} Z" fill="${fill}" ${extra}/>`;
}
/** A mountain range: a jagged line with lit and shaded faces. */
function range(r: () => number, w: number, h: number, base: number, peak: number, step: number, lit: string, shade: string): string {
  const p: [number, number][] = [];
  for (let x = -step, up = true; x <= w + step; x += step * (0.45 + r() * 0.4), up = !up) p.push([x, up ? base - peak * (0.55 + r() * 0.45) : base - peak * r() * 0.32]);
  const line = p.map(([x, y]) => `L${n(x)} ${n(y)}`).join(" ");
  let faces = "";
  p.forEach(([x, y], i) => {
    const next = p[i + 1], last = p[i - 1];
    if (!next || !last || y > last[1] || y > next[1]) return;
    // The side away from the sun, with a bent ridge so it doesn't read as a plain triangle.
    const mid = y + (next[1] - y) * 0.5;
    faces += `<path d="M${n(x)} ${n(y)} L${n(next[0])} ${n(next[1])} L${n(next[0])} ${h} L${n(x - step * 0.12)} ${h} L${n(x + step * 0.1)} ${n(mid + peak * 0.16)} L${n(x - step * 0.05)} ${n(mid - peak * 0.06)} Z" fill="${shade}"/>`;
  });
  return `<path d="M${-step} ${h} ${line} L${w + step} ${h} Z" fill="${lit}"/>${faces}`;
}

function sunriseWing(): Scene {
  const w = 800, h = 1000, r = dice(11);
  const defs = down("sky", [[0, "#1d2456"], [0.28, "#5a3f86"], [0.48, "#d2607c"], [0.6, "#ffa25f"], [0.68, "#ffd68a"], [1, "#ffe9bd"]])
    + glow("sun", [[0, "#fff6d8", 1], [0.16, "#ffe6a1", 0.95], [0.45, "#ffb765", 0.45], [1, "#ff9a5a", 0]])
    + down("c1", [[0, "#f7a383"], [0.5, "#b9628a"], [1, "#4f3a77"]]) + down("c2", [[0, "#e27f86"], [0.45, "#7d4a86"], [1, "#2d2759"]]) + down("c3", [[0, "#9d5b8c"], [0.6, "#3b2f66"], [1, "#1a1a42"]])
    + `<linearGradient id="wing" x1="1" y1="0.9" x2="0.1" y2="0.2">${stops([[0, "#10132e"], [0.6, "#2a2550"], [1, "#6b4470"]])}</linearGradient><linearGradient id="tip" x1="0" y1="0" x2="1" y2="1">${stops([[0, "#ffc58d"], [1, "#5b3a6b"]])}</linearGradient>` + blur("b", 5);
  const body = `<rect width="${w}" height="${h}" fill="url(#sky)"/><circle cx="250" cy="590" r="380" fill="url(#sun)"/><circle cx="250" cy="590" r="42" fill="#fffbe9"/>`
    + `<g opacity=".55" filter="url(#b)"><ellipse cx="560" cy="430" rx="260" ry="9" fill="#ffc59c"/><ellipse cx="120" cy="380" rx="200" ry="7" fill="#f3a0a0"/><ellipse cx="640" cy="330" rx="170" ry="6" fill="#b37bb0"/></g>`
    + bank(r, w, h, 668, 26, 74, "url(#c1)") + bank(r, w, h, 712, 44, 118, "url(#c2)") + bank(r, w, h, 806, 62, 170, "url(#c3)")
    + `<path d="M860 1010 L800 742 C640 700 470 640 322 578 L300 590 C420 690 610 850 700 1010 Z" fill="url(#wing)"/><path d="M800 742 C640 700 470 640 322 578 L316 583 C470 652 640 716 800 764 Z" fill="#ffb98a" opacity=".75"/><path d="M322 578 C300 548 288 508 284 470 L298 468 C308 512 326 548 352 590 L300 590 Z" fill="url(#tip)"/>`
    + `<path d="M430 660 L720 806 M520 742 L742 880" stroke="#ffd2ad" stroke-opacity=".22" stroke-width="2.5" fill="none"/><circle cx="291" cy="469" r="5" fill="#fff2d8"/>`;
  return { width: w, height: h, tint: "#7f5671", svg: svg(w, h, defs, body) };
}

function nightCity(): Scene {
  const w = 1200, h = 750, r = dice(5), cx = 700, cy = 420;
  const defs = down("sky", [[0, "#04060f"], [0.2, "#0a1230"], [0.27, "#1d2c5c"], [0.29, "#0b1026"], [1, "#04050c"]]) + glow("g", [[0, "#ffcf8a", 0.75], [0.35, "#ff9f4a", 0.28], [1, "#ff8a3a", 0]]) + glow("g2", [[0, "#9fd4ff", 0.4], [1, "#6aa8ff", 0]]) + blur("b", 14) + blur("s", 1.4);
  let lights = "", roads = "";
  // Roads out of the centre and rings around it, flattened as they look from a window.
  for (let i = 0; i < 17; i++) {
    const a = (i / 17) * Math.PI * 2 + (r() - 0.5) * 0.34, len = 260 + r() * 500, bend = (r() - 0.5) * 1.1;
    const at = (t: number): [number, number] => [cx + Math.cos(a + bend * t) * len * t, cy + Math.sin(a + bend * t) * len * t * 0.42];
    const pts = Array.from({ length: 22 }, (_, k) => at(k / 21)).filter(([, y]) => y > 222);
    if (pts.length > 2) roads += `<polyline points="${pts.map(([x, y]) => `${n(x)},${n(y)}`).join(" ")}"/>`;
    for (const t of Array.from({ length: 46 }, () => r())) { const [x, y] = at(t); if (y > 226) lights += `<circle cx="${n(x)}" cy="${n(y)}" r="${n(0.8 + (1 - t) * 1.9)}" fill="${r() < 0.72 ? "#ffc779" : "#fff3dc"}" opacity="${n(0.55 + r() * 0.45)}"/>`; }
  }
  const rings = [70, 140, 228, 330].map((q) => `<ellipse cx="${cx}" cy="${cy}" rx="${q}" ry="${q * 0.42}"/>`).join("");
  for (let i = 0; i < 1500; i++) {
    const a = r() * Math.PI * 2, d = 560 * r() ** 1.7, x = cx + Math.cos(a) * d * 1.15, y = cy + Math.sin(a) * d * 0.46;
    // The river stays dark.
    if (y < 228 || Math.abs(y - (300 + (x - 100) * 0.26 + Math.sin(x / 120) * 26)) < 15) continue;
    lights += `<circle cx="${n(x)}" cy="${n(y)}" r="${n(0.6 + r() * 1.5)}" fill="${["#ffc779", "#ffb057", "#fff1d6", "#bfe3ff", "#ffd9a0"][Math.floor(r() * 5)]}" opacity="${n(0.4 + r() * 0.6)}"/>`;
  }
  let far = "";
  for (let i = 0; i < 170; i++) far += `<circle cx="${n(r() * w)}" cy="${n(216 + r() ** 2 * 60)}" r="${n(0.5 + r() * 0.8)}" fill="#ffd49a" opacity="${n(0.25 + r() * 0.5)}"/>`;
  let stars = "";
  for (let i = 0; i < 70; i++) stars += `<circle cx="${n(r() * w)}" cy="${n(r() * 165)}" r="${n(0.5 + r() * 0.9)}" fill="#dfe9ff" opacity="${n(0.2 + r() * 0.6)}"/>`;
  const river = "M-20 268 C120 262 220 372 360 356 C520 340 620 474 790 482 C950 490 1040 566 1220 610";
  const body = `<rect width="${w}" height="${h}" fill="url(#sky)"/>${stars}<ellipse cx="${cx}" cy="${cy}" rx="620" ry="250" fill="url(#g)"/><ellipse cx="420" cy="520" rx="330" ry="130" fill="url(#g2)"/>${far}`
    + `<g fill="none" stroke="#ff9d45" stroke-width="2" filter="url(#s)"><g opacity=".38">${roads}</g><g opacity=".2">${rings}</g></g>`
    + `<path d="${river}" fill="none" stroke="#050813" stroke-width="22" stroke-linecap="round"/><path d="${river}" fill="none" stroke="#33508a" stroke-opacity=".35" stroke-width="5"/>${lights}`
    + `<circle cx="${cx}" cy="${cy}" r="36" fill="#ffe2b0" opacity=".55" filter="url(#b)"/>`
    + `<path d="M-10 770 L-10 672 C260 640 460 690 640 770 Z" fill="#05070f"/><path d="M-10 672 C260 640 460 690 640 770" fill="none" stroke="#5a7bb5" stroke-opacity=".5" stroke-width="2"/><circle cx="196" cy="664" r="4" fill="#ff5a5a"/><circle cx="196" cy="664" r="16" fill="#ff5a5a" opacity=".22"/>`;
  return { width: w, height: h, tint: "#241f26", svg: svg(w, h, defs, body) };
}

function cloudTops(): Scene {
  const w = 1000, h = 1000, r = dice(23);
  const defs = down("sky", [[0, "#0b3f8f"], [0.45, "#3f8fdc"], [0.72, "#a9d8f5"], [1, "#e9f6fb"]]) + `<radialGradient id="puff" cx=".36" cy=".26" r=".85">${stops([[0, "#ffffff"], [0.5, "#f4f9ff"], [0.82, "#c3d8ee"], [1, "#9cb9da"]])}</radialGradient>` + down("floor", [[0, "#ffffff"], [0.4, "#dcebf8"], [1, "#8fb2d8"]]) + blur("b", 9) + blur("s", 2) + blur("t", 5);
  // A tower of cloud: the same lumps three times, in shade, half light and full sun, each a little nearer the light.
  const tower = (x: number, y: number, size: number) => {
    const lumps = Array.from({ length: 34 }, () => { const t = r(), wide = size * (0.95 - t * 0.6) * (1 + 0.22 * Math.sin(t * 9)); return [x + (r() * 2 - 1) * wide, y - t * size * 1.9, size * (0.4 - t * 0.2) * (0.7 + r() * 0.6)] as const; });
    const layer = (dx: number, dy: number, k: number, fill: string) => `<g fill="${fill}">${lumps.map(([a, b, q]) => `<circle cx="${n(a + dx * q)}" cy="${n(b + dy * q)}" r="${n(q * k)}"/>`).join("")}</g>`;
    return layer(0.12, 0.16, 1.06, "#8fb0d6") + layer(0, 0, 0.98, "#c9dcf0") + layer(-0.16, -0.18, 0.8, "#edf5fd") + layer(-0.26, -0.3, 0.54, "#ffffff");
  };
  const body = `<rect width="${w}" height="${h}" fill="url(#sky)"/><g filter="url(#b)" opacity=".7"><path d="M-40 210 C240 150 520 190 1040 96" stroke="#ffffff" stroke-width="13" fill="none" opacity=".6"/><path d="M-40 260 C300 214 640 236 1040 170" stroke="#ffffff" stroke-width="7" fill="none" opacity=".5"/></g>`
    + `<g opacity=".55" filter="url(#t)">${tower(150, 700, 88)}${tower(842, 690, 74)}</g>${bank(r, w, h, 700, 22, 60, "url(#floor)", 'filter="url(#t)"')}${bank(r, w, h, 744, 48, 104, "#eaf4fc", 'opacity=".9"')}`
    + `<g filter="url(#t)">${tower(640, 830, 178)}${tower(250, 872, 134)}</g>${bank(r, w, h, 868, 58, 150, "#ffffff", 'opacity=".95" filter="url(#s)"')}${bank(r, w, h, 936, 50, 190, "#d5e6f5", 'filter="url(#s)"')}`
    + `<g transform="translate(236 330) rotate(8)" fill="#12386f"><path d="M-46 0 C-20 -6 26 -6 46 0 C26 5 -20 6 -46 0 Z"/><path d="M6 0 L-16 26 L-25 26 L-12 0 Z M6 -1 L-12 -20 L-20 -20 L-10 -1 Z M-38 0 L-50 -14 L-56 -14 L-50 0 Z"/></g><path d="M176 322 L-20 296" stroke="#fff" stroke-width="5" opacity=".75" filter="url(#s)"/>`;
  return { width: w, height: h, tint: "#7ba7d8", svg: svg(w, h, defs, body) };
}

function tailAtGate(): Scene {
  const w = 800, h = 1000, r = dice(41);
  const defs = down("sky", [[0, "#0f3a46"], [0.4, "#2f7d7c"], [0.62, "#e7b679"], [0.7, "#f6d9a6"]]) + down("ground", [[0, "#3b4c55"], [0.5, "#22313a"], [1, "#101a21"]])
    + `<linearGradient id="fin" x1="0" y1="0" x2="1" y2="1">${stops([[0, "#ffd35c"], [0.5, "#f08a3c"], [1, "#c8432f"]])}</linearGradient>` + down("hull", [[0, "#fdfbf5"], [0.55, "#dfe4e4"], [1, "#8a9a9f"]]) + down("glass", [[0, "#17323c"], [1, "#3d6a6d"]]) + blur("b", 10) + blur("s", 3)
    + `<clipPath id="f"><path d="M318 208 L452 196 C494 330 542 480 606 624 L250 624 C330 540 344 380 318 208 Z"/></clipPath>`;
  const plane = `<path d="M-20 612 C140 590 330 584 520 604 C640 616 722 644 772 676 C700 726 560 742 420 744 L-20 748 Z" fill="url(#hull)"/><path d="M-20 700 C200 708 480 712 730 692 C660 732 540 742 420 744 L-20 748 Z" fill="#6f8389" opacity=".5"/>`
    + `<path d="M318 208 L452 196 C494 330 542 480 606 624 L250 624 C330 540 344 380 318 208 Z" fill="url(#fin)"/><g clip-path="url(#f)"><path d="M240 520 C380 470 470 380 520 250 L640 250 L640 420 C560 520 420 600 260 640 Z" fill="#fff" opacity=".18"/><path d="M300 470 C400 440 470 360 500 250" stroke="#fff6df" stroke-width="16" fill="none"/><path d="M300 512 C430 476 520 384 556 262" stroke="#fff6df" stroke-width="7" fill="none" opacity=".8"/><path d="M438 200 C482 340 530 480 596 630" stroke="#7d2a22" stroke-width="5" fill="none" opacity=".5"/></g>`
    + `<path d="M520 640 L742 566 L792 572 L668 668 Z" fill="#c9d2d3"/><path d="M520 640 L742 566 L752 568 L560 652 Z" fill="#fff" opacity=".7"/>`
    + Array.from({ length: 9 }, (_, i) => `<rect x="${18 + i * 34}" y="640" width="13" height="20" rx="6" fill="${i % 4 === 1 ? "#ffd98c" : "#2c4a55"}"/>`).join("");
  let lamps = "";
  for (let i = 0; i < 26; i++) lamps += `<circle cx="${n(r() * w)}" cy="${n(742 + r() * 20)}" r="${n(1.2 + r() * 1.8)}" fill="${r() < 0.5 ? "#7fe3ff" : "#ffd27a"}"/>`;
  const body = `<rect width="${w}" height="${h}" fill="url(#sky)"/><g filter="url(#b)" opacity=".55"><ellipse cx="620" cy="560" rx="260" ry="26" fill="#ffd9a0"/><ellipse cx="150" cy="470" rx="240" ry="16" fill="#f0b98a"/><ellipse cx="560" cy="330" rx="200" ry="11" fill="#7fb9b2"/></g>`
    + `<path d="M560 756 V520 L800 486 V756 Z" fill="url(#glass)"/><path d="M560 578 L800 552 M560 636 L800 620 M620 756 V512 M680 756 V503 M740 756 V495" stroke="#a9cfcb" stroke-opacity=".35" stroke-width="3"/><path d="M560 520 L800 486 V474 L548 510 Z" fill="#0c2229"/><g fill="#ffd98c" opacity=".85"><rect x="630" y="650" width="40" height="34"/><rect x="750" y="588" width="40" height="26"/><rect x="690" y="700" width="40" height="34"/></g>`
    + `<rect y="752" width="${w}" height="250" fill="url(#ground)"/>${lamps}${plane}<path d="M196 744 V792 M560 742 V776" stroke="#18242b" stroke-width="13"/><g fill="#0d161b"><circle cx="184" cy="796" r="20"/><circle cx="212" cy="796" r="20"/></g>`
    + `<g transform="translate(0 1530) scale(1 -.92)" opacity=".26" filter="url(#s)">${plane}</g><path d="M-10 912 L820 846 L820 856 L-10 926 Z" fill="#f3c24a" opacity=".8"/><path d="M-10 978 L820 898" stroke="#e9f3f2" stroke-opacity=".35" stroke-width="4"/>`;
  return { width: w, height: h, tint: "#5f716a", svg: svg(w, h, defs, body) };
}

function snowPeaks(): Scene {
  const w = 1200, h = 750, r = dice(8);
  const defs = down("sky", [[0, "#26305f"], [0.35, "#6a6db0"], [0.6, "#e7a7b8"], [0.75, "#fbd9c4"]]) + down("m1", [[0, "#d9b3c8"], [1, "#a8a3cc"]]) + down("m2", [[0, "#ffe3d6"], [0.5, "#d3c4de"], [1, "#8f97c6"]]) + down("m3", [[0, "#ffffff"], [0.35, "#e6e6f5"], [1, "#6a78ab"]]) + down("mist", [[0, "#f3dbe0", 0], [0.6, "#f1dfe8", 0.85], [1, "#dcd8ec", 0]]) + ["#8f8fc0", "#7480b8", "#3f5089"].map((c, i) => down(`s${i + 1}`, [[0, c], [0.35, c, 0.9], [0.95, c, 0]])).join("") + blur("b", 16);
  const body = `<rect width="${w}" height="${h}" fill="url(#sky)"/><circle cx="892" cy="150" r="30" fill="#fff4e6" opacity=".92"/><circle cx="905" cy="143" r="28" fill="#535c9a" opacity=".55"/>`
    + range(r, w, h, 470, 130, 190, "url(#m1)", "url(#s1)") + `<rect y="400" width="${w}" height="120" fill="url(#mist)" filter="url(#b)"/>`
    + range(r, w, h, 590, 270, 330, "url(#m2)", "url(#s2)") + `<rect y="510" width="${w}" height="130" fill="url(#mist)" filter="url(#b)"/>`
    + range(r, w, h, 780, 380, 520, "url(#m3)", "url(#s3)") + bank(r, w, h, 722, 26, 120, "#f3e6ee", 'opacity=".9" filter="url(#b)"');
  return { width: w, height: h, tint: "#8682ae", svg: svg(w, h, defs, body) };
}

function coastline(): Scene {
  const w = 1000, h = 1000, r = dice(77);
  const shore = "M600 -20 C520 120 690 210 640 340 C594 460 420 470 392 600 C366 724 520 780 470 900 C452 950 420 980 410 1020";
  const land = `${shore} L1020 1020 L1020 -20 Z`;
  const defs = `<linearGradient id="sea" x1="0" y1="0" x2="1" y2=".25">${stops([[0, "#06395c"], [0.45, "#0b6f8f"], [0.75, "#1fb0ae"], [1, "#7fe0c8"]])}</linearGradient><linearGradient id="land" x1="0" y1="0" x2="1" y2="1">${stops([[0, "#6f9a4b"], [0.5, "#3f7a46"], [1, "#25573c"]])}</linearGradient>` + blur("b", 16) + blur("s", 2.5) + `<clipPath id="l"><path d="${land}"/></clipPath>`;
  let trees = "", waves = "", fields = "";
  for (let i = 0; i < 260; i++) { const x = 470 + r() * 540, y = r() * h; trees += `<circle cx="${n(x)}" cy="${n(y)}" r="${n(6 + r() * 17)}" fill="${["#2c6a3e", "#4b8a48", "#1f5236", "#76a552"][Math.floor(r() * 4)]}" opacity="${n(0.45 + r() * 0.4)}"/>`; }
  for (let i = 0; i < 44; i++) { const x = r() * 400, y = r() * h, l = 24 + r() * 60; waves += `<path d="M${n(x)} ${n(y)} q${n(l / 2)} ${n(-5 - r() * 6)} ${n(l)} 0" stroke="#d9fbf5" stroke-opacity="${n(0.12 + r() * 0.25)}" stroke-width="2.5" fill="none"/>`; }
  for (const [x, y, c] of [[800, 130, "#d8c46a"], [890, 150, "#a9b956"], [820, 226, "#c79f55"], [912, 250, "#8fae55"], [840, 700, "#d3bd68"], [930, 740, "#9fb558"], [868, 800, "#b98f4e"]] as const) fields += `<rect x="${x}" y="${y}" width="84" height="70" rx="5" fill="${c}" transform="rotate(12 ${x} ${y})"/>`;
  const body = `<rect width="${w}" height="${h}" fill="url(#sea)"/><path d="${shore}" stroke="#8ff0db" stroke-width="180" stroke-opacity=".34" fill="none" filter="url(#b)"/><path d="${shore}" stroke="#c9fbea" stroke-width="84" stroke-opacity=".5" fill="none" filter="url(#b)"/>${waves}`
    + `<path d="${land}" fill="url(#land)"/><g clip-path="url(#l)">${trees}${fields}<path d="${shore}" stroke="#f4dfae" stroke-width="86" fill="none"/><path d="${shore}" stroke="#e0c083" stroke-width="28" fill="none" transform="translate(36 0)" opacity=".7" filter="url(#s)"/><path d="M1010 420 C860 440 800 520 720 540 C640 560 610 640 640 760 C660 840 640 930 600 1010" stroke="#f3ead2" stroke-width="7" fill="none" opacity=".9"/></g>`
    + `<path d="${shore}" stroke="#fff" stroke-width="13" fill="none" opacity=".92" filter="url(#s)"/><path d="${shore}" stroke="#fff" stroke-width="5" fill="none" opacity=".6" transform="translate(-34 6)" stroke-dasharray="90 26 140 40"/>`
    + `<g><path d="M250 300 L120 372 M250 300 L138 402" stroke="#fff" stroke-width="5" opacity=".55" filter="url(#s)"/><path d="M262 292 L240 298 L246 312 Z" fill="#fff"/><path d="M196 742 l22 -7 l-5 15 z" fill="#fff"/><path d="M196 746 L120 778" stroke="#fff" stroke-width="4" opacity=".5" filter="url(#s)"/></g>`
    + `<g fill="#fff" opacity=".82" filter="url(#b)"><ellipse cx="150" cy="90" rx="170" ry="46"/><ellipse cx="290" cy="126" rx="120" ry="34"/><ellipse cx="900" cy="930" rx="190" ry="48"/></g>`;
  return { width: w, height: h, tint: "#478478", svg: svg(w, h, defs, body) };
}

export const SCENES = { sunriseWing: sunriseWing(), nightCity: nightCity(), cloudTops: cloudTops(), tailAtGate: tailAtGate(), snowPeaks: snowPeaks(), coastline: coastline() };
export type SceneName = keyof typeof SCENES;
