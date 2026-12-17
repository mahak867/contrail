import XCTest
@testable import Contrail

// The words and line choices of the trip widgets' Lock Screen faces (LockScreenLines).

private func airport(_ code: String, _ city: String, _ country: String, _ lat: Double, _ lon: Double, _ tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(city) airport", city: city, country: country, lat: lat, lon: lon, tz: tz)
}

private let LHR = airport("LHR", "London", "United Kingdom", 51.47, -0.4543, "Europe/London")
private let DXB = airport("DXB", "Dubai", "United Arab Emirates", 25.2532, 55.3657, "Asia/Dubai")
private let NRT = airport("NRT", "Tokyo", "Japan", 35.772, 140.3929, "Asia/Tokyo")
private let SFO = airport("SFO", "San Francisco", "United States", 37.6213, -122.379, "America/Los_Angeles")
private let ORD = airport("ORD", "Chicago", "United States", 41.9742, -87.9073, "America/Chicago")
private let BOS = airport("BOS", "Boston", "United States", 42.3656, -71.0096, "America/New_York")

/// Monday 1 June 2026, 12:00 UTC.
private let T0 = ISO8601DateFormatter().date(from: "2026-06-01T12:00:00Z")!
private func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

private func flight(_ number: String, _ from: AirportRef, _ to: AirportRef, dep: Date, block: Double = 2) -> Flight {
    Flight(number: number, airlineName: "Test Air", airlineIATA: String(number.prefix(2)),
           departure: FlightEndpoint(airport: from, scheduled: dep),
           arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(block * 3600)))
}

final class LockScreenCountdownTests: XCTestCase {

    /// London → Dubai → Tokyo, leaving Sunday 7 June at 10:00 UTC.
    private func tokyoTrip() -> [Flight] {
        let leg1 = flight("EK 2", LHR, DXB, dep: iso("2026-06-07T10:00:00Z"), block: 7)
        let leg2 = flight("EK 318", DXB, NRT, dep: leg1.arrival.scheduled.addingTimeInterval(3 * 3600), block: 9)
        return [leg2, leg1]
    }

    func testCountdownLineCountsDaysToTheLastStop() {
        XCTAssertEqual(LockScreenLines.countdown(days: 1, destination: "Tokyo"), "1 day to Tokyo")
        XCTAssertEqual(LockScreenLines.countdown(days: 6, destination: "Tokyo"), "6 days to Tokyo")
        XCTAssertEqual(LockScreenLines.countdown(days: 6, destination: "NRT"), "6 days to NRT")
    }

    func testCircularNumberUnitAndWeekRing() {
        XCTAssertEqual(LockScreenLines.circularNumber(days: 42), "42")
        XCTAssertEqual(LockScreenLines.circularNumber(days: 999), "999")
        XCTAssertEqual(LockScreenLines.circularNumber(days: 1000), "999+")
        XCTAssertEqual(LockScreenLines.dayUnit(days: 1), "day")
        XCTAssertEqual(LockScreenLines.dayUnit(days: 3), "days")
        // The ring shows only in the last week, filling a seventh a day.
        XCTAssertNil(LockScreenLines.weekRing(days: 8))
        XCTAssertNil(LockScreenLines.weekRing(days: 0))
        XCTAssertEqual(LockScreenLines.weekRing(days: 7)!, 1.0 / 7, accuracy: 1e-9)
        XCTAssertEqual(LockScreenLines.weekRing(days: 4)!, 4.0 / 7, accuracy: 1e-9)
        XCTAssertEqual(LockScreenLines.weekRing(days: 1)!, 1.0, accuracy: 1e-9)
    }

    func testDetailAndRouteLines() throws {
        let s = try XCTUnwrap(TripCountdown.state(tokyoTrip(), now: T0))
        XCTAssertEqual(s.mode, .countdown(days: 6))
        let leaves = iso("2026-06-07T10:00:00Z")
        XCTAssertEqual(LockScreenLines.countdownDetail(s), "EK 2 · \(Fmt.day(leaves, tz: LHR.timeZone))")
        // With a connection the route says how many flights; a nonstop says the time it leaves.
        XCTAssertEqual(LockScreenLines.countdownRoute(s), "LHR → NRT · \(Fmt.flights(2))")
        let nonstop = try XCTUnwrap(TripCountdown.state([flight("EK 2", LHR, DXB, dep: leaves, block: 7)], now: T0))
        XCTAssertEqual(LockScreenLines.countdownRoute(nonstop), "LHR → DXB · \(Fmt.time(leaves, tz: LHR.timeZone))")
    }
}

final class LockScreenTodayTripTests: XCTestCase {

    /// SFO → ORD at T0 + 1 h (4 h), then ORD → BOS 95 minutes after landing.
    private func trip(gate: String? = "D14") -> (Flight, Flight) {
        var a = flight("HY 1", SFO, ORD, dep: T0.addingTimeInterval(3600), block: 4)
        a.departure.gate = gate
        let b = flight("HY 2", ORD, BOS, dep: a.arrival.scheduled.addingTimeInterval(95 * 60), block: 3)
        return (a, b)
    }

    func testThirdLineIsLeaveByThenTheConnectionThenNothing() throws {
        let (a, b) = trip()
        // Hours before: leave by (departure minus the 90-minute buffer and 45 minutes to the airport).
        let early = T0.addingTimeInterval(-3 * 3600)
        let before = try XCTUnwrap(TodayTrip.day([a, b], now: early))
        XCTAssertEqual(LockScreenLines.note(before, now: early), .leaveBy(a.departure.best.addingTimeInterval(-135 * 60)))
        // Once the leave time has passed, the connection.
        let late = try XCTUnwrap(TodayTrip.day([a, b], now: T0))
        XCTAssertEqual(LockScreenLines.note(late, now: T0), .connection(late.connections[0]))
        // In the air on the first leg: the connection.
        let air = T0.addingTimeInterval(3 * 3600)
        let inAir = try XCTUnwrap(TodayTrip.day([a, b], now: air))
        XCTAssertEqual(LockScreenLines.note(inAir, now: air), .connection(inAir.connections[0]))
        // On the last leg: nothing more to say.
        let between = a.arrival.scheduled.addingTimeInterval(30 * 60)
        let last = try XCTUnwrap(TodayTrip.day([a, b], now: between))
        XCTAssertEqual(last.currentIndex, 1)
        XCTAssertNil(LockScreenLines.note(last, now: between))
    }

    func testLegDetailBeforeDuringAndAfter() {
        let (a, _) = trip()
        let dep = Fmt.time(a.departure.best, tz: SFO.timeZone)
        XCTAssertEqual(LockScreenLines.legTitle(a), "HY 1 SFO→ORD")
        XCTAssertEqual(LockScreenLines.legDetail(a, now: T0), "\(dep) · Gate D14")
        var terminalOnly = trip(gate: nil).0
        terminalOnly.departure.terminal = "2"
        XCTAssertEqual(LockScreenLines.legDetail(terminalOnly, now: T0), "\(dep) · Terminal 2")
        XCTAssertEqual(LockScreenLines.legDetail(trip(gate: nil).0, now: T0), dep)
        XCTAssertEqual(LockScreenLines.legDetail(a, now: T0.addingTimeInterval(3 * 3600)),
                       "Lands \(Fmt.time(a.arrival.best, tz: ORD.timeZone))")
        var cancelled = a
        cancelled.phase = .cancelled
        XCTAssertEqual(LockScreenLines.legDetail(cancelled, now: T0), "Cancelled")
        var landed = flight("HY 7", SFO, ORD, dep: T0.addingTimeInterval(-10 * 3600))
        XCTAssertEqual(LockScreenLines.legDetail(landed, now: T0), "Arrived")
        landed.arrival.baggageBelt = "7"
        XCTAssertEqual(LockScreenLines.legDetail(landed, now: T0), "Arrived · Belt 7")
    }

    func testInlineLine() throws {
        let (a, b) = trip()
        let day = try XCTUnwrap(TodayTrip.day([a, b], now: T0))
        let dep = Fmt.time(a.departure.best, tz: SFO.timeZone)
        XCTAssertEqual(LockScreenLines.inline(day, now: T0), "HY 1 · Gate D14 · \(dep)")
        XCTAssertEqual(LockScreenLines.inline(day, now: T0, compact: true), "HY 1 · \(dep)")
        let air = T0.addingTimeInterval(3 * 3600)
        let inAir = try XCTUnwrap(TodayTrip.day([a, b], now: air))
        XCTAssertEqual(LockScreenLines.inline(inAir, now: air), "HY 1 · Lands \(Fmt.time(a.arrival.best, tz: ORD.timeZone))")
    }

    func testCircularProgressAndCounter() throws {
        let (a, b) = trip()
        let early = T0.addingTimeInterval(-3 * 3600)
        let before = try XCTUnwrap(TodayTrip.day([a, b], now: early))
        XCTAssertEqual(LockScreenLines.tripProgress(before, now: early), 0, accuracy: 1e-9)
        XCTAssertEqual(LockScreenLines.legCounter(before), "1/2")
        XCTAssertEqual(LockScreenLines.legCounterSpoken(before), "Leg 1 of 2, SFO to ORD.")
        // Between the legs: the first is done, the second hasn't left.
        let between = a.arrival.scheduled.addingTimeInterval(30 * 60)
        let mid = try XCTUnwrap(TodayTrip.day([a, b], now: between))
        XCTAssertEqual(LockScreenLines.tripProgress(mid, now: between), 0.5, accuracy: 1e-9)
        XCTAssertEqual(LockScreenLines.legCounter(mid), "2/2")
        // A one-leg day shows where it goes instead of 1/1.
        let single = try XCTUnwrap(TodayTrip.day([a], now: T0))
        XCTAssertEqual(LockScreenLines.legCounter(single), "ORD")
    }

    func testShortConnectionLine() {
        let ok = TodayTrip.Connection(at: "ORD", changeTo: nil, layoverMinutes: 78, neededMinutes: 45, rating: .ok)
        XCTAssertEqual(LockScreenLines.connectionShort(ok), "ORD: 33m spare")
        let short = TodayTrip.Connection(at: "JFK", changeTo: "LGA", layoverMinutes: 100, neededMinutes: 120, rating: .risky)
        XCTAssertEqual(LockScreenLines.connectionShort(short), "To LGA: 20m short")
    }

    func testLeaveByIsReadInTheGivenTimeZone() {
        let tz = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(LockScreenLines.leaveBy(T0, tz: tz), "Leave by \(Fmt.time(T0, tz: tz))")
    }
}
