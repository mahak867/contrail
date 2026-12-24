import XCTest
@testable import Contrail

private let address = "https://contrail.example"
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

    func takesApplePurchases() async throws -> Bool { takesApple }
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

    func sync() async throws {}
    func showManageSubscriptions() async throws {}
}

@MainActor
final class PlanStoreTests: XCTestCase {
    private var server: FakeServer!
    private var appStore: FakeAppStore!
    private var stored: PlanEntitlement?
    private var clock = t0
    private var inUse: String? = address

    override func setUp() async throws {
        server = FakeServer()
        appStore = FakeAppStore()
        stored = nil
        clock = t0
        inUse = address
    }

    /// A launch of the app: what was stored before is still there.
    private func launch() -> PlanStore {
        let server = server!
        return PlanStore(server: { self.inUse.map { PlanStore.Server(address: $0, service: { server }) } },
                         storefront: appStore, load: { self.stored }, save: { self.stored = $0 }, now: { self.clock })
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

    func testAnAnswerFromAnotherServerSaysNothingHere() async {
        await launch().refresh()
        let store = launch()
        XCTAssertTrue(store.isLocked(.planeHistory))
        inUse = "https://another.example"
        XCTAssertFalse(store.plansOn)
        XCTAssertFalse(store.isLocked(.planeHistory))
        inUse = nil
        XCTAssertFalse(store.isLocked(.planeHistory))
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
}
