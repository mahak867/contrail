import XCTest
@testable import Contrail

/// The airport guide's map: places grouped and nudged apart so none sits on another or on a gate.
final class AirportGuideMapLayoutTests: XCTestCase {
    private let ORD = AirportRef(iata: "ORD", icao: "", name: "ORD", city: "Chicago", country: "United States",
                                 lat: 41.9786, lon: -87.9048, tz: "America/Chicago")
    private let gateM11 = Coord(lat: 41.9741, lon: -87.8926)
    private let gateC18 = Coord(lat: 41.9790, lon: -87.9047)
    private let bounds = SkyBox(x: 0, y: 0, w: 361, h: 240)

    private func pin(_ id: String, _ x: Double, _ y: Double) -> AirportGuideMapLayout.Pin {
        AirportGuideMapLayout.Pin(id: id, anchor: SkyPoint(x: x, y: y))
    }

    /// The demo connection at O'Hare, as the screenshots show it: from gate C18 to gate M11, with the sample places.
    private func ordConnection() -> AirportGuide.Resolved {
        let stop = AirportGuide.Stop(role: .connection, airport: ORD, terminal: "5", gate: "M11", fromGate: "C18", fromTerminal: "1")
        let gates = [
            GateRecord(ref: "C18", terminal: "1", lat: gateC18.lat, lon: gateC18.lon),
            GateRecord(ref: "M11", terminal: "5", lat: gateM11.lat, lon: gateM11.lon),
        ]
        return AirportGuide.resolve(stop, gates: gates, data: AirportGuideSamples.ord)
    }

    /// Pins and fixed pins as the map would place them for `meters` top to bottom round `center`.
    private func project(_ r: AirportGuide.Resolved, center: Coord, meters: Double)
        -> (pins: [AirportGuideMapLayout.Pin], fixed: [AirportGuideMapLayout.Fixed], latSpan: Double) {
        let latSpan = meters / 111_320
        let lonSpan = AirportGuideMapLayout.lonSpan(latSpan: latSpan, lat: center.lat, width: bounds.w, height: bounds.h)
        func p(_ c: Coord) -> SkyPoint {
            SkyChart.mapPoint(c, center: center, latSpan: latSpan, lonSpan: lonSpan, width: bounds.w, height: bounds.h)
        }
        let pins = r.places.map { AirportGuideMapLayout.Pin(id: $0.id, anchor: p($0.place.coordinate)) }
        let fixed = [gateC18, gateM11].map { AirportGuideMapLayout.Fixed(anchor: p($0), titled: true) }
        return (pins, fixed, latSpan)
    }

    private func inside(_ p: SkyPoint) -> Bool {
        p.x >= bounds.x && p.y >= bounds.y && p.x <= bounds.x + bounds.w && p.y <= bounds.y + bounds.h
    }

    /// Every pin drawn on screen keeps clear of the others, of the gates and their names, and stays on the map.
    private func assertClear(_ layout: AirportGuideMapLayout.Layout, pins: [AirportGuideMapLayout.Pin],
                             fixed: [AirportGuideMapLayout.Fixed], file: StaticString = #filePath, line: UInt = #line) {
        var drawn: [(id: String, at: SkyPoint, radius: Double)] = []
        for c in layout.clusters where inside(c.anchor) {
            let o = layout.nudges[c.id] ?? SkyPoint(x: 0, y: 0)
            drawn.append((id: c.id, at: SkyPoint(x: c.anchor.x + o.x, y: c.anchor.y + o.y), radius: AirportGuideMapLayout.clusterRadius))
        }
        for p in pins where layout.singles.contains(p.id) && inside(p.anchor) {
            let o = layout.nudges[p.id] ?? SkyPoint(x: 0, y: 0)
            drawn.append((id: p.id, at: SkyPoint(x: p.anchor.x + o.x, y: p.anchor.y + o.y), radius: AirportGuideMapLayout.placeRadius))
        }
        let walls = fixed.filter { inside($0.anchor) }.flatMap { AirportGuideMapLayout.obstacles($0) }
        for (i, a) in drawn.enumerated() {
            XCTAssertTrue(bounds.contains(SkyBox(center: a.at, w: a.radius * 2, h: a.radius * 2)), "\(a.id) leaves the map", file: file, line: line)
            for b in drawn[(i + 1)...] {
                XCTAssertTrue(SkyMapDeclutter.clear(a.at, a.radius, b.at, b.radius), "\(a.id) sits on \(b.id)", file: file, line: line)
            }
            for w in walls {
                XCTAssertTrue(SkyMapDeclutter.clear(a.at, a.radius, w.center, w.radius), "\(a.id) sits on a gate", file: file, line: line)
            }
        }
    }

    // MARK: Groups

    func testFiveOrMoreInOnePinsWidthBecomeOneGroup() {
        let four = (0..<4).map { pin("p\($0)", 100 + Double($0) * 3, 100) }
        XCTAssertTrue(AirportGuideMapLayout.clusters(four).isEmpty, "four close places stay apart")
        let five = (0..<5).map { pin("p\($0)", 100 + Double($0) * 3, 100) }
        let groups = AirportGuideMapLayout.clusters(five)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.memberIDs, ["p0", "p1", "p2", "p3", "p4"])
        XCTAssertEqual(groups.first?.anchor.x ?? 0, 106, accuracy: 1e-9, "the pin goes in the middle of them")
        XCTAssertEqual(groups.first?.anchor.y ?? 0, 100, accuracy: 1e-9)
    }

    func testPlacesFarApartAreNeitherGroupedNorMoved() {
        let pins = [pin("a", 50, 50), pin("b", 150, 50), pin("c", 250, 50)]
        let fixed = [AirportGuideMapLayout.Fixed(anchor: SkyPoint(x: 300, y: 200), titled: true)]
        let layout = AirportGuideMapLayout.layout(pins, fixed: fixed, bounds: bounds)
        XCTAssertTrue(layout.clusters.isEmpty)
        XCTAssertEqual(layout.singles, ["a", "b", "c"])
        XCTAssertTrue(layout.nudges.isEmpty)
    }

    func testPlacesOnYourGateAreNudgedOffItAndItsName() {
        let gate = AirportGuideMapLayout.Fixed(anchor: SkyPoint(x: 180, y: 120), titled: true)
        let pins = [pin("a", 182, 121), pin("b", 178, 135), pin("c", 190, 112)]
        let layout = AirportGuideMapLayout.layout(pins, fixed: [gate], bounds: bounds)
        XCTAssertEqual(Set(layout.nudges.keys), ["a", "b", "c"], "every place on the gate moves; the gate itself never does")
        assertClear(layout, pins: pins, fixed: [gate])
    }

    func testPlacesOnOneSpotFanOutWhenZoomedIn() {
        let gate = AirportGuideMapLayout.Fixed(anchor: SkyPoint(x: 180, y: 120), titled: true)
        let pins = (0..<6).map { pin("p\($0)", 190, 120) }
        let grouped = AirportGuideMapLayout.layout(pins, fixed: [gate], bounds: bounds, clustering: true)
        XCTAssertEqual(grouped.clusters.count, 1)
        XCTAssertTrue(grouped.singles.isEmpty)
        assertClear(grouped, pins: pins, fixed: [gate])

        let apart = AirportGuideMapLayout.layout(pins, fixed: [gate], bounds: bounds, clustering: false)
        XCTAssertTrue(apart.clusters.isEmpty)
        XCTAssertEqual(apart.singles.count, 6)
        assertClear(apart, pins: pins, fixed: [gate])
    }

    func testTappingAGroupZoomsInFarEnoughToOpenIt() {
        // Places mapped at the very same spot can't be parted by zooming, so groups stop at this zoom.
        let spot = gateM11
        guard let z = AirportGuideMapLayout.zoom(to: [spot, spot, spot, spot, spot]) else { return XCTFail("no zoom") }
        XCTAssertFalse(AirportGuideMapLayout.clusteringOn(latSpan: z.meters / 111_320))
        XCTAssertEqual(z.center, spot)
        XCTAssertTrue(AirportGuideMapLayout.clusteringOn(latSpan: 1_000.0 / 111_320))
        XCTAssertNil(AirportGuideMapLayout.zoom(to: []))
    }

    func testWiderMapsShowMoreLongitude() {
        let square = AirportGuideMapLayout.lonSpan(latSpan: 0.01, lat: 0, width: 200, height: 200)
        XCTAssertEqual(square, 0.01, accuracy: 1e-6)
        let wide = AirportGuideMapLayout.lonSpan(latSpan: 0.01, lat: 60, width: 400, height: 200)
        XCTAssertEqual(wide, 0.04, accuracy: 1e-6, "twice as wide, and a degree of longitude is half as long at 60°")
    }

    // MARK: First view

    func testFirstViewFramesTheWalkAndNearbyPlacesWithRoomToSpare() {
        let r = ordConnection()
        let pts = AirportGuideMapLayout.framePoints(r, places: r.places)
        XCTAssertTrue(pts.contains(gateM11))
        XCTAssertTrue(pts.contains(gateC18))
        let pizza = Coord(lat: 41.9788, lon: -87.9043)
        XCTAssertFalse(pts.contains(pizza), "a place in another terminal doesn't widen the view")
        guard let bare = AirportGuide.frame(pts) else { return XCTFail("no frame") }
        let v = AirportGuideMapLayout.firstView(r, places: r.places)
        XCTAssertEqual(v.meters, bare.meters * AirportGuideMapLayout.framePadding, accuracy: 1e-6)
        XCTAssertEqual(v.center, bare.center)
    }

    func testFirstViewSkipsFarPlacesButKeepsSomeWhenNoneIsClose() {
        let r = ordConnection()
        let far: [AirportGuide.RankedPlace] = r.places.map { p in
            var q = p
            q.walkMeters = AirportGuideMapLayout.frameWalkMeters + 500
            return q
        }
        let pts = AirportGuideMapLayout.framePoints(r, places: far)
        // You, your gate, the gate you walk from, and the nearest three reachable places.
        XCTAssertEqual(pts.count, 3 + 3)
    }

    // MARK: The demo connection

    func testDemoGatePlacesGroupThenStandApartWhenZoomed() {
        let r = ordConnection()
        let first = AirportGuideMapLayout.firstView(r, places: r.places)
        let shot = project(r, center: first.center, meters: first.meters)
        XCTAssertTrue(AirportGuideMapLayout.clusteringOn(latSpan: shot.latSpan))
        let layout = AirportGuideMapLayout.layout(shot.pins, fixed: shot.fixed, bounds: bounds)
        XCTAssertEqual(layout.clusters.count, 1, "the places round gate M11 show as one pin with a count")
        let members = layout.clusters.first?.memberIDs ?? []
        XCTAssertGreaterThanOrEqual(members.count, AirportGuideMapLayout.clusterMinimum)
        XCTAssertFalse(members.contains("node/17"), "the pizza place by gate C18 stays on its own")
        assertClear(layout, pins: shot.pins, fixed: shot.fixed)

        let coords: [Coord] = r.places.filter { members.contains($0.id) }.map(\.place.coordinate)
        guard let z = AirportGuideMapLayout.zoom(to: coords) else { return XCTFail("no zoom") }
        let zoomed = project(r, center: z.center, meters: z.meters)
        let open = AirportGuideMapLayout.layout(zoomed.pins, fixed: zoomed.fixed, bounds: bounds,
                                                clustering: AirportGuideMapLayout.clusteringOn(latSpan: zoomed.latSpan))
        XCTAssertTrue(open.clusters.isEmpty, "zoomed in, every place has its own pin")
        assertClear(open, pins: zoomed.pins, fixed: zoomed.fixed)
    }

    func testTheSameAnswerEveryTimeSoNothingJitters() {
        let r = ordConnection()
        let first = AirportGuideMapLayout.firstView(r, places: r.places)
        let shot = project(r, center: first.center, meters: first.meters)
        let a = AirportGuideMapLayout.layout(shot.pins, fixed: shot.fixed, bounds: bounds)
        let b = AirportGuideMapLayout.layout(shot.pins, fixed: shot.fixed, bounds: bounds)
        XCTAssertEqual(a, b)
    }
}
