import XCTest
@testable import Contrail

final class GateLocatorTests: XCTestCase {
    private func g(_ ref: String, terminal: String? = nil, lat: Double = 0, lon: Double = 0) -> GateRecord {
        GateRecord(ref: ref, terminal: terminal, lat: lat, lon: lon)
    }

    func testMatchIgnoresCaseSpacesAndLeadingZeros() {
        let gates = [g("B12", lat: 1, lon: 2), g("A7")]
        XCTAssertEqual(GateMatcher.match(gate: " b 12 ", in: gates)?.lat, 1)
        XCTAssertEqual(GateMatcher.match(gate: "Gate B012", in: gates)?.lat, 1)
        XCTAssertNil(GateMatcher.match(gate: "C3", in: gates))
    }

    func testTerminalLetterPrefixMatchesBothWays() {
        // Flight says "B12", OSM maps ref "12" with terminal B.
        XCTAssertNotNil(GateMatcher.match(gate: "B12", in: [g("12", terminal: "B")]))
        // Flight says "12" in terminal B, OSM maps "B12".
        XCTAssertNotNil(GateMatcher.match(gate: "12", terminal: "B", in: [g("B12")]))
    }

    func testSameNumberPrefersMatchingTerminal() {
        let gates = [g("12", terminal: "A", lat: 1), g("12", terminal: "B", lat: 2)]
        XCTAssertEqual(GateMatcher.match(gate: "12", terminal: "B", in: gates)?.lat, 2)
    }

    func testMultiGateRefAndRangeHandling() {
        XCTAssertNotNil(GateMatcher.match(gate: "A2", in: [g("A1;A2")]))
        XCTAssertNil(GateMatcher.match(gate: "A4", in: [g("A1-A9")]))
    }

    func testEmptyGateNeverMatches() {
        XCTAssertNil(GateMatcher.match(gate: "  ", in: [g("A1")]))
    }

    func testParseOverpassNodesAndWays() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":51.47,"lon":-0.45,"tags":{"aeroway":"gate","ref":"A1"}},
          {"type":"way","id":2,"center":{"lat":51.48,"lon":-0.46},"tags":{"aeroway":"gate","ref":"12","terminal":"B"}},
          {"type":"node","id":3,"lat":1,"lon":1,"tags":{"aeroway":"gate"}}
        ]}
        """
        let out = GateMatcher.parse(Data(json.utf8))
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[1].terminal, "B")
        XCTAssertEqual(out[1].lat, 51.48, accuracy: 1e-9)
        XCTAssertTrue(GateMatcher.parse(Data("nope".utf8)).isEmpty)
    }

    func testShortestAngleHandlesWraparound() {
        XCTAssertEqual(MapMotion.shortestDelta(from: 350, to: 10), 20, accuracy: 1e-9)
        XCTAssertEqual(MapMotion.shortestDelta(from: 10, to: 350), -20, accuracy: 1e-9)
        XCTAssertEqual(MapMotion.blendHeading(350, toward: 10, fraction: 0.5), 0, accuracy: 1e-9)
    }
}
