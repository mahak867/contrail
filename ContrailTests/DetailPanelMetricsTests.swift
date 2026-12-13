import XCTest
@testable import Contrail

final class DetailPanelMetricsTests: XCTestCase {
    func testOpenPanelStopsBelowTheToolbar() {
        let plain = DetailPanelMetrics(available: 760, bottomInset: 34, strip: 120)
        let reserved = DetailPanelMetrics(available: 760, bottomInset: 34, strip: 120, topReserve: DetailPanelMetrics.toolbarReserve)
        XCTAssertEqual(plain.height(.full), 794)
        XCTAssertEqual(reserved.height(.full), 794 - DetailPanelMetrics.toolbarReserve)
        XCTAssertEqual(reserved.height(.half), plain.height(.half))
        XCTAssertEqual(reserved.height(.collapsed), plain.height(.collapsed))
    }

    func testOpenPanelStaysTallerThanHalfOnShortScreens() {
        let m = DetailPanelMetrics(available: 300, bottomInset: 0, strip: 120, topReserve: 200)
        XCTAssertEqual(m.height(.full), m.height(.half) + 120)
    }

    func testNearestDetentUsesReservedHeight() {
        let m = DetailPanelMetrics(available: 760, bottomInset: 34, strip: 120, topReserve: 60)
        XCTAssertEqual(m.nearest(to: m.height(.full) + 40), .full)
        XCTAssertEqual(m.nearest(to: m.height(.half) + 10), .half)
    }
}

@MainActor
final class DetailStripGateTests: XCTestCase {
    func testCancelledFlightShowsNoGate() {
        XCTAssertFalse(DetailStrip.showsGate(phase: .cancelled, gate: "A13"))
        XCTAssertFalse(DetailStrip.showsGate(phase: .cancelled, gate: nil))
    }

    func testUnassignedGateShowsBeforeDepartureOnly() {
        XCTAssertTrue(DetailStrip.showsGate(phase: .scheduled, gate: nil))
        XCTAssertTrue(DetailStrip.showsGate(phase: .boarding, gate: "D33"))
        XCTAssertFalse(DetailStrip.showsGate(phase: .enRoute, gate: nil))
        XCTAssertTrue(DetailStrip.showsGate(phase: .enRoute, gate: "M21"))
    }
}
