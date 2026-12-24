import XCTest
@testable import Contrail

final class SkyRouteLookupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)
    private let sfo = Coord(lat: 37.6188, lon: -122.3750)
    private let lax = Coord(lat: 33.9416, lon: -118.4085)
    private let sjc = Coord(lat: 37.3626, lon: -121.9290)
    private let nrt = Coord(lat: 35.7647, lon: 140.3864)
    private let las = Coord(lat: 36.0840, lon: -115.1537)

    private func plane(at c: Coord, track: Double? = nil, gs: Double? = nil, id: String = "a1b2c3") -> SkyPlane {
        SkyPlane(id: id, callsign: nil, registration: nil, typeCode: nil, coordinate: c, altitudeFt: 30_000, trackDeg: track,
                 groundSpeedKt: gs, onGround: false, reportedAt: now)
    }

    private func airport(_ code: String) throws -> AirportRef {
        try XCTUnwrap(AirportDatabase.shared.airport(code))
    }

    // MARK: Plausibility

    func testAPlaneOnTheGreatCircleIsOnTheRoute() {
        let p = GeoMath.interpolate(sfo, lax, 0.4)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: lax, plane: p), .plausible)
        // Flying towards the arrival airport at speed passes the heading test too.
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: lax, plane: p, trackDeg: GeoMath.bearing(p, lax), groundSpeedKt: 420),
                       .plausible)
        // Off to one side by a little still counts.
        let aside = GeoMath.destination(from: p, bearingDeg: GeoMath.bearing(p, lax) + 90, distanceKm: 40)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: lax, plane: aside), .plausible)
    }

    func testRoutesUnder30KmAreBadData() {
        let near = GeoMath.destination(from: sfo, bearingDeg: 90, distanceKm: 20)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: near, plane: sfo), .tooShort)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: sfo, plane: sfo), .tooShort)
    }

    func testAPlaneFarFromBothEndsIsOutOfReach() {
        // San Francisco to San Jose is about 50 km; a plane over Tokyo is nowhere near it.
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: sjc, plane: nrt), .outOfReach)
    }

    func testAPlaneOffTheGreatCircleIsOffTheCorridor() {
        // Over Las Vegas, about 670 km from San Francisco and 380 km from Los Angeles: within reach of San Francisco,
        // but the way round is nearly twice the 540 km route.
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: lax, plane: las), .offCorridor)
    }

    func testShortHopsGetFixedSlack() {
        // 50 km to the side of a 50 km hop is still within the 150 km of slack for turning onto and off it.
        let mid = GeoMath.interpolate(sfo, sjc, 0.5)
        let aside = GeoMath.destination(from: mid, bearingDeg: GeoMath.bearing(sfo, sjc) + 90, distanceKm: 50)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: sjc, plane: aside), .plausible)
    }

    func testFlyingAwayFromTheArrivalIsTheOtherLeg() {
        let p = GeoMath.interpolate(sfo, nrt, 0.3)
        let back = GeoMath.bearing(p, sfo)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: nrt, plane: p, trackDeg: back, groundSpeedKt: 480), .headingAway)
        // Slow, or without a track, the heading isn't judged.
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: nrt, plane: p, trackDeg: back, groundSpeedKt: 90), .plausible)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: nrt, plane: p, trackDeg: nil, groundSpeedKt: 480), .plausible)
        // Near an airport planes turn, so the heading isn't judged there either.
        let climbing = GeoMath.destination(from: sfo, bearingDeg: GeoMath.bearing(sfo, nrt), distanceKm: 40)
        XCTAssertEqual(SkyRouteCheck.verdict(from: sfo, to: nrt, plane: climbing, trackDeg: 120, groundSpeedKt: 250),
                       .plausible)
    }

    func testAngleBetweenBearings() {
        XCTAssertEqual(SkyRouteCheck.angleBetween(10, 350), 20, accuracy: 1e-9)
        XCTAssertEqual(SkyRouteCheck.angleBetween(350, 10), 20, accuracy: 1e-9)
        XCTAssertEqual(SkyRouteCheck.angleBetween(90, 270), 180, accuracy: 1e-9)
        XCTAssertEqual(SkyRouteCheck.angleBetween(-10, 10), 20, accuracy: 1e-9)
        XCTAssertEqual(SkyRouteCheck.angleBetween(45, 45), 0, accuracy: 1e-9)
    }

    func testTheLegThePlaneIsOn() throws {
        let sea = Coord(lat: 47.4502, lon: -122.3088)
        let p = GeoMath.interpolate(sfo, sea, 0.5)
        XCTAssertEqual(SkyRouteCheck.legIndex(stops: [lax, sfo, sea], plane: p), 1)
        XCTAssertEqual(SkyRouteCheck.legIndex(stops: [lax, sfo], plane: GeoMath.interpolate(lax, sfo, 0.5)), 0)
        XCTAssertNil(SkyRouteCheck.legIndex(stops: [sfo, sjc], plane: nrt))
        XCTAssertNil(SkyRouteCheck.legIndex(stops: [sfo], plane: sfo))

        let slc = try airport("SLC"), hnl = try airport("HNL")
        let over = GeoMath.interpolate(slc.coordinate, hnl.coordinate, 0.2)
        let leg = try XCTUnwrap(SkyRouteCheck.leg(stops: [slc, hnl], plane: plane(at: over, track: GeoMath.bearing(over, hnl.coordinate), gs: 440)))
        XCTAssertEqual(leg.from.code, "SLC")
        XCTAssertEqual(leg.to.code, "HNL")
        XCTAssertNil(SkyRouteCheck.leg(stops: [slc, hnl], plane: plane(at: nrt)))
    }

    // MARK: Requests

    func testOnlyICAOAddressesAreLookedUp() {
        XCTAssertEqual(SkyRouteParser.lookupHex("A4D5E6"), "a4d5e6")
        XCTAssertNil(SkyRouteParser.lookupHex("~a4d5e"))
        XCTAssertNil(SkyRouteParser.lookupHex("a4d5e"))
        XCTAssertNil(SkyRouteParser.lookupHex("a4d5g6"))
    }

    func testRequestURLs() {
        XCTAssertEqual(SkyRouteParser.adsbdbAircraftURL("a4d5e6")?.absoluteString, "https://api.adsbdb.com/v0/aircraft/a4d5e6")
    }

    // MARK: adsbdb aircraft

    func testReadsAnAdsbdbAircraft() throws {
        let json = """
        {"response":{"aircraft":{"type":"737-8 MAX","icao_type":"B38M","manufacturer":"Boeing","mode_s":"A7F001",
        "registration":"N8710M","registered_owner_country_iso_name":"US","registered_owner_country_name":"United States",
        "registered_owner_operator_flag_code":"SWA","registered_owner":"Southwest Airlines","url_photo":null,
        "url_photo_thumbnail":null}}}
        """
        let a = try XCTUnwrap(SkyRouteParser.aircraft(Data(json.utf8)))
        XCTAssertEqual(a.modelLine, "Boeing 737-8 MAX")
        XCTAssertEqual(a.operatorName, "Southwest Airlines")
        XCTAssertEqual(a.summary, "Boeing 737-8 MAX · Southwest Airlines")
        XCTAssertEqual(a.registration, "N8710M")
        XCTAssertEqual(a.icaoType, "B38M")
    }

    func testAircraftOwnerAndMakerAreReadWithCare() throws {
        // A bank or trust on the register isn't the airline flying it.
        let trust = """
        {"response":{"aircraft":{"type":"A321-211","manufacturer":"Airbus","registration":"N123AB",
        "registered_owner":"Wells Fargo Trust Company NA Trustee"}}}
        """
        let t = try XCTUnwrap(SkyRouteParser.aircraft(Data(trust.utf8)))
        XCTAssertNil(t.operatorName)
        XCTAssertEqual(t.summary, "Airbus A321-211")
        // The operator code wins over the owner when the directory knows it.
        let coded = SkyAircraftIdentity(manufacturer: "Airbus", model: "A321-211", icaoType: nil, registration: nil,
                                        owner: "Wells Fargo Trust Company NA Trustee", operatorCode: "DAL")
        XCTAssertEqual(coded.operatorName, "Delta Air Lines")
        // A model that already names the maker doesn't say it twice.
        let named = SkyAircraftIdentity(manufacturer: "Boeing", model: "Boeing 787-9", icaoType: nil, registration: nil,
                                        owner: nil, operatorCode: nil)
        XCTAssertEqual(named.summary, "Boeing 787-9")
        let makerOnly = SkyAircraftIdentity(manufacturer: "Cessna", model: nil, icaoType: nil, registration: nil,
                                            owner: nil, operatorCode: nil)
        XCTAssertEqual(makerOnly.modelLine, "Cessna")
    }

    func testAdsbdbWithoutAnAircraft() {
        XCTAssertNil(SkyRouteParser.aircraft(Data(#"{"response":"unknown aircraft"}"#.utf8)))
        XCTAssertNil(SkyRouteParser.aircraft(Data(#"{"response":{"aircraft":{"mode_s":"A7F001"}}}"#.utf8)))
        XCTAssertNil(SkyRouteParser.aircraft(Data("".utf8)))
    }

    func testOwnersThatReadAsLessors() {
        XCTAssertTrue(SkyRouteParser.looksLikeLessor("Bank of Utah Trustee"))
        XCTAssertTrue(SkyRouteParser.looksLikeLessor("Aircraft Leasing Ltd"))
        XCTAssertFalse(SkyRouteParser.looksLikeLessor("Southwest Airlines Co"))
    }

    // MARK: Screenshot runs

    func testSampleAircraftLookupNamesTheSamplePlane() throws {
        let delta = try XCTUnwrap(SkySample.planes(now: now).first { $0.callsign == "DAL481" })
        XCTAssertEqual(SkyDetailSample.identity(hex: delta.id)?.summary, "Airbus A321-211 · Delta Air Lines")
    }

    func testAircraftLineDropsTheAirlineTheTitleAlreadyNames() {
        let id = SkyAircraftIdentity(manufacturer: "Airbus", model: "A321-211", icaoType: "A321", registration: "N381DN",
                                     owner: "Delta Air Lines", operatorCode: nil)
        XCTAssertEqual(id.summary, "Airbus A321-211 · Delta Air Lines")
        XCTAssertEqual(id.summary(omittingAirline: "Delta Air Lines"), "Airbus A321-211")
        XCTAssertEqual(id.summary(omittingAirline: "delta air lines "), "Airbus A321-211")
        XCTAssertEqual(id.summary(omittingAirline: "United Airlines"), "Airbus A321-211 · Delta Air Lines")
        XCTAssertEqual(id.summary(omittingAirline: nil), id.summary)
        let onlyAirline = SkyAircraftIdentity(manufacturer: nil, model: nil, icaoType: nil, registration: nil,
                                              owner: "Delta Air Lines", operatorCode: nil)
        XCTAssertNil(onlyAirline.summary(omittingAirline: "Delta Air Lines"))
    }
}
