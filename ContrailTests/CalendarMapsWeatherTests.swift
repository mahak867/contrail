import XCTest
import MapKit
@testable import Contrail

private func airport(_ code: String, _ name: String, _ city: String, _ lat: Double, _ lon: Double, country: String, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: name, city: city, country: country, lat: lat, lon: lon, tz: tz)
}

private let LHR = airport("LHR", "Heathrow Airport", "London", 51.4700, -0.4543, country: "United Kingdom", tz: "Europe/London")
private let DXB = airport("DXB", "Dubai International Airport", "Dubai", 25.2532, 55.3657, country: "United Arab Emirates", tz: "Asia/Dubai")
private let BLR = airport("BLR", "Kempegowda International Airport", "Bengaluru", 13.1979, 77.7063, country: "India", tz: "Asia/Kolkata")
private let ORD = airport("ORD", "Chicago O'Hare International Airport", "Chicago", 41.9786, -87.9048, country: "United States", tz: "America/Chicago")

private let H = 3600.0

private func flight(_ number: String, _ a: AirportRef, _ b: AirportRef, dep: Date, hours: Double = 7, friend: String? = nil) -> Flight {
    var f = Flight(number: number, airlineName: "Test Air", airlineIATA: "TA",
                   departure: FlightEndpoint(airport: a, scheduled: dep),
                   arrival: FlightEndpoint(airport: b, scheduled: dep.addingTimeInterval(hours * H)))
    f.friendName = friend
    return f
}

/// 2026-06-01 09:00 UTC.
private let t0 = Date(timeIntervalSince1970: 1_780_304_400)

final class CalendarEventsTests: XCTestCase {
    func testFlightEventHasPlaceLinkAndLeaveByAlarm() throws {
        var f = flight("TA 1", LHR, DXB, dep: t0)
        f.departure.terminal = "5"
        let leave = t0.addingTimeInterval(-3 * H - 20 * 60)
        let e = CalendarEvents.flight(f, leaveBy: leave, bufferMinutes: 150, now: t0)
        XCTAssertEqual(e.title, "✈︎ TA 1 LHR → DXB")
        XCTAssertEqual(e.start, t0)
        XCTAssertEqual(e.end, t0.addingTimeInterval(7 * H))
        XCTAssertEqual(e.timeZone, TimeZone(identifier: "Europe/London"))
        XCTAssertFalse(e.isAllDay)
        XCTAssertEqual(e.location, "Heathrow Airport, Terminal 5")
        XCTAssertEqual(e.coordinate, Coord(lat: 51.4700, lon: -0.4543))
        XCTAssertEqual(e.url?.absoluteString, "contrail://open?id=\(f.id.uuidString)")
        XCTAssertEqual(try XCTUnwrap(e.alarmOffset), -(3 * H + 20 * 60), accuracy: 0.5)
    }

    func testWithoutAWorkedOutTimeTheAlarmUsesBufferAndATypicalDrive() throws {
        let f = flight("TA 1", LHR, DXB, dep: t0)
        let e = CalendarEvents.flight(f, leaveBy: nil, bufferMinutes: 150, now: t0)
        let expected = -Double(150 + WakeAlarmPlan.assumedTravelMinutes) * 60
        XCTAssertEqual(try XCTUnwrap(e.alarmOffset), expected, accuracy: 0.5)
        XCTAssertEqual(e.location, "Heathrow Airport")
    }

    func testAlarmFollowsADelayAndNeverRingsAfterDeparture() throws {
        var f = flight("TA 1", LHR, DXB, dep: t0)
        f.departure.revised = t0.addingTimeInterval(2 * H)
        let e = CalendarEvents.flight(f, leaveBy: nil, bufferMinutes: 90, now: t0)
        XCTAssertEqual(e.start, t0.addingTimeInterval(2 * H))
        XCTAssertEqual(try XCTUnwrap(e.alarmOffset), -Double(90 + WakeAlarmPlan.assumedTravelMinutes) * 60, accuracy: 0.5)
        // A leave-by time after departure (stale plan) rings at departure at the latest.
        let late = CalendarEvents.flight(f, leaveBy: t0.addingTimeInterval(5 * H), bufferMinutes: 90, now: t0)
        XCTAssertEqual(late.alarmOffset, 0)
    }

    func testFriendsFlightAlertsWhenItLeaves() {
        let f = flight("TA 9", LHR, DXB, dep: t0, friend: "Sam")
        XCTAssertEqual(CalendarEvents.flight(f, leaveBy: nil, bufferMinutes: 150, now: t0).alarmOffset, 0)
    }

    func testUnknownCoordinateHasNoMapPlace() {
        var nowhere = LHR
        nowhere.lat = 0; nowhere.lon = 0
        XCTAssertNil(CalendarEvents.flight(flight("TA 1", nowhere, DXB, dep: t0), leaveBy: nil, bufferMinutes: 90, now: t0).coordinate)
    }

    func testNeedsUpdateWhenTimesOrAlarmMove() {
        let f = flight("TA 1", LHR, DXB, dep: t0)
        let spec = CalendarEvents.flight(f, leaveBy: nil, bufferMinutes: 90, now: t0)
        XCTAssertFalse(CalendarEvents.needsUpdate(start: spec.start, end: spec.end, alarmOffset: spec.alarmOffset, spec: spec))
        XCTAssertTrue(CalendarEvents.needsUpdate(start: spec.start.addingTimeInterval(-600), end: spec.end, alarmOffset: spec.alarmOffset, spec: spec))
        // The old fixed 3-hour alert is replaced by the leave-by one.
        XCTAssertTrue(CalendarEvents.needsUpdate(start: spec.start, end: spec.end, alarmOffset: -3 * H, spec: spec))
        XCTAssertTrue(CalendarEvents.needsUpdate(start: spec.start, end: spec.end, alarmOffset: nil, spec: spec))
    }

    func testTripLegsChainConnectionsButNotNextMonth() {
        let a = flight("TA 1", BLR, DXB, dep: t0, hours: 4)
        let b = flight("TA 2", DXB, LHR, dep: t0.addingTimeInterval(7 * H))
        let later = flight("TA 3", LHR, BLR, dep: t0.addingTimeInterval(30 * 24 * H))
        let friend = flight("TA 4", DXB, LHR, dep: t0.addingTimeInterval(5 * H), friend: "Sam")
        let legs = CalendarEvents.tripLegs(around: b, in: [later, friend, b, a])
        XCTAssertEqual(legs.map(\.number), ["TA 1", "TA 2"])
        XCTAssertEqual(CalendarEvents.tripLegs(around: later, in: [a, b, later]).map(\.number), ["TA 3"])
    }

    func testTripEventSpansDaysInEachAirportsZone() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        // Leaves Bengaluru 2026-06-01 22:30 IST, lands London 2026-06-02 after a connection in Dubai.
        let dep = Date(timeIntervalSince1970: 1_780_333_200) // 2026-06-01 17:00 UTC = 22:30 IST
        let a = flight("TA 1", BLR, DXB, dep: dep, hours: 4)
        let b = flight("TA 2", DXB, LHR, dep: dep.addingTimeInterval(6 * H), hours: 8)
        let spec = try XCTUnwrap(CalendarEvents.trip([a, b], calendar: cal, now: t0))
        XCTAssertTrue(spec.isAllDay)
        XCTAssertNil(spec.timeZone)
        XCTAssertNil(spec.alarmOffset)
        XCTAssertEqual(spec.title, "Trip to London")
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: spec.start), DateComponents(year: 2026, month: 6, day: 1))
        XCTAssertEqual(cal.dateComponents([.year, .month, .day], from: spec.end), DateComponents(year: 2026, month: 6, day: 2))
        XCTAssertEqual(spec.url, CalendarEvents.link(a))
        XCTAssertTrue(spec.notes.hasPrefix("BLR → DXB → LHR"))
    }

    func testSingleFlightHasNoTripEvent() {
        XCTAssertNil(CalendarEvents.trip([flight("TA 1", LHR, DXB, dep: t0)]))
    }

    func testRoundTripDestinationIsTheLongestStay() {
        let out1 = flight("TA 1", BLR, DXB, dep: t0, hours: 4)
        let out2 = flight("TA 2", DXB, LHR, dep: t0.addingTimeInterval(6 * H))
        let back1 = flight("TA 3", LHR, DXB, dep: t0.addingTimeInterval(40 * H))
        let back2 = flight("TA 4", DXB, BLR, dep: t0.addingTimeInterval(49 * H), hours: 4)
        XCTAssertEqual(CalendarEvents.destination(of: [out1, out2, back1, back2])?.code, "LHR")
        XCTAssertEqual(CalendarEvents.destination(of: [out1, out2])?.code, "LHR")
    }

    func testTerminalNames() {
        XCTAssertEqual(TerminalName.bare("T5"), "5")
        XCTAssertEqual(TerminalName.bare("Terminal 2"), "2")
        XCTAssertEqual(TerminalName.bare("International"), "International")
        XCTAssertTrue(TerminalName.same("Terminal 5", "5"))
        XCTAssertTrue(TerminalName.same("t3", "T3"))
        XCTAssertFalse(TerminalName.same("1", "5"))
        XCTAssertFalse(TerminalName.same(nil, "5"))
        XCTAssertNil(CalendarEvents.terminalLabel("  "))
        XCTAssertEqual(CalendarEvents.terminalLabel("T5"), "Terminal 5")
    }
}

final class AirportDirectionsTests: XCTestCase {
    func testDestinationNameCarriesTheTerminal() {
        XCTAssertEqual(AirportDirections.destinationName(ORD, terminal: "5"), "Terminal 5, Chicago O'Hare International Airport")
        XCTAssertEqual(AirportDirections.destinationName(ORD, terminal: nil), "Chicago O'Hare International Airport")
        XCTAssertEqual(AirportDirections.shortTarget(ORD, terminal: nil), "ORD")
        XCTAssertEqual(AirportDirections.shortTarget(ORD, terminal: "Terminal 1"), "Terminal 1")
    }

    func testLaunchOptionsAskForTheRightMode() {
        XCTAssertEqual(AirportDirections.launchOptions(.driving)[MKLaunchOptionsDirectionsModeKey], MKLaunchOptionsDirectionsModeDriving)
        XCTAssertEqual(AirportDirections.launchOptions(.transit)[MKLaunchOptionsDirectionsModeKey], MKLaunchOptionsDirectionsModeTransit)
        XCTAssertEqual(AirportDirections.modes(preferTransit: true), [.transit, .driving])
        XCTAssertEqual(AirportDirections.modes(preferTransit: false), [.driving, .transit])
    }

    func testTerminalCoordinateIsTheMiddleOfItsGates() throws {
        let gates = [
            GateRecord(ref: "C18", terminal: "1", lat: 41.9790, lon: -87.9047),
            GateRecord(ref: "M11", terminal: "5", lat: 41.9741, lon: -87.8926),
            GateRecord(ref: "M12", terminal: "Terminal 5", lat: 41.9745, lon: -87.8930),
            GateRecord(ref: "X1", terminal: nil, lat: 41.0, lon: -87.0),
        ]
        let c = try XCTUnwrap(AirportDirections.terminalCoordinate(terminal: "T5", gates: gates))
        XCTAssertEqual(c.lat, 41.9743, accuracy: 0.0001)
        XCTAssertEqual(c.lon, -87.8928, accuracy: 0.0001)
        XCTAssertNil(AirportDirections.terminalCoordinate(terminal: "3", gates: gates))
        XCTAssertNil(AirportDirections.terminalCoordinate(terminal: nil, gates: gates))
    }

    func testLookAroundTriesTheTerminalThenTheAirport() {
        let t = Coord(lat: 41.9743, lon: -87.8928)
        XCTAssertEqual(AirportDirections.lookAroundPoints(terminal: t, airport: ORD), [t, ORD.coordinate])
        XCTAssertEqual(AirportDirections.lookAroundPoints(terminal: nil, airport: ORD), [ORD.coordinate])
        var nowhere = ORD
        nowhere.lat = 0; nowhere.lon = 0
        XCTAssertEqual(AirportDirections.lookAroundPoints(terminal: nil, airport: nowhere), [])
    }
}

final class ArrivalWeatherStripTests: XCTestCase {
    /// Eight hours from 1780300800 (2026-06-01 08:00 UTC); 11:00 has no temperature.
    private let json = Data("""
    {"latitude":51.47,"longitude":-0.45,"hourly_units":{"temperature_2m":"°C"},
     "hourly":{"time":[1780300800,1780304400,1780308000,1780311600,1780315200,1780318800,1780322400,1780326000],
     "temperature_2m":[14.1,15.0,16.2,null,18.4,19.0,18.7,17.9],
     "precipitation_probability":[5,10,40,60,null,20,15,10],
     "weather_code":[1,2,61,63,3,2,1,0]}}
    """.utf8)

    func testParsesEveryCompleteHour() {
        let hours = ArrivalWeather.parseHours(json)
        XCTAssertEqual(hours.count, 7)
        XCTAssertEqual(hours.first?.tempC ?? 0, 14.1, accuracy: 0.01)
        XCTAssertNil(hours[3].precipitationChance)          // the 12:00 hour has no rain chance
        XCTAssertEqual(hours[2].symbol, "cloud.rain")
        XCTAssertTrue(ArrivalWeather.parseHours(Data("{}".utf8)).isEmpty)
    }

    func testWindowIsOneHourBeforeAndFourAfterLanding() {
        let hours = ArrivalWeather.parseHours(json)
        // Landing 09:20 UTC: closest hour 09:00.
        let w = ArrivalWeather.window(hours, around: Date(timeIntervalSince1970: 1_780_305_600))
        XCTAssertEqual(w.map { Int($0.time.timeIntervalSince1970) }, [1_780_300_800, 1_780_304_400, 1_780_308_000, 1_780_315_200, 1_780_318_800, 1_780_322_400])
        XCTAssertEqual(ArrivalWeather.closestIndex(w, to: Date(timeIntervalSince1970: 1_780_305_600)), 1)
    }

    func testWindowClipsAtTheEndOfTheForecast() {
        let hours = ArrivalWeather.parseHours(json)
        let w = ArrivalWeather.window(hours, around: Date(timeIntervalSince1970: 1_780_326_000))
        XCTAssertEqual(w.count, 2)
        XCTAssertEqual(w.last.map { Int($0.time.timeIntervalSince1970) }, 1_780_326_000)
    }

    func testNoStripWhenLandingIsBeyondTheForecast() {
        let hours = ArrivalWeather.parseHours(json)
        XCTAssertTrue(ArrivalWeather.window(hours, around: Date(timeIntervalSince1970: 1_780_340_000)).isEmpty)
        XCTAssertTrue(ArrivalWeather.window([], around: .now).isEmpty)
    }

    func testDemoStripMarksTheLandingHour() {
        let landing = Date(timeIntervalSince1970: 1_780_305_600)
        let demo = ArrivalWeather.demoStrip(landing: landing)
        XCTAssertEqual(demo.count, 6)
        XCTAssertEqual(ArrivalWeather.closestIndex(demo, to: landing), 1)
    }
}
