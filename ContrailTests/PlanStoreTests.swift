import XCTest
@testable import Contrail

private let address = "https://contrail.example"
private let elsewhere = "https://another.example"
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let premiumAnswer = PlanAnswer(enabled: true, plan: "premium", features: PlanFeature.allCases.map(\.rawValue), state: .active,
                                       source: .apple, period: .monthly, renews: true)
private let freeAnswer = PlanAnswer(enabled: true)
private let bought = PlanTransaction(id: 7, jws: "signed.by.apple")

/// The server: says who has what, and takes transactions unless told to fail.
@MainActor
private final class FakeServer: PlanServing {
    var current = freeAnswer
    var planError: PlanError?
    var sendError: PlanError?
    var takesApple = true
    /// The subscription is on another Contrail account until it is restored here.
    var ownedElsewhere = false
    let token = UUID()
    private(set) var sent: [(jws: String, restore: Bool)] = []
    private(set) var plansAsked = 0
    /// What `GET /v1/info` says; without it, what `current` says about plans.
    var infoError: PlanError?
    private(set) var infosAsked = 0
    /// Holds the next `GET /v1/plan` until `releasePlan()`, and answers it with what was true when it was asked.
    var holdsPlan = false
    private var held: CheckedContinuation<Void, Never>?

    func plan() async throws -> PlanAnswer {
        plansAsked += 1
        let answer = current
        if holdsPlan { await withCheckedContinuation { held = $0 } }
        if let planError { throw planError }
        return answer
    }

    var isHolding: Bool { held != nil }

    func releasePlan() {
        holdsPlan = false
        held?.resume()
        held = nil
    }

    func info() async throws -> PlanServerInfo {
        infosAsked += 1
        if let infoError { throw infoError }
        return PlanServerInfo(plansOn: current.enabled, takesApple: takesApple)
    }

    func accountToken() async throws -> UUID { token }

    func send(transaction jws: String, restore: Bool) async throws -> PlanAnswer {
        sent.append((jws, restore))
        if let sendError { throw sendError }
        if ownedElsewhere && !restore { throw PlanError.onAnotherAccount }
        ownedElsewhere = false
        current = premiumAnswer
        return current
    }

    func setBadge(_ show: Bool) async throws {
        if let sendError { throw sendError }
        current.badge = show
    }

    func deleteAccount() async throws {
        if let sendError { throw sendError }
        current = freeAnswer
    }
}

@MainActor
private final class FakeAppStore: PlanStorefront {
    var outcome = PlanPurchaseOutcome.bought(bought)
    var entitlements: [PlanTransaction] = []
    var waiting: [PlanTransaction] = []
    var listed: [PlanProduct] = [PlanProduct(period: .monthly, displayPrice: "₹149", price: 149, priceFormat: .init(code: "INR"))]
    private(set) var tokens: [UUID] = []
    private(set) var finished: [UInt64] = []
    private(set) var productsAsked = 0
    var syncError: Error?
    private(set) var syncs = 0
    private var stream: AsyncStream<PlanTransaction>.Continuation?

    func products() async throws -> [PlanProduct] {
        productsAsked += 1
        return listed
    }

    func purchase(_ period: PlanPeriod, accountToken: UUID) async throws -> PlanPurchaseOutcome {
        tokens.append(accountToken)
        if case .bought(let t) = outcome { waiting.append(t) }
        return outcome
    }

    func updates() -> AsyncStream<PlanTransaction> { AsyncStream { self.stream = $0 } }
    func arrive(_ t: PlanTransaction) { stream?.yield(t) }
    func currentEntitlements() async -> [PlanTransaction] { entitlements }
    func unfinished() async -> [PlanTransaction] { waiting }

    func finish(_ id: UInt64) async {
        finished.append(id)
        waiting.removeAll { $0.id == id }
    }

    func sync() async throws {
        syncs += 1
        if let syncError { throw syncError }
    }

    func showManageSubscriptions() async throws {}
}

@MainActor
final class PlanStoreTests: XCTestCase {
    private var server: FakeServer!
    /// The server at `elsewhere`.
    private var other: FakeServer!
    /// How often this device's feed key was asked for.
    private var keysRead = 0
    private var sendsNothing = false
    private var appStore: FakeAppStore!
    private var stored: PlanEntitlement?
    private var clock = t0
    private var inUse: String? = address

    override func setUp() async throws {
        server = FakeServer()
        other = FakeServer()
        keysRead = 0
        sendsNothing = false
        appStore = FakeAppStore()
        stored = nil
        clock = t0
        inUse = address
    }

    /// A launch of the app: what was stored before is still there.
    private func launch() -> PlanStore {
        PlanStore(server: { self.serverInUse() }, storefront: appStore, load: { self.stored }, save: { self.stored = $0 },
                  sendsNothing: PlanStore.Flag(get: { self.sendsNothing }, set: { self.sendsNothing = $0 }), now: { self.clock })
    }

    private func serverInUse() -> PlanStore.Server? {
        guard let inUse else { return nil }
        let fake: FakeServer = inUse == address ? server! : other!
        return PlanStore.Server(address: inUse, info: { try await fake.info() }, service: {
            self.keysRead += 1
            return fake
        })
    }

    private func waitUntil(_ condition: () -> Bool, _ message: String, line: UInt = #line) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), message, line: line)
    }

    // MARK: Asking

    func testPlansStayOffUntilTheServerSaysOtherwise() async {
        let store = launch()
        XCTAssertFalse(store.plansOn)
        XCTAssertNil(store.answer)
        XCTAssertFalse(store.isLocked(.earlyWarnings))

        server.current = PlanAnswer(enabled: false)
        await store.refresh()
        XCTAssertFalse(store.plansOn)
        XCTAssertFalse(store.isLocked(.fullReplays))

        server.current = freeAnswer
        await store.refresh()
        XCTAssertTrue(store.plansOn)
        XCTAssertTrue(store.isLocked(.fullReplays))
        XCTAssertEqual(stored?.answer, freeAnswer)
    }

    func testAnErrorKeepsTheLastAnswerUntilItRunsOut() async {
        server.current = premiumAnswer
        let store = launch()
        await store.refresh()
        for error in [PlanError.unreachable, .unexpected, .rateLimited(retryAfter: nil)] {
            server.planError = error
            await store.refresh()
            XCTAssertFalse(store.isLocked(.detailedStats))
        }
        clock = t0.addingTimeInterval(8 * 86400)
        XCTAssertTrue(store.isLocked(.detailedStats))
        XCTAssertFalse(store.isPremium)
    }

    func testChangingTheServersAddressUnlocksNothing() async {
        await launch().refresh()
        let store = launch()
        XCTAssertTrue(store.isLocked(.planeHistory))
        inUse = nil
        XCTAssertTrue(store.isLocked(.planeHistory))
        await store.refresh()
        XCTAssertTrue(store.isLocked(.planeHistory))
        // Another server counts once it has answered, and not before.
        inUse = elsewhere
        other.infoError = .unreachable
        await store.refresh()
        XCTAssertTrue(store.isLocked(.planeHistory))
        XCTAssertTrue(launch().isLocked(.planeHistory))
        other.infoError = nil
        other.current = PlanAnswer(enabled: false)
        await store.refresh()
        XCTAssertFalse(store.plansOn)
        XCTAssertFalse(store.isLocked(.planeHistory))
    }

    func testAPaidPlanStaysWhenTheAddressIsRemoved() async {
        server.current = premiumAnswer
        let store = launch()
        await store.refresh()
        inUse = nil
        XCTAssertTrue(store.isPremium)
        XCTAssertFalse(store.isLocked(.planeHistory))
    }

    func testWhilePlansAreOffNoFeedKeyIsMadeAndTheServerIsLeftAlone() async {
        server.current = PlanAnswer(enabled: false)
        let store = launch()
        await store.start()
        await store.becameActive()
        XCTAssertEqual(server.infosAsked, 1)
        clock = t0.addingTimeInterval(3601)
        await store.becameActive()
        XCTAssertEqual(server.infosAsked, 2)
        XCTAssertEqual(server.plansAsked, 0)
        XCTAssertEqual(keysRead, 0)
    }

    func testAServerThatDoesNotAnswerIsNotAskedOnEveryReturn() async {
        server.infoError = .unreachable
        let store = launch()
        await store.start()
        await store.becameActive()
        await store.becameActive()
        XCTAssertEqual(server.infosAsked, 1)
        clock = t0.addingTimeInterval(901)
        await store.becameActive()
        XCTAssertEqual(server.infosAsked, 2)
        XCTAssertEqual(keysRead, 0)
        XCTAssertFalse(store.plansOn)
    }

    func testARefreshThatJoinsOneForTheOldServerAsksTheNewOneToo() async {
        let store = launch()
        server.holdsPlan = true
        let old = Task { await store.refresh() }
        await waitUntil({ self.server.isHolding }, "the plan was not asked for")
        inUse = elsewhere
        other.current = premiumAnswer
        let new = Task { await store.refresh() }
        for _ in 0..<5 { await Task.yield() }
        server.releasePlan()
        await old.value
        await new.value
        XCTAssertEqual(other.plansAsked, 1)
        XCTAssertEqual(stored?.server, elsewhere)
        XCTAssertTrue(store.isPremium)
    }

    func testTheForegroundAsksOnlyAfterAnHourAndKeepsQuietWhenToldTo() async {
        let store = launch()
        await store.start()
        XCTAssertEqual(server.plansAsked, 1)
        await store.becameActive()
        XCTAssertEqual(server.plansAsked, 1)
        clock = t0.addingTimeInterval(3601)
        server.planError = .rateLimited(retryAfter: 600)
        await store.becameActive()
        XCTAssertEqual(server.plansAsked, 2)
        await store.becameActive()
        XCTAssertEqual(server.plansAsked, 2)
        clock = clock.addingTimeInterval(601)
        await store.becameActive()
        XCTAssertEqual(server.plansAsked, 3)
    }

    // MARK: Buying

    func testAPurchaseUnlocksOnceTheServerHasTakenIt() async {
        let store = launch()
        await store.refresh()
        XCTAssertTrue(store.isLocked(.earlyWarnings))
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .done)
        XCTAssertFalse(store.isLocked(.earlyWarnings))
        XCTAssertEqual(appStore.tokens, [server.token])
        XCTAssertEqual(server.sent.map { $0.jws }, ["signed.by.apple"])
        XCTAssertEqual(server.sent.map { $0.restore }, [false])
        XCTAssertEqual(appStore.finished, [7])
        XCTAssertEqual(stored?.answer.isPremium, true)
    }

    func testPaidWithTheServerDownUnlocksNothingAndIsSentAgainAtTheNextLaunch() async {
        let store = launch()
        await store.start()
        server.sendError = .unreachable
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .paidButNotSent)
        XCTAssertTrue(store.isLocked(.earlyWarnings))
        XCTAssertEqual(appStore.finished, [])
        // Tapping again can't pay twice.
        await store.buy(.monthly)
        XCTAssertEqual(appStore.tokens.count, 1)

        server.sendError = nil
        let next = launch()
        await next.start()
        XCTAssertFalse(next.isLocked(.earlyWarnings))
        XCTAssertEqual(appStore.finished, [7])
    }

    func testPaidWithTheServerDownIsSentAgainOnComingBack() async {
        let store = launch()
        await store.start()
        server.sendError = .providerUnavailable
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .paidButNotSent)
        server.sendError = nil
        await store.becameActive()
        XCTAssertEqual(store.phase, .done)
        XCTAssertTrue(store.isPremium)
        XCTAssertEqual(appStore.finished, [7])
    }

    func testARefusedTransactionIsNotFinishedOrUnlocked() async {
        let store = launch()
        await store.refresh()
        server.sendError = .badTransaction
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .failed(PlanError.badTransaction.localizedDescription))
        XCTAssertTrue(store.isLocked(.earlyWarnings))
        XCTAssertEqual(appStore.finished, [])
    }

    func testAskToBuyWaitsAndUnlocksWhenTheApprovalArrives() async {
        let store = launch()
        await store.start()
        appStore.outcome = .pending
        await store.buy(.yearly)
        XCTAssertEqual(store.phase, .pending)
        XCTAssertTrue(server.sent.isEmpty)
        XCTAssertTrue(store.isLocked(.earlyWarnings))

        appStore.arrive(bought)
        await waitUntil({ store.phase == .done }, "the approved purchase was not taken")
        XCTAssertTrue(store.isPremium)
        XCTAssertEqual(appStore.finished, [7])
    }

    func testACancelledOrUnverifiedPurchaseSendsNothing() async {
        let store = launch()
        await store.refresh()
        appStore.outcome = .cancelled
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .idle)
        appStore.outcome = .unverified
        await store.buy(.monthly)
        guard case .failed = store.phase else { return XCTFail("\(store.phase)") }
        XCTAssertTrue(server.sent.isEmpty)
        XCTAssertTrue(store.isLocked(.earlyWarnings))
    }

    func testNobodyPaysTwice() async {
        let store = launch()
        await store.refresh()
        // Bought on the web a moment ago.
        server.current = premiumAnswer
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .done)
        XCTAssertTrue(appStore.tokens.isEmpty)
    }

    func testNothingIsBoughtWithoutAnAnswerFromRightNow() async {
        let store = launch()
        await store.refresh()
        server.planError = .unreachable
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .failed(PlanError.unreachable.localizedDescription))
        XCTAssertTrue(appStore.tokens.isEmpty)

        // A quiet period is no reason to go ahead with an old answer.
        server.planError = .rateLimited(retryAfter: 600)
        await store.refresh()
        server.planError = nil
        server.current = premiumAnswer
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .done)
        XCTAssertTrue(appStore.tokens.isEmpty)
    }

    func testAPurchaseDoesNotTrustAQuestionThatWasAlreadyRunning() async {
        let store = launch()
        await store.refresh()
        server.holdsPlan = true
        let slow = Task { await store.refresh() }
        await waitUntil({ self.server.isHolding }, "the plan was not asked for")
        // Paid on the web after that question was asked: its answer still says "free".
        server.current = premiumAnswer
        let buying = Task { await store.buy(.monthly) }
        await waitUntil({ store.phase == .purchasing }, "the purchase did not start")
        server.releasePlan()
        await slow.value
        await buying.value
        XCTAssertEqual(server.plansAsked, 3)
        XCTAssertEqual(store.phase, .done)
        XCTAssertTrue(appStore.tokens.isEmpty)
    }

    func testPremiumTurningOnAnotherWayClearsWhatWasWaitingOrFailed() async {
        let store = launch()
        await store.start()
        appStore.outcome = .pending
        await store.buy(.monthly)
        XCTAssertEqual(store.phase, .pending)
        server.current = premiumAnswer
        await store.refresh()
        XCTAssertEqual(store.phase, .done)

        server.current = freeAnswer
        await store.refresh()
        appStore.outcome = .unverified
        await store.buy(.monthly)
        guard case .failed = store.phase else { return XCTFail("\(store.phase)") }
        server.current = premiumAnswer
        await store.refresh()
        XCTAssertEqual(store.phase, .idle)
    }

    func testOnlyAPurchaseSaysThatThePaymentWentThrough() async {
        server.sendError = .unreachable
        // A renewal nobody finished, and a subscription from long ago.
        appStore.waiting = [PlanTransaction(id: 8, jws: "renewal", isPurchase: false)]
        appStore.entitlements = [bought]
        let store = launch()
        await store.start()
        XCTAssertEqual(server.sent.map { $0.jws }, ["renewal", "signed.by.apple"])
        XCTAssertEqual(store.phase, .idle)
        // A purchase that was never finished.
        appStore.waiting = [bought]
        await store.becameActive()
        XCTAssertEqual(store.phase, .paidButNotSent)
    }

    func testWhatAnUpgradeReplacedIsFinishedAndLeftOut() async {
        appStore.waiting = [PlanTransaction(id: 3, jws: "old", isUpgraded: true)]
        appStore.entitlements = [PlanTransaction(id: 4, jws: "older", isUpgraded: true), bought]
        let store = launch()
        await store.start()
        XCTAssertEqual(server.sent.map { $0.jws }, ["signed.by.apple"])
        XCTAssertEqual(appStore.finished, [3, 4, 7])
        XCTAssertTrue(store.isPremium)
    }

    func testNothingIsOfferedThatTheServerCouldNotConfirm() async {
        server.takesApple = false
        let store = launch()
        await store.paywallOpened()
        XCTAssertEqual(store.offers, .unavailable(PlanError.providerOff.localizedDescription))
        XCTAssertEqual(appStore.productsAsked, 0)
        server.takesApple = true
        await store.loadOffers()
        XCTAssertEqual(store.offers, .ready(appStore.listed))
        appStore.listed = []
        await store.loadOffers()
        XCTAssertEqual(store.offers, .unavailable(PlanError.providerOff.localizedDescription))
    }

    // MARK: Restoring

    func testASubscriptionOnAnotherAccountMovesOnlyWithRestore() async {
        appStore.entitlements = [bought]
        server.ownedElsewhere = true
        let store = launch()
        await store.start()
        XCTAssertEqual(store.phase, .onAnotherAccount)
        XCTAssertTrue(store.isLocked(.earlyWarnings))
        XCTAssertEqual(appStore.finished, [])

        await store.restore()
        XCTAssertEqual(store.phase, .done)
        XCTAssertFalse(store.isLocked(.earlyWarnings))
        XCTAssertEqual(server.sent.map { $0.restore }, [false, true])
        XCTAssertEqual(appStore.finished, [7])
    }

    func testRestoreSaysWhatMovingDoesBeforeItMoves() async {
        let store = launch()
        await store.start()
        appStore.entitlements = [bought]
        server.ownedElsewhere = true
        await store.restore()
        XCTAssertEqual(store.phase, .onAnotherAccount)
        XCTAssertTrue(server.ownedElsewhere)
        await store.restore()
        XCTAssertEqual(store.phase, .done)
        XCTAssertEqual(server.sent.map { $0.restore }, [false, true])
        // The App Store asks for the password only once.
        XCTAssertEqual(appStore.syncs, 1)
    }

    func testRestoreWhilePremiumWithTheServerOutOfReachEnds() async {
        server.current = premiumAnswer
        let store = launch()
        await store.refresh()
        appStore.entitlements = [bought]
        server.planError = .unreachable
        server.sendError = .unreachable
        await store.restore()
        XCTAssertFalse(store.phase.isBusy)
        XCTAssertEqual(store.phase, .failed(PlanError.unreachable.localizedDescription))
        XCTAssertTrue(store.isPremium)
    }

    func testARestoreThatDoesNotGetThroughSaysWhyAndNotThatAPaymentWentThrough() async {
        let store = launch()
        await store.refresh()
        appStore.entitlements = [bought]
        for e in [PlanError.rateLimited(retryAfter: 60), .plansOff, .providerOff, .unexpected, .unreachable] {
            server.sendError = e
            await store.restore()
            XCTAssertEqual(store.phase, .failed(PlanCopy.restoreFailure(e, now: clock)))
        }
    }

    func testAMoveTheServerRefusesForNowDoesNotGoRoundInCircles() async {
        appStore.waiting = [bought]
        appStore.entitlements = [bought]
        server.ownedElsewhere = true
        let store = launch()
        await store.start()
        XCTAssertEqual(store.phase, .onAnotherAccount)
        server.sendError = .rateLimited(retryAfter: 5 * 86400)
        await store.restore()
        let words = PlanStore.Phase.failed(PlanCopy.restoreFailure(.rateLimited(retryAfter: 5 * 86400), now: clock))
        XCTAssertEqual(store.phase, words)
        // Coming back to the app asks again by itself; the answer that explains more stays, and so does Subscribe.
        server.sendError = nil
        await store.becameActive()
        XCTAssertEqual(store.phase, words)
    }

    func testClosingTheAppStoresSignInIsAChangeOfMind() async {
        let store = launch()
        await store.refresh()
        appStore.entitlements = [bought]
        appStore.syncError = CancellationError()
        await store.restore()
        XCTAssertEqual(store.phase, .idle)
        XCTAssertTrue(server.sent.isEmpty)
    }

    func testAFailedSyncDoesNotSayThatThereIsNothing() async {
        let store = launch()
        await store.refresh()
        appStore.syncError = URLError(.notConnectedToInternet)
        await store.restore()
        guard case .failed = store.phase else { return XCTFail("\(store.phase)") }
        // What the device already knows of is restored all the same.
        appStore.entitlements = [bought]
        await store.restore()
        XCTAssertEqual(store.phase, .done)
    }

    // MARK: Deleting the account

    func testAfterDeletingTheAccountNothingIsSentUntilTheyRestore() async {
        appStore.entitlements = [bought]
        let store = launch()
        await store.start()
        XCTAssertTrue(store.isPremium)
        XCTAssertEqual(server.sent.count, 1)

        let deletedFrom = await store.deleteAccount()
        XCTAssertEqual(deletedFrom, address)
        XCTAssertFalse(store.isPremium)
        XCTAssertTrue(store.isLocked(.earlyWarnings))
        await store.becameActive()
        let next = launch()
        await next.start()
        XCTAssertEqual(server.sent.count, 1)
        XCTAssertFalse(next.isPremium)

        await next.restore()
        XCTAssertEqual(server.sent.count, 2)
        XCTAssertTrue(next.isPremium)
        XCTAssertFalse(sendsNothing)
    }

    func testBuyingAfterDeletingTheAccountSendsAgain() async {
        let store = launch()
        await store.start()
        // From the feed's menu, on another server and then on this one.
        store.accountDeleted(on: elsewhere)
        XCTAssertFalse(sendsNothing)
        store.accountDeleted(on: address)
        XCTAssertTrue(sendsNothing)
        await store.buy(.monthly)
        XCTAssertTrue(store.isPremium)
        XCTAssertFalse(sendsNothing)
    }

    func testAnAccountThatCouldNotBeDeletedStays() async {
        server.current = premiumAnswer
        let store = launch()
        await store.refresh()
        server.sendError = .unreachable
        let deletedFrom = await store.deleteAccount()
        XCTAssertNil(deletedFrom)
        XCTAssertEqual(store.deletionFailure, PlanError.unreachable.localizedDescription)
        XCTAssertFalse(store.isDeletingAccount)
        XCTAssertTrue(store.isPremium)
        XCTAssertFalse(sendsNothing)
    }

    func testRestoreWithNothingToRestoreSaysSo() async {
        let store = launch()
        await store.refresh()
        await store.restore()
        XCTAssertEqual(store.phase, .nothingToRestore)
        XCTAssertTrue(server.sent.isEmpty)
    }

    func testNothingIsSentWhilePlansAreOff() async {
        server.current = PlanAnswer(enabled: false)
        appStore.entitlements = [bought]
        let store = launch()
        await store.start()
        XCTAssertTrue(server.sent.isEmpty)
        XCTAssertEqual(store.phase, .idle)
    }

    func testASlowPlanAnswerDoesNotUndoARestore() async {
        appStore.entitlements = [bought]
        let store = launch()
        await store.refresh()
        server.holdsPlan = true
        let slow = Task { await store.refresh() }
        await waitUntil({ self.server.isHolding }, "the plan was not asked for")
        await store.restore()
        XCTAssertTrue(store.isPremium)
        server.releasePlan()
        await slow.value
        XCTAssertTrue(store.isPremium)
    }

    // MARK: The feed mark

    func testTheMarkGoesBackWhenTheServerDoesNotTakeIt() async {
        server.current = premiumAnswer
        let store = launch()
        await store.refresh()
        await store.setBadge(false)
        XCTAssertEqual(store.answer?.badge, false)
        XCTAssertEqual(stored?.answer.badge, false)
        server.sendError = .unreachable
        await store.setBadge(true)
        XCTAssertEqual(store.answer?.badge, false)
        XCTAssertNotNil(store.badgeFailure)
    }

    func testAnAnswerAskedForBeforeTheSwitchDoesNotFlipItBack() async {
        server.current = premiumAnswer
        let store = launch()
        await store.refresh()
        server.holdsPlan = true
        let slow = Task { await store.refresh() }
        await waitUntil({ self.server.isHolding }, "the plan was not asked for")
        await store.setBadge(false)
        server.releasePlan()
        await slow.value
        XCTAssertEqual(store.answer?.badge, false)
        XCTAssertEqual(stored?.answer.badge, false)
    }
}
