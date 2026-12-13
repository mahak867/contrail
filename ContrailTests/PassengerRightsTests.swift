import XCTest
@testable import Contrail

private func situation(cancelled: Bool = false, arr: Int = 0, dep: Int? = nil, km: Double, block: Int,
                       from: String, to: String, airline: String? = nil, notice: Double? = nil, hour: Int = 10) -> PassengerRights.Situation {
    PassengerRights.Situation(cancelled: cancelled, arrivalDelay: arr, departureDelay: dep ?? arr, distanceKm: km, blockMinutes: block,
                              fromCountry: from, toCountry: to, airlineCountry: airline, cancellationNoticeHours: notice, departureLocalHour: hour)
}

private func find(_ r: PassengerRights.Regime, _ s: PassengerRights.Situation) -> PassengerRights.Finding? {
    PassengerRights.assess(s).first { $0.regime == r }
}

final class PassengerRightsTests: XCTestCase {
    // MARK: Nothing to show

    func testShortDelaysShowNothing() {
        XCTAssertTrue(PassengerRights.assess(situation(arr: 90, km: 1700, block: 160, from: "India", to: "India")).isEmpty)
        XCTAssertTrue(PassengerRights.assess(situation(arr: 119, km: 900, block: 100, from: "France", to: "Spain")).isEmpty)
    }

    func testUncoveredRouteShowsNothing() {
        // Dubai to Singapore on a non-EU airline: none of the four regimes applies.
        XCTAssertTrue(PassengerRights.assess(situation(cancelled: true, km: 5840, block: 440, from: "United Arab Emirates", to: "Singapore", airline: "AE")).isEmpty)
    }

    // MARK: India

    func testDGCACancellationCapsFollowBlockTime() {
        XCTAssertEqual(find(.dgca, situation(cancelled: true, km: 300, block: 55, from: "India", to: "India", notice: 3))?.amount, 5_000)
        XCTAssertEqual(find(.dgca, situation(cancelled: true, km: 600, block: 100, from: "India", to: "India", notice: 3))?.amount, 7_500)
        XCTAssertEqual(find(.dgca, situation(cancelled: true, km: 1700, block: 165, from: "India", to: "India", notice: 3))?.amount, 10_000)
    }

    func testDGCANoCashWithADayOfNotice() {
        let f = find(.dgca, situation(cancelled: true, km: 1700, block: 165, from: "India", to: "India", notice: 30))
        XCTAssertNotNil(f)
        XCTAssertNil(f?.amount)
    }

    func testDGCAUnknownNoticeStillQuotesTheCap() {
        XCTAssertEqual(find(.dgca, situation(cancelled: true, km: 1700, block: 165, from: "India", to: "India"))?.amount, 10_000)
    }

    func testDGCAMealsDependOnBlockTime() {
        // Up to 2 h 30 block: meals from 2 h.
        XCTAssertNotNil(find(.dgca, situation(arr: 125, km: 1700, block: 150, from: "India", to: "India")))
        // 2 h 30 to 5 h block: meals only from 3 h, so a 2 h 10 delay gets nothing yet.
        XCTAssertNil(find(.dgca, situation(arr: 130, km: 2000, block: 200, from: "India", to: "India")))
        XCTAssertNotNil(find(.dgca, situation(arr: 185, km: 2000, block: 200, from: "India", to: "India")))
    }

    func testDGCALongDelayOffersRefundAndOvernightHotel() {
        let f = find(.dgca, situation(arr: 400, km: 1700, block: 165, from: "India", to: "India", hour: 22))
        XCTAssertEqual(f?.items.count, 4) // meals, refund or alternate, hotel, no cash
        XCTAssertNil(f?.amount)
    }

    func testDGCAIsDomesticOnly() {
        XCTAssertNil(find(.dgca, situation(cancelled: true, km: 2700, block: 230, from: "India", to: "United Arab Emirates", airline: "IN")))
    }

    // MARK: EU and UK

    func testEUBands() {
        XCTAssertEqual(find(.eu261, situation(arr: 200, km: 1240, block: 140, from: "Netherlands", to: "Spain"))?.amount, 250)
        // Intra-EU over 1,500 km is always the middle band, even past 3,500 km.
        XCTAssertEqual(find(.eu261, situation(arr: 200, km: 3700, block: 300, from: "Portugal", to: "Finland"))?.amount, 400)
        XCTAssertEqual(find(.eu261, situation(arr: 300, km: 6700, block: 520, from: "Germany", to: "India"))?.amount, 600)
    }

    func testEULongHaulThreeToFourHoursIsHalved() {
        XCTAssertEqual(find(.eu261, situation(arr: 200, km: 6700, block: 520, from: "Germany", to: "India"))?.amount, 300)
    }

    func testEUArrivalsNeedAnEUAirline() {
        XCTAssertNotNil(find(.eu261, situation(arr: 200, km: 6700, block: 520, from: "India", to: "Germany", airline: "DE")))
        XCTAssertNil(find(.eu261, situation(arr: 200, km: 6700, block: 520, from: "India", to: "Germany", airline: "IN")))
        XCTAssertNil(find(.eu261, situation(arr: 200, km: 6700, block: 520, from: "India", to: "Germany")))
    }

    func testEUCancellationWithTwoWeeksNoticeHasNoCompensation() {
        let f = find(.eu261, situation(cancelled: true, km: 1000, block: 120, from: "France", to: "Italy", notice: 15 * 24))
        XCTAssertNotNil(f)
        XCTAssertNil(f?.amount)
        XCTAssertEqual(find(.eu261, situation(cancelled: true, km: 1000, block: 120, from: "France", to: "Italy", notice: 48))?.amount, 250)
    }

    func testDelayBelowThreeHoursGetsCareButNoCash() {
        let f = find(.eu261, situation(arr: 150, km: 1000, block: 120, from: "France", to: "Italy"))
        XCTAssertNotNil(f)
        XCTAssertNil(f?.amount)
    }

    func testUKAmountsAndCoverage() {
        XCTAssertEqual(find(.uk261, situation(arr: 200, km: 5550, block: 480, from: "United Kingdom", to: "United States"))?.amount, 260)
        XCTAssertEqual(find(.uk261, situation(arr: 260, km: 5550, block: 480, from: "United Kingdom", to: "United States"))?.amount, 520)
        XCTAssertEqual(find(.uk261, situation(arr: 200, km: 2400, block: 210, from: "United Kingdom", to: "Morocco"))?.amount, 350)
        // Into the UK from outside Europe on a UK airline.
        XCTAssertNotNil(find(.uk261, situation(arr: 260, km: 5550, block: 480, from: "United States", to: "United Kingdom", airline: "GB")))
        XCTAssertNil(find(.uk261, situation(arr: 260, km: 5550, block: 480, from: "United States", to: "United Kingdom", airline: "US")))
        // EU to UK is EU261's job, not UK261's.
        XCTAssertNil(find(.uk261, situation(arr: 200, km: 400, block: 75, from: "France", to: "United Kingdom", airline: "GB")))
        XCTAssertNotNil(find(.eu261, situation(arr: 200, km: 400, block: 75, from: "France", to: "United Kingdom", airline: "GB")))
    }

    // MARK: United States

    func testUSRefundThresholds() {
        XCTAssertNotNil(find(.usDOT, situation(arr: 185, km: 1500, block: 200, from: "United States", to: "United States")))
        XCTAssertNil(find(.usDOT, situation(arr: 185, km: 5550, block: 480, from: "United States", to: "United Kingdom")))
        XCTAssertNotNil(find(.usDOT, situation(arr: 365, km: 5550, block: 480, from: "United States", to: "United Kingdom")))
        XCTAssertNotNil(find(.usDOT, situation(cancelled: true, km: 1500, block: 200, from: "United States", to: "United States")))
        XCTAssertNil(find(.usDOT, situation(arr: 365, km: 1500, block: 200, from: "United States", to: "United States"))?.amount)
    }

    func testTransatlanticCanCarrySeveralRegimes() {
        let regimes = PassengerRights.assess(situation(arr: 400, km: 5550, block: 480, from: "United Kingdom", to: "United States")).map(\.regime)
        XCTAssertEqual(regimes, [.uk261, .usDOT])
    }

    // MARK: Flights

    private func flight(from: AirportRef, to: AirportRef, delay: Int, cancelled: Bool = false, friend: String? = nil) -> Flight {
        let dep = Date(timeIntervalSince1970: 1_780_000_000)
        var f = Flight(number: "6E 2131", airlineName: "IndiGo", airlineIATA: "6E",
                       departure: FlightEndpoint(airport: from, scheduled: dep, revised: dep.addingTimeInterval(Double(delay) * 60)),
                       arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(165 * 60), revised: dep.addingTimeInterval(Double(165 + delay) * 60)))
        if cancelled {
            f.phase = .cancelled
            f.phaseIsReported = true
            f.events = [FlightEvent(date: dep.addingTimeInterval(-2 * 3600), kind: .cancelled, message: "Cancelled")]
        }
        f.friendName = friend
        return f
    }

    private let BLR = AirportRef(iata: "BLR", icao: "VOBL", name: "Bengaluru", city: "Bengaluru", country: "India", lat: 13.1979, lon: 77.7063, tz: "Asia/Kolkata")
    private let DEL = AirportRef(iata: "DEL", icao: "VIDP", name: "Delhi", city: "Delhi", country: "India", lat: 28.5665, lon: 77.1031, tz: "Asia/Kolkata")

    func testSituationReadsNoticeFromTheCancellationEvent() {
        let s = PassengerRights.situation(for: flight(from: BLR, to: DEL, delay: 0, cancelled: true))
        XCTAssertEqual(s.cancellationNoticeHours ?? -1, 2, accuracy: 0.01)
        XCTAssertEqual(s.blockMinutes, 165)
        XCTAssertEqual(s.airlineCountry, "IN")
        XCTAssertEqual(PassengerRights.assess(flight(from: BLR, to: DEL, delay: 0, cancelled: true)).first?.amount, 10_000)
    }

    func testFriendsFlightsAreSkipped() {
        XCTAssertTrue(PassengerRights.assess(flight(from: BLR, to: DEL, delay: 0, cancelled: true, friend: "Sam")).isEmpty)
    }

    func testRightsCardJoinsTheDetailPanelOnlyWhenSomethingApplies() {
        let cancelled = flight(from: BLR, to: DEL, delay: 0, cancelled: true)
        XCTAssertEqual(Array(DetailLayout.cards(for: .cancelled, flight: cancelled).prefix(2)), [.header, .rights])
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: flight(from: BLR, to: DEL, delay: 20)).contains(.rights))
    }

    func testClaimSummaryLeavesOutSeatAndBookingCode() {
        var f = flight(from: BLR, to: DEL, delay: 0, cancelled: true)
        f.seat = "12C"
        f.bookingCode = "QX7ZPL"
        let text = PassengerRights.claimSummary(f, findings: PassengerRights.assess(f))
        XCTAssertTrue(text.contains("6E 2131"))
        XCTAssertTrue(text.contains("cancelled"))
        XCTAssertTrue(text.contains("DGCA"))
        XCTAssertFalse(text.contains("12C"))
        XCTAssertFalse(text.contains("QX7ZPL"))
    }
}
