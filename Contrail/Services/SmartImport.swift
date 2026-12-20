import Foundation

/// A part of an import candidate that the on-device model filled in rather than the rule-based parser. The review list
/// marks these as suggested so the user checks them before tapping Add.
enum SuggestedField: String, Hashable, CaseIterable {
    case number, date, route, bookingCode
}

/// One flight the on-device model proposed, as the plain strings it generated. Nothing here is trusted: every proposal
/// goes through `SmartImport.validate` before it can reach the review list.
struct ProposedFlight: Equatable {
    var flightNumber: String
    /// yyyy-MM-dd, the local departure day.
    var date: String
    /// IATA airport codes.
    var origin: String
    var destination: String
    /// HH:mm local departure time, or empty when the text gave none.
    var departureTime: String = ""
    /// Empty when the text gave none.
    var bookingReference: String = ""
}

/// The pure half of on-device import: when to ask the model, how to check what it proposes, and how to merge its
/// proposals with what the rule-based `ImportParser` found. The model call itself lives in `OnDeviceFlightReader`.
enum SmartImport {
    /// The on-device model has a small context window; booking emails put the flights near the top.
    static let maxInputCharacters = 6_000
    /// A booking rarely holds more legs than this, and each one may trigger a network lookup.
    static let maxProposals = 8
    /// How far back and ahead a proposed date may be. Older trips are fine for the Passport; airlines sell about a year out.
    static let maxYearsBack = 30
    static let maxDaysAhead = 400

    static let instructions = """
    You read travel booking confirmations, itineraries and messages and list the flights in them. \
    Only list flights that the text states. Never invent a flight, a date or an airport. \
    Use the airline's IATA flight number, the three-letter IATA airport codes, the local departure date as yyyy-MM-dd \
    and the local departure time as HH:mm. Leave a field empty when the text does not give it.
    """

    /// Whether the rules left anything for the model to do: no flights at all, or a flight without both airports or a date.
    static func needsModel(_ rule: [ImportCandidate]) -> Bool {
        rule.isEmpty || rule.contains { $0.from == nil || $0.to == nil || ($0.date == nil && $0.departureTime == nil) }
    }

    /// The prompt for one piece of text, cut to fit the model. Today's date lets it place dates written without a year.
    static func prompt(for text: String, now: Date = .now) -> String {
        let clipped = String(text.prefix(maxInputCharacters))
        let today = DateParse.localDay(now, tz: .current)
        return "Today is \(today). List every flight in this text:\n\n\(clipped)"
    }

    /// Checks one proposal with plain code: a real flight number, two different airports from the app's airport list,
    /// a real calendar date in a plausible range. Returns nil for anything that fails, so a made-up flight never shows.
    static func validate(_ p: ProposedFlight, source: String, now: Date = .now,
                         airport: (String) -> AirportRef? = { AirportDatabase.shared.airport($0) }) -> ImportCandidate? {
        guard let parsed = FlightNumber.parse(p.flightNumber.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        guard let from = iata(p.origin, airport: airport), let to = iata(p.destination, airport: airport), from.code != to.code else { return nil }
        let tz = from.timeZone
        guard let day = calendarDay(p.date, tz: tz), plausible(day, now: now) else { return nil }
        let departure = clock(p.departureTime, on: day, tz: tz)
        var fields: Set<SuggestedField> = [.number, .date, .route]
        let code = bookingCode(p.bookingReference)
        if code != nil { fields.insert(.bookingCode) }
        var c = ImportCandidate(number: "\(parsed.airline) \(parsed.number)", date: day, from: from, to: to,
                                departureTime: departure, bookingCode: code, source: source)
        c.suggested = fields
        return c
    }

    /// Puts the model's checked proposals together with the rule-based results. Rule-based values always win; the model
    /// only fills gaps in a matching flight (same number, same day when both have one) or adds flights the rules missed.
    static func merge(rule: [ImportCandidate], proposed: [ImportCandidate]) -> [ImportCandidate] {
        var pool: [ImportCandidate] = []
        var seen = Set<String>()
        for p in proposed where seen.insert(key(p)).inserted { pool.append(p) }

        var out: [ImportCandidate] = []
        for var c in rule {
            let number = FlightNumber.compact(c.number)
            let cDay = day(of: c)
            guard let i = pool.firstIndex(where: { FlightNumber.compact($0.number) == number && (cDay == nil || day(of: $0) == cDay) }) else {
                out.append(c)
                continue
            }
            let p = pool.remove(at: i)
            if c.from == nil && c.to == nil {
                c.from = p.from; c.to = p.to; c.suggested.insert(.route)
            } else if c.to == nil, c.from?.code == p.from?.code, p.to != nil {
                c.to = p.to; c.suggested.insert(.route)
            } else if c.from == nil, c.to?.code == p.to?.code, p.from != nil {
                c.from = p.from; c.suggested.insert(.route)
            }
            if c.date == nil && c.departureTime == nil {
                c.date = p.date; c.departureTime = p.departureTime; c.suggested.insert(.date)
            }
            if c.bookingCode == nil, let code = p.bookingCode {
                c.bookingCode = code; c.suggested.insert(.bookingCode)
            }
            out.append(c)
        }
        // Flights the rules missed, unless the rules already have that number on that day.
        let ruleKeys = Set(out.map(key))
        for p in pool where !ruleKeys.contains(key(p)) && out.count < rule.count + maxProposals { out.append(p) }
        return out
    }

    // MARK: Checks

    static func iata(_ raw: String, airport: (String) -> AirportRef?) -> AirportRef? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 3, code.allSatisfy({ $0.isASCII && $0.isLetter }), let a = airport(code), a.iata == code else { return nil }
        return a
    }

    /// Midnight of a yyyy-MM-dd day in `tz`, or nil when the string isn't a real calendar date (2025-02-30 is not).
    static func calendarDay(_ raw: String, tz: TimeZone) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let comps = DateComponents(year: y, month: m, day: d)
        guard comps.isValidDate(in: cal), let date = cal.date(from: comps) else { return nil }
        return date
    }

    static func plausible(_ day: Date, now: Date) -> Bool {
        let cal = Calendar(identifier: .gregorian)
        guard let earliest = cal.date(byAdding: .year, value: -maxYearsBack, to: now),
              let latest = cal.date(byAdding: .day, value: maxDaysAhead, to: now) else { return false }
        return day >= earliest && day <= latest
    }

    /// An HH:mm (or H:mm) clock time on `day`, or nil when there is none or it isn't a real time.
    static func clock(_ raw: String, on day: Date, tz: TimeZone) -> Date? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal.date(byAdding: .minute, value: h * 60 + m, to: cal.startOfDay(for: day))
    }

    /// Booking references are 5 to 8 letters and digits; anything else is dropped rather than shown.
    static func bookingCode(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard (5...8).contains(s.count), s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return s
    }

    private static func day(of c: ImportCandidate) -> String? {
        (c.date ?? c.departureTime).map { DateParse.localDay($0, tz: c.from?.timeZone ?? .current) }
    }

    private static func key(_ c: ImportCandidate) -> String {
        FlightNumber.compact(c.number) + "|" + (day(of: c) ?? "")
    }
}
