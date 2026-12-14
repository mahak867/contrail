import XCTest
@testable import Contrail

// What VoiceOver hears: the spoken forms of times, delays and units, and the backdrop map's summary.

private func airport(_ code: String, city: String, _ lat: Double, _ lon: Double, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: city, country: "", lat: lat, lon: lon, tz: tz)
}

private let LHR = airport("LHR", city: "London", 51.4700, -0.4543, tz: "Europe/London")
private let JFK = airport("JFK", city: "New York", 40.6398, -73.7789, tz: "America/New_York")
private let en = Locale(identifier: "en_US")

private func flight(departingIn seconds: TimeInterval, from now: Date, hours: Double = 8) -> Flight {
    let dep = now.addingTimeInterval(seconds)
    return Flight(number: "BA 117", airlineName: "Test", airlineIATA: "BA",
                  departure: FlightEndpoint(airport: LHR, scheduled: dep),
                  arrival: FlightEndpoint(airport: JFK, scheduled: dep.addingTimeInterval(hours * 3600)))
}

final class AccessibilityTextTests: XCTestCase {
    /// Word-level checks only make sense in English; the simulator in CI runs in English.
    private func requireEnglish() throws {
        try XCTSkipUnless(Locale.current.identifier.hasPrefix("en"), "English wording checks")
    }

    func testSpokenDurationUsesWords() throws {
        try requireEnglish()
        XCTAssertEqual(Fmt.spokenDuration(42 * 60), "42 minutes")
        let twoHours = Fmt.spokenDuration(2 * 3600 + 5 * 60)
        XCTAssertTrue(twoHours.contains("2 hours") && twoHours.contains("5 minutes"), twoHours)
        XCTAssertEqual(Fmt.spokenDuration(20), "less than a minute")
        XCTAssertEqual(Fmt.spokenDuration(3 * 86_400), "3 days")
    }

    func testSpokenDelayNeverAbbreviates() throws {
        try requireEnglish()
        XCTAssertEqual(Fmt.spokenDelay(25), "25 minutes late")
        XCTAssertEqual(Fmt.spokenDelay(-10), "10 minutes early")
        XCTAssertEqual(Fmt.spokenDelay(3), "on time")
        XCTAssertEqual(Fmt.spokenDelay(-4), "on time")
        // The screen's "25m late" must not reach VoiceOver ("m" can be read as metres).
        XCTAssertFalse(Fmt.spokenDelay(25).contains("25m"))
    }

    func testSpokenDelayMatchesTheScreenThreshold() {
        // Same 5-minute line as the visible delay text: on time on screen means on time aloud.
        for m in -20...20 {
            let shownOnTime = Fmt.delay(m) == String(localized: "On time")
            let spokenOnTime = Fmt.spokenDelay(m) == String(localized: "on time")
            XCTAssertEqual(shownOnTime, spokenOnTime, "minutes: \(m)")
        }
    }

    func testSpokenRelative() throws {
        try requireEnglish()
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        XCTAssertEqual(Fmt.spokenRelative(now.addingTimeInterval(30), now: now), "now")
        XCTAssertEqual(Fmt.spokenRelative(now.addingTimeInterval(42 * 60), now: now), "in 42 minutes")
        XCTAssertEqual(Fmt.spokenRelative(now.addingTimeInterval(-3 * 60), now: now), "3 minutes ago")
    }

    func testSpokenZoneIsAName() {
        let d = Date(timeIntervalSince1970: 1_780_000_000)
        let la = Fmt.spokenZone(TimeZone(identifier: "America/Los_Angeles")!, at: d, locale: en)
        XCTAssertTrue(la.contains("Pacific"), la)
        let india = Fmt.spokenZone(TimeZone(identifier: "Asia/Kolkata")!, at: d, locale: en)
        XCTAssertTrue(india.contains("India"), india)
        XCTAssertFalse(india.contains("GMT"), india)
    }

    func testSpokenTimeNamesThePlace() throws {
        try requireEnglish()
        let d = Date(timeIntervalSince1970: 1_780_000_000)
        let tz = TimeZone(identifier: "Europe/London")!
        let s = Fmt.spokenTime(d, tz: tz, place: "London")
        XCTAssertEqual(s, "\(Fmt.time(d, tz: tz)) London time")
        // Without a place, the zone is named in words rather than abbreviated.
        let ny = Fmt.spokenTime(d, tz: TimeZone(identifier: "America/New_York")!, locale: en)
        XCTAssertTrue(ny.contains("Eastern"), ny)
        XCTAssertFalse(ny.contains("EDT") || ny.contains("EST"), ny)
    }

    func testSpokenShift() throws {
        try requireEnglish()
        let tz = TimeZone(identifier: "Europe/London")!
        let scheduled = Date(timeIntervalSince1970: 1_780_000_000)
        XCTAssertNil(Fmt.spokenShift(scheduled: scheduled, best: scheduled.addingTimeInterval(4 * 60), tz: tz))
        XCTAssertEqual(Fmt.spokenShift(scheduled: scheduled, best: scheduled.addingTimeInterval(25 * 60), tz: tz),
                       "25 minutes late, was \(Fmt.time(scheduled, tz: tz))")
        XCTAssertEqual(Fmt.spokenShift(scheduled: scheduled, best: scheduled.addingTimeInterval(-10 * 60), tz: tz),
                       "10 minutes early, was \(Fmt.time(scheduled, tz: tz))")
    }

    func testSpokenMeasurementSpellsOutUnits() {
        XCTAssertEqual(Fmt.spokenMeasurement(450, UnitSpeed.knots, locale: en), "450 knots")
        XCTAssertEqual(Fmt.spokenMeasurement(34_000, UnitLength.feet, locale: en), "34,000 feet")
        XCTAssertEqual(Fmt.spokenMeasurement(6, UnitLength.miles, locale: en), "6 miles")
    }

    func testStatusPillSpeaksTheDelayInWords() throws {
        try requireEnglish()
        XCTAssertEqual(StatusPill.spokenText(phase: .scheduled, delay: 25), "25 minutes late")
        XCTAssertEqual(StatusPill.spokenText(phase: .scheduled, delay: 0), "On time")
        XCTAssertEqual(StatusPill.spokenText(phase: .arrived, delay: 30), "Arrived 30 minutes late")
        XCTAssertEqual(StatusPill.spokenText(phase: .enRoute, delay: 30), FlightPhase.enRoute.label)
    }

    func testMapSummary() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        XCTAssertEqual(MapShell.spokenMapSummary([], now: now), String(localized: "No flights shown"))

        let airborne = flight(departingIn: -2 * 3600, from: now)
        let later = flight(departingIn: 24 * 3600, from: now)
        XCTAssertEqual(FlightClock.phase(airborne, at: now), .enRoute)
        let s = MapShell.spokenMapSummary([airborne, later], now: now)
        // Both flights fly the same airport pair, so one route is drawn.
        XCTAssertTrue(s.contains(String(localized: "Routes drawn: \(1)")), s)
        XCTAssertTrue(s.contains("BA 117"), s)
        XCTAssertTrue(s.contains("New York"), s)

        let quiet = MapShell.spokenMapSummary([later], now: now)
        XCTAssertFalse(quiet.contains("BA 117"), quiet)
    }
}
