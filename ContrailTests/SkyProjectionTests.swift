import XCTest
@testable import Contrail

/// Phone held upright in portrait, back camera facing true north.
private let uprightNorth = SkyDeviceAxes(x: SkyVector(x: 0, y: -1, z: 0), y: SkyVector(x: 0, y: 0, z: 1),
                                         z: SkyVector(x: -1, y: 0, z: 0))
/// Phone held in landscape with its top to the right, back camera facing true north.
private let landscapeNorth = SkyDeviceAxes(x: SkyVector(x: 0, y: 0, z: -1), y: SkyVector(x: 0, y: -1, z: 0),
                                           z: SkyVector(x: -1, y: 0, z: 0))

private func matrix(rows a: SkyDeviceAxes) -> SkyMatrix {
    SkyMatrix(m11: a.x.x, m12: a.x.y, m13: a.x.z, m21: a.y.x, m22: a.y.y, m23: a.y.z, m31: a.z.x, m32: a.z.y, m33: a.z.z)
}

private func transposed(_ m: SkyMatrix) -> SkyMatrix {
    SkyMatrix(m11: m.m11, m12: m.m21, m13: m.m31, m21: m.m12, m22: m.m22, m23: m.m32, m31: m.m13, m32: m.m23, m33: m.m33)
}

final class SkyProjectionTests: XCTestCase {
    private let square = (horizontal: 0.5, vertical: 0.5)

    private func assertVector(_ v: SkyVector, _ x: Double, _ y: Double, _ z: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(v.x, x, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(v.y, y, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(v.z, z, accuracy: 1e-9, file: file, line: line)
    }

    func testDirectionsInTheNorthWestUpFrame() {
        assertVector(SkyProjection.direction(bearingDeg: 0, elevationDeg: 0), 1, 0, 0)
        assertVector(SkyProjection.direction(bearingDeg: 90, elevationDeg: 0), 0, -1, 0)
        assertVector(SkyProjection.direction(bearingDeg: 270, elevationDeg: 0), 0, 1, 0)
        assertVector(SkyProjection.direction(bearingDeg: 123, elevationDeg: 90), 0, 0, 1)
        XCTAssertEqual(SkyProjection.direction(bearingDeg: 37, elevationDeg: 21).length, 1, accuracy: 1e-9)
    }

    func testPlaneStraightAheadIsInTheMiddle() {
        let p = SkyProjection.place(bearingDeg: 0, elevationDeg: 0, axes: uprightNorth, rotation: .portrait,
                                    tangents: square, width: 400, height: 800)
        XCTAssertTrue(p.onScreen)
        XCTAssertFalse(p.behind)
        XCTAssertEqual(p.x, 200, accuracy: 1e-6)
        XCTAssertEqual(p.y, 400, accuracy: 1e-6)
    }

    func testRightAndUpLandWhereThePinholeSays() {
        // tan(bearing) = 0.25 is half of the half-width tangent, so a quarter of the width right of the middle.
        let b = atan(0.25) * 180 / .pi
        let right = SkyProjection.place(bearingDeg: b, elevationDeg: 0, axes: uprightNorth, rotation: .portrait,
                                        tangents: square, width: 400, height: 400)
        XCTAssertTrue(right.onScreen)
        XCTAssertEqual(right.x, 300, accuracy: 1e-6)
        XCTAssertEqual(right.y, 200, accuracy: 1e-6)
        let up = SkyProjection.place(bearingDeg: 0, elevationDeg: b, axes: uprightNorth, rotation: .portrait,
                                     tangents: square, width: 400, height: 400)
        XCTAssertEqual(up.x, 200, accuracy: 1e-6)
        XCTAssertEqual(up.y, 100, accuracy: 1e-6)
        // West of north is to the left.
        let left = SkyProjection.place(bearingDeg: 360 - b, elevationDeg: 0, axes: uprightNorth, rotation: .portrait,
                                       tangents: square, width: 400, height: 400)
        XCTAssertEqual(left.x, 100, accuracy: 1e-6)
    }

    func testOffToTheSideSitsOnTheEdgeWithAnArrow() {
        let p = SkyProjection.place(bearingDeg: 60, elevationDeg: 0, axes: uprightNorth, rotation: .portrait,
                                    tangents: square, width: 400, height: 800, inset: 28)
        XCTAssertFalse(p.onScreen)
        XCTAssertFalse(p.behind)
        XCTAssertEqual(p.x, 372, accuracy: 1e-6)
        XCTAssertEqual(p.y, 400, accuracy: 1e-6)
        XCTAssertEqual(p.angle, 0, accuracy: 1e-6)
        let above = SkyProjection.place(bearingDeg: 0, elevationDeg: 80, axes: uprightNorth, rotation: .portrait,
                                        tangents: square, width: 400, height: 800, inset: 28)
        XCTAssertFalse(above.onScreen)
        XCTAssertEqual(above.y, 28, accuracy: 1e-6)
        XCTAssertEqual(above.angle, -.pi / 2, accuracy: 1e-6)
    }

    func testBehindPointsTheWayToTurn() {
        let p = SkyProjection.place(bearingDeg: 150, elevationDeg: 0, axes: uprightNorth, rotation: .portrait,
                                    tangents: square, width: 400, height: 800)
        XCTAssertTrue(p.behind)
        XCTAssertFalse(p.onScreen)
        XCTAssertGreaterThan(p.x, 200)
        XCTAssertEqual(p.angle, 0, accuracy: 1e-6)
        let leftBehind = SkyProjection.place(bearingDeg: 210, elevationDeg: 0, axes: uprightNorth, rotation: .portrait,
                                             tangents: square, width: 400, height: 800)
        XCTAssertLessThan(leftBehind.x, 200)
        // Straight behind: turn right.
        let back = SkyProjection.place(bearingDeg: 180, elevationDeg: 0, axes: uprightNorth, rotation: .portrait,
                                       tangents: square, width: 400, height: 800)
        XCTAssertTrue(back.behind)
        XCTAssertEqual(back.angle, 0, accuracy: 1e-6)
    }

    func testLandscapeUsesTheTurnedScreen() {
        let b = atan(0.25) * 180 / .pi
        let right = SkyProjection.place(bearingDeg: b, elevationDeg: 0, axes: landscapeNorth, rotation: .landscapeLeft,
                                        tangents: square, width: 800, height: 400)
        XCTAssertTrue(right.onScreen)
        XCTAssertEqual(right.x, 600, accuracy: 1e-6)
        XCTAssertEqual(right.y, 200, accuracy: 1e-6)
        let up = SkyProjection.place(bearingDeg: 0, elevationDeg: b, axes: landscapeNorth, rotation: .landscapeLeft,
                                     tangents: square, width: 800, height: 400)
        XCTAssertEqual(up.x, 400, accuracy: 1e-6)
        XCTAssertEqual(up.y, 100, accuracy: 1e-6)
        // The other landscape is the same picture turned half round.
        let s = SkyProjection.screenAxes(landscapeNorth, rotation: .landscapeRight)
        assertVector(s.right, 0, 1, 0)
        assertVector(s.up, 0, 0, -1)
        let u = SkyProjection.screenAxes(uprightNorth, rotation: .upsideDown)
        assertVector(u.up, 0, 0, -1)
    }

    func testGravitySettlesHowToReadTheMatrix() {
        let m = matrix(rows: uprightNorth)
        let down = SkyVector(x: 0, y: -1, z: 0)  // upright: gravity runs down the phone
        XCTAssertEqual(SkyProjection.rowsAreAxes(m, gravity: down), true)
        XCTAssertEqual(SkyProjection.rowsAreAxes(transposed(m), gravity: down), false)
        // Lying flat the two readings only differ in the turn about the vertical: undecided.
        XCTAssertNil(SkyProjection.rowsAreAxes(matrix(rows: .flatNorth), gravity: SkyVector(x: 0, y: 0, z: -1)))

        let a = SkyProjection.axes(m, rowsAreAxes: true)
        XCTAssertEqual(a, uprightNorth)
        XCTAssertEqual(SkyProjection.axes(transposed(m), rowsAreAxes: false), uprightNorth)
        XCTAssertEqual(SkyProjection.axes(.identity, rowsAreAxes: true).z, SkyVector(x: 0, y: 0, z: 1))
    }

    func testViewTangentsCropTheLongerWay() {
        let tLong = tan(35 * Double.pi / 180)
        let portrait = SkyProjection.viewTangents(longSideFieldOfViewDeg: 70, sensorAspect: 16.0 / 9.0, width: 390, height: 844)
        XCTAssertEqual(portrait.vertical, tLong, accuracy: 1e-9)
        XCTAssertEqual(portrait.horizontal, tLong * 390 / 844, accuracy: 1e-9)
        let landscape = SkyProjection.viewTangents(longSideFieldOfViewDeg: 70, sensorAspect: 16.0 / 9.0, width: 844, height: 390)
        XCTAssertEqual(landscape.horizontal, portrait.vertical, accuracy: 1e-9)
        XCTAssertEqual(landscape.vertical, portrait.horizontal, accuracy: 1e-9)
        // A square view shows the camera's short side both ways.
        let sq = SkyProjection.viewTangents(longSideFieldOfViewDeg: 70, sensorAspect: 16.0 / 9.0, width: 400, height: 400)
        XCTAssertEqual(sq.horizontal, tLong * 9 / 16, accuracy: 1e-9)
        XCTAssertEqual(sq.vertical, sq.horizontal, accuracy: 1e-9)
    }

    func testBlendEasesBetweenAttitudes() {
        XCTAssertEqual(SkyProjection.blend(uprightNorth, .flatNorth, t: 0), uprightNorth)
        let end = SkyProjection.blend(uprightNorth, .flatNorth, t: 1)
        assertVector(end.z, 0, 0, 1)
        let mid = SkyProjection.blend(uprightNorth, .flatNorth, t: 0.5)
        XCTAssertEqual(mid.z.length, 1, accuracy: 1e-9)
        XCTAssertGreaterThan(mid.z.z, 0)
        XCTAssertLessThan(mid.z.x, 0)
    }

    func testEdgeAlongAnAxis() {
        let down = SkyProjection.edge(dx: 0, dy: 5, width: 400, height: 800, inset: 20, behind: false)
        XCTAssertEqual(down.x, 200, accuracy: 1e-9)
        XCTAssertEqual(down.y, 780, accuracy: 1e-9)
        XCTAssertEqual(down.angle, .pi / 2, accuracy: 1e-9)
        let corner = SkyProjection.edge(dx: 1, dy: 1, width: 400, height: 400, inset: 0, behind: true)
        XCTAssertEqual(corner.x, 400, accuracy: 1e-9)
        XCTAssertEqual(corner.y, 400, accuracy: 1e-9)
        XCTAssertTrue(corner.behind)
    }
}

final class SkyPlaneInfoTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)

    private func airportRef(_ code: String, _ lat: Double, _ lon: Double) -> AirportRef {
        AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "X", lat: lat, lon: lon, tz: "UTC")
    }

    private func makeFlight(_ number: String, from: String = "SFO", to: String = "NRT", dep: Date, callsign: String? = nil,
                            friend: String? = nil) -> Flight {
        var f = Flight(number: number, airlineName: "Test", airlineIATA: "ZZ",
                       departure: FlightEndpoint(airport: airportRef(from, 37.62, -122.38), scheduled: dep),
                       arrival: FlightEndpoint(airport: airportRef(to, 35.77, 140.39), scheduled: dep.addingTimeInterval(10 * 3_600)))
        f.callsign = callsign
        f.friendName = friend
        return f
    }

    private func plane(callsign: String?, track: Double? = 90, speed: Double? = 300, rate: Double? = nil) -> SkyPlane {
        SkyPlane(id: "a1b2c3", callsign: callsign, registration: nil, typeCode: nil, coordinate: Coord(lat: 37.8, lon: -122.5),
                 altitudeFt: 11_000, trackDeg: track, groundSpeedKt: speed, onGround: false, reportedAt: now,
                 verticalRateFpm: rate)
    }

    func testTrend() {
        XCTAssertNil(SkyPlaneInfo.trend(verticalRateFpm: nil))
        XCTAssertEqual(SkyPlaneInfo.trend(verticalRateFpm: 1_500), .climbing)
        XCTAssertEqual(SkyPlaneInfo.trend(verticalRateFpm: -900), .descending)
        XCTAssertEqual(SkyPlaneInfo.trend(verticalRateFpm: 120), .level)
        XCTAssertEqual(SkyPlaneInfo.trend(verticalRateFpm: -300), .level)
    }

    func testHeadingLineRunsAlongTheTrack() throws {
        let line = try XCTUnwrap(SkyPlaneInfo.headingLine(plane(callsign: nil)))
        XCTAssertEqual(line.count, 2)
        XCTAssertEqual(GeoMath.distanceKm(line[0], line[1]), 300 * 1.852 * 5 / 60, accuracy: 0.2)
        XCTAssertEqual(GeoMath.bearing(line[0], line[1]), 90, accuracy: 0.5)
        let slow = try XCTUnwrap(SkyPlaneInfo.headingLine(plane(callsign: nil, speed: nil)))
        XCTAssertEqual(GeoMath.distanceKm(slow[0], slow[1]), SkyPlaneInfo.defaultHeadingKm, accuracy: 0.1)
        XCTAssertNil(SkyPlaneInfo.headingLine(plane(callsign: nil, track: nil)))
    }

    func testFlightMatchesTheSameOneAsTheRoute() {
        let mine = makeFlight("ZZ 12", dep: now.addingTimeInterval(-1_800), callsign: "TST12")
        let friends = makeFlight("ZZ 12", dep: now.addingTimeInterval(-1_800), callsign: "TST12", friend: "Sam")
        let later = makeFlight("ZZ 99", dep: now.addingTimeInterval(86_400), callsign: "TST99")
        let flights = [friends, mine, later]
        let s = SkyGeometry.sighting(of: plane(callsign: "TST012"), from: SkySample.observer)
        let hit = SkyPlaneInfo.flight(for: s, flights: flights, now: now)
        XCTAssertEqual(hit?.id, mine.id)
        XCTAssertEqual(SkyRoutes.route(callsign: "TST012", flights: flights, now: now)?.flightNumber, hit?.number)
        // A flight a day away isn't in the air now.
        let notYet = SkyGeometry.sighting(of: plane(callsign: "TST99"), from: SkySample.observer)
        XCTAssertNil(SkyPlaneInfo.flight(for: notYet, flights: flights, now: now))
        XCTAssertNil(SkyPlaneInfo.flight(for: SkyGeometry.sighting(of: plane(callsign: nil), from: SkySample.observer),
                                         flights: flights, now: now))
    }

    func testFlightFromACarriedRouteNeedsTheSameAirports() {
        var s = SkyGeometry.sighting(of: plane(callsign: "VLA12"), from: SkySample.observer)
        s.route = SkyRoute(from: "SFO", to: "NRT", flightNumber: "VL 12", friendName: nil)
        let right = makeFlight("VL 12", dep: now.addingTimeInterval(-86_400 * 3))
        let wrong = makeFlight("VL 12", from: "LHR", to: "JFK", dep: now)
        XCTAssertEqual(SkyPlaneInfo.flight(for: s, flights: [wrong, right], now: now)?.id, right.id)
        XCTAssertNil(SkyPlaneInfo.flight(for: s, flights: [wrong], now: now))
    }

    func testRegionFitsEveryPoint() throws {
        let r = try XCTUnwrap(SkyPlaneInfo.region(fitting: [Coord(lat: 37.0, lon: -122.0), Coord(lat: 38.0, lon: -121.0)]))
        XCTAssertEqual(r.center.lat, 37.5, accuracy: 1e-9)
        XCTAssertEqual(r.center.lon, -121.5, accuracy: 1e-9)
        XCTAssertEqual(r.latSpan, 1.5, accuracy: 1e-9)
        XCTAssertEqual(r.lonSpan, 1.5, accuracy: 1e-9)
        let one = try XCTUnwrap(SkyPlaneInfo.region(fitting: [Coord(lat: 10, lon: 20)]))
        XCTAssertEqual(one.latSpan, 0.06, accuracy: 1e-9)
        XCTAssertNil(SkyPlaneInfo.region(fitting: []))
    }

    func testGroundSpeedUnits() {
        XCTAssertEqual(SkyPlaneInfo.groundSpeed(knots: 100, miles: false).value, 185.2, accuracy: 1e-6)
        XCTAssertEqual(SkyPlaneInfo.groundSpeed(knots: 100, miles: true).value, 115.0779, accuracy: 1e-3)
        XCTAssertTrue(SkyPlaneInfo.groundSpeed(knots: 100, miles: true).isMiles)
    }

    func testParserReadsTheVerticalRate() throws {
        let answer = #"{"ac":[{"hex":"a1c0d1","flight":"UAL1544","alt_baro":6000,"baro_rate":-832,"lat":37.86,"lon":-122.30,"seen_pos":1},{"hex":"a1c0d2","flight":"UAL1","alt_baro":9000,"geom_rate":640,"lat":37.8,"lon":-122.3,"seen_pos":1}],"now":1766233200000}"#
        let j = try JSONSerialization.jsonObject(with: Data(answer.utf8))
        let planes = SkyParser.planes(from: j, received: now)
        XCTAssertEqual(planes.first { $0.id == "a1c0d1" }?.verticalRateFpm, -832)
        XCTAssertEqual(planes.first { $0.id == "a1c0d2" }?.verticalRateFpm, 640)
    }

    func testSampleFlightMatchesTheFirstSamplePlane() {
        let s = SkySample.sightings(now: now)
        let first = s.first { $0.plane.callsign == "VLA12" }
        XCTAssertNotNil(first)
        if let first {
            XCTAssertNotNil(SkyPlaneInfo.flight(for: first, flights: SkyDetailSample.flights(now: now), now: now))
            XCTAssertEqual(SkyPlaneInfo.trend(verticalRateFpm: first.plane.verticalRateFpm), .climbing)
        }
    }
}
