import XCTest
@testable import Contrail

private let JFK = AirportRef(iata: "JFK", icao: "KJFK", name: "John F. Kennedy", city: "New York", country: "US",
                             lat: 40.64, lon: -73.78, tz: "America/New_York")
private let LHR = AirportRef(iata: "LHR", icao: "EGLL", name: "Heathrow", city: "London", country: "GB",
                             lat: 51.47, lon: -0.45, tz: "Europe/London")

/// 2025-12-13 18:00 and 2025-12-14 06:00 UTC.
private let dec13_1800 = Date(timeIntervalSince1970: 1_765_648_800)
private let dec14_0600 = Date(timeIntervalSince1970: 1_765_692_000)

final class NOTAMDecoderTests: XCTestCase {
    func testRunwayClosure() throws {
        let n = try XCTUnwrap(NOTAMDecoder.decode("RWY 09L/27R CLSD"))
        XCTAssertEqual(n.text, "Runway 09L/27R is closed")
        XCTAssertEqual(n.kind, .runwayClosed)
        XCTAssertEqual(n.severity, .closure)
        XCTAssertEqual(NOTAMDecoder.decode("RWY 09L/27R AND RWY 09R/27L CLOSED")?.text, "Runways 09L/27R and 09R/27L are closed")
        XCTAssertEqual(NOTAMDecoder.decode("E) RWY 09L/27R CLSD DUE WIP")?.text, "Runway 09L/27R is closed for works")
        XCTAssertEqual(NOTAMDecoder.decode("AD CLSD")?.text, "The airport is closed")
    }

    func testPartialAndScheduledRunwayClosures() {
        let partial = NOTAMDecoder.decode("RWY 27 FIRST 300M CLSD")
        XCTAssertEqual(partial?.kind, .runwayRestricted)
        XCTAssertEqual(partial?.severity, .caution)
        XCTAssertEqual(NOTAMDecoder.decode("RWY 13/31 CLSD TO ACFT WINGSPAN MORE THAN 36M")?.kind, .runwayRestricted)
        // The daily schedule sits in the D) field of an ICAO NOTAM.
        XCTAssertEqual(NOTAMDecoder.decode("A) EGLL B) 2512131800 C) 2512310000 D) DLY 2200-0600 E) RWY 09/27 CLSD")?.text,
                       "Runway 09/27 is closed 22:00–06:00 UTC during this period")
    }

    func testILSOutage() throws {
        let n = try XCTUnwrap(NOTAMDecoder.decode("ILS RWY 27 U/S"))
        XCTAssertEqual(n.text, "The landing guidance (ILS) for runway 27 is out of service, so arrivals may be slower in bad weather")
        XCTAssertEqual(n.kind, .ils)
        XCTAssertEqual(n.severity, .outage)
        // FAA wording: NAV keyword, OTS, localizer out = whole ILS.
        XCTAssertEqual(NOTAMDecoder.decode("!JFK 12/346 JFK NAV ILS RWY 22L LOC OTS 2512131800-2512140600")?.text,
                       "The landing guidance (ILS) for runway 22L is out of service, so arrivals may be slower in bad weather")
        XCTAssertEqual(NOTAMDecoder.decode("GLIDE PATH RWY 27 UNSERVICEABLE")?.text,
                       "Part of the landing guidance (ILS) for runway 27 is out of service, so arrivals may be slower in bad weather")
    }

    func testOtherNoticesThatMatter() {
        XCTAssertEqual(NOTAMDecoder.decode("TWY K CLSD ACFT ON RWY 4L/22R MUST BACKTRACK")?.text,
                       "Taxiway K is closed, so planes may take longer to reach or leave the runway")
        XCTAssertEqual(NOTAMDecoder.decode("RWY 27 PAPI U/S")?.kind, .lighting)
        XCTAssertEqual(NOTAMDecoder.decode("VOR/DME LON U/S")?.text, "The VOR/DME navigation beacon is out of service, so some approaches may take longer")
        XCTAssertEqual(NOTAMDecoder.decode("AD HR SER 0600-2200")?.text,
                       "The airport is open only 06:00–22:00 UTC, so very early or late flights may be affected")
        XCTAssertEqual(NOTAMDecoder.decode("AD AP BIRD ACT")?.kind, .wildlife)
        XCTAssertEqual(NOTAMDecoder.decode("UAS ACTIVITY WI 2NM RADIUS OF AD SFC-400FT AGL")?.kind, .drones)
        XCTAssertEqual(NOTAMDecoder.decode("VOLCANIC ASH CLOUD OBSERVED")?.kind, .volcanicAsh)
        XCTAssertEqual(NOTAMDecoder.decode("OBST CRANE 403812N0734700W 0.6NM SE RWY 13L 180FT FLAGGED AND LGTD")?.text,
                       "A tall crane stands near runway 13L, which can limit how that runway is used")
    }

    func testRoutineNoticesAreDropped() {
        let noise = [
            "TWY B CLSD",                                    // taxiway closure that doesn't touch the runway
            "TWY A EDGE LGT U/S",
            "OBST LGT U/S",
            "APRON 3 CLSD",
            "RWY 09/27 SHOULDER CLSD",
            "OBST CRANE 403812N0734700W 2NM NE JFK 180FT FLAGGED AND LGTD",   // crane not near a runway
            "ILS RWY 27 CAT II/III NOT AVBL",                // downgraded category, not an outage
            "AD HR SER H24",
            "AD CLSD TO NON-SKED TFC",
            "TRIGGER NOTAM - PERM AIRAC AMDT 12/25",
            ""
        ]
        for raw in noise { XCTAssertNil(NOTAMDecoder.decode(raw), raw) }
    }

    func testICAODatesAndLocation() throws {
        let raw = """
        A1234/25 NOTAMN
        Q) EGTT/QMRLC/IV/NBO/A/000/999/5129N00028W005
        A) EGLL B) 2512131800 C) 2512140600 EST
        E) RWY 09L/27R CLSD
        """
        let n = try XCTUnwrap(NOTAMDecoder.decode(raw, airport: LHR))
        XCTAssertEqual(n.start, dec13_1800)
        XCTAssertEqual(n.end, dec14_0600)
        XCTAssertTrue(n.estimatedEnd)
        XCTAssertFalse(n.permanent)
        // Named for another airport: dropped.
        XCTAssertNil(NOTAMDecoder.decode(raw, airport: JFK))
    }

    func testPermanentAndBadDates() throws {
        let n = try XCTUnwrap(NOTAMDecoder.decode("A) EGLL B) 2512010000 C) PERM E) AD CLSD", airport: LHR))
        XCTAssertTrue(n.permanent)
        XCTAssertNil(n.end)
        XCTAssertEqual(n.start, Date(timeIntervalSince1970: 1_764_547_200))
        XCTAssertEqual(ConditionsCard.noticeTimes(n, tz: LHR.timeZone, now: dec13_1800), "Until further notice")
        XCTAssertNil(NOTAMDecoder.parseStamp("2513011200"))   // month 13
        XCTAssertNil(NOTAMDecoder.parseStamp("2502301200"))   // 30 February
        XCTAssertNil(NOTAMDecoder.parseStamp("25121318"))
        XCTAssertEqual(NOTAMDecoder.parseStamp("2512131800"), dec13_1800)
    }

    func testFAARangeAndHeader() throws {
        let raw = "!JFK 12/345 JFK RWY 4L/22R CLSD 2512131800-2512140600EST"
        let n = try XCTUnwrap(NOTAMDecoder.decode(raw, airport: JFK))
        XCTAssertEqual(n.text, "Runway 4L/22R is closed")
        XCTAssertEqual(n.start, dec13_1800)
        XCTAssertEqual(n.end, dec14_0600)
        XCTAssertTrue(n.estimatedEnd)
        XCTAssertNil(NOTAMDecoder.decode(raw, airport: LHR))
        let perm = try XCTUnwrap(NOTAMDecoder.decode("!JFK 12/350 JFK RWY 13L/31R CLSD 2512131800-PERM"))
        XCTAssertTrue(perm.permanent)
        let wef = try XCTUnwrap(NOTAMDecoder.decode("!JFK 12/351 JFK RWY 13L/31R CLSD WEF 2512131800 TIL 2512140600"))
        XCTAssertEqual(wef.start, dec13_1800)
        XCTAssertEqual(wef.end, dec14_0600)
    }

    func testOrderingDedupeAndLimit() {
        let raws = [
            "UAS ACTIVITY WI 2NM RADIUS OF AD",
            "AD AP BIRD ACT",
            "ILS RWY 27 U/S",
            "RWY 09/27 CLSD 2512131800-2512140600",
            "RWY 09/27 CLSD 2512141800-2512150600",     // same sentence again: shown once
            "TWY B CLSD",                               // noise
            "AD CLSD",
            "RWY 27 PAPI U/S",
            "UAS OPS NEAR AD"                           // same sentence as the first
        ]
        let list = NOTAMDecoder.relevant(raws)
        XCTAssertEqual(list.map(\.kind), [.airportClosed, .runwayClosed, .ils, .lighting, .wildlife])
        XCTAssertEqual(Set(list.map(\.text)).count, list.count)
        XCTAssertEqual(list[1].start, dec13_1800, "the earlier of two identical closures is kept")
        XCTAssertEqual(NOTAMDecoder.relevant(raws, limit: 10).count, 6)
    }

    func testWindowFilter() {
        let raws = ["RWY 09/27 CLSD 2512131800-2512140600", "ILS RWY 27 U/S 2512010000-2512020000"]
        let window = DateInterval(start: dec13_1800.addingTimeInterval(3600), duration: 3 * 3600)
        let list = NOTAMDecoder.relevant(raws, during: window)
        XCTAssertEqual(list.map(\.kind), [.runwayClosed])
    }

    func testFAAGeoJSON() throws {
        let json = """
        {"pageSize": 50, "pageNum": 1, "totalCount": 3, "totalPages": 1, "items": [
          {"type": "Feature", "properties": {"coreNOTAMData": {"notam": {
            "id": "NOTAM_1", "number": "12/345", "type": "N", "location": "JFK", "icaoLocation": "KJFK",
            "effectiveStart": "2025-12-13T18:00:00.000Z", "effectiveEnd": "2025-12-14T06:00:00.000Z",
            "text": "RWY 4L/22R CLSD", "classification": "DOM"}}}, "geometry": {"type": "Point", "coordinates": [-73.78, 40.64]}},
          {"type": "Feature", "properties": {"coreNOTAMData": {"notam": {
            "id": "NOTAM_2", "number": "12/346", "type": "N", "location": "JFK", "icaoLocation": "KJFK",
            "effectiveStart": "2025-12-01T00:00:00.000Z", "effectiveEnd": "PERM",
            "text": "TWY B CLSD", "classification": "DOM"}}}},
          {"type": "Feature", "properties": {"coreNOTAMData": {"notam": {
            "id": "NOTAM_3", "number": "12/347", "type": "C", "location": "JFK", "icaoLocation": "KJFK",
            "effectiveStart": "2025-12-13T18:00:00.000Z", "text": "RWY 13L/31R CLSD"}}}}
        ]}
        """
        let texts = NOTAMDecoder.texts(fromFAA: Data(json.utf8))
        XCTAssertEqual(texts, ["RWY 4L/22R CLSD 2512131800-2512140600", "TWY B CLSD 2512010000-PERM"])
        let list = NOTAMDecoder.relevant(texts, airport: JFK)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.text, "Runway 4L/22R is closed")
        XCTAssertEqual(list.first?.start, dec13_1800)
        XCTAssertEqual(list.first?.end, dec14_0600)
        XCTAssertTrue(NOTAMDecoder.texts(fromFAA: Data("not json".utf8)).isEmpty)
    }
}
