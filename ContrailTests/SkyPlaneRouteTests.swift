import XCTest
@testable import Contrail

final class SkyPlaneRouteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)
    private let sfo = Coord(lat: 37.6188, lon: -122.3750)
    private let nrt = Coord(lat: 35.7647, lon: 140.3864)
    private let lax = Coord(lat: 33.9416, lon: -118.4085)

    private func plane(at c: Coord, track: Double? = 90, gs: Double? = 360, ft: Double? = 10_000, ground: Bool = false,
                       at t: Date? = nil, id: String = "a1b2c3") -> SkyPlane {
        SkyPlane(id: id, callsign: nil, registration: nil, typeCode: nil, coordinate: c, altitudeFt: ft, trackDeg: track,
                 groundSpeedKt: gs, onGround: ground, reportedAt: t ?? now)
    }

    private func flight(from a: String = "SFO", to b: String = "NRT", iata: String = "VL", name: String = "Vela Airlines") throws -> Flight {
        let da = try XCTUnwrap(AirportDatabase.shared.airport(a))
        let db = try XCTUnwrap(AirportDatabase.shared.airport(b))
        return Flight(number: "\(iata) 12", airlineName: name, airlineIATA: iata,
                      departure: FlightEndpoint(airport: da, scheduled: now.addingTimeInterval(-25 * 60)),
                      arrival: FlightEndpoint(airport: db, scheduled: now.addingTimeInterval(10 * 3_600)))
    }

    // MARK: Progress and the split

    func testProgressAlongTheRoute() {
        XCTAssertEqual(SkyRouteMath.progress(from: sfo, to: lax, at: sfo), 0, accuracy: 1e-9)
        XCTAssertEqual(SkyRouteMath.progress(from: sfo, to: lax, at: lax), 1, accuracy: 1e-6)
        XCTAssertEqual(SkyRouteMath.progress(from: sfo, to: lax, at: GeoMath.interpolate(sfo, lax, 0.3)), 0.3, accuracy: 1e-4)
        // Off to one side of the route still reads where it is along it.
        let mid = GeoMath.interpolate(sfo, lax, 0.5)
        let aside = GeoMath.destination(from: mid, bearingDeg: GeoMath.bearing(mid, lax) + 90, distanceKm: 20)
        XCTAssertEqual(SkyRouteMath.progress(from: sfo, to: lax, at: aside), 0.5, accuracy: 0.01)
        // Behind the departure airport is 0, past the arrival is 1.
        let behind = GeoMath.destination(from: sfo, bearingDeg: GeoMath.bearing(sfo, lax) + 180, distanceKm: 40)
        XCTAssertEqual(SkyRouteMath.progress(from: sfo, to: lax, at: behind), 0)
        let past = GeoMath.destination(from: lax, bearingDeg: GeoMath.bearing(sfo, lax), distanceKm: 40)
        XCTAssertEqual(SkyRouteMath.progress(from: sfo, to: lax, at: past), 1)
        // A route of no length counts as done.
        XCTAssertEqual(SkyRouteMath.progress(from: sfo, to: sfo, at: lax), 1)
    }

    func testFlownPathWithoutARecordingIsTheGreatCircleToThePlane() {
        let p = GeoMath.interpolate(sfo, nrt, 0.2)
        let path = SkyRouteMath.flownPath(from: sfo, recorded: [], plane: p)
        XCTAssertGreaterThan(path.count, 8)
        XCTAssertEqual(GeoMath.distanceKm(path[0], sfo), 0, accuracy: 0.01)
        XCTAssertEqual(GeoMath.distanceKm(try XCTUnwrap(path.last), p), 0, accuracy: 0.01)
    }

    func testFlownPathJoinsAFarRecordingToTheAirportAndEndsAtThePlane() throws {
        let p = GeoMath.interpolate(sfo, nrt, 0.2)
        let rec = [GeoMath.interpolate(sfo, nrt, 0.1), GeoMath.interpolate(sfo, nrt, 0.15)]
        let path = SkyRouteMath.flownPath(from: sfo, recorded: rec, plane: p)
        XCTAssertEqual(GeoMath.distanceKm(path[0], sfo), 0, accuracy: 0.01)
        XCTAssertTrue(path.contains(rec[0]) && path.contains(rec[1]))
        XCTAssertEqual(GeoMath.distanceKm(try XCTUnwrap(path.last), p), 0, accuracy: 0.01)
        XCTAssertGreaterThan(path.count, 4, "the gap to the airport is filled with the great circle")
        // A recording that starts by the airport is used as it is, from the airport.
        let near = [GeoMath.destination(from: sfo, bearingDeg: 300, distanceKm: 3), GeoMath.destination(from: sfo, bearingDeg: 300, distanceKm: 8)]
        let short = SkyRouteMath.flownPath(from: sfo, recorded: near, plane: GeoMath.destination(from: sfo, bearingDeg: 300, distanceKm: 12))
        XCTAssertEqual(short.count, 4)
        XCTAssertEqual(short[0], sfo)
    }

    func testSplitMeasuresFlownAndRemaining() throws {
        let p = GeoMath.interpolate(sfo, nrt, 0.25)
        let s = SkyRouteMath.split(from: sfo, to: nrt, plane: p, recorded: [])
        let total = GeoMath.distanceKm(sfo, nrt)
        XCTAssertEqual(s.totalKm, total, accuracy: 0.01)
        XCTAssertEqual(s.remainingKm, total * 0.75, accuracy: 1)
        XCTAssertEqual(s.flownKm, total * 0.25, accuracy: 1)
        XCTAssertEqual(s.progress, 0.25, accuracy: 1e-3)
        XCTAssertEqual(GeoMath.distanceKm(s.remaining[0], p), 0, accuracy: 0.01)
        XCTAssertEqual(GeoMath.distanceKm(try XCTUnwrap(s.remaining.last), nrt), 0, accuracy: 0.01)
    }

    func testMergedSortsDropsRepeatsAndOldFixes() {
        let a = Coord(lat: 1, lon: 1), b = Coord(lat: 2, lon: 2), c = Coord(lat: 3, lon: 3), old = Coord(lat: 9, lon: 9)
        let track = [SkyTimedCoord(at: now.addingTimeInterval(-300), coord: a), SkyTimedCoord(at: now.addingTimeInterval(-100), coord: c)]
        let seen = [SkyTimedCoord(at: now.addingTimeInterval(-200), coord: b), SkyTimedCoord(at: now.addingTimeInterval(-100), coord: c),
                    SkyTimedCoord(at: now.addingTimeInterval(-90_000), coord: old)]
        XCTAssertEqual(SkyRouteMath.merged([track, seen], since: now.addingTimeInterval(-3_600)), [a, b, c])
        XCTAssertEqual(SkyRouteMath.merged([seen], since: nil).first, old)
        XCTAssertTrue(SkyRouteMath.merged([], since: nil).isEmpty)
    }

    func testTimeRemainingPrefersTheFlightsLandingThenDistanceOverSpeed() throws {
        XCTAssertEqual(SkyRouteMath.timeRemaining(remainingKm: 500, groundSpeedKt: 400,
                                                  expectedLanding: now.addingTimeInterval(3_000), now: now), 3_000)
        XCTAssertEqual(SkyRouteMath.timeRemaining(remainingKm: 500, groundSpeedKt: 400,
                                                  expectedLanding: now.addingTimeInterval(-60), now: now), 0)
        // 360 kt is 666.72 km/h: 666.72 km takes an hour.
        let t = try XCTUnwrap(SkyRouteMath.timeRemaining(remainingKm: 666.72, groundSpeedKt: 360, expectedLanding: nil, now: now))
        XCTAssertEqual(t, 3_600, accuracy: 0.5)
        XCTAssertNil(SkyRouteMath.timeRemaining(remainingKm: 500, groundSpeedKt: nil, expectedLanding: nil, now: now))
        XCTAssertNil(SkyRouteMath.timeRemaining(remainingKm: 500, groundSpeedKt: 10, expectedLanding: nil, now: now))
    }

    func testSegmentsGrowWithLength() {
        XCTAssertEqual(SkyRouteMath.segments(forKm: 10), 8)
        XCTAssertEqual(SkyRouteMath.segments(forKm: 3_500), 50)
        XCTAssertEqual(SkyRouteMath.segments(forKm: 20_000), 96)
        XCTAssertEqual(SkyRouteMath.segments(forKm: .nan), 8)
    }

    // MARK: Unknown route

    func testHeadingArrowPointsAlongTheTrack() throws {
        let p = plane(at: sfo, track: 90, gs: 360)
        let a = try XCTUnwrap(SkyRouteMath.headingArrow(p))
        XCTAssertEqual(a.shaft[0], sfo)
        // Two minutes at 360 kt is 22.2 km, due east.
        XCTAssertEqual(GeoMath.distanceKm(sfo, a.shaft[1]), 22.224, accuracy: 0.05)
        XCTAssertEqual(GeoMath.bearing(sfo, a.shaft[1]), 90, accuracy: 0.5)
        XCTAssertEqual(a.head.count, 3)
        XCTAssertEqual(a.head[1], a.shaft[1])
        // The barbs sit behind the tip, one either side.
        for barb in [a.head[0], a.head[2]] {
            XCTAssertLessThan(GeoMath.distanceKm(sfo, barb), GeoMath.distanceKm(sfo, a.shaft[1]))
        }
        XCTAssertLessThan(a.head[0].lat, a.head[2].lat, "flying east, the first barb is on the south side")
        XCTAssertNil(SkyRouteMath.headingArrow(plane(at: sfo, track: nil)))
    }

    func testRecentTrailKeepsTheLastFewMinutesOldestFirst() {
        let pts = (0..<20).map { i in
            SkyLogPoint(coordinate: Coord(lat: Double(i), lon: 0), altitudeFt: nil, speedKt: nil,
                        at: now.addingTimeInterval(Double(i) * 60))
        }
        let recent = SkyRouteMath.recentTrail(pts.reversed(), minutes: 6)
        XCTAssertEqual(recent.map(\.lat), [13, 14, 15, 16, 17, 18, 19])
        XCTAssertTrue(SkyRouteMath.recentTrail([]).isEmpty)
    }

    func testCurrentReadingJoinsTheSparklineOnlyWhenNewer() {
        let v: [(at: Date, value: Double)] = [(now, 1), (now.addingTimeInterval(10), 2)]
        XCTAssertEqual(SkyRouteMath.withCurrent(v, value: 3, at: now.addingTimeInterval(20)).map(\.value), [1, 2, 3])
        XCTAssertEqual(SkyRouteMath.withCurrent(v, value: 3, at: now.addingTimeInterval(10)).map(\.value), [1, 2])
        XCTAssertEqual(SkyRouteMath.withCurrent(v, value: nil, at: now.addingTimeInterval(20)).count, 2)
        XCTAssertEqual(SkyRouteMath.withCurrent([], value: 5, at: now).map(\.value), [5])
    }

    // MARK: Framing

    private func contains(_ r: SkyMapRect, _ c: Coord) -> Bool {
        let m = SkyRouteMath.mercator(c)
        let inX = (r.x...(r.x + r.width)).contains(m.x) || (r.x...(r.x + r.width)).contains(m.x + 1)
        return inX && (r.y...(r.y + r.height)).contains(m.y)
    }

    func testMercator() {
        let o = SkyRouteMath.mercator(Coord(lat: 0, lon: 0))
        XCTAssertEqual(o.x, 0.5, accuracy: 1e-12)
        XCTAssertEqual(o.y, 0.5, accuracy: 1e-12)
        XCTAssertEqual(SkyRouteMath.mercator(Coord(lat: 0, lon: -180)).x, 0, accuracy: 1e-12)
        XCTAssertLessThan(SkyRouteMath.mercator(Coord(lat: 60, lon: 0)).y, 0.5, "north is up")
        XCTAssertGreaterThan(SkyRouteMath.mercator(Coord(lat: 90, lon: 0)).y, 0, "clamped short of the pole")
    }

    func testFrameFitsEveryPointWithPadding() throws {
        let pts = GeoMath.greatCircle(sfo, lax, segments: 24)
        let r = try XCTUnwrap(SkyRouteMath.frame(fitting: pts))
        for c in pts { XCTAssertTrue(contains(r, c)) }
        let a = SkyRouteMath.mercator(sfo), b = SkyRouteMath.mercator(lax)
        XCTAssertEqual(r.width, abs(a.x - b.x) * (1 + 2 * SkyRouteMath.framePadding), accuracy: 1e-9)
        XCTAssertNil(SkyRouteMath.frame(fitting: []))
    }

    func testFrameOverTheDateLineStaysInOnePiece() throws {
        let route = GeoMath.greatCircle(sfo, nrt, segments: 96)
        let r = try XCTUnwrap(SkyRouteMath.frame(fitting: route))
        // San Francisco to Tokyo spans about 97 degrees of longitude the short way, not 263 the long way.
        XCTAssertLessThan(r.width, 0.4)
        XCTAssertGreaterThan(r.x + r.width, 1, "the area runs past the 180° meridian")
        XCTAssertTrue((0..<1).contains(r.x))
        for c in route { XCTAssertTrue(contains(r, c), "\(c)") }
    }

    func testFrameOfOnePointHasTheSmallestSize() throws {
        let r = try XCTUnwrap(SkyRouteMath.frame(fitting: [sfo]))
        XCTAssertEqual(r.width, SkyRouteMath.minFrameSide, accuracy: 1e-12)
        XCTAssertEqual(r.height, SkyRouteMath.minFrameSide, accuracy: 1e-12)
        XCTAssertEqual(r.midX, SkyRouteMath.mercator(sfo).x, accuracy: 1e-9)
        XCTAssertEqual(r.midY, SkyRouteMath.mercator(sfo).y, accuracy: 1e-9)
    }

    // MARK: Sparklines

    func testSparklineSpansTheUnitSquare() throws {
        let v: [(at: Date, value: Double)] = [(now, 1_000), (now.addingTimeInterval(60), 3_000), (now.addingTimeInterval(120), 2_000)]
        let pts = try XCTUnwrap(SkyRouteMath.sparkline(v, minRange: 100))
        XCTAssertEqual(pts.map(\.x), [0, 0.5, 1])
        XCTAssertEqual(pts.map(\.y), [0, 1, 0.5])
    }

    func testSparklineCentresAFlatLineAndSortsByTime() throws {
        let v: [(at: Date, value: Double)] = [(now.addingTimeInterval(60), 35_010), (now, 35_000)]
        let pts = try XCTUnwrap(SkyRouteMath.sparkline(v, minRange: 600))
        XCTAssertEqual(pts[0].x, 0)
        XCTAssertEqual(pts[0].y, 0.5 - 5.0 / 600, accuracy: 1e-9)
        XCTAssertEqual(pts[1].y, 0.5 + 5.0 / 600, accuracy: 1e-9)
        XCTAssertNil(SkyRouteMath.sparkline([(now, 1)], minRange: 1))
        XCTAssertNil(SkyRouteMath.sparkline([(now, 1), (now, 2)], minRange: 1), "no time between them")
        XCTAssertNil(SkyRouteMath.sparkline([(now, .nan), (now.addingTimeInterval(5), 2)], minRange: 1))
    }

    // MARK: Squawk, airline, type

    func testEmergencySquawks() {
        XCTAssertEqual(SkyRouteMath.squawk("7700"), .emergency)
        XCTAssertEqual(SkyRouteMath.squawk("7600"), .radioFailure)
        XCTAssertEqual(SkyRouteMath.squawk(" 7500"), .hijack)
        XCTAssertNil(SkyRouteMath.squawk("2614"))
        XCTAssertNil(SkyRouteMath.squawk(nil))
    }

    func testAirlineFromTheFlightThenTheCallsign() throws {
        let f = try flight()
        XCTAssertEqual(SkyRouteMath.airline(callsign: "UAL1544", flight: f)?.code, "VL")
        XCTAssertEqual(SkyRouteMath.airline(callsign: "UAL1544", flight: f)?.name, "Vela Airlines")
        let ual = try XCTUnwrap(SkyRouteMath.airline(callsign: "UAL1544", flight: nil))
        XCTAssertEqual(ual.code, "UA")
        XCTAssertEqual(ual.name, "United Airlines")
        XCTAssertNil(SkyRouteMath.airline(callsign: "N172SF", flight: nil), "a registration isn't an airline")
        XCTAssertNil(SkyRouteMath.airline(callsign: "ZZZ123", flight: nil))
        XCTAssertNil(SkyRouteMath.airline(callsign: nil, flight: nil))
    }

    func testAircraftTypeInWords() {
        XCTAssertEqual(AircraftTypeNames.name(for: "B789"), "Boeing 787-9")
        XCTAssertEqual(AircraftTypeNames.name(for: "a20n"), "Airbus A320neo")
        XCTAssertEqual(AircraftTypeNames.name(for: "B38M"), "Boeing 737 MAX 8")
        XCTAssertEqual(AircraftTypeNames.name(for: "E75L"), "Embraer 175")
        XCTAssertNil(AircraftTypeNames.name(for: "ZZZZ"))
        XCTAssertNil(AircraftTypeNames.name(for: nil))
        XCTAssertNil(AircraftTypeNames.name(for: " "))
        // Every sample plane's type reads in words.
        for p in SkySample.planes(now: now) {
            XCTAssertNotNil(AircraftTypeNames.name(for: p.typeCode), p.typeCode ?? "")
        }
    }

    func testTypeLine() {
        XCTAssertEqual(SkyDetailText.typeLine("B789"), "Boeing 787-9 (B789)")
        XCTAssertEqual(SkyDetailText.typeLine("ZZZZ"), "ZZZZ")
    }

    func testParserReadsTheSquawk() throws {
        let j = try JSONSerialization.jsonObject(with: Data(#"""
        {"ac":[{"hex":"a1c0d1","flight":"UAL1544","alt_baro":6000,"lat":37.86,"lon":-122.30,"squawk":"7700","seen_pos":1},
               {"hex":"a1c0d2","flight":"UAL1545","alt_baro":6000,"lat":37.86,"lon":-122.31,"seen_pos":1}],
         "now":1766233200000}
        """#.utf8))
        let planes = SkyParser.planes(from: j, received: now)
        XCTAssertEqual(planes.map(\.squawk), ["7700", nil])
    }

    // MARK: Session log

    func testLogKeepsSpacedAirbornePositions() {
        var log = SkyPlaneLog()
        log.record([plane(at: sfo, at: now)])
        log.record([plane(at: sfo, at: now.addingTimeInterval(2))])     // too soon
        log.record([plane(at: lax, at: now.addingTimeInterval(5))])
        log.record([plane(at: lax, at: now.addingTimeInterval(1))])     // older
        log.record([plane(at: lax, ground: true, at: now.addingTimeInterval(60), id: "parked")])
        XCTAssertEqual(log.history(for: "a1b2c3").map(\.coordinate), [sfo, lax])
        XCTAssertEqual(log.history(for: "a1b2c3").first?.speedKt, 360)
        XCTAssertTrue(log.history(for: "parked").isEmpty)
    }

    func testLogCapsPointsAndPlanes() {
        var log = SkyPlaneLog()
        for i in 0..<(SkyPlaneLog.maxPointsPerPlane + 10) {
            log.record([plane(at: sfo, at: now.addingTimeInterval(Double(i) * 5))])
        }
        let h = log.history(for: "a1b2c3")
        XCTAssertEqual(h.count, SkyPlaneLog.maxPointsPerPlane)
        XCTAssertEqual(h.first?.at, now.addingTimeInterval(50), "the oldest go first")
        var many = SkyPlaneLog()
        for i in 0..<(SkyPlaneLog.maxPlanes + 3) {
            many.record([plane(at: sfo, at: now.addingTimeInterval(Double(i)), id: "p\(i)")])
        }
        XCTAssertEqual(many.points.count, SkyPlaneLog.maxPlanes)
        XCTAssertTrue(many.history(for: "p0").isEmpty, "the plane seen longest ago goes")
        XCTAssertFalse(many.history(for: "p\(SkyPlaneLog.maxPlanes + 2)").isEmpty)
    }

    // MARK: The details' route and sample

    func testDetailRouteFromTheSampleFlight() throws {
        let s = try XCTUnwrap(SkySample.sightings(now: now).first { $0.plane.callsign == "VLA12" })
        let f = try XCTUnwrap(SkyDetailSample.flights(now: now).first)
        let history = SkyDetailSample.history(for: s.plane, flight: f, now: now)
        let r = try XCTUnwrap(SkyDetailRoute.make(sighting: s, flight: f, history: history, track: nil, now: now))
        XCTAssertEqual(r.from.code, "SFO")
        XCTAssertEqual(r.to.code, "NRT")
        XCTAssertEqual(GeoMath.distanceKm(r.split.flown[0], r.from.coordinate), 0, accuracy: 0.01)
        XCTAssertEqual(GeoMath.distanceKm(try XCTUnwrap(r.split.flown.last), s.plane.coordinate), 0, accuracy: 0.01)
        XCTAssertGreaterThan(r.split.progress, 0)
        XCTAssertLessThan(r.split.progress, 0.05)
        XCTAssertNotNil(r.expectedLanding)
    }

    func testDetailRouteFromTheSightingsAirportsAndNoneWithoutARoute() throws {
        var s = try XCTUnwrap(SkySample.sightings(now: now).first { $0.plane.callsign == "ASA331" })
        XCTAssertNil(SkyDetailRoute.make(sighting: s, flight: nil, history: [], track: nil, now: now))
        s.route = SkyRoute(from: "SFO", to: "LAX", flightNumber: "AS 331", friendName: "Sam")
        let r = try XCTUnwrap(SkyDetailRoute.make(sighting: s, flight: nil, history: [], track: nil, now: now))
        XCTAssertEqual(r.to.code, "LAX")
        XCTAssertNil(r.expectedLanding)
    }

    func testSampleHistoryRunsOldestFirstUpToNow() throws {
        let planes = SkySample.planes(now: now)
        let asa = try XCTUnwrap(planes.first { $0.callsign == "ASA331" })
        let h = SkyDetailSample.history(for: asa, flight: nil, now: now)
        XCTAssertEqual(h.count, 36)
        XCTAssertEqual(h.map(\.at), h.map(\.at).sorted())
        XCTAssertLessThan(try XCTUnwrap(h.last).at, now)
        // Descending now, so it was higher before.
        XCTAssertGreaterThan(try XCTUnwrap(h.first?.altitudeFt), try XCTUnwrap(asa.altitudeFt))
        let vla = try XCTUnwrap(planes.first { $0.callsign == "VLA12" })
        let f = try XCTUnwrap(SkyDetailSample.flights(now: now).first)
        let climb = SkyDetailSample.history(for: vla, flight: f, now: now)
        XCTAssertEqual(try XCTUnwrap(climb.first).coordinate, f.departure.airport.coordinate)
        XCTAssertEqual(try XCTUnwrap(climb.first?.altitudeFt), 0, accuracy: 1e-9)
    }

    // MARK: Height colours

    func testHeightRunsSplitWhereTheBandChanges() throws {
        let c = (0..<5).map { GeoMath.interpolate(sfo, lax, Double($0) / 4) }
        let alts: [Double?] = [0, 5_000, 12_000, 20_000, 30_000]
        let pts = zip(c, alts).map { SkyHeightPoint(coord: $0, altitudeFt: $1) }
        let runs = SkyRouteMath.heightRuns(pts)
        XCTAssertEqual(runs.map(\.band), [.low, .mid, .high])
        XCTAssertEqual(runs.map(\.id), [0, 1, 2])
        XCTAssertEqual(runs.map { $0.coords.count }, [2, 3, 2])
        // Neighbouring runs share a position, so the line has no gaps.
        XCTAssertEqual(runs[0].coords.last, runs[1].coords.first)
        XCTAssertEqual(runs[1].coords.last, runs[2].coords.first)
        XCTAssertEqual(runs[0].coords.first, c[0])
        XCTAssertEqual(try XCTUnwrap(runs.last?.coords.last), c[4])
    }

    func testHeightRunsWithUnknownHeightsAndTooFewPoints() {
        let c = (0..<3).map { GeoMath.interpolate(sfo, lax, Double($0) / 2) }
        let runs = SkyRouteMath.heightRuns([SkyHeightPoint(coord: c[0], altitudeFt: nil),
                                            SkyHeightPoint(coord: c[1], altitudeFt: .nan),
                                            SkyHeightPoint(coord: c[2], altitudeFt: 3_000)])
        XCTAssertEqual(runs.map(\.band), [nil, .low])
        XCTAssertTrue(runs.allSatisfy { $0.coords.count >= 2 })
        XCTAssertTrue(SkyRouteMath.heightRuns([SkyHeightPoint(coord: sfo, altitudeFt: 1_000)]).isEmpty)
        XCTAssertTrue(SkyRouteMath.heightRuns([]).isEmpty)
        XCTAssertNil(SkyRouteMath.band(nil))
        XCTAssertNil(SkyRouteMath.band(.infinity))
        XCTAssertEqual(SkyRouteMath.band(9_999), .low)
        XCTAssertEqual(SkyRouteMath.band(10_000), .mid)
        XCTAssertEqual(SkyRouteMath.band(25_000), .high)
    }

    func testTrailHeightsKeepTheLastFewMinutesAndEndAtThePlane() throws {
        let old = SkyLogPoint(coordinate: sfo, altitudeFt: 2_000, speedKt: 200, at: now.addingTimeInterval(-600))
        let a = SkyLogPoint(coordinate: GeoMath.interpolate(sfo, lax, 0.1), altitudeFt: 6_000, speedKt: 250,
                            at: now.addingTimeInterval(-60))
        let b = SkyLogPoint(coordinate: GeoMath.interpolate(sfo, lax, 0.2), altitudeFt: 8_000, speedKt: 260,
                            at: now.addingTimeInterval(-30))
        let p = plane(at: GeoMath.interpolate(sfo, lax, 0.3), ft: 11_000)
        let h = SkyRouteMath.trailHeights([b, old, a], plane: p)
        XCTAssertEqual(h.map(\.altitudeFt), [6_000, 8_000, 11_000])
        XCTAssertEqual(try XCTUnwrap(h.last).coord, p.coordinate)
        // A plane whose newest fix is already in the log isn't added twice.
        let same = plane(at: b.coordinate, ft: 8_000, at: b.at)
        XCTAssertEqual(SkyRouteMath.trailHeights([a, b], plane: same).count, 2)
        // With nothing logged it is just the plane.
        XCTAssertEqual(SkyRouteMath.trailHeights([], plane: p).count, 1)
    }

    func testMergedTimedKeepsHeights() {
        let t0 = now.addingTimeInterval(-120), t1 = now.addingTimeInterval(-60)
        let rec = [SkyTimedCoord(at: t1, coord: lax, altitudeFt: 9_000)]
        let seen = [SkyTimedCoord(at: t0, coord: sfo, altitudeFt: 4_000), SkyTimedCoord(at: t1, coord: lax, altitudeFt: 9_000)]
        let m = SkyRouteMath.mergedTimed([rec, seen])
        XCTAssertEqual(m.map(\.at), [t0, t1])
        XCTAssertEqual(m.map(\.altitudeFt), [4_000, 9_000])
        XCTAssertEqual(SkyRouteMath.merged([rec, seen]), [sfo, lax])
    }

    // MARK: Units, sky position and times

    func testAltitudeUnitsRoundAndSwitch() {
        XCTAssertEqual(SkyAltitudeUnit.feet.rounded(feet: 11_540), 11_500, accuracy: 1e-9)
        XCTAssertEqual(SkyAltitudeUnit.meters.rounded(feet: 11_500), 3_510, accuracy: 1e-9)
        XCTAssertEqual(SkyAltitudeUnit.feet.next, .meters)
        XCTAssertEqual(SkyAltitudeUnit.meters.next, .feet)
    }

    func testSpeedUnitsCycleFromKnotsToYourUnit() {
        XCTAssertEqual(SkySpeedUnit.knots.next(miles: false), .kmh)
        XCTAssertEqual(SkySpeedUnit.kmh.next(miles: false), .mph)
        XCTAssertEqual(SkySpeedUnit.mph.next(miles: false), .knots)
        XCTAssertEqual(SkySpeedUnit.knots.next(miles: true), .mph)
        XCTAssertEqual(SkySpeedUnit.mph.next(miles: true), .kmh)
        XCTAssertEqual(SkySpeedUnit.kmh.next(miles: true), .knots)
        XCTAssertEqual(SkySpeedUnit.knots.companion(miles: false), .kmh)
        XCTAssertEqual(SkySpeedUnit.knots.companion(miles: true), .mph)
        XCTAssertEqual(SkySpeedUnit.kmh.companion(miles: true), .knots)
        XCTAssertEqual(SkySpeedUnit.knots.value(knots: 310), 310, accuracy: 1e-9)
        XCTAssertEqual(SkySpeedUnit.kmh.value(knots: 310), 574.12, accuracy: 0.01)
        XCTAssertEqual(SkySpeedUnit.mph.value(knots: 310), 356.74, accuracy: 0.01)
    }

    func testWhereInTheSky() {
        XCTAssertEqual(SkyLookUp.of(elevationDeg: -1), .belowHorizon)
        XCTAssertEqual(SkyLookUp.of(elevationDeg: 0), .low)
        XCTAssertEqual(SkyLookUp.of(elevationDeg: 14.9), .low)
        XCTAssertEqual(SkyLookUp.of(elevationDeg: 15), .partWay)
        XCTAssertEqual(SkyLookUp.of(elevationDeg: 45), .high)
        XCTAssertEqual(SkyLookUp.of(elevationDeg: 74.9), .high)
        XCTAssertEqual(SkyLookUp.of(elevationDeg: 75), .overhead)
        XCTAssertEqual(SkyLookUp.of(elevationDeg: 90), .overhead)
    }

    func testLandingTimeFromTheFlightElseDistanceOverSpeed() {
        let due = now.addingTimeInterval(3_600)
        XCTAssertEqual(SkyRouteMath.landingTime(remainingKm: 9_000, groundSpeedKt: 480, expectedLanding: due, now: now), due)
        // 463 km at 250 kt (463 km/h) is an hour.
        let est = SkyRouteMath.landingTime(remainingKm: 463, groundSpeedKt: 250, expectedLanding: nil, now: now)
        XCTAssertEqual(est?.timeIntervalSince(now) ?? 0, 3_600, accuracy: 1)
        XCTAssertNil(SkyRouteMath.landingTime(remainingKm: 463, groundSpeedKt: nil, expectedLanding: nil, now: now))
    }

    func testEndpointTimesShowTheScheduleOnlyWhenOff() throws {
        let a = try XCTUnwrap(AirportDatabase.shared.airport("SFO"))
        let sched = now.addingTimeInterval(-25 * 60)
        let late = SkyEndpointTimes(FlightEndpoint(airport: a, scheduled: sched, revised: sched.addingTimeInterval(8 * 60)), now: now)
        XCTAssertEqual(late.shown, sched.addingTimeInterval(8 * 60))
        XCTAssertEqual(late.scheduled, sched)
        XCTAssertEqual(late.delayMinutes, 8)
        XCTAssertTrue(late.happened)
        XCTAssertTrue(late.showsSchedule)
        XCTAssertTrue(late.isLate)
        let onTime = SkyEndpointTimes(FlightEndpoint(airport: a, scheduled: now.addingTimeInterval(3_600)), now: now)
        XCTAssertFalse(onTime.happened)
        XCTAssertFalse(onTime.showsSchedule)
        XCTAssertFalse(onTime.isLate)
        let early = SkyEndpointTimes(FlightEndpoint(airport: a, scheduled: now.addingTimeInterval(3_600),
                                                    revised: now.addingTimeInterval(3_240)), now: now)
        XCTAssertEqual(early.delayMinutes, -6)
        XCTAssertTrue(early.showsSchedule)
        XCTAssertFalse(early.isLate)
    }

    func testSampleRouteHasTimesAndAHeightColouredClimb() throws {
        let s = try XCTUnwrap(SkySample.sightings(now: now).first { $0.plane.callsign == "VLA12" })
        let f = try XCTUnwrap(SkyDetailSample.flights(now: now).first)
        XCTAssertEqual(f.departure.delayMinutes, 8)
        XCTAssertEqual(f.arrival.delayMinutes, 6)
        let history = SkyDetailSample.history(for: s.plane, flight: f, now: now)
        let r = try XCTUnwrap(SkyDetailRoute.make(sighting: s, flight: f, history: history, track: nil, now: now))
        XCTAssertEqual(try XCTUnwrap(r.heights.first).coord, f.departure.airport.coordinate)
        XCTAssertEqual(try XCTUnwrap(r.heights.last).coord, s.plane.coordinate)
        XCTAssertEqual(try XCTUnwrap(r.heights.last?.altitudeFt), 11_500, accuracy: 1e-9)
        let bands = SkyRouteMath.heightRuns(r.heights).map(\.band)
        XCTAssertEqual(bands.first ?? nil, .low)
        XCTAssertEqual(bands.last ?? nil, .mid)
        XCTAssertEqual(try XCTUnwrap(r.expectedLanding), FlightClock.landing(f))
        let w = SkyDetailSample.weather(landing: try XCTUnwrap(r.expectedLanding))
        XCTAssertFalse(w.summary.isEmpty)
    }

    func testHeightKeyShowsOnlyWhenTheColouredTrackCanBeSeen() {
        let short = SkyHeightRun(id: 0, band: .low, coords: [sfo, Coord(lat: 37.7, lon: -122.0)])
        let routeKm = GeoMath.distanceKm(sfo, nrt)
        XCTAssertFalse(SkyRouteMath.showsHeightKey(runs: [], routeKm: nil))
        // The close view shows any coloured track.
        XCTAssertTrue(SkyRouteMath.showsHeightKey(runs: [short], routeKm: nil))
        // A few km of track is lost on an 8,000 km route.
        XCTAssertFalse(SkyRouteMath.showsHeightKey(runs: [short], routeKm: routeKm))
        let long = SkyHeightRun(id: 1, band: .high, coords: [sfo, Coord(lat: 45, lon: -140)])
        XCTAssertTrue(SkyRouteMath.showsHeightKey(runs: [short, long], routeKm: routeKm))
        XCTAssertEqual(SkyRouteMath.trackKm([SkyHeightRun(id: 2, band: nil, coords: [sfo])]), 0)
    }

    func testFlownLineIsNamedOnlyOnceItCanBeSeen() {
        let start = SkyRouteSplit(flown: [sfo], remaining: [sfo, nrt], progress: 0.01, totalKm: 8_000, remainingKm: 7_950)
        XCTAssertFalse(SkyRouteMath.showsFlown(start))
        let later = SkyRouteSplit(flown: [sfo, lax], remaining: [lax, nrt], progress: 0.3, totalKm: 8_000, remainingKm: 5_600)
        XCTAssertTrue(SkyRouteMath.showsFlown(later))
        XCTAssertFalse(SkyRouteMath.showsFlown(SkyRouteSplit(flown: [], remaining: [], progress: 0, totalKm: 0, remainingKm: 0)))
    }
}
