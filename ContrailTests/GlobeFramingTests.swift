import XCTest
@testable import Contrail

final class GlobeFramingTests: XCTestCase {
    private let lhr = Coord(lat: 51.47, lon: -0.4543)
    private let jfk = Coord(lat: 40.6398, lon: -73.7789)
    private let ams = Coord(lat: 52.3105, lon: 4.7683)
    private let syd = Coord(lat: -33.9461, lon: 151.1772)

    func testCenterOfNothingIsNil() {
        XCTAssertNil(GlobeFraming.center(of: []))
        XCTAssertNil(GlobeFraming.frame(fitting: []))
    }

    func testCenterAcrossTheDateLine() throws {
        let c = try XCTUnwrap(GlobeFraming.center(of: [Coord(lat: 0, lon: 179), Coord(lat: 0, lon: -179)]))
        XCTAssertEqual(abs(c.lon), 180, accuracy: 0.01)
        XCTAssertEqual(c.lat, 0, accuracy: 0.01)
    }

    func testPitchEasesFromTiltedToFlat() {
        XCTAssertEqual(GlobeFraming.pitch(forRadiusKm: 100), 40, accuracy: 0.001)
        XCTAssertEqual(GlobeFraming.pitch(forRadiusKm: 4_000), 20, accuracy: 0.001)
        XCTAssertEqual(GlobeFraming.pitch(forRadiusKm: 8_000), 0, accuracy: 0.001)
        XCTAssertGreaterThan(GlobeFraming.pitch(forRadiusKm: 2_000), GlobeFraming.pitch(forRadiusKm: 3_000))
    }

    func testLongRoutesZoomOutFurtherAndLieFlatter() throws {
        let short = try XCTUnwrap(GlobeFraming.frame(fitting: [lhr, ams]))
        let long = try XCTUnwrap(GlobeFraming.frame(fitting: [lhr, syd]))
        XCTAssertGreaterThan(long.distance, short.distance * 10)
        XCTAssertLessThan(long.pitch, 5)
        XCTAssertEqual(short.pitch, 40, accuracy: 0.001)
        XCTAssertLessThanOrEqual(long.distance, GlobeFraming.maxDistance)
    }

    func testShortRouteTurnsAlongTheRouteAndLongOnesStayNorthUp() throws {
        let b = GeoMath.bearing(lhr, ams)
        let short = try XCTUnwrap(GlobeFraming.frame(fitting: [lhr, ams], routeBearing: b))
        XCTAssertEqual(short.heading, b, accuracy: 0.001)
        let long = try XCTUnwrap(GlobeFraming.frame(fitting: [lhr, jfk], routeBearing: GeoMath.bearing(lhr, jfk)))
        XCTAssertEqual(long.heading, 0, accuracy: 0.001)
    }

    func testSinglePointKeepsAMinimumDistance() throws {
        let f = try XCTUnwrap(GlobeFraming.frame(fitting: [lhr]))
        XCTAssertGreaterThanOrEqual(f.distance, GlobeFraming.minFitDistance)
    }

    func testBottomBiasMovesTheCentreSouthOfTheRoute() throws {
        let plain = try XCTUnwrap(GlobeFraming.frame(fitting: [lhr, jfk]))
        let biased = try XCTUnwrap(GlobeFraming.frame(fitting: [lhr, jfk], bottomBias: 0.6))
        XCTAssertLessThan(biased.center.lat, plain.center.lat)
    }

    func testSegmentsAreCappedAndGrowWithLength() {
        XCTAssertEqual(GlobeFraming.segments(forKm: 0), 24)
        XCTAssertEqual(GlobeFraming.segments(forKm: 20_000), 96)
        XCTAssertLessThan(GlobeFraming.segments(forKm: 2_000), GlobeFraming.segments(forKm: 5_000))
    }

    func testChaseCameraLooksAlongTrackAndPullsBackWithAltitude() {
        let low = GlobeFraming.chase(at: lhr, trackDeg: 90, altitudeFt: 3_000)
        let high = GlobeFraming.chase(at: lhr, trackDeg: 90, altitudeFt: 36_000)
        XCTAssertEqual(high.heading, 90, accuracy: 0.001)
        XCTAssertEqual(high.pitch, 55, accuracy: 0.001)
        XCTAssertGreaterThan(high.distance, low.distance)
        XCTAssertGreaterThan(high.center.lon, lhr.lon, "centre sits ahead of the plane")
    }

    func testNightLayersLieOnTheirSunElevation() {
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        for e in NightRegion.layers {
            guard let pts = NightRegion.polygon(at: date, elevationDeg: e) else { continue }
            // Skip the closing pole points; every other vertex sits on the elevation line.
            for p in pts.dropLast(2) where abs(p.lat) < 80 {
                XCTAssertEqual(SunMath.elevation(at: p, date: date), e, accuracy: 0.6)
            }
        }
    }
}
