import Foundation
import CryptoKit

// The last posts each feed scope showed, kept on this device so the feed opens at once (and works offline) while
// a fresh page loads behind it. Small on purpose: at most `maxPosts` posts per scope and `maxFiles` scopes, in the
// Caches folder, so the system can clear it when space is short. Posts are public; nothing private is kept.

struct FeedCacheEntry: Codable, Equatable {
    static let currentVersion = 1

    var version: Int
    var savedAt: Date
    var posts: [FeedPost]
    var next: String?
}

struct FeedDiskCache {
    /// Posts kept per scope: about three pages, enough to scroll a little offline.
    static let maxPosts = 60
    /// Scopes (and route sets) kept at once; the oldest go first.
    static let maxFiles = 8
    /// Entries older than this aren't shown: a week-old feed is more confusing than a spinner.
    static let maxAge: TimeInterval = 7 * 86400
    /// A file over this is not written (a page of very long captions); the feed then just loads as before.
    static let maxBytes = 400_000

    let directory: URL

    /// The app's cache folder for the feed.
    static func standard() -> FeedDiskCache {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return FeedDiskCache(directory: caches.appendingPathComponent("FlightFeed", isDirectory: true))
    }

    /// A file name for one server, scope and set of routes. Hashed, so no address or route is spelled out on disk.
    static func key(server: String, scope: FeedScope, routes: [String]) -> String {
        let routePart = scope == .myRoutes ? routes.sorted().joined(separator: ",") : ""
        let raw = "\(server)|\(scope.rawValue)|\(routePart)"
        let hex = Data(SHA256.hash(data: Data(raw.utf8))).hexString
        return String(hex.prefix(32))
    }

    /// What gets written: the newest posts, nothing that only exists on this device, and a cursor that continues
    /// right after the last post kept.
    static func trimmed(posts: [FeedPost], next: String?, savedAt: Date) -> FeedCacheEntry {
        let kept = FeedPaging.unique(posts).filter { p in
            guard let url = p.photo?.url else { return true }
            return !url.hasPrefix("local:")
        }
        let head = Array(kept.prefix(maxPosts))
        var cursor = next
        if head.count < kept.count { cursor = head.last.flatMap { FeedPaging.cursor(after: $0) } }
        return FeedCacheEntry(version: FeedCacheEntry.currentVersion, savedAt: savedAt, posts: head, next: cursor)
    }

    private func url(for key: String) -> URL { directory.appendingPathComponent("\(key).json") }

    @discardableResult
    func save(posts: [FeedPost], next: String?, key: String, now: Date = .now) -> Bool {
        let entry = Self.trimmed(posts: posts, next: next, savedAt: now)
        guard !entry.posts.isEmpty else {
            remove(key: key)
            return false
        }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? e.encode(entry), data.count <= Self.maxBytes else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url(for: key), options: [.atomic])
        } catch {
            return false
        }
        prune()
        return true
    }

    func load(key: String, now: Date = .now) -> FeedCacheEntry? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        guard let data = try? Data(contentsOf: url(for: key)),
              let entry = try? d.decode(FeedCacheEntry.self, from: data),
              entry.version == FeedCacheEntry.currentVersion,
              now.timeIntervalSince(entry.savedAt) < Self.maxAge,
              !entry.posts.isEmpty else { return nil }
        return entry
    }

    func remove(key: String) {
        try? FileManager.default.removeItem(at: url(for: key))
    }

    func clearAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Keeps the `maxFiles` most recently written entries.
    func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let json = files.filter { $0.pathExtension == "json" }
        guard json.count > Self.maxFiles else { return }
        let dated: [(URL, Date)] = json.map { u in
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return (u, d)
        }
        let oldestFirst = dated.sorted { $0.1 < $1.1 }
        for (u, _) in oldestFirst.prefix(json.count - Self.maxFiles) { try? fm.removeItem(at: u) }
    }
}

/// What the feed needs to open offline: whether this server's feed was on last time, and this device's feed account
/// there (its id and display name, nothing else), so a launch without a connection shows the cached posts and lets
/// likes and comments queue instead of asking for a name again.
struct FeedOfflineMemo {
    let defaults: UserDefaults

    static var standard: FeedOfflineMemo { FeedOfflineMemo(defaults: .standard) }

    private static let prefix = "feed.offline."

    private func key(_ what: String, server: String) -> String {
        Self.prefix + what + "." + FeedDiskCache.key(server: server, scope: .everyone, routes: [])
    }

    func feedWasOn(server: String) -> Bool {
        defaults.bool(forKey: key("on", server: server))
    }

    func setFeedOn(_ on: Bool, server: String) {
        defaults.set(on, forKey: key("on", server: server))
    }

    func account(server: String) -> FeedAccount? {
        guard let data = defaults.data(forKey: key("account", server: server)) else { return nil }
        return try? JSONDecoder().decode(FeedAccount.self, from: data)
    }

    func setAccount(_ account: FeedAccount?, server: String) {
        let k = key("account", server: server)
        guard let account, let data = try? JSONEncoder().encode(account) else {
            defaults.removeObject(forKey: k)
            return
        }
        defaults.set(data, forKey: k)
    }
}
