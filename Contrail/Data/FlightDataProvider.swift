import Foundation

struct AirportDelayStats: Hashable {
    var departureMedianMin: Int?
    var arrivalMedianMin: Int?
    /// 0 (normal) … 5 (severe), AeroDataBox-style delay index.
    var departureIndex: Double?
    var arrivalIndex: Double?
    var cancelledDepartures: Int?
    var totalDepartures: Int?
}

struct BoardRow: Identifiable, Hashable {
    var id = UUID()
    var number: String
    var airline: String
    var other: AirportRef
    var scheduled: Date
    var revised: Date?
    var status: String
    var terminal: String?
    var gate: String?
    var aircraft: String?
    var best: Date { revised ?? scheduled }

    /// The provider's status word, shown in the user's language.
    var statusLabel: String {
        switch status.lowercased() {
        case "expected": return String(localized: "Expected")
        case "delayed": return String(localized: "Delayed")
        case "checkin": return String(localized: "Check-in open")
        case "boarding": return String(localized: "Boarding")
        case "gateclosed": return String(localized: "Gate closed")
        case "departed": return String(localized: "Departed")
        case "enroute": return String(localized: "En route")
        case "approaching": return String(localized: "Approaching")
        case "arrived": return String(localized: "Arrived")
        case "canceled", "cancelled", "canceleduncertain": return String(localized: "Cancelled")
        case "diverted": return String(localized: "Diverted")
        default: return status
        }
    }
}

struct AirportBoard: Hashable {
    var departures: [BoardRow]
    var arrivals: [BoardRow]
}

protocol FlightDataProvider {
    var displayName: String { get }
    var isDemo: Bool { get }
    /// Flights with this number departing on this local calendar day (as printed on a ticket).
    func flights(number: String, day: DateComponents) async throws -> [Flight]
    func refresh(_ flight: Flight) async throws -> Flight
    func inbound(for flight: Flight) async throws -> InboundLeg?
    func aircraft(registration: String) async throws -> AircraftInfo?
    func airportDelays(_ airport: AirportRef) async throws -> AirportDelayStats?
    func board(_ airport: AirportRef, from: Date, hours: Int) async throws -> AirportBoard
}

extension FlightDataProvider {
    /// Same flight number on each of the previous `days` days, for on-time history and gate predictions.
    func history(of flight: Flight, days: Int) async -> [Flight] {
        var out: [Flight] = []
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = flight.departure.airport.timeZone
        for d in 1...days {
            guard let date = cal.date(byAdding: .day, value: -d, to: flight.departure.scheduled) else { continue }
            let comps = cal.dateComponents([.year, .month, .day], from: date)
            if let hit = try? await flights(number: flight.number, day: comps)
                .first(where: { $0.departure.airport.code == flight.departure.airport.code }) {
                out.append(hit)
            }
        }
        return out
    }

    /// Every leg a number flies on this day (one number can serve A-B-C), earliest first, with listings
    /// of the same leg collapsed. The add-flight UI asks which leg when more than one comes back.
    func lookupAll(number: String, day: DateComponents, origin: AirportRef? = nil) async throws -> [Flight] {
        let all = try await flights(number: number, day: day)
        var legs: [Flight] = []
        for f in all.sorted(by: { $0.departure.scheduled < $1.departure.scheduled }) {
            if let i = legs.firstIndex(where: {
                $0.departure.airport.code == f.departure.airport.code && $0.arrival.airport.code == f.arrival.airport.code
                    && abs($0.departure.scheduled.timeIntervalSince(f.departure.scheduled)) < 3600 }) {
                // Prefer the operating listing over a codeshare one.
                if legs[i].isCodeshared == true && f.isCodeshared != true { legs[i] = f }
            } else {
                legs.append(f)
            }
        }
        if let o = origin, legs.contains(where: { $0.departure.airport.code == o.code }) {
            // Matching origin first, the rest after, so `first` is the best guess.
            legs = legs.filter { $0.departure.airport.code == o.code } + legs.filter { $0.departure.airport.code != o.code }
        }
        return legs
    }

    /// One leg: the one whose origin matches when given, otherwise the earliest.
    func lookup(number: String, day: DateComponents, origin: AirportRef? = nil) async throws -> Flight {
        guard let f = try await lookupAll(number: number, day: day, origin: origin).first else { throw NetError.notFound }
        return f
    }

    /// Flights between two airports, from the origin's departures board.
    func route(from: AirportRef, to: AirportRef, day: Date) async throws -> [BoardRow] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = from.timeZone
        let start = cal.startOfDay(for: day)
        let a = try await board(from, from: start, hours: 12)
        let b = try await board(from, from: start.addingTimeInterval(12 * 3600), hours: 12)
        return (a.departures + b.departures).filter { $0.other.code == to.code }.sorted { $0.scheduled < $1.scheduled }
    }
}

// MARK: - Flight number parsing

enum FlightNumber {
    /// "ua841", "UA 0841", "BA-117" → ("UA", "841"). Accepts 2–3 character airline codes.
    static func parse(_ raw: String) -> (airline: String, number: String)? {
        let s = raw.uppercased().replacingOccurrences(of: "[^A-Z0-9]", with: "", options: .regularExpression)
        guard let m = s.range(of: "^([A-Z0-9]{2}[A-Z]?)([0-9]{1,4})[A-Z]?$", options: .regularExpression) else { return nil }
        let str = String(s[m])
        // Airline designators: 2 chars (may contain one digit) or 3 letters.
        var airlineLen = 2
        let chars = Array(str)
        if chars.count >= 4, chars[2].isLetter { airlineLen = 3 }
        let airline = String(chars[0..<airlineLen])
        guard airline.contains(where: \.isLetter) else { return nil }
        var num = String(chars[airlineLen...]).filter(\.isNumber)
        while num.hasPrefix("0") && num.count > 1 { num.removeFirst() }
        return (airline, num)
    }

    static func display(_ raw: String) -> String {
        guard let p = parse(raw) else { return raw.uppercased() }
        return "\(p.airline) \(p.number)"
    }

    static func compact(_ raw: String) -> String {
        guard let p = parse(raw) else { return raw.uppercased().replacingOccurrences(of: " ", with: "") }
        return p.airline + p.number
    }
}
