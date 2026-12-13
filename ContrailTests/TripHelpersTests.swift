import XCTest
@testable import Contrail

private func airport(_ code: String, _ lat: Double, _ lon: Double, country: String, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: country, lat: lat, lon: lon, tz: tz)
}

private let BOM = airport("BOM", 19.0887, 72.8679, country: "India", tz: "Asia/Calcutta")
private let BLR = airport("BLR", 13.1979, 77.7063, country: "India", tz: "Asia/Calcutta")
private let LHR = airport("LHR", 51.4700, -0.4543, country: "United Kingdom", tz: "Europe/London")

private func flight(_ a: AirportRef, _ b: AirportRef, dep: Date = Date(timeIntervalSince1970: 1_780_000_000)) -> Flight {
    Flight(number: "AI 805", airlineName: "Air India", airlineIATA: "AI",
           departure: FlightEndpoint(airport: a, scheduled: dep),
           arrival: FlightEndpoint(airport: b, scheduled: dep.addingTimeInterval(2 * 3600)))
}

private func query(_ u: URL) -> [String: String] {
    Dictionary((URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

final class TripLinksTests: XCTestCase {
    func testIndianAirportsOfferOlaAndRapido() {
        XCTAssertEqual(TripLinks.services(at: BOM), [.uber, .ola, .rapido])
        XCTAssertEqual(TripLinks.services(at: LHR), [.uber])
    }

    func testBeforeDepartureRidesGoToTheDepartureAirport() {
        let rides = TripLinks.rides(for: flight(BOM, BLR), departed: false)
        XCTAssertEqual(rides.count, 3)
        XCTAssertTrue(rides.allSatisfy(\.toAirport))
        let uber = query(rides[0].url)
        XCTAssertEqual(rides[0].url.host, "m.uber.com")
        XCTAssertEqual(uber["pickup"], "my_location")
        XCTAssertEqual(uber["dropoff[latitude]"], "19.08870")
        XCTAssertEqual(uber["dropoff[longitude]"], "72.86790")
        let ola = query(rides[1].url)
        XCTAssertEqual(ola["drop_lat"], "19.08870")
        XCTAssertNil(ola["lat"])
    }

    func testAfterDepartureRidesStartAtTheArrivalAirport() {
        let rides = TripLinks.rides(for: flight(BOM, LHR), departed: true)
        XCTAssertEqual(rides.map(\.service), [.uber])
        let q = query(rides[0].url)
        XCTAssertEqual(q["pickup[latitude]"], "51.47000")
        XCTAssertEqual(q["pickup[nickname]"], "LHR Airport")
        XCTAssertFalse(rides[0].toAirport)
    }

    func testNoRidesWithoutCoordinates() {
        XCTAssertTrue(TripLinks.rides(for: flight(.unknown, BLR), departed: false).isEmpty)
    }

    func testChatLinksCarryTheText() throws {
        let w = try XCTUnwrap(TripLinks.whatsApp(text: "AI 805 & more"))
        XCTAssertEqual(w.host, "wa.me")
        XCTAssertEqual(query(w)["text"], "AI 805 & more")
        let t = try XCTUnwrap(TripLinks.telegram(text: "AI 805", link: URL(string: "contrail://flight?n=AI805")))
        XCTAssertEqual(query(t)["url"], "contrail://flight?n=AI805")
    }

    func testCheckInWindowAndSearch() throws {
        let f = flight(BOM, BLR)
        let dep = f.departure.best
        XCTAssertTrue(TripLinks.checkInOpen(for: f, now: dep.addingTimeInterval(-24 * 3600)))
        XCTAssertFalse(TripLinks.checkInOpen(for: f, now: dep.addingTimeInterval(-50 * 3600)))
        XCTAssertFalse(TripLinks.checkInOpen(for: f, now: dep.addingTimeInterval(-20 * 60)))
        XCTAssertEqual(query(try XCTUnwrap(TripLinks.checkIn(for: f)))["q"], "Air India web check-in AI 805")
    }

    func testDigiYatraOnlyForIndianDepartures() {
        XCTAssertTrue(TripLinks.digiYatraApplies(to: flight(BOM, LHR)))
        XCTAssertFalse(TripLinks.digiYatraApplies(to: flight(LHR, BOM)))
    }
}

final class ArrivalWeatherTests: XCTestCase {
    private let json = Data("""
    {"hourly":{"time":[1780000000,1780003600,1780007200],"temperature_2m":[24.4,26.6,null],
    "precipitation_probability":[10,55,80],"weather_code":[1,63,95]}}
    """.utf8)

    func testPicksTheClosestHour() throws {
        let w = try XCTUnwrap(ArrivalWeather.parse(json, at: Date(timeIntervalSince1970: 1_780_004_000)))
        XCTAssertEqual(w.tempC, 26.6, accuracy: 0.01)
        XCTAssertEqual(w.precipitationChance, 55)
        XCTAssertEqual(w.symbol, "cloud.rain")
    }

    func testSkipsHoursWithMissingValues() throws {
        // 1780007200 has no temperature, so the 1780003600 hour is used.
        let w = try XCTUnwrap(ArrivalWeather.parse(json, at: Date(timeIntervalSince1970: 1_780_007_200)))
        XCTAssertEqual(w.code, 63)
    }

    func testNothingWhenTheForecastDoesNotReach() {
        XCTAssertNil(ArrivalWeather.parse(json, at: Date(timeIntervalSince1970: 1_780_030_000)))
        XCTAssertNil(ArrivalWeather.parse(Data("{}".utf8), at: .now))
    }

    func testRequestAsksForTheThreeHourlyFields() throws {
        let u = try XCTUnwrap(ArrivalWeather.url(lat: 19.0887, lon: 72.8679))
        XCTAssertEqual(u.host, "api.open-meteo.com")
        XCTAssertEqual(query(u)["hourly"], "temperature_2m,precipitation_probability,weather_code")
        XCTAssertEqual(query(u)["latitude"], "19.0887")
    }
}

final class SharedFileImportTests: XCTestCase {
    func testKindFromExtension() {
        XCTAssertEqual(SharedFileImport.kind(forExtension: "PDF"), .pdf)
        XCTAssertEqual(SharedFileImport.kind(forExtension: "ics"), .calendar)
        XCTAssertEqual(SharedFileImport.kind(forExtension: "csv"), .csv)
        XCTAssertEqual(SharedFileImport.kind(forExtension: "eml"), .text)
    }

    func testTextFileFindsTheFlightNumber() {
        let c = SharedFileImport.candidates(fromText: "Your booking: flight BA 117 from LHR to JFK", kind: .text, fileName: "booking.eml")
        XCTAssertTrue(c.contains { $0.number.replacingOccurrences(of: " ", with: "") == "BA117" })
    }

    func testFileOnDiskIsReadOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = dir.appendingPathComponent("trip.txt")
        try Data("Flight UA 841 departs SFO".utf8).write(to: u)
        let found = try XCTUnwrap(SharedFileImport.read(u))
        XCTAssertEqual(found.fileName, "trip.txt")
        XCTAssertFalse(found.candidates.isEmpty)
    }
}

final class CalendarKeepCurrentTests: XCTestCase {
    func testOnlyMovedTimesNeedAnUpdate() {
        var f = flight(BOM, BLR)
        XCTAssertFalse(CalendarSync.needsUpdate(start: f.departure.scheduled, end: f.arrival.scheduled, flight: f))
        f.departure.revised = f.departure.scheduled.addingTimeInterval(40 * 60)
        XCTAssertTrue(CalendarSync.needsUpdate(start: f.departure.scheduled, end: f.arrival.scheduled, flight: f))
    }
}

final class TripHelpersLayoutTests: XCTestCase {
    func testHelpersShowUntilTheTripIsOver() {
        let f = flight(BOM, BLR)
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: f).contains(.helpers))
        XCTAssertTrue(DetailLayout.cards(for: .landed, flight: f).contains(.helpers))
        XCTAssertFalse(DetailLayout.cards(for: .arrived, flight: f).contains(.helpers))
        XCTAssertFalse(DetailLayout.cards(for: .cancelled, flight: f).contains(.helpers))
    }
}
