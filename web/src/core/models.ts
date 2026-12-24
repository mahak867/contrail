// The flight as the phone app stores and syncs it (Shared/Models.swift). These types are the wire format: dates are
// seconds since 1970, optional fields are left out, and fields this file doesn't know are kept when a flight is
// edited here, so a browser never erases something a phone wrote.

/** Seconds since 1970. */
export type Secs = number;

export interface AirportRef {
  iata: string;
  icao: string;
  name: string;
  city: string;
  country: string;
  lat: number;
  lon: number;
  tz: string;
}

export const PHASES = ["scheduled", "checkIn", "boarding", "gateClosed", "taxiOut", "enRoute", "landed", "arrived", "cancelled", "diverted", "unknown"] as const;
export type FlightPhase = (typeof PHASES)[number];

export interface FlightEndpoint {
  airport: AirportRef;
  scheduled: Secs;
  revised?: Secs;
  actual?: Secs;
  /** Takeoff for departure, landing for arrival. */
  runway?: Secs;
  terminal?: string;
  gate?: string;
  baggageBelt?: string;
  checkInDesk?: string;
  runwayName?: string;
}

export interface AircraftInfo {
  registration?: string;
  icao24?: string;
  model?: string;
  typeCode?: string;
  ageYears?: number;
  firstFlight?: Secs;
  deliveryDate?: Secs;
  seats?: number;
  engines?: string;
  operatorName?: string;
  photoURL?: string;
  photoCredit?: string;
}

export interface LivePosition {
  lat: number;
  lon: number;
  altitudeFt?: number;
  groundSpeedKt?: number;
  trackDeg?: number;
  verticalRateFpm?: number;
  onGround: boolean;
  reportedAt: Secs;
  source: string;
}

export interface PlaneLeg {
  number: string;
  from: AirportRef;
  to: AirportRef;
  departureScheduled: Secs;
  departure: Secs;
  arrivalScheduled: Secs;
  arrival: Secs;
  phase: FlightPhase;
}

/** The plane that will fly this flight, on its way in. */
export interface InboundLeg {
  number: string;
  from: AirportRef;
  departure: Secs;
  departureScheduled: Secs;
  arrival: Secs;
  arrivalScheduled: Secs;
  phase: FlightPhase;
  position?: LivePosition;
  earlier?: PlaneLeg[];
}

export type EventKind =
  | "added" | "gateChange" | "terminalChange" | "delay" | "earlier" | "cancelled" | "diverted" | "aircraftChange"
  | "baggageBelt" | "departed" | "takeoff" | "landed" | "arrived" | "inboundLate" | "checkInOpen" | "boarding" | "note"
  | "tailAssigned" | "morningBrief" | "airportDisruption" | "scheduleChange" | "arrivalPattern";

export interface FlightEvent {
  id: string;
  date: Secs;
  kind: EventKind;
  message: string;
  short?: string;
}

export interface DelayForecast {
  expectedMinutes: number;
  /** On time (<15), 15-29, 30-59, 60+, cancelled. Sum to 1. */
  buckets: number[];
  reasons: string[];
  confidence: "low" | "medium" | "high";
  computedAt: Secs;
}

export type TrackedField = "depTime" | "arrTime" | "depGate" | "arrGate" | "depTerminal" | "arrTerminal" | "belt" | "status" | "position" | "aircraft";
export interface FieldStamp {
  source: string;
  observedAt: Secs;
  changedAt?: Secs;
}

export type DataSource = "live" | "manual" | "demo" | "imported";

export interface Flight {
  /** UUID in capitals, as Swift writes it. */
  id: string;
  number: string;
  airlineName: string;
  airlineIATA: string;
  callsign?: string;
  departure: FlightEndpoint;
  arrival: FlightEndpoint;
  phase: FlightPhase;
  phaseIsReported: boolean;
  aircraft?: AircraftInfo;
  position?: LivePosition;
  inbound?: InboundLeg;
  forecast?: DelayForecast;
  events: FlightEvent[];
  seat?: string;
  cabin?: string;
  bookingCode?: string;
  notes?: string;
  travelReason?: "personal" | "business" | "crew";
  source: DataSource;
  lastUpdated?: Secs;
  friendName?: string;
  divertedTo?: AirportRef;
  stamps?: Record<string, FieldStamp>;
  operatingNumber?: string;
  marketingNumbers?: string[];
  isCodeshared?: boolean;
  operatingVerified?: boolean;
  gateLog?: { side: string; gate: string; norm: string; at: Secs }[];
}

export const now = (): Secs => Date.now() / 1000;
export const uuid = (): string => crypto.randomUUID().toUpperCase();
export const code = (a: AirportRef): string => a.iata || a.icao;
/** Best-known gate time. */
export const best = (e: FlightEndpoint): Secs => e.actual ?? e.revised ?? e.scheduled;
/** Minutes late against the schedule; negative is early. */
export const delayMinutes = (e: FlightEndpoint): number => Math.round((best(e) - e.scheduled) / 60);
export const hasDeparted = (p: FlightPhase): boolean => ["taxiOut", "enRoute", "landed", "arrived", "diverted"].includes(p);
export const isFinished = (p: FlightPhase): boolean => ["arrived", "cancelled", "diverted"].includes(p);

export const PHASE_LABEL: Record<FlightPhase, string> = {
  scheduled: "Scheduled", checkIn: "Check-in open", boarding: "Boarding", gateClosed: "Gate closed", taxiOut: "Taxiing",
  enRoute: "In the air", landed: "Landed", arrived: "Arrived", cancelled: "Cancelled", diverted: "Diverted", unknown: "Unknown",
};

export function isWidebody(a?: AircraftInfo): boolean {
  const m = (a?.model ?? "").toLowerCase();
  return ["777", "787", "747", "767", "a330", "a340", "a350", "a380", "a300", "a310", "md-11", "il-96"].some((x) => m.includes(x));
}

/** True when a saved or synced flight has what the screens need. */
export function readable(f: unknown): f is Flight {
  const x = f as Flight | undefined;
  return Boolean(x && typeof x.id === "string" && typeof x.number === "string" && x.departure?.airport && x.arrival?.airport && typeof x.departure.scheduled === "number" && typeof x.arrival.scheduled === "number" && Array.isArray(x.events));
}
