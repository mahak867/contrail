import XCTest
@testable import Contrail

private func airport(_ code: String, city: String, name: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: name, city: city, country: "", lat: 0, lon: 0, tz: "UTC")
}

private func flight(_ number: String, airline: String, from: AirportRef, to: AirportRef) -> Flight {
    let dep = Date(timeIntervalSince1970: 1_780_000_000)
    return Flight(number: number, airlineName: airline, airlineIATA: String(number.prefix(2)),
                  departure: FlightEndpoint(airport: from, scheduled: dep),
                  arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(3 * 3600)))
}

final class AdaptiveLayoutTests: XCTestCase {
    // MARK: Top-level mode

    func testCompactWidthAlwaysGetsTheShell() {
        XCTAssertEqual(AdaptiveLayout.mode(widthClass: .compact, width: 0), .shell)
        XCTAssertEqual(AdaptiveLayout.mode(widthClass: .compact, width: 1366), .shell)
        XCTAssertEqual(AdaptiveLayout.mode(widthClass: nil, width: 1024), .shell)
    }

    func testRegularWidthGetsTheSplitView() {
        // Before the window is measured, and on every iPad full-screen or half Split View width.
        for w: CGFloat in [0, 678, 744, 834, 1024, 1194, 1376] {
            XCTAssertEqual(AdaptiveLayout.mode(widthClass: .regular, width: w), .split, "width \(w)")
        }
    }

    func testNarrowRegularWindowFallsBackToTheShell() {
        XCTAssertEqual(AdaptiveLayout.mode(widthClass: .regular, width: 520), .shell)
    }

    // MARK: Columns

    func testListWidthStaysWithinBounds() {
        XCTAssertEqual(AdaptiveLayout.listWidth(for: 600), AdaptiveLayout.minimumListWidth)
        XCTAssertEqual(AdaptiveLayout.listWidth(for: 2000), AdaptiveLayout.maximumListWidth)
        let mid = AdaptiveLayout.listWidth(for: 1000)
        XCTAssertEqual(mid, 380)
        for w in stride(from: CGFloat(500), through: 2500, by: 50) {
            let l = AdaptiveLayout.listWidth(for: w)
            XCTAssertGreaterThanOrEqual(l, AdaptiveLayout.minimumListWidth)
            XCTAssertLessThanOrEqual(l, AdaptiveLayout.maximumListWidth)
        }
    }

    func testDetailPanelGoesSideOnlyWhenRegularAndWide() {
        // iPhone portrait and small iPhones in landscape keep the bottom panel.
        XCTAssertEqual(AdaptiveLayout.detailPanel(widthClass: .compact, width: 393), .bottom)
        XCTAssertEqual(AdaptiveLayout.detailPanel(widthClass: .compact, width: 852), .bottom)
        // Large iPhones in landscape and the iPad detail column in landscape go side by side.
        XCTAssertEqual(AdaptiveLayout.detailPanel(widthClass: .regular, width: 932), .side)
        XCTAssertEqual(AdaptiveLayout.detailPanel(widthClass: .regular, width: 1194 - 420), .side)
        // A narrow iPad column (portrait, beside the list) is too tight for a 380-point panel and a map.
        XCTAssertEqual(AdaptiveLayout.detailPanel(widthClass: .regular, width: 834 - 333), .bottom)
        XCTAssertEqual(AdaptiveLayout.detailPanel(widthClass: .regular, width: AdaptiveLayout.sidePanelMinimumWidth), .side)
        XCTAssertEqual(AdaptiveLayout.detailPanel(widthClass: .regular, width: AdaptiveLayout.sidePanelMinimumWidth - 1), .bottom)
    }

    func testSidebarStepsAsideForFlightsUnlessThereIsRoomForEverything() {
        // Other sections leave it to the system.
        XCTAssertEqual(AdaptiveLayout.sidebar(isFlights: false, windowWidth: 834), .automatic)
        XCTAssertEqual(AdaptiveLayout.sidebar(isFlights: false, windowWidth: 1376), .automatic)
        // Every iPad: list and flight first.
        for w: CGFloat in [744, 834, 1024, 1194, 1376] {
            XCTAssertEqual(AdaptiveLayout.sidebar(isFlights: true, windowWidth: w), .hidden, "width \(w)")
        }
        // A big Mac window has room for sidebar, list and the flight with its side panel.
        XCTAssertEqual(AdaptiveLayout.sidebar(isFlights: true, windowWidth: 1800), .automatic)
    }

    func testReadableMargin() {
        XCTAssertEqual(AdaptiveLayout.readableMargin(for: 393), 0)
        XCTAssertEqual(AdaptiveLayout.readableMargin(for: AdaptiveLayout.readableWidth), 0)
        XCTAssertEqual(AdaptiveLayout.readableMargin(for: 1120), 200)
    }

    // MARK: Which flight opens

    func testKeepsAnOpenFlightThatStillExists() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(AdaptiveLayout.flightToShow(current: a, featured: b, upcoming: [b, a], all: [a, b]), a)
    }

    func testFallsBackToFeaturedThenFirstUpcoming() {
        let gone = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(AdaptiveLayout.flightToShow(current: gone, featured: b, upcoming: [c, b], all: [b, c]), b)
        XCTAssertEqual(AdaptiveLayout.flightToShow(current: nil, featured: nil, upcoming: [c, b], all: [b, c]), c)
        XCTAssertNil(AdaptiveLayout.flightToShow(current: nil, featured: nil, upcoming: [], all: []))
    }

    // MARK: Filter

    func testFilterMatchesNumberAirlineAndAirports() {
        let zrh = airport("ZRH", city: "Zürich", name: "Zurich Airport")
        let jfk = airport("JFK", city: "New York", name: "John F. Kennedy International")
        let f = flight("LX 14", airline: "Swiss", from: zrh, to: jfk)
        XCTAssertTrue(FlightFilter.matches(f, query: ""))
        XCTAssertTrue(FlightFilter.matches(f, query: "lx14"))
        XCTAssertTrue(FlightFilter.matches(f, query: "LX 14"))
        XCTAssertTrue(FlightFilter.matches(f, query: "swiss"))
        XCTAssertTrue(FlightFilter.matches(f, query: "zurich"))   // accents folded
        XCTAssertTrue(FlightFilter.matches(f, query: "new york"))
        XCTAssertTrue(FlightFilter.matches(f, query: "jfk zrh"))
        XCTAssertFalse(FlightFilter.matches(f, query: "london"))
        XCTAssertFalse(FlightFilter.matches(f, query: "swiss london"))   // every word has to match
    }

    func testApplyKeepsOrderAndIgnoresBlankQuery() {
        let lhr = airport("LHR", city: "London", name: "Heathrow")
        let cdg = airport("CDG", city: "Paris", name: "Charles de Gaulle")
        let flights = [flight("BA 304", airline: "British Airways", from: lhr, to: cdg),
                       flight("AF 1081", airline: "Air France", from: cdg, to: lhr)]
        XCTAssertEqual(FlightFilter.apply(flights, query: "  ").map(\.number), ["BA 304", "AF 1081"])
        XCTAssertEqual(FlightFilter.apply(flights, query: "paris").map(\.number), ["BA 304", "AF 1081"])
        XCTAssertEqual(FlightFilter.apply(flights, query: "air france").map(\.number), ["AF 1081"])
    }

    // MARK: Commands

    func testCommandKeysAreDistinctLetters() {
        let keys = AppCommand.allCases.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(AppCommand.addFlight.key, "n")
        XCTAssertEqual(AppCommand.find.key, "f")
        XCTAssertEqual(AppCommand.refresh.key, "r")
        for c in AppCommand.allCases {
            XCTAssertTrue(c.key.isLetter && c.key.isLowercase)
            XCTAssertFalse(c.title.isEmpty)
            XCTAssertFalse(c.symbol.isEmpty)
        }
    }
}
