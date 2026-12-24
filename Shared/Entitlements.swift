import Foundation

/// Extras that may one day be part of a paid Contrail membership. What Contrail Premium sells today is `PlanFeature`
/// (Contrail/Services/PlanEntitlement.swift, docs/PREMIUM.md); none of these is part of it yet. Each case matches a "Future premium" row in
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

/// Where a check for one of these later extras would go. All of them are unlocked for everyone today; Contrail Premium's
/// own checks go through `PlanStore`, which asks the server.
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
