import Foundation
import SwiftUI
import UIKit
import Combine

/// The flight feed's state for the screens: the posts on show, this device's feed account, and every action
/// (like, comment, post, report, block) with an optimistic update where it helps.
///
/// On a bad network: each scope's last posts are kept on the device (FeedDiskCache) and shown at once, with a fresh
/// page loading behind them, also when the app opens offline (FeedOfflineMemo). Likes show at once; likes, comments
/// and posts made offline (or while the server asks to wait) go into the outbox (FeedOutboxCenter) and out by
/// themselves later, and anything the server refuses is put back with a toast. A 429 says how long to wait.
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

    /// Why the posts on show couldn't be refreshed (or loaded at all). Cached posts stay on show either way.
    @Published private(set) var failure: FeedFailure?
    /// When the posts on show came from the server (a cached page keeps the time it was saved).
    @Published private(set) var lastUpdated: Date?
    /// The scope whose posts are on show; differs from `scope` for a moment after the scopes switch.
    @Published private(set) var loadedScope: FeedScope?
    @Published private(set) var isLoadingMore = false
    /// Why the next page didn't load; the list's footer offers Try again instead of retrying by itself.
    @Published private(set) var loadMoreFailure: FeedFailure?
    /// Posts that arrived on top in the last refresh, for the "New posts" pill when the list is scrolled down.
    @Published var newOnTop = 0
    /// A short message for the bottom of the feed (an action that didn't go through, a queued post).
    @Published var toast: FeedToast?
    /// Comments the outbox sent since the sheets last loaded, by post, so an open comments sheet swaps its waiting
    /// row for the real one.
    @Published private(set) var deliveredComments: [String: [FeedComment]] = [:]

    private(set) var service: FlightFeedService?
    private(set) var client: FlightFeedClient?
    private var nextCursor: String?
    private var connectedServer: String?
    private var cache = FeedDiskCache.standard()
    private var likes = FeedOptimisticLikes()
    /// The refresh running now, so a pull to refresh during a background one waits for it instead of asking twice.
    private var running: (scope: FeedScope, run: Int, task: Task<Void, Never>)?
    private var runCounter = 0
    private var memo = FeedOfflineMemo.standard
    /// The feed opened without reaching the server: the account and follows are asked for again once it answers.
    private var accountNeedsCheck = false
    /// Posts made on this device since the app opened, kept on top of For You for a while (FeedPaging.keepingOwn).
    private var justPosted: [FeedPost] = []
    /// The new key a join to another account is using, kept while its answer may still be on the way.
    private var joiningKey: FeedIdentity?
    /// This device's own key was sent with a link code and no answer came back: it may have joined all the same.
    private var joinUnanswered = false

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
            let local = LocalFlightFeedService(account: startsSignedIn ? sample.account : nil, posts: sample.posts, comments: sample.comments)
            let scenario = FeedNetworkScenario.current
            if let scenario {
                service = FaultyFlightFeedService(base: local, scenario: scenario)
            } else {
                service = local
            }
            account = startsSignedIn ? sample.account : nil
            mode = .local
            prepareLocalOffline(sample: sample.posts, scenario: scenario)
            return
        }
        guard let base = BackendSync.shared.baseURL else {
            reset(.unavailable(.noServer))
            return
        }
        let server = base.absoluteString
        if connectedServer == server, mode == .remote { return }
        // Ask the server whether its feed is on before showing anything. Offline, a server whose feed was on last
        // time opens with its saved posts instead of an error.
        let info = BackendClient(baseURL: base, identity: nil)
        var reachable = true
        do {
            let i = try await info.send(info.infoRequest(), as: BackendInfo.self)
            guard i.features.social == true else {
                memo.setFeedOn(false, server: server)
                reset(.unavailable(.featureOff))
                return
            }
            memo.setFeedOn(true, server: server)
        } catch {
            guard memo.feedWasOn(server: server), FeedFailure.classify(error).queuesForLater else {
                reset(.unavailable(.server(error.localizedDescription)))
                return
            }
            reachable = false
        }
        let c = FlightFeedClient(baseURL: base, identity: Self.identity())
        client = c
        let remote = RemoteFlightFeedService(client: c)
        service = remote
        connectedServer = server
        mode = .remote
        attachOutbox()
        if !reachable {
            account = memo.account(server: server)
            accountNeedsCheck = true
            return
        }
        await checkAccount()
        await FeedOutboxCenter.shared.drain()
    }

    /// Asks the server for this device's feed account and follows. Offline, the account from last time stays.
    func checkAccount() async {
        guard let service, let server = connectedServer else { return }
        do {
            account = try await service.account()
            memo.setAccount(account, server: server)
            accountNeedsCheck = false
        } catch {
            // The account is there; the connection just dropped. Keep the one from last time.
            account = memo.account(server: server)
            accountNeedsCheck = true
            return
        }
        if account != nil, let ids = try? await service.following() { followingIDs = Set(ids.map(\.id)) }
    }

    private func reset(_ m: Mode) {
        mode = m
        service = nil
        client = nil
        connectedServer = nil
        posts = []
        account = nil
        hasMore = false
        nextCursor = nil
        loadedScope = nil
        lastUpdated = nil
        failure = nil
        loadMoreFailure = nil
        accountNeedsCheck = false
        justPosted = []
        FeedOutboxCenter.shared.disconnect()
    }

    // MARK: Loading

    /// Loads the first page for the current scope. Cached posts for the scope show at once while it loads; a fresh
    /// page is laid over the posts on show without moving them (FeedPaging.refreshed). A refresh already running for
    /// the same scope is joined, not repeated.
    func refresh(routes: [String]) async {
        guard service != nil else { return }
        let requested = scope
        if let r = running, r.scope == requested {
            await r.task.value
            return
        }
        if loadedScope != requested { showCached(scope: requested, routes: routes) }
        runCounter += 1
        let run = runCounter
        let task = Task { await self.performRefresh(scope: requested, routes: routes) }
        running = (requested, run, task)
        await task.value
        if running?.run == run { running = nil }
    }

    private func performRefresh(scope requested: FeedScope, routes: [String]) async {
        guard let service else { return }
        if let until = FeedRateLimitClock.shared.retryAt(.read) {
            // Asking now only earns another 429; the cached posts (if any) stay with the wait on show.
            failure = .rateLimited(until: until)
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await fetchPage(service, scope: requested, routes: routes, before: nil)
            guard scope == requested else { return }
            let onShow = loadedScope == requested ? posts : []
            let fresh = FeedPage(posts: FeedOutboxCenter.shared.applyPending(to: page.posts), next: page.next)
            let merged = FeedPaging.refreshed(fresh: fresh, existing: onShow, existingNext: nextCursor)
            newOnTop = FeedPaging.newOnTop(fresh: merged.posts, existing: onShow)
            posts = merged.posts
            if requested == .forYou {
                // The copies on show carry any like since posting.
                let current = justPosted.map { p in onShow.first(where: { $0.id == p.id }) ?? p }
                justPosted = current
                posts = FeedPaging.keepingOwn(current, on: posts)
            }
            nextCursor = merged.next
            hasMore = merged.next != nil
            loadedScope = requested
            lastUpdated = Date()
            failure = nil
            loadMoreFailure = nil
            lastError = nil
            saveCache(scope: requested, routes: routes)
            if accountNeedsCheck { Task { await self.checkAccount() } }
        } catch {
            guard scope == requested else { return }
            failure = classify(error)
        }
    }

    /// Loads the next page. Called a few posts before the end (FeedPaging.shouldPrefetch); posts already on show are
    /// dropped from it, since a post moves down a page when newer ones arrive in between.
    func loadMore(routes: [String]) async {
        guard let service, let cursor = nextCursor, !isLoadingMore, loadedScope == scope else { return }
        let requested = scope
        if let until = FeedRateLimitClock.shared.retryAt(.read) {
            loadMoreFailure = .rateLimited(until: until)
            return
        }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await fetchPage(service, scope: requested, routes: routes, before: cursor)
            guard scope == requested, nextCursor == cursor else { return }
            posts = FeedPaging.appending(FeedOutboxCenter.shared.applyPending(to: page.posts), to: posts)
            nextCursor = page.next
            hasMore = page.next != nil
            loadMoreFailure = nil
            saveCache(scope: requested, routes: routes)
        } catch {
            guard scope == requested else { return }
            loadMoreFailure = classify(error)
        }
    }

    /// Try again from the footer after a page didn't load.
    func retryLoadMore(routes: [String]) async {
        loadMoreFailure = nil
        await loadMore(routes: routes)
    }

    // MARK: Account

    func setDisplayName(_ name: String) async -> Bool {
        guard let service else { return false }
        do {
            account = try await service.setDisplayName(name)
            if let server = connectedServer { memo.setAccount(account, server: server) }
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// The account was deleted from the Contrail Premium page: the feed forgets it too, if it uses that server.
    func accountDeleted(on server: String) {
        guard server == connectedServer || server == BackendSync.shared.baseURL?.absoluteString else { return }
        forgetAccount(on: server)
    }

    /// Nothing of a deleted account stays on the device: no waiting items, no cached pages, no saved name.
    private func forgetAccount(on server: String?) {
        account = nil
        posts.removeAll { $0.mine }
        justPosted = []
        followingIDs = []
        FeedOutboxCenter.shared.clearAll()
        cache.clearAll()
        deliveredComments = [:]
        if let server { memo.setAccount(nil, server: server) }
    }

    func deleteAccount() async {
        guard let service else { return }
        do {
            try await service.deleteAccount()
            forgetAccount(on: connectedServer)
            // The Premium plan belonged to that account too.
            PlanStore.shared.accountDeleted(on: connectedServer)
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Linked devices

    /// True when this device keeps the key of another feed account, from before it joined the one it uses now.
    var hasOtherAccount: Bool {
        mode == .remote && Keychain.get(FeedIdentity.otherKeychainKey).flatMap(FeedIdentity.init(stored:)) != nil
    }

    /// Joins the account another device made `code` for. Without an account here, this device's own key joins. With
    /// one, a new key joins and the old key is kept beside it, so the account it opens is never lost and
    /// `switchAccount` goes back to it.
    func joinAccount(code: String, deviceName: String) async throws {
        guard let service = service as? FeedLinkService else { throw FeedLinkError.notOnServer }
        guard mode == .remote, let client else {
            account = try await service.claimLinkCode(code, name: deviceName)
            return
        }
        if account == nil {
            let joined = try await joinWithOwnKey(service, code: code, deviceName: deviceName)
            await startOver(as: joined)
            return
        }
        // Waiting posts and comments would go up under the other account's name.
        guard FeedOutboxCenter.shared.items.isEmpty else { throw FeedLinkError.itemsWaiting }
        guard !hasOtherAccount else { throw FeedLinkError.alreadyHasAccount }
        let key = joiningKey ?? FeedIdentity.generate()
        joiningKey = key
        let other = RemoteFlightFeedService(client: FlightFeedClient(baseURL: client.baseURL, identity: key))
        let joined: FeedAccount
        do {
            joined = try await other.claimLinkCode(code, name: deviceName)
        } catch FeedLinkError.alreadyHasAccount {
            // Only a code can have given this new key an account: an earlier try went through and its answer was lost.
            guard let found = try await other.account() else { throw FeedLinkError.codeInvalid }
            joined = found
        }
        Keychain.set(Self.identity().stored, for: FeedIdentity.otherKeychainKey)
        Keychain.set(key.stored, for: FeedIdentity.keychainKey)
        joiningKey = nil
        await startOver(as: joined)
    }

    private func joinWithOwnKey(_ service: FeedLinkService, code: String, deviceName: String) async throws -> FeedAccount {
        do {
            let joined = try await service.claimLinkCode(code, name: deviceName)
            joinUnanswered = false
            return joined
        } catch FeedLinkError.alreadyHasAccount {
            // The feed didn't know of an account here (it opened offline, or an answer was lost): now it does.
            await checkAccount()
            guard joinUnanswered, let account else { throw FeedLinkError.alreadyHasAccount }
            joinUnanswered = false
            return account
        } catch {
            let failure = FeedLinkError.failure(error)
            if failure == .offline || failure == .timedOut { joinUnanswered = true }
            throw error
        }
    }

    /// Goes back to the feed account this device used before joining another one. Both keys stay, so it works both ways.
    func switchAccount() async throws {
        guard mode == .remote, let other = Keychain.get(FeedIdentity.otherKeychainKey), FeedIdentity(stored: other) != nil else { return }
        guard FeedOutboxCenter.shared.items.isEmpty else { throw FeedLinkError.itemsWaiting }
        Keychain.set(Self.identity().stored, for: FeedIdentity.otherKeychainKey)
        Keychain.set(other, for: FeedIdentity.keychainKey)
        await startOver(as: nil)
    }

    /// Connects again under the key now in the Keychain, with nothing of the last account left on screen or in the
    /// cache. `known` is the account when it's known already. The caller loads the posts.
    private func startOver(as known: FeedAccount?) async {
        // A refresh still running belongs to the last account.
        if let r = running { await r.task.value }
        if let server = connectedServer { memo.setAccount(known, server: server) }
        cache.clearAll()
        followingIDs = []
        deliveredComments = [:]
        newOnTop = 0
        reset(mode)
        await connect()
        await PlanStore.shared.accountChanged()
    }

    // MARK: Actions

    /// Likes or unlikes at once on screen, then settles on the server's count. Quick taps send only what's needed
    /// (FeedOptimisticLikes). Offline, while the server asks to wait, or while an earlier tap on the post still waits,
    /// the tap goes into the outbox and the post shows "Waiting to send". If the server refuses it, the last state it
    /// confirmed comes back with a toast.
    func toggleLike(_ post: FeedPost) async {
        guard let service, let i = posts.firstIndex(where: { $0.id == post.id }) else { return }
        let center = FeedOutboxCenter.shared
        let mustWait = !FeedConnectivity.shared.isOnline || FeedRateLimitClock.shared.retryAt(.like) != nil
            || center.pendingLike(postID: post.id) != nil
        if mustWait && !likes.isBusy(post.id) {
            queueLikeTap(on: post.id, current: posts[i])
            return
        }
        let shown = likes.tap(postID: post.id, current: .init(liked: posts[i].likedByMe, likes: posts[i].likes))
        apply(shown, to: post.id)
        while let want = likes.nextRequest(postID: post.id) {
            do {
                let r = try await service.setLiked(want, postID: post.id)
                if let settled = likes.succeeded(postID: post.id, result: .init(liked: r.liked, likes: r.likes)) {
                    apply(settled, to: post.id)
                }
            } catch {
                settleLikeFailure(error, postID: post.id)
                return
            }
        }
    }

    /// A like that didn't go: kept for later when the network or the server is the reason, put back otherwise.
    private func settleLikeFailure(_ error: Error, postID: String) {
        let failure = classify(error)
        let wanted = likes.wanted(postID)
        guard let back = likes.failed(postID: postID) else { return }
        if failure.queuesForLater, let wanted {
            // Tapped back to how the server has it: nothing to send, nothing to say.
            guard wanted != back.liked else {
                apply(back, to: postID)
                return
            }
            let result = FeedOutboxCenter.shared.enqueueLike(postID: postID, liked: wanted, likedBefore: back.liked, server: serverKey)
            if result.isKept {
                apply(FeedOptimisticLikes.State(liked: wanted, likes: max(0, back.likes + (wanted ? 1 : -1))), to: postID)
                Task { await FeedOutboxCenter.shared.drain() }
                return
            }
        }
        apply(back, to: postID)
        toast = FeedToast.failure(failure)
    }

    /// An offline tap: shown at once and kept in the outbox (a tap back cancels the waiting one).
    private func queueLikeTap(on postID: String, current: FeedPost) {
        let want = !current.likedByMe
        let result = FeedOutboxCenter.shared.enqueueLike(postID: postID, liked: want, likedBefore: current.likedByMe, server: serverKey)
        guard result.isKept else {
            toast = FeedToast.failure(.failed(String(localized: "Too much is waiting to be sent. Try again once you're back online.")))
            return
        }
        apply(FeedOptimisticLikes.State(liked: want, likes: max(0, current.likes + (want ? 1 : -1))), to: postID)
        Task { await FeedOutboxCenter.shared.drain() }
    }

    private func apply(_ state: FeedOptimisticLikes.State, to postID: String) {
        guard let j = posts.firstIndex(where: { $0.id == postID }) else { return }
        posts[j].likedByMe = state.liked
        posts[j].likes = state.likes
    }

    /// Posts and puts the new post at the top. Offline (or when the server asks to wait or is down) the post goes
    /// into the outbox instead, shows as "Waiting to post" and goes up by itself later. Throws so the composer can
    /// stay open with the error when the post itself is refused, or too many are waiting.
    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?) async throws {
        guard let service else { throw FlightFeedError.noServer }
        if newPostWaits {
            // Offline, or posts already waiting: queue it so posts go up in the order they were written.
            try queue(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight)
            return
        }
        // The same key goes with this try and, if it ends up in the outbox, every later one.
        let id = UUID()
        let key = FeedOutboxItem.idempotencyKey(for: id)
        do {
            let post: FeedPost
            if let keyed = service as? FlightFeedIdempotentWrites {
                post = try await keyed.createPost(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                                  flight: flight, idempotencyKey: key)
            } else {
                post = try await service.createPost(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight)
            }
            didPublish(post, jpeg: jpeg)
        } catch {
            // The post may have gone up before the answer was lost; it's still safe to queue, since the outbox looks
            // for it on the server before posting again.
            guard classify(error).queuesForLater else { throw error }
            try queue(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight, id: id, alreadyTried: true)
        }
    }

    /// True when a new post goes into the outbox instead of up now: offline, while the server asks to wait, or behind
    /// posts already waiting, so posts go up in the order they were written.
    var newPostWaits: Bool {
        !FeedConnectivity.shared.isOnline || FeedRateLimitClock.shared.retryAt(.post) != nil || FeedOutboxCenter.shared.hasWaitingPosts
    }

    /// A post the composer's upload couldn't finish for want of a connection, or because the server is down or asks to
    /// wait: it goes into the outbox and up by itself later. `alreadyTried` when the post itself was sent and its
    /// answer lost, so the outbox looks for it on the server before posting it again.
    func queueUnsentPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?,
                         alreadyTried: Bool) throws {
        try queue(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight,
                  alreadyTried: alreadyTried)
    }

    /// A post that went up (now, or from the outbox): on top of the feed.
    func didPublish(_ post: FeedPost, jpeg: Data?) {
        if let jpeg, mode == .local { localImages[post.id] = jpeg }
        posts.removeAll { $0.id == post.id }
        posts.insert(post, at: 0)
        justPosted.removeAll { $0.id == post.id }
        justPosted.insert(post, at: 0)
    }

    /// Puts a post made by the composer's upload (FeedUploadModel) at the top of the feed.
    func didPublish(_ post: FeedPost, localImage: Data?) {
        didPublish(post, jpeg: localImage)
    }

    func delete(_ post: FeedPost) async {
        guard let service else { return }
        do {
            try await service.deletePost(post.id)
            posts.removeAll { $0.id == post.id }
            justPosted.removeAll { $0.id == post.id }
        } catch {
            showToast(for: error)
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

    /// Reports a person (their photo, name or bio). False when it didn't go through (see `lastError`).
    func reportAccount(_ author: FeedAuthor, reason: FeedReportReason) async -> Bool {
        guard let service else { return false }
        do {
            try await service.reportAccount(id: author.id, reason: reason)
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
            showToast(for: error)
            return false
        }
    }

    /// Follows or unfollows at once on screen; put back with a toast if the server doesn't take it.
    func setFollowing(_ on: Bool, _ author: FeedAuthor) async {
        guard let service else { return }
        let was = followingIDs.contains(author.id)
        if on { followingIDs.insert(author.id) } else { followingIDs.remove(author.id) }
        do {
            try await service.setFollowing(on, accountID: author.id)
        } catch {
            if was { followingIDs.insert(author.id) } else { followingIDs.remove(author.id) }
            showToast(for: error)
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

    /// What became of a comment sent from the sheet.
    enum CommentOutcome {
        /// It's up.
        case sent(FeedComment)
        /// Kept in the outbox (offline, or the server asked to wait); it shows as "Waiting to send".
        case queued
        /// Refused (text not allowed, too much waiting): the words go back in the field.
        case refused(FeedFailure)
    }

    /// Sends a comment now, or keeps it for later when the network or the server isn't ready. Comments on a post
    /// go in the order they were written, so one waiting holds the next back too.
    func submitComment(_ text: String, to post: FeedPost) async -> CommentOutcome {
        guard let service else { return .refused(.permanent(FlightFeedError.noServer.localizedDescription)) }
        let waiting = FeedOutboxCenter.shared.comments(postID: post.id).contains { $0.state != .failed }
        let mustWait = !FeedConnectivity.shared.isOnline || FeedRateLimitClock.shared.retryAt(.comment) != nil || waiting
        let id = UUID()
        var tried = false
        if !mustWait {
            tried = true
            do {
                let comment: FeedComment
                if let keyed = service as? FlightFeedIdempotentWrites {
                    comment = try await keyed.addComment(text, postID: post.id, idempotencyKey: FeedOutboxItem.idempotencyKey(for: id))
                } else {
                    comment = try await service.addComment(text, postID: post.id)
                }
                if let i = posts.firstIndex(where: { $0.id == post.id }) { posts[i].comments += 1 }
                return .sent(comment)
            } catch {
                let failure = classify(error)
                guard failure.queuesForLater else { return .refused(failure) }
            }
        }
        let result = FeedOutboxCenter.shared.enqueueComment(text, postID: post.id, server: serverKey, id: id, alreadyTried: tried)
        guard result.isKept else {
            return .refused(.failed(String(localized: "Too much is waiting to be sent. Try again once you're back online.")))
        }
        Task { await FeedOutboxCenter.shared.drain() }
        return .queued
    }

    /// The sheet has these now (it loaded them, or showed them).
    func forgetDelivered(postID: String) {
        deliveredComments[postID] = nil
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

    // MARK: - Bad network

    /// Sorts an error by what can be done about it, picking up the server's Retry-After for a 429.
    func classify(_ error: Error) -> FeedFailure {
        FeedFailure.classify(error, retryAt: FeedRateLimitClock.shared.retryAt())
    }

    /// The gentle message for an action that didn't go through (the screen has already been put back).
    func showToast(for error: Error) {
        toast = FeedToast.failure(classify(error))
    }

    /// Comments for the sheet, with the reason when they can't be loaded (offline, rate limited) so it can offer
    /// Try again. `comments(for:)` stays for callers that only want the list.
    func loadComments(for post: FeedPost) async -> Result<[FeedComment], FeedFailure> {
        guard let service else { return .failure(.permanent(FlightFeedError.noServer.localizedDescription)) }
        if let until = FeedRateLimitClock.shared.retryAt(.read) { return .failure(.rateLimited(until: until)) }
        do {
            let list = try await service.comments(postID: post.id)
            return .success(list)
        } catch {
            return .failure(classify(error))
        }
    }

    /// Waiting posts, for the feed's "Waiting to post" cards.
    var outbox: FeedOutboxCenter { FeedOutboxCenter.shared }

    /// The server's address (or "local"), which every cache file and queued item is filed under.
    private var serverKey: String { connectedServer ?? "local" }

    private func queue(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?,
                       id: UUID = UUID(), alreadyTried: Bool = false) throws {
        let result = FeedOutboxCenter.shared.enqueue(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                                     flight: flight, server: serverKey, id: id, alreadyTried: alreadyTried)
        guard result.isKept else {
            throw FlightFeedError.server(String(localized: "Too many posts are waiting to go up. Try again once they're posted."))
        }
        let message = FeedConnectivity.shared.isOnline
            ? String(localized: "Saved. Your post goes up by itself in a moment.")
            : String(localized: "Saved. Your post goes up as soon as you're back online.")
        toast = FeedToast.queued(message)
        Task { await FeedOutboxCenter.shared.drain() }
    }

    /// Shows the scope's cached posts at once, or nothing (the placeholders) when there are none.
    private func showCached(scope requested: FeedScope, routes: [String]) {
        let key = FeedDiskCache.key(server: serverKey, scope: requested, routes: routes)
        newOnTop = 0
        loadMoreFailure = nil
        failure = nil
        if let entry = cache.load(key: key) {
            posts = FeedOutboxCenter.shared.applyPending(to: entry.posts)
            nextCursor = entry.next
            hasMore = entry.next != nil
            lastUpdated = entry.savedAt
            loadedScope = requested
        } else {
            posts = []
            nextCursor = nil
            hasMore = false
            lastUpdated = nil
            loadedScope = nil
        }
    }

    private func saveCache(scope requested: FeedScope, routes: [String]) {
        let key = FeedDiskCache.key(server: serverKey, scope: requested, routes: routes)
        cache.save(posts: posts, next: nextCursor, key: key)
    }

    /// Hands the outbox this server and service, and has what it sends show on screen.
    private func attachOutbox() {
        guard let service else { return }
        FeedOutboxCenter.shared.configure(server: serverKey, service: service) { [weak self] event in
            self?.handle(event)
        }
    }

    private func handle(_ event: FeedOutboxEvent) {
        switch event {
        case .posted(let post, let jpeg):
            didPublish(post, jpeg: jpeg)
            toast = FeedToast(message: String(localized: "Your waiting post is up."), symbol: "checkmark.circle", style: .info)
        case .liked(let postID, let result):
            // Another tap on the post may be waiting; then that one has the last word.
            guard FeedOutboxCenter.shared.pendingLike(postID: postID) == nil, !likes.isBusy(postID) else { return }
            apply(.init(liked: result.liked, likes: result.likes), to: postID)
        case .likeDropped(let postID, let liked, let likedBefore, let failure):
            guard !likes.isBusy(postID), let j = posts.firstIndex(where: { $0.id == postID }) else { return }
            if posts[j].likedByMe == liked && liked != likedBefore {
                apply(.init(liked: likedBefore, likes: max(0, posts[j].likes + (likedBefore ? 1 : -1))), to: postID)
            }
            toast = FeedToast.failure(failure)
        case .commented(let postID, let comment):
            if let j = posts.firstIndex(where: { $0.id == postID }) { posts[j].comments += 1 }
            deliveredComments[postID, default: []].append(comment)
        case .stopped(let kind, _, let failure):
            let what = kind == .post
                ? String(localized: "A waiting post couldn't go up.")
                : String(localized: "A waiting comment couldn't be sent.")
            toast = FeedToast(message: what + " " + failure.message(), symbol: "exclamationmark.triangle", style: .warning)
        }
    }

    /// Called when the app comes to the front: sends likes, comments and posts left waiting (also from an earlier
    /// launch). Does nothing (and opens no connection) when none are waiting.
    func resumeOutbox() async {
        guard FeedOutboxCenter.shared.hasSavedQueue || !FeedOutboxCenter.shared.items.isEmpty else { return }
        await connect()
        await FeedOutboxCenter.shared.drain()
    }

    /// Screenshots and UI tests: cache and outbox in temporary folders, and for `-contrail.shot.feednet offline` the
    /// made-up posts cached five minutes ago, one post waiting to go up and one like waiting to be sent.
    private func prepareLocalOffline(sample: [FeedPost], scenario: FeedNetworkScenario?) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FlightFeedShots", isDirectory: true)
        cache = FeedDiskCache(directory: dir)
        cache.clearAll()
        memo = FeedOfflineMemo(defaults: UserDefaults(suiteName: "contrail.feed.shots") ?? .standard)
        FeedRateLimitClock.shared.clear()
        let outbox = FeedOutboxCenter.shared
        outbox.useTemporaryStorage()
        FeedConnectivity.shared.start()
        attachOutbox()
        guard scenario == .offline else { return }
        let fiveMinutesAgo = Date().addingTimeInterval(-5 * 60)
        cache.save(posts: sample, next: nil, key: FeedDiskCache.key(server: serverKey, scope: .everyone, routes: []), now: fiveMinutesAgo)
        let renderer = ImageRenderer(content: SampleFlightArt(index: 2).frame(width: 400, height: 250))
        renderer.scale = 1
        let jpeg = renderer.uiImage?.jpegData(compressionQuality: 0.7)
        let tag = FeedFlightTag(number: "CB 515", airline: "Cobalt", from: "MAA", to: "BOM", date: sample.first?.flight?.date ?? "2026-12-20",
                                aircraft: "Airbus A321neo", registration: nil)
        _ = outbox.enqueue(caption: String(localized: "Coastline all the way up. Posting this the moment we land."), jpeg: jpeg,
                           pixelWidth: 400, pixelHeight: 250, flight: tag, server: serverKey)
        // Kenji's night arrival, liked on the plane: it shows liked, with "Waiting to send".
        if let kenji = sample.first(where: { $0.id == "localpost0000000000002" }) {
            _ = outbox.enqueueLike(postID: kenji.id, liked: !kenji.likedByMe, likedBefore: kenji.likedByMe, server: serverKey)
        }
    }
}
