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
        /// A purchase was paid for and the server hasn't confirmed it yet.
        case paidButNotSent
        /// The subscription is on another Contrail account. The notice says what moving it does there; Restore then moves it.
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

    /// Why the account couldn't be deleted, shown under its button.
    @Published private(set) var deletionFailure: String?
    @Published private(set) var isDeletingAccount = false

    /// What became of one transaction handed to the server.
    private enum Delivery: Equatable {
        case taken(premium: Bool)
        case refused(PlanError)
        /// Not decided, with the reason: no connection, or a server that is busy or in trouble. The transaction stays
        /// unfinished.
        case later(PlanError)
    }

    /// The server in use now.
    struct Server {
        var address: String
        /// Whether it sells Premium. Takes no token.
        var info: @MainActor () async throws -> PlanServerInfo
        /// Only called once the server has said that plans are on: it reads this device's feed key, and makes one when
        /// there is none.
        var service: @MainActor () -> PlanServing
    }

    /// A yes or no that outlives the app, for tests to stand in for.
    struct Flag {
        var get: () -> Bool
        var set: (Bool) -> Void
    }

    /// One question to the server that is still out.
    private struct Refresh {
        var id: Int
        var address: String
        var task: Task<PlanError?, Never>
    }

    private let server: @MainActor () -> Server?
    private let storefront: PlanStorefront
    private let save: (PlanEntitlement?) -> Void
    private let now: () -> Date
    /// Set when the account was deleted here: nothing goes to the server by itself after that, because sending what the
    /// App Store holds would make a new account. Buying or restoring clears it.
    private let sendsNothing: Flag

    /// Counts answers taken and changes made, so a slow `GET /v1/plan` can't undo what finished while it was out.
    private var answersTaken = 0
    private var refreshing: Refresh?
    private var refreshCount = 0
    /// Don't ask before this (a 429's Retry-After).
    private var quietUntil: Date?
    /// The last question without an answer, so a server that is down isn't asked on every return to the app.
    private var lastFailure: (address: String, at: Date)?
    private var delivering: [UInt64: Task<Delivery, Never>] = [:]
    private var listening: Task<Void, Never>?
    private var serverChanges: AnyCancellable?

    init(server: @escaping @MainActor () -> Server?, storefront: PlanStorefront, load: @escaping () -> PlanEntitlement?,
         save: @escaping (PlanEntitlement?) -> Void, sendsNothing: Flag = Flag(get: { false }, set: { _ in }),
         now: @escaping () -> Date = { Date() }) {
        self.server = server
        self.storefront = storefront
        self.save = save
        self.sendsNothing = sendsNothing
        self.now = now
        kept = load()
    }

    /// The app's own store: the server this build came with or the one from Settings, the App Store and the Keychain.
    /// Screenshot runs and UI tests get made-up ones, with plans off unless a launch argument asks for them.
    private static func standard() -> PlanStore {
        #if DEBUG
        if ScreenshotScenario.isActive || ScreenshotScenario.isUITest { return PlanSamples.store() }
        #endif
        let keychainKey = "plan.answer", quietKey = "plan.sendsNothing"
        let builtIn = PlanServerAddress.builtIn(Bundle.main.object(forInfoDictionaryKey: PlanServerAddress.infoKey))
        return PlanStore(
            server: {
                guard let base = PlanServerAddress.inUse(builtIn: builtIn, typed: BackendSync.shared.baseURL) else { return nil }
                return Server(address: base.absoluteString, info: { try await PlanServerInfo.ask(base) }, service: {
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
            },
            sendsNothing: Flag(get: { Keychain.get(quietKey) != nil }, set: { Keychain.set($0 ? "1" : nil, for: quietKey) }))
    }

    // MARK: What this device may use

    // The last answer counts whichever server is set now. Removing the address, or typing another one, changes nothing
    // until a server has answered.

    /// Whether anything about Premium shows at all.
    var plansOn: Bool { kept.plansOn }

    /// The answer that counts now; nil while plans are off.
    var answer: PlanAnswer? { plansOn ? kept.current(at: now()) : nil }

    var isPremium: Bool { answer?.isPremium ?? false }

    func isLocked(_ feature: PlanFeature) -> Bool { kept.access(feature, at: now()).isLocked }

    /// The flight as this plan may show it: without the forecast while early warnings are locked.
    func visible(_ flight: Flight) -> Flight { PlanGate.visible(flight, earlyWarnings: !isLocked(.earlyWarnings)) }

    /// When the server in use now last answered.
    private var lastAnswer: Date? { kept.flatMap { $0.server == server()?.address ? $0.receivedAt : nil } }

    /// Whether this server itself has said that plans are on. Nothing is sent to one that hasn't.
    private func sellsPremium(_ s: Server) -> Bool { kept.plansOn && kept?.server == s.address }

    // MARK: Asking the server

    /// Called once the app is on screen: asks for the plan, starts listening to the App Store and sends what it holds.
    func start() async {
        guard listening == nil else { return }
        let updates = storefront.updates()
        listening = Task { [weak self] in
            for await t in updates { await self?.received(t) }
        }
        // A server added or changed in Settings is asked at once.
        serverChanges = BackendSync.shared.$serverURL.dropFirst().removeDuplicates().sink { [weak self] _ in
            Task { @MainActor [weak self] in await self?.serverChanged() }
        }
        await refresh()
        await sendHeldTransactions(includingCurrent: true)
    }

    /// The app came to the foreground: asks again when the last answer is over an hour old (and the server didn't just
    /// fail to answer), and sends a purchase it hasn't confirmed yet.
    func becameActive() async {
        guard listening != nil else { return }
        if PlanRefresh.isDue(last: lastAnswer, now: now()), !failedLately { await refresh() }
        await sendHeldTransactions(includingCurrent: false)
    }

    private var failedLately: Bool {
        guard let lastFailure, lastFailure.address == server()?.address else { return false }
        return !PlanRefresh.isDue(last: lastFailure.at, now: now(), after: PlanRefresh.failureAge)
    }

    /// Background refresh: keeps the answer of someone with plans on from running out while the app stays closed, so
    /// their early warnings don't stop.
    func refreshInBackground() async {
        guard plansOn, PlanRefresh.isDue(last: lastAnswer, now: now(), after: PlanRefresh.backgroundAge) else { return }
        await refresh()
    }

    /// Asks for the plan. Any error keeps the last answer; it never locks anything.
    func refresh() async { _ = await ask(fresh: false) }

    /// This device uses another feed account now (it joined one, or switched): the plan belongs to the account, so an
    /// answer asked for before doesn't count.
    func accountChanged() async {
        guard plansOn else { return }
        _ = await ask(fresh: true)
    }

    /// Asks the server in use now and returns why there was no answer, or nil when there was one.
    ///
    /// Joins a question already out to the same server. One out to another server is waited for, then this one is
    /// asked. `fresh` takes only an answer asked for from now on, whatever is already running, and asks even in a
    /// quiet period: before a purchase, "I didn't ask" is not good enough.
    private func ask(fresh: Bool) async -> PlanError? {
        let before = refreshCount
        while let running = refreshing {
            let failure = await running.task.value
            if running.address == server()?.address, !fresh || running.id > before { return failure }
        }
        guard let s = server() else { return .noServer }
        refreshCount += 1
        let id = refreshCount
        let task = Task { () -> PlanError? in
            let failure = await self.question(s, evenIfQuiet: fresh)
            // Cleared here and not by whoever waits, so nobody can find a finished question and wait for it again.
            if self.refreshing?.id == id { self.refreshing = nil }
            return failure
        }
        refreshing = Refresh(id: id, address: s.address, task: task)
        return await task.value
    }

    private func question(_ s: Server, evenIfQuiet: Bool) async -> PlanError? {
        if !evenIfQuiet, let quietUntil, now() < quietUntil {
            return .rateLimited(retryAfter: quietUntil.timeIntervalSince(now()))
        }
        let before = answersTaken
        do {
            // While plans are off, only the question that takes no token is asked, and no feed key is made for it.
            var on = sellsPremium(s)
            if !on { on = try await s.info().plansOn }
            var fresh = PlanAnswer(enabled: false)
            if on { fresh = try await s.service().plan() }
            guard server()?.address == s.address else { return .unexpected }
            // A purchase got in first: what it brought is newer.
            if answersTaken == before { take(fresh, from: s) }
            return nil
        } catch {
            let e = error as? PlanError ?? .unexpected
            if server()?.address == s.address {
                if case .rateLimited(let wait) = e {
                    quietUntil = now().addingTimeInterval(wait ?? 60)
                } else {
                    lastFailure = (s.address, now())
                }
            }
            return e
        }
    }

    private func take(_ answer: PlanAnswer, from s: Server) {
        answersTaken += 1
        lastFailure = nil
        let fresh = PlanEntitlement(server: s.address, answer: answer, receivedAt: now())
        kept = fresh
        save(fresh)
        // Whatever the last try ended with, Premium is on now.
        guard answer.isPremium else { return }
        switch phase {
        case .pending, .paidButNotSent, .onAnotherAccount: phase = .done
        case .failed, .nothingToRestore: phase = .idle
        case .idle, .purchasing, .restoring, .done: break
        }
    }

    private func serverChanged() async {
        offers = .notLoaded
        quietUntil = nil
        lastFailure = nil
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
        guard let s = server() else { return .later(.noServer) }
        if !sellsPremium(s) {
            // Another server was set and hasn't been asked yet.
            if let failure = await ask(fresh: false) { return .later(failure) }
            guard sellsPremium(s) else { return .later(.plansOff) }
        }
        do {
            let answer = try await s.service().send(transaction: t.jws, restore: restore)
            take(answer, from: s)
            await storefront.finish(t.id)
            return .taken(premium: answer.isPremium)
        } catch {
            let e = error as? PlanError ?? .unexpected
            return e.refusesTransaction ? .refused(e) : .later(e)
        }
    }

    /// Leaves out what an upgrade replaced, and finishes it: it is over, and the server has nothing to learn from it.
    private func live(_ list: [PlanTransaction]) async -> [PlanTransaction] {
        for t in list where t.isUpgraded { await storefront.finish(t.id) }
        return list.filter { !$0.isUpgraded }
    }

    /// Whether transactions may go to the server without anyone asking for it.
    private var sendsByItself: Bool {
        guard !sendsNothing.get(), let s = server() else { return false }
        return sellsPremium(s)
    }

    /// A transaction that arrived by itself: a renewal, a refund, an approved Ask to Buy, a purchase on another device.
    private func received(_ t: PlanTransaction) async {
        guard sendsByItself else { return }
        for t in await live([t]) { settleQuietly(await deliver(t, restore: false), t, held: true) }
    }

    /// Sends purchases the server hasn't confirmed, and at launch also what this Apple Account has now.
    private func sendHeldTransactions(includingCurrent: Bool) async {
        guard sendsByItself else { return }
        let held = await live(storefront.unfinished())
        var list = held
        if includingCurrent { list += await live(storefront.currentEntitlements()) }
        var seen = Set<UInt64>()
        for t in list where seen.insert(t.id).inserted {
            // The account may be deleted while this runs.
            guard sendsByItself else { return }
            settleQuietly(await deliver(t, restore: false), t, held: held.contains(t))
        }
        // The payment that was waiting has been dealt with some other way.
        if phase == .paidButNotSent, !held.contains(where: \.isPurchase) { phase = .idle }
    }

    /// Shows what became of a transaction nobody is waiting for: only news worth telling. (Premium turning on is
    /// told by `take`.) `held`: the App Store still counts it as unfinished.
    private func settleQuietly(_ delivery: Delivery, _ t: PlanTransaction, held: Bool) {
        guard !phase.isBusy, !isPremium else { return }
        switch delivery {
        case .taken:
            if phase == .paidButNotSent { phase = .failed(PlanError.noPlan.localizedDescription) }
        case .refused(.onAnotherAccount):
            // After a restore that failed, its own words stay: they say more than this.
            if case .failed = phase { return }
            phase = .onAnotherAccount
        case .refused(let e):
            if phase == .paidButNotSent { phase = .failed(e.localizedDescription) }
        case .later:
            // Only a purchase was paid for just now; a renewal or an old subscription wasn't.
            if held && t.isPurchase { phase = .paidButNotSent }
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
            let info = try await s.info()
            guard info.plansOn else { throw PlanError.plansOff }
            guard info.takesApple else { throw PlanError.providerOff }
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
        phase = .purchasing
        // Bought a moment ago on the web or another device: nobody pays twice. So without an answer from right now,
        // nothing is bought.
        if let failure = await ask(fresh: true) {
            phase = .failed(failure.localizedDescription)
            return
        }
        if isPremium {
            phase = .done
            return
        }
        guard let s = server(), sellsPremium(s) else {
            phase = .failed(PlanError.plansOff.localizedDescription)
            return
        }
        let token: UUID
        do {
            token = try await s.service().accountToken()
        } catch {
            // Nothing has been paid yet, so any reason will do.
            phase = .failed((error as? PlanError ?? .unexpected).localizedDescription)
            return
        }
        do {
            switch try await storefront.purchase(period, accountToken: token) {
            case .bought(let t):
                sendsNothing.set(false)
                switch await deliver(t, restore: false) {
                case .taken(let premium): phase = premium ? .done : .failed(PlanError.noPlan.localizedDescription)
                case .refused(.onAnotherAccount): phase = .onAnotherAccount
                case .refused(let e): phase = .failed(e.localizedDescription)
                case .later: phase = .paidButNotSent
                }
            case .pending:
                sendsNothing.set(false)
                phase = .pending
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

    /// Restore purchases. A subscription on another Contrail account moves here only once the person has been told that
    /// it stops working there: the first try stops at `onAnotherAccount`, which says so, and the next one moves it.
    func restore() async {
        guard !phase.isBusy else { return }
        guard server() != nil else {
            phase = .failed(PlanError.noServer.localizedDescription)
            return
        }
        let before = phase
        phase = .restoring
        phase = await restored(after: before)
    }

    /// Does the restoring and returns where it ended, which is never `restoring`.
    private func restored(after before: Phase) async -> Phase {
        let moves = before == .onAnotherAccount
        var syncFailed = false
        // What moves is already known, so the App Store isn't asked (and the password with it) a second time.
        if !moves {
            do {
                try await storefront.sync()
            } catch is CancellationError {
                return .idle
            } catch {
                // What the device already knows of can still be restored.
                syncFailed = true
            }
        }
        let mine = await live(storefront.currentEntitlements())
        guard !mine.isEmpty else {
            await refresh()
            if isPremium { return .done }
            guard syncFailed else { return .nothingToRestore }
            return .failed(String(localized: "The App Store couldn't be reached to look for your purchases. Check your connection and try again."))
        }
        sendsNothing.set(false)
        var result = Delivery.taken(premium: false)
        for t in mine {
            let delivery = await deliver(t, restore: moves)
            if delivery == .taken(premium: true) { return .done }
            // What went wrong first says more than "no plan".
            if result == .taken(premium: false) { result = delivery }
        }
        switch result {
        case .taken: return isPremium ? .done : .nothingToRestore
        case .refused(.onAnotherAccount): return .onAnotherAccount
        case .refused(let e): return .failed(e.localizedDescription)
        case .later(let e): return before == .paidButNotSent ? before : .failed(PlanCopy.restoreFailure(e, now: now()))
        }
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
        // An answer asked for before the server has the change would flip the switch back.
        answersTaken += 1
        let mark = answersTaken
        do {
            try await s.service().setBadge(show)
            answersTaken += 1
            if kept?.server == s.address {
                kept?.answer.badge = show
                save(kept)
            }
        } catch {
            if answersTaken == mark { kept?.answer.badge = !show }
            badgeFailure = (error as? PlanError ?? .unexpected).localizedDescription
        }
    }

    // MARK: The account

    /// Deletes this device's Contrail account, which a purchase makes even for someone who never used the feed. Returns
    /// the server it was deleted from, or nil when it wasn't.
    func deleteAccount() async -> String? {
        guard !isDeletingAccount else { return nil }
        deletionFailure = nil
        guard let s = server(), sellsPremium(s) else {
            deletionFailure = PlanError.noServer.localizedDescription
            return nil
        }
        isDeletingAccount = true
        defer { isDeletingAccount = false }
        do {
            try await s.service().deleteAccount()
        } catch {
            deletionFailure = (error as? PlanError ?? .unexpected).localizedDescription
            return nil
        }
        accountDeleted(on: s.address)
        return s.address
    }

    /// The account was deleted, here or from the feed's menu, and its plan went with it. What the App Store still holds
    /// stays there until the person buys or restores.
    func accountDeleted(on address: String?) {
        guard let s = server(), s.address == address else { return }
        sendsNothing.set(true)
        if sellsPremium(s) { take(PlanAnswer(enabled: true), from: s) }
        if !phase.isBusy { phase = .idle }
    }
}
