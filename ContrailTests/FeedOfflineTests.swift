import XCTest
@testable import Contrail

// The flight feed on a bad network: back-off timing, Retry-After, the outbox's order and dedupe, idempotency keys,
// optimistic likes, failures, paging and the disk cache. All pure; nothing here touches the network.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let server = "https://contrail.example.workers.dev"
private let postA = "AAECAwQFBgcICQoLDA0ODw"
private let postB = "BBECAwQFBgcICQoLDA0ODw"

private func post(_ n: Int, at: Date = t0, caption: String = "") -> FeedOutboxItem {
    FeedOutboxItem(id: UUID(), server: server, caption: caption.isEmpty ? "Post \(n)" : caption, flight: nil, photoFile: nil,
                   pixelWidth: 0, pixelHeight: 0, createdAt: at.addingTimeInterval(Double(n)))
}

private func feedPost(_ id: String, liked: Bool = false, likes: Int = 10, mine: Bool = false, caption: String = "Hello",
                      created: Date = t0) -> FeedPost {
    FeedPost(id: id, author: FeedAuthor(id: "author", displayName: "Ana"), caption: caption, flight: nil, photo: nil,
             likes: likes, comments: 0, likedByMe: liked, mine: mine, status: "visible", createdAt: created.timeIntervalSince1970 * 1000)
}

final class FeedOutboxBackoffTests: XCTestCase {
    func testBackoffDoublesFromFiveSecondsUpToTenMinutes() {
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 0), 0)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 1), 5)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 2), 10)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 3), 20)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 4), 40)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 7), 320)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 8), 600, "capped at ten minutes")
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 500), 600)
    }

    func testJitterOnlyScalesDownAndNeverBelowHalf() {
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 3, jitter: 0.5), 10)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 3, jitter: 0.75), 15)
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 3, jitter: 0.1), 10, "kept at half")
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 3, jitter: 3), 20, "never more than the full wait")
        XCTAssertEqual(FeedOutbox.backoff(afterAttempts: 20, jitter: 0.5), 300)
    }

    func testNextAttemptWaitsForRetryAfterAndBacksOffOtherwise() {
        let later = t0.addingTimeInterval(540)
        XCTAssertEqual(FeedOutbox.nextAttempt(after: .rateLimited(until: later), attempts: 1, now: t0), later)
        XCTAssertEqual(FeedOutbox.nextAttempt(after: .rateLimited(until: t0.addingTimeInterval(-30)), attempts: 1, now: t0),
                       t0.addingTimeInterval(1), "a Retry-After already past still waits a second")
        XCTAssertEqual(FeedOutbox.nextAttempt(after: .serverDown, attempts: 3, now: t0), t0.addingTimeInterval(20))
        XCTAssertEqual(FeedOutbox.nextAttempt(after: .timedOut, attempts: 1, now: t0), t0.addingTimeInterval(5))
        XCTAssertEqual(FeedOutbox.nextAttempt(after: .offline, attempts: 9, now: t0), t0.addingTimeInterval(10),
                       "offline waits only a short pause, however often it failed")
        XCTAssertNil(FeedOutbox.nextAttempt(after: .permanent("no"), attempts: 1, now: t0))
    }

    func testMarkFailedFollowsTheBackoffAndStopsAfterMaxAttempts() {
        let item = post(1)
        var box = FeedOutbox()
        box.enqueue(item)
        var now = t0
        for n in 1..<FeedOutbox.maxAttempts {
            box.markSending(item.id)
            box.markFailed(item.id, failure: .serverDown, now: now)
            let stored = box.items[0]
            XCTAssertEqual(stored.state, .waiting)
            XCTAssertEqual(stored.attempts, n)
            XCTAssertEqual(stored.nextAttemptAt, now.addingTimeInterval(FeedOutbox.backoff(afterAttempts: n)))
            now = stored.nextAttemptAt ?? now
        }
        box.markFailed(item.id, failure: .serverDown, now: now)
        XCTAssertEqual(box.items[0].state, .failed)
        XCTAssertNotNil(box.items[0].failure)
        XCTAssertNil(box.items[0].nextAttemptAt)
    }

    func testRateLimitedAndOfflineNeverStopByThemselves() {
        let item = post(1)
        var box = FeedOutbox()
        box.enqueue(item)
        for _ in 0..<30 {
            box.markFailed(item.id, failure: .rateLimited(until: t0.addingTimeInterval(120)), now: t0)
            box.markFailed(item.id, failure: .offline, now: t0)
        }
        XCTAssertEqual(box.items[0].state, .waiting)
        XCTAssertTrue(box.items[0].waitsForConnection)
    }

    func testPermanentFailureStopsAtOnceAndRetryStartsOver() {
        let item = post(1)
        var box = FeedOutbox()
        box.enqueue(item)
        box.markFailed(item.id, failure: .permanent("That text can't be posted."), now: t0)
        XCTAssertEqual(box.items[0].state, .failed)
        XCTAssertEqual(box.items[0].failure, "That text can't be posted.")
        box.retry(item.id)
        XCTAssertEqual(box.items[0].state, .waiting)
        XCTAssertEqual(box.items[0].attempts, 1, "still counts as tried, so the next try looks on the server first")
        XCTAssertNil(box.items[0].nextAttemptAt)
    }

    func testConnectionReturnedReleasesOnlyItemsWaitingForIt() {
        let a = post(1), b = post(2)
        var box = FeedOutbox()
        box.enqueue(a)
        box.enqueue(b)
        box.markFailed(a.id, failure: .offline, now: t0)
        box.markFailed(b.id, failure: .rateLimited(until: t0.addingTimeInterval(300)), now: t0)
        box.connectionReturned()
        XCTAssertNil(box.items[0].nextAttemptAt)
        XCTAssertEqual(box.items[1].nextAttemptAt, t0.addingTimeInterval(300), "the server's wait still holds")
    }

    func testRetryAfterHeaderIsKeptBetweenOneSecondAndAnHour() {
        XCTAssertEqual(FeedRetryAfter.seconds(header: "120", now: t0), 120)
        XCTAssertEqual(FeedRetryAfter.seconds(header: nil, now: t0), FeedRetryAfter.fallback)
        XCTAssertEqual(FeedRetryAfter.seconds(header: "soon", now: t0), FeedRetryAfter.fallback)
        XCTAssertEqual(FeedRetryAfter.seconds(header: "0", now: t0), 1)
        XCTAssertEqual(FeedRetryAfter.seconds(header: "86400", now: t0), 3600)
        XCTAssertEqual(FeedRetryAfter.minutesLeft(until: t0.addingTimeInterval(61), now: t0), 2)
        XCTAssertEqual(FeedRetryAfter.minutesLeft(until: t0.addingTimeInterval(-5), now: t0), 1)
    }

    func testRateLimitClockKeepsEachKindOfRequestApart() {
        let clock = FeedRateLimitClock()
        clock.record(header: "30", bucket: .like, now: t0)
        XCTAssertEqual(clock.retryAt(.like, now: t0), t0.addingTimeInterval(30))
        XCTAssertNil(clock.retryAt(.post, now: t0))
        XCTAssertEqual(clock.retryAt(nil, now: t0), t0.addingTimeInterval(30))
        XCTAssertNil(clock.retryAt(.like, now: t0.addingTimeInterval(31)), "over once the wait has passed")
        clock.clear()
        XCTAssertNil(clock.retryAt(nil, now: t0))
    }

    func testRequestsCountAgainstTheRightLimit() {
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "GET", path: "/v1/social/posts"), .read)
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "PUT", path: "/v1/social/posts/\(postA)/like"), .like)
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "DELETE", path: "/v1/social/posts/\(postA)/like"), .like)
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "POST", path: "/v1/social/posts/\(postA)/comments"), .comment)
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "POST", path: "/v1/social/posts"), .post)
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "POST", path: "/v1/social/uploads"), .post)
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "PUT", path: "/v1/social/follows/\(postA)"), .follow)
        XCTAssertEqual(FeedOutboxItem.bucket(for: .comment), .comment)
    }
}

final class FeedOutboxOrderTests: XCTestCase {
    func testPostsGoOutOldestFirstOneAtATime() {
        let first = post(1), second = post(2)
        var box = FeedOutbox()
        box.enqueue(first)
        box.enqueue(second)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, first.id)
        box.markSending(first.id)
        XCTAssertNil(box.nextReady(server: server, now: t0), "one request at a time")
        box.remove(first.id)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, second.id)
    }

    func testAWaitingPostHoldsBackLaterPostsButNotLikes() {
        let first = post(1), second = post(2)
        let like = FeedOutboxItem.like(server: server, postID: postA, liked: true, likedBefore: false, createdAt: t0.addingTimeInterval(3))
        var box = FeedOutbox()
        box.enqueue(first)
        box.enqueue(second)
        box.enqueue(like)
        box.markFailed(first.id, failure: .rateLimited(until: t0.addingTimeInterval(300)), now: t0)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, like.id, "posts keep their order; the like isn't held")
        box.remove(like.id)
        XCTAssertNil(box.nextReady(server: server, now: t0), "the second post waits behind the first")
        XCTAssertEqual(box.nextWake(server: server, now: t0), t0.addingTimeInterval(300))
        XCTAssertEqual(box.nextReady(server: server, now: t0.addingTimeInterval(300))?.id, first.id)
    }

    func testTheOldestItemOfAnyKindGoesFirst() {
        let comment = FeedOutboxItem.comment(server: server, postID: postA, text: "Nice", createdAt: t0)
        let later = post(5)
        let like = FeedOutboxItem.like(server: server, postID: postB, liked: true, likedBefore: false, createdAt: t0.addingTimeInterval(9))
        var box = FeedOutbox()
        box.enqueue(comment)
        box.enqueue(later)
        box.enqueue(like)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, comment.id)
        box.remove(comment.id)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, later.id)
        box.remove(later.id)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, like.id)
    }

    func testCommentsOnAPostKeepTheirOrder() {
        let one = FeedOutboxItem.comment(server: server, postID: postA, text: "One", createdAt: t0)
        let two = FeedOutboxItem.comment(server: server, postID: postA, text: "Two", createdAt: t0.addingTimeInterval(20))
        var box = FeedOutbox()
        box.enqueue(one)
        box.enqueue(two)
        box.markFailed(one.id, failure: .timedOut, now: t0)
        XCTAssertNil(box.nextReady(server: server, now: t0), "two never overtakes one")
        XCTAssertEqual(box.nextReady(server: server, now: t0.addingTimeInterval(5))?.id, one.id)
        XCTAssertEqual(box.comments(postID: postA, server: server).map(\.text), ["One", "Two"])
    }

    func testAStoppedPostDoesNotBlockTheOthers() {
        let bad = post(1), good = post(2)
        var box = FeedOutbox()
        box.enqueue(bad)
        box.enqueue(good)
        box.markFailed(bad.id, failure: .permanent("no"), now: t0)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, good.id)
    }

    func testRetryAfterHoldsSkipOnlyTheirKind() {
        let comment = FeedOutboxItem.comment(server: server, postID: postA, text: "Hi", createdAt: t0)
        let like = FeedOutboxItem.like(server: server, postID: postA, liked: true, likedBefore: false, createdAt: t0.addingTimeInterval(1))
        var box = FeedOutbox()
        box.enqueue(comment)
        box.enqueue(like)
        let holds: [FeedOutboxItem.Kind: Date] = [.comment: t0.addingTimeInterval(60)]
        XCTAssertEqual(box.nextReady(server: server, now: t0, holds: holds)?.id, like.id)
        box.remove(like.id)
        XCTAssertNil(box.nextReady(server: server, now: t0, holds: holds))
        XCTAssertEqual(box.nextWake(server: server, now: t0, holds: holds), t0.addingTimeInterval(60))
    }

    func testItemsForAnotherServerNeverGo() {
        var other = post(1)
        other.server = "https://other.example"
        var box = FeedOutbox()
        box.enqueue(other)
        XCTAssertNil(box.nextReady(server: server, now: t0))
        XCTAssertEqual(box.dropOtherServers(keeping: server).count, 1)
        XCTAssertTrue(box.isEmpty)
    }

    func testAnItemCutOffMidSendWaitsAgainAndCountsAsTried() {
        let item = post(1)
        var box = FeedOutbox()
        box.enqueue(item)
        box.markSending(item.id)
        box.recoverAfterLaunch()
        XCTAssertEqual(box.items[0].state, .waiting)
        XCTAssertEqual(box.items[0].attempts, 1)
        XCTAssertEqual(box.nextReady(server: server, now: t0)?.id, item.id)
    }
}

final class FeedOutboxDedupeTests: XCTestCase {
    func testTheSameItemIsNeverAddedTwice() {
        let item = post(1)
        var box = FeedOutbox()
        XCTAssertEqual(box.enqueue(item), .added)
        XCTAssertEqual(box.enqueue(item), .duplicate)
        XCTAssertEqual(box.items.count, 1)
    }

    func testADoubleTapOnSendIsOneComment() {
        var box = FeedOutbox()
        XCTAssertEqual(box.enqueue(.comment(server: server, postID: postA, text: "Great shot", createdAt: t0)), .added)
        XCTAssertEqual(box.enqueue(.comment(server: server, postID: postA, text: "Great shot", createdAt: t0.addingTimeInterval(2))), .duplicate)
        XCTAssertEqual(box.enqueue(.comment(server: server, postID: postB, text: "Great shot", createdAt: t0.addingTimeInterval(2))), .added,
                       "the same words on another post are another comment")
        XCTAssertEqual(box.enqueue(.comment(server: server, postID: postA, text: "Great shot", createdAt: t0.addingTimeInterval(30))), .added,
                       "the same words later are meant")
        XCTAssertEqual(box.items.count, 3)
    }

    func testADoubleTapOnPostIsOnePost() {
        var box = FeedOutbox()
        XCTAssertEqual(box.enqueue(post(0, caption: "Sunset")), .added)
        XCTAssertEqual(box.enqueue(post(1, caption: "Sunset")), .duplicate)
        XCTAssertEqual(box.enqueue(post(2, caption: "Sunrise")), .added)
    }

    func testLikeThenUnlikeWhileOfflineSendsNothing() {
        var box = FeedOutbox()
        XCTAssertEqual(box.enqueue(.like(server: server, postID: postA, liked: true, likedBefore: false)), .added)
        XCTAssertEqual(box.enqueue(.like(server: server, postID: postA, liked: false, likedBefore: true)), .cancelledOut)
        XCTAssertTrue(box.isEmpty)
    }

    func testManyTapsLeaveOneLikeWithTheLastWish() {
        var box = FeedOutbox()
        box.enqueue(.like(server: server, postID: postA, liked: false, likedBefore: true))
        box.enqueue(.like(server: server, postID: postB, liked: true, likedBefore: false))
        XCTAssertEqual(box.enqueue(.like(server: server, postID: postA, liked: true, likedBefore: false)), .cancelledOut)
        XCTAssertEqual(box.enqueue(.like(server: server, postID: postA, liked: false, likedBefore: true)), .added)
        let likesOnA = box.items.filter { $0.postID == postA }
        XCTAssertEqual(likesOnA.count, 1)
        XCTAssertEqual(likesOnA.first?.liked, false)
        XCTAssertEqual(likesOnA.first?.likedBefore, true)
        XCTAssertEqual(box.pendingLike(postID: postA, server: server)?.liked, false)
    }

    func testAWaitingLikeIsReplacedButOneBeingSentStays() {
        var box = FeedOutbox()
        let sending = FeedOutboxItem.like(server: server, postID: postA, liked: true, likedBefore: false)
        box.enqueue(sending)
        box.markSending(sending.id)
        XCTAssertEqual(box.enqueue(.like(server: server, postID: postA, liked: false, likedBefore: true)), .added)
        XCTAssertEqual(box.items.count, 2)
        XCTAssertEqual(box.enqueue(.like(server: server, postID: postA, liked: true, likedBefore: false)), .cancelledOut,
                       "a tap back to what's being sent needs nothing more")
        XCTAssertEqual(box.items.map(\.id), [sending.id])
    }

    func testWaitingPostsAreCappedButLikesStillQueue() {
        var box = FeedOutbox()
        for n in 0..<FeedOutbox.maxPosts {
            XCTAssertEqual(box.enqueue(post(n * 20, caption: "Post \(n)")), .added)
        }
        XCTAssertEqual(box.enqueue(post(999, caption: "One more")), .full)
        XCTAssertEqual(box.enqueue(.like(server: server, postID: postA, liked: true, likedBefore: false)), .added)
    }

    func testALostAnswerIsFoundOnTheServerInsteadOfPostingTwice() {
        let item = FeedOutboxItem(server: server, caption: "Night arrival", flight: nil, photoFile: nil,
                                  pixelWidth: 0, pixelHeight: 0, createdAt: t0)
        let mine = [feedPost(postB, mine: true, caption: "Something else", created: t0.addingTimeInterval(5)),
                    feedPost(postA, mine: true, caption: "Night arrival", created: t0.addingTimeInterval(4))]
        XCTAssertEqual(FeedOutbox.alreadyPosted(item, in: mine)?.id, postA)
        let old = [feedPost(postA, mine: true, caption: "Night arrival", created: t0.addingTimeInterval(-3600))]
        XCTAssertNil(FeedOutbox.alreadyPosted(item, in: old), "an older post with the same words is another post")
    }

    func testALostCommentIsFoundOnTheServerInsteadOfCommentingTwice() {
        let item = FeedOutboxItem.comment(server: server, postID: postA, text: "Lovely", createdAt: t0)
        let author = FeedAuthor(id: "me", displayName: "Me")
        let mineNow = FeedComment(id: postB, author: author, text: "Lovely", status: "visible",
                                  createdAt: t0.addingTimeInterval(3).timeIntervalSince1970 * 1000, mine: true, canDelete: true)
        let someoneElse = FeedComment(id: postA, author: FeedAuthor(id: "x", displayName: "X"), text: "Lovely", status: "visible",
                                      createdAt: t0.addingTimeInterval(3).timeIntervalSince1970 * 1000, mine: false, canDelete: false)
        XCTAssertEqual(FeedOutbox.alreadyCommented(item, in: [someoneElse, mineNow])?.id, postB)
        XCTAssertNil(FeedOutbox.alreadyCommented(item, in: [someoneElse]))
    }

    func testEachItemHasItsOwnIdempotencyKeyOnTheRequest() {
        let item = post(1)
        let other = post(2)
        XCTAssertNotEqual(item.idempotencyKey, other.idempotencyKey)
        XCTAssertEqual(item.idempotencyKey, item.idempotencyKey.lowercased())
        let identity = FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!
        let feedClient = FlightFeedClient(baseURL: URL(string: server)!, identity: identity)
        let keyed = feedClient.withIdempotencyKey(feedClient.addCommentRequest(postID: postA, text: "Hi"), key: item.idempotencyKey)
        XCTAssertEqual(keyed?.value(forHTTPHeaderField: FlightFeedClient.idempotencyHeader), item.idempotencyKey)
        let odd = feedClient.withIdempotencyKey(feedClient.addCommentRequest(postID: postA, text: "Hi"), key: "a b\nc")
        XCTAssertNil(odd?.value(forHTTPHeaderField: FlightFeedClient.idempotencyHeader), "only plain keys go in a header")
        XCTAssertNil(feedClient.withIdempotencyKey(nil, key: item.idempotencyKey))
    }

    func testWaitingLikesShowOnThePostsAndApplyingTwiceChangesNothing() {
        var box = FeedOutbox()
        box.enqueue(.like(server: server, postID: postA, liked: true, likedBefore: false))
        let fresh = [feedPost(postA, liked: false, likes: 18), feedPost(postB, liked: true, likes: 3)]
        let once = box.applyPending(to: fresh, server: server)
        XCTAssertEqual(once[0].likedByMe, true)
        XCTAssertEqual(once[0].likes, 19)
        XCTAssertEqual(once[1], fresh[1])
        XCTAssertEqual(box.applyPending(to: once, server: server), once)
        XCTAssertEqual(box.applyPending(to: fresh, server: "https://other.example"), fresh)
    }

    func testTheQueueSurvivesARelaunch() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FeedOutboxTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = FeedOutboxDisk(directory: dir)
        var box = FeedOutbox()
        box.enqueue(post(1))
        box.enqueue(.like(server: server, postID: postA, liked: true, likedBefore: false, createdAt: t0))
        box.enqueue(.comment(server: server, postID: postA, text: "Hi", createdAt: t0))
        disk.save(box)
        XCTAssertTrue(disk.hasQueue)
        XCTAssertEqual(disk.load(), box)
        disk.save(FeedOutbox())
        XCTAssertFalse(disk.hasQueue, "an empty queue leaves no file")
    }
}

final class FeedFailureTests: XCTestCase {
    func testErrorsAreSortedByWhatCanBeDone() {
        XCTAssertEqual(FeedFailure.classify(BackendError.unreachable), .offline)
        XCTAssertEqual(FeedFailure.classify(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(FeedFailure.classify(URLError(.timedOut)), .timedOut)
        XCTAssertEqual(FeedFailure.classify(BackendError.http(503, nil)), .serverDown)
        XCTAssertEqual(FeedFailure.classify(BackendError.http(429, nil), now: t0, retryAt: t0.addingTimeInterval(90)),
                       .rateLimited(until: t0.addingTimeInterval(90)))
        XCTAssertEqual(FeedFailure.classify(FlightFeedError.rateLimited, now: t0),
                       .rateLimited(until: t0.addingTimeInterval(FeedRetryAfter.fallback)))
        if case .permanent = FeedFailure.classify(FlightFeedError.textNotAllowed) {} else { XCTFail("refused text is permanent") }
        if case .failed = FeedFailure.classify(BackendError.decoding) {} else { XCTFail("an unreadable answer may work next time") }
    }

    func testConnectionErrorsCountAsOfflineOnlyWhenTheDeviceIsOffline() {
        let reach = BackendError.unreachable.localizedDescription
        let connectionErrors: [Error] = [
            BackendError.unreachable,
            URLError(.cannotFindHost),
            URLError(.dnsLookupFailed),
            URLError(.secureConnectionFailed),
            URLError(.badServerResponse),
        ]
        for error in connectionErrors {
            XCTAssertEqual(FeedFailure.classify(error, deviceOnline: false), .offline, "\(error) with no network")
            XCTAssertEqual(FeedFailure.classify(error, deviceOnline: true), .failed(reach), "\(error) with the network up")
        }
        // The device's own network going away always means waiting for a connection, whatever the reading says.
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cancelled] {
            XCTAssertEqual(FeedFailure.classify(URLError(code), deviceOnline: true), .offline, "\(code) with the network up")
        }
        // Left out, the reading is the old one (a screen deciding whether to show saved posts).
        XCTAssertEqual(FeedFailure.classify(URLError(.cannotFindHost)), .offline)
        // The rest doesn't depend on the network.
        XCTAssertEqual(FeedFailure.classify(URLError(.timedOut), deviceOnline: true), .timedOut)
        XCTAssertEqual(FeedFailure.classify(URLError(.timedOut), deviceOnline: false), .timedOut)
        XCTAssertEqual(FeedFailure.classify(BackendError.http(503, nil), deviceOnline: true), .serverDown)
        XCTAssertEqual(FeedFailure.classify(BackendError.http(429, nil), now: t0, retryAt: t0.addingTimeInterval(90), deviceOnline: true),
                       .rateLimited(until: t0.addingTimeInterval(90)))
        if case .permanent = FeedFailure.classify(FlightFeedError.textNotAllowed, deviceOnline: true) {} else { XCTFail("refused text is permanent") }
        XCTAssertFalse(FeedFailure.classify(URLError(.cannotFindHost), deviceOnline: true).isOffline)
        XCTAssertTrue(FeedFailure.classify(URLError(.cannotFindHost), deviceOnline: true).isRetryable)
    }

    func testAnUnreachableServerWithTheNetworkUpStopsAfterMaxAttempts() {
        let item = post(1)
        var box = FeedOutbox()
        box.enqueue(item)
        var now = t0
        let failure = FeedFailure.classify(URLError(.cannotFindHost), deviceOnline: true)
        for n in 1..<FeedOutbox.maxAttempts {
            box.markSending(item.id)
            box.markFailed(item.id, failure: failure, now: now)
            XCTAssertEqual(box.items[0].state, .waiting)
            XCTAssertFalse(box.items[0].waitsForConnection, "the network is up, so it isn't waiting for one")
            XCTAssertEqual(box.items[0].nextAttemptAt, now.addingTimeInterval(FeedOutbox.backoff(afterAttempts: n)))
            now = box.items[0].nextAttemptAt ?? now
        }
        box.markFailed(item.id, failure: failure, now: now)
        XCTAssertEqual(box.items[0].state, .failed, "stops with Try again and Delete")
        XCTAssertEqual(box.items[0].failure, BackendError.unreachable.localizedDescription)
        XCTAssertNil(box.items[0].nextAttemptAt)
    }

    func testOnlyNetworkAndServerTroubleIsKeptForLater() {
        XCTAssertTrue(FeedFailure.offline.queuesForLater)
        XCTAssertTrue(FeedFailure.timedOut.queuesForLater)
        XCTAssertTrue(FeedFailure.serverDown.queuesForLater)
        XCTAssertTrue(FeedFailure.rateLimited(until: t0).queuesForLater)
        XCTAssertFalse(FeedFailure.failed("x").queuesForLater)
        XCTAssertFalse(FeedFailure.permanent("x").queuesForLater)
        XCTAssertFalse(FeedFailure.permanent("x").isRetryable)
    }

    func testMessagesArePlain() {
        XCTAssertFalse(FeedFailure.serverDown.message().contains("503"))
        XCTAssertFalse(FeedFailure.timedOut.message().isEmpty)
        XCTAssertEqual(FeedToast.failure(.offline).style, .warning)
        XCTAssertEqual(FeedToast.queued("Saved.").style, .info)
    }

    func testScreenStatePrefersContentThenLoadingThenFailure() {
        XCTAssertEqual(FeedScreenState.resolve(hasContent: true, isLoading: false, hasLoaded: true, failure: .offline), .content)
        XCTAssertEqual(FeedScreenState.resolve(hasContent: false, isLoading: true, hasLoaded: false, failure: .offline), .loading)
        XCTAssertEqual(FeedScreenState.resolve(hasContent: false, isLoading: false, hasLoaded: false, failure: .serverDown), .failed(.serverDown))
        XCTAssertEqual(FeedScreenState.resolve(hasContent: false, isLoading: false, hasLoaded: true, failure: nil), .empty)
        XCTAssertEqual(FeedScreenState.resolve(hasContent: false, isLoading: false, hasLoaded: false, failure: nil), .loading)
    }
}

final class FeedOptimisticLikeTests: XCTestCase {
    func testATapShowsAtOnceAndAFailurePutsItBack() {
        var likes = FeedOptimisticLikes()
        let before = FeedOptimisticLikes.State(liked: false, likes: 7)
        XCTAssertEqual(likes.tap(postID: postA, current: before), FeedOptimisticLikes.State(liked: true, likes: 8))
        XCTAssertEqual(likes.nextRequest(postID: postA), true)
        XCTAssertTrue(likes.isBusy(postA))
        XCTAssertEqual(likes.wanted(postA), true)
        XCTAssertEqual(likes.failed(postID: postA), before)
        XCTAssertFalse(likes.isBusy(postA))
        XCTAssertNil(likes.wanted(postA))
    }

    func testTapsBackWhileARequestIsOutSendNothingMore() {
        var likes = FeedOptimisticLikes()
        _ = likes.tap(postID: postA, current: FeedOptimisticLikes.State(liked: false, likes: 7))
        XCTAssertEqual(likes.nextRequest(postID: postA), true)
        // Unlike and like again while the first request is out: the wish is back where the request is going.
        _ = likes.tap(postID: postA, current: FeedOptimisticLikes.State(liked: true, likes: 8))
        _ = likes.tap(postID: postA, current: FeedOptimisticLikes.State(liked: false, likes: 7))
        XCTAssertNil(likes.nextRequest(postID: postA), "a request is already out")
        XCTAssertEqual(likes.succeeded(postID: postA, result: FeedOptimisticLikes.State(liked: true, likes: 8)), FeedOptimisticLikes.State(liked: true, likes: 8))
        XCTAssertNil(likes.nextRequest(postID: postA))
    }

    func testAChangedWishWhileARequestIsOutSendsOneMore() {
        var likes = FeedOptimisticLikes()
        _ = likes.tap(postID: postA, current: FeedOptimisticLikes.State(liked: false, likes: 7))
        XCTAssertEqual(likes.nextRequest(postID: postA), true)
        _ = likes.tap(postID: postA, current: FeedOptimisticLikes.State(liked: true, likes: 8))
        XCTAssertNil(likes.succeeded(postID: postA, result: FeedOptimisticLikes.State(liked: true, likes: 8)), "the wish changed: one more request")
        XCTAssertEqual(likes.nextRequest(postID: postA), false)
        XCTAssertEqual(likes.succeeded(postID: postA, result: FeedOptimisticLikes.State(liked: false, likes: 7)), FeedOptimisticLikes.State(liked: false, likes: 7))
        XCTAssertNil(likes.nextRequest(postID: postA))
    }
}

final class FeedPagingAndCacheTests: XCTestCase {
    func testARefreshKeepsWhatWasScrolledThrough() {
        let shown = (1...6).map { feedPost("post\($0)") }
        let fresh = FeedPage(posts: [feedPost("new1"), feedPost("post1"), feedPost("post2")], next: "cursor-fresh")
        let merged = FeedPaging.refreshed(fresh: fresh, existing: shown, existingNext: "cursor-old")
        XCTAssertEqual(merged.posts.map(\.id), ["new1", "post1", "post2", "post3", "post4", "post5", "post6"])
        XCTAssertEqual(merged.next, "cursor-old")
        XCTAssertEqual(FeedPaging.newOnTop(fresh: merged.posts, existing: shown), 1)
    }

    func testForYouKeepsYourNewPostsOnTopForAnHour() {
        let now = t0.addingTimeInterval(7200)
        let ranked = [feedPost("ranked1", created: t0), feedPost("ranked2", created: t0)]
        let older = feedPost("mine-old", mine: true, created: now.addingTimeInterval(-3700))
        let first = feedPost("mine-1", mine: true, created: now.addingTimeInterval(-600))
        let second = feedPost("mine-2", mine: true, created: now.addingTimeInterval(-60))
        let kept = FeedPaging.keepingOwn([first, older, second, second], on: ranked, now: now)
        XCTAssertEqual(kept.map(\.id), ["mine-2", "mine-1", "ranked1", "ranked2"], "newest first, each once, older than an hour gone")
        // A post the ranked page already has isn't shown twice.
        XCTAssertEqual(FeedPaging.keepingOwn([first], on: [feedPost("ranked1"), first], now: now).map(\.id), ["mine-1", "ranked1"])
        XCTAssertEqual(FeedPaging.keepingOwn([], on: ranked, now: now).map(\.id), ["ranked1", "ranked2"])
    }

    func testANextPageNeverRepeatsAPost() {
        let shown = [feedPost("a"), feedPost("b")]
        let page = [feedPost("b"), feedPost("c"), feedPost("c")]
        XCTAssertEqual(FeedPaging.appending(page, to: shown).map(\.id), ["a", "b", "c"])
    }

    func testCachedPostsComeBackAndOldOnesDont() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FeedCacheTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FeedDiskCache(directory: dir)
        let key = FeedDiskCache.key(server: server, scope: .everyone, routes: [])
        XCTAssertTrue(cache.save(posts: [feedPost(postA), feedPost(postB)], next: nil, key: key, now: t0))
        XCTAssertEqual(cache.load(key: key, now: t0.addingTimeInterval(60))?.posts.map(\.id), [postA, postB])
        XCTAssertNil(cache.load(key: key, now: t0.addingTimeInterval(FeedDiskCache.maxAge + 1)))
        XCTAssertNotEqual(key, FeedDiskCache.key(server: server, scope: .mine, routes: []))
        XCTAssertFalse(key.contains("contrail"), "no address is spelled out on disk")
    }

    func testTheCacheKeepsOnlyTheNewestPostsWithACursorAfterThem() {
        let many = (0..<(FeedDiskCache.maxPosts + 5)).map { i in
            feedPost(String(format: "p%021d", i), created: t0.addingTimeInterval(Double(-i)))
        }
        let entry = FeedDiskCache.trimmed(posts: many, next: "server-cursor", savedAt: t0)
        XCTAssertEqual(entry.posts.count, FeedDiskCache.maxPosts)
        XCTAssertNotEqual(entry.next, "server-cursor", "the cursor continues after the last post kept")
        XCTAssertEqual(entry.next, entry.posts.last.flatMap { FeedPaging.cursor(after: $0) })
    }

    func testTheOfflineMemoRemembersTheAccountPerServer() {
        let suite = "FeedOfflineTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("no defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let memo = FeedOfflineMemo(defaults: defaults)
        XCTAssertFalse(memo.feedWasOn(server: server))
        memo.setFeedOn(true, server: server)
        XCTAssertTrue(memo.feedWasOn(server: server))
        XCTAssertFalse(memo.feedWasOn(server: "https://other.example"))
        let me = FeedAccount(id: "me", displayName: "Roshini", createdAt: 1)
        memo.setAccount(me, server: server)
        XCTAssertEqual(memo.account(server: server), me)
        memo.setAccount(nil, server: server)
        XCTAssertNil(memo.account(server: server))
    }
}
