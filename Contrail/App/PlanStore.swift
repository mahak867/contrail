import Combine
import Foundation

/// Contrail Premium's state for the screens and the alerts: what the server says this account may use, what the App
/// Store sells, and the purchase going on.
///
/// Only an answer from the server unlocks anything. A purchase is a signed transaction to hand to the server; it is
/// finished with the App Store once the server has taken it, and not before, so a payment made while the server is out
/// of reach is sent again by itself on the next launch or return to the app.
@MainActor
final class PlanStore: ObservableObject {
    static let shared = PlanStore.standard()

    enum Offers: Equatable {
        case notLoaded, loading
        case ready([PlanProduct])
        /// Nothing to sell now, with the reason.
        case unavailable(String)
    }

    /// Where a purchase or a restore stands, for the paywall and the plan page.
    enum Phase: Equatable {
        case idle
        case purchasing
        case restoring
        /// Ask to Buy, or the bank is still checking.
        case pending
        /// The payment went through and the server hasn't been reached yet.
        case paidButNotSent
        /// The subscription is on another Contrail account; Restore moves it here.
        case onAnotherAccount
        case nothingToRestore
        case failed(String)
        case done

        var isBusy: Bool { self == .purchasing || self == .restoring }
    }

    @Published private(set) var kept: PlanEntitlement?
    @Published private(set) var offers: Offers = .notLoaded
    @Published private(set) var phase: Phase = .idle
    /// What went wrong switching the feed mark, shown under the switch.
    @Published private(set) var badgeFailure: String?

    /// What became of one transaction handed to the server.
    private enum Delivery: Equatable {
        case taken(premium: Bool)
        case refused(PlanError)
        /// Not decided: no connection, or a server in trouble. The transaction stays unfinished.
        case later
    }

    /// The server in use now. `service` is only called to ask it something: it reads this device's feed key.
    struct Server {
        var address: String
        var service: @MainActor () -> PlanServing
    }

    private let server: @MainActor () -> Server?
    private let storefront: PlanStorefront
    private let save: (PlanEntitlement?) -> Void
    private let now: () -> Date

    /// Counts answers taken, so a slow `GET /v1/plan` can't undo a purchase that finished while it was out.
    private var answersTaken = 0
    private var refreshing: Task<Void, Never>?
    /// Don't ask before this (a 429's Retry-After).
    private var quietUntil: Date?
    private var delivering: [UInt64: Task<Delivery, Never>] = [:]
    private var listening: Task<Void, Never>?
    private var serverChanges: AnyCancellable?

    init(server: @escaping @MainActor () -> Server?, storefront: PlanStorefront, load: @escaping () -> PlanEntitlement?,
         save: @escaping (PlanEntitlement?) -> Void, now: @escaping () -> Date = { Date() }) {
        self.server = server
        self.storefront = storefront
        self.save = save
        self.now = now
        kept = load()
    }

    /// The app's own store: the server from Settings, the App Store and the Keychain. Screenshot runs and UI tests get
    /// made-up ones, with plans off unless a launch argument asks for them.
    private static func standard() -> PlanStore {
        #if DEBUG
        if ScreenshotScenario.isActive || ScreenshotScenario.isUITest { return PlanSamples.store() }
        #endif
        let keychainKey = "plan.answer"
        return PlanStore(
            server: {
                guard let base = BackendSync.shared.baseURL else { return nil }
                return Server(address: base.absoluteString, service: {
                    RemotePlanService(client: PlanClient(baseURL: base, identity: FlightFeedStore.identity()))
                })
            },
            storefront: AppStorePlanStorefront(),
            load: {
                guard let s = Keychain.get(keychainKey) else { return nil }
                return try? JSONDecoder().decode(PlanEntitlement.self, from: Data(s.utf8))
            },
            save: { kept in
                let data = kept.flatMap { try? JSONEncoder().encode($0) }
                Keychain.set(data.map { String(decoding: $0, as: UTF8.self) }, for: keychainKey)
            })
    }

    // MARK: What this device may use

    /// The kept answer, if it came from the server in use now and says plans are on. Without a server, plans are off.
    private var entitlement: PlanEntitlement? {
        guard let kept, kept.answer.enabled, server()?.address == kept.server else { return nil }
        return kept
    }

    /// When the server in use now last answered.
    private var lastAnswer: Date? { kept.flatMap { $0.server == server()?.address ? $0.receivedAt : nil } }

    /// Whether anything about Premium shows at all.
    var plansOn: Bool { entitlement.plansOn }

    /// The answer that counts now; nil while plans are off.
    var answer: PlanAnswer? { plansOn ? entitlement.current(at: now()) : nil }

    var isPremium: Bool { answer?.isPremium ?? false }

    func isLocked(_ feature: PlanFeature) -> Bool { entitlement.access(feature, at: now()).isLocked }

    /// The flight as this plan may show it: without the forecast while early warnings are locked.
    func visible(_ flight: Flight) -> Flight { PlanGate.visible(flight, earlyWarnings: !isLocked(.earlyWarnings)) }

    // MARK: Asking the server

    /// Called once the app is on screen: asks for the plan, starts listening to the App Store and sends what it holds.
    func start() async {
        guard listening == nil else { return }
        let updates = storefront.updates()
        listening = Task { [weak self] in
            for await t in updates { await self?.received(t) }
        }
        // A server added, changed or removed in Settings changes what is open here at once.
        serverChanges = BackendSync.shared.$serverURL.dropFirst().removeDuplicates().sink { [weak self] _ in
            Task { @MainActor [weak self] in await self?.serverChanged() }
        }
        await refresh()
        await sendHeldTransactions(includingCurrent: true)
    }

    /// The app came to the foreground: asks again when the last answer is over an hour old, and sends a purchase the
    /// server hasn't confirmed yet.
    func becameActive() async {
        guard listening != nil else { return }
        if PlanRefresh.isDue(last: lastAnswer, now: now()) { await refresh() }
        await sendHeldTransactions(includingCurrent: false)
    }

    /// Background refresh: keeps the answer of someone with plans on from running out while the app stays closed, so
    /// their early warnings don't stop.
    func refreshInBackground() async {
        guard plansOn, PlanRefresh.isDue(last: lastAnswer, now: now(), after: PlanRefresh.backgroundAge) else { return }
        await refresh()
    }

    /// Asks for the plan. Any error keeps the last answer; it never locks anything.
    func refresh() async {
        if let refreshing {
            await refreshing.value
            return
        }
        let task = Task { await self.ask() }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func ask() async {
        guard let s = server() else { return }
        if let quietUntil, now() < quietUntil { return }
        let before = answersTaken
        do {
            let fresh = try await s.service().plan()
            // A purchase or another server got in first.
            guard answersTaken == before, server()?.address == s.address else { return }
            take(fresh, from: s)
        } catch PlanError.rateLimited(let wait) {
            quietUntil = now().addingTimeInterval(wait ?? 60)
        } catch {
            return
        }
    }

    private func take(_ answer: PlanAnswer, from s: Server) {
        answersTaken += 1
        let fresh = PlanEntitlement(server: s.address, answer: answer, receivedAt: now())
        kept = fresh
        save(fresh)
        // Whatever the last try ended with, Premium is on now.
        if answer.isPremium, phase == .paidButNotSent || phase == .onAnotherAccount { phase = .done }
    }

    private func serverChanged() async {
        // The screens read `plansOn`, which depends on the address as well as on what is published here.
        objectWillChange.send()
        offers = .notLoaded
        quietUntil = nil
        await refresh()
        await sendHeldTransactions(includingCurrent: true)
    }

    // MARK: Transactions

    /// Hands one transaction to the server and finishes it once the server has taken it.
    private func deliver(_ t: PlanTransaction, restore: Bool) async -> Delivery {
        // The purchase and Transaction.updates can bring the same transaction at once: one question is enough.
        if !restore, let running = delivering[t.id] { return await running.value }
        let task = Task { await self.send(t, restore: restore) }
        delivering[t.id] = task
        let result = await task.value
        delivering[t.id] = nil
        return result
    }

    private func send(_ t: PlanTransaction, restore: Bool) async -> Delivery {
        guard let s = server() else { return .later }
        do {
            let answer = try await s.service().send(transaction: t.jws, restore: restore)
            take(answer, from: s)
            await storefront.finish(t.id)
            return .taken(premium: answer.isPremium)
        } catch let e as PlanError where e.refusesTransaction {
            return .refused(e)
        } catch {
            return .later
        }
    }

    /// A transaction that arrived by itself: a renewal, a refund, an approved Ask to Buy, a purchase on another device.
    private func received(_ t: PlanTransaction) async {
        guard plansOn else { return }
        settle(await deliver(t, restore: false), quietly: true)
    }

    /// Sends purchases the server hasn't confirmed, and at launch also what this Apple Account has now.
    private func sendHeldTransactions(includingCurrent: Bool) async {
        guard plansOn else { return }
        var list = await storefront.unfinished()
        if includingCurrent { list += await storefront.currentEntitlements() }
        var seen = Set<UInt64>()
        for t in list where seen.insert(t.id).inserted {
            settle(await deliver(t, restore: false), quietly: true)
        }
    }

    /// Shows what became of a transaction. `quietly`: nobody is waiting for it, so only news worth telling shows.
    private func settle(_ delivery: Delivery, quietly: Bool) {
        if quietly && phase.isBusy { return }
        switch delivery {
        case .taken(let premium):
            if premium {
                // An unasked renewal says nothing; a purchase the person was waiting for does.
                if !quietly || phase == .pending || phase == .paidButNotSent { phase = .done }
            } else if !quietly || phase == .paidButNotSent {
                phase = .failed(PlanError.noPlan.localizedDescription)
            }
        case .refused(.onAnotherAccount):
            if !isPremium { phase = .onAnotherAccount }
        case .refused(let e):
            if !quietly || phase == .paidButNotSent { phase = .failed(e.localizedDescription) }
        case .later:
            if !isPremium { phase = .paidButNotSent }
        }
    }

    // MARK: Buying

    /// The paywall opened: forgets how the last try ended, and gets the plan and the prices up to date.
    func paywallOpened() async {
        switch phase {
        case .failed, .nothingToRestore, .done: phase = .idle
        default: break
        }
        if case .ready = offers { return }
        await loadOffers()
    }

    func loadOffers() async {
        guard offers != .loading else { return }
        offers = .loading
        guard let s = server() else {
            offers = .unavailable(PlanError.noServer.localizedDescription)
            return
        }
        do {
            // Nothing is offered that the server couldn't confirm afterwards.
            guard try await s.service().takesApplePurchases() else { throw PlanError.providerOff }
            let found = try await storefront.products()
            offers = found.isEmpty ? .unavailable(PlanError.providerOff.localizedDescription) : .ready(found)
        } catch let e as PlanError {
            offers = .unavailable(e.localizedDescription)
        } catch {
            offers = .unavailable(String(localized: "The App Store's prices couldn't be loaded. Check your connection and try again."))
        }
    }

    func buy(_ period: PlanPeriod) async {
        guard !phase.isBusy, phase != .paidButNotSent else { return }
        guard let s = server() else {
            phase = .failed(PlanError.noServer.localizedDescription)
            return
        }
        phase = .purchasing
        let token: UUID
        do {
            // Bought a moment ago on the web or another device: nobody pays twice.
            await refresh()
            if isPremium {
                phase = .done
                return
            }
            token = try await s.service().accountToken()
        } catch {
            // Nothing has been paid yet, so any reason will do.
            phase = .failed((error as? PlanError ?? .unexpected).localizedDescription)
            return
        }
        do {
            switch try await storefront.purchase(period, accountToken: token) {
            case .bought(let t): settle(await deliver(t, restore: false), quietly: false)
            case .pending: phase = .pending
            case .cancelled: phase = .idle
            case .unverified:
                phase = .failed(String(localized: "This device couldn't verify the App Store's receipt, so Premium wasn't turned on. If you were charged, Restore purchases tries again."))
            }
        } catch let e as PlanError {
            phase = .failed(e.localizedDescription)
        } catch {
            phase = .failed(String(localized: "The App Store couldn't finish the purchase. Nothing was turned on. Try again in a moment."))
        }
    }

    /// Restore purchases: the only thing that moves a subscription here from another Contrail account.
    func restore() async {
        guard !phase.isBusy else { return }
        guard let s = server() else {
            phase = .failed(PlanError.noServer.localizedDescription)
            return
        }
        phase = .restoring
        do {
            try await storefront.sync()
        } catch {
            // Closing the App Store's sign-in is a change of mind, not a failure. What the device already knows of can
            // still be restored without it.
        }
        let mine = await storefront.currentEntitlements()
        guard !mine.isEmpty else {
            await refresh()
            phase = isPremium ? .done : .nothingToRestore
            return
        }
        // The account the subscription moves to; made without a name when there is none.
        _ = try? await s.service().accountToken()
        var last = Delivery.later
        for t in mine {
            last = await deliver(t, restore: true)
            if last == .taken(premium: true) { break }
        }
        settle(last, quietly: false)
    }

    /// Try again after a payment the server hasn't heard of.
    func sendAgain() async {
        guard !phase.isBusy else { return }
        quietUntil = nil
        await refresh()
        await sendHeldTransactions(includingCurrent: true)
    }

    // MARK: Managing

    /// The App Store's page for changing or cancelling the subscription.
    func manageInAppStore() async {
        try? await storefront.showManageSubscriptions()
        await refresh()
    }

    /// Shows or hides the Premium mark in the feed: at once on screen, put back if the server doesn't take it.
    func setBadge(_ show: Bool) async {
        guard let s = server(), var changed = kept, changed.server == s.address, changed.answer.badge != show else { return }
        badgeFailure = nil
        changed.answer.badge = show
        kept = changed
        do {
            try await s.service().setBadge(show)
            if let kept { save(kept) }
        } catch {
            kept?.answer.badge = !show
            badgeFailure = (error as? PlanError ?? .unexpected).localizedDescription
        }
    }
}
