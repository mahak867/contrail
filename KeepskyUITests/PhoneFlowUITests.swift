import UIKit
import XCTest

/// The iPhone app end to end: welcome, the map-first shell and its sheet, flight details, adding flights, Settings.
/// Skipped on iPad, which shows the split view instead (SplitViewUITests).
final class PhoneFlowUITests: KeepskyUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(isPad, "The iPhone shell; iPad is covered by SplitViewUITests.")
    }

    // MARK: First run

    func testWelcomeThenDemoTripThenOpenAFlight() {
        launchAsNewUser()
        tap(element("onboarding.continue"), "the welcome's Continue", timeout: launchTimeout)
        tap(element("onboarding.demoTrip"), "Try a demo trip")
        waitFor(element("sampleTrip.banner"), "the sample trip banner on My Flights")
        attachScreenshot("Demo trip")

        // Remove it: the empty list offers it again.
        tap(element("sampleTrip.remove"), "Remove sample trip")
        waitGone(element("sampleTrip.banner"), "the sample trip banner")
        let again = element("flights.demoTrip")
        waitFor(again, "Try a demo trip on the empty list")
        XCTAssertTrue(reveal(again, from: 0.85, to: 0.6, clearOfTabBar: true), "Try a demo trip can't be reached")
        again.tap()
        waitFor(element("sampleTrip.banner"), "the sample trip banner after adding it again")

        // Open the flight at the top of the list.
        tap(element("nextUp"), "the next-up card")
        waitFor(element("detail.actions"), "the flight's actions menu", timeout: 45)
        attachScreenshot("Flight from the list")
    }

    func testWhatsNewShowsAndCloses() {
        launchWithDemoFlights(["-keepsky.shot.launch", "whatsNew"])
        tap(element("whatsNew.continue"), "What's new Continue", timeout: launchTimeout)
        waitGone(element("whatsNew.continue"), "What's new")
        waitFor(element("nextUp"), "My Flights after What's new")
    }

    // MARK: Flight details

    /// A flight before departure with a connection: every card the phase allows, each with its title, scrolled through.
    func testFlightDetailsShowEveryCard() {
        launchWithDemoFlights(["-keepsky.shot.flight", "HY 431", "-keepsky.shot.detent", "full"])
        waitFor(card("header"), "HY 431's details", timeout: launchTimeout)
        assertCards([
            ("header", nil), ("leave", "When to leave"), ("inbound", "Where's my plane"), ("gate", "Gates and bags"),
            ("airportGuide", "Airport guide"),
            ("outgoingConnection", "Connection at ORD"), ("arrivalForecast", "Arrival forecast"), ("milestones", "Flight day"),
            ("conditions", "Airport conditions"), ("outlook", "Weather outlook"), ("helpers", "Trip helpers"),
            ("aircraft", "Aircraft"), ("windowSide", "Window side"), ("history", "On-time record"), ("arrival", "On arrival"),
            ("footprint", "Distance and footprint"), ("events", "Alert history"), ("personal", "Your booking"),
        ], last: "personal")
        attachScreenshot("HY 431 bottom of details")
    }

    /// A cancelled flight: rights and other flights come first.
    func testCancelledFlightShowsRightsAndAlternatives() {
        launchWithDemoFlights(["-keepsky.shot.flight", "CB 515", "-keepsky.shot.detent", "full"])
        waitFor(card("header"), "CB 515's details", timeout: launchTimeout)
        assertCards([
            ("header", nil), ("rights", "Your rights"), ("alternates", "Other nonstop flights"),
            ("events", "Alert history"), ("personal", "Your booking"),
        ], last: "personal")
    }

    /// A flight in the air: its position comes first.
    func testFlightInTheAirShowsItsPosition() {
        launchWithDemoFlights(["-keepsky.shot.flight", "VL 12", "-keepsky.shot.detent", "full"])
        let telemetry = waitFor(card("telemetry"), "VL 12's position card", timeout: launchTimeout)
        let live = telemetry.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "Live position")).firstMatch
        let estimated = telemetry.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "Estimated position")).firstMatch
        XCTAssertTrue(live.exists || estimated.exists, "The position card has no title")
        assertCards([("header", nil), ("arrivalForecast", "Arrival forecast"), ("footprint", "Distance and footprint")],
                    last: "personal")
    }

    func testShareSheetOpensFromAFlight() {
        launchWithDemoFlights(["-keepsky.shot.flight", "CB 515"])
        tap(element("detail.share"), "Share flight", timeout: launchTimeout)
        let candidates = [
            app.otherElements["ActivityListView"],
            app.navigationBars["UIActivityContentView"],
            app.buttons["Copy"],
            app.cells["Copy"],
            app.buttons["Close"],
        ]
        let deadline = Date().addingTimeInterval(timeout)
        var shown = false
        while !shown && Date() < deadline {
            shown = candidates.contains { $0.exists }
            if !shown { usleep(500_000) }
        }
        attachScreenshot("Share sheet")
        XCTAssertTrue(shown, "The share sheet never opened")
        if app.buttons["Close"].exists { app.buttons["Close"].tap() }
    }

    /// Opens the open flight's actions menu. Tapped while the flight's sheet is still finishing its entrance, it sometimes
    /// doesn't open; tap it again once if its first item hasn't shown.
    private func openFlightActions() {
        tap(element("detail.actions"), "Flight actions", timeout: launchTimeout)
        if !button("Add to Calendar").waitForExistence(timeout: 5) {
            tap(element("detail.actions"), "Flight actions again")
        }
    }

    func testFlightActionsMenu() {
        launchWithDemoFlights(["-keepsky.shot.flight", "HY 431"])
        openFlightActions()
        for item in ["Add to Calendar", "Edit seat, notes and times", "Refresh now", "Delete flight"] {
            waitFor(button(item), "\(item) in the actions menu", timeout: 10)
        }
        XCTAssertTrue(button("Start Live Activity").exists || button("End Live Activity").exists, "No Live Activity item")
        // Refresh needs no permission and no network with demo data.
        button("Refresh now").tap()
        waitFor(element("detail.actions"), "the flight after Refresh now")
        // Done closes the flight.
        tap(element("detail.done"), "Done")
        waitGone(element("detail.actions"), "the flight")
    }

    /// The live page (sharing a flight as a web page from your own server) needs a server address. A fake one is set,
    /// so nothing is sent. Skipped when this build doesn't have live pages.
    func testLivePageSheetWithAServer() throws {
        launchWithDemoFlights(["-keepsky.shot.flight", "HY 431", "-keepsky.uitest.server", "https://keepsky.invalid"])
        openFlightActions()
        waitFor(button("Refresh now"), "the actions menu", timeout: 10)
        let live = button("Share live page")
        guard live.exists else {
            button("Refresh now").tap()
            throw XCTSkip("This build has no live page in the flight's actions menu.")
        }
        live.tap()
        waitFor(navigationBar("Live page"), "the live page sheet")
        waitFor(button("Create live page"), "Create live page")
    }

    // MARK: Adding flights

    func testAddFlightByNumber() {
        launchWithDemoFlights(["-keepsky.shot.empty", "YES"])
        waitFor(element("flights.add"), "the empty list's Add a flight", timeout: launchTimeout)
        XCTAssertTrue(element("flights.demoTrip").exists, "The empty list doesn't offer the demo trip")
        tap(element("shell.search"), "the search button")
        let field = element("addFlight.search")
        tap(field, "the flight search field")
        field.typeText("ZZ 123")
        tap(element("addFlight.day.2"), "the date two days ahead")
        waitFor(text("Demo mode: any number returns a simulated flight."), "the demo-mode note")
        tap(element("lookup.result.ZZ 123"), "the simulated ZZ 123", timeout: 45)
        waitGone(element("addFlight.search"), "the add-flight sheet")
        waitFor(flightOnList("ZZ 123"), "ZZ 123 in My Flights")
        attachScreenshot("Added ZZ 123")
    }

    func testImportFromPastedText() {
        launchWithDemoFlights(["-keepsky.shot.empty", "YES"])
        tap(element("shell.search"), "the search button", timeout: launchTimeout)
        tap(element("addFlight.more.paste"), "Paste confirmation email")
        let field = element("paste.text")
        tap(field, "the paste field")
        field.typeText("But set an alarm: flight AI 101 BLR to DEL")
        tap(button("Find flights"), "Find flights")
        waitFor(text("Found 1"), "one flight found")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Add AI")).firstMatch, "Add AI 101")
        waitGone(element("paste.text"), "the paste screen")
        waitFor(flightOnList("AI 101"), "AI 101 in My Flights")
    }

    func testAirportsFromSearch() {
        launchWithDemoFlights()
        tap(element("shell.search"), "the search button", timeout: launchTimeout)
        tap(element("addFlight.more.airports"), "Browse airports")
        waitFor(navigationBar("Airports"), "Airports")
        waitFor(text("Your airports"), "the Your airports section")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "airport.")).firstMatch
        waitFor(row, "an airport from your flights")
        XCTAssertTrue(reveal(row), "No airport row can be reached")
        let code = String(row.identifier.dropFirst("airport.".count))
        row.tap()
        waitFor(app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH %@", code + " ")).firstMatch,
                "the \(code) airport screen")
        attachScreenshot("Airport \(code)")
    }

    // MARK: Tabs and Settings

    func testPassportAndFriendsTabs() {
        launchWithDemoFlights()
        waitFor(element("nextUp"), "My Flights", timeout: launchTimeout)
        tap(element("tab.passport"), "the Passport tab")
        waitFor(element("passport.screen"), "Passport")
        XCTAssertTrue(element("tab.passport").isSelected, "Passport tab isn't marked selected")
        attachScreenshot("Passport")
        tap(element("tab.friends"), "the Friends tab")
        waitFor(app.switches.matching(NSPredicate(format: "label CONTAINS[c] %@", "Show my flights here")).firstMatch, "Friends")
        attachScreenshot("Friends")
        tap(element("tab.flights"), "the My Flights tab")
        waitFor(element("nextUp"), "My Flights again")
    }

    /// The flight feed from Friends, on its made-up local feed (UI tests never reach a server): a post, its comments,
    /// and the composer asking for a display name first.
    func testFlightFeed() {
        launchWithDemoFlights()
        waitFor(element("nextUp"), "My Flights", timeout: launchTimeout)
        tap(element("tab.friends"), "the Friends tab")
        tap(element("friends.feed"), "Flight feed in Friends")
        let post = element("feed.post.localpost0000000000001")
        waitFor(post, "a sample post in the feed")
        attachScreenshot("Flight feed")
        let comments = element("feed.comments.localpost0000000000001")
        XCTAssertTrue(reveal(comments), "The post's comments button can't be reached")
        comments.tap()
        waitFor(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "Left side, heading east")).firstMatch,
                "a comment on the post")
        attachScreenshot("Comments")
        tap(button("Done"), "Done on the comments")
        tap(element("feed.compose"), "New post")
        waitFor(element("feed.composer.name"), "the composer's display name field (no feed account yet)")
        attachScreenshot("New post")
        tap(button("Cancel"), "Cancel the new post")
        waitFor(post, "the feed again")
    }

    /// The feed's Activity screen on the made-up feed: with no feed account it asks for a display name, then shows
    /// grouped likes, comments, new followers and mentions.
    func testFlightFeedActivity() {
        launchWithDemoFlights()
        waitFor(element("nextUp"), "My Flights", timeout: launchTimeout)
        tap(element("tab.friends"), "the Friends tab")
        tap(element("friends.feed"), "Flight feed in Friends")
        tap(element("feed.activity"), "the feed's Activity button")
        tap(element("feed.activity.needsName.button"), "Pick a display name on Activity")
        let field = element("feed.name.field")
        tap(field, "the display name field")
        field.typeText("Roshini")
        tap(element("feed.name.save"), "Save the display name")
        waitFor(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "liked your post")).firstMatch,
                "a grouped like on Activity")
        waitFor(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "started following you")).firstMatch,
                "new followers on Activity")
        attachScreenshot("Activity")
    }

    /// Alerts and flight data are one row each on the first page of Settings, with their switches and keys a tap away.
    /// Kept apart from the rest of Settings so each test stays well inside the UI test time limit.
    func testSettingsAlertsAndFlightData() {
        launchWithDemoFlights(["-keepsky.uitest.server", "https://keepsky.invalid"])
        tap(element("header.settings"), "Profile and settings", timeout: launchTimeout)
        waitFor(navigationBar("Settings"), "Settings")

        openSettingsPage(element("settings.alerts"), title: "Alerts") {
            for header in ["Alerts: changes to your flight", "Alerts: schedule and arrival", "Alerts: your journey",
                           "Alerts: friends and live view"] {
                XCTAssertTrue(self.reveal(self.text(header)), "Alerts has no \(header) section")
            }
            XCTAssertTrue(self.reveal(self.button("Send test alert")), "Alerts has no Send test alert")
        }
        openSettingsPage(element("settings.flightData"), title: "Flight data") {
            for header in ["Flight data", "Live positions", "Plane details", "Airport notices (NOTAMs)"] {
                XCTAssertTrue(self.reveal(self.text(header)), "Flight data has no \(header) section")
            }
        }
        tap(navigationBar("Settings").buttons["Done"], "Done")
        waitGone(navigationBar("Settings"), "Settings")
    }

    func testSettingsSectionsAndPages() {
        launchWithDemoFlights(["-keepsky.uitest.server", "https://keepsky.invalid"])
        tap(element("header.settings"), "Profile and settings", timeout: launchTimeout)
        waitFor(navigationBar("Settings"), "Settings")

        XCTAssertTrue(reveal(text("Trip planning")), "Settings has no Trip planning section")
        openSettingsPage(button("Airport routine"), title: "Airport routine")

        XCTAssertTrue(reveal(text("Calendar")), "Settings has no Calendar section")
        XCTAssertTrue(reveal(text("Your devices")), "Settings has no Your devices section")
        openSettingsPage(element("settings.sync"), title: "Sync and email import") {
            let url = self.waitFor(self.element("sync.url"), "the server address field")
            XCTAssertTrue((url.value as? String ?? "").contains("keepsky.invalid"), "The server address isn't filled in")
            self.waitFor(self.button("Create a sync key"), "Create a sync key")
            self.waitFor(self.button("Join with a key from another device"), "Join with a key")
            self.waitFor(self.button("Disconnect this device"), "Disconnect this device")
        }

        XCTAssertTrue(reveal(text("Appearance")), "Settings has no Appearance section")
        openSettingsPage(button("App icon"), title: "App icon")
        XCTAssertTrue(reveal(text("Units")), "Settings has no Units section")
        XCTAssertTrue(reveal(text("Data")), "Settings has no Data section")
        openSettingsPage(button("What's new"), title: "What's new")
        XCTAssertTrue(reveal(text("About")), "Settings has no About section")
        openSettingsPage(element("settings.privacy"), title: "Privacy policy")

        tap(navigationBar("Settings").buttons["Done"], "Done")
        waitGone(navigationBar("Settings"), "Settings")
    }

    // MARK: Larger text

    /// The largest accessibility text size: the main screens still open and their controls can still be reached.
    func testLargestAccessibilityTextSize() {
        // Every step is slower at this text size, so give it more than the default 5 minutes.
        executionTimeAllowance = 600
        launchWithDemoFlights(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
                               "-keepsky.shot.flight", "HY 431", "-keepsky.shot.detent", "full"])
        waitFor(card("header"), "HY 431's details", timeout: launchTimeout)
        // At this size every card is several screens tall, so swipe further and more often to reach the last one.
        assertCards([("gate", "Gates and bags"), ("personal", "Your booking")], last: "personal",
                    maxDrags: 60, dragFrom: 0.88, dragTo: 0.18)
        attachScreenshot("Largest text: details")
        tap(element("detail.done"), "Done")
        waitGone(element("detail.done"), "the flight")
        // At this size the demo-data note fills the top of the list and pushes the next-up card off screen, so check for
        // the list's own header instead.
        waitFor(element("header.settings"), "My Flights")
        tap(element("shell.search"), "the search button")
        waitFor(element("addFlight.search"), "the search field")
        tap(element("addFlight.close"), "Close")
        waitGone(element("addFlight.search"), "search")
        // The search sheet may still be sliding away; at this size the Settings sheet also takes longer to lay out.
        tap(element("header.settings"), "Profile and settings")
        waitFor(navigationBar("Settings"), "Settings", timeout: 30)
        attachScreenshot("Largest text: Settings")
    }

    // MARK: Helpers

    /// Checks each card is on the detail panel with its title, scrolling the panel down to `last`.
    func assertCards(_ expected: [(kind: String, title: String?)], last: String, maxDrags: Int = 30,
                     dragFrom: CGFloat = 0.75, dragTo: CGFloat = 0.35,
                     file: StaticString = #filePath, line: UInt = #line) {
        var pending = expected
        for _ in 0..<maxDrags {
            pending.removeAll { item in
                let c = card(item.kind)
                guard c.exists else { return false }
                guard let title = item.title else { return true }
                return c.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch.exists
            }
            let end = card(last)
            if pending.isEmpty && onScreen(end) { break }
            drag(from: dragFrom, to: dragTo)
        }
        XCTAssertTrue(pending.isEmpty, "Cards missing or without their title: \(pending.map(\.kind))", file: file, line: line)
        let end = card(last)
        XCTAssertTrue(onScreen(end), "Couldn't scroll to the \(last) card", file: file, line: line)
    }

    /// Hittable, or (for a card taller than the screen, whose centre may never be on screen) at least 44 points of it
    /// inside the window.
    func onScreen(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        if e.isHittable { return true }
        let visible = e.frame.intersection(app.windows.firstMatch.frame)
        return !visible.isNull && visible.height >= 44
    }

    /// Opens a page from Settings, checks its title (and anything else in `check`), and goes back.
    func openSettingsPage(_ row: XCUIElement, title: String, check: () -> Void = {},
                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(reveal(row), "Can't reach \(title) in Settings", file: file, line: line)
        tap(row, title, file: file, line: line)
        waitFor(navigationBar(title), title, file: file, line: line)
        check()
        goBack(file: file, line: line)
        waitFor(navigationBar("Settings"), "Settings after \(title)", file: file, line: line)
    }
}
