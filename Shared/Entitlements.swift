import Foundation

/// Extras that may one day be part of a paid Contrail membership. Each case matches a "Future premium" row in
/// docs/ECOSYSTEM-PLAN.md section 7. Core tracking, alerts, widgets, the Live Activity, the basic watch app, Siri
/// and sharing are never listed here: they stay free.
enum PremiumFeature: String, CaseIterable, Sendable {
    /// Contrail Print styles beyond the standard print every flight gets.
    case extraPrintStyles
    /// Poster-size print and "Year in contrails" image exports.
    case posterExports
    /// Passport analysis beyond today's stats (multi-year comparisons, deeper breakdowns).
    case advancedStats
    /// A formatted PDF logbook (CSV export stays free).
    case pdfLogbook
    /// Inbound-aircraft and delay-forecast heads-ups earlier than today's windows.
    case extendedAlertLeadTime
    /// Sync hosted by Contrail (self-hosted sync on the user's own Cloudflare account stays free).
    case hostedSync
    /// The native Mac menu bar app and its desktop widgets.
    case macApp
    /// Extra looks for widgets and the Live Activity.
    case widgetThemes
    /// Extra Apple Watch complication designs.
    case extraComplicationStyles
    /// App icon packs beyond today's alternate icons.
    case appIconPacks
}

/// The one place a paywall would plug in later. Every premium check in the app, widgets and watch goes through
/// `isUnlocked(_:)`, so turning a membership on means changing this file and nothing else.
///
/// Today there is no payment, no StoreKit and no paywall: every feature is unlocked for everyone.
enum Entitlements {
    /// Whether `feature` can be used. Always `true` for now.
    static func isUnlocked(_ feature: PremiumFeature) -> Bool {
        true
    }

    /// Features that are currently locked. Empty for now.
    static var lockedFeatures: [PremiumFeature] {
        PremiumFeature.allCases.filter { !isUnlocked($0) }
    }
}
