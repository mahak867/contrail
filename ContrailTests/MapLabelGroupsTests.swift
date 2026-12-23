import XCTest
@testable import Contrail

final class MapLabelGroupsTests: XCTestCase {
    private let box = CGSize(width: 34, height: 26)

    private func item(_ code: String, _ x: CGFloat, _ y: CGFloat, weight: Int = 1) -> MapLabelGroups.Item {
        MapLabelGroups.Item(code: code, point: CGPoint(x: x, y: y), weight: weight)
    }

    func testNearbyAirportsShareOneLabelLedByTheBusiest() {
        let groups = MapLabelGroups.groups([
            item("AMS", 113, 230, weight: 1),
            item("LHR", 100, 232, weight: 3),
            item("FRA", 124, 236, weight: 2),
        ], box: box)
        XCTAssertEqual(groups, [MapLabelGroups.Group(lead: "LHR", members: ["LHR", "FRA", "AMS"])])
        XCTAssertEqual(MapLabelGroups.labelCounts(groups), ["LHR": 2])
    }

    func testAirportsFarApartKeepTheirOwnLabels() {
        let groups = MapLabelGroups.groups([
            item("LHR", 100, 232),
            item("BCN", 102, 262),   // straight below, clear of the label
            item("DEL", 380, 300),
        ], box: box)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(MapLabelGroups.labelCounts(groups), ["BCN": 0, "DEL": 0, "LHR": 0])
    }

    func testZoomingInSplitsTheGroup() {
        let close = [item("LHR", 100, 230, weight: 2), item("AMS", 120, 226)]
        XCTAssertEqual(MapLabelGroups.groups(close, box: box).count, 1)
        // The same airports once the camera is closer: the points spread apart.
        let spread = [item("LHR", 100, 230, weight: 2), item("AMS", 180, 200)]
        XCTAssertEqual(MapLabelGroups.groups(spread, box: box).count, 2)
    }

    func testTiesAreBrokenByCodeSoTheMapIsStable() {
        let a = MapLabelGroups.groups([item("ZRH", 10, 10), item("CDG", 20, 12)], box: box)
        let b = MapLabelGroups.groups([item("CDG", 20, 12), item("ZRH", 10, 10)], box: box)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.first?.lead, "CDG")
    }

    func testEmptyMapHasNoGroups() {
        XCTAssertTrue(MapLabelGroups.groups([], box: box).isEmpty)
        XCTAssertTrue(MapLabelGroups.labelCounts([]).isEmpty)
    }
}
