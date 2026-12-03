import Foundation

/// Flights on disk, in the App Group container so the widgets and Live Activities can read them.
/// Everything stays on the device; nothing is sent anywhere except the flight-data requests you configure.
enum SharedStore {
    static var appGroupID: String? {
        Bundle.main.object(forInfoDictionaryKey: "ContrailAppGroup") as? String
    }

    static var directory: URL {
        if let id = appGroupID, let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
            return url
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var flightsURL: URL { directory.appendingPathComponent("flights.json") }

    static var defaults: UserDefaults {
        appGroupID.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    static func loadFlights() -> [Flight] {
        guard let data = try? Data(contentsOf: flightsURL) else { return [] }
        return (try? decoder.decode([Flight].self, from: data)) ?? []
    }

    static func saveFlights(_ flights: [Flight]) {
        guard let data = try? encoder.encode(flights) else { return }
        try? data.write(to: flightsURL, options: .atomic)
    }

    static var usesMiles: Bool {
        get { defaults.bool(forKey: "usesMiles") }
        set { defaults.set(newValue, forKey: "usesMiles") }
    }

    /// The flight the widgets should feature: one in the air, else the next to depart, else the last to land.
    static func featuredFlight(in flights: [Flight], now: Date = .now) -> Flight? {
        let mine = flights.filter { !$0.isFriend }
        if let air = mine.first(where: { let p = FlightClock.phase($0, at: now); return p.hasDeparted && !p.isFinished }) { return air }
        let upcoming = mine.filter { $0.arrival.best > now && FlightClock.phase($0, at: now) != .cancelled }
            .sorted { $0.departure.best < $1.departure.best }
        if let next = upcoming.first { return next }
        return mine.filter { $0.arrival.best <= now && now.timeIntervalSince($0.arrival.best) < 6 * 3600 }
            .max { $0.arrival.best < $1.arrival.best }
    }
}
