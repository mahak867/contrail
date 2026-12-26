import Foundation

/// The flight feed's rules, which a person agrees to once before their first post or comment (App Review guideline
/// 1.2). The agreed version is kept in `AppSettings.feedRulesAgreed`; pure, so the version check is unit-tested.
enum FeedAgreement {
    /// Bump when the rules change enough that everyone should read and agree to them again.
    static let rulesVersion = 1

    /// True when the rules sheet has to show before posting or commenting.
    /// - Parameters:
    ///   - agreedVersion: the `rulesVersion` last agreed to on this device, 0 for never.
    ///   - automated: a screenshot run or a UI test, which count as already agreed.
    static func needsAgreement(agreedVersion: Int, current: Int = rulesVersion, automated: Bool = false) -> Bool {
        if automated { return false }
        return agreedVersion < current
    }

    /// True when this device still has to agree to the current rules.
    static func needsAgreement(settings: AppSettings) -> Bool {
        needsAgreement(agreedVersion: settings.feedRulesAgreed, automated: isAutomated)
    }

    /// Screenshot runs and UI tests never see the rules sheet, so it can't stand in front of the screen they want.
    static var isAutomated: Bool { ScreenshotScenario.isActive || ScreenshotScenario.isUITest }

    /// One rule, with the symbol shown beside it.
    struct Rule: Identifiable, Equatable {
        var id: Int
        var symbol: String
        var text: String
    }

    /// The rules, from the draft in docs/APP-STORE.md (section 9). Change `rulesVersion` with them.
    static var rules: [Rule] {
        [
            Rule(id: 1, symbol: "photo.on.rectangle",
                 text: String(localized: "Post your own photos from your own flights.")),
            Rule(id: 2, symbol: "nosign",
                 text: String(localized: "No hate, harassment, threats, nudity, violence or spam, and no other people's personal details, boarding passes or booking codes.")),
            Rule(id: 3, symbol: "xmark.shield",
                 text: String(localized: "There is zero tolerance for objectionable content and abusive users. Posts and comments that break these rules are removed, and the accounts that post them are banned, usually within 24 hours of a report.")),
            Rule(id: 4, symbol: "flag",
                 text: String(localized: "Report a post from its ••• menu, or a comment by touching and holding it. Block anyone you don't want to see: you won't see their posts or comments, and they won't see yours.")),
        ]
    }
}
