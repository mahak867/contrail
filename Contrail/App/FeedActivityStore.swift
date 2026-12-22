import Foundation
import SwiftUI

/// The Activity screen's state and the feed's unread badge. It talks to whichever feed service FlightFeedStore
/// connected (your server, or the made-up feed for screenshots and UI tests).
@MainActor
final class FeedActivityStore: ObservableObject {
    static let shared = FeedActivityStore()

    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        /// No feed account yet: activity belongs to an account.
        case needsAccount
        /// The server runs the feed but not activity yet (an older version).
        case notOnServer
        case failed(String)
    }

    @Published private(set) var groups: [FeedActivityGroup] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var badge: FeedActivityUnread = .none
    @Published private(set) var hasMore = false
    @Published private(set) var isLoadingMore = false
    /// A refresh or follow that failed while lines were on show: shown above them instead of replacing them.
    @Published var notice: String?
    /// Follow back taps, by account id, until the next load says the same.
    @Published private var followChanges: [String: Bool] = [:]

    private var next: String?

    private init() {}

    private var service: FeedActivityService? {
        FlightFeedStore.shared.service as? FeedActivityService
    }

    var badgeText: String? { FeedActivityText.badge(badge) }

    // MARK: Badge

    /// Asks for the badge. Quiet on failure: the badge just stays as it was.
    func refreshBadge() async {
        guard let service, FlightFeedStore.shared.account != nil else {
            badge = .none
            return
        }
        if let u = try? await service.activityUnread() { badge = u }
    }

    /// Keeps the badge fresh while the feed is on screen: now, then every `seconds`. Ends when the task is cancelled.
    func watchBadge(every seconds: UInt64 = 60) async {
        while !Task.isCancelled {
            await refreshBadge()
            // Screenshots and UI tests never change underneath, so once is enough there.
            if FlightFeedStore.shared.mode == .local { return }
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
        }
    }

    // MARK: Lines

    /// Loads the newest page, then marks it read. Lines that were new keep their dot until the next refresh.
    func refresh() async {
        guard let service else {
            phase = .failed(FlightFeedError.noServer.localizedDescription)
            return
        }
        if groups.isEmpty { phase = .loading }
        do {
            let page = try await service.activity(before: nil)
            groups = page.groups
            next = page.next
            hasMore = page.next != nil
            followChanges = [:]
            phase = .loaded
            notice = nil
        } catch {
            fail(error)
            return
        }
        await markRead()
    }

    /// The next page, when the last line on show appears.
    func loadMore() async {
        guard let service, let cursor = next, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await service.activity(before: cursor)
            groups = FeedActivityPaging.append(page.groups, to: groups)
            next = page.next
            hasMore = page.next != nil
            await markRead()
        } catch {
            notice = error.localizedDescription
        }
    }

    private func markRead() async {
        guard let service, groups.contains(where: { $0.unread }), let newest = FeedActivityPaging.newestID(groups) else { return }
        if let s = try? await service.markActivitySeen(upTo: newest) { badge = s.badge }
    }

    private func fail(_ error: Error) {
        let feedError = error as? FlightFeedError
        if feedError == .needsAccount {
            groups = []
            phase = .needsAccount
        } else if feedError == .notFound {
            phase = .notOnServer
        } else if !groups.isEmpty {
            notice = error.localizedDescription
            phase = .loaded
        } else {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Following back

    func isFollowing(_ actor: FeedActivityActor) -> Bool {
        if let changed = followChanges[actor.id] { return changed }
        return actor.following || FlightFeedStore.shared.followingIDs.contains(actor.id)
    }

    func setFollowing(_ on: Bool, _ actor: FeedActivityActor) async {
        let feed = FlightFeedStore.shared
        feed.lastError = nil
        await feed.setFollowing(on, actor.author)
        if let message = feed.lastError {
            notice = message
            feed.lastError = nil
        } else {
            followChanges[actor.id] = on
        }
    }

    /// The post a line is about, when the feed has it loaded (to open its comments).
    func loadedPost(for g: FeedActivityGroup) -> FeedPost? {
        guard let id = g.post?.id else { return nil }
        return FlightFeedStore.shared.posts.first { $0.id == id }
    }
}
