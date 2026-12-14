import XCTest
@testable import Contrail

final class AirlineDirectoryTests: XCTestCase {
    func testLookupAirArabia() {
        let a = AirlineDirectory.airline(iata: "g9")
        XCTAssertEqual(a?.name, "Air Arabia")
        XCTAssertEqual(a?.icao, "ABY")
    }

    func testSearchByNameWord() {
        XCTAssertTrue(AirlineDirectory.search("emir", limit: 5).contains { $0.iata == "EK" })
        XCTAssertTrue(AirlineDirectory.search("qatar", limit: 5).contains { $0.iata == "QR" })
    }

    func testSearchByCodeCaseInsensitive() {
        XCTAssertEqual(AirlineDirectory.search("abY", limit: 5).first?.iata, "G9")
    }

    func testDiacriticInsensitive() {
        XCTAssertTrue(AirlineDirectory.search("aeromexico", limit: 5).contains { $0.iata == "AM" })
    }

    func testUniqueCodesAndLimit() {
        XCTAssertEqual(Set(AirlineDirectory.all.map(\.iata)).count, AirlineDirectory.all.count)
        XCTAssertLessThanOrEqual(AirlineDirectory.search("a", limit: 3).count, 3)
        XCTAssertTrue(AirlineDirectory.search("", limit: 3).isEmpty)
    }
    func testCurrentIndianAndGulfCarriers() {
        XCTAssertEqual(AirlineDirectory.airline(iata: "QP")?.name, "Akasa Air")
        XCTAssertEqual(AirlineDirectory.airline(iata: "IX")?.icao, "AXB")
        XCTAssertEqual(AirlineDirectory.airline(iata: "RX")?.name, "Riyadh Air")
        XCTAssertEqual(AirlineDirectory.airline(iata: "RX")?.country, "SA")
        XCTAssertEqual(AirlineDirectory.airline(iata: "9I")?.name, "Alliance Air")
        XCTAssertEqual(AirlineDirectory.airline(iata: "S5")?.name, "Star Air")
        XCTAssertEqual(AirlineDirectory.airline(iata: "IC")?.name, "Fly91")
        XCTAssertTrue(AirlineDirectory.search("riyadh", limit: 5).contains { $0.iata == "RX" })
        XCTAssertEqual(AirlineDirectory.airline(iata: "KM")?.name, "KM Malta Airlines")
    }

    func testCarriersThatStoppedFlyingAreGone() {
        XCTAssertNil(AirlineDirectory.airline(iata: "OK"), "Czech Airlines stopped flying in 2024")
        XCTAssertNil(AirlineDirectory.airline(iata: "3K"), "Jetstar Asia stopped flying in 2025")
    }

    func testICAOCodesAreUniqueWhenKnown() {
        let icao = AirlineDirectory.all.map(\.icao).filter { !$0.isEmpty }
        XCTAssertEqual(Set(icao).count, icao.count)
        XCTAssertTrue(icao.allSatisfy { $0.count == 3 })
    }
}
