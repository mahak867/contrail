import XCTest
@testable import Contrail

/// An adsb.fi /v3/lat/lon/dist answer in the ADSBexchange v2 format ("now" in milliseconds), trimmed: one airliner,
/// one aircraft on the ground, one with no position, a repeat of the first address and one with an old position.
private let areaAnswer = #"""
{"ac":[
{"hex":"a1c0d1","flight":"UAL1544 ","r":"N37502","t":"B38M","alt_baro":6000,"alt_geom":6200,"gs":240.5,"track":120.2,
 "lat":37.86,"lon":-122.30,"seen_pos":2.0,"seen":0.4},
{"hex":"~ab12ef","flight":"SWA2210","t":"B38M","alt_baro":"ground","gs":3,"lat":37.62,"lon":-122.38,"seen_pos":1.0},
{"hex":"a0c9e2","flight":"","t":"C172","alt_baro":2400,"seen":3.0},
{"hex":"A1C0D1","flight":"UAL1544","alt_baro":6000,"lat":37.86,"lon":-122.30,"seen_pos":2.0},
{"hex":"a4d5e6","flight":"DAL481","t":"A321","alt_baro":29000,"lat":37.70,"lon":-121.90,"seen_pos":4000}
],"msg":"No error","now":1766233200000,"total":5}
"""#

private func json(_ s: String) -> Any { try! JSONSerialization.jsonObject(with: Data(s.utf8)) }

private func airport(_ code: String, _ lat: Double, _ lon: Double) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "X", lat: lat, lon: lon, tz: "UTC")
}

private func flight(_ number: String, airline: String, dep: Date, hours: Double = 2, friend: String? = nil,
                    callsign: String? = nil) -> Flight {
    var f = Flight(number: number, airlineName: "Test", airlineIATA: airline,
                   departure: FlightEndpoint(airport: airport("LHR", 51.47, -0.4543), scheduled: dep),
                   arrival: FlightEndpoint(airport: airport("JFK", 40.6413, -73.7781), scheduled: dep.addingTimeInterval(hours * 3600)))
    f.friendName = friend
    f.callsign = callsign
    return f
}

private func plane(_ id: String, at c: Coord, ft: Double? = 10_000, ground: Bool = false, age: TimeInterval = 0,
                   now: Date, callsign: String? = nil) -> SkyPlane {
    SkyPlane(id: id, callsign: callsign, registration: nil, typeCode: nil, coordinate: c, altitudeFt: ft, trackDeg: 90,
             groundSpeedKt: 300, onGround: ground, reportedAt: now.addingTimeInterval(-age))
}

final class SkyGeometryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)
    private let here = Coord(lat: 37.7793, lon: -122.4193)

    // MARK: Geometry

    func testStraightOverheadIsNinetyDegreesUp() {
        XCTAssertEqual(SkyGeometry.elevationDeg(groundKm: 0, altitudeM: 3_048), 90, accuracy: 1e-9)
        XCTAssertEqual(SkyGeometry.slantKm(groundKm: 0, altitudeM: 3_048), 3.048, accuracy: 1e-6)
    }

    func testElevationNearbyMatchesFlatTriangleLessCurvature() {
        // 10 km away at 3,048 m: atan(3048 / 10000) is 16.95°, and the Earth's curve takes off about 0.05°.
        let e = SkyGeometry.elevationDeg(groundKm: 10, altitudeM: 3_048)
        XCTAssertEqual(e, 16.90, accuracy: 0.05)
        XCTAssertLessThan(e, GeoMath.deg(atan(3_048.0 / 10_000)))
        XCTAssertEqual(SkyGeometry.slantKm(groundKm: 10, altitudeM: 3_048), 10.45, accuracy: 0.02)
    }

    func testFarLowPlaneIsBelowTheHorizon() {
        // 200 km away at 1,000 ft drops about 3 km below a flat horizon.
        XCTAssertLessThan(SkyGeometry.elevationDeg(groundKm: 200, altitudeM: 305), 0)
        // Standing higher lowers what you see.
        XCTAssertLessThan(SkyGeometry.elevationDeg(groundKm: 10, altitudeM: 3_048, observerAltitudeM: 1_000),
                          SkyGeometry.elevationDeg(groundKm: 10, altitudeM: 3_048))
    }

    func testSightingBearingAndDistance() {
        let east = GeoMath.destination(from: here, bearingDeg: 90, distanceKm: 12)
        let s = SkyGeometry.sighting(of: plane("x", at: east, now: now), from: here)
        XCTAssertEqual(s.bearingDeg, 90, accuracy: 0.2)
        XCTAssertEqual(s.groundKm, 12, accuracy: 0.01)
        XCTAssertGreaterThan(s.elevationDeg, 0)
        XCTAssertGreaterThan(s.slantKm, s.groundKm)
    }

    func testOverheadKeepsFreshAirborneNearbyPlanesNearestFirst() {
        let near = plane("near", at: GeoMath.destination(from: here, bearingDeg: 10, distanceKm: 5), now: now)
        let mid = plane("mid", at: GeoMath.destination(from: here, bearingDeg: 200, distanceKm: 20), now: now)
        let edge = plane("edge", at: GeoMath.destination(from: here, bearingDeg: 300, distanceKm: 45), now: now)
        let far = plane("far", at: GeoMath.destination(from: here, bearingDeg: 300, distanceKm: 48), now: now)  // past 25 nm (46.3 km)
        let parked = plane("parked", at: here, ft: nil, ground: true, now: now)
        let stale = plane("stale", at: GeoMath.destination(from: here, bearingDeg: 90, distanceKm: 3), age: 120, now: now)
        let out = SkyGeometry.overhead([far, mid, stale, edge, parked, near], from: here, now: now)
        XCTAssertEqual(out.map(\.id), ["near", "mid", "edge"])
    }

    func testTieOnDistanceGoesToTheHigherPlaneThenTheAddress() {
        let c = GeoMath.destination(from: here, bearingDeg: 45, distanceKm: 8)
        let low = plane("b-low", at: c, ft: 3_000, now: now)
        let high = plane("c-high", at: c, ft: 30_000, now: now)
        let twin = plane("a-high", at: c, ft: 30_000, now: now)
        XCTAssertEqual(SkyGeometry.overhead([low, high, twin], from: here, now: now).map(\.id), ["a-high", "c-high", "b-low"])
    }

    func testRelativeBearingWrapsBothWays() {
        XCTAssertEqual(SkyGeometry.relativeBearing(10, heading: 350), 20, accuracy: 1e-9)
        XCTAssertEqual(SkyGeometry.relativeBearing(350, heading: 10), -20, accuracy: 1e-9)
        XCTAssertEqual(SkyGeometry.relativeBearing(180, heading: 0), 180, accuracy: 1e-9)
        XCTAssertEqual(SkyGeometry.relativeBearing(90, heading: 90), 0, accuracy: 1e-9)
    }

    func testChartPointPlacesZenithInTheMiddleAndFacingAtTheTop() {
        let top = SkyGeometry.chartPoint(bearingDeg: 0, elevationDeg: 90, heading: 0, radius: 100)
        XCTAssertEqual(top.x, 0, accuracy: 1e-9); XCTAssertEqual(top.y, 0, accuracy: 1e-9)
        // East on the horizon, north up: right edge.
        let east = SkyGeometry.chartPoint(bearingDeg: 90, elevationDeg: 0, heading: 0, radius: 100)
        XCTAssertEqual(east.x, 100, accuracy: 1e-9); XCTAssertEqual(east.y, 0, accuracy: 1e-9)
        // Facing east, the same plane is at the top.
        let ahead = SkyGeometry.chartPoint(bearingDeg: 90, elevationDeg: 0, heading: 90, radius: 100)
        XCTAssertEqual(ahead.x, 0, accuracy: 1e-9); XCTAssertEqual(ahead.y, -100, accuracy: 1e-9)
        // 45° up is halfway in; below the horizon stays on the rim.
        let half = SkyGeometry.chartPoint(bearingDeg: 180, elevationDeg: 45, heading: 0, radius: 100)
        XCTAssertEqual(half.y, 50, accuracy: 1e-9)
        let under = SkyGeometry.chartPoint(bearingDeg: 270, elevationDeg: -3, heading: 0, radius: 100)
        XCTAssertEqual(under.x, -100, accuracy: 1e-9)
    }

    func testAheadPicksTheClosestToWhereYouFace() {
        func at(_ b: Double, _ km: Double, _ id: String) -> SkySighting {
            SkyGeometry.sighting(of: plane(id, at: GeoMath.destination(from: here, bearingDeg: b, distanceKm: km), now: now), from: here)
        }
        let list = [at(15, 5, "right"), at(352, 9, "left"), at(120, 3, "side")]
        XCTAssertEqual(SkyGeometry.ahead(list, heading: 0)?.id, "left")
        XCTAssertEqual(SkyGeometry.ahead(list, heading: 12)?.id, "right")
        XCTAssertNil(SkyGeometry.ahead(list, heading: 220))
    }

    func testCompassPoints() {
        XCTAssertEqual(SkyGeometry.compassPoint(0), 0)
        XCTAssertEqual(SkyGeometry.compassPoint(22), 0)
        XCTAssertEqual(SkyGeometry.compassPoint(23), 1)
        XCTAssertEqual(SkyGeometry.compassPoint(180), 4)
        XCTAssertEqual(SkyGeometry.compassPoint(300), 7)
        XCTAssertEqual(SkyGeometry.compassPoint(350), 0)
        XCTAssertEqual(SkyGeometry.compassPoint(-90), 6)
        XCTAssertEqual(SkyGeometry.compassPoint(720), 0)
    }

    // MARK: Parsing and the request

    func testReadsAnAreaAnswer() throws {
        let planes = SkyParser.planes(from: json(areaAnswer), received: .distantPast)
        // No position, a repeat of an address and an hour-old position are dropped; the parked one is kept as on the ground.
        XCTAssertEqual(planes.map(\.id), ["a1c0d1", "ab12ef"])
        let ual = planes[0]
        XCTAssertEqual(ual.callsign, "UAL1544")
        XCTAssertEqual(ual.registration, "N37502")
        XCTAssertEqual(ual.typeCode, "B38M")
        XCTAssertEqual(try XCTUnwrap(ual.altitudeFt), 6_200)   // geometric when sent
        XCTAssertEqual(try XCTUnwrap(ual.trackDeg), 120.2, accuracy: 1e-9)
        XCTAssertFalse(ual.onGround)
        XCTAssertEqual(ual.reportedAt.timeIntervalSince1970, 1_766_233_200 - 2, accuracy: 0.001)
        XCTAssertTrue(planes[1].onGround)
        XCTAssertNil(planes[1].altitudeFt)
    }

    func testEmptyOrOddAnswersGiveNoPlanes() {
        XCTAssertTrue(SkyParser.planes(from: json(#"{"ac":[],"now":1766233200000}"#), received: now).isEmpty)
        XCTAssertTrue(SkyParser.planes(from: json(#"[1,2]"#), received: now).isEmpty)
    }

    func testAreaURL() {
        XCTAssertEqual(SkyTraffic.url(center: Coord(lat: 37.77934, lon: -122.41934), radiusNm: 25)?.absoluteString,
                       "https://opendata.adsb.fi/api/v3/lat/37.7793/lon/-122.4193/dist/25")
        XCTAssertEqual(SkyTraffic.url(center: here, radiusNm: 900)?.absoluteString.hasSuffix("/dist/250"), true)
        XCTAssertNil(SkyTraffic.url(center: Coord(lat: 95, lon: 0), radiusNm: 25))
    }

    // MARK: Where it's going

    func testNormalizeDropsSpacesAndLeadingZeros() {
        XCTAssertEqual(SkyRoutes.normalize("baw012 "), "BAW12")
        XCTAssertEqual(SkyRoutes.normalize("BAW 8RK"), "BAW8RK")
        XCTAssertEqual(SkyRoutes.normalize("N172SF"), "N172SF")
        XCTAssertEqual(SkyRoutes.normalize("DLH400"), "DLH400")
    }

    func testCallsignMatchesAKnownFlightInItsWindow() throws {
        let mine = flight("BA 12", airline: "BA", dep: now.addingTimeInterval(-3_600))
        let r = try XCTUnwrap(SkyRoutes.route(callsign: "BAW012", flights: [mine], now: now))
        XCTAssertEqual(r.from, "LHR")
        XCTAssertEqual(r.to, "JFK")
        XCTAssertEqual(r.flightNumber, "BA 12")
        XCTAssertTrue(r.isYours)
        // The IATA form matches too; another number doesn't.
        XCTAssertNotNil(SkyRoutes.route(callsign: "BA12", flights: [mine], now: now))
        XCTAssertNil(SkyRoutes.route(callsign: "BAW120", flights: [mine], now: now))
        // Long after landing it is somebody else.
        XCTAssertNil(SkyRoutes.route(callsign: "BAW12", flights: [mine], now: now.addingTimeInterval(5 * 3_600)))
        XCTAssertNil(SkyRoutes.route(callsign: nil, flights: [mine], now: now))
    }

    func testOwnFlightBeatsAFriendsAndAnAlphanumericCallsignMatches() throws {
        let friends = flight("BA 12", airline: "BA", dep: now.addingTimeInterval(-1_800), friend: "Sam")
        let mine = flight("BA 12", airline: "BA", dep: now.addingTimeInterval(-3_600))
        XCTAssertTrue(try XCTUnwrap(SkyRoutes.route(callsign: "BAW12", flights: [friends, mine], now: now)).isYours)
        XCTAssertEqual(SkyRoutes.route(callsign: "BAW12", flights: [friends], now: now)?.friendName, "Sam")
        let alpha = flight("BA 286", airline: "BA", dep: now.addingTimeInterval(-600), callsign: "BAW8RK")
        XCTAssertEqual(SkyRoutes.route(callsign: "BAW8RK", flights: [alpha], now: now)?.flightNumber, "BA 286")
    }

    func testAirlineNameFromTheCallsignPrefix() {
        XCTAssertEqual(SkyRoutes.airlineName(callsign: "BAW12"), "British Airways")
        XCTAssertNil(SkyRoutes.airlineName(callsign: "N172SF"))
        XCTAssertNil(SkyRoutes.airlineName(callsign: "ZZZ1"))
        XCTAssertNil(SkyRoutes.airlineName(callsign: nil))
    }

    func testSampleShowsSeveralPlanesWithOneOfYourFlights() {
        let s = SkySample.sightings(now: now)
        XCTAssertGreaterThanOrEqual(s.count, 5)
        XCTAssertEqual(s.filter { $0.route != nil }.count, 1)
        XCTAssertEqual(s, SkyGeometry.sorted(s))
        XCTAssertNotNil(SkyGeometry.ahead(s, heading: SkySample.heading))
    }

    func testRingLabelMovesAwayFromPlanes() {
        // Nothing in the way: the first spot, just right of the top.
        let free = SkyGeometry.ringLabelPoint(ringRadius: 100, markers: [])!
        XCTAssertEqual(free.x, 100 * sin(20 * .pi / 180), accuracy: 0.01)
        // A plane sitting on that spot pushes the label on round the ring, clear of it and its callsign.
        let blocked = SkyGeometry.ringLabelPoint(ringRadius: 100, markers: [free])!
        XCTAssertGreaterThanOrEqual(hypot(blocked.x - free.x, blocked.y - free.y), 30)
        XCTAssertGreaterThanOrEqual(hypot(blocked.x - free.x, blocked.y - free.y - 22), 30)
        // Planes all round the ring: no label at all.
        let ring = stride(from: 0.0, to: 360, by: 10).map { d -> SkyPoint in
            let a = d * .pi / 180
            return SkyPoint(x: 100 * sin(a), y: -100 * cos(a))
        }
        XCTAssertNil(SkyGeometry.ringLabelPoint(ringRadius: 100, markers: ring))
    }
}
