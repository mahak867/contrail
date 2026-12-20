import XCTest
import Accessibility
@testable import Contrail

// Audio Graphs and VoiceOver rotors: what each chart hands VoiceOver, and where each rotor jumps.

private func airport(_ code: String, city: String, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: city, country: "", lat: 0, lon: 0, tz: tz)
}

private let LHR = airport("LHR", city: "London", tz: "Europe/London")
private let JFK = airport("JFK", city: "New York", tz: "America/New_York")

/// A flight that left `daysAgo` days before `base` and arrived `lateMinutes` late.
private func pastFlight(daysAgo: Int, lateMinutes: Int, cancelled: Bool = false, base: Date) -> Flight {
    let dep = base.addingTimeInterval(-Double(daysAgo) * 86_400)
    var f = Flight(number: "BA 117", airlineName: "Test", airlineIATA: "BA",
                   departure: FlightEndpoint(airport: LHR, scheduled: dep),
                   arrival: FlightEndpoint(airport: JFK, scheduled: dep.addingTimeInterval(8 * 3600)))
    f.arrival.actual = f.arrival.scheduled.addingTimeInterval(Double(lateMinutes) * 60)
    if cancelled { f.phase = .cancelled; f.arrival.actual = nil }
    return f
}

private func upcoming(_ number: String, departingIn seconds: TimeInterval, lateMinutes: Int = 0, from now: Date) -> Flight {
    let dep = now.addingTimeInterval(seconds)
    var f = Flight(number: number, airlineName: "Test", airlineIATA: "BA",
                   departure: FlightEndpoint(airport: LHR, scheduled: dep),
                   arrival: FlightEndpoint(airport: JFK, scheduled: dep.addingTimeInterval(8 * 3600)))
    if lateMinutes > 0 {
        f.departure.revised = dep.addingTimeInterval(Double(lateMinutes) * 60)
        f.arrival.revised = f.arrival.scheduled.addingTimeInterval(Double(lateMinutes) * 60)
    }
    return f
}

@MainActor
final class ChartAudioTests: XCTestCase {
    private func requireEnglish() throws {
        try XCTSkipUnless(Locale.current.identifier.hasPrefix("en"), "English wording checks")
    }

    private let forecast = DelayForecast(expectedMinutes: 22, buckets: [0.2, 0.5, 0.2, 0.08, 0.02],
                                         reasons: ["Busy evening"], confidence: .medium, computedAt: .now)

    // MARK: Charts

    func testForecastHasOneBarPerBucketInPercent() {
        let c = ChartAudio.forecast(forecast)
        XCTAssertEqual(c.categories, DelayForecast.bucketLabels)
        XCTAssertEqual(c.series.count, 1)
        XCTAssertEqual(c.series[0].points.map(\.y), [20, 50, 20, 8, 2])
        XCTAssertEqual(c.yRange, 0...100)
        XCTAssertEqual(c.unit, .percent)
        // Every point sits on one of the axis categories.
        XCTAssertTrue(c.series[0].points.allSatisfy { c.categories.contains($0.x) })
    }

    func testForecastSummaryNamesTheMostLikelyBucket() throws {
        try requireEnglish()
        let c = ChartAudio.forecast(forecast)
        XCTAssertTrue(c.summary.contains("About 22 min late"), c.summary)
        XCTAssertTrue(c.summary.contains("Most likely: 15–29 min, 50 percent"), c.summary)
        XCTAssertEqual(c.series[0].points[0].label, "On time: 20 percent")
    }

    func testHistoryIsOldestFirstWithMinutesLateAndCancelledAtZero() throws {
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let days = [pastFlight(daysAgo: 1, lateMinutes: 40, base: base),
                    pastFlight(daysAgo: 3, lateMinutes: 0, base: base),
                    pastFlight(daysAgo: 2, lateMinutes: 0, cancelled: true, base: base),
                    pastFlight(daysAgo: 4, lateMinutes: -6, base: base)]
        let c = ChartAudio.history(days)
        XCTAssertEqual(c.series[0].points.map(\.y), [0, 0, 0, 40], "oldest first; early and cancelled days sit at zero")
        XCTAssertEqual(c.categories.count, 4)
        XCTAssertEqual(Set(c.categories).count, 4)
        XCTAssertEqual(c.yRange.upperBound, 40)
        try requireEnglish()
        XCTAssertTrue(c.series[0].points[2].label.hasSuffix("cancelled"), c.series[0].points[2].label)
        XCTAssertTrue(c.series[0].points[3].label.hasSuffix("40 minutes late"), c.series[0].points[3].label)
        XCTAssertTrue(c.summary.hasPrefix("On time 2 of 4 days"), c.summary)
        XCTAssertTrue(c.summary.contains("1 cancelled"), c.summary)
        // The card's own per-day wording and the graph's point labels are the same text.
        XCTAssertEqual(HistoryCard.spokenDay(days[0]), ChartAudio.spokenDay(days[0]))
    }

    func testPassportUsesFinalValuesAndNamesTheBusiestPeriod() throws {
        let buckets = [PassportBucket(id: 1, label: "Jan", flights: 2, hours: 5.5),
                       PassportBucket(id: 2, label: "Feb", flights: 0, hours: 0),
                       PassportBucket(id: 3, label: "Mar", flights: 4, hours: 3)]
        let flights = ChartAudio.passport(buckets, hours: false, perYear: false)
        XCTAssertEqual(flights.series[0].points.map(\.y), [2, 0, 4])
        XCTAssertEqual(flights.unit, .flights)
        let hours = ChartAudio.passport(buckets, hours: true, perYear: true)
        XCTAssertEqual(hours.series[0].points.map(\.y), [5.5, 0, 3])
        XCTAssertEqual(hours.yRange, 0...5.5)
        try requireEnglish()
        XCTAssertEqual(flights.title, "Flights per month")
        XCTAssertEqual(hours.title, "Hours per year")
        XCTAssertTrue(flights.summary.contains("Mar"), flights.summary)
        XCTAssertTrue(hours.summary.contains("Jan"), hours.summary)
        XCTAssertEqual(ChartAudio.passport([], hours: false, perYear: false).summary, "No data")
    }

    func testReasonsChartCoversEveryReason() {
        let rows = TravelReason.allCases.enumerated().map { i, r in ReasonSummary(reason: r, flights: i * 2, hours: Double(i)) }
        let c = ChartAudio.reasons(rows)
        XCTAssertEqual(c.categories, TravelReason.allCases.map(\.label))
        XCTAssertEqual(c.series[0].points.map(\.y), [0, 2, 4])
        XCTAssertTrue(c.summary.contains(TravelReason.allCases[2].label), c.summary)
    }

    func testBoardHasFlightsAndLateSeriesOnTheSameHours() {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let hours = [BoardInsights.Hour(start: t0, flights: 6, late: 2, medianDelay: 9),
                     BoardInsights.Hour(start: t0.addingTimeInterval(3600), flights: 3, late: 0, medianDelay: 0),
                     BoardInsights.Hour(start: t0.addingTimeInterval(86_400), flights: 1, late: 1, medianDelay: 30)]
        // Two hours a day apart can share a clock label; the axis still needs every category once.
        let labels = ["9 AM", "10 AM", "9 AM"]
        var i = 0
        let c = ChartAudio.board(hours, headline: "3 of 10 departures running 15+ min late") { _ in defer { i += 1 }; return labels[i] }
        XCTAssertEqual(c.series.count, 2)
        XCTAssertEqual(c.series[0].points.map(\.y), [6, 3, 1])
        XCTAssertEqual(c.series[1].points.map(\.y), [2, 0, 1])
        XCTAssertEqual(Set(c.categories).count, 3)
        XCTAssertEqual(c.series[0].points.map(\.x), c.categories)
        XCTAssertEqual(c.series[1].points.map(\.x), c.categories)
        XCTAssertEqual(c.summary, "3 of 10 departures running 15+ min late")
        XCTAssertEqual(c.yRange, 0...6)
    }

    func testUniquedKeepsOrderAndCountsRepeats() {
        XCTAssertEqual(ChartAudio.uniqued(["a", "b", "a", "a"]), ["a", "b", "a (2)", "a (3)"])
        XCTAssertEqual(ChartAudio.uniqued([]), [])
    }

    func testRangeNeverCollapses() {
        XCTAssertEqual(ChartAudio.range([], unit: .flights), 0...1)
        XCTAssertEqual(ChartAudio.range([0, 0], unit: .minutes), 0...1)
        XCTAssertEqual(ChartAudio.range([3], unit: .percent), 0...100)
    }

    func testSpokenValueReadsTheSummaryThenEveryPoint() {
        let c = ChartAudio.forecast(forecast)
        let parts = c.spokenValue.components(separatedBy: ". ")
        XCTAssertEqual(parts.first, c.summary.components(separatedBy: ". ").first)
        for p in c.series[0].points { XCTAssertTrue(c.spokenValue.contains(p.label), p.label) }
        // A summary that ends in a full stop is not followed by a second one.
        let passport = ChartAudio.passport([PassportBucket(id: 1, label: "Jan", flights: 2, hours: 1)], hours: false, perYear: false)
        XCTAssertFalse(passport.spokenValue.contains(".."), passport.spokenValue)
    }

    func testSpokenUnitsUseWords() throws {
        try requireEnglish()
        XCTAssertEqual(ChartAudio.spoken(62.4, unit: .percent), "62 percent")
        XCTAssertEqual(ChartAudio.spoken(25, unit: .minutes), "25 minutes")
        XCTAssertEqual(ChartAudio.spoken(3, unit: .flights), "3 flights")
        XCTAssertEqual(ChartAudio.spoken(4.5, unit: .hours), "4.5 hours")
    }

    func testDescriptorCarriesEverySeriesAndPoint() {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let hours = (0..<4).map { BoardInsights.Hour(start: t0.addingTimeInterval(Double($0) * 3600), flights: $0 + 1, late: $0, medianDelay: 0) }
        let chart = ChartAudio.board(hours, headline: "Board") { "\(Int($0.timeIntervalSince(t0) / 3600))h" }
        let d = ChartAudioDescriptor(chart: chart).makeChartDescriptor()
        XCTAssertEqual(d.title, chart.title)
        XCTAssertEqual(d.summary, "Board")
        XCTAssertEqual(d.series.count, 2)
        XCTAssertEqual(d.series.map(\.dataPoints.count), [4, 4])
        XCTAssertNotNil(d.yAxis)
    }

    // MARK: Rotors

    func testCardRotorFollowsThePanelOrderWithOneTitlePerCard() {
        let kinds: [DetailCardKind] = [.header, .forecast, .milestones, .events]
        let entries = AccessibilityRotors.cards(kinds)
        XCTAssertEqual(entries.map(\.id), kinds.map(AccessibilityRotors.cardID))
        XCTAssertEqual(entries[1].label, String(localized: "Delay forecast"))
        // Every kind has a non-empty name, and no two cards share one.
        let titles = DetailCardKind.allCases.map(AccessibilityRotors.cardTitle)
        XCTAssertFalse(titles.contains(""))
        XCTAssertEqual(Set(titles).count, titles.count)
    }

    func testAlertRotorIsNewestFirst() {
        let t0 = Date(timeIntervalSince1970: 1_780_000_000)
        let old = FlightEvent(date: t0, kind: .gateChange, message: "Gate changed to B12", short: "Gate B12")
        let new = FlightEvent(date: t0.addingTimeInterval(600), kind: .delay, message: "Delayed 25 minutes", short: "Delayed 25 min")
        let entries = AccessibilityRotors.alerts([old, new])
        XCTAssertEqual(entries.map(\.label), ["Delayed 25 minutes", "Gate changed to B12"])
        XCTAssertEqual(entries.map(\.id), [AccessibilityRotors.alertID(new), AccessibilityRotors.alertID(old)])
    }

    func testMilestoneRotorMatchesTheCardSteps() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let f = upcoming("BA 1", departingIn: 3 * 3600, from: now)
        let items = MilestonesCard(flight: f, now: now).items
        let entries = AccessibilityRotors.milestones(items.map { (title: $0.title, time: $0.time, tz: $0.tz) })
        XCTAssertEqual(entries.count, items.count)
        XCTAssertEqual(entries.map(\.id), items.map { AccessibilityRotors.milestoneID($0.title) })
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        XCTAssertTrue(entries[0].label.hasPrefix(items[0].title + ", "))
    }

    func testDelayedRotorKeepsLateCancelledAndDivertedFlightsInOrder() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let onTime = upcoming("BA 1", departingIn: 5 * 3600, from: now)
        let late = upcoming("BA 2", departingIn: 6 * 3600, lateMinutes: 45, from: now)
        let slightlyLate = upcoming("BA 3", departingIn: 7 * 3600, lateMinutes: 10, from: now)
        var cancelled = upcoming("BA 4", departingIn: 8 * 3600, from: now)
        cancelled.phase = .cancelled
        var diverted = upcoming("BA 5", departingIn: -3 * 3600, from: now)
        diverted.phase = .diverted
        let rotor = AccessibilityRotors.delayed([onTime, late, slightlyLate, cancelled, diverted], now: now)
        XCTAssertEqual(rotor.map(\.number), ["BA 2", "BA 4", "BA 5"])
    }
}
