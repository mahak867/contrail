import Foundation

/// Activity for the flight feed's Activity screen and badge. Both feed services take it on: your own server, and the
/// made-up feed that screenshots and UI tests use.
protocol FeedActivityService: Sendable {
    /// One page of grouped activity, newest first. `before` is the previous page's `next`.
    func activity(before: String?) async throws -> FeedActivityPage
    /// The badge: one cheap read on the server, fine to ask every minute or so.
    func activityUnread() async throws -> FeedActivityUnread
    /// Marks activity read up to `upTo` (everything when nil) and answers the badge after it.
    func markActivitySeen(upTo: Int?) async throws -> FeedActivitySeen
}

// MARK: - Your server

extension RemoteFlightFeedService: FeedActivityService {
    func activity(before: String?) async throws -> FeedActivityPage {
        try await client.send(client.activityRequest(before: before), as: FeedActivityPage.self)
    }

    func activityUnread() async throws -> FeedActivityUnread {
        try await client.send(client.activityUnreadRequest(), as: FeedActivityUnread.self)
    }

    func markActivitySeen(upTo: Int?) async throws -> FeedActivitySeen {
        try await client.send(client.activitySeenRequest(upTo: upTo), as: FeedActivitySeen.self)
    }
}

// MARK: - Made-up activity (screenshots, UI tests)

extension LocalFlightFeedService: FeedActivityService {
    func activity(before: String?) async throws -> FeedActivityPage {
        guard try await account() != nil else { throw FlightFeedError.needsAccount }
        // One page holds all of it.
        if before != nil { return FeedActivityPage(groups: [], next: nil, seenId: 0) }
        let seen = await LocalFeedActivityLedger.shared.seenID
        var groups = FeedActivitySamples.make()
        for i in groups.indices { groups[i].unread = groups[i].newestId > seen }
        return FeedActivityPage(groups: groups, next: nil, seenId: seen)
    }

    func activityUnread() async throws -> FeedActivityUnread {
        guard try await account() != nil else { throw FlightFeedError.needsAccount }
        let seen = await LocalFeedActivityLedger.shared.seenID
        let fresh = FeedActivitySamples.make().filter { $0.newestId > seen }.count
        return FeedActivityUnread(unread: fresh, more: false)
    }

    func markActivitySeen(upTo: Int?) async throws -> FeedActivitySeen {
        guard try await account() != nil else { throw FlightFeedError.needsAccount }
        let samples = FeedActivitySamples.make()
        let newest = FeedActivityPaging.newestID(samples) ?? 0
        let seen = await LocalFeedActivityLedger.shared.mark(upTo: min(upTo ?? newest, newest))
        let fresh = samples.filter { $0.newestId > seen }.count
        return FeedActivitySeen(seenId: seen, unread: fresh, more: false)
    }
}

/// What the made-up feed has marked read. Kept apart from LocalFlightFeedService, whose stored state is its own.
actor LocalFeedActivityLedger {
    static let shared = LocalFeedActivityLedger()
    private(set) var seenID = FeedActivitySamples.initiallySeen

    /// Never moves backwards, like the server.
    func mark(upTo: Int) -> Int {
        seenID = max(seenID, upTo)
        return seenID
    }
}

// MARK: - Sample activity

enum FeedActivitySamples {
    /// Everything above this id starts unread: the four newest lines.
    static let initiallySeen = 200

    /// Made-up activity on the sample feed (FlightFeedSamples), newest first: likes, comments, followers and mentions
    /// over the last few weeks, as the server would group them.
    static func make(now: Date = .now) -> [FeedActivityGroup] {
        func ms(_ hoursAgo: Double) -> Double { now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 * 1000 }
        func actor(_ id: String, _ name: String, following: Bool = false) -> FeedActivityActor {
            FeedActivityActor(id: id, displayName: name, following: following)
        }
        let asha = actor("localasha0000000000000", "Asha")
        let kenji = actor("localkenji000000000000", "Kenji", following: true)
        let lena = actor("locallena0000000000000", "Lena")
        let priya = actor("localpriya000000000000", "Priya S", following: true)
        let mateo = actor("localmateo000000000000", "Mateo")
        let noor = actor("localnoor0000000000000", "Noor")
        let ana = actor("localana00000000000000", "Ana Lima", following: true)
        let sam = actor("localsam00000000000000", "Sam Rivera")
        let yuki = actor("localyuki0000000000000", "Yuki", following: true)
        let tomas = actor("localtomas000000000000", "Tomás")
        // The sample feed's own post (FlightFeedSamples) and two of other people's.
        let mine = FeedActivityPost(id: "localpost0000000000003", thumbURL: "sample:5")
        let anas = FeedActivityPost(id: "localpost0000000000001", thumbURL: "sample:0")
        let kenjis = FeedActivityPost(id: "localpost0000000000006", thumbURL: "sample:1")

        return [
            FeedActivityGroup(key: "like:\(mine.id)", kind: .like, actors: [asha, kenji, lena], count: 7, post: mine, text: nil,
                              mentionIn: nil, createdAt: ms(0.2), unread: true, newestId: 240, oldestId: 214),
            FeedActivityGroup(key: "comment:localcmt00000000000011", kind: .comment, actors: [priya], count: 1, post: mine,
                              text: String(localized: "Love the coast on that approach. Which side were you on?"),
                              mentionIn: nil, createdAt: ms(0.7), unread: true, newestId: 236, oldestId: 236),
            FeedActivityGroup(key: "follow:231", kind: .follow, actors: [mateo, noor], count: 2, post: nil, text: nil,
                              mentionIn: nil, createdAt: ms(2.5), unread: true, newestId: 231, oldestId: 228),
            FeedActivityGroup(key: "mention:\(anas.id):localcmt00000000000012", kind: .mention, actors: [ana], count: 1, post: anas,
                              text: String(localized: "@Roshini you'd love this route. Left side for the Alps."),
                              mentionIn: "comment", createdAt: ms(5), unread: true, newestId: 220, oldestId: 220),
            FeedActivityGroup(key: "comment:localcmt00000000000013", kind: .comment, actors: [sam], count: 1, post: mine,
                              text: String(localized: "Great shot. The neo really is that quiet."),
                              mentionIn: nil, createdAt: ms(20), unread: false, newestId: 190, oldestId: 190),
            FeedActivityGroup(key: "follow:170", kind: .follow, actors: [yuki], count: 1, post: nil, text: nil,
                              mentionIn: nil, createdAt: ms(54), unread: false, newestId: 170, oldestId: 170),
            FeedActivityGroup(key: "mention:\(kenjis.id):", kind: .mention, actors: [kenji], count: 1, post: kenjis,
                              text: String(localized: "Spotted @Roshini's A321neo at Chennai this morning."),
                              mentionIn: "post", createdAt: ms(110), unread: false, newestId: 150, oldestId: 150),
            FeedActivityGroup(key: "follow:120", kind: .follow, actors: [tomas], count: 1, post: nil, text: nil,
                              mentionIn: nil, createdAt: ms(24 * 12), unread: false, newestId: 120, oldestId: 120),
            FeedActivityGroup(key: "comment:localcmt00000000000014", kind: .comment, actors: [lena], count: 1, post: mine,
                              text: String(localized: "Saving this for my trip in March."),
                              mentionIn: nil, createdAt: ms(24 * 20), unread: false, newestId: 95, oldestId: 95),
        ]
    }
}
