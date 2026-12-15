import Foundation

/// The dictionaries the iPhone and the watch exchange over WatchConnectivity, built and read in one place so both
/// sides agree on the keys and the payload never outgrows what WatchConnectivity accepts.
enum WatchSync {
    static let flightsKey = "flights"
    static let infoKey = "info"
    static let milesKey = "miles"
    static let sentAtKey = "sentAt"
    static let featuredKey = "featured"
    static let featuredInfoKey = "featuredInfo"
    static let alertKey = "alert"
    static let requestKey = "request"
    static let refreshRequest = "refresh"

    /// WatchConnectivity refuses an application context or message much over 64 KB; stay well under it.
    static let contextBudget = 60_000
    /// The complication wake-up carries one flight, so it stays small and quick to deliver.
    static let complicationBudget = 16_000

    /// The flight with everything the watch never shows taken out: the change log, notes, booking code, delay
    /// forecast, the plane's earlier legs and all but the last few gate sightings (enough to show the old gate).
    static func slim(_ f: Flight) -> Flight {
        var s = f
        s.events = []
        s.notes = nil
        s.bookingCode = nil
        s.forecast = nil
        s.inbound?.earlier = nil
        s.aircraft?.photoURL = nil
        s.aircraft?.photoCredit = nil
        if let log = f.gateLog {
            let dep = log.filter { $0.side == "dep" }.sorted { $0.at < $1.at }.suffix(3)
            let arr = log.filter { $0.side != "dep" }.sorted { $0.at < $1.at }.suffix(2)
            s.gateLog = Array(dep) + Array(arr)
        }
        return s
    }

    /// Encodes the flights to fit `budget` bytes: as they are when they fit, else slimmed, else slimmed with the
    /// flights furthest from `now` left out until the rest fit. The flight list is never empty when one would fit.
    static func fit(_ flights: [Flight], budget: Int = contextBudget, now: Date) -> (flights: [Flight], data: Data) {
        if let d = try? SharedStore.encoder.encode(flights), d.count <= budget { return (flights, d) }
        var slimmed = flights.map(slim)
        if let d = try? SharedStore.encoder.encode(slimmed), d.count <= budget { return (slimmed, d) }
        // Keep the flights closest in time; drop from the far end.
        slimmed.sort { distance($0, now) < distance($1, now) }
        while !slimmed.isEmpty {
            slimmed.removeLast()
            if let d = try? SharedStore.encoder.encode(slimmed), d.count <= budget { return (slimmed, d) }
        }
        return ([], (try? SharedStore.encoder.encode([Flight]())) ?? Data())
    }

    private static func distance(_ f: Flight, _ now: Date) -> TimeInterval {
        if f.departure.best <= now && f.arrival.best >= now { return 0 }
        return min(abs(f.departure.best.timeIntervalSince(now)), abs(f.arrival.best.timeIntervalSince(now)))
    }

    /// The complication wake-up: one slimmed flight, its extra facts and the alert the watch should tap for.
    static func featuredPayload(_ f: Flight, info: WatchFlightInfo?, alert: WatchAlertKind?, miles: Bool, sentAt: Date) -> [String: Any]? {
        guard let data = try? SharedStore.encoder.encode(slim(f)) else { return nil }
        var out: [String: Any] = [featuredKey: data, milesKey: miles, sentAtKey: sentAt.timeIntervalSince1970]
        if let info, !info.isEmpty, let i = try? SharedStore.encoder.encode(info) { out[featuredInfoKey] = i }
        if let alert { out[alertKey] = alert.rawValue }
        return size(out) <= complicationBudget ? out : nil
    }

    /// What a complication wake-up carries, read back on the watch.
    struct Featured {
        var flight: Flight
        var info: WatchFlightInfo?
        var alert: WatchAlertKind?
        var miles: Bool?
        var sentAt: Date?
    }

    static func readFeatured(_ d: [String: Any]) -> Featured? {
        guard let data = d[featuredKey] as? Data, let f = try? SharedStore.decoder.decode(Flight.self, from: data) else { return nil }
        let info = (d[featuredInfoKey] as? Data).flatMap { try? SharedStore.decoder.decode(WatchFlightInfo.self, from: $0) }
        return Featured(flight: f, info: info, alert: (d[alertKey] as? String).flatMap(WatchAlertKind.init(rawValue:)),
                        miles: d[milesKey] as? Bool, sentAt: sentAt(d))
    }

    static func sentAt(_ d: [String: Any]) -> Date? {
        (d[sentAtKey] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// Puts a newer copy of one flight into the cached list: replaced in place, or added when it is new.
    static func merge(_ f: Flight, into flights: [Flight]) -> [Flight] {
        var out = flights
        if let i = out.firstIndex(where: { $0.id == f.id }) { out[i] = f } else { out.append(f) }
        return out
    }

    /// Rough size of a property list dictionary: the bytes of its data values plus its keys and small values.
    static func size(_ d: [String: Any]) -> Int {
        d.reduce(0) { sum, kv in
            let v: Int
            switch kv.value {
            case let data as Data: v = data.count
            case let s as String: v = s.utf8.count
            default: v = 8
            }
            return sum + kv.key.utf8.count + v
        }
    }
}

// MARK: - Last-known state

/// How old what the watch shows is, so a page read offline says so and a gate that hasn't been confirmed for an
/// hour is greyed out (the iPhone's freshness rules: fresh under 15 min, stale after 60).
enum WatchFreshness {
    /// After this long without word from the iPhone the watch says it is showing the last known state.
    static let offlineAfter: TimeInterval = 30 * 60

    /// A departure gate from a live source that nobody has confirmed for an hour.
    static func gateIsStale(_ f: Flight, now: Date) -> Bool {
        f.source == .live && f.freshness(.depGate, now: now) == .stale
    }

    /// "Checked 25m ago" when the flight's data is 15 minutes old or more (nil while fresh or never checked).
    static func checkedText(_ f: Flight, now: Date) -> String? {
        guard f.source == .live, let m = f.minutesSinceUpdate(now: now), m >= 15 else { return nil }
        return String(localized: "Checked \(Fmt.duration(Double(m) * 60)) ago", comment: "How long ago the flight's data was last confirmed, e.g. Checked 25m ago")
    }

    /// True when the watch last heard from the iPhone more than `offlineAfter` ago.
    static func isOffline(lastSync: Date?, now: Date) -> Bool {
        guard let lastSync else { return false }
        return now.timeIntervalSince(lastSync) > offlineAfter
    }

    /// "Last known · 14:05" when offline, else nil.
    static func offlineText(lastSync: Date?, now: Date) -> String? {
        guard let lastSync, isOffline(lastSync: lastSync, now: now) else { return nil }
        let t = now.timeIntervalSince(lastSync) >= 20 * 3600 ? Fmt.day(lastSync, tz: .current) : Fmt.time(lastSync, tz: .current)
        return String(localized: "Last known · \(t)", comment: "Shown when the watch has not heard from the iPhone for a while; argument is the time it last did")
    }
}
