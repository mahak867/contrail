import Foundation

// Asks the Contrail server about Premium and hands it App Store transactions (docs/PREMIUM.md). The requests are pure
// functions, tested in PlanServiceTests. The web's checkout and cancel routes are left out on purpose: this app sells
// through the App Store only and never sends anyone to another way of paying.

// MARK: - Errors

/// What went wrong with a plan, by what the person can do about it.
enum PlanError: LocalizedError, Equatable {
    case noServer, unreachable, plansOff, providerOff, badTransaction, testPurchase, onAnotherAccount
    case alreadyPremium, managedByStore, noPlan, rateLimited(retryAfter: TimeInterval?), providerUnavailable, unexpected

    var errorDescription: String? {
        switch self {
        case .noServer: return String(localized: "Premium needs a Contrail server. Add its address in Settings › Sync and email import.")
        case .unreachable: return String(localized: "Contrail's server can't be reached right now. Check your connection and try again.")
        case .plansOff: return String(localized: "Premium isn't available on this server.")
        case .providerOff: return String(localized: "Premium can't be bought in the App Store yet.")
        case .badTransaction: return String(localized: "The server couldn't confirm this App Store purchase. Try Restore purchases, or write to the developer from Settings.")
        case .testPurchase: return String(localized: "This was a test purchase, which can't turn on Premium here. You weren't charged.")
        case .onAnotherAccount: return String(localized: "This subscription belongs to another Contrail account. You can move it to this one; Premium then stops working there.")
        case .alreadyPremium: return String(localized: "You already have Premium.")
        case .managedByStore: return String(localized: "Change or cancel this plan where you bought it.")
        case .noPlan: return String(localized: "There's no Premium plan on this account.")
        case .rateLimited: return String(localized: "That's a lot at once. Try again in a little while.")
        case .providerUnavailable: return String(localized: "The App Store didn't answer. Try again in a moment.")
        case .unexpected: return String(localized: "Something went wrong with your plan. Try again in a few minutes.")
        }
    }

    /// Maps the server's status and error code ({"error": "..."}).
    static func from(status: Int, code: String?, retryAfter: TimeInterval? = nil) -> PlanError {
        switch code ?? "" {
        case "plans_off": return .plansOff
        case "provider_off": return .providerOff
        case "bad_transaction", "bad_token", "bad_period", "bad_provider": return .badTransaction
        case "test_purchase": return .testPurchase
        case "on_another_account": return .onAnotherAccount
        case "already_premium": return .alreadyPremium
        case "managed_by_store": return .managedByStore
        case "no_plan": return .noPlan
        case "provider_unavailable": return .providerUnavailable
        default: return status == 429 ? .rateLimited(retryAfter: retryAfter) : .unexpected
        }
    }

    /// The server read the transaction and said no, so sending the same one again changes nothing by itself. Anything
    /// else (no connection, a server in trouble, plans or Apple switched off for now) is worth another try later.
    var refusesTransaction: Bool {
        switch self {
        case .badTransaction, .testPurchase, .onAnotherAccount: return true
        default: return false
        }
    }
}

// MARK: - Requests

/// Builds every plan request. The feed's client signs them: a plan belongs to the feed account, so it takes the same
/// address and the same device token.
struct PlanClient {
    let feed: FlightFeedClient

    init(baseURL: URL, identity: FeedIdentity) {
        feed = FlightFeedClient(baseURL: baseURL, identity: identity)
    }

    func planRequest() -> URLRequest { feed.request("GET", "/v1/plan") }

    /// The ids to attach to a purchase. Makes an account without a name when the device has none.
    func accountRequest() -> URLRequest { feed.request("POST", "/v1/plan/account") }

    /// A transaction the App Store signed. `restore` moves a subscription here from another Contrail account.
    func appleRequest(transaction jws: String, restore: Bool = false) -> URLRequest {
        struct Body: Encodable { var transaction: String; var restore: Bool? }
        return feed.request("POST", "/v1/plan/apple", json: FlightFeedClient.encode(Body(transaction: jws, restore: restore ? true : nil)))
    }

    func badgeRequest(show: Bool) -> URLRequest {
        struct Body: Encodable { var show: Bool }
        return feed.request("PUT", "/v1/plan/badge", json: FlightFeedClient.encode(Body(show: show)))
    }

    func manageRequest() -> URLRequest { feed.request("POST", "/v1/plan/manage") }

    /// Deletes the account a purchase made, with or without a feed name: it is the feed's own route.
    func deleteAccountRequest() -> URLRequest { feed.deleteMeRequest() }

    // MARK: Sending

    private struct ErrorBody: Decodable { var error: String }

    func send(_ r: URLRequest) async throws -> Data { try await fetch(r).data }

    /// The answer's body, and the server's clock from its Date header.
    private func fetch(_ r: URLRequest) async throws -> (data: Data, serverTime: Date?) {
        let data: Data, response: URLResponse
        do { (data, response) = try await HTTP.session.data(for: r) } catch { throw PlanError.unreachable }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw PlanError.from(status: status, code: (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error,
                                 retryAfter: HostBackoff.retryAfter(http?.value(forHTTPHeaderField: "Retry-After"), now: .now))
        }
        return (data, Self.serverTime(http?.value(forHTTPHeaderField: "Date")))
    }

    func send<T: Decodable>(_ r: URLRequest, as type: T.Type) async throws -> T {
        try Self.decode(T.self, from: try await send(r))
    }

    /// Sends a request that answers with the plan, with its times in this device's clock.
    func sendForPlan(_ r: URLRequest) async throws -> PlanAnswer {
        let (data, serverTime) = try await fetch(r)
        return try Self.decode(PlanAnswer.self, from: data).onDeviceClock(serverTime: serverTime, now: Date())
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw PlanError.unexpected }
    }

    /// Reads an HTTP Date header, such as "Thu, 24 Dec 2026 06:41:00 GMT".
    static func serverTime(_ header: String?) -> Date? {
        guard let header else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: header)
    }
}

// MARK: - Service

/// `POST /v1/plan/account`.
struct PlanAccountIDs: Decodable, Equatable {
    /// Goes on the App Store purchase as its appAccountToken.
    var appleAccountToken: UUID
}

/// `POST /v1/plan/manage`.
struct PlanManageAnswer: Decodable, Equatable {
    var url: String?
    var canCancel: Bool?
}

/// What `GET /v1/info` says about Premium. It takes no token, so asking needs no feed key.
struct PlanServerInfo: Equatable, Sendable {
    /// Plans are on, live or as a test. A server from before Premium doesn't mention them: off.
    var plansOn: Bool
    /// The server can check App Store purchases, asked before anything is offered for sale.
    var takesApple: Bool

    init(plansOn: Bool, takesApple: Bool) {
        self.plansOn = plansOn
        self.takesApple = takesApple
    }

    init(_ features: BackendInfo.Features) {
        plansOn = (features.plans ?? "off") != "off"
        takesApple = features.payments?.contains(PlanSource.apple.rawValue) ?? false
    }

    static func ask(_ base: URL) async throws -> PlanServerInfo {
        let client = BackendClient(baseURL: base, identity: nil)
        do {
            return PlanServerInfo(try await client.send(client.infoRequest(), as: BackendInfo.self).features)
        } catch BackendError.http(429, _) {
            throw PlanError.rateLimited(retryAfter: nil)
        } catch {
            throw PlanError.unreachable
        }
    }
}

/// What the plan store needs from the server, so tests can stand in for it.
@MainActor
protocol PlanServing {
    func plan() async throws -> PlanAnswer
    func accountToken() async throws -> UUID
    func send(transaction jws: String, restore: Bool) async throws -> PlanAnswer
    func setBadge(_ show: Bool) async throws
    /// Deletes this device's Contrail account and everything it posted.
    func deleteAccount() async throws
}

/// The real server.
struct RemotePlanService: PlanServing {
    let client: PlanClient

    func plan() async throws -> PlanAnswer {
        do {
            return try await client.sendForPlan(client.planRequest())
        } catch PlanError.plansOff {
            // The same thing said as an error.
            return PlanAnswer(enabled: false)
        }
    }

    func accountToken() async throws -> UUID {
        try await client.send(client.accountRequest(), as: PlanAccountIDs.self).appleAccountToken
    }

    func send(transaction jws: String, restore: Bool) async throws -> PlanAnswer {
        try await client.sendForPlan(client.appleRequest(transaction: jws, restore: restore))
    }

    func setBadge(_ show: Bool) async throws {
        _ = try await client.send(client.badgeRequest(show: show))
    }

    func deleteAccount() async throws {
        _ = try await client.send(client.deleteAccountRequest())
    }
}
