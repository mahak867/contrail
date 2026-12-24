// "What's that plane?": where each plane is in the sky over a place, and how the chart draws it. The same maths and
// tables as the phone app (SkyGeometry, SkyChart and SkyPlaneGroup in Contrail/Services), with no browser parts.
import { AIRLINES } from "../core/airlines";
import { phase, positionEstimate, telemetry } from "../core/clock";
import { bearing, destination, distanceKm, EARTH_KM, sunAltitude, type Coord } from "../core/geo";
import type { Flight, Secs } from "../core/models";

/** One aircraft as /data/live/planes sends it (Plane in worker/live.ts). */
export interface Plane {
  hex: string; callsign: string | null; lat: number; lon: number; altitudeFt: number | null; onGround: boolean; speedKt: number | null; track: number | null;
  climbFpm: number | null; type: string | null; registration: string | null; category: string | null; military: boolean; squawk: string | null; seenAt: Secs;
}
export type Band = "low" | "mid" | "high" | "unknown";
export type Size = "light" | "regional" | "narrow" | "wide";
export type Kind = "airliner" | "business" | "private" | "helicopter" | "military" | "other";
export interface TrailPoint { lat: number; lon: number; altitudeFt: number | null; t: Secs }
export interface Sighting {
  id: string; plane: Plane; name: string;
  /** Along the ground, km. */
  km: number;
  bearing: number;
  /** Degrees above the horizon: 90 is straight up. */
  up: number;
  band: Band; size: Size; kind: Kind; airline?: string;
  /** The person's own flight, when this is it. */
  own?: Flight;
  /** Placed from the flight's times, not from a position the plane sent. */
  estimated: boolean;
  trail: TrailPoint[];
}

const rad = (d: number) => (d * Math.PI) / 180, deg = (r: number) => (r * 180) / Math.PI;
const mod = (a: number, n: number) => ((a % n) + n) % n;
export const RANGE_KM = 25 * 1.852;
/** A position older than this is left out: the plane has moved on. */
export const MAX_AGE = 60;
const MAX_GLIDE = 30;

// --- Geometry ---------------------------------------------------------------------------------------------------

/** Height above the horizon on a round Earth, so far, low planes drop below it. */
export function elevation(km: number, altitudeFt: number): number {
  const a = Math.max(0, km) / EARTH_KM, r = EARTH_KM + altitudeFt * 0.0003048;
  const across = r * Math.sin(a), up = r * Math.cos(a) - EARTH_KM;
  return Math.abs(across) < 1e-9 && Math.abs(up) < 1e-9 ? 90 : deg(Math.atan2(up, across));
}
/** -180 to 180 from the way you face; negative is to your left. */
export const relative = (b: number, heading: number): number => { const d = mod(b - heading, 360); return d > 180 ? d - 360 : d; };
/** A place on a round chart: straight up in the middle, the horizon on the rim, the way you face at the top. */
export function chartPoint(b: number, up: number, heading: number, radius: number): { x: number; y: number } {
  const r = (radius * (90 - Math.min(90, Math.max(0, up)))) / 90, a = rad(relative(b, heading));
  return { x: r * Math.sin(a), y: -r * Math.cos(a) };
}
/** Where the plane is by now, carried on from its last position for up to half a minute. */
export function glide(p: Plane, t: Secs): Plane {
  const s = Math.min(MAX_GLIDE, Math.max(0, t - p.seenAt));
  if (!s || p.track === null || !p.speedKt || p.onGround) return p;
  return { ...p, ...destination(p, p.track, (p.speedKt * 1.852 * s) / 3600), altitudeFt: p.altitudeFt === null ? null : Math.max(0, p.altitudeFt + ((p.climbFpm ?? 0) * s) / 60) };
}
/** Where it will be `seconds` later at the same speed, track and climb. */
export function ahead(p: Plane, seconds: number): Plane | null {
  if (p.track === null || !p.speedKt || p.speedKt < 1) return null;
  return { ...p, ...destination(p, p.track, (p.speedKt * 1.852 * seconds) / 3600), altitudeFt: Math.max(0, (p.altitudeFt ?? 0) + ((p.climbFpm ?? 0) * seconds) / 60) };
}
export function seenFrom(at: Coord, p: Coord & { altitudeFt: number | null }): { km: number; bearing: number; up: number } {
  const km = distanceKm(at, p);
  return { km, bearing: km < 0.001 ? 0 : bearing(at, p), up: elevation(km, p.altitudeFt ?? 0) };
}

// --- What kind of plane -----------------------------------------------------------------------------------------

export const band = (ft: number | null): Band => (ft === null ? "unknown" : ft < 10_000 ? "low" : ft <= 25_000 ? "mid" : "high");
export const BAND_LABEL: Record<Band, string> = { low: "Under 10,000 ft", mid: "10,000 to 25,000 ft", high: "Over 25,000 ft", unknown: "Height unknown" };
export const SIZE_LABEL: Record<Size, string> = { light: "Light aircraft", regional: "Regional or business", narrow: "Single-aisle", wide: "Twin-aisle" };
export const KIND_LABEL: Record<Kind, string> = { airliner: "Airliners", business: "Business", private: "Private", helicopter: "Helicopters", military: "Military", other: "Other" };
export const MARK_SIZE: Record<Size, number> = { light: 18, regional: 23, narrow: 27, wide: 33 };

const words = (s: string) => new Set(s.split(" "));
const starts = (s: string) => { const list = s.split(" "); return (t: string) => list.some((x) => t.startsWith(x)); };
const WIDE = words("A306 A30B A310 A3ST A124 A225 B701 B703 BLCF C5 C5M C17 DC10 IL62 IL76 IL86 IL96 KC10 L101 MD11 B52"), WIDE_START = starts("B74 B76 B77 B78 A33 A34 A35 A38");
const REGIONAL = words("B190 B461 B462 B463 D328 J328 F27 F50 F70 F100 JS31 JS32 JS41 SB20 SF34 SU95 RJ70 RJ85 RJ1H AN24 AN26 AN72 AN148 Y12 GLEX GL5T GL7T G280 F2TH F900 PC24 HDJT BE40 PRM1 H25B E50P E55P E545 E550 ASTR GALX C750");
const REGIONAL_START = starts("E13 E14 E17 E19 E29 E75 CRJ AT4 AT7 DH8 GLF CL3 CL6 FA LJ C25 C50 C51 C52 C55 C56 C65 C68");
const NARROW_START = starts("A31 A32 A19N A20N A21N B73 B37 B38 B39 B3X B75 B71 B72 MD8 MD9 DC9 BCS C919 T204");
const LIGHT_START = starts("C1 C2 C3 C4 PA P28 P32 P46 SR2 DA4 DA2 DA6 BE M20 TBM PC6 PC7 PC9 PC12 AA5 R22 R44 R66 EC H1 H2 AS3 AS5 B06 B407 B429 A109 A119 A139 S76 AC DHC GA8 T206 T210 RV AT3 ULAC GLID BALL");
const clean = (s: string | null): string => (s ?? "").trim().toUpperCase();

/** The size a type code stands for, or undefined for one the lists don't know. */
export function knownSize(type: string | null): Size | undefined {
  const t = clean(type);
  if (!t) return undefined;
  if (WIDE.has(t) || WIDE_START(t)) return "wide";
  if (REGIONAL.has(t) || REGIONAL_START(t)) return "regional";
  if (NARROW_START(t)) return "narrow";
  return LIGHT_START(t) ? "light" : undefined;
}

const MILITARY = words("C17 C5 C5M C130 C30J C2 C27J C295 A400 KC10 KC46 K35R K35E KC35 E3CF E3TF E6 E8 P3 P8 RC35 B52 B1 B2 F15 F16 F18 F18S F22 F35 A10 T38 U2 MQ9 RQ4 V22 H47 H60 H64 UH60 CH47 AH64 EUFI RFAL TOR HAWK");
const HELICOPTER = words("R22 R44 R66 B06 B06T B105 B212 B222 B230 B407 B412 B427 B429 B430 B505 B525 EC20 EC25 EC30 EC35 EC45 EC55 EC75 H125 H130 H135 H145 H155 H160 H175 H215 H225 AS32 AS35 AS50 AS55 AS65 A109 A119 A139 A169 A189 S61 S76 S92 MD52 MD60 EXPL GAZL ALO3");
const BUSINESS = words("GLEX GL5T GL7T GL8T G150 G200 G280 GA5C GA6C GA7C GA8C F2TH F900 PC24 HDJT BE40 PRM1 H25B H25C E50P E55P E545 E550 E35L ASTR GALX SF50 EA50"), BUSINESS_START = starts("GLF CL30 CL35 CL60 LJ FA C25 C50 C51 C52 C55 C56 C65 C68 C70 C75");
const BUSINESS_OPERATORS = words("EJA EJM NJE LXJ VJT XOJ JTL FJO");
const airlineLetters = (callsign: string): string | undefined => /^([A-Z]{3})\d[A-Z0-9]{0,4}$/.exec(callsign)?.[1];

/** Military first (it may also be a helicopter), then helicopters, business jets, the type's size, what the
 *  transponder says it is, and last the callsign. The order follows OSIRIS's classifyFlight (MIT, see
 *  THIRD_PARTY_NOTICES.md); the type lists are Contrail's own. */
export function kindOf(p: Pick<Plane, "type" | "category" | "callsign" | "military">): Kind {
  const type = clean(p.type), cat = clean(p.category), call = clean(p.callsign).replace(/\s/g, ""), op = airlineLetters(call);
  if (p.military || MILITARY.has(type) || /^(RCH|REACH|EVAC|KING|DUKE|JAKE|CONVOY)\d/.test(call)) return "military";
  if (cat === "A7" || HELICOPTER.has(type)) return "helicopter";
  if (BUSINESS.has(type) || BUSINESS_START(type) || (op && BUSINESS_OPERATORS.has(op))) return "business";
  const size = knownSize(type);
  if (size) return size === "light" ? "private" : "airliner";
  if (cat === "A3" || cat === "A4" || cat === "A5") return "airliner";
  if (/^(A1|B[1-4])$/.test(cat)) return "private";
  if (cat === "A2") return op ? "airliner" : "private";
  if (op) return "airliner";
  return /^[A-Z0-9]{3,8}$/.test(call) ? "private" : "other";
}

const KINDS: Kind[] = ["airliner", "business", "private", "helicopter", "military", "other"];
/** The kinds that get a chip, with how many of each. None when all the planes are of one kind. */
export function kindChips(list: Sighting[]): { kind: Kind; count: number }[] {
  const all = KINDS.map((kind) => ({ kind, count: list.filter((s) => s.kind === kind).length })).filter((x) => x.count);
  return all.length < 2 ? [] : all.filter((x) => x.kind !== "other");
}

// --- The sky over a place ---------------------------------------------------------------------------------------

const byICAO = new Map(AIRLINES.filter((a) => a[1]).map((a) => [a[1], a[2]]));
/** "BAW012" and "BAW12" are the same callsign. */
export const plainCallsign = (s: string): string => s.toUpperCase().replace(/\s/g, "").replace(/^(\D+)0+(?=\d)/, "$1");
export function callsignsOf(f: Flight): Set<string> {
  const digits = /\d+/.exec(f.number.replace(/^\s*[A-Z0-9]{2}\s?/i, ""))?.[0] ?? "", out = new Set<string>();
  if (f.callsign) out.add(plainCallsign(f.callsign));
  if (digits) for (const a of [f.airlineIATA, AIRLINES.find((x) => x[0] === f.airlineIATA)?.[1]]) if (a) out.add(plainCallsign(a + digits));
  return out;
}

/** The planes over a place, nearest first, with the person's own flights in the air marked, or added where their
 *  position is only worked out from their times. */
export function overhead(at: Coord, planes: Plane[], t: Secs, flights: Flight[] = [], trails?: Map<string, TrailPoint[]>, airlines?: Record<string, string>): Sighting[] {
  const make = (p: Plane, own?: Flight, estimated = false): Sighting => {
    const call = clean(p.callsign), op = airlineLetters(call.replace(/\s/g, ""));
    return {
      id: p.hex, plane: p, name: call || p.registration || "No callsign", ...seenFrom(at, p), band: band(p.altitudeFt), size: knownSize(p.type) ?? "narrow", kind: kindOf(p),
      airline: own?.airlineName || (op ? (airlines?.[op] ?? byICAO.get(op)) : undefined), own, estimated, trail: trails?.get(p.hex) ?? [],
    };
  };
  const mine = flights.filter((f) => !f.friendName && phase(f, t) === "enRoute").map((f) => ({ f, calls: callsignsOf(f), found: false }));
  const out: Sighting[] = [];
  for (const raw of planes) {
    if (raw.onGround || t - raw.seenAt > MAX_AGE) continue;
    const p = glide(raw, t), hit = p.callsign ? mine.find((m) => m.calls.has(plainCallsign(p.callsign!))) : undefined;
    if (hit) hit.found = true;
    out.push(make(p, hit?.f));
  }
  for (const { f, found } of mine) {
    if (found) continue;
    const pos = positionEstimate(f, t), tele = telemetry(f, t);
    if (tele.altitudeFt < 100) continue;
    const km = distanceKm(pos.coord, f.arrival.airport);
    out.push(make({
      hex: `own-${f.id}`, callsign: f.callsign ?? f.number.replace(/\s/g, ""), lat: pos.coord.lat, lon: pos.coord.lon, altitudeFt: tele.altitudeFt, onGround: false, speedKt: tele.speedKt,
      track: km > 1 ? bearing(pos.coord, f.arrival.airport) : null, climbFpm: null, type: f.aircraft?.typeCode ?? null, registration: f.aircraft?.registration ?? null, category: null, military: false, squawk: null,
      seenAt: pos.isLive ? t - (pos.age ?? 0) : t,
    }, f, !pos.isLive));
  }
  return out.filter((s) => s.km <= RANGE_KM).sort((a, b) => (Math.abs(a.km - b.km) > 0.01 ? a.km - b.km : b.up - a.up || a.id.localeCompare(b.id)));
}

/** The first plane that will pass nearly overhead within a minute and a half, and in how many seconds. */
export function passingSoon(at: Coord, list: Sighting[]): { id: string; seconds: number } | null {
  let best: { id: string; seconds: number } | null = null;
  for (const s of list) {
    if (s.km > 25 || s.up > 70) continue;
    for (let sec = 5; sec <= 90 && sec < (best?.seconds ?? 91); sec += 5) {
      const p = ahead(s.plane, sec);
      if (p && (p.altitudeFt ?? 0) > 1000 && seenFrom(at, p).up >= 70) { best = { id: s.id, seconds: sec }; break; }
    }
  }
  return best;
}

export type Light = "day" | "lowSun" | "twilight" | "night";
/** How light the sky is from the sun's height: the dark side of nautical twilight counts as night. */
export function lightAt(at: Coord, t: Secs): Light {
  const e = sunAltitude(at, t);
  return e >= 6 ? "day" : e >= 0 ? "lowSun" : e >= -12 ? "twilight" : "night";
}
export const LIGHT_LABEL: Record<Light, string> = { day: "Daylight", lowSun: "Low sun", twilight: "Twilight", night: "Night sky" };

// --- Words ------------------------------------------------------------------------------------------------------

export function upWords(up: number): string {
  if (up < 0) return "Below the horizon";
  if (up < 10) return "Just above the horizon";
  if (up < 30) return "Low in the sky";
  if (up < 60) return "Part way up";
  return up < 75 ? "High up" : "Nearly overhead";
}
/** A fist held out at arm's length covers about 10 degrees of sky. */
export function fists(up: number): string | null {
  const n = Math.round(up / 10);
  return n < 1 || n > 6 ? null : `about ${n} ${n === 1 ? "fist" : "fists"} above the horizon`;
}
export const climbWords = (fpm: number | null): string => (fpm === null ? "Unknown" : fpm > 200 ? "Climbing" : fpm < -200 ? "Descending" : "Level");
/** To the nearest hundred feet, as a plane reports it. */
export const roundFeet = (ft: number): number => Math.round(ft / 100) * 100;

// --- Drawing ----------------------------------------------------------------------------------------------------

/** The right half of each outline from nose to tail, in a square from -1 to 1, nose up. */
const HALF: Record<Size, [number, number][]> = {
  light: [[0, -0.92], [0.07, -0.86], [0.09, -0.7], [0.09, -0.4], [1, -0.4], [1, -0.17], [0.09, -0.17], [0.05, 0.6], [0.36, 0.64], [0.36, 0.84], [0.04, 0.84], [0, 0.9]],
  regional: [[0, -1], [0.05, -0.92], [0.08, -0.8], [0.08, -0.12], [0.9, 0.1], [0.9, 0.2], [0.08, 0.15], [0.07, 0.72], [0.34, 0.86], [0.34, 0.94], [0.05, 0.9], [0, 0.98]],
  narrow: [[0, -1], [0.06, -0.93], [0.09, -0.82], [0.09, -0.18], [0.94, 0.22], [0.94, 0.3], [0.09, 0.12], [0.08, 0.62], [0.38, 0.82], [0.38, 0.9], [0.06, 0.84], [0, 0.98]],
  wide: [[0, -1], [0.08, -0.93], [0.12, -0.8], [0.12, -0.2], [1, 0.28], [1, 0.36], [0.12, 0.14], [0.1, 0.64], [0.42, 0.84], [0.42, 0.92], [0.07, 0.86], [0, 0.98]],
};
const box = (x: number, y: number, w: number, h: number) => `M${x - w / 2} ${y - h / 2}h${w}v${h}h${-w}Z`;
const PODS: Record<Size, string> = {
  light: box(0, -0.95, 0.44, 0.05), regional: box(0.15, 0.5, 0.09, 0.22) + box(-0.15, 0.5, 0.09, 0.22),
  narrow: box(0.34, -0.12, 0.08, 0.2) + box(-0.34, -0.12, 0.08, 0.2), wide: box(0.42, -0.1, 0.11, 0.24) + box(-0.42, -0.1, 0.11, 0.24),
};
/** The whole outline with its engines, as an SVG path. */
export const OUTLINE = Object.fromEntries(Object.entries(HALF).map(([k, half]) => [k, `M${[...half, ...half.slice(1, -1).reverse().map(([x, y]) => [-x, y])].map((p) => p.join(" ")).join("L")}Z${PODS[k as Size]}`])) as Record<Size, string>;

export interface LabelItem { id: string; x: number; y: number; w: number; r: number }
interface Box { x: number; y: number; w: number; h: number }
const hits = (a: Box, b: Box) => Math.abs(a.x - b.x) < (a.w + b.w) / 2 && Math.abs(a.y - b.y) < (a.h + b.h) / 2;
/** Middles for labels of height `h` so none covers another or a plane, trying eight spots round each. The first in
 *  the list choose first; one with no clear spot is left out. */
export function placeLabels(items: LabelItem[], h: number, reach: number, taken: Box[] = []): Map<string, { x: number; y: number }> {
  const busy = [...taken, ...items.map((i) => ({ x: i.x, y: i.y, w: i.r * 2, h: i.r * 2 }))], out = new Map<string, { x: number; y: number }>();
  for (const i of items) {
    const m = i.r + 2, dy = m + h / 2, dx = m + i.w / 2, side = i.w / 2 + 2;
    for (const [x, y] of [[0, dy], [0, -dy], [dx, 0], [-dx, 0], [side, dy], [-side, dy], [side, -dy], [-side, -dy]] as const) {
      const b = { x: i.x + x, y: i.y + y, w: i.w, h };
      if (Math.abs(b.x) + b.w / 2 > reach || Math.abs(b.y) + h / 2 > reach || busy.some((o) => hits(o, b))) continue;
      busy.push(b); out.set(i.id, { x: b.x, y: b.y });
      break;
    }
  }
  return out;
}

// --- Live positions ---------------------------------------------------------------------------------------------

/** Seconds until the next question: 5 while answers come, then longer after each failure, up to a minute. */
export const nextAsk = (failures: number): number => Math.min(60, 5 * 2 ** failures);
/** About a kilometre: all a question about the planes over you needs to say. */
export const roundSpot = (c: Coord): Coord => ({ lat: Math.round(c.lat * 100) / 100, lon: Math.round(c.lon * 100) / 100 });
/** Adds an answer to the trails and drops what is older than two minutes. */
export function growTrails(trails: Map<string, TrailPoint[]>, planes: Plane[], t: Secs): void {
  for (const p of planes) {
    const line = trails.get(p.hex) ?? [], last = line.at(-1);
    if (!last || (p.seenAt > last.t && distanceKm(last, p) > 0.05)) line.push({ lat: p.lat, lon: p.lon, altitudeFt: p.altitudeFt, t: p.seenAt });
    trails.set(p.hex, line);
  }
  for (const [hex, line] of trails) { const keep = line.filter((x) => t - x.t < 120); if (keep.length) trails.set(hex, keep); else trails.delete(hex); }
}

// --- Compass ----------------------------------------------------------------------------------------------------

/** The way the top of the screen points, from a phone's orientation event; null when it can't tell north. */
export function headingFrom(e: { alpha: number | null; absolute?: boolean; webkitCompassHeading?: number }, screenAngle: number): number | null {
  if (typeof e.webkitCompassHeading === "number" && e.webkitCompassHeading >= 0) return mod(e.webkitCompassHeading + screenAngle, 360);
  return e.absolute && e.alpha !== null ? mod(360 - e.alpha + screenAngle, 360) : null;
}
/** Part of the way from one heading to another, the short way round, to steady a jittery compass. */
export const turnTowards = (from: number, to: number, share: number): number => mod(from + relative(to, from) * share, 360);

// --- Sample sky -------------------------------------------------------------------------------------------------

/** Made-up airlines for made-up planes: nothing here is or was a real flight. */
export const SAMPLE_AIRLINES: Record<string, string> = { VLA: "Vela Airlines", HLN: "Halcyon", CBX: "Cobalt Air" };
type Made = [call: string, type: string, reg: string, altitudeFt: number, climbFpm: number, speedKt: number, track: number, /** Kilometres to the side of you at its nearest. */ side: number, start: number, category?: string];
const MADE: Made[] = [
  ["VLA204", "B789", "CT-VLA", 14_000, 1400, 330, 288, 9, 70], ["HLN88", "A21N", "CT-HLN", 6800, -900, 230, 96, -2, 22], ["CBX515", "E75L", "CT-CBX", 23_000, -1100, 390, 205, 17, 96],
  ["VLA77", "A359", "CT-VLB", 37_000, 0, 480, 62, -12, 40], ["HLN431", "B38M", "CT-HLC", 35_000, 0, 455, 180, 17, 84], ["CTPIP", "C172", "CT-PIP", 2400, 0, 105, 340, -7, 50, "A1"],
  ["CTLIF", "EC35", "CT-LIF", 1500, 0, 100, 128, 12, 75, "A7"], ["CTBIZ", "GLF6", "CT-BIZ", 19_000, 1900, 410, 24, 19, 30], ["CTGRD", "C30J", "CT-GRD", 11_500, 0, 290, 262, -23, 58],
  ["CBX907", "AT76", "CT-CBY", 8200, 700, 210, 155, -14, 12], ["VLA9", "B77W", "CT-VLC", 31_000, 500, 470, 318, 27, 64],
];
const LAP_KM = 100;
function madePlane(at: Coord, m: Made, i: number, t: Secs): Plane & { along: number } {
  const [callsign, type, registration, mid, climbFpm, speedKt, track, side, start, category] = m;
  // Each flies a straight line past the place, over and over, joining and leaving outside the chart.
  const kms = (speedKt * 1.852) / 3600, along = mod(start + kms * t, LAP_KM) - LAP_KM / 2;
  const c = destination(destination(at, track + 90, side), track, along);
  return { hex: `sample-${i}`, callsign, ...c, altitudeFt: Math.max(900, mid + (climbFpm * along) / kms / 60), onGround: false, speedKt, track, climbFpm, type, registration, category: category ?? null, military: type === "C30J", squawk: null, seenAt: t, along };
}
export function sampleSky(at: Coord, t: Secs): { planes: Plane[]; trails: Map<string, TrailPoint[]> } {
  const trails = new Map<string, TrailPoint[]>();
  const planes = MADE.map((m, i) => {
    const p = madePlane(at, m, i, t);
    trails.set(p.hex, Array.from({ length: 12 }, (_, n) => t - (12 - n) * 10).map((s) => ({ ...madePlane(at, m, i, s), t: s })).filter((x) => x.along < p.along));
    return p;
  });
  return { planes, trails };
}
