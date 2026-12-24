#if DEBUG
import Foundation

/// Made-up plans and prices for screenshot runs (`-contrail.shot.plans free` or `premium`). No server and no App Store
/// is asked. Without that argument plans are off, as they are for UI tests.
@MainActor
enum PlanSamples {
    static func store() -> PlanStore {
        guard let plan = ScreenshotScenario.plans else {
            return PlanStore(server: { nil }, storefront: SampleStorefront(), load: { nil }, save: { _ in })
        }
        let answer = plan == "premium" ? premium() : PlanAnswer(enabled: true)
        let address = "sample"
        return PlanStore(server: { PlanStore.Server(address: address, info: { PlanServerInfo(plansOn: true, takesApple: true) },
                                                     service: { SampleService(answer: answer) }) },
                         storefront: SampleStorefront(),
                         load: { PlanEntitlement(server: address, answer: answer, receivedAt: Date()) },
                         save: { _ in })
    }

    /// A yearly App Store plan that renews in about nine months.
    private static func premium() -> PlanAnswer {
        PlanAnswer(enabled: true, plan: "premium", features: PlanFeature.allCases.map(\.rawValue), state: .active, source: .apple,
                   period: .yearly, expiresAt: Date().addingTimeInterval(270 * 86400).timeIntervalSince1970 * 1000, renews: true)
    }

    static var products: [PlanProduct] {
        let rupees = Decimal.FormatStyle.Currency(code: "INR", locale: Locale(identifier: "en_IN"))
        return [PlanProduct(period: .monthly, displayPrice: "₹149", price: 149, priceFormat: rupees),
                PlanProduct(period: .yearly, displayPrice: "₹999", price: 999, priceFormat: rupees)]
    }
}

private struct SampleService: PlanServing {
    var answer: PlanAnswer
    func plan() async throws -> PlanAnswer { answer }
    func accountToken() async throws -> UUID { UUID() }
    func send(transaction jws: String, restore: Bool) async throws -> PlanAnswer { answer }
    func setBadge(_ show: Bool) async throws {}
    func deleteAccount() async throws {}
}

@MainActor
private final class SampleStorefront: PlanStorefront {
    func products() async throws -> [PlanProduct] { PlanSamples.products }
    func purchase(_ period: PlanPeriod, accountToken: UUID) async throws -> PlanPurchaseOutcome { .cancelled }
    func updates() -> AsyncStream<PlanTransaction> { AsyncStream { $0.finish() } }
    func currentEntitlements() async -> [PlanTransaction] { [] }
    func unfinished() async -> [PlanTransaction] { [] }
    func finish(_ id: UInt64) async {}
    func sync() async throws {}
    func showManageSubscriptions() async throws {}
}
#endif
