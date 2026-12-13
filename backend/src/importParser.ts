// Finds flights in the text of a forwarded booking email. A port of ImportParser.parseText in the app
// (Contrail/Services/ImportParser.swift): the same flight-number, airport, seat and booking-code rules.
// Dates: the app uses Apple's NSDataDetector; here a small reader covers the formats booking emails use
// (2025-01-15, 15 Jan 2025, 15JAN25, Jan 15, 2025, Wednesday 15 January, 15/01/2025).
// Times are kept as local wall-clock "HH:MM"; the app turns them into instants with the airport's time zone.

import { AIRPORT_CODES } from "./airports";

export interface EmailCandidate {
  /** Display form, e.g. "UA 841". */
  number: string;
  /** Local departure day, "YYYY-MM-DD". */
  date?: string;
  /** Local departure time, "HH:MM". */
  time?: string;
  /** Local arrival time, "HH:MM" (may be on the next day). */
  arrivalTime?: string;
  from?: string;
  to?: string;
  seat?: string;
  bookingCode?: string;
}

export type DateOrder = "DMY" | "MDY";

/** Mirror of FlightNumber.parse: "ua841", "UA 0841", "BA-117" → ["UA", "841"]. */
export function parseFlightNumber(raw: string): { airline: string; number: string } | null {
  const s = raw.toUpperCase().replace(/[^A-Z0-9]/g, "");
  const m = /^([A-Z0-9]{2}[A-Z]?)([0-9]{1,4})[A-Z]?$/.exec(s);
  if (!m) return null;
  const chars = m[0];
  const airlineLen = chars.length >= 4 && /[A-Z]/.test(chars[2]) ? 3 : 2;
  const airline = chars.slice(0, airlineLen);
  if (!/[A-Z]/.test(airline)) return null;
  let num = chars.slice(airlineLen).replace(/[^0-9]/g, "");
  while (num.startsWith("0") && num.length > 1) num = num.slice(1);
  return { airline, number: num };
}

// Same list as the app.
const IGNORE = new Set([
  "THE", "AND", "FOR", "YOU", "ARE", "NOT", "PNR", "REF", "USD", "EUR", "GBP", "INR", "PM", "AM", "SEAT", "GATE",
  "VIA", "NEW", "TBA", "TBD", "ETA", "ETD", "UTC", "GMT",
]);
// Words a loose "booking code" match can land on that are never a code.
const NOT_CODES = new Set(["NUMBER", "DETAIL", "STATUS", "PLEASE", "CHANGE", "MANAGE", "TICKET", "FLIGHT", "RECORD"]);

const MONTH = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?";
const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

interface FoundDate {
  index: number;
  end: number;
  date: string;
}

function pad(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function daysIn(y: number, m: number): number {
  return new Date(Date.UTC(y, m, 0)).getUTCDate();
}

function monthIndex(word: string): number {
  return MONTHS.indexOf(word.slice(0, 3).toLowerCase()) + 1;
}

/** A missing year is the one that puts the day closest to `now`, but never more than 60 days back. */
function inferYear(month: number, day: number, now: Date): number {
  const y = now.getUTCFullYear();
  const floor = now.getTime() - 60 * 86400_000;
  for (const cand of [y - 1, y, y + 1]) {
    if (Date.UTC(cand, month - 1, day) >= floor) return cand;
  }
  return y + 1;
}

function make(y: number | null, m: number, d: number, now: Date): string | null {
  if (m < 1 || m > 12 || d < 1) return null;
  let year = y ?? inferYear(m, d, now);
  if (year < 100) year += 2000;
  if (year < 1990 || year > 2100 || d > daysIn(year, m)) return null;
  return `${year}-${pad(m)}-${pad(d)}`;
}

/** Every date in `s`, in order of position. */
export function findDates(s: string, now: Date, order: DateOrder = "DMY"): FoundDate[] {
  const out: FoundDate[] = [];
  const taken: Array<[number, number]> = [];
  const add = (index: number, end: number, date: string | null) => {
    if (!date || taken.some(([a, b]) => index < b && end > a)) return;
    taken.push([index, end]);
    out.push({ index, end, date });
  };
  const rx = (src: string) => new RegExp(src, "gi");

  // 2025-01-15
  for (const m of s.matchAll(rx(String.raw`\b(\d{4})-(\d{1,2})-(\d{1,2})\b`))) {
    add(m.index!, m.index! + m[0].length, make(+m[1], +m[2], +m[3], now));
  }
  // 15 Jan 2025, 15-Jan-25, 15JAN25, 15th January, Wed 15 Jan
  for (const m of s.matchAll(rx(String.raw`\b(\d{1,2})(?:st|nd|rd|th)?[\s\-./]*(${MONTH})\b\.?(?:,?[\s\-./]*(\d{4}|\d{2})(?![:h]\d)\b)?`))) {
    add(m.index!, m.index! + m[0].length, make(m[3] ? +m[3] : null, monthIndex(m[2]), +m[1], now));
  }
  // Same, with no separator before a two-digit year: 15JAN25 (the \b above cannot split JAN25).
  for (const m of s.matchAll(rx(String.raw`\b(\d{1,2})(${MONTH})(\d{2})\b`))) {
    add(m.index!, m.index! + m[0].length, make(+m[3], monthIndex(m[2]), +m[1], now));
  }
  // Jan 15, 2025 / January 15 2025 / Jan 15
  for (const m of s.matchAll(rx(String.raw`\b(${MONTH})\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?![:h]\d)(?:,?\s+(\d{4})\b)?`))) {
    add(m.index!, m.index! + m[0].length, make(m[3] ? +m[3] : null, monthIndex(m[1]), +m[2], now));
  }
  // 15/01/2025 or 01/15/2025
  for (const m of s.matchAll(rx(String.raw`\b(\d{1,2})[/.](\d{1,2})[/.](\d{4}|\d{2})\b`))) {
    const a = +m[1], b = +m[2];
    let day = order === "DMY" ? a : b, month = order === "DMY" ? b : a;
    if (month > 12 && day <= 12) [day, month] = [month, day];
    add(m.index!, m.index! + m[0].length, make(+m[3], month, day, now));
  }
  return out.sort((x, y) => x.index - y.index);
}

/** Every clock time in `s` as "HH:MM": 13:30, 1:30 PM, 1 pm, 13h30. */
export function findTimes(s: string): Array<{ index: number; time: string }> {
  const out: Array<{ index: number; time: string }> = [];
  const rx = /\b(\d{1,2})(?:[:h](\d{2}))?(?:\s*([ap])\.?m\b\.?)?/gi;
  for (const m of s.matchAll(rx)) {
    const hasMinutes = m[2] !== undefined, meridiem = m[3]?.toLowerCase();
    // A bare number is only a time with am/pm after it.
    if (!hasMinutes && !meridiem) continue;
    let h = +m[1];
    const min = hasMinutes ? +m[2] : 0;
    if (min > 59) continue;
    if (meridiem) {
      if (h < 1 || h > 12) continue;
      if (meridiem === "p" && h < 12) h += 12;
      if (meridiem === "a" && h === 12) h = 0;
    } else if (h > 23) continue;
    out.push({ index: m.index!, time: `${pad(h)}:${pad(min)}` });
  }
  return out;
}

/** Plain text from an HTML email body: block tags become line breaks, everything else is dropped. */
export function htmlToText(html: string): string {
  return html
    .replace(/<(script|style|head)[\s\S]*?<\/\1>/gi, " ")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/(p|div|tr|li|h[1-6]|table|section)>/gi, "\n")
    .replace(/<\/(td|th)>/gi, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Math.min(+n, 0x10ffff)))
    .replace(/[ \t\r\f\v]+/g, " ")
    .replace(/\n\s*\n+/g, "\n");
}

/** `s` with every date replaced by spaces, so month names inside dates are not read as airport codes. */
function withoutDates(s: string, now: Date, order: DateOrder): string {
  let out = s;
  for (const d of findDates(s, now, order)) out = out.slice(0, d.index) + " ".repeat(d.end - d.index) + out.slice(d.end);
  return out;
}

export interface ParseOptions {
  now?: Date;
  dateOrder?: DateOrder;
  /** Stop after this many flights. */
  limit?: number;
}

/** Flights in free text: a flight number with two airport codes nearby, or on a line that says "flight". */
export function parseText(text: string, opts: ParseOptions = {}): EmailCandidate[] {
  const now = opts.now ?? new Date();
  const order = opts.dateOrder ?? "DMY";
  const limit = opts.limit ?? 20;
  const lines = text.split(/\r\n|\r|\n/);
  const flightRx = /\b((?:[A-Z][0-9]|[0-9][A-Z]|[A-Z]{2})[A-Z]?)\s?-?\s?([0-9]{1,4})\b/g;
  const codeRx = /\b([A-Z]{3})\b/g;
  const seatRx = /seat[^0-9]{0,6}([0-9]{1,2}[A-K])\b/i;
  const pnrRx = /(?:confirmation|booking|record locator|pnr|reference)(?:\s+(?:number|code|no\.?|#))?[^A-Z0-9]{0,20}([A-Z0-9]{6})\b/gi;

  let pnr: string | undefined;
  for (const m of text.matchAll(pnrRx)) {
    const code = m[1];
    if (code === code.toUpperCase() && !NOT_CODES.has(code)) { pnr = code; break; }
  }

  const out: EmailCandidate[] = [];
  const seen = new Set<string>();
  let lastDate: string | undefined;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const lineDates = findDates(line, now, order);
    if (lineDates.length) lastDate = lineDates[0].date;
    // Stricter than the app, because an email is long and wordy: the number must be written in capitals
    // ("on 3" and "Leg 1" are not flights), must not sit inside a date ("DXB 2025-02-10") and must not
    // be the booking code ("ABC123").
    for (const m of line.matchAll(flightRx)) {
      const parsed = parseFlightNumber(m[1] + m[2]);
      if (!parsed || IGNORE.has(parsed.airline)) continue;
      const start = m.index!, end = start + m[0].length;
      if (lineDates.some((d) => start < d.end && end > d.index)) continue;
      if (pnr && m[0].replace(/[^A-Z0-9]/g, "") === pnr) continue;
      // This line and the two around it hold the airports and the date. Unlike the app, codes on the
      // flight's own line come first, only words written in capitals count, and dates are blanked
      // out first, so "Leg 1" or "15 MAR" never become airports.
      const window = lines.slice(Math.max(0, i - 2), Math.min(lines.length, i + 3)).join(" ");
      const unique: string[] = [];
      for (const scope of [line, window]) {
        for (const c of withoutDates(scope, now, order).matchAll(codeRx)) {
          const code = c[1];
          if (!IGNORE.has(code) && AIRPORT_CODES.has(code) && !unique.includes(code)) unique.push(code);
        }
      }
      const hasContext = unique.length >= 2 || line.toLowerCase().includes("flight");
      if (!hasContext) continue;
      const windowDates = findDates(window, now, order);
      const date = windowDates[0]?.date ?? lastDate;
      const display = `${parsed.airline} ${parsed.number}`;
      const key = display + (date ?? "");
      if (seen.has(key)) continue;
      seen.add(key);
      // Times on the flight's own line, after its number: the first is departure, the second arrival.
      const after = line.slice(m.index! + m[0].length);
      const dateSpans = findDates(after, now, order);
      const times = findTimes(after).filter((t) => !dateSpans.some((d) => t.index >= d.index && t.index < d.end));
      const c: EmailCandidate = { number: display };
      if (date) c.date = date;
      if (times[0]) c.time = times[0].time;
      if (times[1]) c.arrivalTime = times[1].time;
      if (unique[0]) c.from = unique[0];
      if (unique[1]) c.to = unique[1];
      const seat = seatRx.exec(window)?.[1];
      if (seat) c.seat = seat.toUpperCase();
      if (pnr) c.bookingCode = pnr;
      out.push(c);
      if (out.length >= limit) return out;
    }
  }
  return out;
}
