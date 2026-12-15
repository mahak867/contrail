import Foundation

// MARK: - Flight traits

/// Facts about one finished flight that badges use (and that a future flight print can share), so every place that
/// asks "was this a red-eye?" gets the same answer.
enum LogbookTraits {
    /// Only flights whose times came from a live or demo source say anything about punctuality; imported and
    /// hand-typed flights carry schedule times only.
    static func hasRealTimes(_ f: Flight) -> Bool { f.source != .imported && f.source != .manual }

    /// Hour of departure on the departure airport's own clock.
    static func localDepartureHour(_ f: Flight) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = f.departure.airport.timeZone
        return cal.component(.hour, from: f.departure.best)
    }

    static func airborneSeconds(_ f: Flight) -> TimeInterval {
        FlightClock.landing(f).timeIntervalSince(FlightClock.takeoff(f))
    }

    /// Leaves between 21:00 and 03:00 local and spends more than 4 hours in the air.
    static func isRedEye(_ f: Flight) -> Bool {
        let h = localDepartureHour(f)
        return (h >= 21 || h < 3) && airborneSeconds(f) > 4 * 3600
    }

    /// Leaves between 04:00 and 07:00 local.
    static func isDawnDeparture(_ f: Flight) -> Bool {
        (4..<7).contains(localDepartureHour(f))
    }

    /// Landed 15 minutes late or less (early counts as on time), the same rule as the Passport on-time score.
    static func isOnTime(_ f: Flight) -> Bool { f.arrival.delayMinutes <= 15 }

    /// Reached the gate 10 minutes or more ahead of schedule.
    static func arrivedEarly(_ f: Flight) -> Bool { hasRealTimes(f) && f.arrival.delayMinutes <= -10 }

    /// Arrived 3 hours or more behind schedule.
    static func hadLongDelay(_ f: Flight) -> Bool { hasRealTimes(f) && f.arrival.delayMinutes >= 180 }

    /// The great-circle path between the two airports, the route the map draws.
    static func path(_ f: Flight) -> [Coord] {
        GeoMath.greatCircle(f.departure.airport.coordinate, f.arrival.airport.coordinate, segments: 96)
    }

    /// The two airports are in different hemispheres. The shorter great circle between two points on the same side of
    /// the equator never leaves that side, so the endpoints decide it.
    static func crossesEquator(_ f: Flight) -> Bool {
        let a = f.departure.airport.lat, b = f.arrival.airport.lat
        return (a > 0 && b < 0) || (a < 0 && b > 0)
    }

    /// The path crosses 180° longitude (the antimeridian, which the date line follows over open ocean).
    static func crossesDateLine(_ f: Flight) -> Bool {
        let p = path(f)
        return zip(p, p.dropFirst()).contains { abs($0.lon - $1.lon) > 180 }
    }

    /// Some point of the path lies inside the Arctic or Antarctic Circle.
    static func isPolar(_ f: Flight) -> Bool {
        path(f).contains { abs($0.lat) >= 66.56 }
    }

    /// Minutes between landing from `a` and leaving on `b` when `b` leaves from where `a` arrived, within a day.
    static func layoverMinutes(from a: Flight, to b: Flight) -> Int? {
        guard a.arrival.airport.code == b.departure.airport.code else { return nil }
        let minutes = Int(b.departure.best.timeIntervalSince(a.arrival.best) / 60)
        return (0...(24 * 60)).contains(minutes) ? minutes : nil
    }
}

// MARK: - Continents

enum EarthContinent: String, CaseIterable, Codable {
    case africa, antarctica, asia, europe, northAmerica, oceania, southAmerica

    private static let southAmericanZones: Set<String> = [
        "Asuncion", "Bahia", "Belem", "Boa_Vista", "Bogota", "Buenos_Aires", "Campo_Grande", "Caracas", "Catamarca", "Cayenne",
        "Cordoba", "Cuiaba", "Eirunepe", "Fortaleza", "Guayaquil", "Guyana", "Jujuy", "La_Paz", "Lima", "Maceio", "Manaus",
        "Mendoza", "Montevideo", "Noronha", "Paramaribo", "Porto_Velho", "Punta_Arenas", "Recife", "Rio_Branco", "Santarem",
        "Santiago", "Sao_Paulo", "Araguaina"
    ]
    private static let africanIslands: Set<String> = [
        "Indian/Antananarivo", "Indian/Comoro", "Indian/Mahe", "Indian/Mauritius", "Indian/Mayotte", "Indian/Reunion",
        "Atlantic/Cape_Verde", "Atlantic/St_Helena"
    ]

    /// The continent of an airport, from its time zone (every airport in the database has one).
    static func of(_ a: AirportRef) -> EarthContinent? { of(timeZone: a.tz) }

    static func of(timeZone tz: String) -> EarthContinent? {
        let parts = tz.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let (region, place) = (parts[0], parts[1])
        if africanIslands.contains(tz) { return .africa }
        switch region {
        case "Africa": return .africa
        case "Europe", "Arctic": return .europe
        case "Antarctica": return .antarctica
        case "Australia": return .oceania
        case "Asia": return ["Nicosia", "Famagusta"].contains(place) ? .europe : .asia
        case "Indian": return .asia
        case "Pacific": return ["Easter", "Galapagos"].contains(place) ? .southAmerica : .oceania
        case "Atlantic":
            switch place {
            case "Bermuda": return .northAmerica
            case "Stanley", "South_Georgia": return .southAmerica
            default: return .europe   // Azores, Canary, Madeira, Faroe, Reykjavik
            }
        case "America":
            return place.hasPrefix("Argentina/") || southAmericanZones.contains(place) ? .southAmerica : .northAmerica
        default: return nil
        }
    }
}

// MARK: - Badges

/// A family of badges about one thing (airports, distance, red-eyes ...). Most have several levels.
enum BadgeFamily: String, CaseIterable, Codable, Identifiable {
    case airports, countries, continents, airlines
    case distance, flights, longest
    case redEye, dawn, dateLine, equator, polar, roundTrip
    case onTime, early
    case longDelay, layover

    var id: String { rawValue }

    /// The value each level needs, lowest first. Distances in kilometres.
    var thresholds: [Double] {
        switch self {
        case .airports: return [5, 10, 25, 50, 100]
        case .countries: return [2, 5, 10, 25, 50]
        case .continents: return [2, 3, 4, 5, 6]
        case .airlines: return [2, 5, 10, 20]
        case .distance: return [10_000, GeoMath.earthCircumferenceKm, 100_000, GeoMath.moonDistanceKm, 2 * GeoMath.moonDistanceKm]
        case .flights: return [1, 10, 25, 50, 100, 250]
        case .longest: return [1_500, 3_000, 6_000, 9_000, 12_000]
        case .redEye, .dawn: return [1, 5, 10]
        case .dateLine, .equator: return [1, 5]
        case .polar: return [1]
        case .roundTrip: return [1, 5, 10]
        case .onTime: return [3, 5, 10, 25]
        case .early: return [1, 5, 10]
        case .longDelay: return [1]
        case .layover: return [1, 5]
        }
    }

    var tiers: [BadgeTier] { thresholds.indices.map { BadgeTier(family: self, level: $0 + 1) } }

    /// Where the badge sits in the grid.
    var section: BadgeSection {
        switch self {
        case .airports, .countries, .continents, .airlines: return .places
        case .distance, .flights, .longest: return .distance
        case .redEye, .dawn, .dateLine, .equator, .polar, .roundTrip: return .journeys
        case .onTime, .early: return .timekeeping
        case .longDelay, .layover: return .fun
        }
    }
}

enum BadgeSection: String, CaseIterable, Identifiable {
    case places, distance, journeys, timekeeping, fun
    var id: String { rawValue }
    var families: [BadgeFamily] { BadgeFamily.allCases.filter { $0.section == self } }
}

/// One level of one badge family. Its id ("airports.2") is what the celebration ledger remembers.
struct BadgeTier: Hashable, Identifiable {
    var family: BadgeFamily
    /// 1-based.
    var level: Int
    var id: String { "\(family.rawValue).\(level)" }
    var threshold: Double { family.thresholds[level - 1] }
    var isTop: Bool { level == family.thresholds.count }
}

/// A level that the logbook has earned: which flight earned it, and when that flight landed.
struct EarnedTier: Hashable, Identifiable {
    var tier: BadgeTier
    var flightID: UUID
    var date: Date
    var id: String { tier.id }
}

/// Where one badge family stands.
struct BadgeProgress: Identifiable, Hashable {
    var family: BadgeFamily
    /// The family's measure today: airports visited, kilometres flown, best on-time run ...
    var value: Double
    /// Earned levels, lowest first.
    var earned: [EarnedTier]

    var id: String { family.rawValue }
    var level: Int { earned.count }
    var isUnlocked: Bool { !earned.isEmpty }
    var isComplete: Bool { earned.count == family.thresholds.count }
    var nextTier: BadgeTier? { isComplete ? nil : BadgeTier(family: family, level: earned.count + 1) }
    /// 0 to 1 toward the next level, counted from zero ("12 of 25" is 0.48). 1 once every level is earned.
    var progress: Double {
        guard let next = nextTier else { return 1 }
        return min(1, max(0, value / next.threshold))
    }
}

/// Every badge family, in grid order, with what has been earned.
struct BadgeBoard {
    var badges: [BadgeProgress]

    var earned: [EarnedTier] { badges.flatMap(\.earned).sorted { $0.date < $1.date || ($0.date == $1.date && $0.id < $1.id) } }
    var earnedCount: Int { badges.reduce(0) { $0 + $1.earned.count } }
    var totalCount: Int { BadgeFamily.allCases.reduce(0) { $0 + $1.thresholds.count } }
    var unlockedFamilies: Int { badges.filter(\.isUnlocked).count }

    func progress(_ family: BadgeFamily) -> BadgeProgress {
        badges.first { $0.family == family } ?? BadgeProgress(family: family, value: 0, earned: [])
    }

    /// The newest earned levels, newest first, one per family.
    func latest(_ n: Int) -> [EarnedTier] {
        var seen = Set<BadgeFamily>()
        return earned.reversed().filter { seen.insert($0.tier.family).inserted }.prefix(n).map { $0 }
    }
}

/// Running totals over the logbook, fed one landed flight at a time in landing order.
struct AchievementTally {
    private(set) var airports = Set<String>()
    private(set) var countries = Set<String>()
    private(set) var continents = Set<EarthContinent>()
    private(set) var airlines = Set<String>()
    private(set) var km = 0.0
    private(set) var flights = 0
    private(set) var longestKm = 0.0
    private(set) var redEyes = 0
    private(set) var dawns = 0
    private(set) var dateLines = 0
    private(set) var equators = 0
    private(set) var polars = 0
    private(set) var flownRoutes = Set<String>()
    private(set) var roundTrips = Set<String>()
    private(set) var currentStreak = 0
    private(set) var bestStreak = 0
    private(set) var earlies = 0
    private(set) var longDelays = 0
    private(set) var layovers = 0
    private var previous: Flight?

    mutating func add(_ f: Flight) {
        for a in [f.departure.airport, f.arrival.airport] {
            if !a.code.isEmpty, a.code != AirportRef.unknown.code { airports.insert(a.code) }
            if !a.country.isEmpty { countries.insert(a.country) }
            if let c = EarthContinent.of(a) { continents.insert(c) }
        }
        let airline = f.airlineIATA.trimmingCharacters(in: .whitespaces).uppercased()
        let airlineKey = airline.isEmpty ? f.airlineName.trimmingCharacters(in: .whitespaces).lowercased() : airline
        if !airlineKey.isEmpty { airlines.insert(airlineKey) }

        let d = f.distanceKm
        km += d
        flights += 1
        longestKm = max(longestKm, d)
        if LogbookTraits.isRedEye(f) { redEyes += 1 }
        if LogbookTraits.isDawnDeparture(f) { dawns += 1 }
        if LogbookTraits.crossesDateLine(f) { dateLines += 1 }
        if LogbookTraits.crossesEquator(f) { equators += 1 }
        if LogbookTraits.isPolar(f) { polars += 1 }

        let from = f.departure.airport.code, to = f.arrival.airport.code
        if from != to {
            flownRoutes.insert("\(from)>\(to)")
            if flownRoutes.contains("\(to)>\(from)") { roundTrips.insert([from, to].sorted().joined(separator: "-")) }
        }

        // Flights without real times neither extend nor break a run; a late one ends it, but the best run is kept.
        if LogbookTraits.hasRealTimes(f) {
            if LogbookTraits.isOnTime(f) {
                currentStreak += 1
                bestStreak = max(bestStreak, currentStreak)
            } else {
                currentStreak = 0
            }
        }
        if LogbookTraits.arrivedEarly(f) { earlies += 1 }
        if LogbookTraits.hadLongDelay(f) { longDelays += 1 }
        if let p = previous, let m = LogbookTraits.layoverMinutes(from: p, to: f), m >= 120 { layovers += 1 }
        previous = f
    }

    func value(_ family: BadgeFamily) -> Double {
        switch family {
        case .airports: return Double(airports.count)
        case .countries: return Double(countries.count)
        case .continents: return Double(continents.count)
        case .airlines: return Double(airlines.count)
        case .distance: return km
        case .flights: return Double(flights)
        case .longest: return longestKm
        case .redEye: return Double(redEyes)
        case .dawn: return Double(dawns)
        case .dateLine: return Double(dateLines)
        case .equator: return Double(equators)
        case .polar: return Double(polars)
        case .roundTrip: return Double(roundTrips.count)
        case .onTime: return Double(bestStreak)
        case .early: return Double(earlies)
        case .longDelay: return Double(longDelays)
        case .layover: return Double(layovers)
        }
    }
}

enum Achievements {
    /// The flights that count: your own (never a friend's), not cancelled, and landed by `now`, in landing order.
    static func countedFlights(_ all: [Flight], now: Date = .now) -> [Flight] {
        all.filter { !$0.isFriend && $0.phase != .cancelled && $0.arrival.best <= now }
            .sorted { $0.arrival.best < $1.arrival.best || ($0.arrival.best == $1.arrival.best && $0.id.uuidString < $1.id.uuidString) }
    }

    /// Every badge family with its earned levels. The same logbook always gives the same board, and an imported
    /// history earns its badges too, each dated by the flight that earned it.
    static func evaluate(_ all: [Flight], now: Date = .now) -> BadgeBoard {
        var tally = AchievementTally()
        var earned: [BadgeFamily: [EarnedTier]] = [:]
        for f in countedFlights(all, now: now) {
            tally.add(f)
            for family in BadgeFamily.allCases {
                let have = earned[family]?.count ?? 0
                let thresholds = family.thresholds
                guard have < thresholds.count else { continue }
                let v = tally.value(family)
                var level = have
                while level < thresholds.count, v >= thresholds[level] - 1e-9 {
                    level += 1
                    earned[family, default: []].append(EarnedTier(tier: BadgeTier(family: family, level: level), flightID: f.id, date: f.arrival.best))
                }
            }
        }
        return BadgeBoard(badges: BadgeFamily.allCases.map { BadgeProgress(family: $0, value: tally.value($0), earned: earned[$0] ?? []) })
    }
}

// MARK: - Celebrations

/// What has already been celebrated, kept so a badge pops up once and only once.
struct CelebrationLedger: Codable, Equatable {
    /// When badges were first checked on this device. Levels earned by flights that landed before then are history,
    /// marked as seen without a pop-up (an existing logbook or an imported file would otherwise flood the screen).
    var since: Date?
    var celebrated: Set<String> = []
}

extension Achievements {
    /// The levels to celebrate now, oldest first, at most one per family (the highest new one), and the ledger with
    /// every earned level marked as seen. Calling it again with the returned ledger gives nothing new.
    static func celebrations(for board: BadgeBoard, ledger: CelebrationLedger, now: Date = .now) -> (show: [EarnedTier], ledger: CelebrationLedger) {
        var next = ledger
        let since = ledger.since ?? now
        next.since = since
        var best: [BadgeFamily: EarnedTier] = [:]
        for e in board.earned where !ledger.celebrated.contains(e.id) {
            next.celebrated.insert(e.id)
            guard ledger.since != nil, e.date > since else { continue }
            if let have = best[e.tier.family], have.tier.level >= e.tier.level { continue }
            best[e.tier.family] = e
        }
        let show = best.values.sorted {
            $0.date < $1.date || ($0.date == $1.date && (BadgeFamily.allCases.firstIndex(of: $0.tier.family) ?? 0) < (BadgeFamily.allCases.firstIndex(of: $1.tier.family) ?? 0))
        }
        return (show, next)
    }

    /// The new levels a flight earned when it landed: what `after` has that `before` (the logbook without it) lacks.
    static func newlyEarned(by flight: Flight, in all: [Flight], now: Date = .now) -> [EarnedTier] {
        let before = Set(evaluate(all.filter { $0.id != flight.id }, now: now).earned.map(\.id))
        return evaluate(all, now: now).earned.filter { !before.contains($0.id) && $0.flightID == flight.id }
    }
}

/// Keeps the ledger in UserDefaults. Screenshot runs never read or write it.
enum CelebrationStore {
    static let key = "badges.celebrations"

    static func load(_ defaults: UserDefaults = .standard) -> CelebrationLedger {
        guard let data = defaults.data(forKey: key), let l = try? JSONDecoder().decode(CelebrationLedger.self, from: data) else { return CelebrationLedger() }
        return l
    }

    static func save(_ l: CelebrationLedger, _ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(l) { defaults.set(data, forKey: key) }
    }
}
