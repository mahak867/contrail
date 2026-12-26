import Foundation

// For You and trending for both feed services: your server's ranked routes, and the made-up feed's own ranking
// (FeedRanking, the same rules as the server) over its sample posts plus a few more from the last day.

// MARK: - Your server

extension RemoteFlightFeedService: RankedFeedService {
    func forYou(topic: FeedTopic?, before: String?) async throws -> FeedPage {
        try await client.send(client.forYouRequest(topic: topic, before: before), as: FeedPage.self)
    }

    func trending() async throws -> FeedTrending {
        try await client.send(client.trendingRequest(), as: FeedTrending.self)
    }
}

// MARK: - Made-up feed

extension LocalFlightFeedService: RankedFeedService {
    func forYou(topic: FeedTopic?, before: String?) async throws -> FeedPage {
        addRecentSamples()
        let blockedIDs = Set(blocks.map(\.id))
        let meID = me?.id
        let shown = store.filter { p in
            p.status == "visible" && p.author.id != meID && !blockedIDs.contains(p.author.id) && (topic?.matches(p) ?? true)
        }
        let affinity = FeedRanking.affinity(posts: store, me: meID, follows: Set(follows.map(\.id)))
        return FeedPage(posts: FeedRanking.forYou(shown, affinity: affinity, now: Date()), next: nil)
    }

    func trending() async throws -> FeedTrending {
        addRecentSamples()
        let blockedIDs = Set(blocks.map(\.id))
        let counted = store.filter { !blockedIDs.contains($0.author.id) }
        return FeedRanking.trending(counted, now: Date())
    }

    /// Adds the last day's extra sample posts once, so For You and trending have enough to rank.
    private func addRecentSamples() {
        let extra = FlightFeedSamples.recent(now: Date())
        guard let first = extra.first, !store.contains(where: { $0.id == first.id }) else { return }
        store.append(contentsOf: extra)
    }
}

// MARK: - More sample posts

extension FlightFeedSamples {
    /// Eight more made-up posts from the last day, on routes and aircraft that overlap so trending has a shape.
    static func recent(now: Date = .now) -> [FeedPost] {
        func ms(_ hoursAgo: Double) -> Double { now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 * 1000 }
        func day(_ hoursAgo: Double) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: now.addingTimeInterval(-hoursAgo * 3600))
        }
        let ana = FeedAuthor(id: "localana00000000000000", displayName: "Ana Lima", avatar: FeedAvatarPhoto(url: "sample:0", thumbURL: nil))
        let kenji = FeedAuthor(id: "localkenji000000000000", displayName: "Kenji", avatar: FeedAvatarPhoto(url: "sample:1", thumbURL: nil))
        let priya = FeedAuthor(id: "localpriya000000000000", displayName: "Priya S")
        let sam = FeedAuthor(id: "localsam00000000000000", displayName: "Sam Rivera", avatar: FeedAvatarPhoto(url: "sample:5", thumbURL: nil))
        let mei = FeedAuthor(id: "localmei00000000000000", displayName: "Mei Tan", avatar: FeedAvatarPhoto(url: "sample:3", thumbURL: nil))
        let luca = FeedAuthor(id: "localluca0000000000000", displayName: "Luca B", avatar: FeedAvatarPhoto(url: "sample:4", thumbURL: nil))
        let omar = FeedAuthor(id: "localomar0000000000000", displayName: "Omar F")
        // The drawn scene (SampleFlightArt) that fits each caption.
        let scenes: [Int: Int] = [1: 2, 2: 0, 3: 4, 4: 3, 5: 4, 6: 5, 7: 1, 8: 2]
        func post(_ n: Int, _ author: FeedAuthor, _ caption: String, _ flight: FeedFlightTag, _ size: (Int, Int),
                  likes: Int, comments: Int, hoursAgo: Double) -> FeedPost {
            FeedPost(id: String(format: "localrecent%011ld", n), author: author, caption: caption, flight: flight,
                     photo: FeedPhoto(url: "sample:\(scenes[n] ?? n)", thumbURL: nil, width: size.0, height: size.1),
                     likes: likes, comments: comments, likedByMe: false, mine: false, status: "visible", createdAt: ms(hoursAgo))
        }
        return [
            post(1, mei, String(localized: "Haze lifting just as we turned onto final."),
                 FeedFlightTag(number: "VL 241", airline: "Vela Airlines", from: "BOM", to: "DEL", date: day(4), aircraft: "Airbus A350-900"),
                 (1600, 1200), likes: 31, comments: 2, hoursAgo: 4),
            post(2, omar, String(localized: "Wingtip vapour on a humid evening climb-out."),
                 FeedFlightTag(number: "HY 516", airline: "Hyperion Air", from: "DXB", to: "DEL", date: day(3), aircraft: "Boeing 787-9"),
                 (1200, 1500), likes: 9, comments: 1, hoursAgo: 3),
            post(3, luca, String(localized: "Snow on the Alps, all the way to London."),
                 FeedFlightTag(number: "CB 88", airline: "Cobalt", from: "FCO", to: "LHR", date: day(6), aircraft: "Airbus A320neo"),
                 (1600, 1000), likes: 12, comments: 0, hoursAgo: 6),
            post(4, priya, String(localized: "Short hop, long sunset."),
                 FeedFlightTag(number: "CB 602", airline: "Cobalt", from: "DEL", to: "BLR", date: day(7), aircraft: "Airbus A321neo"),
                 (1200, 1200), likes: 15, comments: 0, hoursAgo: 7),
            post(5, kenji, String(localized: "Morning departure, Mount Fuji off the left side."),
                 FeedFlightTag(number: "HY 12", airline: "Hyperion Air", from: "HND", to: "SIN", date: day(11), aircraft: "Boeing 787-9"),
                 (1600, 900), likes: 22, comments: 1, hoursAgo: 11),
            post(6, sam, String(localized: "The Golden Gate from 8,000 feet."),
                 FeedFlightTag(number: "HY 301", airline: "Hyperion Air", from: "LAX", to: "SFO", date: day(14), aircraft: "Airbus A220-300"),
                 (1200, 1500), likes: 8, comments: 0, hoursAgo: 14),
            post(7, ana, String(localized: "Fifteen hours, and every one of them worth it."),
                 FeedFlightTag(number: "VL 90", airline: "Vela Airlines", from: "LHR", to: "SIN", date: day(16), aircraft: "Airbus A350-1000"),
                 (1600, 1200), likes: 19, comments: 1, hoursAgo: 16),
            post(8, mei, String(localized: "Rain bands over the Bay of Bengal."),
                 FeedFlightTag(number: "VL 77", airline: "Vela Airlines", from: "SIN", to: "DEL", date: day(19), aircraft: "Airbus A350-900"),
                 (1600, 1000), likes: 5, comments: 0, hoursAgo: 19),
        ]
    }
}
