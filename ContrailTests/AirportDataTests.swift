import XCTest
@testable import Contrail

/// Checks the bundled airport list that tools/update_airports.py writes.
final class AirportDataTests: XCTestCase {
    private let db = AirportDatabase.shared

    func testSampleAirportsArePresent() {
        let sample = ["DEL", "BOM", "BLR", "MAA", "HYD", "GOX", "DOH", "DXB", "SIN", "LHR", "IST", "BER", "JFK", "SFO", "ORD", "PKX", "TFU"]
        for code in sample {
            XCTAssertNotNil(db.airport(code), code)
        }
        XCTAssertGreaterThan(db.all.count, 5_000)
    }

    func testCodesAreUniqueAndWellFormed() {
        let iata = db.all.map(\.iata)
        XCTAssertEqual(Set(iata).count, iata.count, "duplicate IATA codes")
        let icao = db.all.map(\.icao).filter { !$0.isEmpty }
        XCTAssertEqual(Set(icao).count, icao.count, "duplicate ICAO codes")
        let letters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        for a in db.all {
            XCTAssertEqual(a.iata.count, 3, a.iata)
            XCTAssertTrue(a.iata.unicodeScalars.allSatisfy { letters.contains($0) }, a.iata)
            XCTAssertTrue(a.icao.isEmpty || a.icao.count == 4, "\(a.iata) \(a.icao)")
            XCTAssertFalse(a.name.isEmpty, a.iata)
            XCTAssertFalse(a.city.isEmpty, a.iata)
            XCTAssertFalse(a.country.isEmpty, a.iata)
        }
    }

    func testCoordinatesAreValid() {
        for a in db.all {
            XCTAssertTrue((-90...90).contains(a.lat), a.iata)
            XCTAssertTrue((-180...180).contains(a.lon), a.iata)
            XCTAssertFalse(a.lat == 0 && a.lon == 0, a.iata)
        }
    }

    func testTimeZonesAreValid() {
        for tz in Set(db.all.map(\.tz)) {
            XCTAssertNotNil(TimeZone(identifier: tz), tz)
        }
        // Spot-check the local offsets the app shows.
        let jan = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00 UTC
        XCTAssertEqual(db.airport("DEL")?.timeZone.secondsFromGMT(for: jan), 19_800)
        XCTAssertEqual(db.airport("DOH")?.timeZone.secondsFromGMT(for: jan), 3 * 3600)
        XCTAssertEqual(db.airport("JFK")?.timeZone.secondsFromGMT(for: jan), -5 * 3600)
        XCTAssertEqual(db.airport("TFU")?.timeZone.secondsFromGMT(for: jan), 8 * 3600)
        XCTAssertEqual(db.airport("URC")?.timeZone.secondsFromGMT(for: jan), 8 * 3600, "Xinjiang flies on Beijing time")
    }

    func testCountryNamesMatchWhatTheAppCompares() {
        XCTAssertEqual(db.airport("GOX")?.country, "India")
        XCTAssertEqual(db.airport("BER")?.country, "Germany")
        XCTAssertEqual(db.airport("JFK")?.country, "United States")
        XCTAssertEqual(db.airport("LHR")?.country, "United Kingdom")
        let countries = Set(db.all.map(\.country))
        for name in PassengerRights.euCountries.union(PassengerRights.usCountries).union(PassengerRights.ukCountries) {
            XCTAssertTrue(countries.contains(name), "no airport has the country name \(name)")
        }
    }

    func testIdentifiersForNewerAirports() {
        XCTAssertEqual(db.airport("PKX")?.icao, "ZBAD")
        XCTAssertEqual(db.airport("ZUTF")?.iata, "TFU")
        XCTAssertEqual(db.airport("VOGA")?.iata, "GOX")
        XCTAssertEqual(db.airport("NMI")?.city, "Navi Mumbai")
    }

    func testSearchFindsCitiesPeopleType() {
        XCTAssertTrue(db.search("goa").contains { $0.iata == "GOX" })
        XCTAssertTrue(db.search("goa").contains { $0.iata == "GOI" })
        XCTAssertTrue(db.search("bengaluru").contains { $0.iata == "BLR" })
        XCTAssertTrue(db.search("chennai").contains { $0.iata == "MAA" })
        XCTAssertTrue(db.search("doha").contains { $0.iata == "DOH" })
        // City names now carry their accents; plain typing still finds them.
        XCTAssertTrue(db.search("urumqi").contains { $0.iata == "URC" })
        XCTAssertTrue(db.search("malaga").contains { $0.iata == "AGP" })
        XCTAssertTrue(db.search("Düsseldorf").contains { $0.iata == "DUS" })
    }

    func testClosedAirportsAreGone() {
        XCTAssertNil(db.airport("TXL"), "Berlin Tegel closed in 2020")
        XCTAssertNil(db.airport("SXF"), "Berlin Schönefeld is now BER")
    }

    func testPastedTextIgnoresWordsThatAreAlsoAirportCodes() {
        let found = ImportParser.parseText("But set an alarm: flight AI 101 BLR to DEL")
        XCTAssertEqual(found.first?.from?.iata, "BLR")
        XCTAssertEqual(found.first?.to?.iata, "DEL")
    }
}
