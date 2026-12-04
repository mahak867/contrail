import XCTest
@testable import Contrail

/// BCBP (IATA Resolution 792) parsing. Every string here is synthetic.
final class BoardingPassTests: XCTestCase {
    // MARK: Helpers

    private let now = ISO8601DateFormatter().date(from: "2026-08-01T12:00:00Z")!   // day 213 of 2026
    private let known: Set<String> = ["YUL", "FRA", "LHR", "JFK", "SIN"]

    private func airport(_ code: String) -> AirportRef? {
        known.contains(code) ? AirportRef(iata: code, icao: "", name: code, city: code, country: "XX", lat: 0, lon: 0, tz: "UTC") : nil
    }

    private func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }

    private func header(_ legs: Int, name: String = "DOE/JANE", eticket: String = "E") -> String { "M\(legs)" + pad(name, 20) + eticket }

    private func leg(pnr: String = "ABC123", from: String = "YUL", to: String = "FRA", carrier: String = "AC", flight: String = "0834",
                     julian: String = "226", compartment: String = "F", seat: String = "001A", seq: String = "0025", status: String = "1",
                     cond: String = "") -> String {
        pad(pnr, 7) + from + to + pad(carrier, 3) + pad(flight, 5) + julian + compartment + seat + pad(seq, 5) + status
            + String(format: "%02X", cond.count) + cond
    }

    private func parse(_ raw: String, now: Date? = nil) -> Result<BoardingPass, BoardingPass.ParseError> {
        BoardingPass.parse(raw, now: now ?? self.now, airport: airport)
    }

    private func ok(_ raw: String, now: Date? = nil, file: StaticString = #filePath, line: UInt = #line) -> BoardingPass? {
        switch parse(raw, now: now) {
        case .success(let p): return p
        case .failure(let e): XCTFail("unexpected \(e)", file: file, line: line); return nil
        }
    }

    private func failure(_ raw: String, now: Date? = nil) -> BoardingPass.ParseError? {
        if case .failure(let e) = parse(raw, now: now) { return e }
        return nil
    }

    private func utcDay(_ d: Date) -> DateComponents {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.dateComponents([.year, .month, .day], from: d)
    }

    // MARK: Valid passes

    func testSingleLeg() throws {
        let pass = try XCTUnwrap(ok(header(1) + leg()))
        XCTAssertTrue(pass.isETicket)
        XCTAssertEqual(pass.legs.count, 1)
        let l = pass.legs[0]
        XCTAssertEqual(l.bookingCode, "ABC123")
        XCTAssertEqual(l.from.code, "YUL")
        XCTAssertEqual(l.to.code, "FRA")
        XCTAssertEqual(l.carrier, "AC")
        XCTAssertEqual(l.flightNumber, "834")
        XCTAssertEqual(l.displayNumber, "AC 834")
        XCTAssertEqual(l.julianDay, 226)
        XCTAssertEqual(l.compartment, "F")
        XCTAssertEqual(l.seat, "1A")
        XCTAssertEqual(l.sequence, "0025")
        XCTAssertEqual(l.passengerStatus, "1")
        XCTAssertEqual(utcDay(l.flightDate), DateComponents(year: 2026, month: 8, day: 14))
    }

    func testTwoLegsWithConditionalSections() throws {
        let raw = header(2, eticket: " ")
            + leg(from: "YUL", to: "LHR", carrier: "BA", flight: "0092", julian: "226", compartment: "J", seat: "012C", cond: ">60" + String(repeating: "X", count: 7))
            + leg(pnr: "ABC123", from: "LHR", to: "SIN", carrier: "BA", flight: "0011", julian: "227", compartment: "J", seat: "034K", cond: "")
        let pass = try XCTUnwrap(ok(raw))
        XCTAssertFalse(pass.isETicket)
        XCTAssertEqual(pass.legs.map(\.displayNumber), ["BA 92", "BA 11"])
        XCTAssertEqual(pass.legs.map { $0.to.code }, ["LHR", "SIN"])
        XCTAssertEqual(pass.legs.map(\.seat), ["12C", "34K"])
        XCTAssertEqual(utcDay(pass.legs[1].flightDate), DateComponents(year: 2026, month: 8, day: 15))
        // Same shape through the importer: one candidate per leg, no passenger name anywhere.
        let candidates = pass.legs.map(\.candidate)
        XCTAssertEqual(candidates.count, 2)
        XCTAssertTrue(candidates.allSatisfy { $0.notes == nil })
        XCTAssertEqual(candidates[0].cabin, "Business")
    }

    func testSeatForms() throws {
        XCTAssertEqual(try XCTUnwrap(ok(header(1) + leg(seat: "012C"))).legs[0].seat, "12C")
        XCTAssertEqual(try XCTUnwrap(ok(header(1) + leg(seat: "  7F"))).legs[0].seat, "7F")
        XCTAssertNotNil(failure(header(1) + leg(seat: " 7F ")))
        XCTAssertNil(try XCTUnwrap(ok(header(1) + leg(seat: "INF "))).legs[0].seat)
        XCTAssertNil(try XCTUnwrap(ok(header(1) + leg(seat: "    "))).legs[0].seat)
        XCTAssertNotNil(failure(header(1) + leg(seat: "0000")))
        XCTAssertNotNil(failure(header(1) + leg(seat: "12-A")))
    }

    func testSecurityBlockAfterLastLegIsAllowed() {
        XCTAssertNotNil(ok(header(1) + leg(cond: ">60") + "^160MEUCIQDabcdef"))
    }

    func testPassengerNameIsNotRetained() throws {
        let pass = try XCTUnwrap(ok(header(1, name: "SECRET/PERSON") + leg()))
        XCTAssertFalse("\(pass)".contains("SECRET"))
        XCTAssertNil(pass.legs.map(\.candidate).first?.notes)
    }

    // MARK: Dates

    func testJulianDayWindow() {
        // Today is day 213 of 2026. -30 days is day 183 (this year); day 182 would be 334 days ahead next year, so it is out.
        XCTAssertEqual(utcDay(BoardingPass.resolveDay(183, at: TimeZone(identifier: "UTC")!, now: now)!), DateComponents(year: 2026, month: 7, day: 2))
        XCTAssertNil(BoardingPass.resolveDay(182, at: TimeZone(identifier: "UTC")!, now: now))
        // +330 days is day 178 of next year (inclusive); one more is out.
        XCTAssertEqual(utcDay(BoardingPass.resolveDay(178, at: TimeZone(identifier: "UTC")!, now: now)!), DateComponents(year: 2027, month: 6, day: 27))
        XCTAssertNil(BoardingPass.resolveDay(179, at: TimeZone(identifier: "UTC")!, now: now))
        // A date in early January rolls into the next year.
        XCTAssertEqual(utcDay(BoardingPass.resolveDay(5, at: TimeZone(identifier: "UTC")!, now: now)!), DateComponents(year: 2027, month: 1, day: 5))
    }

    func testDay366OnlyInLeapYears() {
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertNil(BoardingPass.resolveDay(366, at: utc, now: now))   // 2025, 2026, 2027 are common years
        let leapNow = ISO8601DateFormatter().date(from: "2028-06-01T12:00:00Z")!
        XCTAssertEqual(utcDay(BoardingPass.resolveDay(366, at: utc, now: leapNow)!), DateComponents(year: 2028, month: 12, day: 31))
    }

    func testPassOutsideWindowIsRejected() {
        XCTAssertEqual(failure(header(1) + leg(julian: "182")), .dateOutOfRange)
        XCTAssertEqual(failure(header(1) + leg(julian: "000")), .badField("date"))
        XCTAssertEqual(failure(header(1) + leg(julian: "367")), .badField("date"))
    }

    // MARK: Rejections

    func testInvalidLength() {
        let good = header(1) + leg()
        XCTAssertEqual(failure(String(good.dropLast(5))), .badLength)                 // conditional size says 0, but cut inside the leg
        XCTAssertEqual(failure(header(2) + leg()), .badLength)                        // announces two legs, carries one
        XCTAssertEqual(failure(good + "TRAILING"), .badLength)                        // junk after the last leg
        XCTAssertEqual(failure(header(1) + String(leg().prefix(5))), .badLength)
        XCTAssertEqual(failure(header(1) + String(leg().dropLast(2)) + "ZZ"), .badField("size"))
        XCTAssertEqual(failure(String(repeating: "M", count: 5_000)), .badLength)
        // Declared conditional length longer than what is there.
        let lying = header(1) + String(leg().dropLast(2)) + "FF"
        XCTAssertEqual(failure(String(lying)), .badLength)
    }

    func testBadAirport() {
        XCTAssertEqual(failure(header(1) + leg(to: "QQQ")), .unknownAirport("QQQ"))
        XCTAssertEqual(failure(header(1) + leg(from: "ZZZ")), .unknownAirport("ZZZ"))
        XCTAssertEqual(failure(header(1) + leg(from: "yul")), .badField("airport"))
        XCTAssertEqual(failure(header(1) + leg(from: "Y1L")), .badField("airport"))
        XCTAssertEqual(failure(header(1) + leg(from: "YUL", to: "YUL")), .badField("airport"))
    }

    func testBadFields() {
        XCTAssertNotNil(failure(header(1) + leg(carrier: "12")))                      // no letter in the designator
        XCTAssertNotNil(failure(header(1) + leg(flight: "0000")))
        XCTAssertNotNil(failure(header(1) + leg(flight: "12AB5")))
        XCTAssertNotNil(failure(header(1) + leg(compartment: "1")))
        XCTAssertNotNil(failure(header(1) + leg(pnr: "AB CD12")))
        XCTAssertNotNil(failure(header(1, eticket: "X") + leg()))
        XCTAssertNotNil(failure(header(1, name: "lower/case") + leg()))
    }

    func testNotABoardingPass() {
        XCTAssertEqual(failure(""), .notBoardingPass)
        XCTAssertEqual(failure("not a pass"), .notBoardingPass)
        XCTAssertEqual(failure("https://example.com/ticket?id=1"), .notBoardingPass)
        XCTAssertEqual(failure("M"), .notBoardingPass)
        XCTAssertEqual(failure(String(header(1).dropLast(1))), .notBoardingPass)
        XCTAssertEqual(failure("M0" + pad("DOE/JANE", 20) + "E" + leg()), .badField("legs"))
        XCTAssertEqual(failure("M5" + pad("DOE/JANE", 20) + "E" + leg()), .badField("legs"))
        XCTAssertEqual(failure(header(1) + "é" + leg()), .badField("characters"))
        XCTAssertEqual(failure(header(1) + "\u{0}" + leg()), .badField("characters"))
    }

    func testRandomGarbageNeverCrashes() {
        var rng = SystemRandomNumberGenerator()
        let alphabet = Array("M1234 ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/^>.")
        for _ in 0..<2_000 {
            let n = Int.random(in: 0...160, using: &rng)
            var s = String((0..<n).map { _ in alphabet.randomElement(using: &rng)! })
            if Bool.random(using: &rng) { s = "M1" + s }
            _ = parse(s)
        }
        // Single-character mutations of a valid pass.
        let good = Array(header(2) + leg(cond: ">6000") + leg(from: "LHR", to: "JFK", carrier: "BA", flight: "0117"))
        for i in good.indices {
            var m = good
            m[i] = "~"
            _ = parse(String(m))
            _ = parse(String(good[..<i]))
        }
    }

    // MARK: Importer wiring (real airport database)

    func testImporterAcceptsPassAndIgnoresGarbage() {
        let raw = header(1) + leg(from: "JFK", to: "LHR", carrier: "BA", flight: "0112", julian: "226")
        let legs = ImportParser.parseBoardingPassLegs(raw, now: now)
        XCTAssertEqual(legs.count, 1)
        XCTAssertEqual(legs.first?.number, "BA 112")
        XCTAssertEqual(legs.first?.seat, "1A")
        XCTAssertNil(legs.first?.notes)
        XCTAssertTrue(ImportParser.parseBoardingPassLegs("garbage", now: now).isEmpty)
    }
}
