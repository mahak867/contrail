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
}
