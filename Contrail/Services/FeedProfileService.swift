import Foundation

/// Profiles and the follow graph, from your own server or (screenshots, UI tests, previews) the made-up feed.
/// Following itself goes through `FlightFeedService.setFollowing`, so the feed and profiles agree on who you follow.
protocol FeedProfileService: Sendable {
    func profile(accountID: String) async throws -> FeedProfile
    func editProfile(_ edit: FeedProfileEdit) async throws -> FeedProfile
    /// Uploads a square JPEG for the avatar and returns its photo id, ready for `editProfile`.
    func uploadAvatar(jpeg: Data, side: Int) async throws -> String
    func profilePosts(accountID: String, before: String?) async throws -> FeedGridPage
    func people(_ kind: FeedPeopleKind, accountID: String, after: String?) async throws -> FeedPeoplePage
    func suggestedPeople() async throws -> [FeedPerson]
    /// One post, for a tile opened from a profile's grid.
    func post(id: String) async throws -> FeedPost
}

// MARK: - Your server

extension RemoteFlightFeedService: FeedProfileService {
    private struct ProfileBody: Decodable { var profile: FeedProfile }
    private struct OnePost: Decodable { var post: FeedPost }
    private struct Uploaded: Decodable {}

    func profile(accountID: String) async throws -> FeedProfile {
        try await client.sendProfile(client.profileRequest(accountID: accountID), as: ProfileBody.self).profile
    }

    func editProfile(_ edit: FeedProfileEdit) async throws -> FeedProfile {
        try await client.sendProfile(client.editProfileRequest(edit), as: ProfileBody.self).profile
    }

    func uploadAvatar(jpeg: Data, side: Int) async throws -> String {
        guard jpeg.count <= FeedRules.maxPhotoBytes else { throw FlightFeedError.photoTooLarge }
        let ticket = try await client.send(client.uploadTicketRequest(bytes: jpeg.count, width: side, height: side), as: FeedUploadTicket.self)
        guard let put = client.uploadRequest(ticket: ticket, jpeg: jpeg) else { throw FeedProfileError.badAvatar }
        _ = try await client.send(put, as: Uploaded.self)
        return ticket.photoId
    }

    func profilePosts(accountID: String, before: String?) async throws -> FeedGridPage {
        try await client.sendProfile(client.profilePostsRequest(accountID: accountID, before: before), as: FeedGridPage.self)
    }

    func people(_ kind: FeedPeopleKind, accountID: String, after: String?) async throws -> FeedPeoplePage {
        try await client.sendProfile(client.peopleRequest(kind, accountID: accountID, after: after), as: FeedPeoplePage.self)
    }

    func suggestedPeople() async throws -> [FeedPerson] {
        try await client.sendProfile(client.suggestedPeopleRequest(), as: FeedSuggestions.self).accounts
    }

    func post(id: String) async throws -> FeedPost {
        try await client.send(client.singlePostRequest(postID: id), as: OnePost.self).post
    }
}

// MARK: - Made-up profiles (screenshots, UI tests)

extension LocalFlightFeedService: FeedProfileService {
    /// The id the made-up upload gives an avatar.
    static let localAvatarID = "localavatar00000000000"

    func profile(accountID: String) async throws -> FeedProfile {
        guard let seed = localSeed(accountID) else { throw FeedProfileError.notFound }
        let isMe = me?.id == accountID
        let followIDs = Set(follows.map(\.id))
        let posts = postsBy(accountID)
        let details = !seed.isPrivate || isMe || seed.followsMe
        let followers = seed.followers + (followIDs.contains(accountID) ? 1 : 0)
        let following = isMe ? follows.count : seed.following
        let stats = FeedProfileStats(posts: posts.count, followers: followers, following: following,
                                     flights: details ? seed.flights : nil, airports: details ? seed.airports : nil,
                                     routes: details ? seed.routes : nil, countries: details ? seed.countries : nil)
        let viewer = FeedViewerRelation(isMe: isMe, following: followIDs.contains(accountID), followsMe: seed.followsMe,
                                        blockedByMe: blocks.contains { $0.id == accountID }, canSeeDetails: details)
        let name = isMe ? (me?.displayName ?? seed.author.displayName) : seed.author.displayName
        return FeedProfile(id: accountID, displayName: name, bio: seed.bio, homeAirport: seed.homeAirport, avatar: seed.avatar,
                           isPrivate: seed.isPrivate, createdAt: seed.joinedAt, stats: stats, viewer: viewer)
    }

    func editProfile(_ edit: FeedProfileEdit) async throws -> FeedProfile {
        guard let me else { throw FlightFeedError.needsAccount }
        guard var seed = localSeed(me.id) else { throw FlightFeedError.needsAccount }
        if let name = edit.displayName {
            let account = try await setDisplayName(name)
            seed.author.displayName = account.displayName
        }
        if let bio = edit.bio {
            guard let clean = FeedProfileRules.cleanBio(bio) else { throw FeedProfileError.badBio }
            seed.bio = clean
        }
        if let change = edit.homeAirport {
            switch change {
            case .clear: seed.homeAirport = nil
            case .set(let code):
                let c = FeedProfileRules.cleanAirport(code)
                guard c.valid, let value = c.code else { throw FeedProfileError.badAirport }
                seed.homeAirport = value
            }
        }
        if let change = edit.avatarPhotoID {
            switch change {
            case .clear: seed.avatar = nil
            case .set(let id):
                guard id == Self.localAvatarID else { throw FeedProfileError.badAvatar }
                seed.avatar = FeedAvatarPhoto(url: "local:avatar", thumbURL: nil)
            }
        }
        if let isPrivate = edit.isPrivate { seed.isPrivate = isPrivate }
        profileBook.seeds[me.id] = seed
        // Your posts carry your face, as the server's do.
        for i in store.indices where store[i].author.id == me.id { store[i].author.avatar = seed.avatar }
        return try await profile(accountID: me.id)
    }

    func uploadAvatar(jpeg: Data, side: Int) async throws -> String {
        guard me != nil else { throw FlightFeedError.needsAccount }
        return Self.localAvatarID
    }

    func profilePosts(accountID: String, before: String?) async throws -> FeedGridPage {
        guard localSeed(accountID) != nil else { throw FeedProfileError.notFound }
        if blocks.contains(where: { $0.id == accountID }) { return FeedGridPage(posts: [], next: nil) }
        let tiles = postsBy(accountID).map { p in
            FeedGridPost(id: p.id, photo: p.photo, flight: p.flight.map { FeedGridFlight(number: $0.number, from: $0.from, to: $0.to) },
                         likes: p.likes, comments: p.comments, status: p.status, createdAt: p.createdAt)
        }
        return FeedGridPage(posts: tiles, next: nil)
    }

    func people(_ kind: FeedPeopleKind, accountID: String, after: String?) async throws -> FeedPeoplePage {
        let shown = try await profile(accountID: accountID)
        guard shown.viewer.canSeeDetails else { return FeedPeoplePage(accounts: [], next: nil, hidden: true) }
        var ids: [String]
        if kind == .following && shown.viewer.isMe {
            ids = follows.map(\.id)
        } else {
            ids = (kind == .followers ? profileBook.followersOf[accountID] : profileBook.followingOf[accountID]) ?? []
        }
        // You show among their followers once you follow them.
        if kind == .followers, let me, follows.contains(where: { $0.id == accountID }), !ids.contains(me.id) { ids.insert(me.id, at: 0) }
        let blocked = Set(blocks.map(\.id))
        let list = ids.filter { !blocked.contains($0) }.compactMap { person($0, reason: nil, code: nil) }
        return FeedPeoplePage(accounts: list, next: nil, hidden: false)
    }

    func suggestedPeople() async throws -> [FeedPerson] {
        let myID = me?.id ?? ""
        let home = profileBook.seeds[myID]?.homeAirport
        let skip = Set(follows.map(\.id) + blocks.map(\.id) + [myID])
        var out: [(rank: Int, person: FeedPerson)] = []
        for seed in profileBook.seeds.values where !skip.contains(seed.author.id) && !seed.isPrivate {
            let reason: FeedSuggestionReason
            var code: String?
            if let home, seed.homeAirport == home {
                reason = .home
                code = home
            } else if let route = seed.sharedRoute {
                reason = .route
                code = route
            } else {
                reason = .popular
            }
            guard let p = person(seed.author.id, reason: reason.rawValue, code: code) else { continue }
            let rank = [FeedSuggestionReason.home, .airport, .route, .popular].firstIndex(of: reason) ?? 3
            out.append((rank, p))
        }
        out.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.person.followers != b.person.followers { return a.person.followers > b.person.followers }
            return a.person.id < b.person.id
        }
        return out.prefix(12).map { $0.person }
    }

    func post(id: String) async throws -> FeedPost {
        if let p = store.first(where: { $0.id == id }) { return p }
        if let p = profileBook.extraPosts.first(where: { $0.id == id }) { return p }
        throw FlightFeedError.notFound
    }

    /// A made-up person's profile, or a blank one for your own account before you edit it.
    private func localSeed(_ accountID: String) -> LocalProfileSeed? {
        if let s = profileBook.seeds[accountID] { return s }
        guard let me, me.id == accountID else { return nil }
        return LocalProfileSeed.blank(FeedAuthor(id: me.id, displayName: me.displayName), joinedAt: me.createdAt)
    }

    /// An account's visible posts (and their own held ones), newest first: the feed's posts and the extra grid posts.
    private func postsBy(_ accountID: String) -> [FeedPost] {
        let mine = me?.id == accountID
        let all = store.filter { $0.author.id == accountID } + profileBook.extraPosts.filter { $0.author.id == accountID }
        return all.filter { !$0.isHeld || mine }.sorted { $0.createdAt > $1.createdAt }
    }

    private func person(_ id: String, reason: String?, code: String?) -> FeedPerson? {
        guard let seed = profileBook.seeds[id] else { return nil }
        let isMe = me?.id == id
        let followed = follows.contains { $0.id == id }
        let name = isMe ? (me?.displayName ?? seed.author.displayName) : seed.author.displayName
        let firstLine = seed.bio.split(separator: "\n").first.map(String.init) ?? ""
        return FeedPerson(id: id, displayName: name, avatar: seed.avatar, bio: firstLine, homeAirport: seed.homeAirport,
                          followers: seed.followers + (followed ? 1 : 0), posts: postsBy(id).count, followedByMe: followed,
                          isMe: isMe, reason: reason, reasonCode: code)
    }
}

/// One made-up person's profile.
struct LocalProfileSeed {
    var author: FeedAuthor
    var bio: String
    var homeAirport: String?
    var avatar: FeedAvatarPhoto?
    var isPrivate = false
    var followers = 0
    var following = 0
    var flights = 0
    var airports = 0
    var routes = 0
    var countries = 0
    /// Whether they follow you (so a private profile of theirs shows you its details).
    var followsMe = false
    /// A route they fly that you fly too, for "Flies BOM–MAA" in suggestions.
    var sharedRoute: String?
    /// Milliseconds since 1970.
    var joinedAt: Double = 0

    static func blank(_ author: FeedAuthor, joinedAt: Double) -> LocalProfileSeed {
        LocalProfileSeed(author: author, bio: "", homeAirport: nil, avatar: nil, joinedAt: joinedAt)
    }
}

/// Made-up profiles for the local feed: the people in FlightFeedSamples and a few more, who follows whom, and extra
/// posts so each grid has a few rows. Original names and words; photos are SampleFlightArt.
struct LocalProfileBook {
    var seeds: [String: LocalProfileSeed] = [:]
    var followersOf: [String: [String]] = [:]
    var followingOf: [String: [String]] = [:]
    var extraPosts: [FeedPost] = []

    func author(_ id: String) -> FeedAuthor? { seeds[id]?.author }

    /// A 22-character made-up id in the server's shape: the prefix padded with zeros.
    static func id(_ prefix: String) -> String {
        prefix + String(repeating: "0", count: max(0, 22 - prefix.count))
    }

    static let meID = FlightFeedSamples.meID
    static let ana = id("localana"), kenji = id("localkenji"), priya = id("localpriya"), sam = id("localsam")
    static let mei = id("localmei"), luca = id("localluca"), aisha = id("localaisha"), diego = id("localdiego")
    static let nora = id("localnora"), arjun = id("localarjun"), grace = id("localgrace")

    static func sample(now: Date = .now) -> LocalProfileBook {
        func ms(daysAgo: Double) -> Double { now.addingTimeInterval(-daysAgo * 86400).timeIntervalSince1970 * 1000 }
        func avatar(_ n: Int) -> FeedAvatarPhoto { FeedAvatarPhoto(url: "sample:\(n)", thumbURL: nil) }
        var book = LocalProfileBook()
        let people: [LocalProfileSeed] = [
            LocalProfileSeed(author: FeedAuthor(id: meID, displayName: "Roshini"),
                             bio: String(localized: "Window seat, always. Logging every flight since 2019."), homeAirport: "MAA",
                             followers: 128, flights: 46, airports: 21, routes: 27, countries: 8, joinedAt: ms(daysAgo: 30)),
            LocalProfileSeed(author: FeedAuthor(id: ana, displayName: "Ana Lima"),
                             bio: String(localized: "Chasing sunrises from 35,000 feet.\nLong-haul photos, mostly over the Alps."),
                             homeAirport: "LHR", avatar: avatar(0), followers: 1284, following: 310, flights: 212, airports: 74,
                             routes: 118, countries: 31, followsMe: true, sharedRoute: "DEL-LHR", joinedAt: ms(daysAgo: 400)),
            LocalProfileSeed(author: FeedAuthor(id: kenji, displayName: "Kenji"),
                             bio: String(localized: "Night arrivals and city lights."), homeAirport: "HND", avatar: avatar(1),
                             followers: 842, following: 120, flights: 98, airports: 40, routes: 52, countries: 14, joinedAt: ms(daysAgo: 300)),
            LocalProfileSeed(author: FeedAuthor(id: priya, displayName: "Priya S"),
                             bio: String(localized: "Delays happen. Sunsets make up for them."), homeAirport: "DEL",
                             followers: 356, following: 401, flights: 61, airports: 25, routes: 33, countries: 9,
                             followsMe: true, sharedRoute: "BOM-DEL", joinedAt: ms(daysAgo: 200)),
            LocalProfileSeed(author: FeedAuthor(id: sam, displayName: "Sam Rivera"),
                             bio: String(localized: "Coast to coast, window seat."), homeAirport: "JFK", avatar: avatar(5),
                             followers: 97, following: 88, flights: 37, airports: 19, routes: 22, countries: 3, joinedAt: ms(daysAgo: 150)),
            LocalProfileSeed(author: FeedAuthor(id: mei, displayName: "Mei Tan"),
                             bio: String(localized: "Plane spotter at Changi on weekends."), homeAirport: "SIN", avatar: avatar(3),
                             followers: 2210, following: 140, flights: 150, airports: 52, routes: 80, countries: 22, joinedAt: ms(daysAgo: 500)),
            LocalProfileSeed(author: FeedAuthor(id: arjun, displayName: "Arjun"),
                             bio: String(localized: "Chennai based. Short hops, big views."), homeAirport: "MAA",
                             followers: 64, following: 70, flights: 29, airports: 12, routes: 15, countries: 4, joinedAt: ms(daysAgo: 90)),
            LocalProfileSeed(author: FeedAuthor(id: luca, displayName: "Luca Bianchi"),
                             bio: String(localized: "Alps, always the Alps."), homeAirport: "FCO", avatar: avatar(4),
                             followers: 512, following: 233, flights: 80, airports: 33, routes: 41, countries: 17, joinedAt: ms(daysAgo: 250)),
            LocalProfileSeed(author: FeedAuthor(id: aisha, displayName: "Aisha K"),
                             bio: String(localized: "Desert sunsets on the way home."), homeAirport: "DXB",
                             followers: 731, following: 190, flights: 120, airports: 45, routes: 60, countries: 26,
                             sharedRoute: "DXB-MAA", joinedAt: ms(daysAgo: 350)),
            LocalProfileSeed(author: FeedAuthor(id: diego, displayName: "Diego Ortiz"),
                             bio: String(localized: "Volcanoes from the window."), homeAirport: "MEX", avatar: avatar(0),
                             followers: 205, following: 160, flights: 44, airports: 20, routes: 26, countries: 7, joinedAt: ms(daysAgo: 180)),
            LocalProfileSeed(author: FeedAuthor(id: grace, displayName: "Grace O"),
                             bio: String(localized: "Cabin crew. Views from the jump seat."), homeAirport: "LOS",
                             followers: 1530, following: 410, flights: 640, airports: 88, routes: 140, countries: 35, joinedAt: ms(daysAgo: 600)),
            LocalProfileSeed(author: FeedAuthor(id: nora, displayName: "Nora Berg"),
                             bio: String(localized: "Mostly northern lights."), homeAirport: "OSL", avatar: avatar(2), isPrivate: true,
                             followers: 89, following: 75, flights: 52, airports: 18, routes: 24, countries: 9, joinedAt: ms(daysAgo: 220)),
        ]
        for p in people { book.seeds[p.author.id] = p }
        book.followersOf = [
            meID: [ana, priya, arjun, mei, grace],
            ana: [kenji, priya, mei, luca, grace, diego, sam, aisha],
            kenji: [ana, mei, sam, nora],
            priya: [ana, arjun, aisha],
            sam: [kenji, diego],
            mei: [ana, kenji, luca, grace, aisha],
            arjun: [priya],
            luca: [ana, mei],
            aisha: [priya, grace],
            diego: [sam],
            grace: [ana, mei, aisha, luca],
            nora: [kenji],
        ]
        book.followingOf = [
            ana: [mei, kenji, luca, grace, meID],
            kenji: [ana, mei, sam],
            priya: [ana, meID, aisha],
            sam: [kenji, ana],
            mei: [ana, grace, kenji],
            arjun: [meID, priya],
            luca: [ana, mei, grace],
            aisha: [priya, grace],
            diego: [sam],
            grace: [ana, mei, aisha],
            nora: [kenji],
        ]
        book.extraPosts = extraPosts(book: book, now: now)
        return book
    }

    /// A few more posts per person, so the grids fill whole rows. They are not in the feed itself.
    private static func extraPosts(book: LocalProfileBook, now: Date) -> [FeedPost] {
        let captions = [
            String(localized: "Morning light over the wing."),
            String(localized: "Cloud tops all the way down."),
            String(localized: "Last one before landing."),
            String(localized: "Golden hour at the gate."),
        ]
        let routes: [(String, String, String)] = [("VL 21", "LHR", "JFK"), ("HY 9", "SFO", "SIN"), ("CB 207", "MAA", "DEL"),
                                                  ("VL 44", "DEL", "DXB"), ("HY 310", "HND", "SYD"), ("CB 18", "BOM", "MAA")]
        let plan: [(String, Int)] = [(meID, 4), (ana, 8), (kenji, 5), (priya, 5), (sam, 2), (mei, 9), (arjun, 3),
                                     (luca, 6), (aisha, 4), (diego, 3), (grace, 6), (nora, 3)]
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        var out: [FeedPost] = []
        var n = 0
        for (owner, count) in plan {
            guard let author = book.seeds[owner]?.author else { continue }
            for i in 0..<count {
                n += 1
                let hoursAgo = Double(80 + i * 53 + (n % 7) * 11)
                let when = now.addingTimeInterval(-hoursAgo * 3600)
                let r = routes[(n + i) % routes.count]
                let flight = FeedFlightTag(number: r.0, from: r.1, to: r.2, date: day.string(from: when))
                let photo = FeedPhoto(url: "sample:\((n * 3 + i) % 6)", thumbURL: nil, width: 1600, height: 1200) // six drawn scenes
                out.append(FeedPost(id: String(format: "localgrid%013ld", n), author: author, caption: captions[n % captions.count],
                                    flight: flight, photo: photo, likes: 3 + (n * 7) % 60, comments: n % 4, likedByMe: false,
                                    mine: owner == meID, status: "visible", createdAt: when.timeIntervalSince1970 * 1000))
            }
        }
        return out
    }
}
