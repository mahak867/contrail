import XCTest
@testable import Contrail

final class SkyMotionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)
    private let here = Coord(lat: 37.7793, lon: -122.4193)

    private func plane(_ id: String = "a1b2c3", at c: Coord, ft: Double? = 10_000, track: Double? = 90,
                       gs: Double? = 360, vr: Double? = nil, ground: Bool = false, age: TimeInterval = 0,
                       callsign: String? = nil) -> SkyPlane {
        SkyPlane(id: id, callsign: callsign, registration: nil, typeCode: nil, coordinate: c, altitudeFt: ft,
                 trackDeg: track, groundSpeedKt: gs, onGround: ground, reportedAt: now.addingTimeInterval(-age),
                 verticalRateFpm: vr)
    }

    /// A point `km` from here on `bearing`.
    private func at(_ bearing: Double, _ km: Double, from c: Coord? = nil) -> Coord {
        GeoMath.destination(from: c ?? here, bearingDeg: bearing, distanceKm: km)
    }

    // MARK: Dead reckoning

    func testProjectMovesAlongTrackAtGroundSpeedAndClimbs() {
        // 360 kt is 0.1852 km a second: ten seconds is 1.852 km, due east. 1,200 ft/min is 200 ft in ten seconds.
        let p = plane(at: here, vr: 1_200, age: 10)
        let q = SkyMotion.project(p, to: now)
        XCTAssertEqual(GeoMath.distanceKm(here, q.coordinate), 1.852, accuracy: 0.005)
        XCTAssertEqual(GeoMath.bearing(here, q.coordinate), 90, accuracy: 0.5)
        XCTAssertEqual(q.altitudeFt ?? 0, 10_200, accuracy: 0.01)
        XCTAssertEqual(q.reportedAt, p.reportedAt, "the report time stays, so the age check still sees the real fix")
    }

    func testProjectStopsAfterTheExtrapolationLimit() {
        let q = SkyMotion.project(plane(at: here, age: 120), to: now)
        XCTAssertEqual(GeoMath.distanceKm(here, q.coordinate), 0.1852 * SkyMotion.maxExtrapolation, accuracy: 0.01)
    }

    func testProjectLeavesPlanesWithoutMotionWhereTheyWere() {
        XCTAssertEqual(SkyMotion.project(plane(at: here, gs: nil, age: 10), to: now).coordinate, here)
        XCTAssertEqual(SkyMotion.project(plane(at: here, track: nil, age: 10), to: now).coordinate, here)
        XCTAssertEqual(SkyMotion.project(plane(at: here, ft: nil, ground: true, age: 10), to: now).coordinate, here)
        // Asked for a time before the report: nothing moves.
        let p = plane(at: here, vr: 2_000)
        XCTAssertEqual(SkyMotion.project(p, to: now.addingTimeInterval(-5)), p)
    }

    func testDescentNeverGoesBelowTheGround() {
        let q = SkyMotion.project(plane(at: here, ft: 100, vr: -3_000, age: 10), to: now)
        XCTAssertEqual(q.altitudeFt, 0)
    }

    // MARK: Bands and trends

    func testAltitudeBands() {
        XCTAssertNil(SkyAltitudeBand.of(nil))
        XCTAssertEqual(SkyAltitudeBand.of(0), .low)
        XCTAssertEqual(SkyAltitudeBand.of(9_999), .low)
        XCTAssertEqual(SkyAltitudeBand.of(10_000), .mid)
        XCTAssertEqual(SkyAltitudeBand.of(24_999), .mid)
        XCTAssertEqual(SkyAltitudeBand.of(25_000), .high)
        XCTAssertEqual(SkyAltitudeBand.of(41_000), .high)
        XCTAssertEqual(SkyAltitudeBand.allCases.count, 3)
    }

    func testTrendFromVerticalRate() {
        XCTAssertNil(SkyTrend.of(nil))
        XCTAssertNil(SkyTrend.of(0))
        XCTAssertNil(SkyTrend.of(299))
        XCTAssertNil(SkyTrend.of(-299))
        XCTAssertNil(SkyTrend.of(.nan))
        XCTAssertEqual(SkyTrend.of(300), .climbing)
        XCTAssertEqual(SkyTrend.of(2_400), .climbing)
        XCTAssertEqual(SkyTrend.of(-300), .descending)
    }

    // MARK: Overhead heads-up

    func testPlaneHeadingStraightAtYouPassesOverheadInAbout24Seconds() throws {
        // 3 km west, flying east at 240 kt (0.1235 km a second): over you in about 24 s, nearly straight up.
        let p = plane(at: at(270, 3), ft: 5_000, gs: 240)
        let pass = try XCTUnwrap(SkyMotion.pass(of: p, observer: here, now: now))
        XCTAssertEqual(pass.inSeconds, 24, accuracy: 1)
        XCTAssertLessThan(pass.groundKm, 0.1)
        XCTAssertGreaterThan(pass.elevationDeg, 80)
        XCTAssertEqual(pass.id, p.id)
    }

    func testPassNeedsToComeCloseHighAndSoon() {
        // Flying away: never closer than now (3 km).
        XCTAssertNil(SkyMotion.pass(of: plane(at: at(270, 3), track: 270, gs: 240), observer: here, now: now))
        // Passing 2.5 km to the side: too far along the ground.
        let wide = at(270, 3, from: at(0, 2.5))
        XCTAssertNil(SkyMotion.pass(of: plane(at: wide, ft: 10_000, gs: 240), observer: here, now: now))
        // 1.5 km to the side but at 1,000 ft: only about 11° up.
        let side = at(270, 3, from: at(0, 1.5))
        XCTAssertNil(SkyMotion.pass(of: plane(at: side, ft: 1_000, gs: 240), observer: here, now: now))
        // The same line at 10,000 ft is about 64° up: that counts.
        let high = SkyMotion.pass(of: plane(at: side, ft: 10_000, gs: 240), observer: here, now: now)
        XCTAssertEqual(high?.groundKm ?? 0, 1.5, accuracy: 0.05)
        XCTAssertGreaterThan(high?.elevationDeg ?? 0, 60)
        // 10 km out at 240 kt is about 81 s away: past the one-minute look-ahead.
        XCTAssertNil(SkyMotion.pass(of: plane(at: at(270, 10), ft: 5_000, gs: 240), observer: here, now: now))
        // On the ground, or with an old position: no heads-up.
        XCTAssertNil(SkyMotion.pass(of: plane(at: at(270, 1), ft: nil, ground: true), observer: here, now: now))
        XCTAssertNil(SkyMotion.pass(of: plane(at: at(270, 1), age: 90), observer: here, now: now))
    }

    func testAPlaneAlreadyOverheadPassesNow() throws {
        let pass = try XCTUnwrap(SkyMotion.pass(of: plane(at: here, ft: 8_000, gs: 0), observer: here, now: now))
        XCTAssertEqual(pass.inSeconds, 0)
        XCTAssertEqual(pass.elevationDeg, 90, accuracy: 0.01)
    }

    func testNextHeadsUpIsTheSoonestNotYetAnnounced() {
        let soon = plane("aaa111", at: at(270, 2), ft: 5_000, gs: 240)     // about 16 s
        let later = plane("bbb222", at: at(180, 5), ft: 9_000, track: 0, gs: 300)  // about 32 s
        let away = plane("ccc333", at: at(90, 4), ft: 9_000, track: 90, gs: 300)
        let all = [later, away, soon]
        XCTAssertEqual(SkyMotion.nextHeadsUp(all, observer: here, now: now, announced: [])?.planeID, "aaa111")
        XCTAssertEqual(SkyMotion.nextHeadsUp(all, observer: here, now: now, announced: ["aaa111"])?.planeID, "bbb222")
        XCTAssertNil(SkyMotion.nextHeadsUp(all, observer: here, now: now, announced: ["aaa111", "bbb222"]))
    }

    // MARK: Trails

    func testTrailsKeepEachReportOnceInOrderForTwoMinutes() {
        var t = SkyTrails()
        let a = plane("aaa111", at: here, age: 0)
        t.record([plane("aaa111", at: at(270, 1), age: 130)], now: now.addingTimeInterval(-130))
        t.record([plane("aaa111", at: at(270, 0.5), age: 60)], now: now.addingTimeInterval(-60))
        t.record([a, plane("bbb222", at: here, ft: nil, ground: true)], now: now)
        t.record([a], now: now)  // the same report again: not added twice
        let trail = t.trail(for: "aaa111", now: now)
        XCTAssertEqual(trail.count, 2, "the 130 s old point is past the window")
        XCTAssertEqual(trail.map(\.at), [now.addingTimeInterval(-60), now])
        XCTAssertTrue(t.trail(for: "bbb222", now: now).isEmpty, "planes on the ground leave no trail")
        // Three minutes on, everything has aged out and the plane is dropped.
        t.prune(now: now.addingTimeInterval(180))
        XCTAssertTrue(t.points.isEmpty)
    }

    func testOlderReportArrivingLateIsIgnored() {
        var t = SkyTrails()
        t.record([plane(at: here, age: 0)], now: now)
        t.record([plane(at: at(90, 1), age: 20)], now: now)
        XCTAssertEqual(t.trail(for: "a1b2c3", now: now).count, 1)
    }

    func testChartPathEndsAtThePlaneAndFadesTowardTheOldEnd() {
        let trail = [SkyTrailPoint(coordinate: at(270, 5), altitudeFt: 10_000, at: now.addingTimeInterval(-20)),
                     SkyTrailPoint(coordinate: at(270, 3), altitudeFt: 10_000, at: now.addingTimeInterval(-10))]
        let current = SkyPoint(x: 1, y: 2)
        let path = SkyTrails.chartPath(trail, current: current, observer: here, heading: 0, radius: 100)
        XCTAssertEqual(path.count, 3)
        XCTAssertEqual(path.last, current)
        // West of you with north up: left of centre, and the farther point sits nearer the rim.
        XCTAssertLessThan(path[0].x, path[1].x)
        XCTAssertLessThan(path[1].x, 0)
        XCTAssertEqual(path[0].y, 0, accuracy: 0.5)

        let a = (0..<5).map { SkyTrails.opacity(segment: $0, of: 5) }
        XCTAssertEqual(a, a.sorted())
        XCTAssertTrue(a.allSatisfy { $0 > 0 && $0 <= 0.6 + 1e-9 })
        XCTAssertEqual(SkyTrails.opacity(segment: 0, of: 0), 0)
    }

    // MARK: Refresh

    func testRefreshEveryFiveSecondsBackingOffToAMinute() {
        XCTAssertEqual(SkyTraffic.liveRefreshSeconds, 5)
        XCTAssertEqual(SkyTraffic.nextDelay(failures: 0), 5)
        XCTAssertEqual(SkyTraffic.nextDelay(failures: 1), 10)
        XCTAssertEqual(SkyTraffic.nextDelay(failures: 2), 20)
        XCTAssertEqual(SkyTraffic.nextDelay(failures: 3), 40)
        XCTAssertEqual(SkyTraffic.nextDelay(failures: 4), 60)
        XCTAssertEqual(SkyTraffic.nextDelay(failures: 50), 60)
    }

    func testParserReadsTheVerticalRate() {
        let s = #"""
        {"ac":[
        {"hex":"abc123","flight":"SKW1","alt_baro":5000,"baro_rate":-832,"geom_rate":-800,"lat":37.8,"lon":-122.4,"seen_pos":1},
        {"hex":"abc124","flight":"SKW2","alt_baro":9000,"geom_rate":640,"lat":37.7,"lon":-122.3,"seen_pos":1},
        {"hex":"abc125","flight":"SKW3","alt_baro":9000,"lat":37.6,"lon":-122.2,"seen_pos":1}
        ],"now":1766233200000}
        """#
        let j = try! JSONSerialization.jsonObject(with: Data(s.utf8))
        let planes = SkyParser.planes(from: j, received: now)
        XCTAssertEqual(planes.map(\.verticalRateFpm), [-832, 640, nil])
    }

    // MARK: Sample

    func testSampleSkyShowsTrailsEveryBandBothTrendsAndAHeadsUp() throws {
        let planes = SkySample.planes(now: now)
        let trails = SkySample.trails(now: now)
        for p in planes {
            XCTAssertGreaterThanOrEqual(trails.trail(for: p.id, now: now).count, 10, p.id)
        }
        XCTAssertEqual(Set(planes.compactMap { SkyAltitudeBand.of($0.altitudeFt) }), Set(SkyAltitudeBand.allCases))
        let trends = planes.compactMap { SkyTrend.of($0.verticalRateFpm) }
        XCTAssertTrue(trends.contains(.climbing))
        XCTAssertTrue(trends.contains(.descending))
        let pass = try XCTUnwrap(SkySample.headsUp(now: now))
        XCTAssertEqual(planes.first { $0.id == pass.planeID }?.callsign, "SKW5521")
        XCTAssertEqual(pass.inSeconds, 20, accuracy: 2)
    }

    func testHeadsUpWords() {
        XCTAssertTrue(SkyText.headsUp("UAL1", seconds: 19.6).contains("20"))
        XCTAssertTrue(SkyText.headsUp("UAL1", seconds: 1).contains("UAL1"))
        XCTAssertFalse(SkyText.band(.low).isEmpty)
        XCTAssertNotEqual(SkyText.band(.mid), SkyText.band(.high))
    }
}
