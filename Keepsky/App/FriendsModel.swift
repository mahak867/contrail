import Foundation
import SwiftUI

/// Friends with a feed account and everything a person can do with them: connect, answer, compare, stop.
/// One for the whole app, so the list, the sheets and the comparison show the same thing.
@MainActor
final class FriendsModel: ObservableObject {
    static let shared = FriendsModel()

    @Published private(set) var list: FriendsList?
    /// Why the list couldn't be loaded. A list from before stays on show.
    @Published private(set) var loadFailure: FeedFailure?
    /// Why the last tap didn't work.
    @Published private(set) var problem: FeedFailure?
    /// What just went well.
    @Published private(set) var success: String?
    @Published private(set) var isLoading = false
    @Published private(set) var isWorking = false

    private var store: FlightFeedStore { FlightFeedStore.shared }
    private var service: FriendsService? { store.service as? FriendsService }
    /// Whose list this is: another account on this iPhone has other friends.
    private var accountID: String?

    /// The totals last sent, so the same ones aren't sent twice. Missing: this account compares with nobody.
    private static let sentKey = "friends.sentTotals"
    private var sent: String? {
        get { UserDefaults.standard.string(forKey: Self.sentKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.sentKey) }
    }

    func load(flights: [Flight]) async {
        await store.connect()
        if store.account?.id != accountID {
            accountID = store.account?.id
            list = nil
            clearMessages()
        }
        guard let id = accountID, !isLoading else { return }
        guard let service else {
            loadFailure = FriendsError.failure(FriendsError.notOnServer)
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await service.friends()
            // The account may have changed while the answer was on its way.
            guard store.account?.id == id else { return }
            list = fresh
            loadFailure = nil
            if fresh.sharing { if sent == nil { sent = "" } } else { sent = nil }
            await sendTotalsIfChanged(flights)
        } catch FlightFeedError.needsAccount {
            await store.checkAccount()
            list = nil
        } catch {
            loadFailure = FriendsError.failure(error)
        }
    }

    /// Sends new totals when they changed since the last time, only for someone who compares. Quiet: the next visit
    /// tries again.
    func sendTotalsIfChanged(_ flights: [Flight]) async {
        guard let last = sent, store.account != nil, let service else { return }
        let card = FriendRules.card(from: flights), now = Self.stamp(card)
        guard now != last else { return }
        if (try? await service.sendTotals(card)) != nil { sent = now }
    }

    /// When the app comes to the front: someone comparing sees flights that landed since.
    func appBecameActive(flights: [Flight]) async {
        guard sent != nil else { return }
        await store.connect()
        await sendTotalsIfChanged(flights)
    }

    private static func stamp(_ card: CompareCard) -> String { String(decoding: FlightFeedClient.encode(card), as: UTF8.self) }

    // MARK: Connecting

    func makeInvite() async {
        await run { service in
            let made = try await service.newInvite()
            self.list?.invite = made
        }
    }

    func whoInvites(code: String) async -> InvitePerson? {
        var found: InvitePerson?
        await run { service in found = try await service.whoInvites(code: code) }
        return found
    }

    func askToConnect(_ person: FeedAuthor, code: String, flights: [Flight]) async -> Bool {
        let name = FriendRules.firstName(person.displayName)
        let done = await run { service in
            let friends = try await service.askToConnect(code: code)
            self.say(friends ? String(localized: "You and \(name) are connected.") : String(localized: "Asked. \(name) has to say yes, then you'll see them here."))
        }
        if done { await load(flights: flights) }
        return done
    }

    func answer(_ request: FriendRequest, yes: Bool, flights: [Flight]) async {
        let name = FriendRules.firstName(request.displayName)
        await run { service in
            try await service.answer(request.id, yes: yes)
            self.list?.requests.removeAll { $0.id == request.id }
            if yes { self.say(String(localized: "You and \(name) are connected.")) }
        }
        await load(flights: flights)
    }

    // MARK: Comparing

    func comparison(with id: String) async throws -> FriendComparison {
        await store.connect()
        guard let service else { throw FriendsError.notOnServer }
        return try await service.comparison(with: id)
    }

    /// Asks a friend to compare, or says yes to one who asked. This is the only way the first totals leave the iPhone.
    func agree(_ friend: Friend, flights: [Flight]) async -> Bool {
        let done = await run { service in
            let card = FriendRules.card(from: flights)
            let state = try await service.agreeToCompare(with: friend.id, card: card)
            self.sent = Self.stamp(card)
            self.say(state == .on ? String(localized: "You and \(friend.firstName) are comparing.") : String(localized: "Asked. You'll see it here once \(friend.firstName) says yes."))
        }
        await load(flights: flights)
        return done
    }

    /// Says no, takes the question back, or stops.
    func stop(_ id: String, flights: [Flight]) async -> Bool {
        let done = await run { service in try await service.stopComparing(with: id) }
        await load(flights: flights)
        return done
    }

    func clearMessages() {
        problem = nil
        success = nil
    }

    /// Runs one tap's work, one at a time, and keeps what went wrong for the screen.
    @discardableResult
    private func run(_ work: (FriendsService) async throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        clearMessages()
        do {
            guard let service else { throw FriendsError.notOnServer }
            try await work(service)
            return true
        } catch FlightFeedError.needsAccount {
            await store.checkAccount()
            return false
        } catch {
            let failure = FriendsError.failure(error)
            problem = failure
            AccessibilityNotification.Announcement(failure.message()).post()
            return false
        }
    }

    private func say(_ message: String) {
        success = message
        AccessibilityNotification.Announcement(message).post()
    }
}
