import XCTest
@testable import Keepsky

/// What App Review looks for: the feed rules agreed before a first post or comment, the privacy policy and contact
/// details inside the app, and gate lookups kept off the main Overpass server.
final class AppReviewTests: XCTestCase {
    // MARK: Feed rules agreement

    func testRulesAreAskedUntilTheCurrentVersionIsAgreed() {
        XCTAssertTrue(FeedAgreement.needsAgreement(agreedVersion: 0))
        XCTAssertFalse(FeedAgreement.needsAgreement(agreedVersion: FeedAgreement.rulesVersion))
        XCTAssertGreaterThanOrEqual(FeedAgreement.rulesVersion, 1)
    }

    func testChangedRulesAreAskedAgain() {
        XCTAssertTrue(FeedAgreement.needsAgreement(agreedVersion: 1, current: 2))
        XCTAssertFalse(FeedAgreement.needsAgreement(agreedVersion: 2, current: 2))
        // A newer agreement (from a later build, then a downgrade) still counts.
        XCTAssertFalse(FeedAgreement.needsAgreement(agreedVersion: 3, current: 2))
    }

    func testScreenshotRunsAndUITestsCountAsAgreed() {
        XCTAssertFalse(FeedAgreement.needsAgreement(agreedVersion: 0, automated: true))
        XCTAssertFalse(FeedAgreement.needsAgreement(agreedVersion: 0, current: 5, automated: true))
    }

    func testSettingsStartUnagreedAndRememberTheVersion() {
        var s = AppSettings()
        XCTAssertEqual(s.feedRulesAgreed, 0)
        XCTAssertEqual(FeedAgreement.needsAgreement(settings: s), !FeedAgreement.isAutomated)
        s.feedRulesAgreed = FeedAgreement.rulesVersion
        XCTAssertFalse(FeedAgreement.needsAgreement(settings: s))
    }

    func testAgreementLoadsAsZeroFromOlderSettings() throws {
        var old = AppSettings()
        old.displayName = "Kai"
        var dict = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        dict.removeValue(forKey: "feedRulesAgreed")
        let s = AppSettings.decode(stored: try JSONSerialization.data(withJSONObject: dict))
        XCTAssertEqual(s.displayName, "Kai")
        XCTAssertEqual(s.feedRulesAgreed, 0)
    }

    func testAgreementStaysOnThisDevice() throws {
        // The feed account belongs to the device, so agreeing on one device doesn't agree for another.
        var other = AppSettings()
        other.feedRulesAgreed = 7
        var local = AppSettings()
        local.feedRulesAgreed = 1
        let s = try XCTUnwrap(SyncMerge.settings(fromJSON: SyncMerge.settingsJSON(other), keepingLocal: local))
        XCTAssertEqual(s.feedRulesAgreed, 1)
        XCTAssertEqual(SyncMerge.syncable(other).feedRulesAgreed, 0)
    }

    func testRulesSayZeroToleranceAndHowToReportAndBlock() {
        let rules = FeedAgreement.rules
        XCTAssertFalse(rules.isEmpty)
        XCTAssertEqual(Set(rules.map(\.id)).count, rules.count)
        XCTAssertTrue(rules.allSatisfy { !$0.text.isEmpty && !$0.symbol.isEmpty })
        let all = rules.map(\.text).joined(separator: " ")
        XCTAssertTrue(all.contains("zero tolerance"))
        XCTAssertTrue(all.contains("Report"))
        XCTAssertTrue(all.contains("Block"))
        XCTAssertTrue(all.contains("removed"))
    }

    // MARK: Links and contact

    func testLinksPointAtTheDevelopersPages() {
        XCTAssertEqual(AppLinks.privacyPolicy.scheme, "https")
        XCTAssertEqual(AppLinks.support.scheme, "https")
        XCTAssertTrue(AppLinks.contactEmail.contains("@"))
    }

    func testMailLinkCarriesTheAddressAndAnEncodedSubject() throws {
        let url = try XCTUnwrap(AppLinks.mail(subject: "Flight feed: a problem", to: "someone@example.com"))
        XCTAssertEqual(url.scheme, "mailto")
        XCTAssertTrue(url.absoluteString.hasPrefix("mailto:someone@example.com?subject="))
        XCTAssertFalse(url.absoluteString.contains(" "))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.queryItems?.first { $0.name == "subject" }?.value, "Flight feed: a problem")
    }

    func testMailLinkWithoutASubjectIsTheBareAddress() throws {
        let url = try XCTUnwrap(AppLinks.mail(subject: ""))
        XCTAssertEqual(url.absoluteString, "mailto:" + AppLinks.contactEmail)
    }

    func testLinksFromTheOldNameStillOpen() throws {
        XCTAssertEqual(AppLinks.schemes.first, "keepsky", "new links use the new name")
        let declared = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        XCTAssertEqual(Set(declared.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }), Set(["keepsky", "contrail"]))
    }

    // MARK: Privacy policy

    func testPolicyHasNoPlaceholdersLeft() {
        let parts = PrivacyPolicy.parts
        XCTAssertFalse(parts.isEmpty)
        XCTAssertEqual(Set(parts.map(\.id)).count, parts.count)
        for part in parts {
            XCTAssertFalse(part.title.isEmpty, part.id)
            XCTAssertFalse(part.paragraphs.isEmpty, part.id)
            for p in part.paragraphs {
                XCTAssertFalse(p.contains("["), "\(part.id): \(p)")
                XCTAssertFalse(p.contains("]"), "\(part.id): \(p)")
            }
        }
    }

    func testPolicyCoversTheFeedAndDeletion() {
        let all = PrivacyPolicy.parts.flatMap(\.paragraphs).joined(separator: " ")
        XCTAssertTrue(all.contains("flight feed"))
        XCTAssertTrue(all.contains("Delete my feed account"))
        XCTAssertTrue(all.contains("under 13"))
    }

    func testNewStringsAreTranslated() throws {
        let keys = ["Privacy policy", "I agree", "Flight feed rules", "Contact or report a problem",
                    "Post your own photos from your own flights.", "In short"]
        for lang in ["es", "fr", "de", "ja", "hi", "zh-Hans"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing")
            let b = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                XCTAssertNotEqual(b.localizedString(forKey: key, value: nil, table: nil), key, "\(lang): \(key)")
            }
        }
    }

    // MARK: Gate lookups

    func testGateLookupsUseTheAirportGuidesOverpassServer() {
        XCTAssertEqual(GateLocator.endpoint, AirportPlaces.endpoint)
        XCTAssertFalse(GateLocator.endpoint.contains("overpass-api.de"))
        XCTAssertTrue(GateLocator.endpoint.hasPrefix("https://"))
    }
}
