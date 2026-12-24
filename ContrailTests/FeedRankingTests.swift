import XCTest
@testable import Contrail

private let rankBase = URL(string: "https://contrail.example.workers.dev")!
private let rankIdentity = FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!

/// A post `hoursAgo` before `now`, by `author`, with a route and aircraft when given.
private func rankPost(_ id: String, _ author: String, hoursAgo: Double, likes: Int = 0, comments: Int = 0,
                      from: String? = nil, to: String? = nil, aircraft: String? = nil, now: Date) -> FeedPost {
    var flight: FeedFlightTag?
    if let from, let to {
        flight = FeedFlightTag(number: "VL 1", from: from, to: to, date: "2026-12-20", aircraft: aircraft)
    }
    let created = now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 * 1000
    return FeedPost(id: id, author: FeedAuthor(id: author, displayName: author), caption: "", flight: flight, photo: nil,
                    likes: likes, comments: comments, likedByMe: false, mine: false, status: "visible", createdAt: created)
}

private func maxRun(_ list: [String]) -> Int {
    var best = 0
    var run = 0
    for i in list.indices {
        run = (i > 0 && list[i] == list[i - 1]) ? run + 1 : 1
        best = max(best, run)
    }
    return best
}

private func maxInWindow(_ list: [String], _ w: Int) -> Int {
    var best = 0
    for i in list.indices {
        let window = list[i..<min(list.count, i + w)]
        var counts: [String: Int] = [:]
        for a in window { counts[a, default: 0] += 1 }
        best = max(best, counts.values.max() ?? 0)
    }
    return best
}

final class FeedRankingTests: XCTestCase {
    // MARK: Scores

    func testEngagementFollowsALogCurveLikeTheServer() {
        var previous = -1.0
        var x = 0
        while x <= 120_000 {
            let v = FeedRanking.engagement(likes: x, comments: 0)
            XCTAssertGreaterThanOrEqual(v, previous)
            if x <= 99_999 { XCTAssertLessThan(abs(v - log10(1 + Double(x))), 0.08) }
            previous = v
            x += x < 100 ? 1 : 97
        }
        XCTAssertEqual(FeedRanking.engagement(likes: 0, comments: 5), FeedRanking.engagement(likes: 10, comments: 0))
        XCTAssertEqual(FeedRanking.engagement(likes: 1_000_000_000, comments: 0), 5)
        XCTAssertEqual(FeedRanking.engagement(likes: 99, comments: 0) - FeedRanking.engagement(likes: 9, comments: 0), 1, accuracy: 1e-9)
    }

    func testReadsAircraftFamiliesAndRoutesLikeTheServer() {
        XCTAssertEqual(FeedRanking.aircraftFamily("Boeing 787-9"), "787")
        XCTAssertEqual(FeedRanking.aircraftFamily("B787-10"), "787")
        XCTAssertEqual(FeedRanking.aircraftFamily("Airbus A350-900"), "A350")
        XCTAssertEqual(FeedRanking.aircraftFamily("Airbus A321neo"), "A321")
        XCTAssertEqual(FeedRanking.aircraftFamily("Embraer E190"), "E190")
        XCTAssertEqual(FeedRanking.aircraftFamily("ATR 72-600"), "ATR72")
        XCTAssertEqual(FeedRanking.aircraftFamily("De Havilland Dash 8-400"), "DASH8")
        XCTAssertEqual(FeedRanking.aircraftFamily("Boeing 737 MAX 8"), "737")
        XCTAssertNil(FeedRanking.aircraftFamily("Cessna"))
        XCTAssertNil(FeedRanking.aircraftFamily(nil))
        XCTAssertEqual(FeedRanking.routeKey("LHR", "DEL"), "DEL-LHR")
        XCTAssertEqual(FeedRanking.routeKey("DEL", "LHR"), "DEL-LHR")
        XCTAssertNil(FeedRanking.routeKey(nil, "LHR"))
    }

    func testDecaysWithAgeAndLiftsWhatYouFollowFlyAndLike() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Ten times the likes beats a post 6 hours newer, not one 20 hours newer.
        var r = FeedRanking.rank([rankPost("old", "a", hoursAgo: 12, likes: 99, now: now), rankPost("new", "b", hoursAgo: 6, likes: 9, now: now)],
                                 affinity: FeedAffinity(), now: now)
        XCTAssertEqual(r.map(\.post.author.id), ["a", "b"])
        r = FeedRanking.rank([rankPost("old", "a", hoursAgo: 30, likes: 99, now: now), rankPost("new", "b", hoursAgo: 10, likes: 9, now: now)],
                             affinity: FeedAffinity(), now: now)
        XCTAssertEqual(r.map(\.post.author.id), ["b", "a"])

        // Following someone lifts their post over a slightly better one.
        r = FeedRanking.rank([rankPost("x", "s", hoursAgo: 5, likes: 20, now: now), rankPost("y", "f", hoursAgo: 5, likes: 10, now: now)],
                             affinity: FeedAffinity(follows: ["f"]), now: now)
        XCTAssertEqual(r.first?.post.author.id, "f")

        // Your own post counts fully, a liked one half.
        var mine = rankPost("m", "me", hoursAgo: 30, from: "MAA", to: "BOM", aircraft: "Airbus A321neo", now: now)
        mine.mine = true
        var liked = rankPost("l", "ana", hoursAgo: 30, from: "SFO", to: "HND", aircraft: "Boeing 787-9", now: now)
        liked.likedByMe = true
        let a = FeedRanking.affinity(posts: [mine, liked], me: "me", follows: [])
        XCTAssertEqual(a.airports["BOM"], 1)
        XCTAssertEqual(a.airports["HND"], 0.5)
        XCTAssertEqual(a.aircraft["787"], 0.5)
        XCTAssertEqual(a.likedAuthors["ana"], 1)
        let atAirport = rankPost("p", "p", hoursAgo: 8, likes: 5, from: "BOM", to: "DEL", now: now)
        let plain = rankPost("q", "q", hoursAgo: 8, likes: 5, now: now)
        r = FeedRanking.rank([plain, atAirport], affinity: a, now: now)
        XCTAssertEqual(r.first?.post.id, "p")
        XCTAssertEqual(r[0].score - r[1].score, FeedRanking.airport, accuracy: 1e-9)
    }

    func testNeverLetsOneAuthorFillThePage() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var posts: [FeedPost] = []
        for i in 0..<8 { posts.append(rankPost("a\(i)", "a", hoursAgo: 0.1 * Double(i), likes: 200, now: now)) }
        for i in 0..<4 { posts.append(rankPost("b\(i)", "b", hoursAgo: 3 + Double(i), likes: 10, now: now)) }
        for i in 0..<4 { posts.append(rankPost("c\(i)", "c", hoursAgo: 3 + Double(i), likes: 10, now: now)) }
        for i in 0..<4 { posts.append(rankPost("d\(i)", "d\(i)", hoursAgo: 9 + Double(i), likes: 3, now: now)) }
        let order = FeedRanking.forYou(posts, affinity: FeedAffinity(), now: now).map(\.author.id)
        XCTAssertEqual(order.count, posts.count)
        XCTAssertLessThanOrEqual(maxRun(order), 2)
        XCTAssertLessThanOrEqual(maxInWindow(Array(order.prefix(14)), FeedRanking.authorWindow), FeedRanking.authorPerWindow)
    }

    // MARK: Trending

    func testCountsTrendingByPeopleThenPostsAndInterleavesChips() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var posts = [
            rankPost("1", "a", hoursAgo: 1, likes: 3, from: "LHR", to: "DEL", aircraft: "Airbus A350-900", now: now),
            rankPost("2", "b", hoursAgo: 2, likes: 4, from: "DEL", to: "BOM", aircraft: "A350-1000", now: now),
            rankPost("3", "c", hoursAgo: 3, from: "DEL", to: "LHR", aircraft: "Boeing 787-9", now: now),
            rankPost("old", "d", hoursAgo: 30, from: "JFK", to: "LAX", aircraft: "Boeing 787-9", now: now),
        ]
        var held = rankPost("held", "e", hoursAgo: 1, from: "MAA", to: "BOM", now: now)
        held.status = "held"
        posts.append(held)
        let t = FeedRanking.trending(posts, now: now)
        XCTAssertEqual(t.airports.first, FeedTrend(key: "DEL", posts: 3, authors: 3, likes: 7))
        XCTAssertEqual(t.airports.map(\.key), ["DEL", "LHR", "BOM"])
        XCTAssertEqual(t.aircraft.map(\.key), ["A350", "787"])
        XCTAssertEqual(t.chips().map(\.id), ["airport.DEL", "aircraft.A350", "airport.LHR", "aircraft.787", "airport.BOM"])
        XCTAssertEqual(t.chips(limit: 2).count, 2)
        XCTAssertEqual(FeedTrending.empty.chips(), [])
    }

    func testTopicsMatchLikeTheServerAndBuildTheRequests() {
        let now = Date()
        let p = rankPost("1", "a", hoursAgo: 1, from: "LHR", to: "DEL", aircraft: "Airbus A350-900", now: now)
        XCTAssertTrue(FeedTopic.airport("DEL").matches(p))
        XCTAssertTrue(FeedTopic.airport("LHR").matches(p))
        XCTAssertFalse(FeedTopic.airport("BOM").matches(p))
        XCTAssertTrue(FeedTopic.aircraft("A350").matches(p))
        XCTAssertFalse(FeedTopic.aircraft("787").matches(p))
        XCTAssertFalse(FeedTopic.airport("DEL").matches(rankPost("2", "a", hoursAgo: 1, now: now)))

        let client = FlightFeedClient(baseURL: rankBase, identity: rankIdentity)
        func query(_ r: URLRequest) -> [String: String] {
            Dictionary(uniqueKeysWithValues: (URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        }
        XCTAssertEqual(query(client.forYouRequest(topic: nil)), ["scope": "foryou", "limit": "20"])
        XCTAssertEqual(query(client.forYouRequest(topic: .airport("DEL"), before: "tok")), ["scope": "foryou", "airport": "DEL", "before": "tok", "limit": "20"])
        XCTAssertEqual(query(client.forYouRequest(topic: .aircraft("A350"), limit: 500)), ["scope": "foryou", "aircraft": "A350", "limit": "50"])
        XCTAssertEqual(query(client.postsRequest(scope: .forYou)), ["scope": "foryou", "limit": "20"])
        XCTAssertEqual(client.trendingRequest().url?.path, "/v1/social/trending")
        XCTAssertEqual(client.trendingRequest().httpMethod, "GET")
    }

    func testDecodesTheServersTrending() throws {
        let body = #"{"airports":[{"key":"DEL","posts":3,"authors":2,"likes":7}],"aircraft":[],"hours":24,"computedAt":null}"#
        let t = try JSONDecoder().decode(FeedTrending.self, from: Data(body.utf8))
        XCTAssertEqual(t.airports, [FeedTrend(key: "DEL", posts: 3, authors: 2, likes: 7)])
        XCTAssertNil(t.computedAt)
        XCTAssertEqual(t.hours, 24)
    }

    // MARK: Made-up feed

    func testTheMadeUpFeedRanksForYouAndCountsTrending() async throws {
        let sample = FlightFeedSamples.make()
        let feed = LocalFlightFeedService(account: sample.account, posts: sample.posts, comments: sample.comments)
        let page = try await feed.forYou(topic: nil, before: nil)
        XCTAssertNil(page.next)
        XCTAssertFalse(page.posts.contains { $0.author.id == sample.account.id }, "your own posts are under Yours")
        XCTAssertGreaterThan(page.posts.count, sample.posts.count)
        XCTAssertEqual(Set(page.posts.map(\.id)).count, page.posts.count)
        XCTAssertEqual(page.posts.first?.id, "localpost0000000000001")
        XCTAssertLessThanOrEqual(maxRun(page.posts.map(\.author.id)), 2)

        let trending = try await feed.trending()
        XCTAssertEqual(trending.airports.first?.key, "DEL")
        XCTAssertEqual(trending.aircraft.first?.key, "A350")

        let narrowed = try await feed.forYou(topic: .airport("DEL"), before: nil)
        XCTAssertFalse(narrowed.posts.isEmpty)
        XCTAssertTrue(narrowed.posts.allSatisfy { FeedTopic.airport("DEL").matches($0) })

        // Blocked people leave For You and trending; the extra posts are added once.
        try await feed.setBlocked(true, accountID: "localmei00000000000000")
        let after = try await feed.forYou(topic: nil, before: nil)
        XCTAssertFalse(after.posts.contains { $0.author.id == "localmei00000000000000" })
        XCTAssertEqual(after.posts.count, page.posts.count - 2)
    }
}
