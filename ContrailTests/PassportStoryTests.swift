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
        // distance, hours, most-flown route (LHR-CDG twice), longest, places, punctuality
        XCTAssertEqual(cards.count, 6)
        XCTAssertEqual(cards.map(\.id), Array(0..<6))
        let thin = YearStory(year: 2026, flights: [flight(LHR, SIN, "2026-06-01T10:00:00Z", source: .manual)], now: now, calendar: utc).cards(miles: false, calendar: utc)
        XCTAssertEqual(thin.count, 4)   // no repeated route, no punctuality data
        XCTAssertTrue(YearStory(year: 2024, flights: flights, now: now, calendar: utc).cards(miles: false, calendar: utc).isEmpty)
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
