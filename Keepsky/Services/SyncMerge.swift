import Foundation
import CryptoKit

// Merging the synced flight list. Pure functions, tested in BackendClientTests.
//
// Each device keeps a ledger: for every flight, a hash of its content and when that content first appeared here.
// When the hash changes, the flight's `updatedAt` becomes now; a flight that disappears becomes a tombstone.
// Merging two documents keeps, per flight id, the entry with the newer `updatedAt` (last writer wins), so an
// edit on one phone and a delete on another resolve the same way on every device.

struct SyncEntry: Codable, Equatable {
    var id: UUID
    var updatedAt: Date
    var deleted: Bool
    var flight: Flight?
    /// A flight written by a newer app version that this one can't read, exactly as it came. It is written back
    /// unchanged, so this device passing the document on doesn't erase the flight for the devices that can read it.
    var unreadableFlight: JSONValue?

    init(id: UUID, updatedAt: Date, deleted: Bool, flight: Flight?) {
        self.id = id
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.flight = flight
    }

    enum CodingKeys: String, CodingKey { case id, updatedAt, deleted, flight }

    /// A flight written by a newer app version that this one can't read is skipped, not fatal.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        flight = try? c.decodeIfPresent(Flight.self, forKey: .flight)
        if flight == nil { unreadableFlight = try? c.decodeIfPresent(JSONValue.self, forKey: .flight) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(deleted, forKey: .deleted)
        if let flight {
            try c.encode(flight, forKey: .flight)
        } else if !deleted, let unreadableFlight {
            try c.encode(unreadableFlight, forKey: .flight)
        }
    }
}

/// Any JSON value, kept as it was read so it can be written back unchanged.
indirect enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

struct SyncDocument: Codable, Equatable {
    var v = 1
    var entries: [SyncEntry] = []
    /// AppSettings as JSON text, so a device on an older or newer version can still read the keys it knows.
    var settingsJSON: String?
    var settingsUpdatedAt: Date?
}

struct SyncLedger: Codable, Equatable {
    struct Mark: Codable, Equatable {
        var hash: String
        var at: Date
    }
    /// Keyed by flight id (uuidString).
    var flights: [String: Mark] = [:]
    var settings: Mark?
    /// Deleted flight ids and when they were deleted.
    var tombstones: [String: Date] = [:]
}

enum SyncMerge {
    /// Tombstones are kept this long, so a device that was offline for a while still learns about a delete.
    static let tombstoneLifetime: TimeInterval = 60 * 86400

    static let hashEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    static func hash(_ flight: Flight) -> String {
        Data(SHA256.hash(data: (try? hashEncoder.encode(flight)) ?? Data())).hexString
    }

    /// Settings that belong to this device and never travel: demo mode depends on this device's key, the icon on taste,
    /// the What's new and alerts flags on what this device has shown and been allowed, and the feed rules on this
    /// device's own feed account.
    static func syncable(_ s: AppSettings) -> AppSettings {
        var c = s
        c.useDemoData = AppSettings().useDemoData
        c.appIcon = nil
        c.whatsNewSeen = AppSettings().whatsNewSeen
        c.alertsAskDone = AppSettings().alertsAskDone
        c.feedRulesAgreed = AppSettings().feedRulesAgreed
        return c
    }

    static func settingsJSON(_ s: AppSettings) -> String {
        String(data: (try? hashEncoder.encode(syncable(s))) ?? Data(), encoding: .utf8) ?? "{}"
    }

    /// Settings from another device, laid over the defaults (missing keys keep their default), keeping this device's own fields.
    static func settings(fromJSON json: String, keepingLocal local: AppSettings) -> AppSettings? {
        guard let stored = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let defaultsData = try? JSONEncoder().encode(AppSettings()),
              var merged = try? JSONSerialization.jsonObject(with: defaultsData) as? [String: Any] else { return nil }
        merged.merge(stored) { _, remote in remote }
        guard let data = try? JSONSerialization.data(withJSONObject: merged),
              var s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return nil }
        s.useDemoData = local.useDemoData
        s.appIcon = local.appIcon
        s.whatsNewSeen = local.whatsNewSeen
        s.alertsAskDone = local.alertsAskDone
        s.feedRulesAgreed = local.feedRulesAgreed
        return s
    }

    /// This device's state as a document, and the ledger updated with any local changes. `changed` is true when
    /// something was added, edited or deleted here since the last sync.
    static func localDocument(flights: [Flight], settings: AppSettings, ledger old: SyncLedger, now: Date) -> (doc: SyncDocument, ledger: SyncLedger, changed: Bool) {
        var ledger = SyncLedger()
        var changed = false
        var entries: [SyncEntry] = []
        let present = Set(flights.map { $0.id.uuidString })
        // A change is stamped later than anything this device stamped for the same flight before, even within the same
        // clock tick: a delete wins a tie, so a flight restored right after its delete would otherwise be lost.
        func after(_ last: Date?) -> Date { last.map { max(now, $0.addingTimeInterval(0.001)) } ?? now }
        for f in flights {
            let key = f.id.uuidString
            let h = hash(f)
            let mark: SyncLedger.Mark
            if let m = old.flights[key], m.hash == h {
                mark = m
            } else {
                mark = .init(hash: h, at: after(old.flights[key]?.at ?? old.tombstones[key]))
                changed = true
            }
            ledger.flights[key] = mark
            entries.append(SyncEntry(id: f.id, updatedAt: mark.at, deleted: false, flight: f))
        }
        var tombstones = old.tombstones.filter { now.timeIntervalSince($0.value) < tombstoneLifetime && !present.contains($0.key) }
        for key in old.flights.keys where !present.contains(key) && tombstones[key] == nil {
            tombstones[key] = after(old.flights[key]?.at)
            changed = true
        }
        for (key, at) in tombstones.sorted(by: { $0.key < $1.key }) {
            if let id = UUID(uuidString: key) { entries.append(SyncEntry(id: id, updatedAt: at, deleted: true, flight: nil)) }
        }
        ledger.tombstones = tombstones

        let sJSON = settingsJSON(settings)
        let sHash = Data(SHA256.hash(data: Data(sJSON.utf8))).hexString
        if let m = old.settings, m.hash == sHash { ledger.settings = m } else { ledger.settings = .init(hash: sHash, at: now); changed = true }
        return (SyncDocument(entries: entries, settingsJSON: sJSON, settingsUpdatedAt: ledger.settings?.at), ledger, changed)
    }

    /// Per flight id the newer entry wins; on a tie a delete wins, then the server's copy.
    /// Then the same flight added on two devices (two ids) collapses into one, the same way everywhere.
    static func merge(local: SyncDocument, remote: SyncDocument) -> SyncDocument {
        var byID: [UUID: SyncEntry] = [:]
        for e in remote.entries { byID[e.id] = e }
        for e in local.entries {
            guard let r = byID[e.id] else { byID[e.id] = e; continue }
            if e.updatedAt > r.updatedAt || (e.updatedAt == r.updatedAt && e.deleted && !r.deleted) { byID[e.id] = e }
        }
        var entries = byID.values.sorted { $0.id.uuidString < $1.id.uuidString }
        collapseDuplicates(&entries)

        var out = SyncDocument(entries: entries)
        let localNewer = (local.settingsUpdatedAt ?? .distantPast) > (remote.settingsUpdatedAt ?? .distantPast)
        out.settingsJSON = localNewer ? local.settingsJSON : (remote.settingsJSON ?? local.settingsJSON)
        out.settingsUpdatedAt = localNewer ? local.settingsUpdatedAt : (remote.settingsUpdatedAt ?? local.settingsUpdatedAt)
        return out
    }

    static func sameTrip(_ a: Flight, _ b: Flight) -> Bool {
        a.sharesNumber(with: b) && a.departure.airport.code == b.departure.airport.code && a.isFriend == b.isFriend
            && DateParse.localDay(a.departure.scheduled, tz: a.departure.airport.timeZone) == DateParse.localDay(b.departure.scheduled, tz: b.departure.airport.timeZone)
    }

    /// Keeps the entry with the smaller id and turns the other into a tombstone. Entries must be sorted by id.
    static func collapseDuplicates(_ entries: inout [SyncEntry]) {
        for i in entries.indices {
            guard !entries[i].deleted, let a = entries[i].flight else { continue }
            for j in entries.indices where j > i && !entries[j].deleted {
                guard let b = entries[j].flight, sameTrip(a, b) else { continue }
                let at = max(entries[i].updatedAt, entries[j].updatedAt)
                entries[j] = SyncEntry(id: entries[j].id, updatedAt: at, deleted: true, flight: nil)
            }
        }
    }

    /// The flights and settings to keep on this device after a merge, plus the ledger that says they are in sync.
    /// Flights already on this device keep their order; new ones follow by departure.
    ///
    /// `sentFlights` and `sentSettings` are what this device held when it built the document it merged (nil: the
    /// same as `localFlights` / `localSettings`). The server answers in between, so a flight added or edited here
    /// meanwhile, or a setting changed, is newer than the merge: it is kept, and because the ledger describes the
    /// merged copy, the next sync sends it.
    static func apply(_ doc: SyncDocument, localFlights: [Flight], localSettings: AppSettings,
                      sentFlights: [Flight]? = nil, sentSettings: AppSettings? = nil) -> (flights: [Flight], settings: AppSettings, ledger: SyncLedger) {
        var ledger = SyncLedger()
        var live: [UUID: Flight] = [:]
        var deleted = Set<UUID>()
        for e in doc.entries {
            if e.deleted { ledger.tombstones[e.id.uuidString] = e.updatedAt; deleted.insert(e.id); continue }
            guard let f = e.flight else { continue }
            live[e.id] = f
            ledger.flights[e.id.uuidString] = .init(hash: hash(f), at: e.updatedAt)
        }
        var sent: [UUID: Flight] = [:]
        for f in sentFlights ?? localFlights where sent[f.id] == nil { sent[f.id] = f }
        var flights: [Flight] = []
        for f in localFlights {
            if let m = live.removeValue(forKey: f.id) {
                // Unchanged here since the document was built: take the merged copy. Edited meanwhile: keep the edit.
                flights.append(sent[f.id] == f ? m : f)
            } else if sent[f.id] == nil && !deleted.contains(f.id) {
                // Added here while the sync was on the wire.
                flights.append(f)
            }
        }
        flights += live.values.sorted { $0.departure.scheduled < $1.departure.scheduled }

        var merged = localSettings
        if let json = doc.settingsJSON, let s = Self.settings(fromJSON: json, keepingLocal: localSettings) { merged = s }
        let changedMeanwhile = sentSettings.map { $0 != localSettings } ?? false
        let settings = changedMeanwhile ? localSettings : merged
        let sJSON = settingsJSON(merged)
        ledger.settings = .init(hash: Data(SHA256.hash(data: Data(sJSON.utf8))).hexString, at: doc.settingsUpdatedAt ?? .distantPast)
        return (flights, settings, ledger)
    }

    // MARK: Wire format

    static func encode(_ doc: SyncDocument) throws -> Data { try SharedStore.encoder.encode(doc) }
    static func decode(_ data: Data) throws -> SyncDocument { try SharedStore.decoder.decode(SyncDocument.self, from: data) }
}
