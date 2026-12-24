import Foundation
import SwiftUI

// For You's state beside FlightFeedStore: which scope the feed opens on, how a page is fetched for For You, and the
// trending chips with the topic picked from them.

extension FeedScope {
    /// Where the feed opens: For You. The UI tests and the older feed screenshots were made for Everyone, so they keep
    /// it; `-contrail.shot.feed foryou` opens on For You.
    static var initial: FeedScope {
        if ScreenshotScenario.isUITest { return .everyone }
        if let screen = ScreenshotScenario.feedScreen, screen != "foryou" { return .everyone }
        return .forYou
    }

    /// The three segments along the top.
    static let segments: [FeedScope] = [.forYou, .following, .everyone]
    /// The rest, in the menu beside them.
    static let more: [FeedScope] = [.myRoutes, .mine]
}

extension FlightFeedStore {
    /// One page for the current scope. For You comes from the ranked service, narrowed to the picked trending topic;
    /// its first page also reads trending again, alongside.
    func fetchPage(_ service: FlightFeedService, scope requested: FeedScope? = nil, routes: [String], before: String?) async throws -> FeedPage {
        let scope: FeedScope = requested ?? self.scope
        if scope == .forYou, let ranked = service as? RankedFeedService {
            let topic: FeedTopic? = FeedTrendingStore.shared.topic
            if before == nil {
                Task { await FeedTrendingStore.shared.load(from: service) }
            }
            return try await ranked.forYou(topic: topic, before: before)
        }
        return try await service.posts(scope: scope, routes: routes, before: before)
    }
}

/// The trending chips over For You and the one picked, if any.
@MainActor
final class FeedTrendingStore: ObservableObject {
    static let shared = FeedTrendingStore()

    @Published private(set) var trending: FeedTrending = .empty
    @Published private(set) var topic: FeedTopic?

    private init() {}

    var chips: [FeedTrendChip] { trending.chips() }

    /// Reads trending from the feed's service. Keeps what it had when the read fails.
    func load(from service: FlightFeedService?) async {
        guard let ranked = service as? RankedFeedService else {
            trending = .empty
            topic = nil
            return
        }
        if let t = try? await ranked.trending() { trending = t }
    }

    /// Picks a topic, or clears it when it is the one already picked.
    func toggle(_ t: FeedTopic) {
        topic = topic == t ? nil : t
    }

    func clear() {
        topic = nil
    }
}
