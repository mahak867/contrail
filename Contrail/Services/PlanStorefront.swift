import Foundation
import StoreKit
import UIKit

// The App Store behind a small protocol, so the purchase flow can be tested without StoreKit (PlanStoreTests). Nothing
// here unlocks anything: it only passes signed transactions on for the server to judge.

/// A Premium subscription as the App Store sells it here.
struct PlanProduct: Identifiable, Equatable {
    var period: PlanPeriod
    /// The price as the App Store writes it, such as "₹999.00".
    var displayPrice: String
    var price: Decimal
    /// How the App Store formats amounts of this price, for the yearly plan's price per month.
    var priceFormat: Decimal.FormatStyle.Currency

    var id: String { period.appleProductID }

    /// The yearly price spread over twelve months, such as "₹83.25". Nil for the monthly plan.
    var perMonth: String? {
        guard period == .yearly else { return nil }
        let digits = PlanPricing.fractionDigits(currencyCode: priceFormat.currencyCode)
        return PlanPricing.perMonth(yearly: price, fractionDigits: digits).formatted(priceFormat)
    }

    /// Whole percent the yearly plan saves against twelve payments of the monthly one, from the real prices.
    static func saving(in products: [PlanProduct]) -> Int? {
        guard let month = products.first(where: { $0.period == .monthly }), let year = products.first(where: { $0.period == .yearly }),
              month.priceFormat.currencyCode == year.priceFormat.currencyCode else { return nil }
        return PlanPricing.savingPercent(monthly: month.price, yearly: year.price)
    }
}

/// One transaction the App Store signed, for the server to check.
struct PlanTransaction: Equatable, Sendable {
    var id: UInt64
    /// The signed transaction (JWS), sent to the server as it is.
    var jws: String
    /// Someone paid for it on purpose; false for a renewal the App Store made by itself.
    var isPurchase = true
    /// Replaced by an upgrade: over, and the transaction that replaced it is the one that counts.
    var isUpgraded = false
}

enum PlanPurchaseOutcome: Equatable {
    case bought(PlanTransaction)
    /// Waiting for someone else: Ask to Buy, or a bank's own check.
    case pending
    case cancelled
    /// StoreKit couldn't verify Apple's signature on this device.
    case unverified
}

@MainActor
protocol PlanStorefront: AnyObject {
    /// The Premium subscriptions on sale here; empty when the App Store lists none.
    func products() async throws -> [PlanProduct]
    func purchase(_ period: PlanPeriod, accountToken: UUID) async throws -> PlanPurchaseOutcome
    /// Transactions that arrive outside a purchase: renewals, refunds, an approved Ask to Buy, another device.
    func updates() -> AsyncStream<PlanTransaction>
    /// Subscriptions this Apple Account has now.
    func currentEntitlements() async -> [PlanTransaction]
    /// Purchases never finished, because the server hadn't confirmed them yet.
    func unfinished() async -> [PlanTransaction]
    func finish(_ id: UInt64) async
    /// Asks the App Store for this Apple Account's purchases again; may ask for the password. Throws
    /// `CancellationError` when the person closes that.
    func sync() async throws
    /// Shows the App Store's own page for changing or cancelling; returns once it is closed.
    func showManageSubscriptions() async throws
}

/// The real App Store.
@MainActor
final class AppStorePlanStorefront: PlanStorefront {
    private var listed: [PlanPeriod: Product] = [:]
    /// Transactions handed out and not finished yet, by id.
    private var handedOut: [UInt64: StoreKit.Transaction] = [:]

    func products() async throws -> [PlanProduct] {
        let found = try await Product.products(for: PlanPeriod.appleProductIDs)
        var out: [PlanProduct] = []
        for period in PlanPeriod.allCases {
            guard let p = found.first(where: { $0.id == period.appleProductID }), p.type == .autoRenewable else { continue }
            listed[period] = p
            out.append(PlanProduct(period: period, displayPrice: p.displayPrice, price: p.price, priceFormat: p.priceFormatStyle))
        }
        return out
    }

    func purchase(_ period: PlanPeriod, accountToken: UUID) async throws -> PlanPurchaseOutcome {
        if listed[period] == nil { _ = try await products() }
        guard let product = listed[period] else { throw PlanError.providerOff }
        switch try await product.purchase(options: [.appAccountToken(accountToken)]) {
        case .success(let result):
            guard let t = keep(result) else { return .unverified }
            return .bought(t)
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .pending
        }
    }

    func updates() -> AsyncStream<PlanTransaction> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                for await result in StoreKit.Transaction.updates {
                    guard let self else { break }
                    if let t = self.keep(result) { continuation.yield(t) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func currentEntitlements() async -> [PlanTransaction] {
        var out: [PlanTransaction] = []
        for await result in StoreKit.Transaction.currentEntitlements {
            if let t = keep(result) { out.append(t) }
        }
        return out
    }

    func unfinished() async -> [PlanTransaction] {
        var out: [PlanTransaction] = []
        for await result in StoreKit.Transaction.unfinished {
            if let t = keep(result) { out.append(t) }
        }
        return out
    }

    func finish(_ id: UInt64) async {
        guard let t = handedOut.removeValue(forKey: id) else { return }
        await t.finish()
    }

    func sync() async throws {
        do { try await AppStore.sync() } catch StoreKitError.userCancelled { throw CancellationError() }
    }

    func showManageSubscriptions() async throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        try await AppStore.showManageSubscriptions(in: scene)
    }

    /// Only a verified transaction for a Premium product goes any further. Kept so it can be finished later.
    private func keep(_ result: VerificationResult<StoreKit.Transaction>) -> PlanTransaction? {
        guard case .verified(let t) = result, PlanPeriod(appleProductID: t.productID) != nil else { return nil }
        handedOut[t.id] = t
        return PlanTransaction(id: t.id, jws: result.jwsRepresentation, isPurchase: t.reason == .purchase, isUpgraded: t.isUpgraded)
    }
}
