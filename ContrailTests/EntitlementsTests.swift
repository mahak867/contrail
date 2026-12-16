import XCTest
@testable import Contrail

final class EntitlementsTests: XCTestCase {
    func testEveryFeatureIsUnlockedToday() {
        for feature in PremiumFeature.allCases {
            XCTAssertTrue(Entitlements.isUnlocked(feature), "\(feature.rawValue) should be unlocked")
        }
    }

    func testNothingIsLockedToday() {
        XCTAssertTrue(Entitlements.lockedFeatures.isEmpty)
    }

    func testFeatureListMatchesThePlan() {
        let ids = PremiumFeature.allCases.map(\.rawValue)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(Set(ids), [
            "extraPrintStyles", "posterExports", "advancedStats", "pdfLogbook", "extendedAlertLeadTime",
            "hostedSync", "macApp", "widgetThemes", "extraComplicationStyles", "appIconPacks",
        ])
    }
}
