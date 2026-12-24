import Foundation

// How the flight feed behaves on a bad network: what went wrong and what the person can do about it, Retry-After,
// merging pages without duplicates, and likes that show at once and settle on the server's answer. Everything here
// is pure and unit-tested in FeedOfflineTests; FlightFeedStore and FeedOutboxCenter put it together.

// MARK: - Failures

/// Why a feed request didn't work, sorted by what the person can do about it.
enum FeedFailure: Error, Equatable {
    /// No connection (or the server didn't answer at all). Cached posts stay on screen; queued items wait.
    case offline
    /// The server didn't answer in time. It may still have done what was asked, so a retry checks first.
    case timedOut
    /// The server said 429. Asking again before `until` only costs another refusal.
    case rateLimited(until: Date)
    /// The server answered 5xx: it's having trouble, and trying again a little later usually works.
    case serverDown
    /// Something else that may work on a second try (an answer that couldn't be read).
    case failed(String)
    /// Won't work however often it's tried (text not allowed, suspended, too large).
    case permanent(String)

    /// `deviceOnline` is FeedConnectivity's reading. A connection error only counts as offline when the device
    /// itself has no network: with the network up, a server that can't be reached (wrong address, DNS or TLS
    /// trouble) is an ordinary failure, so the outbox backs off and stops after its tries instead of waiting for a
    /// connection that is already there. Left out, a connection error counts as offline, which suits a screen
    /// that only decides whether to show saved posts.
    static func classify(_ error: Error, now: Date = .now, retryAt: Date? = nil, deviceOnline: Bool = false) -> FeedFailure {
        let unreachable: FeedFailure = deviceOnline ? .failed(BackendError.unreachable.localizedDescription) : .offline
        if let e = error as? BackendError {
            switch e {
            case .unreachable: return unreachable
            case .http(let code, _) where code == 429: return .rateLimited(until: retryAt ?? now.addingTimeInterval(FeedRetryAfter.fallback))
            case .http(let code, _) where code >= 500: return .serverDown
            default: return .failed(e.localizedDescription)
            }
        }
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return .timedOut
            // The device's own network is down or the send was cut off: always wait for a connection.
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cancelled, .internationalRoamingOff: return .offline
            default: return unreachable
            }
        }
        if let e = error as? FlightFeedError {
            switch e {
            case .rateLimited: return .rateLimited(until: retryAt ?? now.addingTimeInterval(FeedRetryAfter.fallback))
            case .server(let message): return .failed(message)
            default: return .permanent(e.localizedDescription)
            }
        }
        return .failed(error.localizedDescription)
    }

    /// Worth trying again later without the person changing anything.
    var isRetryable: Bool {
        switch self {
        case .offline, .timedOut, .rateLimited, .serverDown, .failed: return true
        case .permanent: return false
        }
    }

    /// A write that failed this way is kept in the outbox and sent later, instead of being put back with an error:
    /// nothing is wrong with it, the network or the server just isn't ready.
    var queuesForLater: Bool {
        switch self {
        case .offline, .timedOut, .rateLimited, .serverDown: return true
        case .failed, .permanent: return false
        }
    }

    var isOffline: Bool { self == .offline }

    var isRateLimited: Bool {
        if case .rateLimited = self { return true }
        return false
    }

    /// One plain line for a toast, a footer or a stopped outbox item.
    func message(now: Date = .now) -> String {
        switch self {
        case .offline: return String(localized: "You're offline.")
        case .timedOut: return String(localized: "The server took too long to answer. Check your connection and try again.")
        case .rateLimited(let until): return FeedRetryAfter.label(until: until, now: now)
        case .serverDown: return String(localized: "The feed's server is having trouble. Try again in a few minutes.")
        case .failed(let m), .permanent(let m): return m
        }
    }
}

// MARK: - Retry-After

enum FeedRetryAfter {
    /// When a 429 comes without a usable Retry-After.
    static let fallback: TimeInterval = 60
    /// Never wait longer than this on the server's word (a wrong header shouldn't lock the feed for a day).
    static let cap: TimeInterval = 3600

    /// Seconds to wait, from a Retry-After header (seconds or an HTTP date), kept between 1 second and an hour.
    static func seconds(header: String?, now: Date = .now) -> TimeInterval {
        guard let s = HostBackoff.retryAfter(header, now: now) else { return fallback }
        return min(cap, max(1, s))
    }

    /// Whole minutes left, rounded up, at least 1.
    static func minutesLeft(until: Date, now: Date = .now) -> Int {
        let s = until.timeIntervalSince(now)
        guard s > 0 else { return 1 }
        return max(1, Int((s / 60).rounded(.up)))
    }

    /// "Try again in 3 min".
    static func label(until: Date, now: Date = .now) -> String {
        let n = minutesLeft(until: until, now: now)
        return String(localized: "Try again in \(n) min")
    }
}

/// The Retry-After times the feed's server sent, per kind of request (the server limits posting, liking,
/// commenting and following separately), so the store can say how long to wait and stop asking before then.
/// Written from the client's send (any thread), read on the main actor.
final class FeedRateLimitClock: @unchecked Sendable {
    static let shared = FeedRateLimitClock()

    enum Bucket: String {
        case read, post, like, comment, follow, report, account, other
    }

    private let lock = NSLock()
    private var until: [Bucket: Date] = [:]
    private var latest: Date?

    /// Which limit a request counts against, from its method and path.
    static func bucket(method: String, path: String) -> Bucket {
        let m = method.uppercased()
        if m == "GET" { return .read }
        if path.hasSuffix("/like") { return .like }
        if path.hasSuffix("/comments") || path.contains("/v1/social/comments/") { return .comment }
        if path.contains("/v1/social/follows") || path.contains("/v1/social/blocks") { return .follow }
        if path.contains("/v1/social/reports") { return .report }
        if path.hasSuffix("/v1/social/me") { return .account }
        if path.hasSuffix("/v1/social/posts") || path.contains("/v1/social/uploads") { return .post }
        return .other
    }

    /// Records a 429's Retry-After for the request that got it.
    func record(header: String?, request: URLRequest?, now: Date = .now) {
        let b = Self.bucket(method: request?.httpMethod ?? "GET", path: request?.url?.path ?? "")
        record(header: header, bucket: b, now: now)
    }

    func record(header: String?, bucket: Bucket, now: Date = .now) {
        let next = now.addingTimeInterval(FeedRetryAfter.seconds(header: header, now: now))
        lock.lock()
        until[bucket] = next
        latest = next
        lock.unlock()
    }

    /// When asking again makes sense for this kind of request (nil: the last 429 of any kind), or nil when there's
    /// no wait.
    func retryAt(_ bucket: Bucket? = nil, now: Date = .now) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        let t: Date?
        if let bucket { t = until[bucket] } else { t = latest }
        guard let t, t > now else { return nil }
        return t
    }

    func clear() {
        lock.lock()
        until = [:]
        latest = nil
        lock.unlock()
    }
}

// MARK: - Paging

enum FeedPaging {
    /// Start loading the next page when a post this close to the end appears.
    static let prefetchThreshold = 5
    /// How long a post you made stays on top of For You.
    static let keepOwnFor: TimeInterval = 3600

    /// For You leaves out your own posts, so one you just made would vanish on the next refresh. Your posts from the
    /// last hour stay on top of it instead, newest first and each once.
    static func keepingOwn(_ own: [FeedPost], on posts: [FeedPost], now: Date = .now, keep: TimeInterval = keepOwnFor) -> [FeedPost] {
        let cutoff = now.addingTimeInterval(-keep)
        let recent = unique(own.filter { $0.created >= cutoff }.sorted { $0.createdAt > $1.createdAt })
        guard !recent.isEmpty else { return posts }
        let ids = Set(recent.map(\.id))
        return recent + posts.filter { !ids.contains($0.id) }
    }

    /// Each post once, the first copy kept (a post moves to the next page when newer ones arrive in between).
    static func unique(_ posts: [FeedPost]) -> [FeedPost] {
        var seen = Set<String>()
        return posts.filter { seen.insert($0.id).inserted }
    }

    /// The next page after the posts on show, without any already there.
    static func appending(_ incoming: [FeedPost], to existing: [FeedPost]) -> [FeedPost] {
        let known = Set(existing.map(\.id))
        return existing + unique(incoming).filter { !known.contains($0.id) }
    }

    /// A refreshed first page laid over the posts on show. When the fresh page reaches posts already on show, those
    /// below it stay (with the old cursor), so pull to refresh doesn't throw away what was scrolled through or move
    /// the list. When it doesn't reach them (many new posts, or a gap), the fresh page replaces them.
    static func refreshed(fresh: FeedPage, existing: [FeedPost], existingNext: String?) -> (posts: [FeedPost], next: String?) {
        let top = unique(fresh.posts)
        guard let last = top.last else { return ([], nil) }
        // The fresh page is everything there is.
        guard fresh.next != nil else { return (top, nil) }
        guard let k = existing.firstIndex(where: { $0.id == last.id }) else { return (top, fresh.next) }
        let inTop = Set(top.map(\.id))
        let tail = existing[(k + 1)...].filter { !inTop.contains($0.id) }
        return (top + tail, tail.isEmpty ? fresh.next : existingNext)
    }

    /// How many posts at the top of a refreshed page weren't on show before (for the "New posts" pill).
    static func newOnTop(fresh: [FeedPost], existing: [FeedPost]) -> Int {
        guard !existing.isEmpty else { return 0 }
        let known = Set(existing.map(\.id))
        var n = 0
        for p in fresh {
            if known.contains(p.id) { break }
            n += 1
        }
        return n
    }

    /// True when the post that just appeared is within `threshold` of the end, so the next page should load now.
    static func shouldPrefetch(appearedID: String, in posts: [FeedPost], threshold: Int = prefetchThreshold) -> Bool {
        guard let i = posts.lastIndex(where: { $0.id == appearedID }) else { return false }
        return i >= posts.count - max(1, threshold)
    }

    /// The server's keyset cursor ("<created ms>_<id>") that continues after this post. Nil for a post whose id
    /// didn't come from the server.
    static func cursor(after post: FeedPost) -> String? {
        guard FeedRules.isValidID(post.id), post.createdAt >= 0, post.createdAt < 1e15 else { return nil }
        return "\(Int64(post.createdAt))_\(post.id)"
    }
}

// MARK: - Screen state

/// What a feed-like screen (feed, comments, a profile's posts, activity) shows in place of its content.
enum FeedScreenState: Equatable {
    case content
    case loading
    case empty
    case failed(FeedFailure)

    /// Content wins whenever there is some (cached posts stay on show through any failure); a retry in flight shows
    /// the placeholders again; nothing loaded yet is loading, not empty.
    static func resolve(hasContent: Bool, isLoading: Bool, hasLoaded: Bool, failure: FeedFailure?) -> FeedScreenState {
        if hasContent { return .content }
        if isLoading { return .loading }
        if let failure { return .failed(failure) }
        return hasLoaded ? .empty : .loading
    }
}

/// "Updated 5 min ago" under the scopes, for posts that may be out of date.
enum FeedFreshness {
    /// Fresher than this, the line stays hidden while online.
    static let quietFor: TimeInterval = 60

    /// In full words ("Updated 5 minutes ago"), unlike the compact post times: it is a sentence, not a stamp.
    static func label(updated: Date, now: Date = .now) -> String {
        if now.timeIntervalSince(updated) < 60 { return String(localized: "Updated just now") }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return String(localized: "Updated \(f.localizedString(for: updated, relativeTo: now))")
    }

    static func showsLine(updated: Date?, now: Date = .now, failure: FeedFailure?, isOnline: Bool) -> Bool {
        guard let updated else { return false }
        return failure != nil || !isOnline || now.timeIntervalSince(updated) >= quietFor
    }
}

// MARK: - Optimistic likes

/// Likes show at once and settle on the server's answer. Taps while a request is in flight only change what the
/// person wants; when the request comes back, one more is sent if the wish changed. A failure puts back the last
/// state the server confirmed.
struct FeedOptimisticLikes {
    struct State: Equatable {
        var liked: Bool
        var likes: Int
    }

    /// The server's last word per post (or what was on screen before the first tap).
    private(set) var confirmed: [String: State] = [:]
    private(set) var desired: [String: Bool] = [:]
    private(set) var inFlight: Set<String> = []

    /// A tap: returns what to show now.
    mutating func tap(postID: String, current: State) -> State {
        if confirmed[postID] == nil { confirmed[postID] = current }
        let want = !current.liked
        desired[postID] = want
        return State(liked: want, likes: max(0, current.likes + (want ? 1 : -1)))
    }

    /// The value to send now, or nil when a request is already out or nothing differs from the server.
    mutating func nextRequest(postID: String) -> Bool? {
        guard !inFlight.contains(postID), let want = desired[postID] else { return nil }
        if let c = confirmed[postID], c.liked == want {
            finish(postID)
            return nil
        }
        inFlight.insert(postID)
        return want
    }

    /// The server's answer. Returns the state to show when done, or nil when another request should follow.
    mutating func succeeded(postID: String, result: State) -> State? {
        inFlight.remove(postID)
        confirmed[postID] = result
        if let want = desired[postID], want != result.liked { return nil }
        finish(postID)
        return result
    }

    /// True while a request for this post is out (a tap then only changes what's wanted).
    func isBusy(_ postID: String) -> Bool { inFlight.contains(postID) }

    /// What the person last asked for on this post, while a request is being settled.
    func wanted(_ postID: String) -> Bool? { desired[postID] }

    /// The request failed: returns the state to put back.
    mutating func failed(postID: String) -> State? {
        inFlight.remove(postID)
        let back = confirmed[postID]
        finish(postID)
        return back
    }

    private mutating func finish(_ postID: String) {
        confirmed[postID] = nil
        desired[postID] = nil
    }
}

// MARK: - Toasts

/// A short message at the bottom of a feed screen: an action that didn't go through, or a post that was queued.
struct FeedToast: Identifiable, Equatable {
    enum Style: Equatable { case info, warning }

    let id = UUID()
    var message: String
    var symbol: String
    var style: Style

    static func failure(_ f: FeedFailure) -> FeedToast {
        switch f {
        case .offline: return FeedToast(message: String(localized: "You're offline, so that didn't go through. Try again when you're connected."), symbol: "wifi.slash", style: .warning)
        case .timedOut: return FeedToast(message: f.message(), symbol: "clock.badge.exclamationmark", style: .warning)
        case .rateLimited(let until): return FeedToast(message: FeedRetryAfter.label(until: until), symbol: "hourglass", style: .warning)
        case .serverDown: return FeedToast(message: f.message(), symbol: "exclamationmark.icloud", style: .warning)
        case .failed(let m), .permanent(let m): return FeedToast(message: m, symbol: "exclamationmark.triangle", style: .warning)
        }
    }

    /// Something was saved to send later.
    static func queued(_ message: String) -> FeedToast {
        FeedToast(message: message, symbol: "tray.and.arrow.up", style: .info)
    }

    /// A report went in.
    static func reported(_ message: String) -> FeedToast {
        FeedToast(message: message, symbol: "checkmark.circle", style: .info)
    }
}
