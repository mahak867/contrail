import XCTest
@testable import Contrail

private func airport(_ code: String, _ lat: Double, _ lon: Double) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "", lat: lat, lon: lon, tz: "UTC")
}

private let SFO = airport("SFO", 37.6213, -122.379)
private let ORD = airport("ORD", 41.9742, -87.9073)
private let SIN = airport("SIN", 1.3644, 103.9915)
private let SYD = airport("SYD", -33.9399, 151.1753)
private let HND = airport("HND", 35.5494, 139.7798)
private let LHR = airport("LHR", 51.47, -0.4543)
private let JFK = airport("JFK", 40.6398, -73.7789)

private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
private let H: TimeInterval = 3600

private func flight(_ a: AirportRef = SFO, _ b: AirportRef = ORD, block: Double = 4) -> Flight {
    Flight(number: "HY 431", airlineName: "Test", airlineIATA: "HY",
           departure: FlightEndpoint(airport: a, scheduled: t0),
           arrival: FlightEndpoint(airport: b, scheduled: t0.addingTimeInterval(block * H)))
}

private func box(around c: Coord, km: Double) -> [Coord] {
    [45.0, 135, 225, 315].map { GeoMath.destination(from: c, bearingDeg: $0, distanceKm: km) }
}

private func sigmet(_ area: [Coord], base: Double? = 30_000, top: Double? = 40_000,
                    from: Date = t0.addingTimeInterval(-H), to: Date = t0.addingTimeInterval(10 * H),
                    kind: RouteHazards.Kind = .turbulence, id: String = "s") -> RouteHazards.Report {
    RouteHazards.Report(id: id, source: .sigmet, kind: kind, severity: .severe, area: area, baseFt: base, topFt: top,
                        validFrom: from, validTo: to, observed: nil, aircraftType: nil, raw: nil)
}

private func pirep(_ at: Coord, level: Double = 35_000, severity: RouteHazards.Severity = .moderate,
                   seen: Date = t0.addingTimeInterval(-90 * 60), id: String = "p") -> RouteHazards.Report {
    RouteHazards.Report(id: id, source: .pirep, kind: .turbulence, severity: severity, area: [at], baseFt: level, topFt: level,
                        validFrom: seen, validTo: seen, observed: seen, aircraftType: "B738", raw: nil)
}

private func json(_ s: String) -> Any { try! JSONSerialization.jsonObject(with: Data(s.utf8)) }

final class RouteHazardsTests: XCTestCase {
    private let now = t0.addingTimeInterval(-H)   // an hour before departure

    // MARK: Route profile and geometry

    func testProfileClimbsCruisesAndDescends() {
        let f = flight()
        let p = RouteHazards.profile(f)
        XCTAssertGreaterThan(p.count, 50)
        XCTAssertEqual(p.first?.altitudeFt, 0)
        XCTAssertEqual(p.last?.altitudeFt ?? -1, 0, accuracy: 1)
        XCTAssertEqual(p[p.count / 2].altitudeFt, 37_000)
        XCTAssertEqual(p.first?.time, FlightClock.takeoff(f))
        XCTAssertEqual(p.last!.time.timeIntervalSince1970, FlightClock.landing(f).timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(RouteHazards.cruiseFt(distanceKm: 250), 18_000)
        XCTAssertEqual(RouteHazards.cruiseFt(distanceKm: 5_000), 37_000)
    }

    func testPointInPolygonIncludingTheDateLine() {
        let square = box(around: Coord(lat: 10, lon: 20), km: 100)
        XCTAssertTrue(RouteHazards.contains(square, Coord(lat: 10, lon: 20)))
        XCTAssertFalse(RouteHazards.contains(square, Coord(lat: 12, lon: 20)))
        let pacific = [Coord(lat: 0, lon: 178), Coord(lat: 2, lon: 178), Coord(lat: 2, lon: -178), Coord(lat: 0, lon: -178)]
        XCTAssertTrue(RouteHazards.contains(pacific, Coord(lat: 1, lon: 180)))
        XCTAssertTrue(RouteHazards.contains(pacific, Coord(lat: 1, lon: -179.5)))
        XCTAssertFalse(RouteHazards.contains(pacific, Coord(lat: 1, lon: 170)))
    }

    func testDistanceToAnArea() {
        let strip = [Coord(lat: -1, lon: -1), Coord(lat: 1, lon: -1), Coord(lat: 1, lon: 1), Coord(lat: -1, lon: 1)]
        XCTAssertEqual(RouteHazards.distanceKm(from: Coord(lat: 0, lon: 0), to: strip), 0)
        XCTAssertEqual(RouteHazards.distanceKm(from: Coord(lat: 2, lon: 0), to: strip), 110.6, accuracy: 2)
        let line = [Coord(lat: 0, lon: -1), Coord(lat: 0, lon: 1)]
        XCTAssertEqual(RouteHazards.distanceKm(from: Coord(lat: 1, lon: 0), to: line), 110.6, accuracy: 2)
        XCTAssertEqual(RouteHazards.distanceKm(from: Coord(lat: 0, lon: 0), to: []), .infinity)
    }

    // MARK: Matching

    func testAreaOnTheRouteAtCruiseIsFoundWithTiming() {
        let f = flight()
        let mid = GeoMath.interpolate(SFO.coordinate, ORD.coordinate, 0.5)
        let found = RouteHazards.findings([sigmet(box(around: mid, km: 150))], for: f, now: now)
        XCTAssertEqual(found.count, 1)
        let x = found[0]
        XCTAssertTrue((80...115).contains(x.startMinutes), "\(x.startMinutes)")
        XCTAssertTrue((10...45).contains(x.durationMinutes), "\(x.durationMinutes)")
        XCTAssertEqual(x.distanceKm, 0)
    }

    func testAreaBelowTheCruiseOrAtAnotherTimeOrOffTheRouteIsLeftOut() {
        let f = flight()
        let mid = GeoMath.interpolate(SFO.coordinate, ORD.coordinate, 0.5)
        let area = box(around: mid, km: 150)
        XCTAssertTrue(RouteHazards.findings([sigmet(area, base: 0, top: 10_000)], for: f, now: now).isEmpty)
        XCTAssertTrue(RouteHazards.findings([sigmet(area, from: t0.addingTimeInterval(6 * H), to: t0.addingTimeInterval(7 * H))], for: f, now: now).isEmpty)
        let away = box(around: GeoMath.destination(from: mid, bearingDeg: 345, distanceKm: 500), km: 100)
        XCTAssertTrue(RouteHazards.findings([sigmet(away)], for: f, now: now).isEmpty)
        // A top that isn't given means any height.
        XCTAssertEqual(RouteHazards.findings([sigmet(area, base: nil, top: nil)], for: f, now: now).count, 1)
    }

    func testThePartAlreadyFlownIsLeftOut() {
        let f = flight()
        let early = box(around: GeoMath.interpolate(SFO.coordinate, ORD.coordinate, 0.2), km: 100)
        XCTAssertEqual(RouteHazards.findings([sigmet(early)], for: f, now: now).count, 1)
        let route = RouteHazards.profile(f)
        let midFlight = route[route.count * 6 / 10].time
        XCTAssertTrue(RouteHazards.findings([sigmet(early)], for: f, now: midFlight).isEmpty)
    }

    func testPilotReportsNearTheRouteAtTheRightHeight() {
        let f = flight()
        let p = GeoMath.destination(from: GeoMath.interpolate(SFO.coordinate, ORD.coordinate, 0.7), bearingDeg: 0, distanceKm: 30)
        XCTAssertEqual(RouteHazards.findings([pirep(p)], for: f, now: now).count, 1)
        XCTAssertTrue(RouteHazards.findings([pirep(p, severity: .light)], for: f, now: now).isEmpty, "light chop is everyday")
        XCTAssertTrue(RouteHazards.findings([pirep(p, seen: now.addingTimeInterval(-4 * H))], for: f, now: now).isEmpty, "too old")
        XCTAssertTrue(RouteHazards.findings([pirep(p, level: 10_000)], for: f, now: now).isEmpty, "far below the cruise")
        let far = GeoMath.destination(from: p, bearingDeg: 0, distanceKm: 150)
        XCTAssertTrue(RouteHazards.findings([pirep(far)], for: f, now: now).isEmpty, "off the route")
    }

    func testReportsOfOneKindCloseTogetherAreMerged() {
        let f = flight()
        let a = GeoMath.interpolate(SFO.coordinate, ORD.coordinate, 0.70)
        let b = GeoMath.interpolate(SFO.coordinate, ORD.coordinate, 0.72)
        let found = RouteHazards.findings([pirep(a, id: "a"), pirep(b, id: "b")], for: f, now: now)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].count, 2)
        XCTAssertEqual(RouteHazards.worst(found), .moderate)
        XCTAssertNil(RouteHazards.worst([]))
    }

    func testDemoHazardsShowOnTheScreenshotFlights() {
        XCTAssertGreaterThanOrEqual(RouteHazards.findings(RouteHazards.demoReports(for: flight(), now: now), for: flight(), now: now).count, 3)
        let atlantic = flight(LHR, JFK, block: 8)
        let inAir = FlightClock.takeoff(atlantic).addingTimeInterval(3 * H)
        XCTAssertGreaterThanOrEqual(RouteHazards.findings(RouteHazards.demoReports(for: atlantic, now: inAir), for: atlantic, now: inAir).count, 2)
    }

    // MARK: Coverage

    func testCoverageAndSearchBox() {
        XCTAssertEqual(RouteHazards.coverage(flight()), RouteHazards.Coverage(gairmet: true, pireps: true))
        XCTAssertEqual(RouteHazards.coverage(flight(SIN, SYD, block: 8)), RouteHazards.Coverage(gairmet: false, pireps: false))
        XCTAssertTrue(RouteHazards.coverage(flight(LHR, JFK, block: 8)).pireps)
        XCTAssertNil(RouteHazards.searchBox(flight(HND, SFO, block: 10)), "a box over the date line would be the whole world")
        let b = RouteHazards.searchBox(flight())!
        XCTAssertLessThan(b.minLat, SFO.lat)
        XCTAssertGreaterThan(b.maxLat, ORD.lat)
        XCTAssertLessThan(b.minLon, SFO.lon)
        XCTAssertGreaterThan(b.maxLon, ORD.lon)
    }

    // MARK: Reading the Data API

    func testFeetAndTimes() {
        XCTAssertEqual(RouteHazards.feet("SFC"), 0)
        XCTAssertEqual(RouteHazards.feet("FL350"), 35_000)
        XCTAssertEqual(RouteHazards.feet(NSNumber(value: 350)), 35_000)
        XCTAssertEqual(RouteHazards.feet(NSNumber(value: 39_000)), 39_000)
        XCTAssertEqual(RouteHazards.feet("240"), 24_000)
        XCTAssertNil(RouteHazards.feet("FZL"))
        XCTAssertNil(RouteHazards.feet(nil))
        XCTAssertEqual(RouteHazards.date(NSNumber(value: 1_790_000_000)), t0)
        XCTAssertEqual(RouteHazards.date(NSNumber(value: 1_790_000_000_000.0)), t0)
        XCTAssertEqual(RouteHazards.date("2026-12-20T18:00:00Z"), Date(timeIntervalSince1970: 1_797_789_600))
        XCTAssertEqual(RouteHazards.severity(fromText: "LGT-MOD"), .moderate)
        XCTAssertEqual(RouteHazards.severity(fromText: "MOD-SEV"), .severe)
        XCTAssertNil(RouteHazards.severity(fromText: "NEG"))
        XCTAssertEqual(RouteHazards.segment("UA /OV DEN/TB MOD-SEV/IC NEG", "TB"), "MOD-SEV")
        XCTAssertEqual(RouteHazards.segment("UA /OV DEN/TB MOD-SEV/IC NEG", "IC"), "NEG")
    }

    func testInternationalSIGMETs() {
        let reports = RouteHazards.parseSIGMETs(json("""
        [{"isigmetId":1,"icaoId":"KKCI","firId":"KZNY","seriesId":"A1","hazard":"TURB","qualifier":"SEV",
          "validTimeFrom":1790000000,"validTimeTo":1790014400,"base":30000,"top":39000,"geom":"AREA",
          "coords":[{"lat":40,"lon":-60},{"lat":42,"lon":-60},{"lat":42,"lon":-55},{"lat":40,"lon":-55}],"rawSigmet":"SEV TURB"},
         {"hazard":"ICE","qualifier":"MOD","validTimeFrom":1790000000,"validTimeTo":1790014400,"base":null,"top":20000,
          "coords":[[40,-60],[42,-60],[42,-55]]},
         {"hazard":"DS","coords":[{"lat":1,"lon":1},{"lat":2,"lon":2},{"lat":1,"lon":3}]},
         {"hazard":"TURB","coords":[]}]
        """), now: t0)
        XCTAssertEqual(reports.count, 2)
        let turb = reports[0]
        XCTAssertEqual(turb.kind, .turbulence)
        XCTAssertEqual(turb.severity, .severe)
        XCTAssertEqual(turb.baseFt, 30_000)
        XCTAssertEqual(turb.topFt, 39_000)
        XCTAssertEqual(turb.validFrom, t0)
        XCTAssertEqual(turb.area.count, 4)
        XCTAssertEqual(reports[1].kind, .icing)
        XCTAssertEqual(reports[1].severity, .moderate)
        XCTAssertNil(reports[1].baseFt)
        XCTAssertEqual(reports[1].area.first, Coord(lat: 40, lon: -60))
    }

    func testDomesticSIGMETsSkipOutlooksAndDefaultToSevere() {
        let reports = RouteHazards.parseSIGMETs(json("""
        [{"airSigmetId":5,"icaoId":"KKCI","airSigmetType":"SIGMET","hazard":"CONVECTIVE","severity":5,
          "altitudeLow1":null,"altitudeHi1":45000,"validTimeFrom":1790000000,"validTimeTo":1790007200,
          "coords":[{"lat":"35.1","lon":"-100.2"},{"lat":"36","lon":"-99"},{"lat":"35","lon":"-98"}],
          "rawAirSigmet":"CONVECTIVE SIGMET 12C TOPS TO FL450"},
         {"airSigmetType":"OUTLOOK","hazard":"CONVECTIVE","coords":[{"lat":1,"lon":1},{"lat":2,"lon":2},{"lat":1,"lon":3}]}]
        """), now: t0)
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0].kind, .thunderstorms)
        XCTAssertEqual(reports[0].severity, .severe)
        XCTAssertNil(reports[0].baseFt)
        XCTAssertEqual(reports[0].topFt, 45_000)
        XCTAssertEqual(reports[0].validTo, t0.addingTimeInterval(2 * H))
        XCTAssertEqual(reports[0].area.first, Coord(lat: 35.1, lon: -100.2))
    }

    func testGAIRMETs() {
        let reports = RouteHazards.parseGAIRMETs(json("""
        [{"tag":"1W","forecastHour":3,"validTime":"2026-12-20T18:00:00Z","hazard":"TURB-HI","base":"FL240","top":"390",
          "coords":[{"lat":"40.5","lon":"-100.0"},{"lat":"41","lon":"-99"},{"lat":"40","lon":"-98"}]},
         {"hazard":"IFR","validTime":"2026-12-20T18:00:00Z","coords":[{"lat":1,"lon":1},{"lat":2,"lon":2}]}]
        """), now: t0)
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0].kind, .turbulence)
        XCTAssertEqual(reports[0].severity, .moderate)
        XCTAssertEqual(reports[0].baseFt, 24_000)
        XCTAssertEqual(reports[0].topFt, 39_000)
        XCTAssertEqual(reports[0].validFrom, Date(timeIntervalSince1970: 1_797_789_600 - 5_400))
        XCTAssertEqual(reports[0].validTo, Date(timeIntervalSince1970: 1_797_789_600 + 5_400))
    }

    func testPilotReportsFromFieldsAndFromTheRawText() {
        let reports = RouteHazards.parsePIREPs(json("""
        [{"obsTime":1790000000,"acType":"B738","lat":39.8,"lon":-104.7,"fltLvl":350,"tbInt1":"MOD","icgInt1":"NEG",
          "rawOb":"DEN UA /OV DEN/TM 1500/FL350/TP B738/TB MOD/IC NEG"},
         {"obsTime":1790000100,"lat":40,"lon":-100,"fltLvl":"DURD","rawOb":"UA /OV ABC/TM 1500/FL350/TP B738/TB MOD-SEV"},
         {"lat":41,"lon":-99,"rawOb":"UA /TB NEG/IC LGT RIME"},
         {"obsTime":1790000200,"rawOb":"no position"}]
        """))
        XCTAssertEqual(reports.count, 3)
        XCTAssertEqual(reports[0].kind, .turbulence)
        XCTAssertEqual(reports[0].severity, .moderate)
        XCTAssertEqual(reports[0].baseFt, 35_000)
        XCTAssertEqual(reports[0].observed, t0)
        XCTAssertEqual(reports[0].aircraftType, "B738")
        XCTAssertEqual(reports[1].severity, .severe)
        XCTAssertNil(reports[1].baseFt)
        XCTAssertEqual(reports[2].kind, .icing)
        XCTAssertEqual(reports[2].severity, .light)
        XCTAssertNil(reports[2].observed)
        XCTAssertEqual(Set(reports.map(\.id)).count, 3)
    }

    func testUnexpectedShapesGiveNothing() {
        XCTAssertTrue(RouteHazards.parseSIGMETs(json(#"{"error":"bad"}"#), now: t0).isEmpty)
        XCTAssertTrue(RouteHazards.parseGAIRMETs(json("[]"), now: t0).isEmpty)
        XCTAssertTrue(RouteHazards.parsePIREPs(json("[1,2]")).isEmpty)
    }

    // MARK: Words

    func testPlainWords() {
        let r = sigmet([Coord(lat: 0, lon: 0)])
        XCTAssertEqual(HazardText.levels(r), "Between 30,000 and 40,000 ft")
        XCTAssertEqual(HazardText.levels(pirep(Coord(lat: 0, lon: 0))), "At 35,000 ft")
        XCTAssertEqual(HazardText.levels(sigmet([], base: 0, top: 24_000)), "Up to 24,000 ft")
        XCTAssertNil(HazardText.levels(sigmet([], base: nil, top: nil)))
        XCTAssertEqual(HazardText.title(.turbulence, .severe), "Severe turbulence")
        XCTAssertEqual(HazardText.title(.icing, .moderate), "Moderate icing")
        let finding = RouteHazards.Finding(report: r, startMinutes: 70, durationMinutes: 20, fraction: 0.4, coord: Coord(lat: 0, lon: 0), distanceKm: 0)
        XCTAssertEqual(HazardText.timing(finding, takeoff: t0, now: now, airborne: false), "About 1h 10m after takeoff, for about 20m")
        XCTAssertEqual(HazardText.timing(finding, takeoff: t0, now: t0.addingTimeInterval(70 * 60), airborne: true), "On your route now, for about 20m")
        XCTAssertTrue(HazardText.detail(finding, place: "Denver", now: now).hasPrefix("Near Denver · Pilot warning"))
        // Never claims a smooth flight.
        for c in [RouteHazards.Coverage(gairmet: true, pireps: true), RouteHazards.Coverage(gairmet: false, pireps: false)] {
            XCTAssertFalse(HazardText.checked(c).lowercased().contains("smooth"))
        }
    }

    // MARK: Where the card goes

    func testCardShowsBeforeLandingOnly() {
        let f = flight()
        for ph in [FlightPhase.scheduled, .boarding, .enRoute] {
            XCTAssertTrue(DetailLayout.cards(for: ph, flight: f).contains(.hazards), "\(ph)")
        }
        for ph in [FlightPhase.landed, .arrived, .cancelled] {
            XCTAssertFalse(DetailLayout.cards(for: ph, flight: f).contains(.hazards), "\(ph)")
        }
        let air = DetailLayout.cards(for: .enRoute, flight: f)
        XCTAssertLessThan(air.firstIndex(of: .hazards)!, air.firstIndex(of: .milestones)!)
    }
}
