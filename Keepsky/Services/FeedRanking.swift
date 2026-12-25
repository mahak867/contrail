import Foundation

// "For You": the flight feed ranked for the reader, and what is trending in the last day. The server does the real
// ranking (backend/src/ranking.ts); this file has the wire types, the requests, and the same scoring and layout rules
// for the made-up feed that screenshots and UI tests use. Everything here is pure and unit-tested in FeedRankingTests.

// MARK: - Topics and trending

/// What a narrowed For You shows: posts at one airport (either end of the route) or on one aircraft family.
enum FeedTopic: Hashable {
    case airport(String)
    case aircraft(String)

    var key: String {
        switch self {
        case .airport(let code): return code
        case .aircraft(let family): return family
        }
    }

    var queryItem: URLQueryItem {
        switch self {
        case .airport(let code): return URLQueryItem(name: "airport", value: code)
        case .aircraft(let family): return URLQueryItem(name: "aircraft", value: family)
        }
    }

    /// Whether a post is about this topic, decided the same way as on the server.
    func matches(_ post: FeedPost) -> Bool {
        guard let f = post.flight else { return false }
        switch self {
        case .airport(let code): return f.from == code || f.to == code
        case .aircraft(let family): return FeedRanking.aircraftFamily(f.aircraft) == family
        }
    }
}

/// One airport or aircraft family in the trending list.
struct FeedTrend: Codable, Hashable {
    var key: String
    var posts: Int
    /// Different people who posted it (the server ranks by this first).
    var authors: Int
    var likes: Int
}

struct FeedTrending: Codable, Equatable {
    var airports: [FeedTrend]
    var aircraft: [FeedTrend]
    var hours: Int
    /// Milliseconds since 1970 when the server last counted; nil before its first count.
    var computedAt: Double?

    static let empty = FeedTrending(airports: [], aircraft: [], hours: 24, computedAt: nil)

    /// The chips for the row: airports and aircraft in turns, best first, at most `limit`.
    func chips(limit: Int = 10) -> [FeedTrendChip] {
        var out: [FeedTrendChip] = []
        let longest = max(airports.count, aircraft.count)
        for i in 0..<longest {
            if i < airports.count {
                out.append(FeedTrendChip(topic: .airport(airports[i].key), posts: airports[i].posts))
            }
            if i < aircraft.count {
                out.append(FeedTrendChip(topic: .aircraft(aircraft[i].key), posts: aircraft[i].posts))
            }
        }
        return Array(out.prefix(limit))
    }
}

struct FeedTrendChip: Hashable, Identifiable {
    var topic: FeedTopic
    var posts: Int

    var id: String {
        switch topic {
        case .airport(let code): return "airport.\(code)"
        case .aircraft(let family): return "aircraft.\(family)"
        }
    }

    var label: String { topic.key }

    var isAirport: Bool {
        if case .airport = topic { return true }
        return false
    }

    var symbol: String { isAirport ? "mappin.and.ellipse" : "airplane" }

    /// What VoiceOver reads: "Airport DEL, 12 posts in the last day".
    var spokenLabel: String {
        isAirport
            ? String(localized: "Airport \(label), \(posts) posts in the last day")
            : String(localized: "Aircraft \(label), \(posts) posts in the last day")
    }
}

// MARK: - Service and requests

/// The ranked feed and trending, beside FlightFeedService. Your server and the made-up feed both provide it.
protocol RankedFeedService: Sendable {
    func forYou(topic: FeedTopic?, before: String?) async throws -> FeedPage
    func trending() async throws -> FeedTrending
}

extension FlightFeedClient {
    func forYouRequest(topic: FeedTopic?, before: String? = nil, limit: Int = 20) -> URLRequest {
        var q: [URLQueryItem] = [URLQueryItem(name: "scope", value: "foryou")]
        if let topic { q.append(topic.queryItem) }
        if let before { q.append(URLQueryItem(name: "before", value: before)) }
        q.append(URLQueryItem(name: "limit", value: String(min(50, max(1, limit)))))
        return request("GET", "/v1/social/posts", query: q)
    }

    func trendingRequest() -> URLRequest {
        request("GET", "/v1/social/trending")
    }
}

// MARK: - Ranking (the made-up feed)

/// What the reader has posted, liked and followed: weights 1 for their own posts, 0.5 for what they liked.
struct FeedAffinity: Equatable {
    var follows: Set<String> = []
    var likedAuthors: [String: Int] = [:]
    var routes: [String: Double] = [:]
    var airports: [String: Double] = [:]
    var aircraft: [String: Double] = [:]
}

/// The server's scoring and layout rules (backend/src/ranking.ts), with the same numbers.
enum FeedRanking {
    /// 12.5 hours: a post this much newer ranks with one that has ten times its engagement.
    static let decadeMs: Double = 45_000_000
    static let follow = 0.9
    static let likedAuthor = 0.15
    static let likedAuthorMax = 0.45
    static let route = 0.5
    static let airport = 0.2
    static let aircraftWeight = 0.25
    static let fresh = 0.3
    static let freshHours = 3.0
    static let authorFatigue = 0.4
    static let routeFatigue = 0.15
    static let authorWindow = 10
    static let authorPerWindow = 3

    /// log10(1 + x) through 1, 2, 4, 10, 30, 100, … with x = likes + 2 × comments: [x, value, rise to the next].
    static let knots: [(Double, Double, Double)] = [
        (0, 0, 0.30103), (1, 0.30103, 0.30103), (3, 0.60206, 0.39794), (9, 1, 0.47712), (29, 1.47712, 0.52288),
        (99, 2, 0.47712), (299, 2.47712, 0.52288), (999, 3, 0.47712), (2999, 3.47712, 0.52288), (9999, 4, 0.47712),
        (29999, 4.47712, 0.52288), (99999, 5, 0),
    ]

    static func engagement(likes: Int, comments: Int) -> Double {
        let x = Double(likes + 2 * comments)
        if x <= 0 { return 0 }
        for i in 1..<knots.count {
            let x1 = knots[i].0
            if x <= x1 {
                let (x0, y0, dy) = knots[i - 1]
                return y0 + (x - x0) * dy / (x1 - x0)
            }
        }
        return 5
    }

    /// "DEL-LHR" for either direction.
    static func routeKey(_ from: String?, _ to: String?) -> String? {
        guard let from, let to, !from.isEmpty, !to.isEmpty else { return nil }
        return from < to ? "\(from)-\(to)" : "\(to)-\(from)"
    }

    private static func isUpperLetter(_ c: Character) -> Bool { c >= "A" && c <= "Z" }
    private static func isDigit(_ c: Character) -> Bool { c >= "0" && c <= "9" }

    private static func isSevenXSeven(_ s: String) -> Bool {
        let chars = Array(s)
        return chars.count == 3 && chars[0] == "7" && chars[2] == "7" && isDigit(chars[1])
    }

    /// The aircraft family, so "Boeing 787-9" and "B787-10" match ("787"); "A321neo" → "A321", "ATR 72-600" → "ATR72".
    static func aircraftFamily(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let words: [String] = raw.uppercased()
            .split(whereSeparator: { $0 == "/" || $0 == "-" || $0.isWhitespace })
            .map { String($0) }
        for (i, word) in words.enumerated() {
            let letters = String(word.prefix(while: isUpperLetter))
            let digits = String(word.dropFirst(letters.count).prefix(while: isDigit))
            if digits.isEmpty { continue }
            if letters == "B" && isSevenXSeven(digits) { return digits }
            if letters.isEmpty && !isSevenXSeven(digits) && i > 0 {
                let maker = words[i - 1]
                let makerOK = maker.count >= 2 && maker.count <= 8 && maker.allSatisfy(isUpperLetter)
                if makerOK && maker != "BOEING" && maker != "AIRBUS" { return String((maker + digits).prefix(12)) }
            }
            return String((letters + digits).prefix(12))
        }
        return nil
    }

    /// The reader's affinity from the posts they can see: their own (weight 1) and the ones they liked (0.5).
    static func affinity(posts: [FeedPost], me: String?, follows: Set<String>) -> FeedAffinity {
        var a = FeedAffinity(follows: follows)
        for p in posts {
            let isMine = me != nil && p.author.id == me
            let weight: Double
            if isMine {
                weight = 1
            } else if p.likedByMe {
                weight = 0.5
                a.likedAuthors[p.author.id, default: 0] += 1
            } else {
                continue
            }
            guard let f = p.flight else { continue }
            if let k = routeKey(f.from, f.to) { a.routes[k] = max(a.routes[k] ?? 0, weight) }
            for ap in [f.from, f.to] { a.airports[ap] = max(a.airports[ap] ?? 0, weight) }
            if let fam = aircraftFamily(f.aircraft) { a.aircraft[fam] = max(a.aircraft[fam] ?? 0, weight) }
        }
        return a
    }

    static func affinityScore(_ p: FeedPost, _ a: FeedAffinity) -> Double {
        var s = 0.0
        if a.follows.contains(p.author.id) { s += follow }
        let liked = a.likedAuthors[p.author.id] ?? 0
        if liked > 0 { s += min(likedAuthorMax, likedAuthor * Double(liked)) }
        guard let f = p.flight else { return s }
        let routeWeight = routeKey(f.from, f.to).flatMap { a.routes[$0] } ?? 0
        if routeWeight > 0 {
            s += route * routeWeight
        } else {
            s += airport * max(a.airports[f.from] ?? 0, a.airports[f.to] ?? 0)
        }
        if let fam = aircraftFamily(f.aircraft) { s += aircraftWeight * (a.aircraft[fam] ?? 0) }
        return s
    }

    struct Scored {
        var post: FeedPost
        var score: Double
    }

    private static func better(_ x: Scored, _ y: Scored) -> Bool {
        if x.score != y.score { return x.score > y.score }
        return x.post.id > y.post.id
    }

    /// Scores at `now`, best first: engagement decayed by age, affinity, freshness, and fatigue for repeats.
    static func rank(_ posts: [FeedPost], affinity a: FeedAffinity, now: Date) -> [Scored] {
        let nowMs = now.timeIntervalSince1970 * 1000
        var hot: [Scored] = posts.map { p in
            Scored(post: p, score: engagement(likes: p.likes, comments: p.comments) - (nowMs - p.createdAt) / decadeMs)
        }
        hot.sort(by: better)
        var authorSeen: [String: Int] = [:]
        var routeSeen: [String: Int] = [:]
        var out: [Scored] = []
        for h in hot {
            let p = h.post
            let ageHours = max(0, (nowMs - p.createdAt) / 3_600_000)
            let freshness = fresh * max(0, 1 - ageHours / freshHours)
            let k = authorSeen[p.author.id] ?? 0
            authorSeen[p.author.id] = k + 1
            var r = 0
            if let key = routeKey(p.flight?.from, p.flight?.to) {
                r = routeSeen[key] ?? 0
                routeSeen[key] = r + 1
            }
            let fatigue = authorFatigue * Double(k) + routeFatigue * Double(r)
            out.append(Scored(post: p, score: h.score + affinityScore(p, a) + freshness - fatigue))
        }
        return out.sorted(by: better)
    }

    /// Lays a ranked list out: no author three times in a row or more than three times in ten, and no route twice
    /// in a row, whenever another post can go there.
    static func arrange(_ ranked: [Scored]) -> [Scored] {
        var pool = ranked
        var out: [Scored] = []
        while !pool.isEmpty {
            let i = nextIndex(in: pool, after: out)
            out.append(pool.remove(at: i))
        }
        return out
    }

    private static func nextIndex(in pool: [Scored], after out: [Scored]) -> Int {
        let prev = out.last?.post
        let prev2: FeedPost? = out.count >= 2 ? out[out.count - 2].post : nil
        let recent = out.suffix(authorWindow - 1).map { $0.post.author.id }
        let prevRoute = routeKey(prev?.flight?.from, prev?.flight?.to)
        func noTriple(_ s: Scored) -> Bool {
            guard let prev, let prev2 else { return true }
            return !(prev.author.id == s.post.author.id && prev2.author.id == s.post.author.id)
        }
        func notCrowded(_ s: Scored) -> Bool {
            recent.filter { $0 == s.post.author.id }.count < authorPerWindow
        }
        func newRoute(_ s: Scored) -> Bool {
            guard let r = routeKey(s.post.flight?.from, s.post.flight?.to) else { return true }
            return r != prevRoute
        }
        if let i = pool.firstIndex(where: { noTriple($0) && notCrowded($0) && newRoute($0) }) { return i }
        if let i = pool.firstIndex(where: { noTriple($0) && notCrowded($0) }) { return i }
        if let i = pool.firstIndex(where: noTriple) { return i }
        return 0
    }

    /// The For You order for these posts.
    static func forYou(_ posts: [FeedPost], affinity: FeedAffinity, now: Date) -> [FeedPost] {
        arrange(rank(posts, affinity: affinity, now: now)).map { $0.post }
    }

    private struct Tally {
        var posts = 0
        var authors: Set<String> = []
        var likes = 0

        mutating func add(_ p: FeedPost) {
            posts += 1
            authors.insert(p.author.id)
            likes += p.likes
        }
    }

    /// Trending from these posts, as the server's cron counts it: the last `hours`, ranked by people, then posts.
    static func trending(_ posts: [FeedPost], now: Date, hours: Int = 24, top: Int = 8) -> FeedTrending {
        let since = (now.timeIntervalSince1970 - Double(hours) * 3600) * 1000
        var airports: [String: Tally] = [:]
        var aircraft: [String: Tally] = [:]
        for p in posts where p.createdAt > since && p.status == "visible" {
            guard let f = p.flight else { continue }
            for ap in Set([f.from, f.to]) where ap.count == 3 {
                airports[ap, default: Tally()].add(p)
            }
            if let fam = aircraftFamily(f.aircraft) {
                aircraft[fam, default: Tally()].add(p)
            }
        }
        let computed = now.timeIntervalSince1970 * 1000
        return FeedTrending(airports: ranked(airports, top: top), aircraft: ranked(aircraft, top: top), hours: hours, computedAt: computed)
    }

    private static func ranked(_ m: [String: Tally], top: Int) -> [FeedTrend] {
        var list: [FeedTrend] = []
        for (key, t) in m {
            list.append(FeedTrend(key: key, posts: t.posts, authors: t.authors.count, likes: t.likes))
        }
        list.sort { a, b in
            if a.authors != b.authors { return a.authors > b.authors }
            if a.posts != b.posts { return a.posts > b.posts }
            if a.likes != b.likes { return a.likes > b.likes }
            return a.key < b.key
        }
        return Array(list.prefix(top))
    }
}
