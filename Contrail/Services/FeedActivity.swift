import Foundation

// Flight feed activity: likes, comments, new followers and @mentions on your posts, for the Activity screen and the
// unread badge on the feed's toolbar (backend/src/activity.ts). The server groups the rows ("Ana and 12 others liked
// your post"); this file holds the wire types, the wording, the date sections and the request building. All pure,
// tested in FeedActivityTests.

// MARK: - Wire types

enum FeedActivityKind: String, Codable, Hashable {
    case like, comment, follow, mention
}

struct FeedActivityActor: Codable, Hashable, Identifiable {
    var id: String
    var displayName: String
    /// Whether you follow them, for the Follow back button.
    var following: Bool

    var author: FeedAuthor { FeedAuthor(id: id, displayName: displayName) }
}

struct FeedActivityPost: Codable, Hashable {
    var id: String
    /// The post's photo, small. Nil for a post with words only. In local mode "sample:<n>".
    var thumbURL: String?
}

/// One line on the Activity screen.
struct FeedActivityGroup: Codable, Hashable, Identifiable {
    /// Stable across pages for a post's likes ("like:<post id>"), so two pages join into one line.
    var key: String
    var kind: FeedActivityKind
    /// Newest first, at most three.
    var actors: [FeedActivityActor]
    /// Everyone behind the line (for likes, the post's like count when that is larger).
    var count: Int
    var post: FeedActivityPost?
    /// The comment, or the caption a mention is in, already shortened by the server.
    var text: String?
    /// "comment" or "post", for a mention.
    var mentionIn: String?
    /// Milliseconds since 1970, of the newest row in the line.
    var createdAt: Double
    var unread: Bool
    var newestId: Int
    var oldestId: Int

    var id: String { key }
    var created: Date { Date(timeIntervalSince1970: createdAt / 1000) }
    var leadActor: FeedActivityActor? { actors.first }
}

struct FeedActivityPage: Decodable, Equatable {
    var groups: [FeedActivityGroup]
    var next: String?
    var seenId: Int

    init(groups: [FeedActivityGroup], next: String?, seenId: Int) {
        self.groups = groups
        self.next = next
        self.seenId = seenId
    }

    private enum CodingKeys: String, CodingKey {
        case groups, next, seenId
    }

    /// A line the app can't read (a kind added to the server later) is left out instead of failing the page.
    private struct Lossy: Decodable {
        var value: FeedActivityGroup?
        init(from decoder: Decoder) throws {
            value = try? FeedActivityGroup(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lossy = try c.decode([Lossy].self, forKey: .groups)
        groups = lossy.compactMap { $0.value }
        next = try c.decodeIfPresent(String.self, forKey: .next)
        seenId = try c.decodeIfPresent(Int.self, forKey: .seenId) ?? 0
    }
}

/// The badge: new activity since the last look, capped by the server at 99 with `more` past it.
struct FeedActivityUnread: Decodable, Equatable {
    var unread: Int
    var more: Bool

    static let none = FeedActivityUnread(unread: 0, more: false)
}

/// What marking activity read answers: the new last-seen id and the badge after it.
struct FeedActivitySeen: Decodable, Equatable {
    var seenId: Int
    var unread: Int
    var more: Bool

    var badge: FeedActivityUnread { FeedActivityUnread(unread: unread, more: more) }
}

// MARK: - Wording

enum FeedActivityText {
    /// The badge's text: nil when there is nothing new, "99+" past the cap.
    static func badge(_ u: FeedActivityUnread) -> String? {
        if u.more { return "99+" }
        guard u.unread > 0 else { return nil }
        return u.unread.formatted()
    }

    /// What VoiceOver says about the badge.
    static func badgeSpoken(_ u: FeedActivityUnread) -> String? {
        if u.more { return String(localized: "More than 99 new") }
        guard u.unread > 0 else { return nil }
        return String(localized: "\(u.unread) new")
    }

    /// The name the line starts with, for bolding it on screen.
    static func leadName(_ g: FeedActivityGroup) -> String {
        g.leadActor?.displayName ?? String(localized: "Someone")
    }

    /// "Ana Lima and 12 others liked your post." in the reader's language.
    static func headline(_ g: FeedActivityGroup) -> String {
        let first = leadName(g)
        let second: String? = g.actors.count >= 2 ? g.actors[1].displayName : nil
        let others = max(0, g.count - 1)
        switch g.kind {
        case .like:
            if others == 0 { return String(localized: "\(first) liked your post.") }
            if others == 1, let second { return String(localized: "\(first) and \(second) liked your post.") }
            return String(localized: "\(first) and \(others) others liked your post.")
        case .follow:
            if others == 0 { return String(localized: "\(first) started following you.") }
            if others == 1, let second { return String(localized: "\(first) and \(second) started following you.") }
            return String(localized: "\(first) and \(others) others started following you.")
        case .comment:
            return String(localized: "\(first) commented on your post.")
        case .mention:
            if g.mentionIn == "comment" { return String(localized: "\(first) mentioned you in a comment.") }
            return String(localized: "\(first) mentioned you in a post.")
        }
    }

    /// The headline with the first name in bold (where the translation keeps it as written).
    static func styledHeadline(_ g: FeedActivityGroup) -> AttributedString {
        var line = AttributedString(headline(g))
        if let r = line.range(of: leadName(g)) {
            line[r].inlinePresentationIntent = .stronglyEmphasized
        }
        return line
    }

    /// Everything VoiceOver reads for one line: what happened, when, and the comment.
    static func spoken(_ g: FeedActivityGroup, now: Date = .now) -> String {
        var parts = [headline(g), FeedTime.spoken(g.created, now: now)]
        if let q = quote(g) { parts.append(q) }
        return parts.joined(separator: ", ")
    }

    /// The comment or caption under the line, or nil.
    static func quote(_ g: FeedActivityGroup) -> String? {
        guard g.kind == .comment || g.kind == .mention else { return nil }
        guard let t = g.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// Whether the line's trailing spot is a Follow back button (one new follower) rather than the post's photo.
    static func offersFollowBack(_ g: FeedActivityGroup) -> Bool {
        g.kind == .follow && g.count == 1 && g.actors.count == 1
    }
}

// MARK: - Sections

/// The screen's headings: what's new since the last look, then by day.
enum FeedActivitySection: String, CaseIterable, Identifiable {
    case new, today, thisWeek, earlier
    var id: String { rawValue }

    var title: String {
        switch self {
        case .new: return String(localized: "New")
        case .today: return String(localized: "Today")
        case .thisWeek: return String(localized: "This week")
        case .earlier: return String(localized: "Earlier")
        }
    }

    static func of(_ g: FeedActivityGroup, now: Date, calendar: Calendar) -> FeedActivitySection {
        if g.unread { return .new }
        if calendar.isDate(g.created, inSameDayAs: now) { return .today }
        if now.timeIntervalSince(g.created) < 7 * 86400 { return .thisWeek }
        return .earlier
    }

    /// The lines under each heading, in order, empty headings left out. Lines keep their own (newest first) order.
    static func split(_ groups: [FeedActivityGroup], now: Date = .now, calendar: Calendar = .current) -> [FeedActivitySectionPart] {
        var buckets: [FeedActivitySection: [FeedActivityGroup]] = [:]
        for g in groups {
            buckets[of(g, now: now, calendar: calendar), default: []].append(g)
        }
        var out: [FeedActivitySectionPart] = []
        for s in allCases {
            if let list = buckets[s], !list.isEmpty { out.append(FeedActivitySectionPart(section: s, groups: list)) }
        }
        return out
    }
}

/// One heading and its lines.
struct FeedActivitySectionPart: Identifiable, Equatable {
    var section: FeedActivitySection
    var groups: [FeedActivityGroup]
    var id: String { section.rawValue }
}

// MARK: - Paging

enum FeedActivityPaging {
    /// Adds the next page's lines below the ones on show. A post's likes split across two pages join into the line
    /// already there (more faces, the larger count); everything else is added once.
    static func append(_ page: [FeedActivityGroup], to shown: [FeedActivityGroup]) -> [FeedActivityGroup] {
        var out = shown
        var index: [String: Int] = [:]
        for (i, g) in out.enumerated() { index[g.key] = i }
        for g in page {
            guard let i = index[g.key] else {
                index[g.key] = out.count
                out.append(g)
                continue
            }
            out[i] = merged(out[i], g)
        }
        return out
    }

    static func merged(_ a: FeedActivityGroup, _ b: FeedActivityGroup) -> FeedActivityGroup {
        var m = a
        var seen = Set(a.actors.map { $0.id })
        for actor in b.actors where m.actors.count < 3 && !seen.contains(actor.id) {
            m.actors.append(actor)
            seen.insert(actor.id)
        }
        m.count = max(a.count, b.count, m.actors.count)
        m.unread = a.unread || b.unread
        m.newestId = max(a.newestId, b.newestId)
        m.oldestId = min(a.oldestId, b.oldestId)
        if b.createdAt > a.createdAt { m.createdAt = b.createdAt }
        return m
    }

    /// The newest row on show, for marking everything up to it read.
    static func newestID(_ groups: [FeedActivityGroup]) -> Int? {
        groups.map { $0.newestId }.max()
    }
}

// MARK: - Requests

extension FlightFeedClient {
    /// Rows per page: the server groups lines from this many rows.
    static let activityPageRows = 100

    /// Nil for a cursor that didn't come from the server (it is always a whole number).
    func activityRequest(before: String? = nil, limit: Int = FlightFeedClient.activityPageRows) -> URLRequest? {
        var q = [URLQueryItem(name: "limit", value: String(min(200, max(1, limit))))]
        if let before {
            guard !before.isEmpty, before.count <= 15, before.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            q.append(URLQueryItem(name: "before", value: before))
        }
        return request("GET", "/v1/social/activity", query: q)
    }

    func activityUnreadRequest() -> URLRequest { request("GET", "/v1/social/activity/unread") }

    /// Marks everything up to `upTo` read, or everything when nil.
    func activitySeenRequest(upTo: Int? = nil) -> URLRequest {
        struct Body: Encodable { var upTo: Int? }
        return request("POST", "/v1/social/activity/seen", json: Self.encode(Body(upTo: upTo.map { max(0, $0) })))
    }
}
