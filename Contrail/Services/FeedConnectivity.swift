import Foundation
import Network

/// Whether the device has a network path, for the flight feed: the offline line, and sending queued posts the moment
/// the connection comes back. A path that looks fine can still fail, so the feed always tries and only uses this to
/// decide when to try again. Screenshot runs can pin it offline (`-contrail.shot.feednet offline`).
@MainActor
final class FeedConnectivity: ObservableObject {
    static let shared = FeedConnectivity()

    @Published private(set) var isOnline = true

    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "contrail.feed.path", qos: .utility)

    private init() {}

    /// Starts watching the path. Cheap to call again.
    func start() {
        guard monitor == nil else { return }
        // Screenshots and UI tests never depend on the simulator's network: online unless the scenario says not.
        if ScreenshotScenario.isActive || ScreenshotScenario.isUITest {
            isOnline = FeedNetworkScenario.current != .offline
            return
        }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in self?.update(online) }
        }
        m.start(queue: queue)
        monitor = m
    }

    private func update(_ online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
    }
}

/// `-contrail.shot.feednet offline|error|ratelimited`: the flight feed's made-up posts as if the network were down
/// (cached posts, the offline banner, a post waiting to go up and a like waiting to be sent), the server failing
/// (the error state with Try again), or the server asking to wait (the rate-limited state). Screenshot runs only.
enum FeedNetworkScenario: String {
    case offline, error, ratelimited

    static var current: FeedNetworkScenario? {
        guard ScreenshotScenario.isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.feednet").flatMap(FeedNetworkScenario.init(rawValue:))
    }

    /// What the made-up feed throws for posts in this scenario.
    func error() -> Error {
        switch self {
        case .offline: return BackendError.unreachable
        case .error: return BackendError.http(503, "unavailable")
        case .ratelimited:
            FeedRateLimitClock.shared.record(header: "540", bucket: .read)
            return FlightFeedError.rateLimited
        }
    }
}

/// The made-up feed with a fault for screenshots: reading posts fails the way the scenario says; everything else
/// goes to the made-up feed (in the offline scenario, writes fail as if offline too).
struct FaultyFlightFeedService: FlightFeedService {
    let base: FlightFeedService
    let scenario: FeedNetworkScenario

    private var writesFail: Bool { scenario == .offline }

    func account() async throws -> FeedAccount? { try await base.account() }
    func setDisplayName(_ name: String) async throws -> FeedAccount {
        if writesFail { throw scenario.error() }
        return try await base.setDisplayName(name)
    }
    func deleteAccount() async throws { try await base.deleteAccount() }
    func posts(scope: FeedScope, routes: [String], before: String?) async throws -> FeedPage { throw scenario.error() }
    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?) async throws -> FeedPost {
        if writesFail { throw scenario.error() }
        return try await base.createPost(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight)
    }
    func deletePost(_ postID: String) async throws {
        if writesFail { throw scenario.error() }
        try await base.deletePost(postID)
    }
    func setLiked(_ liked: Bool, postID: String) async throws -> FeedLikeResult {
        if writesFail { throw scenario.error() }
        return try await base.setLiked(liked, postID: postID)
    }
    func comments(postID: String) async throws -> [FeedComment] { throw scenario.error() }
    func addComment(_ text: String, postID: String) async throws -> FeedComment {
        if writesFail { throw scenario.error() }
        return try await base.addComment(text, postID: postID)
    }
    func deleteComment(_ commentID: String) async throws { try await base.deleteComment(commentID) }
    func report(kind: String, id: String, reason: FeedReportReason) async throws { try await base.report(kind: kind, id: id, reason: reason) }
    func reportAccount(id: String, reason: FeedReportReason) async throws { try await base.reportAccount(id: id, reason: reason) }
    func setFollowing(_ on: Bool, accountID: String) async throws {
        if writesFail { throw scenario.error() }
        try await base.setFollowing(on, accountID: accountID)
    }
    func following() async throws -> [FeedAuthor] { try await base.following() }
    func setBlocked(_ on: Bool, accountID: String) async throws { try await base.setBlocked(on, accountID: accountID) }
    func blocked() async throws -> [FeedAuthor] { try await base.blocked() }
}
