import Foundation

// Friends with a feed account: people who follow each other. Two of them can compare how much they've flown, once both
// said yes (backend/src/friends.ts). Flights never go to the server for this: each person's own device works out a few
// totals and sends those, and a "no" from either side deletes them there. Rules and request building are pure and
// unit-tested in FriendsTests; the state is in App/FriendsModel.swift and the screens in Views/ConnectionsView.swift
// and Views/CompareView.swift.

// MARK: - Wire types

/// A person's totals, worked out on their own device from their saved flights.
struct FriendTotals: Codable, Equatable {
    var flights = 0, km = 0, hours = 0, countries = 0, airports = 0, longestKm = 0
}

/// What a device sends once its person said yes to comparing.
struct CompareCard: Encodable, Equatable {
    struct Year: Encodable, Equatable {
        var year: Int
        var totals: FriendTotals

        private enum Key: String, CodingKey { case year }
        func encode(to encoder: Encoder) throws {
            try totals.encode(to: encoder)
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(year, forKey: .year)
        }
    }

    var all: FriendTotals
    var year: Year
    /// Names of countries flown to. A friend only ever sees the ones on both lists.
    var countries: [String]
}

struct FriendInvite: Decodable, Equatable {
    /// As people see it, "HR7M-2QXK".
    var code: String
    /// Milliseconds since 1970, by the server's clock.
    var expiresAt: Double
    /// The web address that opens the invite, when the server knows where its web app is.
    var url: String?

    var expires: Date { Date(timeIntervalSince1970: expiresAt / 1000) }
    var link: URL? { url.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil } }
}

struct Friend: Decodable, Equatable, Identifiable {
    /// on: both said yes. asked: waiting for them. asks: they are waiting for you. off: nobody has asked.
    enum Comparing: String, Decodable { case on, asked, asks, off }

    var id: String
    var displayName: String
    var avatar: FeedAvatarPhoto?
    var comparing: Comparing
    var totals: FriendTotals?

    var author: FeedAuthor { FeedAuthor(id: id, displayName: displayName, avatar: avatar) }
    var firstName: String { FriendRules.firstName(displayName) }
}

/// Someone who opened your link or typed your code, and waits for your yes.
struct FriendRequest: Decodable, Equatable, Identifiable {
    var id: String
    var displayName: String
    var avatar: FeedAvatarPhoto?
    /// "link" or "code".
    var via: String

    var author: FeedAuthor { FeedAuthor(id: id, displayName: displayName, avatar: avatar) }
}

struct FriendsList: Decodable, Equatable {
    var friends: [Friend]
    var requests: [FriendRequest]
    var invite: FriendInvite?
    /// Starting a comparison is part of Premium. Answering one never is.
    var mayAsk: Bool
    /// This account compares with someone, so its totals are kept up to date.
    var sharing: Bool
}

/// Whose code it is, before asking them.
struct InvitePerson: Decodable, Equatable {
    var person: FeedAuthor
    /// They're a friend already.
    var friends: Bool
}

struct FriendComparison: Decodable, Equatable {
    struct Side: Decodable, Equatable {
        var all: FriendTotals
        /// Nil for someone who hasn't opened Keepsky since New Year.
        var year: FriendTotals?
    }

    var friend: FeedAuthor
    var year: Int
    var me: Side
    var them: Side
    var bothBeenTo: [String]
}

// MARK: - Rules

enum FriendRules {
    static func firstName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).first.map { String($0) } ?? name
    }

    /// The eight letters and digits of whatever was typed or pasted, a whole link included; nil when it can't be a code.
    static func readCode(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = text.range(of: "/f/", options: .caseInsensitive) {
            text = String(text[r.upperBound...].prefix { !"/?#".contains($0) && !$0.isWhitespace })
        }
        return FeedLinkRules.cleanCode(text)
    }

    /// The person's own landed flights as totals, counted like the web app's logbook (web/src/friends/store.ts): no
    /// samples, no friends' flights, nothing cancelled or upcoming. A diverted flight counts to where it really went.
    static func card(from flights: [Flight], now: Date = .now, calendar: Calendar = .current) -> CompareCard {
        let landed = flights.filter { !$0.isFriend && $0.source != .demo && $0.phase != .cancelled && $0.arrival.best <= now }
        let year = calendar.component(.year, from: now)
        let part = landed.filter { f in
            var there = Calendar(identifier: .gregorian)
            there.timeZone = f.departure.airport.timeZone
            return there.component(.year, from: f.departure.scheduled) == year
        }
        return CompareCard(all: totals(landed), year: .init(year: year, totals: totals(part)), countries: countries(landed))
    }

    private static func ends(_ f: Flight) -> [AirportRef] { [f.departure.airport, f.divertedTo ?? f.arrival.airport] }

    private static func countries(_ flights: [Flight]) -> [String] {
        Set(flights.flatMap { ends($0).map(\.country) }).subtracting([""]).sorted()
    }

    /// 0 when an airport's place isn't known.
    private static func km(_ f: Flight) -> Double {
        let places = ends(f).map(\.coordinate)
        guard places.allSatisfy({ $0.lat != 0 || $0.lon != 0 }) else { return 0 }
        return GeoMath.distanceKm(places[0], places[1])
    }

    private static func totals(_ flights: [Flight]) -> FriendTotals {
        FriendTotals(
            flights: flights.count,
            km: Int(flights.reduce(0) { $0 + km($1) }.rounded()),
            hours: Int(flights.reduce(0) { $0 + max(0, PassportStats.airborneHours($1)) }.rounded()),
            countries: countries(flights).count,
            airports: Set(flights.flatMap { ends($0).map(\.code) }).count,
            longestKm: Int((flights.map(km).max() ?? 0).rounded())
        )
    }

    /// "1.5 times around Earth".
    static func laps(km: Int) -> String {
        let laps = Double(km) / GeoMath.earthCircumferenceKm
        return laps < 0.1 ? String(localized: "less than a tenth of the way round Earth") : String(localized: "\(Fmt.number(laps, digits: 1)) times around Earth")
    }

    static func flights(_ n: Int) -> String { n == 1 ? String(localized: "1 flight") : String(localized: "\(n) flights") }
    static func countries(_ n: Int) -> String { n == 1 ? String(localized: "1 country") : String(localized: "\(n) countries") }
}

// MARK: - Errors

enum FriendsError: LocalizedError, Equatable {
    case inviteInvalid, ownInvite, requestGone, notFriends, notComparing, premiumNeeded, theirListIsFull, notOnServer
    case rateLimited(until: Date)

    var errorDescription: String? {
        switch self {
        case .inviteInvalid: return String(localized: "That code doesn't work any more. Ask your friend for a new one.")
        case .ownInvite: return String(localized: "That's your own code. Send it to a friend.")
        case .requestGone: return String(localized: "They took that back.")
        case .notFriends: return String(localized: "You two aren't connected any more.")
        case .notComparing: return String(localized: "You two aren't comparing any more.")
        case .premiumNeeded: return String(localized: "Starting a comparison is part of Keepsky Premium.")
        case .theirListIsFull: return String(localized: "Too many people are waiting for them right now. Try again later.")
        case .notOnServer: return String(localized: "Your Keepsky server can't connect friends yet. Update it to the latest version.")
        case .rateLimited(let until): return FeedRetryAfter.label(until: until)
        }
    }

    /// What a server answer means here: the friends routes' own codes first, then the feed's usual ones.
    static func from(status: Int, code: String?, retryAfter: String? = nil, now: Date = .now) -> Error {
        switch (status, code ?? "") {
        case (_, "too_many_requests_waiting"): return FriendsError.theirListIsFull
        case (429, _): return FriendsError.rateLimited(until: now.addingTimeInterval(FeedRetryAfter.seconds(header: retryAfter, now: now)))
        case (_, "invite_invalid"): return FriendsError.inviteInvalid
        case (_, "own_invite"): return FriendsError.ownInvite
        case (_, "request_not_found"): return FriendsError.requestGone
        case (_, "friend_not_found"): return FriendsError.notFriends
        case (_, "not_comparing"): return FriendsError.notComparing
        case (402, _): return FriendsError.premiumNeeded
        case (404, _): return FriendsError.notOnServer
        default:
            let mapped = FlightFeedError.from(status: status, code: code)
            if status >= 500, case .server = mapped { return BackendError.http(status, code) }
            return mapped
        }
    }

    /// The failure to show for anything these screens throw.
    static func failure(_ error: Error) -> FeedFailure {
        guard let e = error as? FriendsError else { return FeedFailure.classify(error) }
        if case .rateLimited(let until) = e { return .rateLimited(until: until) }
        return .permanent(e.localizedDescription)
    }
}

// MARK: - Requests

extension FlightFeedClient {
    private struct CardBody: Encodable { var card: CompareCard }

    func friendsRequest() -> URLRequest { request("GET", "/v1/social/friends") }
    func newInviteRequest() -> URLRequest { request("POST", "/v1/social/friends/invite") }

    /// Nil when what was typed can't be a code, so no try is used up on it.
    func invitePersonRequest(code raw: String) -> URLRequest? {
        FriendRules.readCode(raw).map { request("GET", "/v1/social/friends/invites/\($0)") }
    }

    func askToConnectRequest(code raw: String) -> URLRequest? {
        guard let code = FriendRules.readCode(raw) else { return nil }
        return request("POST", "/v1/social/friends/requests", json: Self.encode(["code": code, "via": "code"]))
    }

    func answerRequest(_ id: String, yes: Bool) -> URLRequest? {
        guard FeedRules.isValidID(id) else { return nil }
        return request(yes ? "PUT" : "DELETE", "/v1/social/friends/requests/\(id)")
    }

    func freshCardRequest(_ card: CompareCard) -> URLRequest {
        request("PUT", "/v1/social/friends/card", json: Self.encode(CardBody(card: card)))
    }

    /// `card` says yes to comparing and brings this person's totals. Without one it only reads.
    func compareRequest(_ id: String, card: CompareCard? = nil) -> URLRequest? {
        guard FeedRules.isValidID(id) else { return nil }
        guard let card else { return request("GET", "/v1/social/friends/\(id)/compare") }
        return request("PUT", "/v1/social/friends/\(id)/compare", json: Self.encode(CardBody(card: card)))
    }

    func stopComparingRequest(_ id: String) -> URLRequest? {
        FeedRules.isValidID(id) ? request("DELETE", "/v1/social/friends/\(id)/compare") : nil
    }

    func sendFriends<T: Decodable>(_ r: URLRequest, as type: T.Type) async throws -> T {
        try await sendLink(r, as: type) { FriendsError.from(status: $0, code: $1, retryAfter: $2) }
    }
}

// MARK: - Service

/// Friends from the Keepsky server or (screenshots, UI tests, previews) made-up ones.
protocol FriendsService: Sendable {
    func friends() async throws -> FriendsList
    func newInvite() async throws -> FriendInvite
    func whoInvites(code: String) async throws -> InvitePerson
    /// True when that made you friends right away, because they had asked you too.
    func askToConnect(code: String) async throws -> Bool
    func answer(_ id: String, yes: Bool) async throws
    func sendTotals(_ card: CompareCard) async throws
    func comparison(with id: String) async throws -> FriendComparison
    /// Asks a friend to compare, or says yes to one who asked.
    func agreeToCompare(with id: String, card: CompareCard) async throws -> Friend.Comparing
    /// Says no, takes the question back, or stops.
    func stopComparing(with id: String) async throws
}

extension RemoteFlightFeedService: FriendsService {
    private struct Ignored: Decodable {}
    private struct InviteBody: Decodable { var invite: FriendInvite }
    private struct Asked: Decodable { var state: String }
    private struct State: Decodable { var comparing: Friend.Comparing }

    func friends() async throws -> FriendsList { try await client.sendFriends(client.friendsRequest(), as: FriendsList.self) }

    func newInvite() async throws -> FriendInvite {
        try await client.sendFriends(client.newInviteRequest(), as: InviteBody.self).invite
    }

    func whoInvites(code: String) async throws -> InvitePerson {
        guard let r = client.invitePersonRequest(code: code) else { throw FriendsError.inviteInvalid }
        return try await client.sendFriends(r, as: InvitePerson.self)
    }

    func askToConnect(code: String) async throws -> Bool {
        guard let r = client.askToConnectRequest(code: code) else { throw FriendsError.inviteInvalid }
        return try await client.sendFriends(r, as: Asked.self).state == "friends"
    }

    func answer(_ id: String, yes: Bool) async throws {
        guard let r = client.answerRequest(id, yes: yes) else { throw FriendsError.requestGone }
        _ = try await client.sendFriends(r, as: Ignored.self)
    }

    func sendTotals(_ card: CompareCard) async throws {
        _ = try await client.sendFriends(client.freshCardRequest(card), as: Ignored.self)
    }

    func comparison(with id: String) async throws -> FriendComparison {
        guard let r = client.compareRequest(id) else { throw FriendsError.notFriends }
        return try await client.sendFriends(r, as: FriendComparison.self)
    }

    func agreeToCompare(with id: String, card: CompareCard) async throws -> Friend.Comparing {
        guard let r = client.compareRequest(id, card: card) else { throw FriendsError.notFriends }
        return try await client.sendFriends(r, as: State.self).comparing
    }

    func stopComparing(with id: String) async throws {
        guard let r = client.stopComparingRequest(id) else { throw FriendsError.notFriends }
        _ = try await client.sendFriends(r, as: Ignored.self)
    }
}

extension LocalFlightFeedService: FriendsService {
    private func book() throws -> LocalFriends {
        guard me != nil else { throw FlightFeedError.needsAccount }
        return .shared
    }

    func friends() async throws -> FriendsList {
        let b = try book()
        return await b.list
    }

    func newInvite() async throws -> FriendInvite {
        let b = try book()
        return await b.newInvite()
    }

    func whoInvites(code: String) async throws -> InvitePerson {
        _ = try book()
        guard let clean = FriendRules.readCode(code), clean != "22222222" else { throw FriendsError.inviteInvalid }
        return InvitePerson(person: FeedAuthor(id: "localomar0000000000000", displayName: "Omar Haddad"), friends: false)
    }

    func askToConnect(code: String) async throws -> Bool {
        _ = try book()
        return false
    }

    func answer(_ id: String, yes: Bool) async throws {
        let b = try book()
        await b.answer(id, yes: yes)
    }

    func sendTotals(_ card: CompareCard) async throws {}

    func comparison(with id: String) async throws -> FriendComparison {
        let b = try book()
        return try await b.comparison(with: id)
    }

    func agreeToCompare(with id: String, card: CompareCard) async throws -> Friend.Comparing {
        let b = try book()
        return await b.agree(id)
    }

    func stopComparing(with id: String) async throws {
        let b = try book()
        await b.set(id, .off)
    }
}

/// Made-up friends for screenshots and UI tests, never shown to anyone else.
actor LocalFriends {
    static let shared = LocalFriends()

    private static let theirs = FriendTotals(flights: 62, km: 84_210, hours: 118, countries: 14, airports: 27, longestKm: 7_190)

    private(set) var list = FriendsList(
        friends: [
            Friend(id: "localpriya000000000000", displayName: "Priya S", comparing: .on, totals: theirs),
            Friend(id: "localana00000000000000", displayName: "Ana Lima", avatar: FeedAvatarPhoto(url: "sample:0", thumbURL: nil), comparing: .asks),
            Friend(id: "localkenji000000000000", displayName: "Kenji", avatar: FeedAvatarPhoto(url: "sample:1", thumbURL: nil), comparing: .off),
        ],
        requests: [FriendRequest(id: "localsam00000000000000", displayName: "Sam Rivera", avatar: FeedAvatarPhoto(url: "sample:5", thumbURL: nil), via: "link")],
        invite: nil, mayAsk: true, sharing: true)

    func newInvite() -> FriendInvite {
        let invite = FriendInvite(code: "HR7M-2QXK", expiresAt: Date().addingTimeInterval(7 * 86_400).timeIntervalSince1970 * 1000, url: "https://keepsky.mahakf.xyz/f/HR7M2QXK")
        list.invite = invite
        return invite
    }

    func answer(_ id: String, yes: Bool) {
        guard let i = list.requests.firstIndex(where: { $0.id == id }) else { return }
        let r = list.requests.remove(at: i)
        if yes { list.friends.insert(Friend(id: r.id, displayName: r.displayName, avatar: r.avatar, comparing: .off), at: 0) }
    }

    func agree(_ id: String) -> Friend.Comparing {
        let asks = list.friends.first { $0.id == id }?.comparing == .asks
        set(id, asks ? .on : .asked)
        return asks ? .on : .asked
    }

    func set(_ id: String, _ comparing: Friend.Comparing) {
        guard let i = list.friends.firstIndex(where: { $0.id == id }) else { return }
        list.friends[i].comparing = comparing
        list.friends[i].totals = comparing == .on ? Self.theirs : nil
    }

    func comparison(with id: String) throws -> FriendComparison {
        guard let f = list.friends.first(where: { $0.id == id }), f.comparing == .on else { throw FriendsError.notComparing }
        return FriendComparison(
            friend: f.author, year: Calendar.current.component(.year, from: .now),
            me: .init(all: FriendTotals(flights: 48, km: 61_480, hours: 84, countries: 16, airports: 22, longestKm: 6_731),
                      year: FriendTotals(flights: 19, km: 27_350, hours: 37, countries: 7, airports: 11, longestKm: 6_731)),
            them: .init(all: Self.theirs, year: FriendTotals(flights: 23, km: 24_900, hours: 36, countries: 5, airports: 12, longestKm: 5_940)),
            bothBeenTo: ["India", "Singapore", "Sri Lanka", "United Arab Emirates", "United Kingdom"])
    }
}
