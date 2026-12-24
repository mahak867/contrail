import XCTest
@testable import Contrail

/// Odd answers from the network, and launch settings, that must never take the app down.
final class RobustnessTests: XCTestCase {
    private func json(_ s: String) throws -> Any { try JSONSerialization.jsonObject(with: Data(s.utf8)) }

    // MARK: OpenSky state vectors

    func testAFullStateVectorReadsAsAPosition() throws {
        let answer = try json(#"""
        {"time":1766233200,"states":[["4ca7b5","RYR12AB ","Ireland",1766233195,1766233199,1.2044,51.9124,10363.2,false,232.7,87.1,-0.33,null,10561.3,"2263",false,0]]}
        """#)
        let p = try XCTUnwrap(OpenSky.parsePosition(answer))
        XCTAssertEqual(p.lat, 51.9124, accuracy: 1e-6)
        XCTAssertEqual(p.lon, 1.2044, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(p.altitudeFt), 10561.3 * 3.28084, accuracy: 0.01, "GPS height first")
        XCTAssertEqual(try XCTUnwrap(p.trackDeg), 87.1, accuracy: 1e-9)
        XCTAssertFalse(p.onGround)
        XCTAssertEqual(p.reportedAt, Date(timeIntervalSince1970: 1766233199))
    }

    /// A state vector cut short after the track used to be read at place 13 and crash.
    func testAShortStateVectorIsReadAsFarAsItGoes() throws {
        let answer = try json(#"""
        {"states":[["4ca7b5","RYR12AB ","Ireland",1766233195,1766233199,1.2044,51.9124,10363.2,true,232.7,87.1]]}
        """#)
        let p = try XCTUnwrap(OpenSky.parsePosition(answer))
        XCTAssertEqual(try XCTUnwrap(p.altitudeFt), 10363.2 * 3.28084, accuracy: 0.01, "falls back to the barometric height")
        XCTAssertNil(p.verticalRateFpm)
        XCTAssertTrue(p.onGround)

        let planes = OpenSky.parseTraffic(answer)
        XCTAssertEqual(planes.map(\.id), ["4ca7b5"])
        XCTAssertEqual(planes.first?.callsign, "RYR12AB")
    }

    func testBrokenStateVectorsAreSkipped() throws {
        let answer = try json(#"""
        {"states":[[1,2,3],["abc123",null,"X",0,0,null,51.0,1000,false,0,0],["def456","  ","X",0,0,2.0,50.0,null,"yes",0,0,0]]}
        """#)
        let planes = OpenSky.parseTraffic(answer)
        XCTAssertEqual(planes.map(\.id), ["def456"], "too short, and no longitude, are both left out")
        XCTAssertEqual(planes.first?.callsign, "DEF456", "a blank callsign shows the address")
        XCTAssertEqual(planes.first?.onGround, false, "a flag that isn't true or false counts as airborne")
        XCTAssertNil(OpenSky.parsePosition(try json(#"{"states":null}"#)))
        XCTAssertNil(OpenSky.parsePosition(try json(#"{"states":[]}"#)))
        XCTAssertNil(OpenSky.parsePosition(try json("[]")))
        XCTAssertEqual(OpenSky.parseTraffic(try json(#"{"states":"none"}"#)), [])
    }

    func testTrafficStopsAtTheLimit() throws {
        let row = #"["aaaaaa","X","X",0,0,1.0,50.0,1000,false,0,0]"#
        let answer = try json("{\"states\":[" + Array(repeating: row, count: 5).joined(separator: ",") + "]}")
        XCTAssertEqual(OpenSky.parseTraffic(answer, limit: 3).count, 3)
    }

    func testNumberAtAPlaceOutsideTheListIsNil() {
        let s: [Any] = [NSNumber(value: 1), "two"]
        XCTAssertEqual(OpenSky.number(s, 0), 1)
        XCTAssertNil(OpenSky.number(s, 1))
        XCTAssertNil(OpenSky.number(s, 2))
        XCTAssertNil(OpenSky.number(s, -1))
    }

    // MARK: Launch

    func testOnlyAPlainTestHostSkipsTheScreens() {
        let env = ["XCTestConfigurationFilePath": "/tmp/run.xctestconfiguration"]
        XCTAssertTrue(LaunchEnvironment.hostsUnitTests(environment: env, uiTest: false, screenshots: false))
        XCTAssertFalse(LaunchEnvironment.hostsUnitTests(environment: [:], uiTest: false, screenshots: false), "a person's launch")
        XCTAssertFalse(LaunchEnvironment.hostsUnitTests(environment: ["XCTestConfigurationFilePath": ""], uiTest: false, screenshots: false))
        XCTAssertFalse(LaunchEnvironment.hostsUnitTests(environment: env, uiTest: true, screenshots: false), "UI tests get the full app")
        XCTAssertFalse(LaunchEnvironment.hostsUnitTests(environment: env, uiTest: false, screenshots: true), "so do screenshot runs")
        XCTAssertTrue(LaunchEnvironment.hostsUnitTests(environment: ["XCTestSessionIdentifier": "A1"], uiTest: false, screenshots: false))
    }

    /// These tests run inside the app; it must have noticed, so no screens or refreshes run beside them.
    func testThisRunIsSeenAsATestHost() {
        XCTAssertTrue(LaunchEnvironment.isUnitTestHost)
    }

    func testTheAirportListCanBeWarmedFromAnyThread() {
        AirportDatabase.warmUp()
        AirportDatabase.warmUp()
        let done = expectation(description: "read on a background thread")
        DispatchQueue.global().async {
            XCTAssertEqual(AirportDatabase.shared.airport("sfo")?.iata, "SFO")
            done.fulfill()
        }
        XCTAssertEqual(AirportDatabase.shared.airport("LHR")?.iata, "LHR")
        wait(for: [done], timeout: 30)
    }

    // MARK: CSV logbooks

    private let logbook = """
    Date,Flight number,From,To,Dep time,Arr time
    2025-03-14,BA 117,LHR,JFK,08:25,11:20
    2025-03-20,BA 112,JFK,LHR,18:30,06:35
    2025-03-22,BA 117,LHR,JFK,08:25,11:20
    """

    private func utc(_ s: String) -> Date? { ISO8601DateFormatter().date(from: s) }

    /// Rows from airports in different time zones, one after another, are each read in their own zone.
    func testLogbookTimesAreReadInEachDepartureAirportsZone() {
        let rows = ImportParser.parseCSV(logbook)
        XCTAssertEqual(rows.map(\.number), ["BA 117", "BA 112", "BA 117"])
        guard rows.count == 3 else { return }
        XCTAssertEqual(rows.map { $0.from?.iata }, ["LHR", "JFK", "LHR"])
        XCTAssertEqual(rows[0].departureTime, utc("2025-03-14T08:25:00Z"), "London is on GMT in mid March")
        XCTAssertEqual(rows[0].arrivalTime, utc("2025-03-14T15:20:00Z"), "New York is already on summer time")
        XCTAssertEqual(rows[1].departureTime, utc("2025-03-20T22:30:00Z"))
        XCTAssertEqual(rows[2].departureTime, utc("2025-03-22T08:25:00Z"), "back in London's zone after a New York row")
    }

    /// Imports may run at the same time (a shared file and the Passport import); each reads the same.
    func testLogbooksReadAtTheSameTimeAgree() {
        let expected = ImportParser.parseCSV(logbook).map(\.departureTime)
        let results = LockedResults()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            results.add(ImportParser.parseCSV(logbook).map(\.departureTime))
        }
        XCTAssertEqual(results.all.count, 8)
        for r in results.all { XCTAssertEqual(r, expected) }
    }

    func testALogbookFileIsReadAndAMissingOneIsNot() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("logbook-\(UUID().uuidString).csv")
        try Data(logbook.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(ImportParser.readCSVFile(at: url)?.count, 3)
        XCTAssertNil(ImportParser.readCSVFile(at: url.appendingPathExtension("gone")))
    }

    func testPastedTextIsReadTheSameEachTime() {
        let text = "Your flight BA 117 from LHR to JFK, seat 23A. Booking reference QX7Y2Z"
        let first = ImportParser.parseText(text)
        let second = ImportParser.parseText(text)
        XCTAssertEqual(first.map(\.number), ["BA 117"])
        XCTAssertEqual(first.first?.seat, "23A")
        XCTAssertEqual(first.first?.bookingCode, "QX7Y2Z")
        XCTAssertEqual(first.map(\.number), second.map(\.number))
        XCTAssertEqual(first.first?.to?.iata, second.first?.to?.iata)
    }
}

/// Collects answers from several threads.
private final class LockedResults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [[Date?]] = []
    func add(_ v: [Date?]) { lock.lock(); values.append(v); lock.unlock() }
    var all: [[Date?]] { lock.lock(); defer { lock.unlock() }; return values }
}
