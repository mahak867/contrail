import UIKit
import XCTest

/// Profiles on the flight feed, on its made-up local feed (UI tests never reach a server): from a post's author to
/// their profile, its photo grid and their followers. Skipped on iPad, where Friends sits in the split view.
final class FeedProfileUITests: ContrailUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(isPad, "The iPhone shell; iPad is covered by SplitViewUITests.")
    }

    func testProfileFromAPostThenFollowers() {
        launchWithDemoFlights()
        waitFor(element("nextUp"), "My Flights", timeout: launchTimeout)
        tap(element("tab.friends"), "the Friends tab")
        tap(element("friends.feed"), "Flight feed in Friends")
        tap(element("feed.author.localpost0000000000001"), "the author of the first post")
        waitFor(element("profile.header"), "the profile header")
        XCTAssertTrue(reveal(element("profile.tile.localpost0000000000001")), "The post isn't in the profile's grid")
        attachScreenshot("Profile")

        drag(from: 0.3, to: 0.8)
        tap(element("profile.followers"), "Followers on the profile")
        waitFor(element("people.row.localkenji000000000000"), "a follower in the list")
        attachScreenshot("Followers")
    }
}
