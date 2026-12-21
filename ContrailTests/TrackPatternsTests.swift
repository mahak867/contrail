import XCTest
@testable import Contrail

private let jfkRef = AirportRef(iata: "JFK", icao: "KJFK", name: "John F. Kennedy", city: "New York", country: "United States",
                                lat: 40.6413, lon: -73.7781, tz: "America/New_York")
private let lhrRef = AirportRef(iata: "LHR", icao: "EGLL", name: "Heathrow", city: "London", country: "United Kingdom",
                                lat: 51.4700, lon: -0.4543, tz: "Europe/London")
private let jfk = jfkRef.coordinate

/// Flies a sample track one fix at a time, the way Contrail records them: position, altitude, ground speed and the
/// reported track every 30 seconds.
private struct Flown {
    var points: [TrackPoint] = []
    var pos: Coord
    var t: Date
    var alt: Double
    var gs: Double
    var heading: Double
    var step: TimeInterval = 30

    /// Starts 300 km east of JFK at cruise, heading west.
    init(t0: Date) {
        pos = GeoMath.destination(from: jfk, bearingDeg: 90, distanceKm: 300)
        t = t0
        alt = 37_000
        gs = 470
        heading = 270
    }

    init(at c: Coord, t0: Date, alt: Double, gs: Double, heading: Double) {
        pos = c; t = t0; self.alt = alt; self.gs = gs; self.heading = heading
    }

    private mutating func fix() {
        points.append(TrackPoint(t: t, lat: pos.lat, lon: pos.lon, alt: alt, gs: gs, trk: heading, gnd: false, src: "test"))
    }

    /// `n` fixes, turning `turn` degrees and changing altitude by `climb` feet at each; `toward` steers at a point.
    mutating func fly(_ n: Int, turn: Double = 0, climb: Double = 0, gs newGS: Double? = nil, toward: Coord? = nil, minAlt: Double = 0) {
        for _ in 0..<n {
            if let g = newGS { gs = g }
            if let c = toward { heading = GeoMath.bearing(pos, c) } else { heading = (heading + turn + 360).truncatingRemainder(dividingBy: 360) }
            pos = GeoMath.destination(from: pos, bearingDeg: heading, distanceKm: gs * 1.852 * step / 3600)
            alt = max(minAlt, alt + climb)
            t = t.addingTimeInterval(step)
            fix()
        }
    }

    /// Straight at the airport until within `until` km, on a 3-degree-ish path: 300 kt above 10,000 ft, `slow` below.
    mutating func approach(until km: Double, slow: Double = 210) {
        while GeoMath.distanceKm(pos, jfk) > km {
            gs = alt >= 10_000 ? 300 : slow
            heading = GeoMath.bearing(pos, jfk)
            pos = GeoMath.destination(from: pos, bearingDeg: heading, distanceKm: gs * 1.852 * step / 3600)
            alt = min(alt, max(150, GeoMath.distanceKm(pos, jfk) * 330))
            t = t.addingTimeInterval(step)
            fix()
        }
    }

    /// Cruise for 10 minutes, then descend to 12,000 ft.
    mutating func arrive() {
        fly(20)
        fly(25, climb: -1_000, gs: 330, toward: jfk, minAlt: 12_000)
    }

    /// One lap of a racetrack hold: one-minute legs and right turns of 90 degrees every 30 seconds.
    mutating func holdLap() {
        fly(2, gs: 230); fly(2, turn: 90); fly(2); fly(2, turn: 90)
    }

    mutating func land() {
        t = t.addingTimeInterval(step)
        points.append(TrackPoint(t: t, lat: pos.lat, lon: pos.lon, gs: 60, gnd: true, src: "test"))
    }
}

final class TrackPatternsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_766_230_000)

    private func flight(arrival: AirportRef = jfkRef) -> Flight {
        var f = Flight(number: "VL 12", airlineName: "Vela", airlineIATA: "VL",
                       departure: FlightEndpoint(airport: lhrRef, scheduled: t0.addingTimeInterval(-7 * 3600)),
                       arrival: FlightEndpoint(airport: arrival, scheduled: t0.addingTimeInterval(3600)))
        f.source = .live
        return f
    }

    func testSignedTurnTakesTheShortWayRound() {
        XCTAssertEqual(TrackPatterns.signedTurn(350, 10), 20, accuracy: 1e-9)
        XCTAssertEqual(TrackPatterns.signedTurn(10, 350), -20, accuracy: 1e-9)
        XCTAssertEqual(TrackPatterns.signedTurn(90, 270), 180, accuracy: 1e-9)
        XCTAssertEqual(TrackPatterns.signedTurn(270, 90), 180, accuracy: 1e-9)
    }

    func testStraightInApproachShowsNothing() {
        var f = Flown(t0: t0)
        f.arrive()
        f.approach(until: 2)
        f.land()
        XCTAssertEqual(TrackPatterns.analyze(f.points, arrival: jfk), [])
    }

    func testTwoLapsOfAHoldAreOneHold() throws {
        var f = Flown(t0: t0)
        f.arrive()
        f.approach(until: 40)
        let holdStart = f.t
        f.holdLap(); f.holdLap()
        f.approach(until: 2)
        f.land()
        let found = TrackPatterns.analyze(f.points, arrival: jfk)
        XCTAssertEqual(found.map(\.kind), [.holding])
        let hold = try XCTUnwrap(found.first)
        XCTAssertGreaterThanOrEqual(hold.turnDegrees, 360)
        // Eight minutes in the hold, give or take the turn onto it.
        XCTAssertTrue((8...14).contains(hold.addedMinutes), "\(hold.addedMinutes)")
        XCTAssertLessThanOrEqual(hold.start, holdStart.addingTimeInterval(60))
        XCTAssertLessThan(GeoMath.distanceKm(hold.coord, jfk), 50)
    }

    func testSparseFixesStillShowAHold() throws {
        // Fixes every two minutes in the hold: too far apart to tell which way it turned, but it flew a long way
        // without getting anywhere.
        var f = Flown(t0: t0)
        f.arrive()
        f.approach(until: 40)
        let before = f.points.count
        f.holdLap(); f.holdLap(); f.holdLap()
        let after = f.points.count
        f.approach(until: 2)
        f.land()
        let held = f.points[before..<after].enumerated().filter { $0.offset % 4 == 3 }.map(\.element)
        let sparse = Array(f.points[..<before]) + held + Array(f.points[after...])
        let found = TrackPatterns.analyze(sparse, arrival: jfk)
        XCTAssertEqual(found.map(\.kind), [.holding])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(found.first).addedMinutes, 10)
    }

    func testGoAroundIsSeenOnceAndItsCircuitIsNotAHold() throws {
        var f = Flown(t0: t0)
        f.arrive()
        f.approach(until: 2)
        let low = try XCTUnwrap(f.points.last)
        // Climb away, fly the circuit and come back for a landing.
        f.fly(4, climb: 600, gs: 170)
        f.fly(3, turn: 30); f.fly(6); f.fly(3, turn: 30); f.fly(3, turn: 30); f.fly(3)
        f.approach(until: 2, slow: 170)
        f.land()
        let found = TrackPatterns.analyze(f.points, arrival: jfk)
        XCTAssertEqual(found.map(\.kind), [.goAround])
        XCTAssertEqual(found.first?.start, low.t)
        XCTAssertEqual(found.first?.addedMinutes, TrackPatterns.goAroundAddedMinutes)
    }

    func testLevellingOffOnTheWayDownIsNotAGoAround() {
        var f = Flown(t0: t0)
        f.arrive()
        f.approach(until: 9)
        f.fly(4, gs: 180, toward: jfk)              // level for two minutes
        f.approach(until: 2)
        f.land()
        XCTAssertFalse(TrackPatterns.analyze(f.points, arrival: jfk).contains { $0.kind == .goAround })
    }

    func testLongSlowStretchNearTheArrival() throws {
        var f = Flown(t0: t0)
        f.fly(30)                                     // cruise at 470 kt
        f.fly(4, climb: -5_500, gs: 330)             // down to 15,000 ft
        f.fly(20, gs: 250, toward: jfk)              // ten minutes at 250 kt, well above 10,000 ft
        f.fly(4, climb: -1_000, gs: 300, toward: jfk)
        f.approach(until: 2)
        f.land()
        XCTAssertEqual(TrackPatterns.cruiseSpeed(f.points), 470)
        let found = TrackPatterns.analyze(f.points, arrival: jfk)
        XCTAssertEqual(found.map(\.kind), [.slowdown])
        // Ten minutes at about half cruise speed lose roughly four to five minutes.
        XCTAssertTrue((3...6).contains(try XCTUnwrap(found.first).addedMinutes))
    }

    func testCirclingBeforeTheTopOfClimbIsNotCounted() {
        // Circling 10 km from JFK at 5,000 ft, then climbing away: none of it is near the arrival after the top of climb.
        var f = Flown(at: GeoMath.destination(from: jfk, bearingDeg: 0, distanceKm: 10), t0: t0, alt: 5_000, gs: 250, heading: 0)
        f.fly(8, turn: 45); f.fly(8, turn: 45)
        f.fly(30, climb: 1_100, gs: 450)
        f.fly(40, gs: 470)
        XCTAssertEqual(TrackPatterns.analyze(f.points, arrival: jfk), [])
    }

    func testSummaryEventAndRepeatsMerged() throws {
        var f = Flown(t0: t0)
        f.arrive()
        f.approach(until: 40)
        f.holdLap(); f.holdLap()
        let fl = flight()
        let now = f.t.addingTimeInterval(20)
        let summary = TrackPatterns.summary(FlightTrack(points: f.points), flight: fl, now: now)
        XCTAssertEqual(summary.count(.holding), 1)
        XCTAssertTrue(summary.ongoing)
        let ev = try XCTUnwrap(TrackPatterns.event(before: .empty, after: summary, flight: fl, now: now))
        XCTAssertEqual(ev.kind, .arrivalPattern)
        XCTAssertEqual(ev.short, TrackPatterns.phrase(summary.patterns[0], code: "JFK"))
        // The same hold seen again makes no new event.
        XCTAssertNil(TrackPatterns.event(before: summary, after: summary, flight: fl, now: now))

        // The alert goes out once: a second event with the same words is dropped.
        var lastSent: [String: String] = [:]
        XCTAssertEqual(NotificationPolicy.apply([ev], flight: fl, lastSent: &lastSent).count, 1)
        XCTAssertEqual(NotificationPolicy.apply([ev], flight: fl, lastSent: &lastSent).count, 0)
        let m = try XCTUnwrap(NotificationPolicy.message(events: [ev], flight: fl, previous: fl, now: now))
        XCTAssertTrue(m.title.hasPrefix("VL 12"), m.title)
        XCTAssertEqual(m.body, ev.message)
    }

    func testArrivalEstimateMovesOnlyWhenTheAirlineHasNotCaughtUp() {
        let hold = TrackPattern(kind: .holding, start: t0, end: t0.addingTimeInterval(600), coord: jfk, addedMinutes: 10)
        let s = TrackPatternSummary(patterns: [hold], ongoing: false)
        let landing = t0.addingTimeInterval(1_800)
        XCTAssertEqual(TrackPatterns.adjustedLanding(scheduleLanding: landing, scheduleObservedAt: t0.addingTimeInterval(-300), summary: s),
                       landing.addingTimeInterval(600))
        XCTAssertEqual(TrackPatterns.adjustedLanding(scheduleLanding: landing, scheduleObservedAt: nil, summary: s),
                       landing.addingTimeInterval(600))
        XCTAssertNil(TrackPatterns.adjustedLanding(scheduleLanding: landing, scheduleObservedAt: t0.addingTimeInterval(60), summary: s))
        XCTAssertNil(TrackPatterns.adjustedLanding(scheduleLanding: landing, scheduleObservedAt: nil, summary: .empty))
    }

    func testScreenshotSampleShowsAHoldThenAGoAround() {
        let track = TrackPatterns.demoTrack(arrival: jfk, now: t0)
        let s = TrackPatterns.summary(track, flight: flight(), now: t0)
        XCTAssertEqual(s.patterns.map(\.kind), [.holding, .goAround])
        XCTAssertFalse(s.ongoing)
        XCTAssertGreaterThan(s.addedMinutes, 20)
    }

    func testRecordedShortHopShowsNothing() {
        // London to Amsterdam, about one fix a minute as polled: nothing unusual on the way in.
        let ams = AirportRef(iata: "AMS", icao: "EHAM", name: "Schiphol", city: "Amsterdam", country: "Netherlands",
                             lat: 52.3086, lon: 4.7639, tz: "Europe/Amsterdam")
        let rows: [(Double, Double, Double, Double?, Double, Bool)] = [
            (0, 51.4775, -0.4330, nil, 72, true),
            (32, 51.4776, -0.4790, 900, 168, false),
            (95, 51.4801, -0.5480, 3_400, 205, false),
            (160, 51.5120, -0.5610, 6_100, 248, false),
            (470, 51.6830, 0.1210, 18_500, 380, false),
            (1_070, 51.9010, 1.9200, 33_000, 455, false),
            (1_670, 52.0420, 3.2500, 28_000, 430, false),
            (2_270, 52.1720, 4.2300, 9_000, 290, false),
            (2_810, 52.2950, 4.6820, 1_600, 165, false),
            (2_875, 52.3110, 4.7610, nil, 128, true),
        ]
        let pts = rows.map { TrackPoint(t: t0.addingTimeInterval($0.0), lat: $0.1, lon: $0.2, alt: $0.3, gs: $0.4, trk: 90, gnd: $0.5) }
        XCTAssertEqual(TrackPatterns.analyze(pts, arrival: ams.coordinate), [])
    }
}
