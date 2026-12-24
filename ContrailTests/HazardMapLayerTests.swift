import XCTest
@testable import Contrail

private func airport(_ code: String, _ lat: Double, _ lon: Double) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "", lat: lat, lon: lon, tz: "UTC")
}

private let SFO = airport("SFO", 37.6213, -122.379)
private let ORD = airport("ORD", 41.9742, -87.9073)
private let LHR = airport("LHR", 51.47, -0.4543)
private let JFK = airport("JFK", 40.6398, -73.7789)

private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
private let H: TimeInterval = 3600

private func flight(_ a: AirportRef = SFO, _ b: AirportRef = ORD, dep: Date = t0, block: Double = 4) -> Flight {
    Flight(number: "HY 431", airlineName: "Test", airlineIATA: "HY",
           departure: FlightEndpoint(airport: a, scheduled: dep),
           arrival: FlightEndpoint(airport: b, scheduled: dep.addingTimeInterval(block * H)))
}

private func box(around c: Coord, km: Double) -> [Coord] {
    [45.0, 135, 225, 315].map { GeoMath.destination(from: c, bearingDeg: $0, distanceKm: km) }
}

private func sigmet(_ area: [Coord], id: String, severity: RouteHazards.Severity = .severe,
                    from: Date = t0.addingTimeInterval(-H), to: Date = t0.addingTimeInterval(10 * H)) -> RouteHazards.Report {
    RouteHazards.Report(id: id, source: .sigmet, kind: .turbulence, severity: severity, area: area, baseFt: 30_000, topFt: 40_000,
                        validFrom: from, validTo: to, observed: nil, aircraftType: nil, raw: nil)
}

private func pirep(_ at: Coord, id: String, severity: RouteHazards.Severity = .moderate,
                   seen: Date = t0.addingTimeInterval(-90 * 60)) -> RouteHazards.Report {
    RouteHazards.Report(id: id, source: .pirep, kind: .turbulence, severity: severity, area: [at], baseFt: 35_000, topFt: 35_000,
                        validFrom: seen, validTo: seen, observed: seen, aircraftType: "B738", raw: nil)
}

final class HazardMapLayerTests: XCTestCase {
    private let now = t0   // the hour before departure; takeoff is 16 minutes after t0
    private let mid = GeoMath.interpolate(SFO.coordinate, ORD.coordinate, 0.5)

    private func aside(_ km: Double, at fr: Double = 0.5) -> Coord {
        let c = GeoMath.interpolate(SFO.coordinate, ORD.coordinate, fr)
        return GeoMath.destination(from: c, bearingDeg: GeoMath.bearing(SFO.coordinate, ORD.coordinate) + 90, distanceKm: km)
    }

    // MARK: When the layer is offered

    func testOfferedFromThirtyHoursBeforeTakeoffUntilLanding() {
        let f = flight()
        XCTAssertFalse(HazardMapLayer.isAvailable(f, now: t0.addingTimeInterval(-31 * H)))
        XCTAssertTrue(HazardMapLayer.isAvailable(f, now: t0.addingTimeInterval(-29 * H)))
        XCTAssertTrue(HazardMapLayer.isAvailable(f, now: t0.addingTimeInterval(2 * H)))
        XCTAssertFalse(HazardMapLayer.isAvailable(f, now: t0.addingTimeInterval(3.95 * H)))   // landed, taxiing in
        XCTAssertFalse(HazardMapLayer.isAvailable(f, now: t0.addingTimeInterval(6 * H)))
        var cancelled = f
        cancelled.phase = .cancelled
        XCTAssertFalse(HazardMapLayer.isAvailable(cancelled, now: t0))
    }

    // MARK: What is drawn

    func testAreasOnAndNearTheRouteAreDrawnAndFarOnesAreNot() throws {
        let reports = [
            sigmet(box(around: mid, km: 100), id: "on"),
            sigmet(box(around: aside(250), km: 50), id: "near"),
            sigmet(box(around: aside(700), km: 50), id: "far"),
            sigmet(box(around: mid, km: 100), id: "old", to: t0.addingTimeInterval(-5 * H)),
        ]
        let list = HazardMapLayer.overlays(reports, for: flight(), now: now)
        XCTAssertEqual(list.map(\.id), ["on", "near"])
        let on = try XCTUnwrap(list.first)
        XCTAssertTrue(on.onRoute)
        XCTAssertEqual(on.shape, .area)
        XCTAssertEqual(on.outline.count, 5)
        XCTAssertEqual(on.outline.first, on.outline.last)
        XCTAssertLessThan(GeoMath.distanceKm(on.anchor, mid), 5)
        XCTAssertNil(on.ageMinutes)
        XCTAssertFalse(list[1].onRoute)
    }

    func testTwoPointAreaIsALine() throws {
        let line = sigmet([aside(-60), aside(60)], id: "line")
        let o = try XCTUnwrap(HazardMapLayer.overlays([line], for: flight(), now: now).first)
        XCTAssertEqual(o.shape, .line)
        XCTAssertEqual(o.outline.count, 2)
        XCTAssertLessThan(GeoMath.distanceKm(o.anchor, mid), 5)
    }

    func testPilotReportsNearbyAndRecentWithTheirAge() throws {
        let reports = [
            pirep(aside(60), id: "near"),
            pirep(aside(60, at: 0.3), id: "light", severity: .light),
            pirep(aside(400), id: "far"),
            pirep(aside(20), id: "stale", seen: t0.addingTimeInterval(-4 * H)),
        ]
        let list = HazardMapLayer.overlays(reports, for: flight(), now: now)
        XCTAssertEqual(Set(list.map(\.id)), ["near", "light"])
        let near = try XCTUnwrap(list.first { $0.id == "near" })
        XCTAssertEqual(near.shape, .point)
        XCTAssertEqual(near.ageMinutes, 90)
        XCTAssertTrue(near.onRoute)
        // The card leaves light reports out, so the map shows them as off the route.
        XCTAssertEqual(list.first { $0.id == "light" }?.onRoute, false)
        XCTAssertEqual(list.first?.id, "near")
    }

    func testOnRouteComeFirstThenTheStrongestAndAreasAreCapped() {
        var reports = [sigmet(box(around: aside(250), km: 50), id: "a-near-severe"),
                       sigmet(box(around: mid, km: 100), id: "b-on-moderate", severity: .moderate)]
        let list = HazardMapLayer.overlays(reports, for: flight(), now: now)
        XCTAssertEqual(list.map(\.id), ["b-on-moderate", "a-near-severe"])
        for i in 0..<40 { reports.append(sigmet(box(around: aside(Double(i % 5) * 30, at: 0.1 + Double(i) * 0.02), km: 40), id: "s\(i)")) }
        XCTAssertEqual(HazardMapLayer.overlays(reports, for: flight(), now: now).count, HazardMapLayer.maxAreas)
    }

    func testDemoReportsAppearOnTheMap() {
        let f = flight(LHR, JFK, dep: t0.addingTimeInterval(-3 * H), block: 8)
        let list = HazardMapLayer.overlays(RouteHazards.demoReports(for: f, now: t0), for: f, now: t0)
        XCTAssertTrue(list.contains { $0.shape == .area })
        XCTAssertTrue(list.contains { $0.shape == .point })
    }

    // MARK: Geometry

    func testCentroidAcrossTheDateLine() throws {
        let c = try XCTUnwrap(HazardMapLayer.centroid([Coord(lat: 10, lon: 179), Coord(lat: 12, lon: -179)]))
        XCTAssertEqual(c.lat, 11, accuracy: 0.05)
        XCTAssertEqual(abs(c.lon), 180, accuracy: 0.05)
        XCTAssertNil(HazardMapLayer.centroid([]))
        XCTAssertEqual(HazardMapLayer.centroid([Coord(lat: 1, lon: 2)]), Coord(lat: 1, lon: 2))
    }

    // MARK: Look and legend

    func testSeverityIsCarriedByShapeNotOnlyColour() {
        let all = RouteHazards.Severity.allCases
        XCTAssertEqual(Set(all.map { HazardMapLayer.dash($0) }).count, all.count)
        XCTAssertLessThan(HazardMapLayer.lineWidth(.light), HazardMapLayer.lineWidth(.moderate))
        XCTAssertLessThan(HazardMapLayer.lineWidth(.moderate), HazardMapLayer.lineWidth(.severe))
        XCTAssertEqual(Set(all.map { HazardMapLayer.severityWord($0) }).count, all.count)
    }

    func testFillAndOpacity() {
        let on = HazardMapLayer.Overlay(report: sigmet([mid, aside(10), aside(20)], id: "x"), shape: .area, outline: [], anchor: mid,
                                        onRoute: true, ageMinutes: nil)
        var off = on
        off.onRoute = false
        var mild = on
        mild.report.severity = .light
        XCTAssertGreaterThan(HazardMapLayer.fillOpacity(on, layer: 1), HazardMapLayer.fillOpacity(off, layer: 1))
        XCTAssertGreaterThan(HazardMapLayer.fillOpacity(on, layer: 1), HazardMapLayer.fillOpacity(mild, layer: 1))
        XCTAssertEqual(HazardMapLayer.fillOpacity(on, layer: 0.5), HazardMapLayer.fillOpacity(on, layer: 1) / 2, accuracy: 1e-9)
        XCTAssertEqual(HazardMapLayer.clampedOpacity(0), 0.25)
        XCTAssertEqual(HazardMapLayer.clampedOpacity(2), 1)
        XCTAssertEqual(HazardMapLayer.clampedOpacity(0.6), 0.6)
    }

    func testLegendListsOnlyWhatIsOnTheMapStrongestFirst() {
        let reports = [sigmet(box(around: mid, km: 100), id: "on", severity: .moderate), pirep(aside(60), id: "p", severity: .severe)]
        let list = HazardMapLayer.overlays(reports, for: flight(), now: now)
        XCTAssertEqual(HazardMapLayer.legend(list), [.forecastArea, .pilotReport, .severity(.severe), .severity(.moderate)])
        XCTAssertEqual(HazardMapLayer.legend([]), [])
    }

    func testWords() throws {
        let list = HazardMapLayer.overlays([sigmet(box(around: mid, km: 100), id: "on"), pirep(aside(60), id: "p")], for: flight(), now: now)
        let p = try XCTUnwrap(list.first { $0.shape == .point })
        XCTAssertEqual(HazardMapLayer.sourceLabel(p), "Pilot report, 1h 30m ago")
        XCTAssertEqual(HazardMapLayer.title(list[0]), "Severe turbulence · Pilot warning")
        XCTAssertEqual(HazardMapLayer.spokenSummary([]), "Hazard layer on. Nothing reported near your route.")
        XCTAssertEqual(HazardMapLayer.spokenSummary(list), "Hazard layer on. Forecast areas: 1. Pilot reports: 1. On your route: 2.")
    }
}
