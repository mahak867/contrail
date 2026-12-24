// Flight numbers as people type them (FlightNumber in Contrail/Data/FlightDataProvider.swift).

export function parseNumber(raw: string): { airline: string; number: string } | null {
  const s = raw.toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (!/^([A-Z0-9]{2}[A-Z]?)([0-9]{1,4})[A-Z]?$/.test(s)) return null;
  const airline = s.slice(0, s.length >= 4 && /[A-Z]/.test(s[2]!) ? 3 : 2);
  if (!/[A-Z]/.test(airline)) return null;
  const digits = s.slice(airline.length).replace(/\D/g, "").replace(/^0+(?=\d)/, "");
  return digits ? { airline, number: digits } : null;
}
/** "ua0841" becomes "UA 841". */
export const displayNumber = (raw: string): string => { const p = parseNumber(raw); return p ? `${p.airline} ${p.number}` : raw.toUpperCase(); };
/** "UA 0841" becomes "UA841". */
export const compactNumber = (raw: string): string => { const p = parseNumber(raw); return p ? p.airline + p.number : raw.toUpperCase().replace(/ /g, ""); };
