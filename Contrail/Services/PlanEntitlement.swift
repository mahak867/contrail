import Foundation

// Contrail Premium: which features someone has (docs/PREMIUM.md). The server decides; this file only reads its
// answer. Until the server has said that plans are on, everything is open and nothing about Premium shows.
// Everything here is pure and unit-tested in PlanEntitlementTests.

// MARK: - Features and periods

/// The five things Premium adds, by the ids the server uses.
enum PlanFeature: String, CaseIterable, Identifiable, Sendable {
    /// The delay forecast, and alerts before the airline says so.
    case earlyWarnings = "early_warnings"
    /// The plane's earlier flights that day, and how often the flight runs on time.
    case planeHistory = "plane_history"
    /// Replay of every recorded flight; the most recent one is free.
    case fullReplays = "full_replays"
    /// The full flight, delay and aircraft statistics pages, with the monthly charts.
    case detailedStats = "detailed_stats"
    /// The mark beside your name and the higher posting limits, both enforced by the server.
    case feedExtras = "feed_extras"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .earlyWarnings: return "wand.and.stars"
        case .planeHistory: return "clock.arrow.circlepath"
        case .fullReplays: return "play.circle"
        case .detailedStats: return "chart.bar.xaxis"
        case .feedExtras: return "text.bubble"
        }
    }

    var title: String {
        switch self {
        case .earlyWarnings: return String(localized: "Early delay warnings")
        case .planeHistory: return String(localized: "Plane and flight history")
        case .fullReplays: return String(localized: "Every replay")
        case .detailedStats: return String(localized: "Detailed stats")
        case .feedExtras: return String(localized: "Feed extras")
        }
    }

    /// One short line, so the whole list fits above the prices.
    var detail: String {
        switch self {
        case .earlyWarnings: return String(localized: "See a delay coming before it's announced")
        case .planeHistory: return String(localized: "Your plane's day and on-time records")
        case .fullReplays: return String(localized: "Play back every flight Contrail recorded")
        case .detailedStats: return String(localized: "Flights, delays and aircraft, month by month")
        case .feedExtras: return String(localized: "A mark by your name and 100 posts a day")
        }
    }
}

/// How long one payment covers. The App Store product ids live here and nowhere else in the app (the local StoreKit
/// file, Config/ContrailPremium.storekit, and the server's APPLE_PRODUCT_* settings have to match).
enum PlanPeriod: String, Codable, CaseIterable, Identifiable, Sendable {
    case monthly, yearly

    var id: String { rawValue }

    var appleProductID: String {
        switch self {
        case .monthly: return "contrail.premium.monthly"
        case .yearly: return "contrail.premium.yearly"
        }
    }

    init?(appleProductID: String) {
        guard let match = PlanPeriod.allCases.first(where: { $0.appleProductID == appleProductID }) else { return nil }
        self = match
    }

    static var appleProductIDs: [String] { allCases.map(\.appleProductID) }

    var title: String {
        switch self {
        case .monthly: return String(localized: "Monthly")
        case .yearly: return String(localized: "Yearly")
        }
    }
}

// MARK: - The server's answer

/// Where a plan stands. A state from a newer server that this app doesn't know reads as `unknown`.
enum PlanState: String, Codable, Sendable {
    case none, active, grace
    /// Locked: a store or the bank is still trying to collect a renewal.
    case onHold = "on_hold"
    case cancelled, paused, expired, refunded, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PlanState(rawValue: raw) ?? .unknown
    }
}

/// Which shop a plan was bought in.
enum PlanSource: String, Codable, Sendable {
    case apple, google, stripe, razorpay, unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PlanSource(rawValue: raw) ?? .unknown
    }
}

/// `GET /v1/plan`. Only `enabled` has to be there; everything else has a safe reading when it's missing.
struct PlanAnswer: Codable, Equatable, Sendable {
    var enabled: Bool
    /// "free" or "premium".
    var plan: String
    /// Feature ids as sent, unknown ones included.
    var features: [String]
    var state: PlanState
    var source: PlanSource?
    var period: PlanPeriod?
    /// Milliseconds since 1970.
    var expiresAt: Double?
    var renews: Bool
    /// Milliseconds since 1970: how long this answer may be used without asking again.
    var offlineUntil: Double?
    /// Whether the Premium mark shows in the feed.
    var badge: Bool
    /// True when the server runs with test payments.
    var test: Bool

    init(enabled: Bool, plan: String = "free", features: [String] = [], state: PlanState = .none, source: PlanSource? = nil,
         period: PlanPeriod? = nil, expiresAt: Double? = nil, renews: Bool = false, offlineUntil: Double? = nil,
         badge: Bool = true, test: Bool = false) {
        self.enabled = enabled
        self.plan = plan
        self.features = features
        self.state = state
        self.source = source
        self.period = period
        self.expiresAt = expiresAt
        self.renews = renews
        self.offlineUntil = offlineUntil
        self.badge = badge
        self.test = test
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        plan = try c.decodeIfPresent(String.self, forKey: .plan) ?? "free"
        features = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        state = try c.decodeIfPresent(PlanState.self, forKey: .state) ?? PlanState.none
        source = try c.decodeIfPresent(PlanSource.self, forKey: .source)
        // A period this app doesn't know (a week, say) reads as none instead of losing the whole answer.
        period = try c.decodeIfPresent(String.self, forKey: .period).flatMap(PlanPeriod.init(rawValue:))
        expiresAt = try c.decodeIfPresent(Double.self, forKey: .expiresAt)
        renews = try c.decodeIfPresent(Bool.self, forKey: .renews) ?? false
        offlineUntil = try c.decodeIfPresent(Double.self, forKey: .offlineUntil)
        badge = try c.decodeIfPresent(Bool.self, forKey: .badge) ?? true
        test = try c.decodeIfPresent(Bool.self, forKey: .test) ?? false
    }

    var isPremium: Bool { plan == "premium" }
    var expires: Date? { expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// The same answer with `offlineUntil` in this device's time. A device whose clock is days off would otherwise
    /// read a fresh answer as one that has run out. `serverTime` is the response's Date header.
    func onDeviceClock(serverTime: Date?, now: Date) -> PlanAnswer {
        guard let serverTime, let until = offlineUntil else { return self }
        var a = self
        a.offlineUntil = until + now.timeIntervalSince(serverTime) * 1000
        return a
    }
}

// MARK: - Entitlement

/// What this device may use: the last answer kept from the server, and when it stops counting.
struct PlanEntitlement: Codable, Equatable, Sendable {
    /// The server the answer came from. It stays in force when that address is removed or changed, until the new server
    /// has answered: changing a setting never unlocks anything.
    var server: String
    var answer: PlanAnswer
    var receivedAt: Date

    /// The longest any answer is used without asking again, whatever the server or the device's clock says.
    static let longestOffline: TimeInterval = 7 * 86400
    /// How far ahead of now an answer may have been received; clocks are corrected by a little now and then.
    static let clockSlack: TimeInterval = 5 * 60

    /// When the answer stops counting without a new one.
    var usableUntil: Date {
        let cap = receivedAt.addingTimeInterval(Self.longestOffline)
        guard let ms = answer.offlineUntil else { return cap }
        return min(cap, Date(timeIntervalSince1970: ms / 1000))
    }

    /// Whether the answer may still be used at `now`. One "received in the future" means the clock was set back since,
    /// so its age is unknown and it counts as run out.
    func isUsable(at now: Date) -> Bool {
        now < usableUntil && receivedAt.timeIntervalSince(now) <= Self.clockSlack
    }
}

/// How a feature stands on this device.
enum PlanAccess: Equatable, Sendable {
    /// Plans are off: open to everyone, and nothing about Premium shows.
    case open
    /// Part of this person's plan.
    case unlocked
    /// Premium, and not part of this person's plan.
    case locked

    var isLocked: Bool { self == .locked }
}

extension Optional where Wrapped == PlanEntitlement {
    /// True once the server has said that plans are on. Without an answer, plans are off.
    var plansOn: Bool { self?.answer.enabled ?? false }

    /// The answer that counts at `now`: the server's, or the free plan once the kept one has run out.
    func current(at now: Date) -> PlanAnswer? {
        guard let kept = self else { return nil }
        guard kept.answer.enabled, !kept.isUsable(at: now) else { return kept.answer }
        var free = kept.answer
        free.plan = "free"
        free.features = []
        return free
    }

    /// The offline rule and the gate in one place: no answer or plans off, everything is open; otherwise only what the
    /// server listed, for as long as its answer may be used.
    func access(_ feature: PlanFeature, at now: Date) -> PlanAccess {
        guard plansOn, let answer = current(at: now) else { return .open }
        return answer.features.contains(feature.rawValue) ? .unlocked : .locked
    }
}

/// When to ask the server again.
enum PlanRefresh {
    /// Coming to the foreground asks again once the last answer is older than this.
    static let foregroundAge: TimeInterval = 3600
    /// A background refresh keeps a paid plan's answer fresh for someone who hasn't opened the app for days.
    static let backgroundAge: TimeInterval = 86400
    /// Coming to the foreground leaves a server that just failed to answer alone for this long.
    static let failureAge: TimeInterval = 900

    static func isDue(last: Date?, now: Date, after age: TimeInterval = foregroundAge) -> Bool {
        guard let last else { return true }
        // A clock set back must not postpone the next question.
        return now.timeIntervalSince(last) >= age || last > now
    }
}

/// Which server Premium is asked about.
enum PlanServerAddress {
    /// Info.plist key, filled in from CONTRAIL_PLAN_SERVER in Config/Base.xcconfig. Empty unless the build sells Premium.
    static let infoKey = "ContrailPlanServer"

    /// The address this build came with, if it has a usable one.
    static func builtIn(_ value: Any?) -> URL? {
        guard let raw = value as? String, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return BackendClient.normalizedBaseURL(raw)
    }

    /// The built-in address always wins, whatever address was typed for sync.
    static func inUse(builtIn: URL?, typed: URL?) -> URL? { builtIn ?? typed }
}

// MARK: - Gates

/// The gates that need more than one yes or no. Pure: the views and the alerts pass in whether the feature is unlocked.
enum PlanGate {
    /// Alerts sent before the airline says anything: the plane is late on an earlier flight, the flight is holding or
    /// going around, or our own forecast expects a delay. What the airline has announced is never one of these.
    static func isEarlyWarning(_ event: FlightEvent) -> Bool {
        event.kind == .inboundLate || event.kind == .arrivalPattern || event.isForecast == true
    }

    /// The events that may be sent as alerts.
    static func alerts(_ events: [FlightEvent], earlyWarnings: Bool) -> [FlightEvent] {
        earlyWarnings ? events : events.filter { !isEarlyWarning($0) }
    }

    /// The flight as it may be shown: without our forecast, and without the forecast's own line in the change log, when
    /// early warnings are locked. Everything the airline or the plane's track says stays.
    static func visible(_ flight: Flight, earlyWarnings: Bool) -> Flight {
        guard !earlyWarnings else { return flight }
        var f = flight
        f.forecast = nil
        f.events.removeAll { $0.isForecast == true }
        return f
    }

    /// Whether a flight's replay may be opened: the most recent recorded flight always, the others with full replays.
    /// `newestFirst` is `FlightReplay.replayableFlights`.
    static func canReplay(_ id: UUID, newestFirst: [Flight], fullReplays: Bool) -> Bool {
        fullReplays || newestFirst.first?.id == id
    }
}

// MARK: - Prices

/// Sums on real App Store prices for the yearly plan.
enum PlanPricing {
    /// The yearly price per month, rounded up to the currency's smallest unit so it never reads lower than it is.
    static func perMonth(yearly: Decimal, fractionDigits: Int) -> Decimal {
        var raw = yearly / 12, rounded = Decimal()
        NSDecimalRound(&rounded, &raw, fractionDigits, .up)
        return rounded
    }

    /// Whole percent saved by paying once a year instead of twelve times, rounded down. Nil when there is no saving.
    static func savingPercent(monthly: Decimal, yearly: Decimal) -> Int? {
        let twelve = monthly * 12
        guard twelve > 0, yearly > 0, yearly < twelve else { return nil }
        var raw = (twelve - yearly) / twelve * 100, whole = Decimal()
        NSDecimalRound(&whole, &raw, 0, .down)
        let percent = NSDecimalNumber(decimal: whole).intValue
        return percent > 0 ? percent : nil
    }

    /// Decimal places a currency uses: 2 for INR, 0 for JPY.
    static func fractionDigits(currencyCode: String) -> Int {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .currency
        f.currencyCode = currencyCode
        return f.maximumFractionDigits
    }
}

// MARK: - Words

/// What the plan page and the Settings row say about a plan.
enum PlanCopy {
    static func date(_ d: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.dateStyle = .long
        f.timeStyle = .none
        return f.string(from: d)
    }

    /// One or two sentences on where the plan stands.
    static func status(_ a: PlanAnswer, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let end = a.expires.map { date($0, locale: locale, timeZone: timeZone) }
        // These states come with Premium, so without it the kept answer has run out (`current(at:)`).
        let comesWithPremium: [PlanState] = [.active, .grace, .cancelled]
        if !a.isPremium && comesWithPremium.contains(a.state) {
            return String(localized: "Contrail couldn't check your plan lately. Connect to the internet to bring Premium back.")
        }
        switch a.state {
        case .active, .unknown:
            guard a.isPremium else { return String(localized: "You're on the free plan.") }
            guard let end else { return String(localized: "Premium is on.") }
            return a.renews ? String(localized: "Renews on \(end).") : String(localized: "Ends on \(end).")
        case .grace:
            return String(localized: "The last renewal payment didn't go through. Update your payment method where you bought Premium to keep it.")
        case .onHold:
            return String(localized: "The renewal payment didn't go through, so Premium is off. Update your payment method where you bought it to turn it back on.")
        case .cancelled:
            guard let end else { return String(localized: "Premium won't renew.") }
            return String(localized: "Premium won't renew. You have it until \(end).")
        case .paused:
            return String(localized: "Your plan is paused. Resume it where you bought it to turn Premium back on.")
        case .expired:
            guard let end else { return String(localized: "Your Premium plan has ended.") }
            return String(localized: "Your Premium plan ended on \(end).")
        case .refunded:
            return String(localized: "Your Premium payment was refunded, so the plan has ended.")
        case .none:
            return a.isPremium ? String(localized: "Premium is on.") : String(localized: "You're on the free plan.")
        }
    }

    /// Where the plan was bought, for the plan page. Nil for a shop this app doesn't name.
    static func boughtIn(_ s: PlanSource) -> String? {
        switch s {
        case .apple: return String(localized: "App Store")
        case .stripe, .razorpay: return String(localized: "Contrail on the web")
        case .google, .unknown: return nil
        }
    }

    /// Where to change or cancel a plan that wasn't bought in the App Store. Words only: the app never links to another
    /// way of paying.
    static func managedElsewhere(_ s: PlanSource) -> String? {
        switch s {
        case .apple: return nil
        case .stripe, .razorpay: return String(localized: "You bought this plan on the web. Change or cancel it there.")
        case .google, .unknown: return String(localized: "Change or cancel this plan where you bought it.")
        }
    }

    /// The Settings row's value: "Yearly", "Free", or that something needs a look.
    static func settingsValue(_ a: PlanAnswer) -> String {
        if a.state == .onHold || (a.isPremium && a.state == .grace) { return String(localized: "Payment problem") }
        guard a.isPremium else { return String(localized: "Free") }
        return a.period?.title ?? String(localized: "On")
    }

    /// Why Restore purchases didn't get through, when the server hasn't said no to the subscription itself.
    static func restoreFailure(_ e: PlanError, now: Date = .now) -> String {
        switch e {
        case .providerOff:
            return String(localized: "Contrail's server can't check App Store purchases right now. Your subscription isn't affected. Try again later.")
        case .rateLimited(let wait?) where wait > 86400:
            // A subscription moves between accounts only a few times a month.
            return String(localized: "This subscription has moved between Contrail accounts too often lately. Try again after \(date(now.addingTimeInterval(wait))).")
        default: return e.localizedDescription
        }
    }

    /// What deleting the account does to a plan bought in a phone's store, said before deleting. Nil when there is
    /// nothing to warn about. Goes by the state, so a plan that is on hold or whose answer has run out counts too.
    static func accountDeletionWarning(_ a: PlanAnswer?) -> String? {
        let keepsCharging: [PlanState] = [.active, .grace, .onHold, .paused]
        guard let a, a.source == .apple || a.source == .google, keepsCharging.contains(a.state) || (a.isPremium && a.renews) else { return nil }
        return String(localized: "Your Premium subscription keeps renewing until you cancel it in the store you bought it in. Restore purchases adds it to a new account.")
    }
}
