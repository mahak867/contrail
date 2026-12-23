import XCTest
@testable import Contrail

// A newcomer's first screens: lookup errors in plain words, a lookup that finds nothing offering the next step,
// Settings' summary rows, and the made-up flights the widget gallery shows.

final class FirstTenMinutesTests: XCTestCase {
    // MARK: Errors in plain words

    func testServerRepliesNeverShowCodesOrBodies() {
        for code in [400, 401, 403, 404, 418, 500, 502, 503] {
            let text = NetError.http(code, #"{"message":"You are not subscribed to this API."}"#).errorDescription ?? ""
            XCTAssertFalse(text.contains(String(code)), "\(code) shows its status code: \(text)")
            XCTAssertFalse(text.contains("{"), "\(code) shows the server's reply: \(text)")
            XCTAssertFalse(text.contains("subscribed"), "\(code) shows the server's reply: \(text)")
            XCTAssertFalse(text.isEmpty)
        }
    }

    func testARefusedKeyPointsToFlightData() {
        XCTAssertTrue(FriendlyError.httpMessage(401).contains("Settings > Flight data"))
        XCTAssertEqual(FriendlyError.httpMessage(401), FriendlyError.httpMessage(403))
        XCTAssertNotEqual(FriendlyError.httpMessage(503), FriendlyError.httpMessage(401))
    }

    func testConnectionProblemsAreNamed() {
        let offline = FriendlyError.message(for: URLError(.notConnectedToInternet))
        XCTAssertTrue(offline.contains("offline"))
        XCTAssertEqual(FriendlyError.message(for: URLError(.networkConnectionLost)), offline)
        XCTAssertNotEqual(FriendlyError.message(for: URLError(.timedOut)), offline)
        // The same error as a plain NSError (how some APIs hand it over) reads the same.
        let ns = NSError(domain: NSURLErrorDomain, code: URLError.Code.notConnectedToInternet.rawValue)
        XCTAssertEqual(FriendlyError.message(for: ns), offline)
    }

    func testUnknownErrorsGetTheCalmFallback() {
        struct Odd: Error {}
        XCTAssertEqual(FriendlyError.message(for: Odd()), FriendlyError.fallback)
        XCTAssertEqual(FriendlyError.message(for: URLError(.badServerResponse)), FriendlyError.fallback)
        XCTAssertEqual(FriendlyError.message(for: NetError.rateLimited), NetError.rateLimited.errorDescription)
    }

    // MARK: A lookup that finds nothing

    func testNothingFoundOffersTheDaysEitherSide() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/London")!
        let date = ISO8601DateFormatter().date(from: "2026-03-29T15:30:00Z")!   // the day the clocks go forward
        let days = LookupOutcome.nearbyDays(around: date, calendar: cal)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(cal.component(.day, from: days[0]), 28)
        XCTAssertEqual(cal.component(.day, from: days[1]), 30)
        XCTAssertTrue(days.allSatisfy { cal.startOfDay(for: $0) == $0 }, "each is the start of its day")
    }

    func testOnlyAnEmptyAnswerOffersOtherDaysAndOnlyAFailureOffersTryAgain() {
        let none = LookupOutcome.nothingFound("BA 117")
        XCTAssertTrue(none.offersOtherDays)
        XCTAssertFalse(none.isFailure)
        XCTAssertTrue(none.message.contains("BA 117"))

        let failed = LookupOutcome.failed("You're offline.")
        XCTAssertTrue(failed.isFailure)
        XCTAssertFalse(failed.offersOtherDays)
        XCTAssertEqual(failed.message, "You're offline.")

        XCTAssertFalse(LookupOutcome.invalidNumber.offersOtherDays)
        XCTAssertFalse(LookupOutcome.invalidNumber.isFailure)
    }

    // MARK: Settings' first page

    func testAlertsSummaryCountsEverySwitch() {
        var s = AppSettings()
        let total = SettingsSummary.alertSwitches.count
        XCTAssertEqual(SettingsSummary.alertCount(s).on, total, "every alert starts on")
        XCTAssertEqual(SettingsSummary.alertsValue(s, notificationsDenied: false), String(localized: "All on"))

        s.alertBaggage = false
        s.alertCheckIn = false
        XCTAssertEqual(SettingsSummary.alertCount(s).on, total - 2)
        XCTAssertTrue(SettingsSummary.alertsValue(s, notificationsDenied: false).contains(String(total - 2)))

        for path in SettingsSummary.alertSwitches { s[keyPath: path] = false }
        XCTAssertEqual(SettingsSummary.alertsValue(s, notificationsDenied: false), String(localized: "All off"))
    }

    func testAlertsSummarySaysWhenIOSBlocksThem() {
        XCTAssertEqual(SettingsSummary.alertsValue(AppSettings(), notificationsDenied: true), String(localized: "Off in iOS Settings"))
    }

    func testAlertSwitchesAreListedOnce() {
        let paths = SettingsSummary.alertSwitches
        XCTAssertEqual(Set(paths).count, paths.count)
    }

    func testFlightDataFooterNamesTheNextStep() {
        XCTAssertTrue(SettingsSummary.flightDataFooter(isDemo: false, hasKey: true, providerName: "AeroDataBox").contains("AeroDataBox"))
        XCTAssertNotEqual(SettingsSummary.flightDataFooter(isDemo: true, hasKey: true, providerName: "Demo"),
                          SettingsSummary.flightDataFooter(isDemo: true, hasKey: false, providerName: "Demo"))
        XCTAssertNotEqual(SettingsSummary.flightDataValue(isDemo: true), SettingsSummary.flightDataValue(isDemo: false))
    }

    // MARK: Widget gallery

    func testWidgetSamplesFillEveryWidget() {
        let now = ISO8601DateFormatter().date(from: "2026-06-01T10:00:00Z")!
        let today = WidgetSample.today(now: now)
        XCTAssertTrue(today.allSatisfy { $0.source == .demo && !$0.isFriend })
        XCTAssertNotNil(TodayTrip.day(today, now: now), "Today's trip has a day to show")
        XCTAssertEqual(TodayTrip.day(today, now: now)?.legs.count, 2, "with its connection")
        XCTAssertNotNil(TripOverview.trip(today, now: now), "Trip overview has a trip")
        XCTAssertEqual(today.first?.departure.gate, "B12")

        let later = WidgetSample.later(now: now)
        guard let state = TripCountdown.state(later, now: now) else { return XCTFail("Trip countdown has nothing") }
        if case .countdown(let days) = state.mode {
            XCTAssertGreaterThan(days, 1)
        } else {
            XCTFail("The countdown sample should count days")
        }

        XCTAssertNotNil(PrintSketch.newest(WidgetSample.landed(now: now), now: now), "Latest print has a print")
    }
}
