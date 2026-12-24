import XCTest
@testable import Contrail

// Times in the right zone with readable zone names, units with spaces and in the user's system, plain words for
// pilots' codes, and the compact social and countdown stamps. Strings are checked in English, like the other tests.

private func airport(_ code: String, _ city: String, _ country: String, _ tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(city) airport", city: city, country: country, lat: 0, lon: 0, tz: tz)
}

private let AMS = airport("AMS", "Amsterdam", "Netherlands", "Europe/Amsterdam")
private let BCN = airport("BCN", "Barcelona", "Spain", "Europe/Madrid")
private let ORD = airport("ORD", "Chicago", "United States", "America/Chicago")
private let LGA = airport("LGA", "New York", "United States", "America/New_York")

private func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

private func flight(_ from: AirportRef, _ to: AirportRef, dep: Date, seat: String? = nil) -> Flight {
    var f = Flight(number: "HY 702", airlineName: "Halcyon", airlineIATA: "HY",
                   departure: FlightEndpoint(airport: from, scheduled: dep),
                   arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(2 * 3600)))
    f.seat = seat
    return f
}

private let utc = TimeZone(identifier: "UTC")!

final class ZoneLabelTests: XCTestCase {
    func testRealAbbreviationsAreKept() {
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "EST", identifier: "America/New_York", offsetSeconds: -18_000), "EST")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "BST", identifier: "Europe/London", offsetSeconds: 3_600), "BST")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT", identifier: "Europe/London", offsetSeconds: 0), "GMT")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "UTC", identifier: "UTC", offsetSeconds: 0), "UTC")
    }

    func testOffsetsBecomePlaces() {
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT+9", identifier: "Asia/Tokyo", offsetSeconds: 32_400), "Tokyo time")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT+5:30", identifier: "Asia/Kolkata", offsetSeconds: 19_800), "Kolkata time")
        // An airport's own city reads better than the zone's ("Delhi time", not "Kolkata time").
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT+5:30", identifier: "Asia/Kolkata", offsetSeconds: 19_800, place: "Delhi"), "Delhi time")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT-3", identifier: "America/Argentina/Buenos_Aires", offsetSeconds: -10_800), "Buenos Aires time")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT+5:30", identifier: "Asia/Calcutta", offsetSeconds: 19_800), "Kolkata time")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "+07", identifier: "Asia/Ho_Chi_Minh", offsetSeconds: 25_200), "Ho Chi Minh time")
        // An empty place falls back to the zone's city.
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT+9", identifier: "Asia/Tokyo", offsetSeconds: 32_400, place: " "), "Tokyo time")
    }

    func testZeroOffsetIsPlainGMT() {
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: "GMT+0", identifier: "Europe/London", offsetSeconds: 0), "GMT")
        XCTAssertEqual(Fmt.zoneLabel(abbreviation: nil, identifier: "Africa/Abidjan", offsetSeconds: 0), "GMT")
    }

    func testOffsetDetection() {
        for a in ["GMT+9", "GMT-3", "UTC+05:30", "GMT+0", "+0530", "-03", "GMT\u{2212}4"] {
            XCTAssertTrue(Fmt.isOffsetAbbreviation(a), a)
        }
        for a in ["GMT", "UTC", "EST", "CEST", "JST", "IST"] {
            XCTAssertFalse(Fmt.isOffsetAbbreviation(a), a)
        }
    }

    func testZoneCity() {
        XCTAssertEqual(Fmt.zoneCity("Asia/Tokyo"), "Tokyo")
        XCTAssertEqual(Fmt.zoneCity("America/Los_Angeles"), "Los Angeles")
        XCTAssertNil(Fmt.zoneCity("GMT"))
        XCTAssertNil(Fmt.zoneCity("Etc/GMT-9"))
    }

    func testRealZonesNeverShowARawOffset() {
        let winter = iso("2026-12-23T12:00:00Z"), summer = iso("2026-07-01T12:00:00Z")
        for id in ["Asia/Tokyo", "Asia/Kolkata", "Europe/London", "America/New_York", "Australia/Sydney", "Asia/Singapore",
                   "Europe/Amsterdam", "Asia/Dubai", "America/Sao_Paulo", "Pacific/Honolulu"] {
            let tz = TimeZone(identifier: id)!
            for d in [winter, summer] {
                let label = Fmt.tzAbbrev(d, tz: tz)
                XCTAssertFalse(Fmt.isOffsetAbbreviation(label), "\(id): \(label)")
                XCTAssertFalse(label.isEmpty, id)
            }
        }
    }

    func testTimeWithZoneUsesThePlace() {
        let d = iso("2026-12-23T02:00:00Z")
        let tz = TimeZone(identifier: "Asia/Kolkata")!
        let s = Fmt.timeWithZone(d, tz: tz, place: "Delhi")
        XCTAssertTrue(s.hasPrefix(Fmt.time(d, tz: tz)), s)
        XCTAssertFalse(s.contains("GMT+"), s)
    }

    func testZoneIsNamedOnlyWhenAway() {
        let d = iso("2026-12-23T02:52:00Z")
        let ams = AMS.timeZone
        XCTAssertEqual(Fmt.timeNamingZoneIfAway(d, tz: ams, device: ams), Fmt.time(d, tz: ams))
        // Another zone with the same clock right now counts as home too.
        XCTAssertEqual(Fmt.timeNamingZoneIfAway(d, tz: ams, device: BCN.timeZone), Fmt.time(d, tz: ams))
        let away = Fmt.timeNamingZoneIfAway(d, tz: ams, place: "Amsterdam", device: utc)
        XCTAssertEqual(away, "\(Fmt.time(d, tz: ams)) \(Fmt.tzAbbrev(d, tz: ams, place: "Amsterdam"))")
    }
}

final class LeaveTimeZoneTests: XCTestCase {
    /// The design review's case: an Amsterdam departure read on a phone set to GMT showed "Leave at 3:52 AM GMT".
    func testLeaveTimeIsOnTheDepartureAirportsClock() {
        let f = flight(AMS, BCN, dep: iso("2026-12-23T07:00:00Z"))
        let leave = iso("2026-12-23T02:52:00Z")
        XCTAssertEqual(LeaveCard.leaveTime(leave, f, device: AMS.timeZone), Fmt.time(leave, tz: AMS.timeZone))
        let fromAbroad = LeaveCard.leaveTime(leave, f, device: utc)
        XCTAssertTrue(fromAbroad.hasPrefix(Fmt.time(leave, tz: AMS.timeZone)), fromAbroad)
        XCTAssertNotEqual(Fmt.time(leave, tz: AMS.timeZone), Fmt.time(leave, tz: utc))
    }

    func testLeaveIsBeforeTakeoffOnTheSameClock() {
        // Chicago, 2:14 AM departure: the old phone-zone time ("5:06 AM GMT") read as after takeoff.
        let dep = iso("2026-12-23T08:14:00Z")
        let f = flight(ORD, LGA, dep: dep)
        let leave = TodayTrip.leaveBy(f, buffers: TodayTrip.defaultBuffers)
        XCTAssertTrue(leave < dep)
        XCTAssertEqual(LeaveCard.leaveTime(leave, f, device: ORD.timeZone), Fmt.time(leave, tz: ORD.timeZone))
    }

    func testWidgetsReadLeaveByOnTheFirstDeparturesClock() throws {
        let now = iso("2026-12-23T12:00:00Z")
        let f = flight(ORD, LGA, dep: now.addingTimeInterval(8 * 3600))
        let day = try XCTUnwrap(TodayTrip.day([f], now: now))
        XCTAssertEqual(day.leaveTimeZone.identifier, ORD.timeZone.identifier)
        let leave = try XCTUnwrap(day.leaveBy)
        XCTAssertEqual(LockScreenLines.leaveBy(leave, tz: day.leaveTimeZone), "Leave by \(Fmt.time(leave, tz: ORD.timeZone))")
    }

    func testRushHourIsJudgedWhereYouSetOff() {
        // Wednesday 23 December 2026, 14:00 UTC: 8 AM in Chicago, 2 PM in UTC.
        let d = iso("2026-12-23T14:00:00Z")
        XCTAssertTrue(LeaveCard.isRushHour(d, tz: ORD.timeZone))
        XCTAssertFalse(LeaveCard.isRushHour(d, tz: utc))
        // Saturday morning is not rush hour.
        XCTAssertFalse(LeaveCard.isRushHour(iso("2026-12-26T14:00:00Z"), tz: ORD.timeZone))
    }

    func testAirportWaitReadsInHours() {
        XCTAssertEqual(Fmt.minutes(38), "38 min")
        XCTAssertEqual(Fmt.minutes(150), "2h 30m")
        XCTAssertEqual(Fmt.minutes(-5), "0 min")
        let line = LeaveCard.planSentence(drive: 38, buffer: 150, transit: false)
        XCTAssertTrue(line.hasPrefix("38 min drive"), line)
        XCTAssertTrue(line.contains("then 2h 30m at the airport"), line)
        XCTAssertFalse(line.contains("150"), line)
        XCTAssertTrue(LeaveCard.planSentence(drive: 50, buffer: 90, transit: true).contains("by transit"))
    }
}

final class UnitFormattingTests: XCTestCase {
    func testDistancesHaveASpaceBeforeTheUnit() {
        XCTAssertTrue(Fmt.distance(36_081, miles: false).hasSuffix(" km"), Fmt.distance(36_081, miles: false))
        XCTAssertTrue(Fmt.distance(36_081, miles: true).hasSuffix(" mi"), Fmt.distance(36_081, miles: true))
        XCTAssertTrue(Fmt.walkDistance(meters: 1_600, miles: false).hasSuffix(" km"), Fmt.walkDistance(meters: 1_600, miles: false))
    }

    func testVisibilityParts() {
        // Delhi fog: 300 m reported as 0.19 statute miles, which used to round to "0 mi".
        let fog = Fmt.visibilityParts(statuteMiles: 0.19, miles: false)
        XCTAssertEqual(fog.value, 300); XCTAssertEqual(fog.unit, .meters); XCTAssertFalse(fog.orMore)
        let fogMi = Fmt.visibilityParts(statuteMiles: 0.19, miles: true)
        XCTAssertEqual(fogMi.value, 0.2, accuracy: 1e-9); XCTAssertEqual(fogMi.unit, .miles)
        // Never "0": the smallest step is shown instead.
        XCTAssertEqual(Fmt.visibilityParts(statuteMiles: 0, miles: false).value, 100)
        XCTAssertEqual(Fmt.visibilityParts(statuteMiles: 0.01, miles: true).value, 0.1, accuracy: 1e-9)
        // 9999 m, the top of a metric report, and 10 SM, the top of a US one.
        XCTAssertTrue(Fmt.visibilityParts(statuteMiles: 6.21, miles: false).orMore)
        XCTAssertTrue(Fmt.visibilityParts(statuteMiles: 10, miles: true).orMore)
        let mid = Fmt.visibilityParts(statuteMiles: 1.5, miles: false)
        XCTAssertEqual(mid.value, 2.4, accuracy: 1e-9); XCTAssertEqual(mid.unit, .kilometers); XCTAssertEqual(mid.fractionDigits, 1)
        XCTAssertEqual(Fmt.visibilityParts(statuteMiles: 5, miles: true).value, 5)
    }

    func testVisibilityText() {
        XCTAssertEqual(Fmt.visibility(statuteMiles: 0.19, miles: false), "300 m")
        XCTAssertEqual(Fmt.visibility(statuteMiles: 10, miles: false), "10 km or more")
        XCTAssertEqual(Fmt.visibility(statuteMiles: 0.19, miles: true), "0.2 mi")
    }

    func testWindInTheUsersUnits() {
        XCTAssertEqual(Fmt.wind(knots: 0, miles: false), "Calm")
        XCTAssertEqual(Fmt.wind(knots: 10, miles: false), "19 km/h")
        XCTAssertEqual(Fmt.wind(knots: 10, miles: true), "12 mph")
        XCTAssertEqual(Fmt.wind(knots: 20, gustKnots: 35, miles: false), "37 km/h gusting 65")
        // A gust no stronger than the wind isn't worth a word.
        XCTAssertEqual(Fmt.wind(knots: 20, gustKnots: 20, miles: false), "37 km/h")
        XCTAssertFalse(Fmt.wind(knots: 15, miles: true).contains("kt"))
    }
}

final class CountdownAndStampTests: XCTestCase {
    func testCountdownOverADayHasNoZeroPadding() {
        XCTAssertEqual(NextUpCard.clock(42 * 60 + 10), "0:42:10")
        XCTAssertEqual(NextUpCard.clock(86_400 + 4 * 3_600 + 59 * 60), "1d 4h")
        XCTAssertEqual(NextUpCard.clock(86_400 + 30), "1d")
        XCTAssertEqual(NextUpCard.clock(3 * 86_400 + 12 * 3_600), "3d 12h")
        XCTAssertFalse(NextUpCard.clock(86_400).contains("00h"))
    }

    func testFlightTimeIsOneFigureEverywhere() {
        // Year in review said "46 h" while Passport said "1d 21h" for the same total.
        XCTAssertEqual(Fmt.flightTime(hours: 45.6), "46h")
        XCTAssertEqual(Fmt.flightTime(hours: 5.2), "5h 12m")
        XCTAssertEqual(Fmt.flightTime(hours: 0), "0h 0m")
        XCTAssertEqual(LogbookHero.flightTime(hours: 45.6), Fmt.flightTime(hours: 45.6))
    }

    func testSocialStampsAreCompact() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        let en = Locale(identifier: "en_US")
        let now = iso("2026-12-23T12:00:00Z")
        XCTAssertEqual(FeedTime.label(now.addingTimeInterval(-30), now: now, calendar: cal, locale: en), "Just now")
        XCTAssertEqual(FeedTime.label(now.addingTimeInterval(-12 * 60), now: now, calendar: cal, locale: en), "12m")
        XCTAssertEqual(FeedTime.label(now.addingTimeInterval(-2 * 3_600 - 59 * 60), now: now, calendar: cal, locale: en), "2h")
        XCTAssertEqual(FeedTime.label(now.addingTimeInterval(-3 * 86_400), now: now, calendar: cal, locale: en), "3d")
        XCTAssertEqual(FeedTime.label(iso("2026-12-09T08:00:00Z"), now: now, calendar: cal, locale: en), "Dec 9")
        XCTAssertEqual(FeedTime.label(iso("2025-12-09T08:00:00Z"), now: now, calendar: cal, locale: en), "Dec 9, 2025")
        // A clock running slightly ahead never shows a negative time.
        XCTAssertEqual(FeedTime.label(now.addingTimeInterval(90), now: now, calendar: cal, locale: en), "Just now")
        for s in [FeedTime.label(now.addingTimeInterval(-7_200), now: now, calendar: cal, locale: en)] {
            XCTAssertFalse(s.contains("hr."), s)
            XCTAssertFalse(s.contains("ago"), s)
        }
    }

    func testSpokenAndBannerTimesUseFullWords() {
        let now = iso("2026-12-23T12:00:00Z")
        XCTAssertFalse(FeedTime.spoken(now.addingTimeInterval(-7_200), now: now).contains("hr."))
        let banner = FeedFreshness.label(updated: now.addingTimeInterval(-5 * 60), now: now)
        XCTAssertFalse(banner.contains("min."), banner)
        XCTAssertTrue(banner.hasPrefix("Updated"), banner)
    }
}

final class PlainWordsTests: XCTestCase {
    func testPilotReportNamesThePlaneModel() {
        let seen = iso("2026-12-23T11:20:00Z")
        let r = RouteHazards.Report(id: "p", source: .pirep, kind: .turbulence, severity: .moderate, area: [Coord(lat: 0, lon: 0)],
                                    baseFt: 35_000, topFt: 35_000, validFrom: seen, validTo: seen, observed: seen,
                                    aircraftType: "B738", raw: nil)
        let f = RouteHazards.Finding(report: r, startMinutes: 30, durationMinutes: 5, fraction: 0.2, coord: Coord(lat: 0, lon: 0), distanceKm: 0)
        let line = HazardText.detail(f, place: nil, now: iso("2026-12-23T12:00:00Z"))
        XCTAssertTrue(line.contains("Boeing 737-800"), line)
        XCTAssertFalse(line.contains("B738"), line)
        XCTAssertFalse(line.contains("FL"), line)
        XCTAssertTrue(line.hasSuffix("At 35,000 ft"), line)
    }

    func testHazardSourcesAndCoverageAreInWords() {
        XCTAssertEqual(HazardText.sourceName(.sigmet), "Pilot warning")
        XCTAssertEqual(HazardText.sourceName(.gairmet), "Pilot forecast")
        let checked = HazardText.checked(RouteHazards.Coverage(gairmet: true, pireps: true))
        XCTAssertFalse(checked.contains("SIGMET"), checked)
        XCTAssertFalse(checked.contains("AIRMET"), checked)
    }

    func testPlaneHeaderLeadsWithTheFlightNumber() {
        let known = SkyDetailText.headerTitles(callsign: "DAL481", id: "a1b2c3", airlineName: "Delta Air Lines", flightNumber: "DL 481")
        XCTAssertEqual(known.headline, "DL 481")
        XCTAssertEqual(known.subtitle, "Delta Air Lines · DAL481")
        // A callsign that is just the flight number without its space isn't repeated.
        let same = SkyDetailText.headerTitles(callsign: "VL12", id: "x", airlineName: "Vela Airlines", flightNumber: "VL 12")
        XCTAssertEqual(same.subtitle, "Vela Airlines")
        let unknown = SkyDetailText.headerTitles(callsign: "N172SF", id: "x", airlineName: nil, flightNumber: nil)
        XCTAssertEqual(unknown.headline, "N172SF")
        XCTAssertNil(unknown.subtitle)
        XCTAssertEqual(SkyDetailText.headerTitles(callsign: nil, id: "a1b2c3", airlineName: nil, flightNumber: "").headline, "A1B2C3")
    }

    func testListRowsNameTheModelNotTheCode() {
        let row = SkyText.rowSubtitle(route: "SFO → NRT", airline: "Vela Airlines", registration: "N812VL", callsign: "VLA12", typeCode: "B789")
        XCTAssertEqual(row, "SFO → NRT · Boeing 787-9 · Vela Airlines")
        let regOnly = SkyText.rowSubtitle(route: nil, airline: nil, registration: "N621SK", callsign: "SKW5521", typeCode: "B738")
        XCTAssertEqual(regOnly, "Boeing 737-800 · N621SK")
        XCTAssertFalse(SkyText.rowSubtitle(route: nil, airline: nil, registration: nil, callsign: nil, typeCode: "ZZZZ").contains("ZZZZ"))
    }
}

final class ConsistentNumbersTests: XCTestCase {
    func testNoSeatTipWhenTheSunIsDownAllFlight() {
        let f = flight(AMS, BCN, dep: iso("2026-12-23T22:00:00Z"), seat: "12A")
        let dark = SunSide.Plan(leftMinutes: 0, rightMinutes: 0, otherMinutes: 0, darkMinutes: 120, events: [])
        XCTAssertNil(WindowSideCard.seatText(f, plan: dark))
        let sunny = SunSide.Plan(leftMinutes: 90, rightMinutes: 0, otherMinutes: 0, darkMinutes: 30, events: [])
        XCTAssertNotNil(WindowSideCard.seatText(f, plan: sunny))
    }
}
