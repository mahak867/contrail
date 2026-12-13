import XCTest
@testable import Contrail

/// The Your rights card is translated into every language the app ships. These load each language's
/// compiled strings from the app bundle and check that the card's text, including the strings with
/// numbers in them, comes back translated instead of falling back to English.
final class RightsLocalizationTests: XCTestCase {
    private let languages = ["es", "fr", "de", "ja", "hi", "zh-Hans"]

    private func bundle(_ lang: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing")
        return try XCTUnwrap(Bundle(path: path))
    }

    func testCardTitleAndCaveatAreTranslated() throws {
        for lang in languages {
            let b = try bundle(lang)
            XCTAssertNotEqual(String(localized: "Your rights", bundle: b), "Your rights", lang)
            XCTAssertNotEqual(String(localized: "Share a claim summary", bundle: b), "Share a claim summary", lang)
            XCTAssertNotEqual(String(localized: "Card refunds are due within 7 business days.", bundle: b),
                              "Card refunds are due within 7 business days.", lang)
        }
    }

    func testStringsWithNumbersKeepTheirNumbers() throws {
        let symbol = "€", amount = 600, hours = 4
        for lang in languages {
            let b = try bundle(lang)
            let line = String(localized: "Compensation of up to \(symbol)\(amount) for arriving \(hours) hours or more late.", bundle: b)
            XCTAssertNotEqual(line, "Compensation of up to €600 for arriving 4 hours or more late.", lang)
            XCTAssertTrue(line.contains("€600"), "\(lang): \(line)")
            XCTAssertTrue(line.contains("4"), "\(lang): \(line)")
            let headline = String(localized: "Up to \(symbol)\(amount) compensation", bundle: b)
            XCTAssertTrue(headline.contains("€600") && headline != "Up to €600 compensation", "\(lang): \(headline)")
            let meals = String(localized: "Free meals and refreshments, owed from \(hours) hours of delay on a flight of this length.", bundle: b)
            XCTAssertTrue(meals.contains("4") && !meals.hasPrefix("Free meals"), "\(lang): \(meals)")
        }
    }
}
