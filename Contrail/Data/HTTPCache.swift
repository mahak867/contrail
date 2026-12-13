import Foundation

// Request hygiene for the free and bring-your-own-key data sources: a small in-memory cache with ETag /
// Last-Modified revalidation, a per-host backoff after 429s and server errors, and coalescing of identical
// requests that are already on the wire. All three are plain values or a tiny actor so they can be unit tested.

/// Bounded in-memory cache of GET responses. Entries stay after they expire (as "stale") so their validators can be
/// sent with the next request, and so a source that is backing off can still answer from the last good copy.
/// Eviction is least recently used, by entry count and by total bytes.
struct ResponseCache {
    struct Entry: Equatable {
        var data: Data
        var expires: Date
        var etag: String?
        var lastModified: String?
        var lastUsed: Date
    }

    let maxEntries: Int
    let maxBytes: Int
    private(set) var entries: [String: Entry] = [:]
    private(set) var totalBytes = 0

    init(maxEntries: Int = 64, maxBytes: Int = 4_000_000) {
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1, maxBytes)
    }

    /// Unexpired data for the key, or nil. Counts as a use for eviction.
    mutating func fresh(_ key: String, now: Date) -> Data? {
        guard var e = entries[key], e.expires > now else { return nil }
        e.lastUsed = now
        entries[key] = e
        return e.data
    }

    /// Whatever is held for the key, expired or not.
    func stale(_ key: String) -> Data? { entries[key]?.data }

    /// The validators of the held copy, for If-None-Match / If-Modified-Since.
    func validators(_ key: String) -> (etag: String?, lastModified: String?)? {
        guard let e = entries[key], e.etag != nil || e.lastModified != nil else { return nil }
        return (e.etag, e.lastModified)
    }

    /// Stores a response. Bodies larger than a quarter of the byte budget are not kept, so one big answer
    /// cannot push everything else out.
    mutating func store(_ key: String, data: Data, ttl: TimeInterval, etag: String? = nil, lastModified: String? = nil, now: Date) {
        guard ttl > 0, data.count <= maxBytes / 4 else { remove(key); return }
        remove(key)
        entries[key] = Entry(data: data, expires: now.addingTimeInterval(ttl), etag: etag, lastModified: lastModified, lastUsed: now)
        totalBytes += data.count
        evict()
    }

    /// The server answered 304 Not Modified: the held copy is good for another `ttl`.
    mutating func revalidated(_ key: String, ttl: TimeInterval, now: Date) -> Data? {
        guard var e = entries[key] else { return nil }
        e.expires = now.addingTimeInterval(max(ttl, 1))
        e.lastUsed = now
        entries[key] = e
        return e.data
    }

    mutating func remove(_ key: String) {
        if let old = entries.removeValue(forKey: key) { totalBytes -= old.data.count }
    }

    private mutating func evict() {
        while entries.count > maxEntries || totalBytes > maxBytes {
            guard let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else { return }
            remove(oldest)
        }
    }
}

/// Exponential backoff per host after rate limits (429) and server errors (5xx): 30 s, 1 min, 2 min ... up to
/// 15 minutes, or the server's own Retry-After when it sends one. Any success clears it.
struct HostBackoff {
    static let base: TimeInterval = 30
    static let cap: TimeInterval = 15 * 60

    private(set) var failures: [String: Int] = [:]
    private(set) var until: [String: Date] = [:]
    private(set) var lastStatus: [String: Int] = [:]

    static func delay(afterFailures n: Int) -> TimeInterval {
        guard n > 0 else { return 0 }
        return min(cap, base * pow(2, Double(min(n, 20) - 1)))
    }

    /// Whether a status code should make us back off from the host.
    static func backsOff(status: Int) -> Bool { status == 429 || (500..<600).contains(status) }

    /// Seconds from a Retry-After header: either a number of seconds or an HTTP date.
    static func retryAfter(_ header: String?, now: Date) -> TimeInterval? {
        guard let h = header?.trimmingCharacters(in: .whitespaces), !h.isEmpty else { return nil }
        if let s = TimeInterval(h), s.isFinite, s >= 0 { return s }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let d = f.date(from: h) else { return nil }
        return max(0, d.timeIntervalSince(now))
    }

    func isBlocked(_ host: String, now: Date) -> Bool { (until[host] ?? .distantPast) > now }

    mutating func recordFailure(_ host: String, status: Int, retryAfter: TimeInterval? = nil, now: Date) {
        let n = (failures[host] ?? 0) + 1
        failures[host] = n
        lastStatus[host] = status
        let wait = retryAfter.map { min(Self.cap, max(1, $0)) } ?? Self.delay(afterFailures: n)
        until[host] = now.addingTimeInterval(wait)
    }

    mutating func recordSuccess(_ host: String) {
        failures[host] = nil
        until[host] = nil
        lastStatus[host] = nil
    }
}

/// Runs one request per key at a time: callers asking for the same thing while it is in flight share the answer.
actor RequestCoalescer<Key: Hashable & Sendable, Value: Sendable> {
    private var inFlight: [Key: Task<Value, Error>] = [:]

    /// How many distinct requests are on the wire right now (for tests).
    var pending: Int { inFlight.count }

    func run(_ key: Key, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if let running = inFlight[key] { return try await running.value }
        let task = Task { try await work() }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }
}

/// Shared state behind `HTTP.get`: the cache and the backoff, kept in one actor so concurrent refreshes are safe.
actor HTTPGate {
    private var cache = ResponseCache()
    private var backoff = HostBackoff()

    func fresh(_ key: String, now: Date = .now) -> Data? { cache.fresh(key, now: now) }
    func stale(_ key: String) -> Data? { cache.stale(key) }
    func validators(_ key: String) -> (etag: String?, lastModified: String?)? { cache.validators(key) }
    func revalidated(_ key: String, ttl: TimeInterval, now: Date = .now) -> Data? { cache.revalidated(key, ttl: ttl, now: now) }

    func store(_ key: String, data: Data, ttl: TimeInterval, etag: String?, lastModified: String?, now: Date = .now) {
        cache.store(key, data: data, ttl: ttl, etag: etag, lastModified: lastModified, now: now)
    }

    /// The error to throw instead of sending a request, while the host is backing off.
    func blockedError(_ host: String, now: Date = .now) -> NetError? {
        guard backoff.isBlocked(host, now: now) else { return nil }
        let status = backoff.lastStatus[host] ?? 429
        return status == 429 ? .rateLimited : .http(status, "")
    }

    func failure(_ host: String, status: Int, retryAfter: TimeInterval?, now: Date = .now) {
        backoff.recordFailure(host, status: status, retryAfter: retryAfter, now: now)
    }

    func success(_ host: String) { backoff.recordSuccess(host) }
}
