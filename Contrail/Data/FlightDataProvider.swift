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
