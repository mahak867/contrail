import Foundation

/// A running record of how our delay forecasts compared with what happened, kept on the device.
/// It lets the app say "on your last N flights the forecast was within 15 min N times" instead of
/// claiming an accuracy figure nobody has checked.
enum ForecastLedger {
    struct Entry: Codable, Hashable {
        var flightID: String
        var number: String
        var route: String
        var scheduledDeparture: Date
        var recordedAt: Date
        /// Minutes between the forecast being recorded and the scheduled departure.
        var leadMinutes: Int
        var expectedMinutes: Int
        var buckets: [Double]
        /// Filled in when the flight leaves the gate and a source reports the actual time.
        var actualDelayMinutes: Int?
        var resolvedAt: Date?

        var absError: Int? { actualDelayMinutes.map { abs(expectedMinutes - $0) } }
    }

    static let storageKey = "forecastLedger.v1"
    static let maxEntries = 200
    /// The forecast is recorded the first time a flight is this close to departure.
    static let recordWindow: TimeInterval = 2 * 3600

    static func load(store: UserDefaults = SharedStore.defaults) -> [Entry] {
        guard let data = store.data(forKey: storageKey) else { return [] }
        return (try? SharedStore.decoder.decode([Entry].self, from: data)) ?? []
    }

    static func save(_ entries: [Entry], store: UserDefaults = SharedStore.defaults) {
        let trimmed = Array(entries.suffix(maxEntries))
        if let data = try? SharedStore.encoder.encode(trimmed) { store.set(data, forKey: storageKey) }
    }

    /// Records the forecast the first time `f` is within two hours of departure. Returns true when it wrote an entry.
    @discardableResult
    static func record(_ f: Flight, now: Date = .now, store: UserDefaults = SharedStore.defaults) -> Bool {
        guard !f.isFriend, f.source != .demo, f.phase != .cancelled, f.departure.actual == nil, let fc = f.forecast else { return false }
        let lead = f.departure.best.timeIntervalSince(now)
        guard lead > 0, lead <= recordWindow else { return false }
        var entries = load(store: store)
        let id = f.id.uuidString
        guard !entries.contains(where: { $0.flightID == id }) else { return false }
        entries.append(Entry(flightID: id, number: f.number, route: f.routeKey, scheduledDeparture: f.departure.scheduled,
                             recordedAt: now, leadMinutes: Int(lead / 60), expectedMinutes: fc.expectedMinutes, buckets: fc.buckets))
        save(entries, store: store)
        return true
    }

    /// Fills in the actual delay once the flight has a source-reported actual departure. Returns true when it did.
    @discardableResult
    static func resolve(_ f: Flight, now: Date = .now, store: UserDefaults = SharedStore.defaults) -> Bool {
        guard f.source == .live, let actual = f.departure.actual else { return false }
        var entries = load(store: store)
        guard let i = entries.firstIndex(where: { $0.flightID == f.id.uuidString && $0.actualDelayMinutes == nil }) else { return false }
        entries[i].actualDelayMinutes = Int((actual.timeIntervalSince(f.departure.scheduled) / 60).rounded())
        entries[i].resolvedAt = now
        save(entries, store: store)
        return true
    }

    /// Over resolved flights: how many, how many were within 15 minutes, and the mean absolute error in minutes.
    static func summary(store: UserDefaults = SharedStore.defaults) -> (count: Int, within15: Int, meanAbsError: Double) {
        summary(of: load(store: store))
    }

    static func summary(of entries: [Entry]) -> (count: Int, within15: Int, meanAbsError: Double) {
        let errors = entries.compactMap(\.absError)
        guard !errors.isEmpty else { return (0, 0, 0) }
        return (errors.count, errors.filter { $0 <= 15 }.count, Double(errors.reduce(0, +)) / Double(errors.count))
    }
}
