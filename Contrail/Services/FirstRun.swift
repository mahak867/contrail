import Foundation

/// First-run decisions: when the welcome or the What's new list shows, when the one-time alerts ask appears, and what
/// the sample trip is. Pure functions, so they are unit-tested; the views only read the answers.
enum FirstRun {
    /// Bump when `whatsNew` changes. Anyone who finished the welcome on an older version sees the list once.
    static let whatsNewVersion = 2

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

    /// Recent features, newest work first. Change `whatsNewVersion` when this list changes. Kept short enough to read
    /// on one screen.
    /// How many What's new items the launch sheet shows before See all: four, so the list and its Continue button
    /// fit one screen. All of them once asked for, and never a See all that would add just one.
    static func whatsNewShownFirst(total: Int, showsAll: Bool) -> Int {
        if showsAll || total <= 5 { return total }
        return 4
    }

    static var whatsNew: [Feature] {
        [
            Feature(id: "feed", symbol: "photo.on.rectangle",
                    title: String(localized: "Flight feed"),
                    detail: String(localized: "Post a photo from a flight with its route and plane filled in, and see what others are flying. Open it from the top of Friends.")),
            Feature(id: "profiles", symbol: "person.crop.circle",
                    title: String(localized: "Profiles"),
                    detail: String(localized: "Follow people and see their airports, routes and photos on one page.")),
            Feature(id: "sky", symbol: "binoculars",
                    title: String(localized: "What's that plane?"),
                    detail: String(localized: "On a flight's map, tap Nearby traffic, then What's flying over me?, to see the planes around you, how high they are and where they're going.")),
            Feature(id: "guide", symbol: "figure.walk",
                    title: String(localized: "Airport guide"),
                    detail: String(localized: "Your gate, the walk to it and the nearest lounge, food and charging, in each flight's details.")),
            Feature(id: "scheduleAlerts", symbol: "calendar.badge.exclamationmark",
                    title: String(localized: "Schedule and arrival alerts"),
                    detail: String(localized: "Hear when the airline moves your flight, weeks ahead with a flight-data key, and when it's holding near the arrival.")),
        ]
    }
}
