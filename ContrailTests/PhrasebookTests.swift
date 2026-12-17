import XCTest
@testable import Contrail

private let db = AirportDatabase.shared
private let T0 = Date(timeIntervalSince1970: 1_800_000_000)

private func trip(_ from: String, _ to: String, inHours: Double = 24, friend: String? = nil) -> Flight {
    let dep = T0.addingTimeInterval(inHours * 3600)
    var f = Flight(number: "VL 3", airlineName: "Test Air", airlineIATA: "VL",
                   departure: FlightEndpoint(airport: db.airport(from)!, scheduled: dep),
                   arrival: FlightEndpoint(airport: db.airport(to)!, scheduled: dep.addingTimeInterval(8 * 3600)))
    f.friendName = friend
    return f
}

final class PhrasebookTests: XCTestCase {
    func testMainLanguageForCommonDestinations() {
        let expected: [String: String] = [
            "Japan": "ja", "Spain": "es", "Germany": "de", "France": "fr", "Italy": "it", "India": "hi", "Brazil": "pt-BR",
            "Portugal": "pt", "China": "zh-Hans", "Taiwan": "zh-Hant", "Hong Kong": "zh-Hant", "South Korea": "ko",
            "Thailand": "th", "Vietnam": "vi", "Indonesia": "id", "Mexico": "es", "Netherlands": "nl", "Turkey": "tr",
            "United Arab Emirates": "ar", "Saudi Arabia": "ar", "Egypt": "ar", "Russia": "ru", "Ukraine": "uk",
            "Poland": "pl", "Greece": "el", "United States": "en", "United Kingdom": "en", "Australia": "en",
            "Singapore": "en", "Burma": "my", "Czech Republic": "cs", "Switzerland": "de", "Israel": "he", "Kenya": "sw",
        ]
        for (country, lang) in expected {
            XCTAssertEqual(Phrasebook.language(forCountry: country), lang, country)
        }
        XCTAssertEqual(Phrasebook.language(forCountry: "JP"), "ja")
        XCTAssertNil(Phrasebook.language(forCountry: ""))
        XCTAssertNil(Phrasebook.language(forCountry: "Atlantis"))
    }

    func testNamesWrittenDifferentlyStillMatch() {
        XCTAssertEqual(Phrasebook.countryCode(for: "Sao Tome and Principe"), "ST")
        XCTAssertEqual(Phrasebook.countryCode(for: "Saint Kitts and Nevis"), "KN")
        XCTAssertEqual(Phrasebook.countryCode(for: "Bosnia and Herzegovina"), "BA")
        XCTAssertEqual(Phrasebook.countryCode(for: "Reunion"), "RE")
        XCTAssertEqual(Phrasebook.countryCode(for: "Cote d'Ivoire"), "CI")
        XCTAssertEqual(Phrasebook.fold("St. Lucia"), "saint lucia")
    }

    func testTheBusiestCountriesInTheAirportListAllHaveALanguage() {
        var counts: [String: Int] = [:]
        for a in db.all { counts[a.country, default: 0] += 1 }
        let top = counts.sorted { $0.value > $1.value }.prefix(70).map(\.key)
        let missing = top.filter { Phrasebook.language(forCountry: $0) == nil }
        XCTAssertTrue(missing.isEmpty, "no language for \(missing)")
        // Nearly every airport in the list gets a language.
        let covered = db.all.filter { Phrasebook.language(forCountry: $0.country) != nil }.count
        let uncovered = Set(db.all.map(\.country)).filter { Phrasebook.language(forCountry: $0) == nil }.sorted()
        XCTAssertGreaterThan(Double(covered) / Double(db.all.count), 0.97, "no language for \(uncovered)")
    }

    func testEveryTableEntryIsAWellFormedCode() {
        for (country, lang) in Phrasebook.languageByCountry {
            XCTAssertEqual(country.count, 2, country)
            XCTAssertEqual(country, country.uppercased(), country)
            XCTAssertFalse(lang.isEmpty, country)
            XCTAssertFalse(Locale.Language(identifier: lang).languageCode == nil, "\(country) \(lang)")
        }
    }

    func testTargetForAFlightAbroad() {
        let f = trip("JFK", "HND")
        XCTAssertEqual(Phrasebook.target(for: f, preferred: ["en-US"], now: T0), "ja")
        XCTAssertEqual(Phrasebook.target(for: trip("ORD", "FRA"), preferred: ["en-GB"], now: T0), "de")
        XCTAssertEqual(Phrasebook.target(for: trip("AMS", "BCN"), preferred: ["en"], now: T0), "es")
    }

    func testNoCardForYourOwnLanguage() {
        let f = trip("JFK", "HND")
        XCTAssertNil(Phrasebook.target(for: f, preferred: ["ja-JP"], now: T0))
        XCTAssertNil(Phrasebook.target(for: f, preferred: ["en-US", "ja"], now: T0), "any language you read counts")
        XCTAssertNil(Phrasebook.target(for: trip("LHR", "JFK"), preferred: ["en-GB"], now: T0))
        XCTAssertEqual(Phrasebook.target(for: trip("LHR", "JFK"), preferred: ["fr-FR"], now: T0), "en")
        // Traditional Chinese is still Chinese to someone who reads Simplified.
        XCTAssertNil(Phrasebook.target(for: trip("SIN", "TPE"), preferred: ["zh-Hans-CN"], now: T0))
    }

    func testNoCardForFriendsDomesticTripsCancelledOrLongPastFlights() {
        XCTAssertNil(Phrasebook.target(for: trip("JFK", "HND", friend: "Sam"), preferred: ["en"], now: T0))
        XCTAssertNil(Phrasebook.target(for: trip("BLR", "DEL"), preferred: ["en"], now: T0), "one country")
        var cancelled = trip("JFK", "HND")
        cancelled.phase = .cancelled
        XCTAssertNil(Phrasebook.target(for: cancelled, preferred: ["en"], now: T0))
        let landedYesterday = trip("JFK", "HND", inHours: -40)
        XCTAssertNil(Phrasebook.target(for: landedYesterday, preferred: ["en"], now: T0))
        let landedThisMorning = trip("JFK", "HND", inHours: -12)
        XCTAssertEqual(Phrasebook.target(for: landedThisMorning, preferred: ["en"], now: T0), "ja")
    }

    func testDiversionUsesTheAirportYouActuallyLandAt() {
        var f = trip("JFK", "HND")
        f.divertedTo = db.airport("ICN")
        XCTAssertEqual(Phrasebook.target(for: f, preferred: ["en"], now: T0), "ko")
    }

    func testBaseLanguageAndOwnLanguage() {
        XCTAssertEqual(Phrasebook.baseLanguage("zh-Hans"), "zh")
        XCTAssertEqual(Phrasebook.baseLanguage("pt_BR"), "pt")
        XCTAssertEqual(Phrasebook.baseLanguage("EN"), "en")
        XCTAssertTrue(Phrasebook.isOwnLanguage("pt-BR", preferred: ["pt-PT"]))
        XCTAssertFalse(Phrasebook.isOwnLanguage("es", preferred: ["en-US", "fr"]))
        XCTAssertEqual(Phrasebook.sourceLanguage(appLocalizations: ["de"]), "de")
        XCTAssertEqual(Phrasebook.sourceLanguage(appLocalizations: ["Base"]), "en")
        XCTAssertEqual(Phrasebook.sourceLanguage(appLocalizations: []), "en")
    }

    func testPlacementFollowsThePhase() {
        XCTAssertEqual(Phrasebook.placement(for: .scheduled), .beforeArrivalCard)
        XCTAssertEqual(Phrasebook.placement(for: .enRoute), .beforeArrivalCard)
        XCTAssertEqual(Phrasebook.placement(for: .landed), .afterArrivalCard)
        XCTAssertEqual(Phrasebook.placement(for: .arrived), .afterArrivalCard)
    }

    func testSixPhrasesAndTheHotelIsNeverTranslated() {
        XCTAssertEqual(Phrasebook.Phrase.allCases.count, 6)
        XCTAssertEqual(Phrasebook.Phrase.taxi.display(hotel: "  Park Hotel "), "Taxi to Park Hotel")
        XCTAssertEqual(Phrasebook.Phrase.taxi.display(hotel: ""), "Taxi to my hotel")
        XCTAssertFalse(Phrasebook.Phrase.taxi.source.contains("Park Hotel"))
        XCTAssertEqual(Phrasebook.Phrase.baggage.source, "Where is baggage claim?")
        XCTAssertEqual(Set(Phrasebook.sampleJapanese.keys), Set(Phrasebook.Phrase.allCases))
    }

    func testTranslationsAreSavedOnlyWhenComplete() throws {
        let suite = "contrail.tests.phrasebook.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(Phrasebook.cached(source: "en", target: "ja", defaults: defaults))
        Phrasebook.store([.thanks: "ありがとう"], source: "en", target: "ja", defaults: defaults)
        XCTAssertNil(Phrasebook.cached(source: "en", target: "ja", defaults: defaults), "a partial set is not kept")
        Phrasebook.store(Phrasebook.sampleJapanese, source: "en", target: "ja", defaults: defaults)
        XCTAssertEqual(Phrasebook.cached(source: "en", target: "ja", defaults: defaults), Phrasebook.sampleJapanese)
        XCTAssertNil(Phrasebook.cached(source: "fr", target: "ja", defaults: defaults), "kept per source language")
    }
}
