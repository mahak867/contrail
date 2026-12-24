import Foundation

/// Where the flight feed comes from: your own Contrail server, or (screenshots, UI tests, previews) a made-up
/// feed kept in memory, so those never need a network or an account.
protocol FlightFeedService: Sendable {
    func account() async throws -> FeedAccount?
    func setDisplayName(_ name: String) async throws -> FeedAccount
    func deleteAccount() async throws
    func posts(scope: FeedScope, routes: [String], before: String?) async throws -> FeedPage
    /// Uploads the photo (a JPEG already sized by FeedRules.uploadSize) if there is one, then posts.
    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?) async throws -> FeedPost
    func deletePost(_ postID: String) async throws
    func setLiked(_ liked: Bool, postID: String) async throws -> FeedLikeResult
    func comments(postID: String) async throws -> [FeedComment]
    func addComment(_ text: String, postID: String) async throws -> FeedComment
    func deleteComment(_ commentID: String) async throws
    func report(kind: String, id: String, reason: FeedReportReason) async throws
    /// Reports a person: their photo, name or bio.
    func reportAccount(id: String, reason: FeedReportReason) async throws
    func setFollowing(_ on: Bool, accountID: String) async throws
    func following() async throws -> [FeedAuthor]
    func setBlocked(_ on: Bool, accountID: String) async throws
    func blocked() async throws -> [FeedAuthor]
}

// MARK: - Your server

struct RemoteFlightFeedService: FlightFeedService {
    let client: FlightFeedClient

    private struct AccountBody: Decodable { var account: FeedAccount }
    private struct PostBody: Decodable { var post: FeedPost }
    private struct CommentBody: Decodable { var comment: FeedComment }
    private struct Accounts: Decodable { var accounts: [FeedAuthor] }
    private struct Ignored: Decodable {}

    func account() async throws -> FeedAccount? {
        do {
            return try await client.send(client.meRequest(), as: AccountBody.self).account
        } catch FlightFeedError.notFound {
            return nil
        } catch FlightFeedError.needsAccount {
            return nil
        }
    }

    func setDisplayName(_ name: String) async throws -> FeedAccount {
        try await client.send(client.putMeRequest(displayName: name), as: AccountBody.self).account
    }

    func deleteAccount() async throws {
        _ = try await client.send(client.deleteMeRequest(), as: Ignored.self)
    }

    func posts(scope: FeedScope, routes: [String], before: String?) async throws -> FeedPage {
        if scope == .myRoutes && routes.isEmpty { return FeedPage(posts: [], next: nil) }
        return try await client.send(client.postsRequest(scope: scope, routes: routes, before: before), as: FeedPage.self)
    }

    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?) async throws -> FeedPost {
        var photoID: String?
        if let jpeg {
            guard jpeg.count <= FeedRules.maxPhotoBytes else { throw FlightFeedError.photoTooLarge }
            let ticket = try await client.send(client.uploadTicketRequest(bytes: jpeg.count, width: pixelWidth, height: pixelHeight), as: FeedUploadTicket.self)
            guard let put = client.uploadRequest(ticket: ticket, jpeg: jpeg) else { throw FlightFeedError.server(BackendError.decoding.localizedDescription) }
            _ = try await client.send(put, as: Ignored.self)
            photoID = ticket.photoId
        }
        return try await client.send(client.createPostRequest(caption: caption, photoID: photoID, flight: flight), as: PostBody.self).post
    }

    func deletePost(_ postID: String) async throws {
        _ = try await client.send(client.deletePostRequest(postID: postID), as: Ignored.self)
    }

    func setLiked(_ liked: Bool, postID: String) async throws -> FeedLikeResult {
        try await client.send(client.likeRequest(postID: postID, liked: liked), as: FeedLikeResult.self)
    }

    func comments(postID: String) async throws -> [FeedComment] {
        try await client.send(client.commentsRequest(postID: postID), as: FeedCommentPage.self).comments
    }

    func addComment(_ text: String, postID: String) async throws -> FeedComment {
        try await client.send(client.addCommentRequest(postID: postID, text: text), as: CommentBody.self).comment
    }

    func deleteComment(_ commentID: String) async throws {
        _ = try await client.send(client.deleteCommentRequest(commentID: commentID), as: Ignored.self)
    }

    func report(kind: String, id: String, reason: FeedReportReason) async throws {
        _ = try await client.send(client.reportRequest(kind: kind, id: id, reason: reason), as: Ignored.self)
    }

    func reportAccount(id: String, reason: FeedReportReason) async throws {
        _ = try await client.send(client.reportAccountRequest(accountID: id, reason: reason), as: Ignored.self)
    }

    func setFollowing(_ on: Bool, accountID: String) async throws {
        _ = try await client.send(client.followRequest(accountID: accountID, on: on), as: Ignored.self)
    }

    func following() async throws -> [FeedAuthor] {
        try await client.send(client.followsRequest(), as: Accounts.self).accounts
    }

    func setBlocked(_ on: Bool, accountID: String) async throws {
        _ = try await client.send(client.blockRequest(accountID: accountID, on: on), as: Ignored.self)
    }

    func blocked() async throws -> [FeedAuthor] {
        try await client.send(client.blocksRequest(), as: Accounts.self).accounts
    }
}

// MARK: - Made-up feed (screenshots, UI tests)

/// An in-memory feed with sample posts. It follows the server's rules that matter on screen (likes once per
/// person, your own posts first, blocked people gone) so screenshots and UI tests show real behaviour.
actor LocalFlightFeedService: FlightFeedService {
    // Internal, not private, so the For You extension (FlightFeedRanked.swift) can read and add to them.
    var me: FeedAccount?
    var store: [FeedPost]
    private var commentsByPost: [String: [FeedComment]]
    var follows: [FeedAuthor] = []
    var blocks: [FeedAuthor] = []
    private var counter = 0
    /// Made-up profiles, followers and extra grid posts (FeedProfileService.swift).
    var profileBook = LocalProfileBook.sample()

    init(account: FeedAccount? = nil, posts: [FeedPost] = [], comments: [String: [FeedComment]] = [:]) {
        me = account
        store = posts
        commentsByPost = comments
    }

    /// A made-up id in the server's shape (22 characters).
    private func makeID() -> String {
        counter += 1
        return String(format: "local%017ld", counter)
    }

    private func requireMe() throws -> FeedAccount {
        guard let me else { throw FlightFeedError.needsAccount }
        return me
    }

    func account() async throws -> FeedAccount? { me }

    func setDisplayName(_ name: String) async throws -> FeedAccount {
        guard let clean = FeedRules.cleanName(name) else { throw FlightFeedError.nameNotAllowed }
        let a = FeedAccount(id: me?.id ?? makeID(), displayName: clean, createdAt: me?.createdAt ?? Date().timeIntervalSince1970 * 1000)
        me = a
        for i in store.indices where store[i].author.id == a.id { store[i].author.displayName = clean }
        return a
    }

    func deleteAccount() async throws {
        guard let me else { return }
        store.removeAll { $0.author.id == me.id }
        self.me = nil
    }

    func posts(scope: FeedScope, routes: [String], before: String?) async throws -> FeedPage {
        let blockedIDs = Set(blocks.map(\.id))
        let followIDs = Set(follows.map(\.id))
        let routeSet = Set(routes)
        let visible = store.filter { p in
            guard !blockedIDs.contains(p.author.id) else { return false }
            switch scope {
            case .everyone, .forYou: return true
            case .following: return followIDs.contains(p.author.id)
            case .mine: return p.author.id == me?.id
            case .myRoutes:
                guard let f = p.flight else { return false }
                return routeSet.contains("\(f.from)-\(f.to)") || routeSet.contains("\(f.to)-\(f.from)")
            }
        }
        return FeedPage(posts: visible.sorted { $0.createdAt > $1.createdAt }, next: nil)
    }

    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?) async throws -> FeedPost {
        let me = try requireMe()
        guard let text = FeedRules.cleanCaption(caption), FeedRules.canPost(caption: text, hasPhoto: jpeg != nil) else { throw FlightFeedError.textNotAllowed }
        let id = makeID()
        let photo = jpeg.map { _ in FeedPhoto(url: "local:\(id)", thumbURL: nil, width: pixelWidth, height: pixelHeight) }
        let author = FeedAuthor(id: me.id, displayName: me.displayName, avatar: profileBook.seeds[me.id]?.avatar)
        let post = FeedPost(id: id, author: author, caption: text, flight: flight, photo: photo,
                            likes: 0, comments: 0, likedByMe: false, mine: true, status: "visible", createdAt: Date().timeIntervalSince1970 * 1000)
        store.append(post)
        return post
    }

    func deletePost(_ postID: String) async throws {
        store.removeAll { $0.id == postID && $0.mine }
    }

    func setLiked(_ liked: Bool, postID: String) async throws -> FeedLikeResult {
        _ = try requireMe()
        guard let i = store.firstIndex(where: { $0.id == postID }) else { throw FlightFeedError.notFound }
        if store[i].likedByMe != liked {
            store[i].likedByMe = liked
            store[i].likes = max(0, store[i].likes + (liked ? 1 : -1))
        }
        return FeedLikeResult(liked: liked, likes: store[i].likes)
    }

    func comments(postID: String) async throws -> [FeedComment] {
        let blockedIDs = Set(blocks.map(\.id))
        return (commentsByPost[postID] ?? []).filter { !blockedIDs.contains($0.author.id) }
    }

    func addComment(_ text: String, postID: String) async throws -> FeedComment {
        let me = try requireMe()
        guard let clean = FeedRules.cleanComment(text) else { throw FlightFeedError.textNotAllowed }
        guard let i = store.firstIndex(where: { $0.id == postID }) else { throw FlightFeedError.notFound }
        let c = FeedComment(id: makeID(), author: FeedAuthor(id: me.id, displayName: me.displayName), text: clean, status: "visible",
                            createdAt: Date().timeIntervalSince1970 * 1000, mine: true, canDelete: true)
        commentsByPost[postID, default: []].append(c)
        store[i].comments += 1
        return c
    }

    func deleteComment(_ commentID: String) async throws {
        for (postID, list) in commentsByPost where list.contains(where: { $0.id == commentID && $0.canDelete }) {
            commentsByPost[postID] = list.filter { $0.id != commentID }
            if let i = store.firstIndex(where: { $0.id == postID }) { store[i].comments = max(0, store[i].comments - 1) }
        }
    }

    func report(kind: String, id: String, reason: FeedReportReason) async throws {
        _ = try requireMe()
    }

    func reportAccount(id: String, reason: FeedReportReason) async throws {
        _ = try requireMe()
    }

    func setFollowing(_ on: Bool, accountID: String) async throws {
        _ = try requireMe()
        follows.removeAll { $0.id == accountID }
        if on, let author = store.first(where: { $0.author.id == accountID })?.author ?? profileBook.author(accountID) { follows.append(author) }
    }

    func following() async throws -> [FeedAuthor] { follows }

    func setBlocked(_ on: Bool, accountID: String) async throws {
        _ = try requireMe()
        blocks.removeAll { $0.id == accountID }
        if on, let author = store.first(where: { $0.author.id == accountID })?.author ?? profileBook.author(accountID) {
            blocks.append(author)
            follows.removeAll { $0.id == accountID }
        }
    }

    func blocked() async throws -> [FeedAuthor] { blocks }
}

// MARK: - Sample posts

enum FlightFeedSamples {
    static let meID = "localme000000000000000"

    /// Five made-up posts from made-up people on made-up airlines, newest first, and a few comments.
    static func make(now: Date = .now) -> (account: FeedAccount, posts: [FeedPost], comments: [String: [FeedComment]]) {
        func ms(_ hoursAgo: Double) -> Double { now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 * 1000 }
        func day(_ hoursAgo: Double) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: now.addingTimeInterval(-hoursAgo * 3600))
        }
        let me = FeedAccount(id: meID, displayName: "Roshini", createdAt: ms(24 * 30))
        let ana = FeedAuthor(id: "localana00000000000000", displayName: "Ana Lima", avatar: FeedAvatarPhoto(url: "sample:0", thumbURL: nil))
        let kenji = FeedAuthor(id: "localkenji000000000000", displayName: "Kenji", avatar: FeedAvatarPhoto(url: "sample:1", thumbURL: nil))
        let priya = FeedAuthor(id: "localpriya000000000000", displayName: "Priya S")
        let sam = FeedAuthor(id: "localsam00000000000000", displayName: "Sam Rivera", avatar: FeedAvatarPhoto(url: "sample:4", thumbURL: nil))
        let posts = [
            FeedPost(id: "localpost0000000000001", author: ana,
                     caption: String(localized: "Sunrise over the Alps from seat 12A. Worth the 5 a.m. alarm."),
                     flight: FeedFlightTag(number: "VL 12", airline: "Vela Airlines", from: "LHR", to: "DEL", date: day(5), aircraft: "Airbus A350-900", registration: "G-VLAA"),
                     photo: FeedPhoto(url: "sample:0", thumbURL: nil, width: 1600, height: 1200, tint: "#c86a5a"),
                     likes: 42, comments: 3, likedByMe: true, mine: false, status: "visible", createdAt: ms(2)),
            FeedPost(id: "localpost0000000000002", author: kenji,
                     caption: String(localized: "Night arrival into Haneda. The whole bay lit up."),
                     flight: FeedFlightTag(number: "HY 431", airline: "Hyperion Air", from: "SFO", to: "HND", date: day(20), aircraft: "Boeing 787-9", registration: "N431HY"),
                     photo: FeedPhoto(url: "sample:1", thumbURL: nil, width: 1200, height: 1500, tint: "#1c1d38"),
                     likes: 18, comments: 1, likedByMe: false, mine: false, status: "visible", createdAt: ms(9)),
            FeedPost(id: "localpost0000000000003", author: FeedAuthor(id: me.id, displayName: me.displayName),
                     caption: String(localized: "First time on the A321neo. Quiet cabin, great views of the coast."),
                     flight: FeedFlightTag(number: "CB 515", airline: "Cobalt", from: "MAA", to: "BOM", date: day(30), aircraft: "Airbus A321neo", registration: "VT-CBA"),
                     photo: FeedPhoto(url: "sample:2", thumbURL: nil, width: 1600, height: 1000, tint: "#8fc2ec"),
                     likes: 7, comments: 0, likedByMe: false, mine: true, status: "visible", createdAt: ms(26)),
            FeedPost(id: "localpost0000000000004", author: priya,
                     caption: String(localized: "Delayed two hours but the sunset made up for it."),
                     flight: FeedFlightTag(number: "VL 3", airline: "Vela Airlines", from: "DEL", to: "NRT", date: day(50), aircraft: "Boeing 777-300ER", registration: nil),
                     photo: FeedPhoto(url: "sample:3", thumbURL: nil, width: 1600, height: 1200, tint: "#a4434a"),
                     likes: 25, comments: 0, likedByMe: false, mine: false, status: "visible", createdAt: ms(48)),
            FeedPost(id: "localpost0000000000005", author: sam,
                     caption: String(localized: "Window seat, clear skies all the way across."),
                     flight: FeedFlightTag(number: "HY 88", airline: "Hyperion Air", from: "JFK", to: "LAX", date: day(80), aircraft: "Airbus A220-300", registration: nil),
                     photo: FeedPhoto(url: "sample:4", thumbURL: nil, width: 1600, height: 900, tint: "#5f97d0"),
                     likes: 11, comments: 0, likedByMe: false, mine: false, status: "visible", createdAt: ms(72)),
        ]
        let comments: [String: [FeedComment]] = [
            "localpost0000000000001": [
                FeedComment(id: "localcmt00000000000001", author: kenji, text: String(localized: "That light! Which side of the plane?"),
                            status: "visible", createdAt: ms(1.8), mine: false, canDelete: false),
                FeedComment(id: "localcmt00000000000002", author: ana, text: String(localized: "Left side, heading east."),
                            status: "visible", createdAt: ms(1.5), mine: false, canDelete: false),
                FeedComment(id: "localcmt00000000000003", author: priya, text: String(localized: "Adding this route to my list."),
                            status: "visible", createdAt: ms(1), mine: false, canDelete: false),
            ],
            "localpost0000000000002": [
                FeedComment(id: "localcmt00000000000004", author: sam, text: String(localized: "Haneda at night never gets old."),
                            status: "visible", createdAt: ms(8), mine: false, canDelete: false),
            ],
        ]
        return (me, posts, comments)
    }
}
