import XCTest
@testable import Contrail

private let activityBase = URL(string: "https://contrail.example.workers.dev")!
private let activityClient = FlightFeedClient(baseURL: activityBase, identity: FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!)

private func person(_ name: String, following: Bool = false) -> FeedActivityActor {
    FeedActivityActor(id: "id-\(name)", displayName: name, following: following)
}

private func line(_ kind: FeedActivityKind, _ actors: [FeedActivityActor], count: Int, key: String? = nil, unread: Bool = false,
                  hoursAgo: Double = 1, now: Date = Date(timeIntervalSince1970: 1_900_000_000), newest: Int = 10, oldest: Int = 10,
                  text: String? = nil, mentionIn: String? = nil) -> FeedActivityGroup {
    FeedActivityGroup(key: key ?? "\(kind.rawValue):\(newest)", kind: kind, actors: actors, count: count,
                      post: kind == .follow ? nil : FeedActivityPost(id: "P", thumbURL: nil), text: text, mentionIn: mentionIn,
                      createdAt: now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 * 1000,
                      unread: unread, newestId: newest, oldestId: oldest)
}

final class FeedActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    // MARK: Decoding

    func testDecodesTheServersPageAndSkipsKindsItDoesNotKnow() throws {
        let json = """
        {"groups":[
          {"key":"like:AAAAAAAAAAAAAAAAAAAAAA","kind":"like","actors":[{"id":"a","displayName":"Ana Lima","following":true},
            {"id":"b","displayName":"Kenji","following":false}],"count":13,
            "post":{"id":"AAAAAAAAAAAAAAAAAAAAAA","thumbURL":"https://contrail.example.workers.dev/ph/x"},
            "text":null,"mentionIn":null,"createdAt":1900000000000,"unread":true,"newestId":42,"oldestId":30},
          {"key":"boost:1","kind":"boost","actors":[],"count":1,"post":null,"text":null,"mentionIn":null,
            "createdAt":1900000000000,"unread":false,"newestId":29,"oldestId":29},
          {"key":"follow:12","kind":"follow","actors":[{"id":"c","displayName":"Sam","following":false}],"count":1,
            "post":null,"text":null,"mentionIn":null,"createdAt":1899990000000,"unread":false,"newestId":12,"oldestId":12}
        ],"next":"12","seenId":30}
        """
        let page = try JSONDecoder().decode(FeedActivityPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.groups.map(\.key), ["like:AAAAAAAAAAAAAAAAAAAAAA", "follow:12"])
        XCTAssertEqual(page.next, "12")
        XCTAssertEqual(page.seenId, 30)
        XCTAssertEqual(page.groups[0].count, 13)
        XCTAssertEqual(page.groups[0].actors[0].following, true)
        XCTAssertEqual(page.groups[0].post?.thumbURL, "https://contrail.example.workers.dev/ph/x")
        XCTAssertEqual(page.groups[1].created, Date(timeIntervalSince1970: 1_899_990_000))

        let unread = try JSONDecoder().decode(FeedActivityUnread.self, from: Data(#"{"unread":99,"more":true}"#.utf8))
        XCTAssertEqual(unread, FeedActivityUnread(unread: 99, more: true))
        let seen = try JSONDecoder().decode(FeedActivitySeen.self, from: Data(#"{"seenId":42,"unread":0,"more":false}"#.utf8))
        XCTAssertEqual(seen.badge, .none)
    }

    // MARK: Wording

    func testWordsGroupedLines() {
        let ana = person("Ana Lima"), kenji = person("Kenji"), lena = person("Lena")
        XCTAssertEqual(FeedActivityText.headline(line(.like, [ana], count: 1)), "Ana Lima liked your post.")
        XCTAssertEqual(FeedActivityText.headline(line(.like, [ana, kenji], count: 2)), "Ana Lima and Kenji liked your post.")
        XCTAssertEqual(FeedActivityText.headline(line(.like, [ana, kenji, lena], count: 13)), "Ana Lima and 12 others liked your post.")
        // Two likes, but only one face known on this page (the post's count is larger): no second name to give.
        XCTAssertEqual(FeedActivityText.headline(line(.like, [ana], count: 2)), "Ana Lima and 1 other liked your post.")
        XCTAssertEqual(FeedActivityText.headline(line(.follow, [kenji], count: 1)), "Kenji started following you.")
        XCTAssertEqual(FeedActivityText.headline(line(.follow, [kenji, lena], count: 2)), "Kenji and Lena started following you.")
        XCTAssertEqual(FeedActivityText.headline(line(.follow, [kenji, lena, ana], count: 5)), "Kenji and 4 others started following you.")
        XCTAssertEqual(FeedActivityText.headline(line(.comment, [lena], count: 1, text: "Nice")), "Lena commented on your post.")
        XCTAssertEqual(FeedActivityText.headline(line(.mention, [lena], count: 1, mentionIn: "comment")), "Lena mentioned you in a comment.")
        XCTAssertEqual(FeedActivityText.headline(line(.mention, [lena], count: 1, mentionIn: "post")), "Lena mentioned you in a post.")
    }

    func testBoldsTheFirstNameAndQuotesOnlyCommentsAndMentions() {
        let g = line(.like, [person("Ana Lima"), person("Kenji")], count: 3)
        let styled = FeedActivityText.styledHeadline(g)
        XCTAssertEqual(String(styled.characters), "Ana Lima and 2 others liked your post.")
        let bold = styled.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        XCTAssertEqual(bold.count, 1)
        XCTAssertEqual(bold.first.map { String(styled[$0.range].characters) }, "Ana Lima")

        XCTAssertNil(FeedActivityText.quote(g))
        XCTAssertEqual(FeedActivityText.quote(line(.comment, [person("Sam")], count: 1, text: "  So good  ")), "So good")
        XCTAssertNil(FeedActivityText.quote(line(.comment, [person("Sam")], count: 1, text: "   ")))
    }

    func testOffersFollowBackOnlyForOneNewFollower() {
        XCTAssertTrue(FeedActivityText.offersFollowBack(line(.follow, [person("Sam")], count: 1)))
        XCTAssertFalse(FeedActivityText.offersFollowBack(line(.follow, [person("Sam"), person("Noor")], count: 2)))
        XCTAssertFalse(FeedActivityText.offersFollowBack(line(.like, [person("Sam")], count: 1)))
    }

    func testBadgeText() {
        XCTAssertNil(FeedActivityText.badge(.none))
        XCTAssertEqual(FeedActivityText.badge(FeedActivityUnread(unread: 4, more: false)), "4")
        XCTAssertEqual(FeedActivityText.badge(FeedActivityUnread(unread: 99, more: true)), "99+")
        XCTAssertNil(FeedActivityText.badgeSpoken(.none))
        XCTAssertEqual(FeedActivityText.badgeSpoken(FeedActivityUnread(unread: 4, more: false)), "4 new")
        XCTAssertEqual(FeedActivityText.badgeSpoken(FeedActivityUnread(unread: 99, more: true)), "More than 99 new")
    }

    // MARK: Sections and paging

    func testSplitsIntoNewTodayThisWeekAndEarlier() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // 1_900_000_000 is 17 March 2030, 17:46 UTC.
        let groups = [
            line(.like, [person("A")], count: 1, key: "a", unread: true, hoursAgo: 30, now: now),
            line(.comment, [person("B")], count: 1, key: "b", hoursAgo: 2, now: now),
            line(.follow, [person("C")], count: 1, key: "c", hoursAgo: 40, now: now),
            line(.mention, [person("D")], count: 1, key: "d", hoursAgo: 24 * 9, now: now),
            line(.comment, [person("E")], count: 1, key: "e", hoursAgo: 3, now: now),
        ]
        let parts = FeedActivitySection.split(groups, now: now, calendar: calendar)
        XCTAssertEqual(parts.map(\.section), [.new, .today, .thisWeek, .earlier])
        XCTAssertEqual(parts.map { $0.groups.map(\.key) }, [["a"], ["b", "e"], ["c"], ["d"]])
        XCTAssertEqual(FeedActivitySection.split([], now: now, calendar: calendar), [])
    }

    func testJoinsAPostsLikesAcrossPages() {
        let first = [
            line(.like, [person("A"), person("B")], count: 2, key: "like:P", unread: true, newest: 50, oldest: 40),
            line(.comment, [person("C")], count: 1, key: "comment:1", newest: 39, oldest: 39),
        ]
        let second = [
            line(.like, [person("B"), person("D"), person("E")], count: 9, key: "like:P", newest: 20, oldest: 11),
            line(.follow, [person("F")], count: 1, key: "follow:10", newest: 10, oldest: 10),
        ]
        let all = FeedActivityPaging.append(second, to: first)
        XCTAssertEqual(all.map(\.key), ["like:P", "comment:1", "follow:10"])
        XCTAssertEqual(all[0].actors.map(\.displayName), ["A", "B", "D"])
        XCTAssertEqual(all[0].count, 9)
        XCTAssertEqual(all[0].newestId, 50)
        XCTAssertEqual(all[0].oldestId, 11)
        XCTAssertTrue(all[0].unread)
        XCTAssertEqual(FeedActivityPaging.newestID(all), 50)
        XCTAssertNil(FeedActivityPaging.newestID([]))
    }

    // MARK: Requests

    func testBuildsActivityRequests() throws {
        let page = try XCTUnwrap(activityClient.activityRequest())
        XCTAssertEqual(page.httpMethod, "GET")
        XCTAssertEqual(page.url?.absoluteString, "https://contrail.example.workers.dev/v1/social/activity?limit=100")
        XCTAssertEqual(page.value(forHTTPHeaderField: "Authorization"), "Bearer \(activityClient.identity.authToken)")
        let next = try XCTUnwrap(activityClient.activityRequest(before: "1234", limit: 500))
        XCTAssertEqual(next.url?.absoluteString, "https://contrail.example.workers.dev/v1/social/activity?limit=200&before=1234")
        // Cursors are whole numbers from the server; anything else never reaches the URL.
        XCTAssertNil(activityClient.activityRequest(before: "12&limit=1"))
        XCTAssertNil(activityClient.activityRequest(before: ""))
        XCTAssertNil(activityClient.activityRequest(before: "1234567890123456"))

        XCTAssertEqual(activityClient.activityUnreadRequest().url?.path, "/v1/social/activity/unread")
        let all = activityClient.activitySeenRequest()
        XCTAssertEqual(all.httpMethod, "POST")
        XCTAssertEqual(all.url?.path, "/v1/social/activity/seen")
        XCTAssertEqual(String(data: all.httpBody ?? Data(), encoding: .utf8), "{}")
        XCTAssertEqual(String(data: activityClient.activitySeenRequest(upTo: 42).httpBody ?? Data(), encoding: .utf8), #"{"upTo":42}"#)
    }

    // MARK: Made-up activity

    func testSampleActivityIsGroupedLikeTheServers() {
        let samples = FeedActivitySamples.make(now: now)
        XCTAssertGreaterThanOrEqual(samples.count, 8)
        XCTAssertEqual(Set(samples.map(\.key)).count, samples.count, "keys are unique")
        XCTAssertEqual(samples.map(\.newestId), samples.map(\.newestId).sorted(by: >), "newest first")
        XCTAssertEqual(Set(samples.map(\.kind)), [.like, .comment, .follow, .mention])
        XCTAssertEqual(samples.filter { $0.newestId > FeedActivitySamples.initiallySeen }.count, 4)
        for g in samples {
            XCTAssertFalse(g.actors.isEmpty, g.key)
            XCTAssertLessThanOrEqual(g.actors.count, 3, g.key)
            XCTAssertGreaterThanOrEqual(g.count, g.actors.count, g.key)
        }
    }

    func testLocalFeedAsksForAnAccountThenMarksActivityRead() async throws {
        let nobody = LocalFlightFeedService()
        do {
            _ = try await nobody.activityUnread()
            XCTFail("needs an account")
        } catch {
            XCTAssertEqual(error as? FlightFeedError, .needsAccount)
        }

        let sample = FlightFeedSamples.make()
        let service = LocalFlightFeedService(account: sample.account, posts: sample.posts, comments: sample.comments)
        let page = try await service.activity(before: nil)
        XCTAssertNil(page.next)
        let unreadLines = page.groups.filter(\.unread).count
        let badge = try await service.activityUnread()
        XCTAssertEqual(badge.unread, unreadLines)
        let newest = try XCTUnwrap(FeedActivityPaging.newestID(page.groups))
        let seen = try await service.markActivitySeen(upTo: newest)
        XCTAssertEqual(seen.badge, .none)
        let after = try await service.activity(before: nil)
        XCTAssertTrue(after.groups.allSatisfy { !$0.unread })
        // Never backwards.
        let again = try await service.markActivitySeen(upTo: 1)
        XCTAssertEqual(again.seenId, newest)
    }
}
