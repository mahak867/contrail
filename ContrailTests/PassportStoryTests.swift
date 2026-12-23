import XCTest
@testable import Contrail

// MARK: - Helpers

private func airport(_ code: String, country: String, _ lat: Double, _ lon: Double, tz: String = "UTC") -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: country, lat: lat, lon: lon, tz: tz)
}

private let iso = ISO8601DateFormatter()
private func date(_ s: String) -> Date { iso.date(from: s)! }

private let LHR = airport("LHR", country: "United Kingdom", 51.47, -0.4543)
private let JFK = airport("JFK", country: "United States", 40.6398, -73.7789)
private let CDG = airport("CDG", country: "France", 49.0097, 2.5479)
private let SIN = airport("SIN", country: "Singapore", 1.3644, 103.9915)

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

/// A live flight that landed `lateMinutes` after its scheduled arrival.
private func flight(_ from: AirportRef, _ to: AirportRef, _ dep: String, late: Int = 0, source: DataSource = .live, block: TimeInterval = 8 * 3600) -> Flight {
    let d = date(dep)
    var f = Flight(number: "XX 1", airlineName: "Test", airlineIATA: "XX",
                   departure: FlightEndpoint(airport: from, scheduled: d),
                   arrival: FlightEndpoint(airport: to, scheduled: d.addingTimeInterval(block)))
    f.arrival.actual = d.addingTimeInterval(block + Double(late) * 60)
    f.source = source
    return f
}

private let now = date("2026-12-01T00:00:00Z")

// MARK: - On-time score

final class OnTimeScoreTests: XCTestCase {
    func testFifteenMinutesLateStillCountsAsOnTime() {
        let fs = [flight(LHR, JFK, "2026-01-10T10:00:00Z", late: 15),
                  flight(LHR, JFK, "2026-02-10T10:00:00Z", late: 16),
                  flight(JFK, LHR, "2026-03-10T10:00:00Z", late: -20)]
        let s = PassportStats.onTimeScore(fs)
        XCTAssertEqual(s?.onTime, 2)
        XCTAssertEqual(s?.total, 3)
        XCTAssertEqual(s?.percent, 67)
    }

    func testImportedAndManualFlightsAreLeftOut() {
        let fs = [flight(LHR, JFK, "2026-01-10T10:00:00Z", late: 90, source: .imported),
                  flight(LHR, JFK, "2026-02-10T10:00:00Z", late: 90, source: .manual)]
        XCTAssertNil(PassportStats.onTimeScore(fs))
    }

    func testCancelledFlightsAreLeftOut() {
        var c = flight(LHR, JFK, "2026-01-10T10:00:00Z", late: 120)
        c.phase = .cancelled
        let s = PassportStats.onTimeScore([c, flight(LHR, JFK, "2026-02-10T10:00:00Z")])
        XCTAssertEqual(s?.total, 1)
        XCTAssertEqual(s?.percent, 100)
    }

    func testNoFlightsGivesNoScore() {
        XCTAssertNil(PassportStats.onTimeScore([]))
        XCTAssertEqual(PassportStats.OnTimeScore(onTime: 0, total: 0).share, 0)
    }
}

// MARK: - Year story

final class YearStoryTests: XCTestCase {
    private var flights: [Flight] {
        [flight(LHR, JFK, "2025-05-01T10:00:00Z"),
         flight(JFK, LHR, "2025-05-10T10:00:00Z"),
         flight(LHR, CDG, "2026-02-01T10:00:00Z", block: 3600),
         flight(CDG, LHR, "2026-02-05T10:00:00Z", block: 3600),
         flight(LHR, SIN, "2026-06-01T10:00:00Z", late: 40, block: 13 * 3600)]
    }

    func testOnlyTheChosenYearIsCounted() {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        XCTAssertEqual(s.stats.flights.count, 3)
        XCTAssertEqual(s.onTime?.total, 3)
        XCTAssertEqual(s.onTime?.onTime, 2)
    }

    func testNewAirportsAndCountriesAreThoseNotVisitedBefore() {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        XCTAssertTrue(s.hasEarlierFlights)
        XCTAssertEqual(s.newAirports.map(\.code), ["CDG", "SIN"])
        XCTAssertEqual(s.newCountries, ["France", "Singapore"])
    }

    func testFirstYearOfDataCountsEverythingAsNewButFlagsNoHistory() {
        let s = YearStory(year: 2025, flights: flights, now: now, calendar: utc)
        XCTAssertFalse(s.hasEarlierFlights)
        XCTAssertEqual(Set(s.newAirports.map(\.code)), ["LHR", "JFK"])
    }

    func testFriendsAndUnfinishedFlightsDoNotCount() {
        var friend = flight(LHR, SIN, "2026-03-01T10:00:00Z")
        friend.friendName = "Sam"
        let future = flight(LHR, SIN, "2027-01-01T10:00:00Z")
        let s = YearStory(year: 2026, flights: flights + [friend, future], now: now, calendar: utc)
        XCTAssertEqual(s.stats.flights.count, 3)
        XCTAssertTrue(YearStory(year: 2027, flights: [future], now: now, calendar: utc).isEmpty)
    }

    func testDaysAloftIsHoursOverTwentyFour() {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        XCTAssertEqual(s.daysAloft, s.stats.airborneHours / 24, accuracy: 1e-9)
        XCTAssertGreaterThan(s.stats.earthLaps, 0)
    }

    func testCardsSkipWhatTheYearCannotSay() {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        let cards = s.cards(miles: false, calendar: utc)
        // distance, hours, most-flown route (LHR-CDG twice), longest, most delayed (SIN, 40 min), places, punctuality
        XCTAssertEqual(cards.count, 7)
        XCTAssertEqual(cards.map(\.id), Array(0..<7))
        let thin = YearStory(year: 2026, flights: [flight(LHR, SIN, "2026-06-01T10:00:00Z", source: .manual)], now: now, calendar: utc).cards(miles: false, calendar: utc)
        XCTAssertEqual(thin.count, 4)   // no repeated route, no punctuality data
        XCTAssertTrue(YearStory(year: 2024, flights: flights, now: now, calendar: utc).cards(miles: false, calendar: utc).isEmpty)
    }
}

// MARK: - Year recap

final class YearRecapTests: XCTestCase {
    private var flights: [Flight] {
        var a = flight(LHR, JFK, "2025-05-01T10:00:00Z")
        a.airlineName = "Old Air"
        var b = flight(LHR, CDG, "2026-02-01T10:00:00Z", late: 20, block: 3600)
        b.airlineName = "Old Air"
        var c = flight(CDG, LHR, "2026-02-05T10:00:00Z", block: 3600)
        c.airlineName = "Old Air"
        var d = flight(LHR, SIN, "2026-06-01T10:00:00Z", late: 95, block: 13 * 3600)
        d.airlineName = "New Air"
        var e = flight(SIN, LHR, "2026-06-20T10:00:00Z", late: 200, source: .manual, block: 13 * 3600)
        e.airlineName = "New Air"
        return [a, b, c, d, e]
    }

    func testMostDelayedIgnoresHandEnteredFlightsAndSmallDelays() {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        // The manual flight's 200 minutes aren't real data; SIN's 95 minutes are.
        XCTAssertEqual(s.mostDelayed?.arrival.airport.code, "SIN")
        let onTime = YearStory(year: 2026, flights: [flight(LHR, CDG, "2026-02-01T10:00:00Z", late: 14, block: 3600)], now: now, calendar: utc)
        XCTAssertNil(onTime.mostDelayed)
    }

    func testTopRoutesCountBothDirectionsMostFirst() {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        let top = s.topRoutes()
        XCTAssertEqual(top.first?.route, "CDG \u{21C4} LHR")
        XCTAssertEqual(top.first?.count, 2)
        XCTAssertEqual(top.count, 2)
        XCTAssertEqual(s.topRoutes(limit: 1).count, 1)
    }

    func testNewAirlinesAreOnlyThoseNotFlownBefore() {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        XCTAssertEqual(s.newAirlines, ["New Air"])
    }

    func testRecapHasEveryTotalTheRecordsAndWhatWasNew() throws {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        let r = try XCTUnwrap(s.recap(miles: false))
        // The headline says the flight count, so the grid doesn't repeat it; the spoken recap still does.
        XCTAssertEqual(r.totals.map(\.label), ["Distance", "Hours", "Airports", "Countries", "Airlines", "On time"])
        XCTAssertEqual(r.totals[2].value, "3")
        XCTAssertEqual(r.totals[3].value, "3")
        XCTAssertEqual(r.totals[4].value, "\(s.stats.airlines.count)")
        XCTAssertTrue(r.speech.contains(Fmt.flights(4)), r.speech)
        XCTAssertEqual(r.records.map(\.label), ["Longest flight", "Most delayed"])
        XCTAssertTrue(r.records[0].value.contains("SIN"), r.records[0].value)
        XCTAssertTrue(r.records[1].value.hasPrefix("LHR \u{2192} SIN"), r.records[1].value)
        XCTAssertEqual(r.topRoutes.count, 2)
        XCTAssertTrue(r.topRoutes[0].hasPrefix("CDG \u{21C4} LHR"), r.topRoutes[0])
        // CDG and SIN, France and Singapore, and New Air are new; LHR, the UK and Old Air were flown in 2025.
        let fresh = try XCTUnwrap(r.newThisYear)
        XCTAssertTrue(fresh.hasPrefix("2 new airports, 2 new countries, 1 new airline"), fresh)
        XCTAssertTrue(r.speech.hasPrefix("2026 in review."), r.speech)
        XCTAssertTrue(r.speech.contains("Top routes"), r.speech)
    }

    func testFirstYearHasNoNewLineAndAnEmptyYearNoRecap() {
        let first = YearStory(year: 2025, flights: flights, now: now, calendar: utc)
        XCTAssertNil(first.recap(miles: true)?.newThisYear)
        XCTAssertNotNil(first.recap(miles: true))
        XCTAssertNil(YearStory(year: 2024, flights: flights, now: now, calendar: utc).recap(miles: false))
        XCTAssertNil(YearStory(year: 2024, flights: flights, now: now, calendar: utc).recapCard(id: 0, miles: false))
    }

    func testRecapIsTheStorysLastCardAndRankingShowsWithSeveralRoutes() throws {
        let s = YearStory(year: 2026, flights: flights, now: now, calendar: utc)
        let card = try XCTUnwrap(s.recapCard(id: 9, miles: false))
        XCTAssertEqual(card.id, 9)
        guard case .recap = card.visual else { return XCTFail("the recap card draws the recap") }
        let route = try XCTUnwrap(s.cards(miles: false, calendar: utc).first { $0.eyebrow == "Most-flown route" })
        guard case .ranking(let rows) = route.visual else { return XCTFail("two routes show as a ranking") }
        XCTAssertEqual(rows.count, 2)
    }
}

// MARK: - Period label (privacy)

final class PassportPeriodTests: XCTestCase {
    private let locale = Locale(identifier: "en_GB")

    func testHiddenDatesShowOnlyMonthsAndYear() {
        let label = PassportPeriod.label(first: date("2026-03-14T10:00:00Z"), last: date("2026-11-22T10:00:00Z"), hideExact: true, calendar: utc, locale: locale)
        XCTAssertTrue(label.contains("2026"))
        XCTAssertTrue(label.contains("March"))
        XCTAssertFalse(label.contains("14"))
        XCTAssertFalse(label.contains("22"))
    }

    func testExactDatesShowTheDays() {
        let label = PassportPeriod.label(first: date("2026-03-14T10:00:00Z"), last: date("2026-11-22T10:00:00Z"), hideExact: false, calendar: utc, locale: locale)
        XCTAssertTrue(label.contains("14"))
        XCTAssertTrue(label.contains("22"))
    }

    func testReversedDatesStillRead() {
        let a = PassportPeriod.label(first: date("2026-11-22T10:00:00Z"), last: date("2026-03-14T10:00:00Z"), hideExact: true, calendar: utc, locale: locale)
        let b = PassportPeriod.label(first: date("2026-03-14T10:00:00Z"), last: date("2026-11-22T10:00:00Z"), hideExact: true, calendar: utc, locale: locale)
        XCTAssertEqual(a, b)
    }
}
