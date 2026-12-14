import Foundation

/// First-run decisions: when the welcome or the What's new list shows, when the one-time alerts ask appears, and what
/// the sample trip is. Pure functions, so they are unit-tested; the views only read the answers.
enum FirstRun {
    /// Bump when `whatsNew` changes. Anyone who finished the welcome on an older version sees the list once.
    static let whatsNewVersion = 1

    enum LaunchSheet: Equatable { case none, welcome, whatsNew }

    /// What to put up when the app opens.
    /// - Parameters:
    ///   - welcomeDone: the welcome was finished or skipped before.
    ///   - hasOwnFlights: flights that aren't part of the sample trip are already saved (someone who used the app
    ///     before the welcome existed shouldn't be welcomed again).
    ///   - whatsNewSeen: the `whatsNewVersion` last shown, 0 for never.
    ///   - screenshot: a screenshot run, which shows only what `forced` asks for.
    static func launchSheet(welcomeDone: Bool, hasOwnFlights: Bool, whatsNewSeen: Int, current: Int = whatsNewVersion,
                            screenshot: Bool = false, forced: LaunchSheet? = nil) -> LaunchSheet {
        if screenshot { return forced ?? .none }
        if !welcomeDone && !hasOwnFlights { return .welcome }
        return whatsNewSeen < current ? .whatsNew : .none
    }

    // MARK: Alerts ask

    /// Where notification permission stands, without UserNotifications in the way of tests.
    enum AlertStatus: Equatable { case notDetermined, allowed, denied }

    /// The alerts ask shows once, only when you have a real flight coming up (yours or a friend's, not the sample
    /// trip) and iOS hasn't asked yet. Never at launch, never in screenshot runs.
    static func offersAlerts(status: AlertStatus?, alreadyAsked: Bool, upcomingTracked: Int, screenshot: Bool = false) -> Bool {
        guard !screenshot, !alreadyAsked, upcomingTracked > 0 else { return false }
        return status == .notDetermined
    }

    /// Flights that haven't landed yet and aren't part of the sample trip.
    static func upcomingTracked(_ flights: [Flight], sampleIDs: Set<UUID>, now: Date) -> [Flight] {
        flights.filter { !sampleIDs.contains($0.id) && $0.arrival.best > now }
    }

    /// After the welcome's add-a-flight step: go on to the alerts page only if a flight was added and iOS can still ask.
    static func welcomeAsksForAlerts(flightsBefore: Int, flightsAfter: Int, status: AlertStatus?) -> Bool {
        flightsAfter > flightsBefore && status == .notDetermined
    }

    // MARK: Sample trip

    /// Whether a flight is looked up with the flight-data source. The demo trip's made-up numbers are only refreshed
    /// by the demo source: with a real key they would spend lookups, and could even match a real flight.
    static func looksUp(_ id: UUID, sampleIDs: Set<UUID>, providerIsDemo: Bool) -> Bool {
        providerIsDemo || !sampleIDs.contains(id)
    }

    /// Made-up flights (in the air now, boarding soon with a tight connection, cancelled, delayed, landed, tomorrow,
    /// and a few past trips for Passport) that a new person can explore and remove in one tap.
    enum SampleTrip {
        static func flights(now: Date = .now) -> [Flight] { DemoProvider.sampleFlights(now: now) }

        /// Adds `sample` to `existing`, skipping any flight that is already there (same number, airport and day).
        /// Returns the new list and the IDs that were added.
        static func add(_ sample: [Flight], to existing: [Flight]) -> (flights: [Flight], added: [UUID]) {
            var out = existing
            var added: [UUID] = []
            for f in sample where !out.contains(where: { clash($0, f) }) {
                out.append(f)
                added.append(f.id)
            }
            return (out, added)
        }

        /// The list without the sample trip.
        static func remove(from flights: [Flight], ids: Set<UUID>) -> [Flight] {
            flights.filter { !ids.contains($0.id) }
        }

        /// IDs that still point at a saved flight (one you deleted by hand drops out).
        static func live(ids: [UUID], in flights: [Flight]) -> [UUID] {
            let present = Set(flights.map(\.id))
            return ids.filter { present.contains($0) }
        }

        private static func clash(_ a: Flight, _ b: Flight) -> Bool {
            a.isFriend == b.isFriend && a.sharesNumber(with: b)
                && a.departure.airport.code == b.departure.airport.code
                && Calendar.current.isDate(a.departure.scheduled, inSameDayAs: b.departure.scheduled)
        }
    }

    // MARK: What's new

    struct Feature: Identifiable, Equatable {
        var id: String
        var symbol: String
        var title: String
        var detail: String
    }

    /// Recent features, newest work first. Change `whatsNewVersion` when this list changes.
    static var whatsNew: [Feature] {
        [
            Feature(id: "outlook", symbol: "cloud.sun",
                    title: String(localized: "Weather outlook"),
                    detail: String(localized: "A plain forecast for both airports around your times, with fog, storm and snow warnings.")),
            Feature(id: "planeDay", symbol: "airplane.circle",
                    title: String(localized: "Your plane's day"),
                    detail: String(localized: "The legs your aircraft flies before yours, and whether it is losing or making up time.")),
            Feature(id: "windowSide", symbol: "sun.max",
                    title: String(localized: "Window side"),
                    detail: String(localized: "Which side of the cabin gets the sun, so you can pick a seat for the view or the shade.")),
            Feature(id: "alertLevels", symbol: "bell.badge",
                    title: String(localized: "Alert levels"),
                    detail: String(localized: "Everything, the basics, just landed or nothing, for each flight and each friend.")),
            Feature(id: "helpers", symbol: "suitcase",
                    title: String(localized: "Trip helpers"),
                    detail: String(localized: "Check-in, a ride, the weather where you land and sending the flight to a chat, in one card.")),
            Feature(id: "notams", symbol: "text.bubble",
                    title: String(localized: "NOTAMs in plain words"),
                    detail: String(localized: "Airport notices turned into short sentences, with your own free FAA key.")),
            Feature(id: "watch", symbol: "applewatch",
                    title: String(localized: "Apple Watch glance"),
                    detail: String(localized: "Your next flight, gate, connection and rights on your wrist.")),
            Feature(id: "sync", symbol: "arrow.triangle.2.circlepath",
                    title: String(localized: "Server sync"),
                    detail: String(localized: "Your own free Cloudflare server keeps your devices in step and checks flights on a schedule.")),
        ]
    }
}
