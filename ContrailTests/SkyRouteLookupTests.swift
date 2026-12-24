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

    func testOnlyAirlineCallsignsAreLookedUp() {
        XCTAssertEqual(SkyRouteParser.lookupCallsign(" dal481 "), "DAL481")
        XCTAssertEqual(SkyRouteParser.lookupCallsign("SWA2210"), "SWA2210")
        XCTAssertEqual(SkyRouteParser.lookupCallsign("BAW12A"), "BAW12A")
        XCTAssertNil(SkyRouteParser.lookupCallsign("N172SF"), "a registration")
        XCTAssertNil(SkyRouteParser.lookupCallsign("DAL"))
        XCTAssertNil(SkyRouteParser.lookupCallsign("DAL4812345"))
        XCTAssertNil(SkyRouteParser.lookupCallsign("DAL/481"))
        XCTAssertNil(SkyRouteParser.lookupCallsign(nil))
    }

    func testOnlyICAOAddressesAreLookedUp() {
        XCTAssertEqual(SkyRouteParser.lookupHex("A4D5E6"), "a4d5e6")
        XCTAssertNil(SkyRouteParser.lookupHex("~a4d5e"))
        XCTAssertNil(SkyRouteParser.lookupHex("a4d5e"))
        XCTAssertNil(SkyRouteParser.lookupHex("a4d5g6"))
    }

    func testRequestURLs() {
        XCTAssertEqual(SkyRouteParser.adsbdbRouteURL("DAL481")?.absoluteString, "https://api.adsbdb.com/v0/callsign/DAL481")
        XCTAssertEqual(SkyRouteParser.hexdbRouteURL("DAL481")?.absoluteString, "https://hexdb.io/api/v1/route/callsign/DAL481")
        XCTAssertEqual(SkyRouteParser.adsbdbAircraftURL("a4d5e6")?.absoluteString, "https://api.adsbdb.com/v0/aircraft/a4d5e6")
    }

    // MARK: adsbdb routes

    private let adsbdbRoute = """
    {"response":{"flightroute":{"callsign":"DAL481","callsign_icao":"DAL481","callsign_iata":"DL481",
    "airline":{"name":"Delta Air Lines","icao":"DAL","iata":"DL","country":"United States","country_iso":"US","callsign":"DELTA"},
    "origin":{"country_iso_name":"US","country_name":"United States","elevation":4227,"iata_code":"SLC","icao_code":"KSLC",
    "latitude":40.785749,"longitude":-111.979746,"municipality":"Salt Lake City","name":"Salt Lake City International Airport"},
    "destination":{"country_iso_name":"US","country_name":"United States","elevation":13,"iata_code":"HNL","icao_code":"PHNL",
    "latitude":21.32062,"longitude":-157.924228,"municipality":"Honolulu","name":"Daniel K Inouye International Airport"}}}}
    """

    func testReadsAnAdsbdbRoute() throws {
        let r = try XCTUnwrap(SkyRouteParser.adsbdbRoute(Data(adsbdbRoute.utf8), callsign: "DAL481"))
        XCTAssertEqual(r.stops.map(\.code), ["SLC", "HNL"])
        XCTAssertEqual(r.airlineName, "Delta Air Lines")
        XCTAssertEqual(r.flightNumber, "DL 481")
        XCTAssertEqual(r.callsign, "DAL481")
        XCTAssertEqual(r.source, .adsbdb)
        XCTAssertEqual(r.origin?.code, "SLC")
        XCTAssertEqual(r.destination?.code, "HNL")
    }

    func testReadsAnAdsbdbRouteWithAStopOnTheWay() throws {
        let json = """
        {"response":{"flightroute":{"callsign":"SWA1234",
        "origin":{"iata_code":"OAK","icao_code":"KOAK","latitude":37.72,"longitude":-122.22},
        "midpoint":{"iata_code":"LAS","icao_code":"KLAS","latitude":36.08,"longitude":-115.15},
        "destination":{"iata_code":"DEN","icao_code":"KDEN","latitude":39.86,"longitude":-104.67}}}}
        """
        let r = try XCTUnwrap(SkyRouteParser.adsbdbRoute(Data(json.utf8), callsign: "SWA1234"))
        XCTAssertEqual(r.stops.map(\.code), ["OAK", "LAS", "DEN"])
        XCTAssertNil(r.airlineName)
        XCTAssertNil(r.flightNumber)
    }

    func testPlacesAnAirportMissingFromTheListByWhatAdsbdbSends() throws {
        let json = """
        {"response":{"flightroute":{"callsign":"DAL481",
        "origin":{"iata_code":"SLC","icao_code":"KSLC","latitude":"40.785749","longitude":"-111.979746"},
        "destination":{"icao_code":"XZZQ","name":"Somewhere Field","municipality":"Somewhere","latitude":"45.5","longitude":"-100.25"}}}}
        """
        let r = try XCTUnwrap(SkyRouteParser.adsbdbRoute(Data(json.utf8), callsign: "DAL481"))
        XCTAssertEqual(r.stops.map(\.code), ["SLC", "XZZQ"])
        XCTAssertEqual(r.stops[1].lat, 45.5, accuracy: 1e-9)
        XCTAssertEqual(r.stops[1].lon, -100.25, accuracy: 1e-9)
        XCTAssertEqual(r.stops[1].city, "Somewhere")

        // With no position to place it by, the route is dropped.
        let unplaced = """
        {"response":{"flightroute":{"origin":{"iata_code":"SLC"},"destination":{"icao_code":"XZZQ"}}}}
        """
        XCTAssertNil(SkyRouteParser.adsbdbRoute(Data(unplaced.utf8), callsign: "DAL481"))
    }

    func testAdsbdbWithoutARoute() {
        XCTAssertNil(SkyRouteParser.adsbdbRoute(Data(#"{"response":"unknown callsign"}"#.utf8), callsign: "DAL481"))
        XCTAssertNil(SkyRouteParser.adsbdbRoute(Data(#"{"response":{"flightroute":null}}"#.utf8), callsign: "DAL481"))
        XCTAssertNil(SkyRouteParser.adsbdbRoute(Data("not json".utf8), callsign: "DAL481"))
        // The same airport at both ends isn't a route.
        let same = """
        {"response":{"flightroute":{"origin":{"iata_code":"SFO"},"destination":{"icao_code":"KSFO"}}}}
        """
        XCTAssertNil(SkyRouteParser.adsbdbRoute(Data(same.utf8), callsign: "DAL481"))
    }

    // MARK: hexdb routes

    func testReadsAHexdbRoute() throws {
        let r = try XCTUnwrap(SkyRouteParser.hexdbRoute(Data(#"{"flight":"BAW112","route":"KJFK-EGLL","updatetime":1712345678}"#.utf8),
                                                       callsign: "BAW112"))
        XCTAssertEqual(r.stops.map(\.code), ["JFK", "LHR"])
        XCTAssertEqual(r.callsign, "BAW112")
        XCTAssertEqual(r.source, .hexdb)
        XCTAssertNil(r.airlineName)

        let multi = try XCTUnwrap(SkyRouteParser.hexdbRoute(Data(#"{"route":"KLAX-KSFO-KSEA"}"#.utf8), callsign: "ASA1"))
        XCTAssertEqual(multi.stops.map(\.code), ["LAX", "SFO", "SEA"])
        XCTAssertEqual(multi.callsign, "ASA1")
    }

    func testHexdbWithoutARoute() {
        XCTAssertNil(SkyRouteParser.hexdbRoute(Data(#"{"route":"KJFK-XZZQ"}"#.utf8), callsign: "BAW112"), "a code not in the list")
        XCTAssertNil(SkyRouteParser.hexdbRoute(Data(#"{"route":"KJFK"}"#.utf8), callsign: "BAW112"))
        XCTAssertNil(SkyRouteParser.hexdbRoute(Data(#"{"route":"KJFK-KJFK"}"#.utf8), callsign: "BAW112"))
        XCTAssertNil(SkyRouteParser.hexdbRoute(Data(#"{"status":"404","error":"Route not found."}"#.utf8), callsign: "BAW112"))
        XCTAssertNil(SkyRouteParser.hexdbRoute(Data("[]".utf8), callsign: "BAW112"))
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

    func testFlightNumbersAndOwners() {
        XCTAssertEqual(SkyRouteParser.displayFlightNumber("DL481"), "DL 481")
        XCTAssertEqual(SkyRouteParser.displayFlightNumber("B6 123"), "B6 123")
        XCTAssertEqual(SkyRouteParser.displayFlightNumber("U21234"), "U2 1234")
        XCTAssertNil(SkyRouteParser.displayFlightNumber("DLX"))
        XCTAssertNil(SkyRouteParser.displayFlightNumber("D"))
        XCTAssertNil(SkyRouteParser.displayFlightNumber(nil))
        XCTAssertTrue(SkyRouteParser.looksLikeLessor("Bank of Utah Trustee"))
        XCTAssertTrue(SkyRouteParser.looksLikeLessor("Aircraft Leasing Ltd"))
        XCTAssertFalse(SkyRouteParser.looksLikeLessor("Southwest Airlines Co"))
    }

    // MARK: Screenshot runs

    func testSampleLookupsFitTheSamplePlanes() throws {
        let planes = SkySample.planes(now: now)
        let delta = try XCTUnwrap(planes.first { $0.callsign == "DAL481" })
        let listed = try XCTUnwrap(SkyDetailSample.lookedUpRoute(callsign: "DAL481"))
        let leg = try XCTUnwrap(SkyRouteCheck.leg(stops: listed.stops, plane: delta))
        XCTAssertEqual(leg.from.code, "SLC")
        XCTAssertEqual(leg.to.code, "HNL")
        let sighting = try XCTUnwrap(SkySample.sightings(now: now).first { $0.plane.callsign == "DAL481" })
        let route = try XCTUnwrap(SkyDetailRoute.make(lookedUp: listed, sighting: sighting, history: []))
        XCTAssertEqual(route.source, .adsbdb)
        XCTAssertGreaterThan(route.split.progress, 0.1)
        XCTAssertLessThan(route.split.progress, 0.3)

        // ASA331's listed route doesn't fit where it is; SWA2210 has none.
        let alaska = try XCTUnwrap(planes.first { $0.callsign == "ASA331" })
        let wrong = try XCTUnwrap(SkyDetailSample.lookedUpRoute(callsign: "ASA331"))
        XCTAssertNil(SkyRouteCheck.leg(stops: wrong.stops, plane: alaska))
        XCTAssertNil(SkyDetailSample.lookedUpRoute(callsign: "SWA2210"))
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
