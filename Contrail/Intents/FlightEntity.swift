import AppIntents
import CoreTransferable
import Foundation

// A tracked flight as Siri, Shortcuts and Spotlight see it, so one action can hand a flight to the next ("get the
// flight that just landed, then text its arrival time"). Everything comes from the flights saved in Contrail.

/// A flight in Contrail: yours or one a friend shared. Built from a `Flight` at a moment in time, so the status,
/// phase and "has landed" fields are what the app would show right then.
struct FlightEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Flight"
    static var defaultQuery = FlightQuery()

    var id: UUID

    /// Text a friend can read: route, status and times, then a link to follow it. Never the seat or booking code.
    var shareMessage: String
    /// The live web page when one is running for this flight (PR 21), otherwise the `contrail://flight` follow link.
    var shareLink: URL
    /// The same flight as a `.contrailflight` file for AirDrop: no seat or booking code, like the text.
    var flightFile: FlightFile
    /// What Spotlight indexes for this flight (iOS 18 and later, `FlightEntity+Spotlight.swift`).
    var spotlightCard: FlightSpotlightCard

    @Property(title: "Flight number") var number: String
    @Property(title: "Airline") var airline: String
    @Property(title: "From airport") var fromCode: String
    @Property(title: "From city") var fromCity: String
    @Property(title: "To airport") var toCode: String
    @Property(title: "To city") var toCity: String
    @Property(title: "Scheduled departure") var scheduledDeparture: Date
    @Property(title: "Departure") var departure: Date
    @Property(title: "Departure local time") var departureLocalTime: String
    @Property(title: "Scheduled arrival") var scheduledArrival: Date
    @Property(title: "Arrival") var arrival: Date
    @Property(title: "Arrival local time") var arrivalLocalTime: String
    @Property(title: "Departure terminal") var departureTerminal: String?
    @Property(title: "Departure gate") var departureGate: String?
    @Property(title: "Arrival terminal") var arrivalTerminal: String?
    @Property(title: "Arrival gate") var arrivalGate: String?
    @Property(title: "Baggage belt") var baggageBelt: String?
    @Property(title: "Status") var status: String
    @Property(title: "Phase") var phase: FlightPhaseAppEnum
    @Property(title: "Departure delay in minutes") var delayMinutes: Int
    @Property(title: "Arrival delay in minutes") var arrivalDelayMinutes: Int
    @Property(title: "Has landed") var hasLanded: Bool
    @Property(title: "Landed in") var landedIn: String?
    @Property(title: "Friend's flight") var isFriend: Bool
    @Property(title: "Friend") var friendName: String?
    /// Your own seat. Private: empty for a friend's flight and never part of the shared text or link.
    @Property(title: "Seat") var seat: String?
    @Property(title: "Alerts") var alerts: FlightAlertsAppEnum
    @Property(title: "Link") var link: URL

    /// - Parameters:
    ///   - alerts: this flight's alert level (`Notifier.alertLevel`).
    ///   - sharedBy: the name a follow link says it came from (Settings › your name).
    ///   - livePage: the flight's live web page, when one is running.
    init(flight f: Flight, now: Date, alerts level: NotificationPolicy.FlightLevel = .everything,
         sharedBy: String = "", livePage: URL? = nil) {
        let follow = Self.followLink(for: f, sharedBy: sharedBy)
        id = f.id
        shareLink = livePage ?? follow
        shareMessage = Self.shareMessage(for: f, now: now, link: livePage ?? follow, isLivePage: livePage != nil)
        flightFile = FlightFile(flight: f, sharedBy: sharedBy, livePage: livePage)
        spotlightCard = FlightSpotlightCard.make(f, now: now)

        let ph = FlightClock.phase(f, at: now)
        let landedAt = FlightLanding.landedAt(f, now: now)
        number = f.number
        airline = f.airlineName.isEmpty ? f.airlineIATA : f.airlineName
        fromCode = f.departure.airport.code
        fromCity = FlightSpeech.place(f.departure.airport)
        toCode = f.arrival.airport.code
        toCity = FlightSpeech.place(f.arrival.airport)
        scheduledDeparture = f.departure.scheduled
        departure = f.departure.best
        departureLocalTime = Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)
        scheduledArrival = f.arrival.scheduled
        arrival = f.arrival.best
        arrivalLocalTime = Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone)
        departureTerminal = f.departure.terminal
        departureGate = f.departure.gate
        arrivalTerminal = f.arrival.terminal
        arrivalGate = f.arrival.gate
        baggageBelt = f.arrival.baggageBelt
        status = f.statusLine(now: now)
        phase = FlightPhaseAppEnum(ph)
        delayMinutes = f.departure.delayMinutes
        arrivalDelayMinutes = f.arrival.delayMinutes
        hasLanded = landedAt != nil
        landedIn = landedAt == nil ? nil : FlightSpeech.place(f.divertedTo ?? f.arrival.airport)
        isFriend = f.isFriend
        friendName = f.friendName
        seat = f.isFriend ? nil : f.seat
        alerts = FlightAlertsAppEnum(level)
        link = Self.openLink(for: f.id)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: number),
                              subtitle: LocalizedStringResource(stringLiteral: subtitle),
                              image: DisplayRepresentation.Image(systemName: isFriend ? "person.crop.circle" : "airplane"))
    }

    /// "LHR → JFK · Gate B32 · Departs in 2h 05m", with the friend's name first on a friend's flight.
    var subtitle: String {
        var parts = ["\(fromCode) → \(toCode)"]
        if let g = departureGate, !phase.hasDeparted { parts.append(String(localized: "Gate \(g)")) }
        parts.append(status)
        if let name = friendName { parts.insert(name, at: 0) }
        return parts.joined(separator: " · ")
    }

    /// Opens the flight in Contrail on this device.
    static func openLink(for id: UUID) -> URL {
        URL(string: "contrail://open?id=\(id.uuidString)")!
    }

    /// The `contrail://flight` link a friend taps to follow this flight. The same link `AppModel.shareURL` makes.
    static func followLink(for f: Flight, sharedBy name: String) -> URL {
        var c = URLComponents()
        c.scheme = "contrail"
        c.host = "flight"
        c.queryItems = [
            .init(name: "n", value: f.number), .init(name: "from", value: f.departure.airport.code), .init(name: "to", value: f.arrival.airport.code),
            .init(name: "dep", value: "\(Int(f.departure.scheduled.timeIntervalSince1970))"), .init(name: "arr", value: "\(Int(f.arrival.scheduled.timeIntervalSince1970))"),
            .init(name: "by", value: name.isEmpty ? String(localized: "A friend") : name)
        ]
        return c.url!
    }

    /// Route, status and times (`Flight.shareText`, which leaves out seat and booking code), then the link.
    static func shareMessage(for f: Flight, now: Date, link: URL, isLivePage: Bool) -> String {
        let lead = isLivePage ? String(localized: "Follow it live: ") : String(localized: "Track it in Contrail: ")
        return f.shareText(now: now) + "\n\n" + lead + link.absoluteString
    }
}

extension FlightEntity: Transferable {
    /// As text first (Messages, Mail, Notes get a readable message with the link), then as the link alone. The
    /// `.contrailflight` file is `flightFile` (its own `Transferable`): the App Intents metadata step only accepts system
    /// content types on an entity, so the custom type can't be listed here.
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (entity: FlightEntity) in entity.shareMessage })
        ProxyRepresentation(exporting: { (entity: FlightEntity) in entity.shareLink })
    }
}

// MARK: - Enums Shortcuts can compare against

/// A flight's phase, so a Shortcut can say "if Phase is Landed".
enum FlightPhaseAppEnum: String, AppEnum {
    case scheduled, checkIn, boarding, gateClosed, taxiOut, enRoute, landed, arrived, cancelled, diverted, unknown

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Flight phase"
    static var caseDisplayRepresentations: [FlightPhaseAppEnum: DisplayRepresentation] = [
        .scheduled: "Scheduled",
        .checkIn: "Check-in open",
        .boarding: "Boarding",
        .gateClosed: "Gate closed",
        .taxiOut: "Taxiing",
        .enRoute: "In the air",
        .landed: "Landed",
        .arrived: "Arrived",
        .cancelled: "Cancelled",
        .diverted: "Diverted",
        .unknown: "Unknown"
    ]

    init(_ phase: FlightPhase) { self = FlightPhaseAppEnum(rawValue: phase.rawValue) ?? .unknown }

    var flightPhase: FlightPhase { FlightPhase(rawValue: rawValue) ?? .unknown }
    var hasDeparted: Bool { flightPhase.hasDeparted }
}

/// How much one flight may alert you, the same three levels as the flight's Alerts menu.
enum FlightAlertsAppEnum: String, AppEnum {
    case everything, important, muted

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Alerts"
    static var caseDisplayRepresentations: [FlightAlertsAppEnum: DisplayRepresentation] = [
        .everything: "All alerts",
        .important: "Urgent only",
        .muted: "Muted"
    ]

    init(_ level: NotificationPolicy.FlightLevel) { self = FlightAlertsAppEnum(rawValue: level.rawValue) ?? .everything }

    var level: NotificationPolicy.FlightLevel { NotificationPolicy.FlightLevel(rawValue: rawValue) ?? .everything }
}

// MARK: - Query

/// Finds flights for Shortcuts pickers, Siri and Spotlight: by id, by text ("ba117", "BA 117", a city, an airport code,
/// an airline or a friend's name), the suggested ones (upcoming first) and all of them.
struct FlightQuery: EntityStringQuery {
    init() {}

    func entities(for identifiers: [FlightEntity.ID]) async throws -> [FlightEntity] {
        let store = await FlightIntentStore.load()
        return identifiers.compactMap { store.entity(id: $0) }
    }

    func entities(matching string: String) async throws -> [FlightEntity] {
        let store = await FlightIntentStore.load()
        return store.entities(IntentFlightSearch.matching(string, in: store.flights, now: store.now))
    }

    func suggestedEntities() async throws -> [FlightEntity] {
        let store = await FlightIntentStore.load()
        return store.entities(IntentFlightSearch.suggested(store.flights, now: store.now))
    }
}

extension FlightQuery: EnumerableEntityQuery {
    func allEntities() async throws -> [FlightEntity] {
        let store = await FlightIntentStore.load()
        return store.entities(IntentFlightSearch.all(store.flights, now: store.now))
    }
}

/// The app's live flights (the same `AppModel` the screens use, loaded from the App Group file when Siri launches the
/// app in the background), read once on the main actor with what an entity needs besides the flight itself.
struct FlightIntentStore {
    var flights: [Flight]
    var now: Date
    var sharedBy: String
    var livePages: [UUID: URL]

    func entity(for f: Flight) -> FlightEntity {
        FlightEntity(flight: f, now: now, alerts: Notifier.alertLevel(f.id), sharedBy: sharedBy, livePage: livePages[f.id])
    }

    func entities(_ list: [Flight]) -> [FlightEntity] { list.map(entity(for:)) }

    func entity(id: UUID) -> FlightEntity? { flights.first { $0.id == id }.map(entity(for:)) }

    @MainActor static func snapshot(now: Date = .now) -> FlightIntentStore {
        snapshot(flights: AppModel.shared.flights, sharedBy: AppModel.shared.settings.displayName, now: now)
    }

    /// The same, from flights handed in. The model's own save uses this: it runs while `AppModel.shared` is still
    /// being created at launch, and reading `AppModel.shared` there would wait on itself and crash.
    @MainActor static func snapshot(flights: [Flight], sharedBy: String, now: Date = .now) -> FlightIntentStore {
        var pages: [UUID: URL] = [:]
        for f in flights {
            if let link = LiveShareManager.shared.record(for: f.id, now: now)?.link { pages[f.id] = link }
        }
        return FlightIntentStore(flights: flights, now: now, sharedBy: sharedBy, livePages: pages)
    }

    /// The snapshot, from any context.
    static func load() async -> FlightIntentStore {
        await MainActor.run { snapshot() }
    }

    /// Looks a flight number up with the data source the app is set to (your key, or the demo).
    @MainActor static func lookup(number: String, day: DateComponents, origin: AirportRef?) async throws -> [Flight] {
        try await AppModel.shared.provider.lookupAll(number: number, day: day, origin: origin)
    }

    @MainActor static var isDemo: Bool { AppModel.shared.provider.isDemo }
}

// MARK: - Search (pure)

enum IntentFlightSearch {
    /// Lowercased, without accents, letters and digits only: "São Paulo" → "saopaulo", "BA-117" → "ba117".
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Words that only join the others ("BA 117 from London to New York").
    private static let joiners: Set<String> = ["to", "from", "flight", "my", "the", "a", "in", "on"]

    /// Everything a flight can be found by.
    static func keys(_ f: Flight) -> [String] {
        var k = f.allNumbers.map { fold($0) }
        for a in [f.departure.airport, f.arrival.airport] + [f.divertedTo].compactMap({ $0 }) {
            k += [fold(a.code), fold(a.icao), fold(a.city), fold(a.name)]
        }
        k += [fold(f.airlineName), fold(f.airlineIATA), fold(f.friendName ?? "")]
        return k.filter { !$0.isEmpty }
    }

    /// True when the query names this flight: its number in any spelling ("ba117", "BA 0117", a codeshare number), or
    /// when every word of it matches a number, airport, city, airline or friend's name.
    static func matches(_ f: Flight, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        if FlightNumber.parse(q) != nil, f.matches(number: q) { return true }
        let keys = keys(f)
        let whole = fold(q)
        if whole.count >= 2, keys.contains(where: { $0.hasPrefix(whole) }) { return true }
        let words = q.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "-" || $0 == "→" })
            .map { fold(String($0)) }
            .filter { !$0.isEmpty && !joiners.contains($0) }
        guard !words.isEmpty else { return false }
        return words.allSatisfy { w in keys.contains { $0.hasPrefix(w) || (w.count >= 3 && $0.contains(w)) } }
    }

    /// Order for pickers and Siri: your flight in the air, your upcoming flights by departure, friends' flights in the
    /// air or upcoming, then what landed in the last day (newest first). Older flights are left out.
    static func suggested(_ flights: [Flight], now: Date) -> [Flight] {
        func rank(_ f: Flight) -> Int? {
            let ph = FlightClock.phase(f, at: now)
            let airborne = ph.hasDeparted && !ph.isFinished && ph != .landed
            let upcoming = !ph.hasDeparted && f.arrival.best > now
            let recent = FlightLanding.landedAt(f, now: now).map { now.timeIntervalSince($0) < 24 * 3600 } ?? false
                || (ph == .cancelled && f.departure.scheduled > now.addingTimeInterval(-24 * 3600))
            switch (f.isFriend, airborne, upcoming, recent) {
            case (false, true, _, _): return 0
            case (false, _, true, _): return 1
            case (true, true, _, _): return 2
            case (true, _, true, _): return 3
            case (_, _, _, true): return 4
            default: return nil
            }
        }
        return flights.compactMap { f in rank(f).map { (f, $0) } }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                // Landed flights newest first, everything else soonest first.
                return a.1 == 4 ? a.0.arrival.best > b.0.arrival.best : a.0.departure.best < b.0.departure.best
            }
            .map(\.0)
    }

    /// The suggested flights, then every other one, most recent first.
    static func all(_ flights: [Flight], now: Date) -> [Flight] {
        let first = suggested(flights, now: now)
        let ids = Set(first.map(\.id))
        return first + flights.filter { !ids.contains($0.id) }.sorted { $0.departure.best > $1.departure.best }
    }

    /// Flights the query names, in the `all` order.
    static func matching(_ query: String, in flights: [Flight], now: Date) -> [Flight] {
        all(flights, now: now).filter { matches($0, query: query) }
    }
}

// MARK: - Landing (pure)

enum FlightLanding {
    /// When the flight touched down, or nil while it hasn't. A diverted flight counts once a landing time is known.
    static func landedAt(_ f: Flight, now: Date) -> Date? {
        switch FlightClock.phase(f, at: now) {
        case .landed, .arrived: return min(FlightClock.landing(f), now)
        case .diverted: return (f.arrival.runway ?? f.arrival.actual).map { min($0, now) }
        default: return nil
        }
    }

    /// The flight that landed most recently within the last `hours`; your own only unless `includeFriends`.
    static func recentlyLanded(_ flights: [Flight], now: Date, withinHours hours: Int, includeFriends: Bool = false) -> Flight? {
        let window = Double(max(1, min(hours, 48))) * 3600
        return flights
            .filter { includeFriends || !$0.isFriend }
            .compactMap { f in landedAt(f, now: now).map { (f, $0) } }
            .filter { now.timeIntervalSince($0.1) <= window }
            .max { $0.1 < $1.1 }?.0
    }

    /// Flights still to land (in the air or yet to leave), soonest departure first. Cancelled and diverted ones are left out.
    static func upcoming(_ flights: [Flight], now: Date, includeFriends: Bool = false, limit: Int = 5) -> [Flight] {
        let list = flights.filter { f in
            let ph = FlightClock.phase(f, at: now)
            return (includeFriends || !f.isFriend) && !ph.isFinished && ph != .landed && f.arrival.best > now
        }
        return Array(list.sorted { $0.departure.best < $1.departure.best }.prefix(max(1, min(limit, 50))))
    }
}

// MARK: - Words for Siri (pure)

enum FlightSpeech {
    /// A city to say aloud, or the airport code when the city is unknown.
    static func place(_ a: AirportRef) -> String { a.city.isEmpty ? a.code : a.city }
}
