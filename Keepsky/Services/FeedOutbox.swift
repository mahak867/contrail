import Foundation

// Likes, comments and posts made while offline (or while the server was busy) wait here and go out by themselves
// once the device is back online. The queue is pure (FeedOutbox, unit-tested in FeedOfflineTests); FeedOutboxDisk
// keeps it, with each post's photo, in Application Support so it survives the app being closed; FeedOutboxCenter
// sends it.
//
// Each item has its own id, sent as the Idempotency-Key of its request, and a retry after a lost answer first looks
// on the server for what the last try may have done (alreadyPosted, alreadyCommented), so a retry never posts or
// comments twice. Likes are PUT or DELETE, which are safe to repeat.

struct FeedOutboxItem: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case post, like, comment
    }

    enum State: String, Codable {
        /// Waiting for a connection (or for `nextAttemptAt`).
        case waiting
        /// Being sent now.
        case sending
        /// Won't go as it is (text not allowed, account suspended, too many tries): shown with the reason and a way
        /// to remove it or try again.
        case failed
    }

    var id: UUID
    var kind: Kind
    /// The server the item was made for, so it never goes to another one.
    var server: String

    // A post.
    var caption: String
    var flight: FeedFlightTag?
    /// File name of the photo's JPEG in the outbox folder.
    var photoFile: String?
    var pixelWidth: Int
    var pixelHeight: Int

    // A like or a comment: the post it's on.
    var postID: String?
    /// A like: what to set.
    var liked: Bool?
    /// A like: whether the post was liked before the first tap that's still waiting, so a tap back cancels the item
    /// instead of sending two requests that undo each other.
    var likedBefore: Bool?
    /// A comment: its words, already cleaned.
    var text: String?

    var createdAt: Date
    var attempts: Int
    var state: State
    var failure: String?
    var nextAttemptAt: Date?
    /// The last try failed only for want of a connection, so it may go the moment the connection is back.
    var waitsForConnection: Bool

    /// A post.
    init(id: UUID = UUID(), server: String, caption: String, flight: FeedFlightTag?, photoFile: String?,
         pixelWidth: Int, pixelHeight: Int, createdAt: Date = .now) {
        self.id = id
        self.kind = .post
        self.server = server
        self.caption = caption
        self.flight = flight
        self.photoFile = photoFile
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.postID = nil
        self.liked = nil
        self.likedBefore = nil
        self.text = nil
        self.createdAt = createdAt
        self.attempts = 0
        self.state = .waiting
        self.failure = nil
        self.nextAttemptAt = nil
        self.waitsForConnection = false
    }

    /// A like or an unlike.
    static func like(id: UUID = UUID(), server: String, postID: String, liked: Bool, likedBefore: Bool,
                     createdAt: Date = .now) -> FeedOutboxItem {
        var item = FeedOutboxItem(id: id, server: server, caption: "", flight: nil, photoFile: nil,
                                  pixelWidth: 0, pixelHeight: 0, createdAt: createdAt)
        item.kind = .like
        item.postID = postID
        item.liked = liked
        item.likedBefore = likedBefore
        return item
    }

    /// A comment.
    static func comment(id: UUID = UUID(), server: String, postID: String, text: String, createdAt: Date = .now) -> FeedOutboxItem {
        var item = FeedOutboxItem(id: id, server: server, caption: "", flight: nil, photoFile: nil,
                                  pixelWidth: 0, pixelHeight: 0, createdAt: createdAt)
        item.kind = .comment
        item.postID = postID
        item.text = text
        return item
    }

    /// Sent with the item's requests, so a server that keeps these answers a repeat with the first result.
    var idempotencyKey: String { Self.idempotencyKey(for: id) }

    static func idempotencyKey(for id: UUID) -> String { id.uuidString.lowercased() }

    /// The rate limit the item's request counts against.
    var bucket: FeedRateLimitClock.Bucket { Self.bucket(for: kind) }

    static func bucket(for kind: Kind) -> FeedRateLimitClock.Bucket {
        switch kind {
        case .post: return .post
        case .like: return .like
        case .comment: return .comment
        }
    }
}

/// What happened to an item handed to `FeedOutbox.enqueue`.
enum FeedOutboxEnqueueResult: Equatable {
    /// Added at the end.
    case added
    /// A like that replaced an earlier waiting like on the same post.
    case replaced
    /// A like that undid the waiting one: nothing is left to send.
    case cancelledOut
    /// The same item, or the same words a moment ago (a double tap): not added again.
    case duplicate
    /// Too many items are waiting.
    case full

    /// The item (or the wish it carries) is now in the queue, or needs nothing sent.
    var isKept: Bool { self != .full }
}

/// The queue's rules.
struct FeedOutbox: Equatable {
    /// Waiting posts: the server takes 10 posts an hour anyway.
    static let maxPosts = 10
    /// Waiting items of all kinds.
    static let maxItems = 60
    /// After this many tries that failed for an unknown reason an item stops retrying by itself and asks.
    static let maxAttempts = 8
    /// First wait after a failed try, doubling each time.
    static let baseDelay: TimeInterval = 5
    /// Longest wait between tries.
    static let maxDelay: TimeInterval = 600
    /// The same post or comment again within this many seconds is a double tap, not a second one.
    static let duplicateWindow: TimeInterval = 10

    private(set) var items: [FeedOutboxItem]

    init(items: [FeedOutboxItem] = []) {
        self.items = items
    }

    var isEmpty: Bool { items.isEmpty }
    var isFull: Bool { items.count >= Self.maxItems }

    func isFull(for kind: FeedOutboxItem.Kind) -> Bool {
        if isFull { return true }
        guard kind == .post else { return false }
        return items.filter { $0.kind == .post }.count >= Self.maxPosts
    }

    // MARK: Back-off

    /// Seconds to wait after the nth failed try: 5 s, 10 s, 20 s ... up to 10 minutes. `jitter` (0.5 to 1) scales
    /// it down at random, so thousands of phones that come back online together don't all ask at the same moment.
    static func backoff(afterAttempts n: Int, jitter: Double = 1) -> TimeInterval {
        guard n > 0 else { return 0 }
        let full = min(maxDelay, baseDelay * pow(2, Double(min(n, 16) - 1)))
        let j = min(1, max(0.5, jitter))
        return max(1, full * j)
    }

    /// When to try again after a failure: never before the server's Retry-After, otherwise the back-off. Nil when
    /// the item shouldn't be tried again by itself.
    static func nextAttempt(after failure: FeedFailure, attempts: Int, now: Date, jitter: Double = 1) -> Date? {
        switch failure {
        case .offline:
            // Not the item's fault: it waits for the connection, with a short pause so a flaky network doesn't spin.
            return now.addingTimeInterval(backoff(afterAttempts: min(attempts, 2), jitter: jitter))
        case .rateLimited(let until):
            return max(until, now.addingTimeInterval(1))
        case .timedOut, .serverDown, .failed:
            return now.addingTimeInterval(backoff(afterAttempts: attempts, jitter: jitter))
        case .permanent:
            return nil
        }
    }

    // MARK: Adding and removing

    /// Adds an item at the end, merging likes on the same post and dropping double taps.
    @discardableResult
    mutating func enqueue(_ item: FeedOutboxItem) -> FeedOutboxEnqueueResult {
        if items.contains(where: { $0.id == item.id }) { return .duplicate }
        switch item.kind {
        case .like:
            return enqueueLike(item)
        case .comment, .post:
            if items.contains(where: { Self.isDuplicate($0, of: item) }) { return .duplicate }
            guard !isFull(for: item.kind) else { return .full }
            items.append(item)
            return .added
        }
    }

    /// A tap on a post with a like still waiting replaces it (only the last wish matters), and a tap back to how the
    /// post was before cancels it. A like already being sent stays; the new one goes after it.
    private mutating func enqueueLike(_ item: FeedOutboxItem) -> FeedOutboxEnqueueResult {
        var new = item
        let match: (FeedOutboxItem) -> Bool = { other in
            other.kind == .like && other.server == item.server && other.postID == item.postID && other.state != .sending
        }
        if let i = items.lastIndex(where: match) {
            let old = items.remove(at: i)
            new.likedBefore = old.likedBefore
            if new.liked == new.likedBefore { return .cancelledOut }
            items.append(new)
            return .replaced
        }
        guard !isFull else { return .full }
        items.append(new)
        return .added
    }

    /// The same post or comment queued a moment ago (a double tap on Post or Send).
    static func isDuplicate(_ a: FeedOutboxItem, of b: FeedOutboxItem) -> Bool {
        guard a.kind == b.kind, a.server == b.server, a.state != .failed,
              abs(a.createdAt.timeIntervalSince(b.createdAt)) < duplicateWindow else { return false }
        switch a.kind {
        case .comment:
            return a.postID == b.postID && a.text == b.text
        case .post:
            return a.caption == b.caption && a.flight == b.flight && (a.photoFile == nil) == (b.photoFile == nil)
        case .like:
            return false
        }
    }

    /// Takes an item out (cancel, or sent). Returns it so its photo file can be removed.
    @discardableResult
    mutating func remove(_ id: UUID) -> FeedOutboxItem? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: i)
    }

    // MARK: Order

    /// The next item to send for this server now, or nil. One at a time. Each kind keeps its own order (posts go
    /// up in the order they were written, comments too), and an item told to wait holds back the ones of its kind
    /// after it (they'd only be refused too) but not the other kinds, which the server limits separately. Among the
    /// kinds that may go, the oldest item goes first. `holds` are Retry-After times per kind still running.
    func nextReady(server: String, now: Date, holds: [FeedOutboxItem.Kind: Date] = [:]) -> FeedOutboxItem? {
        guard !items.contains(where: { $0.state == .sending }) else { return nil }
        var bestIndex: Int?
        for kind in FeedOutboxItem.Kind.allCases {
            guard let i = items.firstIndex(where: { $0.server == server && $0.kind == kind && $0.state == .waiting }) else { continue }
            if let hold = holds[kind], hold > now { continue }
            guard (items[i].nextAttemptAt ?? .distantPast) <= now else { continue }
            if let b = bestIndex, b < i { continue }
            bestIndex = i
        }
        guard let b = bestIndex else { return nil }
        return items[b]
    }

    /// When the next item that has to wait may be tried, if one has to.
    func nextWake(server: String, now: Date, holds: [FeedOutboxItem.Kind: Date] = [:]) -> Date? {
        var wake: Date?
        for kind in FeedOutboxItem.Kind.allCases {
            guard let head = items.first(where: { $0.server == server && $0.kind == kind && $0.state == .waiting }) else { continue }
            var at = head.nextAttemptAt ?? .distantPast
            if let hold = holds[kind], hold > at { at = hold }
            guard at > now else { continue }
            if let w = wake, w <= at { continue }
            wake = at
        }
        return wake
    }

    // MARK: Sending

    mutating func markSending(_ id: UUID) {
        update(id) { $0.state = .sending }
    }

    /// A try that didn't work: wait and try again, or stop and say why.
    mutating func markFailed(_ id: UUID, failure: FeedFailure, now: Date, jitter: Double = 1) {
        update(id) { item in
            item.attempts += 1
            let stops: Bool
            switch failure {
            case .offline, .rateLimited: stops = false
            case .timedOut, .serverDown, .failed: stops = item.attempts >= Self.maxAttempts
            case .permanent: stops = true
            }
            item.waitsForConnection = failure.isOffline
            if stops {
                item.state = .failed
                item.failure = failure.message(now: now)
                item.nextAttemptAt = nil
            } else {
                item.state = .waiting
                item.failure = nil
                item.nextAttemptAt = Self.nextAttempt(after: failure, attempts: item.attempts, now: now, jitter: jitter)
            }
        }
    }

    /// The person tapped Try again on a stopped item.
    mutating func retry(_ id: UUID) {
        update(id) { item in
            item.state = .waiting
            item.failure = nil
            // Keep the count above zero: a try whose answer was lost may have gone through, so look first.
            item.attempts = min(item.attempts, 1)
            item.nextAttemptAt = nil
            item.waitsForConnection = false
        }
    }

    /// The connection came back: items that were only waiting for it may go at once (not those told to wait by the
    /// server, or backing off from errors).
    mutating func connectionReturned() {
        for i in items.indices where items[i].state == .waiting && items[i].waitsForConnection {
            items[i].nextAttemptAt = nil
        }
    }

    /// After a launch: an item that was being sent when the app closed waits again, and counts as tried once (so
    /// the next try looks for it on the server first).
    mutating func recoverAfterLaunch() {
        for i in items.indices where items[i].state == .sending {
            items[i].state = .waiting
            items[i].attempts = max(1, items[i].attempts)
        }
    }

    /// Takes out items made for another server. Returns them so their photos can be removed.
    mutating func dropOtherServers(keeping server: String) -> [FeedOutboxItem] {
        let gone = items.filter { $0.server != server }
        items.removeAll { $0.server != server }
        return gone
    }

    mutating func removeAll() -> [FeedOutboxItem] {
        let all = items
        items = []
        return all
    }

    private mutating func update(_ id: UUID, _ change: (inout FeedOutboxItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    // MARK: What's waiting, for the screens

    /// The like still to send on a post (the last one, if one is being sent and another waits after it).
    func pendingLike(postID: String, server: String) -> FeedOutboxItem? {
        items.last(where: { $0.kind == .like && $0.server == server && $0.postID == postID && $0.state != .failed })
    }

    /// Comments waiting (or stopped) on a post, oldest first.
    func comments(postID: String, server: String) -> [FeedOutboxItem] {
        items.filter { $0.kind == .comment && $0.server == server && $0.postID == postID }
    }

    /// Posts as the person should see them: a post with a like still waiting already shows as liked (or unliked).
    /// Safe to apply more than once. Waiting comments aren't counted until they're up; the post's "Waiting to send"
    /// mark says they're coming.
    func applyPending(to posts: [FeedPost], server: String) -> [FeedPost] {
        guard items.contains(where: { $0.server == server && $0.kind == .like }) else { return posts }
        return posts.map { post in applyPending(to: post, server: server) }
    }

    func applyPending(to post: FeedPost, server: String) -> FeedPost {
        guard let like = pendingLike(postID: post.id, server: server), let want = like.liked, want != post.likedByMe else { return post }
        var p = post
        p.likedByMe = want
        p.likes = max(0, p.likes + (want ? 1 : -1))
        return p
    }

    // MARK: Not twice

    /// A post already on the server that matches a queued one: a try whose answer was lost on a bad network may have
    /// gone through, so before sending again the outbox looks for it among your newest posts and doesn't post twice.
    static func alreadyPosted(_ item: FeedOutboxItem, in mine: [FeedPost]) -> FeedPost? {
        let caption = FeedRules.cleanCaption(item.caption) ?? item.caption
        // Server and device clocks differ a little; anything from a few minutes before the post was queued counts.
        let earliest = (item.createdAt.timeIntervalSince1970 - 600) * 1000
        return mine.first(where: { p in
            p.mine && p.createdAt >= earliest && p.caption == caption
                && p.flight?.number == item.flight?.number && p.flight?.date == item.flight?.date
                && (p.photo != nil) == (item.photoFile != nil)
        })
    }

    /// The same for a comment: your comment with the same words on the same post, made since it was queued.
    static func alreadyCommented(_ item: FeedOutboxItem, in comments: [FeedComment]) -> FeedComment? {
        guard let text = item.text else { return nil }
        let earliest = (item.createdAt.timeIntervalSince1970 - 600) * 1000
        return comments.last(where: { c in c.mine && c.createdAt >= earliest && c.text == text })
    }
}

/// Keeps the outbox on disk: queue.json and one JPEG per post with a photo.
struct FeedOutboxDisk {
    let directory: URL

    static func standard() -> FeedOutboxDisk {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FeedOutboxDisk(directory: support.appendingPathComponent("FeedOutbox", isDirectory: true))
    }

    private var queueURL: URL { directory.appendingPathComponent("queue.json") }

    /// Cheap check for launch: no file, nothing to do.
    var hasQueue: Bool { FileManager.default.fileExists(atPath: queueURL.path) }

    func load() -> FeedOutbox {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        guard let data = try? Data(contentsOf: queueURL),
              let items = try? d.decode([FeedOutboxItem].self, from: data) else { return FeedOutbox() }
        // A post whose photo went missing can't be sent as it was meant.
        let usable = items.filter { item in
            guard let f = item.photoFile else { return true }
            return FileManager.default.fileExists(atPath: directory.appendingPathComponent(f).path)
        }
        return FeedOutbox(items: Array(usable.prefix(FeedOutbox.maxItems)))
    }

    func save(_ outbox: FeedOutbox) {
        let fm = FileManager.default
        if outbox.isEmpty {
            try? fm.removeItem(at: queueURL)
            return
        }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? e.encode(outbox.items) else { return }
        prepareDirectory()
        try? data.write(to: queueURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Writes a post's photo and returns its file name.
    func writePhoto(_ jpeg: Data, id: UUID) -> String? {
        prepareDirectory()
        let name = "\(id.uuidString).jpg"
        do {
            try jpeg.write(to: directory.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return name
        } catch {
            return nil
        }
    }

    func readPhoto(_ name: String) -> Data? {
        guard !name.contains("/") else { return nil }
        return try? Data(contentsOf: directory.appendingPathComponent(name))
    }

    func removePhoto(of item: FeedOutboxItem) {
        guard let name = item.photoFile, !name.contains("/") else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }

    func clearAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func prepareDirectory() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: directory.path) else { return }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Queued items are short-lived; they needn't go into backups.
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
