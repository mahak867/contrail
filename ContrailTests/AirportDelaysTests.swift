import XCTest
@testable import Contrail

// MARK: - Helpers

private let iso = ISO8601DateFormatter()
private func date(_ s: String) -> Date { iso.date(from: s)! }
private let now = date("2026-06-01T12:00:00Z")

private func ap(_ iata: String, icao: String = "") -> AirportRef {
    AirportRef(iata: iata, icao: icao, name: iata, city: iata, country: "", lat: 1, lon: 1, tz: "UTC")
}

/// A departure `minutesAgo` before `now`, `late` minutes behind schedule.
private func departed(from a: AirportRef, minutesAgo: Int, late: Int) -> Flight {
    let actual = now.addingTimeInterval(TimeInterval(-minutesAgo * 60))
    let sched = actual.addingTimeInterval(TimeInterval(-late * 60))
    var dep = FlightEndpoint(airport: a, scheduled: sched)
    dep.actual = actual
    var f = Flight(number: "XX 1", airlineName: "Test", airlineIATA: "XX", departure: dep,
                   arrival: FlightEndpoint(airport: ap("ZZZ"), scheduled: now.addingTimeInterval(7200)))
    f.phase = .enRoute
    return f
}

// MARK: - FAA feed

/// Shaped like the FAA NAS Status XML (element names as the app's own parser reads them), trimmed.
/// Not captured live: the build machine's network policy blocked nasstatus.faa.gov.
private let faaSample = """
<?xml version="1.0" encoding="UTF-8"?>
<AIRPORT_STATUS_INFORMATION>
  <Update_Time>Mon Jun 1 11:58:00 2026 GMT</Update_Time>
  <Dtd_File>http://www.fly.faa.gov/aspm/xml/AirportStatusInformation.dtd</Dtd_File>
  <Delay_type>
    <Name>Ground Delay Programs</Name>
    <Ground_Delay_List>
      <Ground_Delay>
        <ARPT>EWR</ARPT>
        <Reason>thunderstorms</Reason>
        <Avg>1 hour and 5 minutes</Avg>
        <Max>2 hours and 10 minutes</Max>
      </Ground_Delay>
    </Ground_Delay_List>
  </Delay_type>
  <Delay_type>
    <Name>Ground Stops</Name>
    <Program_List>
      <Program>
        <ARPT>LGA</ARPT>
        <Reason>WX:Thunderstorms</Reason>
        <End_Time>2:30 pm EDT</End_Time>
      </Program>
    </Program_List>
  </Delay_type>
  <Delay_type>
    <Name>Airport Closures</Name>
    <Airport_Closure_List>
      <Airport>
        <ARPT>HNL</ARPT>
        <Reason>runway construction</Reason>
      </Airport>
    </Airport_Closure_List>
  </Delay_type>
  <Delay_type>
    <Name>Arrival/Departure Delay Info</Name>
    <Arrival_Departure_Delay_List>
      <Delay>
        <ARPT>ORD</ARPT>
        <Reason>volume</Reason>
        <Arrival_Departure Type="Departure">
          <Min>16 minutes</Min>
          <Max>30 minutes</Max>
          <Trend>Increasing</Trend>
        </Arrival_Departure>
      </Delay>
    </Arrival_Departure_Delay_List>
  </Delay_type>
</AIRPORT_STATUS_INFORMATION>
"""

final class FAAFeedParserTests: XCTestCase {
    func testParsesAllFourProgramKinds() throws {
        let feed = try XCTUnwrap(FAAFeedParser.parse(Data(faaSample.utf8)))
        XCTAssertEqual(feed.items.map(\.airport), ["EWR", "LGA", "HNL", "ORD"])
        XCTAssertEqual(feed.items.map(\.category), [.groundDelay, .groundStop, .closure, .departureDelay])
        XCTAssertEqual(feed.items[0].minutes, 65)
        XCTAssertEqual(feed.items[3].minutes, 30)   // no Avg, so Max
        XCTAssertEqual(feed.items[3].trend, "Increasing")
        XCTAssertEqual(feed.updated, date("2026-06-01T11:58:00Z"))
    }

    func testLegacyViewModelFields() throws {
        // The fields AppModel, the Airports screens and DelayPredictor read (formerly a second parser).
        let p = try XCTUnwrap(FAAFeedParser.parse(Data(faaSample.utf8))).items
        XCTAssertEqual(p.map(\.kind), ["Ground delay program", "Ground stop", "Airport closure", "Departure delays"])
        XCTAssertEqual(p[0].averageMinutes, 65)                  // Avg
        XCTAssertEqual(p[3].averageMinutes, 30)                  // no Avg, so Max
        XCTAssertEqual(p[3].minMinutes, 16)
        XCTAssertEqual(p[1].detail, "until 2:30 pm EDT")
        XCTAssertEqual(p[3].detail, "min 16 minutes, max 30 minutes, Increasing")
        XCTAssertNil(p[2].detail)
        XCTAssertEqual(p[1].reason, "WX:Thunderstorms")
        XCTAssertEqual(p[1].plain.hasPrefix("Ground stop"), true)
        XCTAssertEqual(Set(p.map(\.id)).count, 4)
    }

    func testEmptyFeedIsValidAndMalformedIsNil() {
        let empty = "<AIRPORT_STATUS_INFORMATION><Update_Time>Mon Jun 1 11:58:00 2026 GMT</Update_Time></AIRPORT_STATUS_INFORMATION>"
        XCTAssertEqual(FAAFeedParser.parse(Data(empty.utf8))?.items.count, 0)
        XCTAssertNil(FAAFeedParser.parse(Data("<a><b></a>".utf8)))
    }

    func testLevels() throws {
        let feed = try XCTUnwrap(FAAFeedParser.parse(Data(faaSample.utf8)))
        XCTAssertEqual(feed.items.map(DelayLogic.level(for:)), [.severe, .severe, .closed, .moderate])
    }

    func testStatusesKeepProvenanceAndCoverUSAirportsWithoutPrograms() throws {
        let feed = try XCTUnwrap(FAAFeedParser.parse(Data(faaSample.utf8)))
        let s = DelayLogic.faaStatuses(feed: feed, covering: [ap("JFK", icao: "KJFK"), ap("LHR", icao: "EGLL")], fetchedAt: now)
        XCTAssertEqual(s["EWR"]?.source, "FAA NAS Status")
        XCTAssertEqual(s["EWR"]?.observedAt, date("2026-06-01T11:58:00Z"))
        XCTAssertEqual(s["EWR"]?.avgDelayMinutes, 65)
        XCTAssertEqual(s["LGA"]?.reason?.contains("Thunderstorms"), true)
        XCTAssertEqual(s["JFK"]?.level, .normal)   // US airport, nothing listed
        XCTAssertNil(s["LHR"])                     // outside the FAA's remit: unknown, not normal
    }
}

// MARK: - Levels, derived signal and merging

final class DelayLogicTests: XCTestCase {
    func testMinuteAndIndexThresholds() {
        XCTAssertEqual([0, 14, 15, 29, 30, 59, 60].map(DelayLevel.forMinutes), [.normal, .normal, .minor, .minor, .moderate, .moderate, .severe])
        XCTAssertEqual([0.0, 1.4, 1.5, 2.4, 2.5, 3.4, 3.5].map(DelayLevel.forIndex), [.normal, .normal, .minor, .minor, .moderate, .moderate, .severe])
    }

    func testMedian() {
        XCTAssertEqual(DelayLogic.median([10, 50, 20]), 20)
        XCTAssertEqual(DelayLogic.median([10, 20]), 15)
    }

    func testDerivedNeedsTwoRecentDepartures() {
        let jfk = ap("JFK")
        let flights = [departed(from: jfk, minutesAgo: 30, late: 50), departed(from: jfk, minutesAgo: 90, late: 40),
                       departed(from: jfk, minutesAgo: 200, late: 5),        // outside the 2 h window
                       departed(from: ap("BOS"), minutesAgo: 20, late: 90)]  // a lone sample proves nothing
        let d = DelayLogic.derived(flights: flights, now: now)
        XCTAssertEqual(d["JFK"]?.avgDelayMinutes, 45)
        XCTAssertEqual(d["JFK"]?.level, .moderate)
        XCTAssertEqual(d["JFK"]?.source, "Your flights")
        XCTAssertNil(d["BOS"])
    }

    func testProviderStatusUsesWorstOfIndexAndMedian() {
        let s = AirportDelayStats(departureMedianMin: 40, departureIndex: 1.0)
        XCTAssertEqual(DelayLogic.adbStatus(code: "JFK", stats: s, observedAt: now)?.level, .moderate)
        XCTAssertNil(DelayLogic.adbStatus(code: "JFK", stats: AirportDelayStats(), observedAt: now))
    }

    func testMergeWorstWinsAndUnknownNeverWins() {
        func st(_ l: DelayLevel, _ src: String) -> AirportDelayStatus {
            AirportDelayStatus(code: "JFK", level: l, avgDelayMinutes: nil, reason: nil, source: src, observedAt: now)
        }
        let merged = DelayLogic.merge([["JFK": st(.normal, "A")], ["JFK": st(.severe, "B")], ["JFK": st(.severe, "C")], ["JFK": st(.unknown, "D")]])
        XCTAssertEqual(merged["JFK"]?.source, "B")   // worst level; ties go to the earlier source
        XCTAssertNil(DelayLogic.merge([["JFK": st(.unknown, "D")]])["JFK"])
        XCTAssertEqual(DelayLevel.unknown, AirportDelayStatus.unknown("JFK").level)
    }
}
