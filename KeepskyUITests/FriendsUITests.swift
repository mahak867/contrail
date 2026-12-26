import XCTest

/// Friends with a feed account, on made-up people (UI tests never reach a server): pick a name, connect, say yes to
/// comparing after reading what it shares, look at it, and stop. Skipped on iPad, as FeedProfileUITests.
final class FriendsUITests: KeepskyUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(isPad, "The iPhone shell; iPad is covered by SplitViewUITests.")
    }

    func testConnectCompareAndStop() {
        launchWithDemoFlights()
        waitFor(element("nextUp"), "My Flights", timeout: launchTimeout)
        tap(element("tab.friends"), "the Friends tab")
        tap(element("friends.connect"), "Connect in Friends")
        tap(element("friends.pickname"), "Pick your name")
        if element("feed.rules.agree").waitForExistence(timeout: 3) { tap(element("feed.rules.agree"), "the feed rules") }
        let name = element("feed.name.field")
        tap(name, "the name field")
        name.typeText("Test")
        tap(element("feed.name.save"), "Save")
        waitFor(text("H, R, 7, M, 2, Q, X, K"), "your code, letter by letter")
        attachScreenshot("Connect")
        tap(button("Done"), "Done")

        tap(element("friends.look.localana00000000000000"), "Ana's ask to compare")
        waitFor(text("The names of countries you've both flown to"), "what comparing shares")
        attachScreenshot("What comparing shares")
        tap(element("friends.agree.yes"), "Compare")
        tap(element("friends.compare.localana00000000000000"), "the comparison with Ana")
        waitFor(element("compare.more"), "the comparison's menu")
        attachScreenshot("Compare")

        tap(element("compare.more"), "More")
        tap(button("Stop comparing"), "Stop comparing in the menu")
        waitFor(text("Stop comparing with Ana?"), "the question before stopping")
        tap(button("Stop comparing"), "Stop comparing in the question")
        waitFor(element("friends.ask.localana00000000000000"), "Ana back to not comparing")
    }
}
