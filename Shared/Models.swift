import Foundation

// MARK: - Airport

struct AirportRef: Codable, Hashable, Identifiable {
    var iata: String
    var icao: String
    var name: String
    var city: String
    var country: String
    var lat: Double
    var lon: Double
    var tz: String

    var id: String { iata.isEmpty ? icao : iata }
    var code: String { iata.isEmpty ? icao : iata }
    var timeZone: TimeZone { TimeZone(identifier: tz) ?? .current }

    static let unknown = AirportRef(iata: "???", icao: "", name: String(localized: "Unknown airport"), city: "", country: "", lat: 0, lon: 0, tz: TimeZone.current.identifier)
}

// MARK: - Flight phase

enum FlightPhase: String, Codable, CaseIterable {
    case scheduled, checkIn, boarding, gateClosed, taxiOut, enRoute, landed, arrived, cancelled, diverted, unknown

    var label: String {
        switch self {
        case .scheduled: return String(localized: "Scheduled")
        case .checkIn: return String(localized: "Check-in open")
        case .boarding: return String(localized: "Boarding")
        case .gateClosed: return String(localized: "Gate closed")
        case .taxiOut: return String(localized: "Taxiing")
        case .enRoute: return String(localized: "In the air")
        case .landed: return String(localized: "Landed")
        case .arrived: return String(localized: "Arrived")
        case .cancelled: return String(localized: "Cancelled")
        case .diverted: return String(localized: "Diverted")
        case .unknown: return String(localized: "Unknown")
        }
    }

    var isAirborne: Bool { self == .enRoute }
    var isFinished: Bool { self == .arrived || self == .cancelled || self == .diverted }
    var hasDeparted: Bool { [.taxiOut, .enRoute, .landed, .arrived, .diverted].contains(self) }
}

// MARK: - Endpoint

struct FlightEndpoint: Codable, Hashable {
    var airport: AirportRef
    /// Scheduled gate time (out for departure, in for arrival).
    var scheduled: Date
    /// Latest estimate from the airline or our own forecast.
    var revised: Date?
    /// Actual gate time.
    var actual: Date?
    /// Actual runway time (takeoff for departure, landing for arrival).
    var runway: Date?
    var terminal: String?
    var gate: String?
    var baggageBelt: String?
    var checkInDesk: String?
    var runwayName: String?

    /// Best-known gate time.
    var best: Date { actual ?? revised ?? scheduled }
    /// Minutes late against schedule (negative = early).
    var delayMinutes: Int { Int((best.timeIntervalSince(scheduled) / 60).rounded()) }
}

// MARK: - Aircraft

struct AircraftInfo: Codable, Hashable {
    var registration: String?
    /// ICAO 24-bit transponder address in hex, used for live positions.
    var icao24: String?
    var model: String?
    var typeCode: String?
    var ageYears: Double?
    var firstFlight: Date?
    var deliveryDate: Date?
    var seats: Int?
    var engines: String?
    var operatorName: String?
    var photoURL: URL?
    var photoCredit: String?

    var isWidebody: Bool {
        let m = (model ?? "").lowercased()
        let wide = ["777", "787", "747", "767", "a330", "a340", "a350", "a380", "a300", "a310", "md-11", "il-96", "a339", "a359", "b77", "b78", "b74"]
        return wide.contains { m.contains($0) }
    }

    /// Typical cruise speed and range for the family, for the "Where's my plane" card.
    var performance: (cruiseKt: Int, rangeKm: Int)? {
        let m = (model ?? "").lowercased()
        let table: [(String, Int, Int)] = [
            ("a380", 488, 15_000), ("747", 492, 14_300), ("777", 490, 13_600), ("787", 488, 13_500),
            ("a350", 488, 15_000), ("a330", 470, 12_000), ("a340", 475, 13_500), ("767", 459, 11_000),
            ("a321", 450, 7_400), ("a320", 450, 6_300), ("a319", 450, 6_900), ("a220", 447, 6_300),
            ("737 max", 453, 6_500), ("737", 453, 5_600), ("757", 459, 7_200), ("e19", 447, 4_500),
            ("e17", 447, 3_700), ("crj", 447, 3_000), ("atr", 275, 1_500), ("dash 8", 360, 2_000), ("q400", 360, 2_000)
        ]
        for (k, kt, km) in table where m.contains(k) { return (kt, km) }
        return nil
    }
}

// MARK: - Live position

struct LivePosition: Codable, Hashable {
    var lat: Double
    var lon: Double
    var altitudeFt: Double?
    var groundSpeedKt: Double?
    var trackDeg: Double?
    var verticalRateFpm: Double?
    var onGround: Bool
    var reportedAt: Date
    var source: String
}

// MARK: - Inbound aircraft ("Where's my plane")

struct InboundLeg: Codable, Hashable {
    var number: String
    var from: AirportRef
    var departure: Date
    var departureScheduled: Date
    var arrival: Date
    var arrivalScheduled: Date
    var phase: FlightPhase
    var position: LivePosition?
    /// The legs the same aircraft flew before this one (oldest first), from the same lookup. Optional so older saved flights still decode.
    var earlier: [PlaneLeg]? = nil

    var arrivalDelayMinutes: Int { Int((arrival.timeIntervalSince(arrivalScheduled) / 60).rounded()) }
}

/// One earlier flight of the aircraft that will fly yours.
struct PlaneLeg: Codable, Hashable {
    var number: String
    var from: AirportRef
    var to: AirportRef
    var departureScheduled: Date
    var departure: Date
    var arrivalScheduled: Date
    var arrival: Date
    var phase: FlightPhase

    var arrivalDelayMinutes: Int { Int((arrival.timeIntervalSince(arrivalScheduled) / 60).rounded()) }
}

// MARK: - Change log

struct FlightEvent: Codable, Hashable, Identifiable {
    enum Kind: String, Codable {
        case added, gateChange, terminalChange, delay, earlier, cancelled, diverted, aircraftChange
        case baggageBelt, departed, takeoff, landed, arrived, inboundLate, checkInOpen, boarding, note
        case tailAssigned, morningBrief, airportDisruption
        /// The airline changed the schedule (time, number or airports) against what was booked.
        case scheduleChange
        /// Holding, a go-around or a long slow stretch seen in the ADS-B track near the arrival.
        case arrivalPattern
    }
    var id = UUID()
    var date: Date
    var kind: Kind
    var message: String
    /// Compact form for combined notifications, e.g. "Gate B12 → C3".
    var short: String?
    /// True for a delay our own forecast expects and the airline hasn't announced. Nil on events saved by older versions.
    var isForecast: Bool? = nil
}

// MARK: - Delay forecast

struct DelayForecast: Codable, Hashable {
    /// Expected departure delay in minutes.
    var expectedMinutes: Int
    /// Probabilities for: on time (<15), 15–29, 30–59, 60+, cancelled. Sum to 1.
    var buckets: [Double]
    var reasons: [String]
    var confidence: Confidence
    var computedAt: Date

    enum Confidence: String, Codable { case low, medium, high }

    static var bucketLabels: [String] {
        [String(localized: "On time"), String(localized: "15–29 min"), String(localized: "30–59 min"), String(localized: "60+ min"), String(localized: "Cancelled")]
    }
}

// MARK: - Provenance

/// The fields whose source and age we track and show.
enum TrackedField: String, Codable, CaseIterable {
    case depTime, arrTime, depGate, arrGate, depTerminal, arrTerminal, belt, status, position, aircraft
}

/// Where a value came from and when it was last seen to be true.
struct FieldStamp: Codable, Hashable {
    /// Human-readable source, e.g. "AeroDataBox", "OpenSky ADS-B", "FAA", "Boarding pass", "You".
    var source: String
    /// Last time a source reported this value (re-confirming the same value moves this forward).
    var observedAt: Date
    /// When the value last changed.
    var changedAt: Date?
}

enum Freshness: String { case fresh, aging, stale, unknown }

extension Flight {
    func stamp(_ field: TrackedField) -> FieldStamp? { stamps?[field.rawValue] }

    mutating func setStamp(_ field: TrackedField, source: String, at date: Date, changed: Bool) {
        var all = stamps ?? [:]
        let prev = all[field.rawValue]
        all[field.rawValue] = FieldStamp(source: source, observedAt: date, changedAt: changed ? date : (prev?.changedAt ?? date))
        stamps = all
    }

    /// How current a field is: fresh under 15 min, aging under 60 min, stale beyond. Position uses 2 / 5 min.
    func freshness(_ field: TrackedField, now: Date = .now) -> Freshness {
        guard let s = stamp(field) else { return .unknown }
        let age = now.timeIntervalSince(s.observedAt)
        let (fresh, aging): (TimeInterval, TimeInterval) = field == .position ? (120, 300) : (900, 3600)
        return age < fresh ? .fresh : age < aging ? .aging : .stale
    }

    /// All numbers this flight is known by, operating first.
    var allNumbers: [String] {
        var seen = Set<String>()
        return ([operatingNumber ?? number, number] + (marketingNumbers ?? [])).filter { seen.insert($0).inserted }
    }
}

// MARK: - Personal settings types

enum TravelReason: String, Codable, CaseIterable, Identifiable {
    case personal, business, crew
    var id: String { rawValue }
    var label: String {
        switch self {
        case .personal: return String(localized: "Personal")
        case .business: return String(localized: "Business")
        case .crew: return String(localized: "Crew")
        }
    }
}

/// Someone whose flights you follow through share links. Array order in settings is the display order.
struct FriendProfile: Codable, Hashable, Identifiable {
    enum AlertLevel: String, Codable, CaseIterable, Identifiable {
        case none, justLanded, basics, everything
        var id: String { rawValue }
        var label: String {
            switch self {
            case .none: String(localized: "None")
            case .justLanded: String(localized: "Just landed")
            case .basics: String(localized: "Basics")
            case .everything: String(localized: "Everything")
            }
        }
    }
    var name: String
    var alertLevel: AlertLevel = .basics
    var id: String { name }
}

extension FriendProfile {
    private enum CodingKeys: String, CodingKey { case name, alertLevel }

    /// Tolerant of a saved friend that lacks `alertLevel` (or holds an unknown one): one bad entry must not reset all settings.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        alertLevel = (try? c.decodeIfPresent(AlertLevel.self, forKey: .alertLevel)) ?? .basics
    }
}

/// Minutes for each step between arriving at the airport and reaching the gate.
struct AirportRoutine: Codable, Hashable {
    var parking = 10
    var bagDrop = 15
    var security = 25
    var lounge = 0
    var walkToGate = 10
    var total: Int { parking + bagDrop + security + lounge + walkToGate }
}

extension AirportRoutine {
    private enum CodingKeys: String, CodingKey { case parking, bagDrop, security, lounge, walkToGate }

    /// Missing steps keep their defaults, so a routine saved by an older version still loads.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parking = try c.decodeIfPresent(Int.self, forKey: .parking) ?? parking
        bagDrop = try c.decodeIfPresent(Int.self, forKey: .bagDrop) ?? bagDrop
        security = try c.decodeIfPresent(Int.self, forKey: .security) ?? security
        lounge = try c.decodeIfPresent(Int.self, forKey: .lounge) ?? lounge
        walkToGate = try c.decodeIfPresent(Int.self, forKey: .walkToGate) ?? walkToGate
    }
}

// MARK: - Flight

enum DataSource: String, Codable { case live, manual, demo, imported }

struct Flight: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    /// Display number, e.g. "UA 841".
    var number: String
    var airlineName: String
    var airlineIATA: String
    var callsign: String?
    var departure: FlightEndpoint
    var arrival: FlightEndpoint
    var phase: FlightPhase = .scheduled
    /// True when the phase came from the data source; false when we derive it from the clock.
    var phaseIsReported: Bool = false
    var aircraft: AircraftInfo?
    var position: LivePosition?
    var inbound: InboundLeg?
    var forecast: DelayForecast?
    var events: [FlightEvent] = []

    // Personal details (never shared).
    var seat: String?
    var cabin: String?
    var bookingCode: String?
    var notes: String?
    /// Why you're flying. Crew mutes passenger-only alerts (check-in, baggage). Optional so older saved flights still decode.
    var travelReason: TravelReason?

    var source: DataSource = .manual
    var lastUpdated: Date?
    /// Set when the flight belongs to someone else (Friends).
    var friendName: String?
    var divertedTo: AirportRef?

    // Accuracy and provenance. Optional so older saved flights still decode.
    /// Where each tracked field last came from and when it was last confirmed, keyed by `TrackedField.rawValue`.
    var stamps: [String: FieldStamp]?
    /// Operating carrier's flight number when `number` is a marketing (codeshare) number, e.g. "AA 6155" sold, "BA 117" operated.
    var operatingNumber: String?
    /// Other numbers this same flight is sold under.
    var marketingNumbers: [String]?
    /// True when the source says this listing is a codeshare (marketing) one.
    var isCodeshared: Bool?
    /// True when the status and times come from the operating flight itself.
    var operatingVerified: Bool?
    /// Recent gate sightings, used to suppress gate flip-flops.
    var gateLog: [GateSighting]?

    var isFriend: Bool { friendName != nil }
    var distanceKm: Double { GeoMath.distanceKm(departure.airport.coordinate, arrival.airport.coordinate) }
    var scheduledDuration: TimeInterval { arrival.scheduled.timeIntervalSince(departure.scheduled) }
    var bestDuration: TimeInterval { arrival.best.timeIntervalSince(departure.best) }
    var flightNumberDigits: String { number.filter(\.isNumber) }
    var routeKey: String { "\(departure.airport.code)-\(arrival.airport.code)" }

    var serviceDay: Date { departure.scheduled }

    /// True when `n` is this flight's number or one of its operating or marketing aliases.
    func matches(number n: String) -> Bool {
        func key(_ raw: String) -> String {
            var s = raw.uppercased().filter { $0.isLetter || $0.isNumber }
            // Drop leading zeros of the numeric part: "UA0841" == "UA841".
            if let i = s.firstIndex(where: \.isNumber) {
                var digits = String(s[i...])
                while digits.hasPrefix("0") && digits.count > 1 { digits.removeFirst() }
                s = String(s[..<i]) + digits
            }
            return s
        }
        let k = key(n)
        return allNumbers.contains { key($0) == k }
    }

    /// True when the two records share any flight number, counting operating and marketing aliases.
    func sharesNumber(with other: Flight) -> Bool { other.allNumbers.contains { matches(number: $0) } }

    /// Whole minutes since the newest status or time confirmation (falls back to `lastUpdated`). Nil when never confirmed.
    func minutesSinceUpdate(now: Date = .now) -> Int? {
        let seen = [stamp(.status), stamp(.depTime), stamp(.arrTime)].compactMap { $0?.observedAt }
        guard let latest = seen.max() ?? lastUpdated else { return nil }
        return max(0, Int(now.timeIntervalSince(latest) / 60))
    }

    /// Inside the window from 3 h before departure to 1 h after scheduled arrival, with no status or time
    /// confirmation newer than 30 min. Only for live-sourced flights.
    func isUnconfirmed(now: Date = .now) -> Bool {
        guard source == .live else { return false }
        guard now >= departure.scheduled.addingTimeInterval(-3 * 3600),
              now <= arrival.scheduled.addingTimeInterval(3600) else { return false }
        let seen = [stamp(.status), stamp(.depTime), stamp(.arrTime)].compactMap { $0?.observedAt }
        guard let latest = seen.max() ?? lastUpdated else { return true }
        return now.timeIntervalSince(latest) > 30 * 60
    }
}

/// One observation of a gate, for flip-flop suppression.
extension Flight {
    /// When the departure gate last moved from one gate to another. The gate log only appends on a change, so every
    /// departure entry after the first is a real move; a first assignment is not counted. Shared by app, widgets and watch.
    var lastDepartureGateMove: Date? {
        let dep = (gateLog ?? []).filter { $0.side == "dep" }.sorted { $0.at < $1.at }
        return dep.count > 1 ? dep.last?.at : nil
    }
}

struct GateSighting: Codable, Hashable {
    /// "dep" or "arr".
    var side: String
    var gate: String
    var norm: String
    var at: Date
}

// MARK: - Coordinates without importing CoreLocation (Shared also builds for widgets / watch)

struct Coord: Codable, Hashable {
    var lat: Double
    var lon: Double
}

extension AirportRef {
    var coordinate: Coord { Coord(lat: lat, lon: lon) }
}

extension LivePosition {
    var coordinate: Coord { Coord(lat: lat, lon: lon) }
}
