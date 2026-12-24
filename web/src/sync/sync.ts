// Keeps this browser's flights in step with the person's phones through the Contrail server.
import { loadAirports } from "../core/airports";
import { localDay } from "../core/format";
import { now, type Flight, type Secs } from "../core/models";
import { parseLegs, pickLeg, watchKey } from "../data/aerodatabox";
import { applyAnswer, flights, onFlightsEdited, savedFlights, setOwn } from "../store/flights";
import { createStore, readJSON, writeJSON } from "../store/store";
import { generateIdentity, open, parseIdentity, seal, type Identity } from "./identity";
import { apply, emptyLedger, localDocument, merge, type Ledger, type SyncDocument } from "./merge";

export type SyncProblem = "offline" | "wrong_key" | "server" | null;
interface State { connected: boolean; syncing: boolean; last?: Secs; problem: SyncProblem }
interface Saved { version: number; since: number; ledger: Ledger; last?: Secs }

const KEY = "contrail.syncKey", STATE = "contrail.sync";
const fresh = (): Saved => ({ version: 0, since: 0, ledger: emptyLedger() });
const readKey = (): string | null => { try { return localStorage.getItem(KEY); } catch { return null; } };
export const sync = createStore<State>({ connected: readKey() !== null, syncing: false, last: readJSON<Saved>(STATE, fresh()).last, problem: null });

let identity: Identity | null = null;
async function current(): Promise<Identity | null> {
  const k = readKey();
  // Another tab may have stopped syncing or joined with another key.
  if (identity && identity.exported === k) return identity;
  identity = null;
  return k ? (identity = await parseIdentity(k)) : null;
}
addEventListener("storage", (e) => { if (e.key === KEY || e.key === null) sync.set({ connected: readKey() !== null, problem: null }); });
/** The key as text, for the "add another device" screen. */
export const exportedKey = async (): Promise<string | null> => (await current())?.exported ?? null;

class SyncError extends Error { constructor(readonly problem: Exclude<SyncProblem, null>) { super(problem); } }
async function call<T>(id: Identity, method: string, path: string, body?: unknown): Promise<{ status: number; body: T }> {
  let r: Response;
  try {
    r = await fetch(path, { method, headers: { authorization: `Bearer ${id.token}`, ...(body ? { "content-type": "application/json" } : {}) }, body: body ? JSON.stringify(body) : undefined });
  } catch { throw new SyncError("offline"); }
  if (!r.ok && r.status !== 409) throw new SyncError("server");
  return { status: r.status, body: (await r.json()) as T };
}

async function connect(id: Identity): Promise<void> {
  identity = id;
  localStorage.setItem(KEY, id.exported);
  writeJSON(STATE, fresh());
  sync.set({ connected: true, last: undefined, problem: null });
  await syncNow(true);
}
/** Joins the devices that share this key. False when the text isn't a whole Contrail sync key. */
export async function join(text: string): Promise<boolean> {
  const id = await parseIdentity(text);
  if (id) await connect(id);
  return id !== null;
}
/** Starts syncing from this browser with a new key. */
export const startSync = async (): Promise<void> => connect(await generateIdentity());
/** Stops here only. Flights stay in this browser, and the other devices and the server copy are untouched. */
export function disconnect(): void {
  identity = null;
  localStorage.removeItem(KEY); localStorage.removeItem(STATE);
  sync.set({ connected: false, last: undefined, problem: null });
}

interface Remote { version: number; blob: string | null }
interface Feed { sync: { version: number } | null; statuses: { key: string; fetchedAt: number; data: string }[] }
let lastRun = 0, again = false;

export async function syncNow(force = false): Promise<void> {
  const id = await current();
  if (!id) return;
  if (sync.get().syncing) { again = again || force; return; }
  if (!force && Date.now() - lastRun < 60_000) return;
  lastRun = Date.now();
  sync.set({ syncing: true });
  try {
    // One tab at a time: two would each take the other's changes for deletions.
    await (navigator.locks ? navigator.locks.request("contrail.sync", () => run(id)) : run(id));
    sync.set({ last: now(), problem: null });
  } catch (e) {
    sync.set({ problem: e instanceof SyncError ? e.problem : "server" });
  } finally {
    sync.set({ syncing: false });
    if (again) { again = false; void syncNow(true); }
  }
}

async function run(id: Identity): Promise<void> {
  // Another tab may have saved since; its list is the one the record below belongs to.
  if (!flights.get().unsaved) flights.set({ own: savedFlights() });
  const connected = () => readKey() === id.exported, saved = { ...fresh(), ...readJSON<Partial<Saved>>(STATE, {}) };
  if (!saved.ledger?.flights || !saved.ledger.tombstones) saved.ledger = emptyLedger();
  const feed = (await call<Feed>(id, "GET", `/v1/feed?since=${Math.max(0, Math.floor(saved.since))}`)).body;
  const sent: Flight[] = flights.get().own;
  const local = localDocument(sent, saved.ledger, now());
  if (local.changed || (feed.sync?.version ?? 0) !== saved.version) {
    let remote = (await call<Remote>(id, "GET", "/v1/sync")).body;
    for (let attempt = 0; ; attempt++) {
      let doc = local.doc;
      if (remote.blob) {
        let plain: SyncDocument;
        try { plain = JSON.parse(await open(remote.blob, id)) as SyncDocument; } catch { throw new SyncError("wrong_key"); }
        doc = merge(local.doc, plain, local.unknown);
      }
      // Stopped or erased here while the request was under way: write nothing anywhere.
      if (!connected()) return;
      // Nothing to add to the server's copy: read it and leave its version alone.
      const put = local.changed || !remote.blob
        ? await call<Remote>(id, "PUT", "/v1/sync", { baseVersion: remote.version, blob: await seal(JSON.stringify(doc), id) })
        : { status: 200, body: remote };
      if (put.status === 409) { if (attempt >= 2) throw new SyncError("server"); remote = put.body; continue; }
      if (!connected()) return;
      const done = apply(doc, flights.get().own, sent);
      saved.ledger = done.ledger; saved.version = put.body.version;
      setOwn(done.own, true);
      break;
    }
  }
  // Airline news goes on after merging, so it lands on the newest copy of each flight.
  const db = await loadAirports();
  for (const s of connected() ? feed.statuses : []) {
    saved.since = Math.max(saved.since, s.fetchedAt);
    for (const f of flights.get().own.filter((x) => x.source === "live" && watchKey(x, localDay) === s.key)) {
      try {
        const leg = pickLeg(parseLegs(JSON.parse(s.data), db, s.fetchedAt / 1000), f);
        if (leg) applyAnswer(f.id, leg, s.fetchedAt / 1000);
      } catch { /* an answer this version can't read */ }
    }
  }
  if (!connected()) return;
  // When the flights couldn't be saved, neither is the record of them: a reload would look like deletions.
  if (flights.get().unsaved) localStorage.removeItem(STATE); else writeJSON(STATE, { ...saved, last: now() });
}

let timer: ReturnType<typeof setTimeout> | undefined;
onFlightsEdited(() => { if (!sync.get().connected) return; clearTimeout(timer); timer = setTimeout(() => void syncNow(true), 1500); });
