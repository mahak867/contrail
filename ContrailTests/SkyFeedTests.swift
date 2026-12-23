import XCTest
@testable import Contrail

final class SkyFeedTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)

    // MARK: Problems

    func testRateLimitAndServerTroubleAreBusy() {
        XCTAssertEqual(SkyFeedProblem.of(NetError.rateLimited), .busy)
        XCTAssertEqual(SkyFeedProblem.of(NetError.http(503, "")), .busy)
        XCTAssertEqual(SkyFeedProblem.of(NetError.http(500, "oops")), .busy)
    }

    func testEverythingElseIsUnreachable() {
        XCTAssertEqual(SkyFeedProblem.of(URLError(.notConnectedToInternet)), .unreachable)
        XCTAssertEqual(SkyFeedProblem.of(URLError(.timedOut)), .unreachable)
        XCTAssertEqual(SkyFeedProblem.of(NetError.http(403, "")), .unreachable)
        XCTAssertEqual(SkyFeedProblem.of(NetError.decoding("planes")), .unreachable)
    }

    // MARK: The note over the chart

    func testNoNoteWhileAnswersComeIn() {
        XCTAssertFalse(SkyFeed.showsStaleNote(problem: nil, lastAnswer: now.addingTimeInterval(-50), now: now))
    }

    func testOneMissedAnswerIsNotCalledOut() {
        XCTAssertFalse(SkyFeed.showsStaleNote(problem: .unreachable, lastAnswer: now.addingTimeInterval(-6), now: now))
    }

    func testARunOfFailuresIsCalledOut() {
        XCTAssertTrue(SkyFeed.showsStaleNote(problem: .unreachable, lastAnswer: now.addingTimeInterval(-15), now: now))
        XCTAssertTrue(SkyFeed.showsStaleNote(problem: .busy, lastAnswer: now.addingTimeInterval(-40), now: now))
    }

    func testNoNoteWithoutAnyAnswerYet() {
        // With no answer ever, there are no planes on screen to call out; the empty sky says what's wrong instead.
        XCTAssertFalse(SkyFeed.showsStaleNote(problem: .busy, lastAnswer: nil, now: now))
    }

    // MARK: Finding your position

    func testSlowFixOnlyAfterAWhileAndOnlyWithoutAFix() {
        let opened = now.addingTimeInterval(-20)
        XCTAssertTrue(SkyFeed.fixIsSlow(openedAt: opened, now: now, hasFix: false))
        XCTAssertFalse(SkyFeed.fixIsSlow(openedAt: opened, now: now, hasFix: true))
        XCTAssertFalse(SkyFeed.fixIsSlow(openedAt: now.addingTimeInterval(-5), now: now, hasFix: false))
    }

    // MARK: Fetch results

    func testFetchResultsCompare() {
        XCTAssertEqual(SkyFetch.planes([]), SkyFetch.planes([]))
        XCTAssertNotEqual(SkyFetch.failed(.busy), SkyFetch.failed(.unreachable))
        XCTAssertNotEqual(SkyFetch.planes([]), SkyFetch.failed(.unreachable))
    }
}
