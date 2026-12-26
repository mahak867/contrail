import Foundation

/// IATA Bar Coded Boarding Pass (Resolution 792), format code "M", 1 to 4 legs.
///
/// Everything here is untrusted input from a camera or an image, so the parser is strict and pure:
/// it checks lengths and character sets field by field, never indexes out of range, and returns an
/// error instead of guessing. The passenger name is checked for shape and then thrown away: it is
/// not part of the result, never logged and never stored.
struct BoardingPass: Equatable {
    struct Leg: Equatable {
        /// Booking reference (PNR), nil when the pass leaves it blank.
        var bookingCode: String?
        var from: AirportRef
        var to: AirportRef
        /// Operating carrier designator, 2 or 3 characters ("AC", "BA").
        var carrier: String
        /// Flight number without leading zeros and without the operational suffix ("834").
        var flightNumber: String
        /// Day of the flight at the departure airport, as noon local time there.
        var flightDate: Date
        /// Day of the year printed on the pass (1 to 366).
        var julianDay: Int
        /// Compartment letter as printed (F, J, Y ...); airline-specific.
        var compartment: String
        /// Seat such as "12A"; nil for infants, standby or no seat yet.
        var seat: String?
        var sequence: String?
        var passengerStatus: String

        var displayNumber: String { "\(carrier) \(flightNumber)" }
    }

    var legs: [Leg]
    var isETicket: Bool

    enum ParseError: Error, Equatable {
        case notBoardingPass
        case badLength
        case badField(String)
        case unknownAirport(String)
        case dateOutOfRange
    }

    /// Longest payload accepted. Real passes are a few hundred characters; anything bigger is not one.
    static let maxLength = 1_500
    /// Mandatory item sizes per leg, before the 2-hex-digit conditional length: PNR 7, from 3, to 3, carrier 3,
    /// flight 5, date 3, compartment 1, seat 4, sequence 5, status 1.
    private static let legMandatory = 35
    /// Window for resolving the day of the year, relative to today.
    static let dayWindow = -30...330

    // MARK: Parsing

    static func parse(_ raw: String, now: Date = .now,
                      airport: (String) -> AirportRef? = { AirportDatabase.shared.airport($0) }) -> Result<BoardingPass, ParseError> {
        let scalars = Array(raw.unicodeScalars)
        // Fixed header: format code, number of legs, passenger name (20), e-ticket indicator.
        guard scalars.count >= 23, scalars[0] == "M" else { return .failure(.notBoardingPass) }
        guard scalars.count <= maxLength else { return .failure(.badLength) }
        guard scalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) else { return .failure(.badField("characters")) }
        guard let count = Int(String(scalars[1])), (1...4).contains(count) else { return .failure(.badField("legs")) }

        func text(_ a: Int, _ n: Int) -> String { String(String.UnicodeScalarView(scalars[a..<(a + n)])) }
        func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

        // Passenger name: shape check only. The value is deliberately not kept.
        guard matches(text(2, 20), "^[A-Z/][A-Z './-]*$") else { return .failure(.badField("name")) }
        let eticket = text(22, 1)
        guard eticket == "E" || eticket == " " else { return .failure(.badField("eticket")) }

        var legs: [Leg] = []
        var pos = 23
        for _ in 0..<count {
            guard scalars.count - pos >= legMandatory + 2 else { return .failure(.badLength) }
            let pnr = text(pos, 7), from = text(pos + 7, 3), to = text(pos + 10, 3), carrier = text(pos + 13, 3)
            let flight = text(pos + 16, 5), julianText = text(pos + 21, 3), compartment = text(pos + 24, 1)
            let seatText = text(pos + 25, 4), seq = text(pos + 29, 5), status = text(pos + 34, 1)
            let sizeText = text(pos + legMandatory, 2)

            guard matches(pnr, "^[A-Z0-9]{1,7} *$") || pnr == "       " else { return .failure(.badField("pnr")) }
            guard matches(from, "^[A-Z]{3}$"), matches(to, "^[A-Z]{3}$") else { return .failure(.badField("airport")) }
            guard from != to else { return .failure(.badField("airport")) }
            guard let fromRef = airport(from) else { return .failure(.unknownAirport(from)) }
            guard let toRef = airport(to) else { return .failure(.unknownAirport(to)) }
            guard matches(carrier, "^[A-Z0-9]{2}[A-Z0-9 ]$"), carrier.contains(where: \.isLetter) else { return .failure(.badField("carrier")) }
            guard matches(flight, "^ *[0-9]{1,4}[A-Z ]$") else { return .failure(.badField("flight")) }
            guard matches(julianText, "^[0-9]{3}$"), let julian = Int(julianText), (1...366).contains(julian) else { return .failure(.badField("date")) }
            guard matches(compartment, "^[A-Z]$") else { return .failure(.badField("compartment")) }
            guard matches(seq, "^[0-9 ]{4}[0-9A-Z ]$") else { return .failure(.badField("sequence")) }
            guard matches(status, "^[0-9A-Z ]$") else { return .failure(.badField("status")) }
            guard matches(sizeText, "^[0-9A-F]{2}$"), let condLen = Int(sizeText, radix: 16) else { return .failure(.badField("size")) }

            // Flight number: leading zeros and spaces off, never empty or all zeros.
            let digits = flight.filter(\.isNumber).drop { $0 == "0" }
            guard !digits.isEmpty else { return .failure(.badField("flight")) }

            // Seat: 3-digit row plus letter ("012C"), or blank, or "INF" for an infant.
            var seat: String?
            if matches(seatText, "^[0-9 ]{3}[A-Z]$") {
                let row = seatText.dropLast().filter(\.isNumber).drop { $0 == "0" }
                guard !row.isEmpty else { return .failure(.badField("seat")) }
                seat = String(row) + String(seatText.last!)
            } else if seatText.trimmingCharacters(in: .whitespaces).isEmpty || seatText == "INF " {
                seat = nil
            } else { return .failure(.badField("seat")) }

            guard let date = resolveDay(julian, at: fromRef.timeZone, now: now) else { return .failure(.dateOutOfRange) }

            // The conditional block (version, passenger details, baggage, airline use) is skipped by its declared length.
            let next = pos + legMandatory + 2 + condLen
            guard next <= scalars.count else { return .failure(.badLength) }
            let trimmedPNR = pnr.trimmingCharacters(in: .whitespaces)
            legs.append(Leg(bookingCode: trimmedPNR.isEmpty ? nil : trimmedPNR, from: fromRef, to: toRef,
                            carrier: carrier.trimmingCharacters(in: .whitespaces), flightNumber: String(digits), flightDate: date,
                            julianDay: julian, compartment: compartment, seat: seat,
                            sequence: seq.trimmingCharacters(in: .whitespaces).isEmpty ? nil : seq.trimmingCharacters(in: .whitespaces),
                            passengerStatus: status.trimmingCharacters(in: .whitespaces)))
            pos = next
        }
        // Nothing may follow the last leg except the optional security block, which starts with "^".
        if pos < scalars.count, scalars[pos] != "^" { return .failure(.badLength) }
        return .success(BoardingPass(legs: legs, isETicket: eticket == "E"))
    }

    /// The pass prints only the day of the year. Pick the date within -30...+330 days of today at the
    /// departure airport; a pass outside that window is rejected rather than guessed at.
    static func resolveDay(_ julian: Int, at tz: TimeZone, now: Date) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let today = cal.startOfDay(for: now)
        let year = cal.component(.year, from: now)
        for y in [year - 1, year, year + 1] {
            guard let jan1 = cal.date(from: DateComponents(year: y, month: 1, day: 1)),
                  let day = cal.date(byAdding: .day, value: julian - 1, to: jan1),
                  cal.component(.year, from: day) == y,            // day 366 in a common year spills over: not valid
                  let offset = cal.dateComponents([.day], from: today, to: day).day,
                  dayWindow.contains(offset) else { continue }
            return cal.date(bySettingHour: 12, minute: 0, second: 0, of: day)
        }
        return nil
    }

    // MARK: Import

    /// Cabin from the compartment letter. Airlines differ, so this is a best guess the user can edit.
    static func cabin(forCompartment c: String) -> String {
        switch c {
        case "F", "A": return "First"
        case "J", "C", "D", "Z", "I": return "Business"
        case "W", "P": return "Premium economy"
        default: return "Economy"
        }
    }
}

extension BoardingPass.Leg {
    /// An import candidate for the confirm step. Carries no passenger name.
    var candidate: ImportCandidate {
        ImportCandidate(number: displayNumber, date: flightDate, from: from, to: to, seat: seat,
                        cabin: BoardingPass.cabin(forCompartment: compartment), bookingCode: bookingCode, source: "Boarding pass")
    }
}
