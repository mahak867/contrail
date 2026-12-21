import UIKit
import XCTest

/// iPad: the split view with a sidebar of sections, the flight list and the open flight side by side.
/// Skipped on iPhone. CI runs these when the runner has an iPad simulator.
final class SplitViewUITests: ContrailUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(isPad, "The split view is for iPad.")
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDownWithError() throws {
        if isPad { XCUIDevice.shared.orientation = .portrait }
        try super.tearDownWithError()
    }

    /// The list and a flight show together; picking another flight in the list opens it beside the list.
    func testListAndFlightSideBySide() {
        launchWithDemoFlights()
        let list = waitFor(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "flight.")).firstMatch,
                           "the flight list", timeout: launchTimeout)
        XCTAssertTrue(list.exists)
        waitFor(card("header"), "the featured flight beside the list")
        attachScreenshot("Split view")

        // CB 515 is further down the list: the list is lazy, so its row only exists once it has been scrolled to.
        let row = element("flight.CB 515")
        XCTAssertTrue(reveal(row, from: 0.75, to: 0.45, x: 0.15), "CB 515 can't be reached in the list")
        row.tap()
        waitFor(app.navigationBars.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "CB 515")).firstMatch,
                "CB 515 opened beside the list")
        waitFor(card("rights"), "CB 515's Your rights card")
        attachScreenshot("Split view: CB 515")
    }

    /// Every sidebar section opens.
    func testSidebarSections() {
        launchWithDemoFlights(["-contrail.shot.tab", "passport"])
        waitFor(element("passport.screen"), "Passport", timeout: launchTimeout)
        showSidebar()
        tap(element("sidebar.airports"), "Airports in the sidebar")
        waitFor(navigationBar("Airports"), "Airports")
        showSidebar()
        tap(element("sidebar.friends"), "Friends in the sidebar")
        waitFor(app.switches.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show my flights here")).firstMatch, "Friends")
        showSidebar()
        tap(element("sidebar.settings"), "Settings in the sidebar")
        waitFor(navigationBar("Settings"), "Settings")
        showSidebar()
        tap(element("sidebar.flights"), "Flights in the sidebar")
        waitFor(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "flight.")).firstMatch,
                "the flight list")
    }

    /// Larger text in the split view: the flight still opens beside the list.
    func testSplitViewWithLargerText() {
        launchWithDemoFlights(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        waitFor(card("header"), "the featured flight", timeout: launchTimeout)
        attachScreenshot("Split view, larger text")
    }

    /// The sidebar may be tucked away (portrait, or a narrow window): bring it back with the system's button.
    private func showSidebar() {
        if element("sidebar.flights").waitForExistence(timeout: 3), element("sidebar.flights").isHittable { return }
        let toggle = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label IN %@", "ToggleSidebar",
                                                      ["Show Sidebar", "Sidebar", "Show sidebar"] as NSArray)).firstMatch
        if toggle.waitForExistence(timeout: 5) { toggle.tap() }
        waitFor(element("sidebar.flights"), "the sidebar")
    }
}
