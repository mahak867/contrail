import Foundation
import SwiftUI

/// The flight feed's state for the screens: the posts on show, this device's feed account, and every action
/// (like, comment, post, report, block) with an optimistic update where it helps.
@MainActor
final class FlightFeedStore: ObservableObject {
    static let shared = FlightFeedStore()

    enum Mode: Equatable {
        /// Screenshots and UI tests: made-up posts in memory.
        case local
        /// Your own Contrail server with the feed turned on.
        case remote
        /// No server, or the server has no feed: the screen says why.
        case unavailable(FlightFeedError)
    }

    @Published private(set) var mode: Mode = .unavailable(.noServer)
    @Published private(set) var posts: [FeedPost] = []
    @Published private(set) var account: FeedAccount?
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = false
    @Published var scope: FeedScope = .forYou
    @Published var lastError: String?
    /// Accounts you follow, for the post menu's Follow / Following.
    @Published private(set) var followingIDs: Set<String> = []
    /// Photos posted in local mode, by post id.
    private(set) var localImages: [String: Data] = [:]

    private(set) var service: FlightFeedService?
    private(set) var client: FlightFeedClient?
    private var nextCursor: String?
    private var connectedServer: String?

    private init() {
        scope = FeedScope.initial
    }

    /// This device's feed key, made on first use and kept in the Keychain.
    static func identity() -> FeedIdentity {
        if let s = Keychain.get(FeedIdentity.keychainKey), let id = FeedIdentity(stored: s) { return id }
        let id = FeedIdentity.generate()
        Keychain.set(id.stored, for: FeedIdentity.keychainKey)
        return id
    }

    /// Picks where the feed comes from. Cheap to call on every appearance; it reconnects only when the server changed.
    func connect() async {
        if ScreenshotScenario.isActive || ScreenshotScenario.isUITest {
            guard mode != .local else { return }
            let sample = FlightFeedSamples.make()
            // UI tests start without an account, so the name sheet can be tested; screenshots start signed in.
            let startsSignedIn = !ScreenshotScenario.isUITest
            service = LocalFlightFeedService(account: startsSignedIn ? sample.account : nil, posts: sample.posts, comments: sample.comments)
            account = startsSignedIn ? sample.account : nil
            mode = .local
            return
        }
        guard let base = BackendSync.shared.baseURL else {
            reset(.unavailable(.noServer))
            return
        }
        if connectedServer == base.absoluteString, mode == .remote { return }
        // Ask the server whether its feed is on before showing anything.
        let info = BackendClient(baseURL: base, identity: nil)
        do {
            let i = try await info.send(info.infoRequest(), as: BackendInfo.self)
            guard i.features.social == true else {
                reset(.unavailable(.featureOff))
                return
            }
        } catch {
            reset(.unavailable(.server(error.localizedDescription)))
            return
        }
        let c = FlightFeedClient(baseURL: base, identity: Self.identity())
        client = c
        service = RemoteFlightFeedService(client: c)
        connectedServer = base.absoluteString
        mode = .remote
        account = try? await service?.account()
        if account != nil { followingIDs = Set(((try? await service?.following()) ?? []).map(\.id)) }
    }

    private func reset(_ m: Mode) {
        mode = m
        service = nil
        client = nil
        connectedServer = nil
        posts = []
        account = nil
        hasMore = false
    }

    // MARK: Loading

    /// Loads the first page for the current scope.
    func refresh(routes: [String]) async {
        guard let service else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await fetchPage(service, routes: routes, before: nil)
            posts = page.posts
            nextCursor = page.next
            hasMore = page.next != nil
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Loads the next page, when the last post on show appears.
    func loadMore(routes: [String]) async {
        guard let service, let cursor = nextCursor, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await fetchPage(service, routes: routes, before: cursor)
            let known = Set(posts.map(\.id))
            posts += page.posts.filter { !known.contains($0.id) }
            nextCursor = page.next
            hasMore = page.next != nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Account

    func setDisplayName(_ name: String) async -> Bool {
        guard let service else { return false }
        do {
            account = try await service.setDisplayName(name)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func deleteAccount() async {
        guard let service else { return }
        do {
            try await service.deleteAccount()
            account = nil
            posts.removeAll { $0.mine }
            followingIDs = []
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Actions

    /// Likes or unlikes at once on screen, then settles on the server's count (or puts it back if that failed).
    func toggleLike(_ post: FeedPost) async {
        guard let service, let i = posts.firstIndex(where: { $0.id == post.id }) else { return }
        let liked = !posts[i].likedByMe
        posts[i].likedByMe = liked
        posts[i].likes = max(0, posts[i].likes + (liked ? 1 : -1))
        do {
            let r = try await service.setLiked(liked, postID: post.id)
            if let j = posts.firstIndex(where: { $0.id == post.id }) {
                posts[j].likedByMe = r.liked
                posts[j].likes = r.likes
            }
        } catch {
            if let j = posts.firstIndex(where: { $0.id == post.id }) {
                posts[j].likedByMe = post.likedByMe
                posts[j].likes = post.likes
            }
            lastError = error.localizedDescription
        }
    }

    /// Posts and puts the new post at the top. Throws so the composer can stay open with the error.
    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?) async throws {
        guard let service else { throw FlightFeedError.noServer }
        let post = try await service.createPost(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight)
        if let jpeg, mode == .local { localImages[post.id] = jpeg }
        posts.insert(post, at: 0)
    }

    /// Puts a post made by the composer's upload (FeedUploadModel) at the top of the feed.
    func didPublish(_ post: FeedPost, localImage: Data?) {
        if let localImage, mode == .local { localImages[post.id] = localImage }
        posts.insert(post, at: 0)
    }

    func delete(_ post: FeedPost) async {
        guard let service else { return }
        do {
            try await service.deletePost(post.id)
            posts.removeAll { $0.id == post.id }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func report(_ post: FeedPost, reason: FeedReportReason) async -> Bool {
        await report(kind: "post", id: post.id, reason: reason)
    }

    func report(kind: String, id: String, reason: FeedReportReason) async -> Bool {
        guard let service else { return false }
        do {
            try await service.report(kind: kind, id: id, reason: reason)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Blocks the author: their posts leave the feed at once. False when the server refused (see `lastError`).
    @discardableResult
    func block(_ author: FeedAuthor) async -> Bool {
        guard let service else { return false }
        do {
            try await service.setBlocked(true, accountID: author.id)
            posts.removeAll { $0.author.id == author.id }
            followingIDs.remove(author.id)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func setFollowing(_ on: Bool, _ author: FeedAuthor) async {
        guard let service else { return }
        do {
            try await service.setFollowing(on, accountID: author.id)
            if on { followingIDs.insert(author.id) } else { followingIDs.remove(author.id) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func blockedAccounts() async -> [FeedAuthor] {
        (try? await service?.blocked()) ?? []
    }

    func unblock(_ author: FeedAuthor) async {
        try? await service?.setBlocked(false, accountID: author.id)
    }

    // MARK: Comments

    func comments(for post: FeedPost) async -> [FeedComment] {
        guard let service else { return [] }
        do {
            return try await service.comments(postID: post.id)
        } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    func addComment(_ text: String, to post: FeedPost) async throws -> FeedComment {
        guard let service else { throw FlightFeedError.noServer }
        let c = try await service.addComment(text, postID: post.id)
        if let i = posts.firstIndex(where: { $0.id == post.id }) { posts[i].comments += 1 }
        return c
    }

    func deleteComment(_ comment: FeedComment, on post: FeedPost) async -> Bool {
        guard let service else { return false }
        do {
            try await service.deleteComment(comment.id)
            if let i = posts.firstIndex(where: { $0.id == post.id }) { posts[i].comments = max(0, posts[i].comments - 1) }
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// True for a photo URL this screen may load: the server's own signed URLs, or local-mode placeholders.
    func canLoad(_ url: String) -> Bool {
        if url.hasPrefix("sample:") || url.hasPrefix("local:") { return mode == .local }
        return client?.isOwnPhotoURL(url) ?? false
    }
}
