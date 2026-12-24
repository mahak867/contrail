import Foundation
import Combine

/// What the outbox tells the store, so the screens follow what was sent (or what stopped).
enum FeedOutboxEvent {
    /// A waiting post went up.
    case posted(FeedPost, jpeg: Data?)
    /// A waiting like or unlike went through; the server's count.
    case liked(postID: String, result: FeedLikeResult)
    /// A waiting like can't go (the post is gone, the account is suspended): the screen goes back to how it was.
    case likeDropped(postID: String, liked: Bool, likedBefore: Bool, failure: FeedFailure)
    /// A waiting comment went up.
    case commented(postID: String, comment: FeedComment)
    /// A post or comment stopped retrying and now waits for the person (Try again or Delete).
    case stopped(FeedOutboxItem.Kind, postID: String?, failure: FeedFailure)
}

/// Likes, comments and posts waiting to go out: made while offline, or while the server asked to wait. Waiting posts
/// show at the top of the feed as "Waiting to post" (with Cancel); waiting likes and comments show on their post with
/// a small "Waiting to send" mark. Everything goes by itself, oldest first, when the connection comes back, when the
/// app comes to the front, and after a wait between tries (back-off, or the server's Retry-After). The rules are in
/// FeedOutbox (unit-tested).
@MainActor
final class FeedOutboxCenter: ObservableObject {
    static let shared = FeedOutboxCenter()

    @Published private(set) var items: [FeedOutboxItem] = []

    private var outbox = FeedOutbox()
    private var disk = FeedOutboxDisk.standard()
    private var loaded = false
    private var draining = false
    private var wakeTask: Task<Void, Never>?
    private var watching: AnyCancellable?
    /// Photos of waiting posts, read once for their thumbnails.
    private var photoMemo: [UUID: Data] = [:]

    private var service: FlightFeedService?
    private var server: String?
    private var onEvent: ((FeedOutboxEvent) -> Void)?

    private init() {}

    /// True when there are items on disk from an earlier launch (no need to start the feed otherwise).
    var hasSavedQueue: Bool { disk.hasQueue }

    /// Screenshots and UI tests keep their queue in a temporary folder, emptied on every launch.
    func useTemporaryStorage() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FeedOutboxShots", isDirectory: true)
        guard disk.directory != dir else { return }
        disk = FeedOutboxDisk(directory: dir)
        disk.clearAll()
        outbox = FeedOutbox()
        photoMemo = [:]
        loaded = true
        publish()
    }

    /// Where waiting items go, set by the store each time it connects. Items made for another server are dropped.
    func configure(server: String, service: FlightFeedService, onEvent: @escaping (FeedOutboxEvent) -> Void) {
        loadIfNeeded()
        self.server = server
        self.service = service
        self.onEvent = onEvent
        for gone in outbox.dropOtherServers(keeping: server) { disk.removePhoto(of: gone) }
        save()
        watchConnection()
    }

    /// The feed went away (no server, feature off): nothing is sent until it comes back.
    func disconnect() {
        service = nil
        server = nil
        onEvent = nil
        wakeTask?.cancel()
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        outbox = disk.load()
        outbox.recoverAfterLaunch()
        publish()
    }

    // MARK: What's waiting

    var posts: [FeedOutboxItem] { items.filter { $0.kind == .post } }

    /// True while posts wait to go up (not stopped ones), so a new post queues behind them and keeps its place.
    var hasWaitingPosts: Bool { items.contains { $0.kind == .post && $0.state != .failed } }

    func pendingLike(postID: String) -> FeedOutboxItem? {
        guard let server else { return nil }
        return outbox.pendingLike(postID: postID, server: server)
    }

    /// True when a like or a comment on this post is waiting to be sent (for the small mark on the post).
    func isWaiting(onPost postID: String) -> Bool {
        guard let server else { return false }
        return items.contains { item in
            item.server == server && item.postID == postID && item.kind != .post && item.state != .failed
        }
    }

    func comments(postID: String) -> [FeedOutboxItem] {
        guard let server else { return [] }
        return outbox.comments(postID: postID, server: server)
    }

    /// Posts with waiting likes and comments already shown.
    func applyPending(to posts: [FeedPost]) -> [FeedPost] {
        guard let server else { return posts }
        return outbox.applyPending(to: posts, server: server)
    }

    // MARK: Queue

    /// Queues a post. `.full` when too many wait or the photo couldn't be written. `id` is the idempotency key a
    /// first try already used; `alreadyTried` makes the next try look on the server first.
    func enqueue(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?, server: String,
                 id: UUID = UUID(), alreadyTried: Bool = false, now: Date = .now) -> FeedOutboxEnqueueResult {
        loadIfNeeded()
        guard !outbox.isFull(for: .post) else { return .full }
        var file: String?
        if let jpeg {
            guard let name = disk.writePhoto(jpeg, id: id) else { return .full }
            file = name
            photoMemo[id] = jpeg
        }
        var item = FeedOutboxItem(id: id, server: server, caption: caption, flight: flight, photoFile: file,
                                  pixelWidth: pixelWidth, pixelHeight: pixelHeight, createdAt: now)
        if alreadyTried { item.attempts = 1 }
        let result = outbox.enqueue(item)
        if result != .added {
            disk.removePhoto(of: item)
            photoMemo[id] = nil
        }
        save()
        return result
    }

    /// Queues a like or an unlike. `likedBefore` is how the post was before this tap.
    func enqueueLike(postID: String, liked: Bool, likedBefore: Bool, server: String) -> FeedOutboxEnqueueResult {
        loadIfNeeded()
        let result = outbox.enqueue(.like(server: server, postID: postID, liked: liked, likedBefore: likedBefore))
        save()
        return result
    }

    /// Queues a comment (already cleaned), as `enqueue(caption:...)` does a post.
    func enqueueComment(_ text: String, postID: String, server: String, id: UUID = UUID(), alreadyTried: Bool = false) -> FeedOutboxEnqueueResult {
        loadIfNeeded()
        var item = FeedOutboxItem.comment(id: id, server: server, postID: postID, text: text)
        if alreadyTried { item.attempts = 1 }
        let result = outbox.enqueue(item)
        save()
        return result
    }

    func cancel(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), item.state != .sending else { return }
        if let gone = outbox.remove(id) { disk.removePhoto(of: gone) }
        photoMemo[id] = nil
        save()
    }

    func retry(_ id: UUID) {
        outbox.retry(id)
        save()
        Task { await drain() }
    }

    func clearAll() {
        _ = outbox.removeAll()
        disk.clearAll()
        photoMemo = [:]
        save()
    }

    func photo(for item: FeedOutboxItem) -> Data? {
        if let d = photoMemo[item.id] { return d }
        guard let name = item.photoFile, let d = disk.readPhoto(name) else { return nil }
        photoMemo[item.id] = d
        return d
    }

    // MARK: Sending

    /// Retry-After times still running, per kind.
    private func holds(now: Date) -> [FeedOutboxItem.Kind: Date] {
        var out: [FeedOutboxItem.Kind: Date] = [:]
        for kind in FeedOutboxItem.Kind.allCases {
            if let until = FeedRateLimitClock.shared.retryAt(FeedOutboxItem.bucket(for: kind), now: now) { out[kind] = until }
        }
        return out
    }

    /// Sends waiting items one at a time until none may go now. Safe to call often.
    func drain() async {
        guard !draining, let service, let server else { return }
        draining = true
        defer {
            draining = false
            scheduleWake(now: Date())
        }
        while let item = outbox.nextReady(server: server, now: Date(), holds: holds(now: Date())) {
            guard FeedConnectivity.shared.isOnline else { return }
            outbox.markSending(item.id)
            save()
            do {
                let event = try await send(item, with: service)
                outbox.remove(item.id)
                disk.removePhoto(of: item)
                photoMemo[item.id] = nil
                save()
                onEvent?(event)
            } catch {
                let retryAt = FeedRateLimitClock.shared.retryAt(item.bucket) ?? FeedRateLimitClock.shared.retryAt()
                let failure = FeedFailure.classify(error, retryAt: retryAt, deviceOnline: FeedConnectivity.shared.isOnline)
                outbox.markFailed(item.id, failure: failure, now: Date(), jitter: Double.random(in: 0.5...1))
                settleFailure(of: item.id, failure: failure)
                save()
                if failure.isOffline { return }
            }
        }
    }

    /// After a failed try: a like that can't go is taken out and the screen put back; a post or comment that stopped
    /// stays (with Try again) and the screen is told.
    private func settleFailure(of id: UUID, failure: FeedFailure) {
        guard let item = outbox.items.first(where: { $0.id == id }), item.state == .failed else { return }
        if item.kind == .like {
            outbox.remove(id)
            onEvent?(.likeDropped(postID: item.postID ?? "", liked: item.liked ?? false,
                                  likedBefore: item.likedBefore ?? false, failure: failure))
        } else {
            onEvent?(.stopped(item.kind, postID: item.postID, failure: failure))
        }
    }

    private func send(_ item: FeedOutboxItem, with service: FlightFeedService) async throws -> FeedOutboxEvent {
        switch item.kind {
        case .post:
            let post = try await sendPost(item, with: service)
            return .posted(post, jpeg: photo(for: item))
        case .like:
            guard let postID = item.postID, let liked = item.liked else { throw FlightFeedError.notFound }
            let result = try await service.setLiked(liked, postID: postID)
            return .liked(postID: postID, result: result)
        case .comment:
            guard let postID = item.postID else { throw FlightFeedError.notFound }
            let comment = try await sendComment(item, postID: postID, with: service)
            return .commented(postID: postID, comment: comment)
        }
    }

    private func sendPost(_ item: FeedOutboxItem, with service: FlightFeedService) async throws -> FeedPost {
        // A try whose answer was lost may have gone through: look before posting twice.
        if item.attempts > 0, let page = try? await service.posts(scope: .mine, routes: [], before: nil),
           let done = FeedOutbox.alreadyPosted(item, in: page.posts) {
            return done
        }
        var jpeg: Data?
        if let name = item.photoFile {
            guard let d = disk.readPhoto(name) else { throw FlightFeedError.photoUnreadable }
            jpeg = d
        }
        if let keyed = service as? FlightFeedIdempotentWrites {
            return try await keyed.createPost(caption: item.caption, jpeg: jpeg, pixelWidth: item.pixelWidth,
                                              pixelHeight: item.pixelHeight, flight: item.flight, idempotencyKey: item.idempotencyKey)
        }
        return try await service.createPost(caption: item.caption, jpeg: jpeg, pixelWidth: item.pixelWidth,
                                            pixelHeight: item.pixelHeight, flight: item.flight)
    }

    private func sendComment(_ item: FeedOutboxItem, postID: String, with service: FlightFeedService) async throws -> FeedComment {
        let text = item.text ?? ""
        if item.attempts > 0, let list = try? await service.comments(postID: postID),
           let done = FeedOutbox.alreadyCommented(item, in: list) {
            return done
        }
        if let keyed = service as? FlightFeedIdempotentWrites {
            return try await keyed.addComment(text, postID: postID, idempotencyKey: item.idempotencyKey)
        }
        return try await service.addComment(text, postID: postID)
    }

    /// Wakes up for the next item that has to wait a little (back-off or Retry-After).
    private func scheduleWake(now: Date) {
        wakeTask?.cancel()
        guard let server, let wake = outbox.nextWake(server: server, now: now, holds: holds(now: now)) else { return }
        let seconds = max(1, wake.timeIntervalSince(now))
        wakeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.drain()
        }
    }

    /// Sends as soon as the device is back online.
    private func watchConnection() {
        guard watching == nil else { return }
        FeedConnectivity.shared.start()
        watching = FeedConnectivity.shared.$isOnline
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.connectionReturned() }
            }
    }

    private func connectionReturned() async {
        outbox.connectionReturned()
        save()
        await drain()
    }

    private func save() {
        disk.save(outbox)
        publish()
    }

    private func publish() {
        if items != outbox.items { items = outbox.items }
    }
}
