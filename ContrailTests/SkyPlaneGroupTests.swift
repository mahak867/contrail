import XCTest
@testable import Contrail

final class SkyPlaneGroupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)

    private func group(_ type: String? = nil, category: String? = nil, flags: Int? = nil,
                       callsign: String? = nil) -> SkyPlaneGroup {
        SkyPlaneGroup.of(typeCode: type, emitterCategory: category, dbFlags: flags, callsign: callsign)
    }

    private func plane(_ id: String, type: String? = nil, category: String? = nil, flags: Int? = nil,
                       callsign: String? = nil) -> SkyPlane {
        SkyPlane(id: id, callsign: callsign, registration: nil, typeCode: type, coordinate: Coord(lat: 37.8, lon: -122.4),
                 altitudeFt: 10_000, trackDeg: 90, groundSpeedKt: 300, onGround: false, reportedAt: now,
                 emitterCategory: category, dbFlags: flags)
    }

    private func sighting(_ p: SkyPlane) -> SkySighting {
        SkySighting(plane: p, groundKm: 5, slantKm: 6, bearingDeg: 90, elevationDeg: 30, route: nil, airlineName: nil)
    }

    // MARK: Classifier

    func testMilitaryFlagTypeOrCallsignWinsOverEverythingElse() {
        XCTAssertEqual(group("B738", category: "A3", flags: 1, callsign: "UAL1"), .military, "adsb.fi's military bit")
        XCTAssertEqual(group(flags: 9), .military, "military with LADD set too")
        XCTAssertEqual(group("B738", flags: 2, callsign: "UAL1"), .airliner, "interesting isn't military")
        XCTAssertEqual(group("C17"), .military)
        XCTAssertEqual(group("K35R", category: "A5"), .military)
        XCTAssertEqual(group("UH60", category: "A7"), .military, "a military helicopter counts as military")
        XCTAssertEqual(group(callsign: "RCH871"), .military)
        XCTAssertEqual(group(callsign: "REACH12"), .military)
        XCTAssertNotEqual(group(callsign: "RCHX"), .military, "a prefix without a number")
    }

    func testHelicoptersFromCategoryOrType() {
        XCTAssertEqual(group(category: "A7"), .helicopter)
        XCTAssertEqual(group(category: " a7 "), .helicopter, "trimmed and upper-cased")
        for t in ["EC35", "R44", "B407", "A139", "S76", "AS50", "H145"] {
            XCTAssertEqual(group(t), .helicopter, t)
        }
    }

    func testBusinessJetsFromTypeOrOperator() {
        for t in ["GLF6", "C56X", "CL35", "E55P", "FA7X", "LJ45", "GLEX", "PC24", "C25B"] {
            XCTAssertEqual(group(t), .business, t)
        }
        XCTAssertEqual(group(callsign: "EJA512"), .business, "NetJets files like an airline")
        XCTAssertEqual(group(category: "A2", callsign: "LXJ418"), .business)
    }

    func testAirlinersAndPrivatePlanesFromTheTypeSize() {
        for t in ["B789", "B38M", "A321", "E75L", "CRJ9", "DH8D", "AT76", "A388"] {
            XCTAssertEqual(group(t), .airliner, t)
        }
        for t in ["C172", "PA28", "SR22", "PC12", "C208", "DA40"] {
            XCTAssertEqual(group(t), .privateLight, t)
        }
    }

    func testUnknownTypesFallBackToTheEmitterCategoryThenTheCallsign() {
        XCTAssertEqual(group("ZZZZ", category: "A3"), .airliner)
        XCTAssertEqual(group("ZZZZ", category: "A5"), .airliner)
        XCTAssertEqual(group(category: "A1"), .privateLight)
        XCTAssertEqual(group(category: "B1"), .privateLight, "a glider")
        XCTAssertEqual(group(category: "A2", callsign: "SKW5521"), .airliner, "small airliner under an airline code")
        XCTAssertEqual(group(category: "A2", callsign: "N425RS"), .privateLight)
        XCTAssertEqual(group(category: "B6"), .other, "a drone")
        XCTAssertEqual(group(callsign: "UAL1544"), .airliner)
        XCTAssertEqual(group(callsign: "N172SF"), .privateLight)
        XCTAssertEqual(group(callsign: "GABCD"), .privateLight, "a registration with the dash taken out")
        XCTAssertEqual(group(), .other, "nothing to go by")
    }

    func testCallsignShapes() {
        XCTAssertEqual(SkyPlaneGroup.airlineDesignator("UAL1544"), "UAL")
        XCTAssertNil(SkyPlaneGroup.airlineDesignator("N172SF"))
        XCTAssertNil(SkyPlaneGroup.airlineDesignator("UAL"))
        XCTAssertNil(SkyPlaneGroup.airlineDesignator("GABCD"))
        XCTAssertTrue(SkyPlaneGroup.looksLikeRegistration("N172SF"))
        XCTAssertTrue(SkyPlaneGroup.looksLikeRegistration("DEMKG"))
        XCTAssertFalse(SkyPlaneGroup.looksLikeRegistration("UAL1544"))
        XCTAssertFalse(SkyPlaneGroup.looksLikeRegistration("N1"))
    }

    // MARK: Parser

    func testParserReadsTheEmitterCategoryAndDatabaseFlags() throws {
        let j = try JSONSerialization.jsonObject(with: Data(#"""
        {"ac":[{"hex":"ae5c21","flight":"RCH871 ","t":"C17","alt_baro":18000,"lat":37.75,"lon":-122.80,"category":"a5",
                "dbFlags":1,"seen_pos":1},
               {"hex":"a3b7c8","flight":"N135LF","t":"EC35","alt_baro":1500,"lat":37.72,"lon":-122.33,"category":"A7",
                "seen_pos":1},
               {"hex":"a1c0d2","flight":"UAL1545","alt_baro":6000,"lat":37.86,"lon":-122.31,"category":"",
                "dbFlags":-4,"seen_pos":1}],
         "now":1766233200000}
        """#.utf8))
        let planes = SkyParser.planes(from: j, received: now)
        XCTAssertEqual(planes.map(\.emitterCategory), ["A5", "A7", nil])
        XCTAssertEqual(planes.map(\.dbFlags), [1, nil, nil])
        XCTAssertEqual(planes.map { SkyPlaneGroup.of($0) }, [.military, .helicopter, .airliner])
    }

    func testPlanesBuiltWithoutTheNewFieldsLeaveThemEmpty() {
        let p = SkyPlane(id: "a1", callsign: nil, registration: nil, typeCode: nil, coordinate: Coord(lat: 0, lon: 1),
                         altitudeFt: nil, trackDeg: nil, groundSpeedKt: nil, onGround: false, reportedAt: now)
        XCTAssertNil(p.emitterCategory)
        XCTAssertNil(p.dbFlags)
    }

    // MARK: Filter

    func testChipsShowOnlyTheKindsPresentWithTheirCounts() {
        let planes = [plane("a", type: "B789"), plane("b", type: "B38M"), plane("c", category: "A7"),
                      plane("d", flags: 1), plane("e", category: "B6")]
        let counts = SkyPlaneFilter.counts(planes)
        XCTAssertEqual(counts[.airliner], 2)
        XCTAssertEqual(counts[.helicopter], 1)
        XCTAssertEqual(counts[.military], 1)
        XCTAssertEqual(counts[.other], 1)
        XCTAssertNil(counts[.business])
        XCTAssertEqual(SkyPlaneFilter.chips(counts), [.airliner, .helicopter, .military], "in order, no chip for other")
    }

    func testNoChipsWhenOnlyOneKindIsAbout() {
        let counts = SkyPlaneFilter.counts([plane("a", type: "B789"), plane("b", type: "A321")])
        XCTAssertTrue(SkyPlaneFilter.chips(counts).isEmpty)
        XCTAssertTrue(SkyPlaneFilter.chips([:]).isEmpty)
        XCTAssertNil(SkyPlaneFilter.effective(.airliner, counts: counts), "one kind: all planes show anyway")
    }

    func testThePickFiltersAndFallsBackToAllWhenThatKindHasGone() {
        let all = [plane("a", type: "B789"), plane("b", category: "A7"), plane("c", type: "C172")].map { sighting($0) }
        let counts = SkyPlaneFilter.counts(all.map(\.plane))
        XCTAssertEqual(SkyPlaneFilter.effective(.helicopter, counts: counts), .helicopter)
        XCTAssertEqual(SkyPlaneFilter.apply(all, group: .helicopter).map(\.id), ["b"])
        XCTAssertEqual(SkyPlaneFilter.apply(all, group: nil).map(\.id), ["a", "b", "c"])
        XCTAssertNil(SkyPlaneFilter.effective(.military, counts: counts), "no military planes about: show them all")
        XCTAssertNil(SkyPlaneFilter.effective(nil, counts: counts))
    }

    func testSampleSkyHasAHelicopterAndAMilitaryPlaneForTheChips() {
        let planes = SkySample.planes(now: now)
        let counts = SkyPlaneFilter.counts(planes)
        XCTAssertEqual(counts[.military], 1)
        XCTAssertEqual(counts[.helicopter], 1)
        let chips = SkyPlaneFilter.chips(counts)
        XCTAssertTrue(chips.contains(.airliner))
        XCTAssertTrue(chips.contains(.privateLight))
        XCTAssertTrue(chips.contains(.helicopter))
        XCTAssertTrue(chips.contains(.military))
        XCTAssertEqual(planes.first { SkyPlaneGroup.of($0) == .military }?.callsign, "RCH871")
    }

    func testChipWordsAreSet() {
        for g in SkyPlaneGroup.allCases {
            XCTAssertFalse(SkyText.group(g).isEmpty)
        }
        XCTAssertTrue(SkyText.filterSpoken("Helicopters", count: 2).contains("2"))
        XCTAssertNotEqual(SkyText.legendSpoken(military: true), SkyText.legendSpoken(military: false))
    }
}
