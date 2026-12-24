import Foundation
import SwiftUI
import UIKit

/// The Linked devices sheet's state: the account's devices, a code while it's on show, and joining another account.
@MainActor
final class FeedLinksModel: ObservableObject {
    /// A code on show and when it stops working, by this device's clock.
    struct ShownCode: Equatable {
        var code: String
        var deadline: Date
    }

    @Published private(set) var devices: [FeedLinkedDevice] = []
    @Published private(set) var shown: ShownCode?
    @Published private(set) var isLoading = false
    @Published private(set) var isWorking = false
    /// Why the devices couldn't be loaded.
    @Published private(set) var loadFailure: FeedFailure?
    /// Why the last tap (a new code, a sign-out, joining) didn't work.
    @Published private(set) var problem: FeedFailure?
    /// What just went well: a device joined, this device joined.
    @Published private(set) var success: String?
    @Published private(set) var hasOtherAccount = false

    private var store: FlightFeedStore { FlightFeedStore.shared }
    private var service: FeedLinkService? { store.service as? FeedLinkService }

    func load() async {
        hasOtherAccount = store.hasOtherAccount
        guard store.account != nil else {
            devices = []
            return
        }
        guard let service else {
            loadFailure = FeedLinkError.failure(FeedLinkError.notOnServer)
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            devices = try await service.linkedDevices()
            loadFailure = nil
        } catch FlightFeedError.needsAccount {
            // Another device signed this one out: the sheet goes back to how it looks without an account.
            await store.checkAccount()
            devices = []
            shown = nil
            problem = .permanent(String(localized: "This device was signed out of its feed account."))
        } catch {
            loadFailure = FeedLinkError.failure(error)
        }
    }

    func makeCode() async {
        await run { service in
            let made = try await service.makeLinkCode()
            self.shown = ShownCode(code: made.code, deadline: FeedLinkRules.deadline(expiresAt: made.expiresAt))
        }
    }

    /// While a code is on show, looks every ten seconds whether a device joined with it, then says so and takes the
    /// code away. Quiet on failure. Ends with the code, or when the task is cancelled (the sheet closed).
    func watchForNewDevice() async {
        guard let watching = shown, store.mode == .remote else { return }
        let known = Set(devices.map(\.id))
        while !Task.isCancelled, shown == watching, watching.deadline > .now {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, shown == watching else { return }
            guard let list = try? await service?.linkedDevices() else { continue }
            guard let joined = list.first(where: { !$0.current && !known.contains($0.id) }), !known.isEmpty else { continue }
            devices = list
            shown = nil
            say(String(localized: "\(joined.title) is linked to your feed account."))
            return
        }
    }

    func signOut(_ device: FeedLinkedDevice) async {
        await run { service in
            do {
                try await service.signOutDevice(device.id)
            } catch FeedLinkError.deviceGone {
                // Gone is what was asked for.
            }
            // The server drops a waiting code with the device, in case that device had made it.
            self.shown = nil
            self.devices.removeAll { $0.id == device.id }
        }
        await load()
    }

    /// True once this device uses the other account. `routes` are the feed's, to load its posts again.
    func join(code: String, routes: [String]) async -> Bool {
        let joined = await run { _ in
            try await self.store.joinAccount(code: code, deviceName: UIDevice.current.model)
        }
        await finishChange(joined, routes: routes)
        return joined
    }

    func switchAccount(routes: [String]) async {
        let switched = await run { _ in try await self.store.switchAccount() }
        await finishChange(switched, routes: routes)
    }

    private func finishChange(_ changed: Bool, routes: [String]) async {
        guard changed else {
            await load()
            return
        }
        shown = nil
        loadFailure = nil
        if let name = store.account?.displayName {
            say(String(localized: "This device now uses the feed account \(name)."))
        }
        await load()
        await store.refresh(routes: routes)
    }

    /// Runs one tap's work, one at a time, and keeps what went wrong for the screen.
    @discardableResult
    private func run(_ work: (FeedLinkService) async throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        success = nil
        do {
            guard let service else { throw FeedLinkError.notOnServer }
            try await work(service)
            return true
        } catch FlightFeedError.needsAccount {
            await load()
            return false
        } catch {
            let failure = FeedLinkError.failure(error)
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
