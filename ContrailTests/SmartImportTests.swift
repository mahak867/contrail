import XCTest
@testable import Contrail

/// The pure half of on-device import. The model itself can't run on CI simulators, so these tests feed `SmartImport`
/// the kind of strings it would generate and check that only real, plausible flights get through.
final class SmartImportTests: XCTestCase {
    private let db = AirportDatabase.shared
    /// 1 December 2026, 00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_083_200)

    private func proposal(_ number: String = "BA117", date: String = "2027-03-14", from: String = "LHR", to: String = "JFK",
                          time: String = "", ref: String = "") -> ProposedFlight {
        ProposedFlight(flightNumber: number, date: date, origin: from, destination: to, departureTime: time, bookingReference: ref)
    }

    private func day(_ s: String, _ tz: TimeZone) -> Date {
        SmartImport.calendarDay(s, tz: tz)!
    }

    // MARK: validate

    func testValidProposalBecomesASuggestedCandidate() throws {
        let c = try XCTUnwrap(SmartImport.validate(proposal("ba 0117", from: "lhr", to: " jfk ", time: "09:30", ref: "abc123"), source: "Pasted text", now: now))
        XCTAssertEqual(c.number, "BA 117")
        XCTAssertEqual(c.from?.iata, "LHR")
        XCTAssertEqual(c.to?.iata, "JFK")
        XCTAssertEqual(c.bookingCode, "ABC123")
        XCTAssertEqual(c.source, "Pasted text")
        XCTAssertEqual(c.suggested, [.number, .date, .route, .bookingCode])
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        XCTAssertEqual(c.date.map { DateParse.localDay($0, tz: london) }, "2027-03-14")
        XCTAssertEqual(c.departureTime.map { DateParse.localMinute($0, tz: london) }, "2027-03-14T09:30")
    }

    func testMissingTimeAndReferenceStayEmpty() throws {
        let c = try XCTUnwrap(SmartImport.validate(proposal(), source: "x", now: now))
        XCTAssertNil(c.departureTime)
        XCTAssertNil(c.bookingCode)
        XCTAssertFalse(c.suggested.contains(.bookingCode))
    }

    func testBadFlightNumbersAreDropped() {
        for n in ["", "HELLO", "123", "flight", "BA"] {
            XCTAssertNil(SmartImport.validate(proposal(n), source: "x", now: now), n)
        }
    }

    func testAirportsMustBeRealDistinctIATACodes() {
        XCTAssertNil(SmartImport.validate(proposal(from: "LHR", to: "LHR"), source: "x", now: now), "same airport twice")
        XCTAssertNil(SmartImport.validate(proposal(from: "EGLL", to: "JFK"), source: "x", now: now), "ICAO, not IATA")
        XCTAssertNil(SmartImport.validate(proposal(from: "L1R", to: "JFK"), source: "x", now: now))
        XCTAssertNil(SmartImport.validate(proposal(from: "", to: "JFK"), source: "x", now: now))
        XCTAssertNil(SmartImport.validate(proposal(from: "London", to: "JFK"), source: "x", now: now))
        XCTAssertNil(SmartImport.validate(proposal(from: "TXL", to: "JFK"), source: "x", now: now), "closed airport is not in the list")
    }

    func testAirportNotInTheListIsDropped() {
        let lhr = db.airport("LHR")
        let onlyHeathrow: (String) -> AirportRef? = { $0 == "LHR" ? lhr : nil }
        XCTAssertNil(SmartImport.validate(proposal(), source: "x", now: now, airport: onlyHeathrow))
    }

    func testDatesMustBeRealAndPlausible() {
        for d in ["2027-02-30", "2027-13-01", "14/03/2027", "2027-3-14", "", "tomorrow", "2027-03-14T10:00"] {
            XCTAssertNil(SmartImport.validate(proposal(date: d), source: "x", now: now), d)
        }
        XCTAssertNil(SmartImport.validate(proposal(date: "2029-01-01"), source: "x", now: now), "over a year ahead")
        XCTAssertNil(SmartImport.validate(proposal(date: "1980-06-01"), source: "x", now: now), "over 30 years back")
        XCTAssertNotNil(SmartImport.validate(proposal(date: "2019-06-01"), source: "x", now: now), "past trips are fine for the Passport")
        XCTAssertNotNil(SmartImport.validate(proposal(date: "2024-02-29"), source: "x", now: now), "leap day")
    }

    func testBadClockTimesAreIgnoredNotFatal() throws {
        for t in ["25:10", "9", "09:5", "noon", "12:60"] {
            let c = try XCTUnwrap(SmartImport.validate(proposal(time: t), source: "x", now: now), t)
            XCTAssertNil(c.departureTime, t)
        }
        XCTAssertNotNil(SmartImport.validate(proposal(time: "7:05"), source: "x", now: now)?.departureTime)
    }

    func testBookingCodes() {
        XCTAssertEqual(SmartImport.bookingCode(" x7k2pq "), "X7K2PQ")
        XCTAssertEqual(SmartImport.bookingCode("ABCDE"), "ABCDE")
        XCTAssertNil(SmartImport.bookingCode("AB"))
        XCTAssertNil(SmartImport.bookingCode("ABC-12"))
        XCTAssertNil(SmartImport.bookingCode("ABCDEFGHIJ"))
        XCTAssertNil(SmartImport.bookingCode(""))
    }

    // MARK: needsModel

    func testModelRunsOnlyWhenTheRulesMissedSomething() throws {
        XCTAssertTrue(SmartImport.needsModel([]))
        let lhr = try XCTUnwrap(db.airport("LHR")), jfk = try XCTUnwrap(db.airport("JFK"))
        let full = ImportCandidate(number: "BA 117", date: now, from: lhr, to: jfk, departureTime: now, source: "x")
        XCTAssertFalse(SmartImport.needsModel([full]))
        var noTo = full; noTo.to = nil
        XCTAssertTrue(SmartImport.needsModel([full, noTo]))
        var noDate = full; noDate.date = nil; noDate.departureTime = nil
        XCTAssertTrue(SmartImport.needsModel([noDate]))
    }

    func testCompleteRuleResultsSkipTheModelEverywhere() async throws {
        let lhr = try XCTUnwrap(db.airport("LHR")), jfk = try XCTUnwrap(db.airport("JFK"))
        let full = ImportCandidate(number: "BA 117", date: now, from: lhr, to: jfk, departureTime: now, source: "x")
        let out = await OnDeviceFlightReader.candidates(in: "BA 117 LHR JFK", source: "x", rule: [full], now: now)
        XCTAssertEqual(out, [full])
    }

    // MARK: merge

    func testModelFillsGapsInAMatchingRuleFlight() throws {
        let rule = ImportCandidate(number: "BA 117", source: "Pasted text")
        let p = try XCTUnwrap(SmartImport.validate(proposal(time: "09:30", ref: "ABC123"), source: "Pasted text", now: now))
        let out = SmartImport.merge(rule: [rule], proposed: [p])
        XCTAssertEqual(out.count, 1)
        let c = out[0]
        XCTAssertEqual(c.id, rule.id, "the rule-based row keeps its identity")
        XCTAssertEqual(c.from?.iata, "LHR")
        XCTAssertEqual(c.to?.iata, "JFK")
        XCTAssertEqual(c.departureTime, p.departureTime)
        XCTAssertEqual(c.bookingCode, "ABC123")
        XCTAssertEqual(c.suggested, [.route, .date, .bookingCode], "the number came from the rules")
    }

    func testRuleValuesAlwaysWin() throws {
        let lhr = try XCTUnwrap(db.airport("LHR")), jfk = try XCTUnwrap(db.airport("JFK"))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let d = day("2027-03-14", london)
        let rule = ImportCandidate(number: "BA 117", date: d, from: lhr, to: jfk, departureTime: d, bookingCode: "RULE12", source: "x")
        let p = try XCTUnwrap(SmartImport.validate(proposal(ref: "MODEL1"), source: "x", now: now))
        let out = SmartImport.merge(rule: [rule], proposed: [p])
        XCTAssertEqual(out, [rule])
    }

    func testOnlyTheMissingAirportIsFilledWhenTheOtherAgrees() throws {
        let lhr = try XCTUnwrap(db.airport("LHR")), cdg = try XCTUnwrap(db.airport("CDG"))
        var rule = ImportCandidate(number: "BA 117", from: lhr, source: "x")
        let p = try XCTUnwrap(SmartImport.validate(proposal(), source: "x", now: now))
        XCTAssertEqual(SmartImport.merge(rule: [rule], proposed: [p]).first?.to?.iata, "JFK")
        rule.from = cdg
        let disagree = SmartImport.merge(rule: [rule], proposed: [p]).first
        XCTAssertNil(disagree?.to, "the model's route starts somewhere else, so it isn't trusted")
        XCTAssertFalse(disagree?.suggested.contains(.route) ?? true)
    }

    func testFlightsTheRulesMissedAreAddedOnceEach() throws {
        let a = try XCTUnwrap(SmartImport.validate(proposal("BA117"), source: "x", now: now))
        let again = try XCTUnwrap(SmartImport.validate(proposal("BA 117"), source: "x", now: now))
        let back = try XCTUnwrap(SmartImport.validate(proposal("BA112", date: "2027-03-21", from: "JFK", to: "LHR"), source: "x", now: now))
        let out = SmartImport.merge(rule: [], proposed: [a, again, back])
        XCTAssertEqual(out.map(\.number), ["BA 117", "BA 112"])
        XCTAssertTrue(out.allSatisfy { $0.suggested.contains(.number) })
    }

    func testSameNumberOnAnotherDayIsNotMerged() throws {
        let lhr = try XCTUnwrap(db.airport("LHR")), jfk = try XCTUnwrap(db.airport("JFK"))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let d = day("2027-03-10", london)
        let rule = ImportCandidate(number: "BA 117", date: d, from: lhr, to: jfk, departureTime: d, source: "x")
        let p = try XCTUnwrap(SmartImport.validate(proposal(), source: "x", now: now))
        let out = SmartImport.merge(rule: [rule], proposed: [p])
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0], rule)
        XCTAssertEqual(out[1].suggested, [.number, .date, .route])
    }

    func testMergeIsCapped() throws {
        let many = (1...20).compactMap { SmartImport.validate(proposal("BA\($0)"), source: "x", now: now) }
        XCTAssertEqual(many.count, 20)
        XCTAssertEqual(SmartImport.merge(rule: [], proposed: many).count, SmartImport.maxProposals)
    }

    // MARK: prompt and labels

    func testPromptIsClippedAndDated() {
        let long = String(repeating: "a", count: SmartImport.maxInputCharacters + 500)
        let p = SmartImport.prompt(for: long, now: now)
        XCTAssertLessThanOrEqual(p.count, SmartImport.maxInputCharacters + 100)
        XCTAssertTrue(p.contains(DateParse.localDay(now, tz: .current)))
    }

    func testSuggestedNoteListsFieldsInAFixedOrder() {
        XCTAssertNil(SuggestedNote.text(for: []))
        XCTAssertEqual(SuggestedNote.names(for: [.bookingCode, .number]).count, 2)
        XCTAssertEqual(SuggestedNote.names(for: [.bookingCode, .number]), SuggestedNote.names(for: [.number, .bookingCode]))
        XCTAssertNotNil(SuggestedNote.text(for: [.route]))
    }
}
