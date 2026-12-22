import XCTest
@testable import Contrail

final class SkyChartTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)
    private let here = Coord(lat: 37.7793, lon: -122.4193)

    private func plane(_ id: String = "a1b2c3", at c: Coord, ft: Double? = 10_000, track: Double? = 90,
                       gs: Double? = 360, vr: Double? = nil, type: String? = nil) -> SkyPlane {
        SkyPlane(id: id, callsign: nil, registration: nil, typeCode: type, coordinate: c, altitudeFt: ft,
                 trackDeg: track, groundSpeedKt: gs, onGround: false, reportedAt: now, verticalRateFpm: vr)
    }

    // MARK: Aircraft size

    func testCategoriesFromTypeCodes() {
        for t in ["B789", "B77W", "A359", "A388", "B744", "A333", "MD11", "A310"] {
            XCTAssertEqual(SkyAircraftCategory.of(typeCode: t), .widebody, t)
        }
        for t in ["B38M", "B739", "A321", "A20N", "A319", "B752", "BCS3", "MD88"] {
            XCTAssertEqual(SkyAircraftCategory.of(typeCode: t), .narrowbody, t)
        }
        for t in ["E75L", "CRJ9", "AT76", "DH8D", "E190", "GLF6", "C56X", "CL35", "BE40"] {
            XCTAssertEqual(SkyAircraftCategory.of(typeCode: t), .regional, t)
        }
        for t in ["C172", "PA28", "SR22", "DA40", "BE36", "R44", "C208", "PC12"] {
            XCTAssertEqual(SkyAircraftCategory.of(typeCode: t), .light, t)
        }
    }

    func testUnknownOrMissingTypeIsDrawnAsAnAirliner() {
        XCTAssertEqual(SkyAircraftCategory.of(typeCode: nil), .narrowbody)
        XCTAssertEqual(SkyAircraftCategory.of(typeCode: ""), .narrowbody)
        XCTAssertEqual(SkyAircraftCategory.of(typeCode: "ZZZZ"), .narrowbody)
        XCTAssertEqual(SkyAircraftCategory.of(typeCode: " b789 "), .widebody, "case and spaces don't matter")
    }

    func testBiggerCategoriesDrawBigger() {
        let sizes = SkyAircraftCategory.allCases.map(\.markerSize)
        XCTAssertEqual(sizes, sizes.sorted())
        XCTAssertEqual(Set(sizes).count, sizes.count)
    }

    func testSilhouettesAreSymmetricNoseUpAndInsideTheBox() {
        for c in SkyAircraftCategory.allCases {
            let o = SkySilhouette.outline(c)
            XCTAssertGreaterThan(o.count, 10)
            for p in o {
                XCTAssertTrue((-1...1).contains(p.x) && (-1...1).contains(p.y), "\(c) \(p)")
                XCTAssertTrue(o.contains { abs($0.x + p.x) < 1e-9 && abs($0.y - p.y) < 1e-9 }, "mirror of \(p) in \(c)")
            }
            let nose = o.min { $0.y < $1.y }!
            XCTAssertEqual(nose.x, 0, accuracy: 1e-9, "the nose is on the centre line, at the top")
            for b in SkySilhouette.pods(c) {
                XCTAssertTrue(b.x >= -1 && b.y >= -1 && b.x + b.w <= 1 && b.y + b.h <= 1, "\(c) pod \(b)")
            }
        }
        XCTAssertGreaterThan(SkySilhouette.outline(.widebody).map(\.x).max()!,
                             SkySilhouette.outline(.regional).map(\.x).max()!, "a twin-aisle has the wider wings")
    }

    // MARK: Sky colour

    func testPhasesFollowTheSun() {
        XCTAssertEqual(SkyPhase.of(sunElevationDeg: 40), .day)
        XCTAssertEqual(SkyPhase.of(sunElevationDeg: 3), .lowSun)
        XCTAssertEqual(SkyPhase.of(sunElevationDeg: -5), .twilight)
        XCTAssertEqual(SkyPhase.of(sunElevationDeg: -30), .night)
        XCTAssertEqual(SkyPhase.day.starFraction, 0)
        XCTAssertEqual(SkyPhase.night.starFraction, 1)
    }

    func testNightIsDarkerThanDayInBothAppearances() {
        for dark in [true, false] {
            let day = SkyChart.skyColors(.day, dark: dark), night = SkyChart.skyColors(.night, dark: dark)
            XCTAssertLessThan(night.zenith.luminance, day.zenith.luminance)
            XCTAssertLessThan(day.zenith.luminance, day.horizon.luminance, "lighter towards the horizon")
        }
        XCTAssertLessThan(SkyChart.skyColors(.day, dark: true).zenith.luminance,
                          SkyChart.skyColors(.night, dark: false).zenith.luminance, "dark appearance stays dark")
    }

    func testSunGlowPeaksAtSunsetAndIsGoneAtNight() {
        XCTAssertEqual(SkyChart.sunGlow(sunElevationDeg: -20), 0)
        XCTAssertEqual(SkyChart.sunGlow(sunElevationDeg: 2), 1)
        XCTAssertEqual(SkyChart.sunGlow(sunElevationDeg: -6), 0.5, accuracy: 1e-9)
        XCTAssertLessThan(SkyChart.sunGlow(sunElevationDeg: 50), SkyChart.sunGlow(sunElevationDeg: 10))
        XCTAssertGreaterThan(SkyChart.sunGlow(sunElevationDeg: 50), 0)
    }

    func testSunMatchesTheSolarMath() {
        let s = SkyChart.sun(observer: here, date: now)
        XCTAssertEqual(s.elevationDeg, SunMath.elevation(at: here, date: now), accuracy: 1e-9)
        XCTAssertEqual(s.azimuthDeg, GeoMath.bearing(here, SunMath.subsolarPoint(now)), accuracy: 1e-9)
        XCTAssertTrue((0..<360).contains(s.azimuthDeg))
    }

    func testStarsAreSteadyAndInsideTheSky() {
        let a = SkyChart.stars(count: 60), b = SkyChart.stars(count: 60)
        XCTAssertEqual(a.count, 60)
        XCTAssertEqual(a.map(\.point), b.map(\.point), "the same stars every frame")
        for s in a {
            XCTAssertLessThanOrEqual(s.point.x * s.point.x + s.point.y * s.point.y, 0.96 + 1e-9)
            XCTAssertTrue(s.size > 0 && s.brightness > 0 && s.brightness <= 1)
        }
        XCTAssertTrue(SkyChart.stars(count: 0).isEmpty)
    }

    // MARK: Height colours

    func testHeightColoursMatchTheBandsAndBlendBetween() {
        for dark in [true, false] {
            let stops = SkyChart.altitudeStops(dark: dark)
            let amber = stops[0].rgb, cyan = stops[2].rgb, violet = stops[4].rgb
            XCTAssertEqual(SkyChart.altitudeRGB(2_000, dark: dark), amber)
            XCTAssertEqual(SkyChart.altitudeRGB(17_000, dark: dark), cyan)
            XCTAssertEqual(SkyChart.altitudeRGB(35_000, dark: dark), violet)
            XCTAssertEqual(SkyChart.altitudeRGB(90_000, dark: dark), violet)
            XCTAssertEqual(SkyChart.altitudeRGB(-50, dark: dark), amber)
            let mid = SkyChart.altitudeRGB(10_000, dark: dark)
            XCTAssertEqual(mid, amber.mixed(with: cyan, 0.5))
        }
        XCTAssertNotEqual(SkyChart.altitudeRGB(nil, dark: true), SkyChart.altitudeRGB(2_000, dark: true))
    }

    func testDarkColoursMatchTheTheme() {
        XCTAssertEqual(SkyChart.altitudeRGB(0, dark: true), SkyRGB(hex: 0xFFB547))
        XCTAssertEqual(SkyRGB(hex: 0xFF8000), SkyRGB(1, 128.0 / 255, 0))
    }

    func testTrailHeightsLineUpWithTheChartPath() {
        let trail = [SkyTrailPoint(coordinate: here, altitudeFt: 5_000, at: now.addingTimeInterval(-20)),
                     SkyTrailPoint(coordinate: here, altitudeFt: 6_000, at: now.addingTimeInterval(-10))]
        XCTAssertEqual(SkyChart.trailAltitudes(trail, currentAltitudeFt: 7_000, includesCurrent: true), [5_000, 6_000, 7_000])
        XCTAssertEqual(SkyChart.trailAltitudes(trail, currentAltitudeFt: 7_000, includesCurrent: false), [5_000, 6_000])
    }

    // MARK: Line ahead

    func testAheadMovesAlongTheTrackForAMinute() throws {
        // 360 kt is 11.112 km a minute; 1,200 ft/min climbs 1,200 ft.
        let a = try XCTUnwrap(SkyChart.ahead(of: plane(at: here, vr: 1_200)))
        XCTAssertEqual(GeoMath.distanceKm(here, a.coordinate), 11.112, accuracy: 0.01)
        XCTAssertEqual(GeoMath.bearing(here, a.coordinate), 90, accuracy: 0.5)
        XCTAssertEqual(a.altitudeFt ?? 0, 11_200, accuracy: 0.01)
        XCTAssertNil(SkyChart.ahead(of: plane(at: here, track: nil)))
        XCTAssertNil(SkyChart.ahead(of: plane(at: here, gs: 0)))
    }

    func testAheadPointMovesOutTowardTheHorizonForAPlaneFlyingAway() throws {
        let start = GeoMath.destination(from: here, bearingDeg: 0, distanceKm: 3)
        let p = plane(at: start, track: 0)
        let now0 = SkyGeometry.chartPoint(bearingDeg: 0, elevationDeg: SkyGeometry.sighting(of: p, from: here).elevationDeg,
                                         heading: 0, radius: 100)
        let end = try XCTUnwrap(SkyChart.aheadPoint(of: p, observer: here, heading: 0, radius: 100))
        XCTAssertLessThan(end.y, now0.y, "further north is further up the chart")
        XCTAssertEqual(end.x, 0, accuracy: 0.5)
    }

    // MARK: Compass

    func testTicksEveryTenDegrees() {
        XCTAssertEqual(SkyChart.ticks.count, 36)
        XCTAssertEqual(SkyChart.ticks.filter { $0.kind == .cardinal }.map(\.deg), [0, 90, 180, 270])
        XCTAssertEqual(SkyChart.ticks.filter { $0.kind == .major }.map(\.deg), [30, 60, 120, 150, 210, 240, 300, 330])
        XCTAssertEqual(SkyChart.degreeLabel(30), "30")
        XCTAssertEqual(SkyChart.degreeLabel(300), "300")
        XCTAssertNil(SkyChart.degreeLabel(90), "north, east, south and west get letters")
        XCTAssertNil(SkyChart.degreeLabel(40))
    }

    func testFacingWedgeOpensFromTheCentreToTheTop() {
        let w = SkyChart.facingWedge(facing: 300, chartHeading: 300, radius: 100)
        XCTAssertEqual(w.first, SkyPoint(x: 0, y: 0))
        XCTAssertEqual(w.count, 12)
        let mid = w[6]
        XCTAssertEqual(mid.x, 0, accuracy: 1e-6)
        XCTAssertEqual(mid.y, -100, accuracy: 1e-6)
        XCTAssertLessThan(w[1].x, 0, "the wedge starts on your left")
        XCTAssertGreaterThan(w[11].x, 0)
    }

    // MARK: Map

    func testMapRegionCoversTheRange() {
        let r = SkyChart.mapRegion(around: here)
        XCTAssertEqual(r.center, here)
        XCTAssertGreaterThan(r.latSpan * 111.32 / 2, SkyChart.rangeKm)
        XCTAssertGreaterThan(r.lonSpan, r.latSpan, "longitude degrees are shorter away from the equator")
    }

    func testRangeRingsInEitherUnit() {
        XCTAssertEqual(SkyChart.rangeRingsKm(miles: false), [10, 20, 30, 40])
        let mi = SkyChart.rangeRingsKm(miles: true).map { $0 / 1.609_344 }
        XCTAssertEqual(mi.count, 5)
        for (got, want) in zip(mi, [5.0, 10, 15, 20, 25]) { XCTAssertEqual(got, want, accuracy: 1e-9) }
        XCTAssertTrue(SkyChart.rangeRingsKm(miles: false).allSatisfy { $0 < SkyChart.rangeKm })
    }

    func testMapPointScalesFromTheCentre() {
        let c = Coord(lat: 10, lon: 20)
        let mid = SkyChart.mapPoint(c, center: c, latSpan: 1, lonSpan: 2, width: 200, height: 100)
        XCTAssertEqual(mid, SkyPoint(x: 100, y: 50))
        let ne = SkyChart.mapPoint(Coord(lat: 10.5, lon: 21), center: c, latSpan: 1, lonSpan: 2, width: 200, height: 100)
        XCTAssertEqual(ne.x, 200, accuracy: 1e-9)
        XCTAssertEqual(ne.y, 0, accuracy: 1e-9)
        let across = SkyChart.mapPoint(Coord(lat: 0, lon: -179.5), center: Coord(lat: 0, lon: 179.5), latSpan: 2,
                                       lonSpan: 2, width: 100, height: 100)
        XCTAssertEqual(across.x, 100, accuracy: 1e-9, "wraps across the date line")
    }

    func testMapTrailEndsAtThePlaneAndFadesAtTheOldEnd() {
        let a = GeoMath.destination(from: here, bearingDeg: 270, distanceKm: 2)
        let b = GeoMath.destination(from: here, bearingDeg: 270, distanceKm: 1)
        let trail = [SkyTrailPoint(coordinate: a, altitudeFt: 9_000, at: now.addingTimeInterval(-20)),
                     SkyTrailPoint(coordinate: b, altitudeFt: 9_500, at: now.addingTimeInterval(-10))]
        let segs = SkyChart.mapTrail(trail, planeID: "x", current: here, currentAltitudeFt: 10_000)
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(segs.last?.to, here)
        XCTAssertEqual(segs.last?.altitudeFt, 10_000)
        XCTAssertEqual(segs.map(\.planeID), ["x", "x"])
        XCTAssertEqual(Set(segs.map(\.id)).count, 2)
        XCTAssertLessThan(segs[0].opacity, segs[1].opacity)
        XCTAssertTrue(SkyChart.mapTrail([], planeID: "x", current: here, currentAltitudeFt: nil).isEmpty)
    }

    // MARK: Side view

    func testSideViewPlacesByDistanceAndHeight() {
        let p = SkyChart.sideView(groundKm: SkyChart.rangeKm / 2, altitudeFt: 22_500)
        XCTAssertEqual(p.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(SkyChart.sideView(groundKm: 500, altitudeFt: 90_000), SkyPoint(x: 1, y: 1))
        XCTAssertEqual(SkyChart.sideView(groundKm: -1, altitudeFt: nil), SkyPoint(x: 0, y: 0))
    }

    // MARK: Labels

    private func item(_ id: String, _ x: Double, _ y: Double, w: Double = 50) -> SkyLabelLayout.Item {
        SkyLabelLayout.Item(id: id, anchor: SkyPoint(x: x, y: y), width: w, height: 16, markerRadius: 15)
    }

    private func box(_ i: SkyLabelLayout.Item, _ c: SkyPoint) -> SkyBox { SkyBox(center: c, w: i.width, h: i.height) }

    func testALoneLabelGoesUnderItsPlane() {
        let i = item("a", 0, 0)
        let placed = SkyLabelLayout.place([i])
        XCTAssertEqual(placed["a"], SkyLabelLayout.center(i, .below))
    }

    func testLabelsOfPlanesCloseTogetherDoNotOverlap() {
        let items = [item("a", 0, 0), item("b", 8, 6), item("c", -6, 10), item("d", 40, 0)]
        let placed = SkyLabelLayout.place(items)
        let boxes = items.compactMap { i in placed[i.id].map { box(i, $0) } }
        XCTAssertGreaterThanOrEqual(boxes.count, 2)
        for i in 0..<boxes.count {
            for j in (i + 1)..<boxes.count { XCTAssertFalse(boxes[i].intersects(boxes[j]), "\(i) and \(j) overlap") }
        }
        // And no label covers any plane.
        for b in boxes {
            for m in items { XCTAssertFalse(b.intersects(SkyBox(center: m.anchor, w: 30, h: 30))) }
        }
    }

    func testFirstItemKeepsItsLabelAndCrowdedOnesAreLeftOut() {
        // Planes stacked on one spot: the first is placed, and nothing overlaps however many there are.
        let items = (0..<20).map { item("p\($0)", 0, 0) }
        let placed = SkyLabelLayout.place(items)
        XCTAssertNotNil(placed["p0"])
        XCTAssertLessThan(placed.count, 20)
        let boxes = placed.map { id, c in box(items.first { $0.id == id }!, c) }
        for i in 0..<boxes.count {
            for j in (i + 1)..<boxes.count { XCTAssertFalse(boxes[i].intersects(boxes[j])) }
        }
    }

    func testLabelsStayInsideTheBoundsAndClearOfObstacles() {
        let bounds = SkyBox(x: 0, y: 0, w: 200, h: 200)
        // At the bottom edge the label can't go under, so it moves above or beside.
        let i = item("edge", 100, 190)
        let placed = SkyLabelLayout.place([i], bounds: bounds)
        let c = try? XCTUnwrap(placed["edge"])
        XCTAssertNotNil(c)
        if let c { XCTAssertTrue(bounds.contains(box(i, c))) }
        // An obstacle under the plane pushes the label elsewhere.
        let j = item("o", 100, 100)
        let under = box(j, SkyLabelLayout.center(j, .below))
        let moved = SkyLabelLayout.place([j], bounds: bounds, obstacles: [under])
        XCTAssertNotEqual(moved["o"], SkyLabelLayout.center(j, .below))
        if let m = moved["o"] { XCTAssertFalse(box(j, m).intersects(under)) }
    }

    func testFirstClearSkipsTakenAndOutOfBoundsSpots() {
        let spots = [SkyPoint(x: 0, y: 0), SkyPoint(x: 195, y: 100), SkyPoint(x: 100, y: 100)]
        let obstacle = SkyBox(center: SkyPoint(x: 0, y: 0), w: 20, h: 20)
        let bounds = SkyBox(x: 0, y: 0, w: 200, h: 200)
        XCTAssertEqual(SkyLabelLayout.firstClear(spots, w: 30, h: 16, obstacles: [obstacle], bounds: bounds), 2)
        XCTAssertEqual(SkyLabelLayout.firstClear(spots, w: 30, h: 16, obstacles: []), 0)
        XCTAssertNil(SkyLabelLayout.firstClear([SkyPoint(x: 0, y: 0)], w: 30, h: 16, obstacles: [obstacle]))
    }

    func testEstimatedWidthGrowsWithTheText() {
        XCTAssertLessThan(SkyLabelLayout.estimatedWidth(characters: 4), SkyLabelLayout.estimatedWidth(characters: 8))
        XCTAssertLessThan(SkyLabelLayout.estimatedWidth(characters: 6), SkyLabelLayout.estimatedWidth(characters: 6, extras: 2))
    }

    func testBoxesIntersectOnlyWhenTheyOverlap() {
        let a = SkyBox(x: 0, y: 0, w: 10, h: 10)
        XCTAssertTrue(a.intersects(SkyBox(x: 5, y: 5, w: 10, h: 10)))
        XCTAssertFalse(a.intersects(SkyBox(x: 10, y: 0, w: 10, h: 10)), "touching edges don't count")
        XCTAssertTrue(a.contains(SkyBox(x: 1, y: 1, w: 2, h: 2)))
        XCTAssertFalse(a.contains(SkyBox(x: 9, y: 9, w: 2, h: 2)))
        XCTAssertEqual(SkyBox(center: SkyPoint(x: 5, y: 5), w: 10, h: 10), a)
    }

    // MARK: Map markers

    private func marker(_ id: String, _ x: Double, _ y: Double, r: Double = 16) -> SkyMapDeclutter.Marker {
        SkyMapDeclutter.Marker(id: id, anchor: SkyPoint(x: x, y: y), radius: r)
    }

    private func drawn(_ m: SkyMapDeclutter.Marker, _ offsets: [String: SkyPoint]) -> SkyPoint {
        let o = offsets[m.id] ?? SkyPoint(x: 0, y: 0)
        return SkyPoint(x: m.anchor.x + o.x, y: m.anchor.y + o.y)
    }

    func testMarkersApartAreLeftWhereTheyAre() {
        let markers = [marker("a", 50, 50), marker("b", 150, 50), marker("c", 50, 150)]
        XCTAssertTrue(SkyMapDeclutter.offsets(markers).isEmpty)
    }

    func testCrowdedMarkersArePushedApartAndTheFirstStaysPut() {
        // Three planes almost on one spot, as near the middle of the map: the selected one first.
        let markers = [marker("sel", 100, 100, r: 18), marker("b", 108, 104), marker("c", 102, 116, r: 12),
                       marker("d", 100, 100)]
        let offsets = SkyMapDeclutter.offsets(markers)
        XCTAssertNil(offsets["sel"], "the selected plane never moves")
        for i in 0..<markers.count {
            for j in (i + 1)..<markers.count {
                let a = markers[i], b = markers[j]
                XCTAssertTrue(SkyMapDeclutter.clear(drawn(a, offsets), a.radius, drawn(b, offsets), b.radius),
                              "\(a.id) and \(b.id) still overlap")
            }
        }
        for m in markers {
            let o = offsets[m.id] ?? SkyPoint(x: 0, y: 0)
            XCTAssertLessThanOrEqual(hypot(o.x, o.y), (SkyMapDeclutter.reach.last ?? 0) * m.radius + 1e-9)
        }
        XCTAssertEqual(SkyMapDeclutter.offsets(markers), offsets, "the same answer every time, so nothing jitters")
    }

    func testAPartlyOverlappingMarkerMovesAwayFromTheOther() {
        let offsets = SkyMapDeclutter.offsets([marker("a", 100, 100), marker("b", 120, 100)])
        let o = try? XCTUnwrap(offsets["b"])
        XCTAssertNotNil(o)
        if let o { XCTAssertGreaterThan(o.x, 0, "pushed on out to the right") }
    }

    func testNudgedMarkersStayInsideTheBoundsAndOffYourSpot() {
        let bounds = SkyBox(x: 0, y: 0, w: 200, h: 200)
        let you = (center: SkyPoint(x: 100, y: 100), radius: 11.0)
        let markers = [marker("a", 100, 100), marker("edge", 190, 190), marker("edge2", 188, 186)]
        let offsets = SkyMapDeclutter.offsets(markers, bounds: bounds, obstacles: [you])
        XCTAssertNil(offsets["edge"], "a plane near the edge that overlaps nothing isn't moved")
        XCTAssertNotNil(offsets["edge2"])
        for m in markers {
            let p = drawn(m, offsets)
            XCTAssertTrue(SkyMapDeclutter.clear(p, m.radius, you.center, you.radius), "\(m.id) covers your spot")
            if m.id != "edge" {
                XCTAssertTrue(bounds.contains(SkyBox(center: p, w: m.radius * 2, h: m.radius * 2)), "\(m.id) off screen")
            }
        }
    }

    func testMarkersThatOnlyJustTouchAreMovedToAClearGap() {
        // 27 points apart with radii of 12: their circles touch with no room between, so the second moves.
        let a = marker("a", 100, 100, r: 12), b = marker("b", 127, 100, r: 12)
        let offsets = SkyMapDeclutter.offsets([a, b])
        XCTAssertNotNil(offsets["b"])
        let gap = hypot(drawn(b, offsets).x - 100, drawn(b, offsets).y - 100) - 24
        XCTAssertGreaterThanOrEqual(gap, SkyMapDeclutter.gap - 1e-6)
        XCTAssertGreaterThanOrEqual(SkyMapDeclutter.gap, 5, "a clear gap, not a hairline")
    }

    func testEvenTheSelectedPlaneMovesOffYourSpot() {
        let you = (center: SkyPoint(x: 100, y: 100), radius: SkyMapDeclutter.youRadius(facing: true))
        let sel = marker("sel", 112, 96, r: 21)
        let offsets = SkyMapDeclutter.offsets([sel], obstacles: [you])
        let p = drawn(sel, offsets)
        XCTAssertTrue(SkyMapDeclutter.clear(p, sel.radius, you.center, you.radius))
        XCTAssertGreaterThan(p.x, 112, "pushed on out, away from you")
        XCTAssertGreaterThanOrEqual(SkyMapDeclutter.youRadius(facing: true) + SkyMapDeclutter.gap, 19,
                                    "clear of the facing arrow's tip")
    }

    func testACrowdThatCannotAllClearStaysOnScreen() {
        // Five planes on one spot in a box too small for them all: each that moves stays on screen.
        let bounds = SkyBox(x: 0, y: 0, w: 90, h: 90)
        let markers = (0..<5).map { marker("m\($0)", 45, 45, r: 16) }
        let offsets = SkyMapDeclutter.offsets(markers, bounds: bounds)
        for m in markers where offsets[m.id] != nil {
            XCTAssertTrue(bounds.contains(SkyBox(center: drawn(m, offsets), w: 32, h: 32)), m.id)
        }
        XCTAssertGreaterThan(offsets.count, 0)
    }

    func testTheSampleMapKeepsEveryMarkerApartAndOffYourSpotWithLabelsClear() {
        // The sample sky on a phone-sized map at about the scale it opens at, the plane ahead of you first.
        let w = 370.0, h = 440.0, pointsPerKm = 3.5
        let latSpan = h / pointsPerKm / 111.32
        let lonSpan = w / pointsPerKm / (111.32 * cos(SkySample.observer.lat * .pi / 180))
        func project(_ c: Coord) -> SkyPoint {
            SkyChart.mapPoint(c, center: SkySample.observer, latSpan: latSpan, lonSpan: lonSpan, width: w, height: h)
        }
        let sightings = SkySample.sightings(now: now)
        let focus: SkySighting? = SkyGeometry.ahead(sightings, heading: SkySample.heading)
        XCTAssertNotNil(focus)
        let ordered = sightings.filter { $0.id == focus?.id } + sightings.filter { $0.id != focus?.id }
        let markers: [SkyMapDeclutter.Marker] = ordered.map { s in
            SkyMapDeclutter.Marker(id: s.id, anchor: project(s.plane.coordinate),
                                   radius: SkyMapDeclutter.markerRadius(typeCode: s.plane.typeCode,
                                                                        focused: s.id == focus?.id))
        }
        let youPoint = project(SkySample.observer)
        let you = (center: youPoint, radius: SkyMapDeclutter.youRadius(facing: true))
        let bounds = SkyBox(x: 0, y: 0, w: w, h: h)
        let offsets = SkyMapDeclutter.offsets(markers, bounds: bounds, obstacles: [you])
        XCTAssertFalse(offsets.isEmpty, "the planes near you are crowded at this scale")
        let spots = markers.map { drawn($0, offsets) }
        for i in 0..<markers.count {
            XCTAssertTrue(SkyMapDeclutter.clear(spots[i], markers[i].radius, you.center, you.radius),
                          "\(markers[i].id) sits on your spot")
            for j in (i + 1)..<markers.count {
                XCTAssertTrue(SkyMapDeclutter.clear(spots[i], markers[i].radius, spots[j], markers[j].radius),
                              "\(markers[i].id) touches \(markers[j].id)")
            }
        }

        // Callsigns beside the moved markers, as the map places them: none covers a marker or your spot.
        var items: [SkyLabelLayout.Item] = []
        for (i, s) in ordered.enumerated() {
            let text: String = s.plane.callsign ?? s.id
            let width: Double = SkyLabelLayout.estimatedWidth(characters: text.count, extras: 2)
            let radius: Double = markers[i].radius + SkyMapDeclutter.labelPadding
            items.append(SkyLabelLayout.Item(id: s.id, anchor: spots[i], width: width, height: 16, markerRadius: radius))
        }
        let youBox = SkyBox(center: youPoint, w: you.radius * 2, h: you.radius * 2)
        let labels = SkyLabelLayout.place(items, bounds: bounds, obstacles: [youBox])
        XCTAssertNotNil(focus.flatMap { labels[$0.id] }, "the plane ahead keeps its callsign")
        for (id, c) in labels {
            guard let item = items.first(where: { $0.id == id }) else {
                XCTFail("\(id) isn't a plane")
                continue
            }
            let box = SkyBox(center: c, w: item.width, h: item.height)
            XCTAssertFalse(box.intersects(youBox), "\(id)'s callsign covers your spot")
            for (m, p) in zip(markers, spots) {
                let r = m.radius + SkyMapDeclutter.labelPadding
                XCTAssertFalse(box.intersects(SkyBox(center: p, w: r * 2, h: r * 2)), "\(id)'s callsign covers \(m.id)")
            }
        }
    }

    // MARK: Sample

    func testSampleSkyHasEverySizeOfPlane() {
        let cats = Set(SkySample.planes(now: now).map { SkyAircraftCategory.of(typeCode: $0.typeCode) })
        XCTAssertEqual(cats, Set(SkyAircraftCategory.allCases))
    }
}
