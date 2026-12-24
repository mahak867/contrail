import XCTest
@testable import Contrail

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86400

private func ms(_ d: Date) -> Double { d.timeIntervalSince1970 * 1000 }

private func premium(offlineFor: TimeInterval? = 3 * day, features: [String] = PlanFeature.allCases.map(\.rawValue)) -> PlanAnswer {
    PlanAnswer(enabled: true, plan: "premium", features: features, state: .active, source: .apple, period: .yearly,
               expiresAt: ms(t0.addingTimeInterval(200 * day)), renews: true, offlineUntil: offlineFor.map { ms(t0.addingTimeInterval($0)) })
}

private func kept(_ answer: PlanAnswer) -> PlanEntitlement? {
    PlanEntitlement(server: "https://contrail.example", answer: answer, receivedAt: t0)
}

private func airport(_ code: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "", lat: 0, lon: 0, tz: "UTC")
}

private func flight(_ number: String = "UA 1", leaving dep: Date = t0) -> Flight {
    Flight(number: number, airlineName: "Test", airlineIATA: "UA",
           departure: FlightEndpoint(airport: airport("SFO"), scheduled: dep),
           arrival: FlightEndpoint(airport: airport("JFK"), scheduled: dep.addingTimeInterval(6 * 3600)))
}

final class PlanEntitlementTests: XCTestCase {
    // MARK: The contract's ids

    func testFeatureAndProductIDsMatchTheContract() {
        XCTAssertEqual(PlanFeature.allCases.map(\.rawValue),
                       ["early_warnings", "plane_history", "full_replays", "detailed_stats", "feed_extras"])
        XCTAssertEqual(PlanPeriod.appleProductIDs, ["contrail.premium.monthly", "contrail.premium.yearly"])
        XCTAssertEqual(PlanPeriod(appleProductID: "contrail.premium.yearly"), .yearly)
        XCTAssertNil(PlanPeriod(appleProductID: "something.else"))
    }

    // MARK: Reading the answer

    func testDecodesTheContractsExample() throws {
        let json = """
        {"enabled":true,"plan":"premium","features":["early_warnings","plane_history","full_replays","detailed_stats","feed_extras"],
        "state":"active","source":"razorpay","period":"yearly","expiresAt":1829600000000,"renews":true,"offlineUntil":1798700000000,
        "badge":true,"test":false}
        """
        let a = try JSONDecoder().decode(PlanAnswer.self, from: Data(json.utf8))
        XCTAssertTrue(a.enabled && a.isPremium && a.renews && a.badge)
        XCTAssertFalse(a.test)
        XCTAssertEqual(a.state, .active)
        XCTAssertEqual(a.source, .razorpay)
        XCTAssertEqual(a.period, .yearly)
        XCTAssertEqual(a.expires, Date(timeIntervalSince1970: 1_829_600_000))
    }

    func testOnlyEnabledHasToBeThere() throws {
        let a = try JSONDecoder().decode(PlanAnswer.self, from: Data(#"{"enabled":true,"source":null,"period":null}"#.utf8))
        XCTAssertEqual(a, PlanAnswer(enabled: true))
        XCTAssertFalse(a.isPremium)
        XCTAssertThrowsError(try JSONDecoder().decode(PlanAnswer.self, from: Data(#"{"plan":"premium"}"#.utf8)))
    }

    func testValuesFromANewerServerDoNotLoseTheAnswer() throws {
        let json = #"{"enabled":true,"plan":"premium","features":["early_warnings","teleport"],"state":"dreaming","source":"barter","period":"weekly"}"#
        let a = try JSONDecoder().decode(PlanAnswer.self, from: Data(json.utf8))
        XCTAssertEqual(a.state, .unknown)
        XCTAssertEqual(a.source, .unknown)
        XCTAssertNil(a.period)
        // An unknown id is ignored, a missing one is locked.
        XCTAssertEqual(kept(a).access(.earlyWarnings, at: t0), .unlocked)
        XCTAssertEqual(kept(a).access(.fullReplays, at: t0), .locked)
    }

    func testTheKeptAnswerSurvivesStorage() throws {
        let e = try XCTUnwrap(kept(premium()))
        XCTAssertEqual(try JSONDecoder().decode(PlanEntitlement.self, from: JSONEncoder().encode(e)), e)
    }

    // MARK: What is open

    func testWithoutAnAnswerEverythingIsOpenAndPlansAreOff() {
        let none: PlanEntitlement? = nil
        XCTAssertFalse(none.plansOn)
        for f in PlanFeature.allCases { XCTAssertEqual(none.access(f, at: t0), .open) }
    }

    func testPlansSwitchedOffStayOpenEvenOnceTheAnswerIsOld() {
        let off = kept(PlanAnswer(enabled: false, offlineUntil: ms(t0)))
        XCTAssertFalse(off.plansOn)
        for f in PlanFeature.allCases { XCTAssertEqual(off.access(f, at: t0.addingTimeInterval(90 * day)), .open) }
    }

    func testTheFreePlanLocksAllFive() {
        let free = kept(PlanAnswer(enabled: true))
        XCTAssertTrue(free.plansOn)
        for f in PlanFeature.allCases { XCTAssertTrue(free.access(f, at: t0).isLocked, f.rawValue) }
    }

    func testThePlansNameUnlocksNothingWithoutTheFeatureIDs() {
        XCTAssertEqual(kept(premium(features: [])).access(.earlyWarnings, at: t0), .locked)
    }

    // MARK: Offline

    func testOfflineTheAnswerCountsUntilOfflineUntilThenThePlanIsFree() {
        let e = kept(premium(offlineFor: 3 * day))
        XCTAssertEqual(e.access(.detailedStats, at: t0.addingTimeInterval(3 * day - 1)), .unlocked)
        XCTAssertEqual(e.access(.detailedStats, at: t0.addingTimeInterval(3 * day)), .locked)
        XCTAssertEqual(e.current(at: t0.addingTimeInterval(3 * day))?.isPremium, false)
        XCTAssertTrue(e.plansOn)
    }

    func testNoAnswerCountsLongerThanSevenDays() {
        for answer in [premium(offlineFor: 60 * day), premium(offlineFor: nil)] {
            XCTAssertEqual(kept(answer).access(.planeHistory, at: t0.addingTimeInterval(7 * day - 1)), .unlocked)
            XCTAssertEqual(kept(answer).access(.planeHistory, at: t0.addingTimeInterval(7 * day)), .locked)
        }
    }

    func testAnAnswerFromTheFutureHasRunOut() {
        let e = kept(premium(offlineFor: nil))
        // A clock corrected by a little is fine; one set back by days hides how old the answer is.
        XCTAssertEqual(e.access(.planeHistory, at: t0.addingTimeInterval(-4 * 60)), .unlocked)
        XCTAssertEqual(e.access(.planeHistory, at: t0.addingTimeInterval(-6 * 60)), .locked)
        XCTAssertEqual(e.current(at: t0.addingTimeInterval(-3 * day))?.isPremium, false)
    }

    func testAFreshAnswerCountsOnADeviceWhoseClockIsDaysFast() {
        // The server's now is t0, the device says ten days later.
        let device = t0.addingTimeInterval(10 * day)
        let answer = premium(offlineFor: 7 * day)
        let unaware: PlanEntitlement? = PlanEntitlement(server: "s", answer: answer, receivedAt: device)
        XCTAssertEqual(unaware.access(.planeHistory, at: device), .locked)
        let aware: PlanEntitlement? = PlanEntitlement(server: "s", answer: answer.onDeviceClock(serverTime: t0, now: device), receivedAt: device)
        XCTAssertEqual(aware.access(.planeHistory, at: device), .unlocked)
        XCTAssertEqual(aware.access(.planeHistory, at: device.addingTimeInterval(7 * day - 1)), .unlocked)
        XCTAssertEqual(aware.access(.planeHistory, at: device.addingTimeInterval(7 * day)), .locked)
        // Days slow gives no extra time either, and the date shown stays the server's.
        let slow = answer.onDeviceClock(serverTime: t0, now: t0.addingTimeInterval(-10 * day))
        XCTAssertEqual(slow.offlineUntil, ms(t0.addingTimeInterval(-3 * day)))
        XCTAssertEqual(slow.expiresAt, answer.expiresAt)
        XCTAssertEqual(answer.onDeviceClock(serverTime: nil, now: device), answer)
    }

    // MARK: The server's address

    func testTheBuiltInAddressWinsOverTheOneTypedForSync() {
        let typed = URL(string: "https://mine.example")!
        let unusable: [Any?] = [nil, "", "  ", "$(CONTRAIL_PLAN_SERVER)", "https:", 7]
        for value in unusable { XCTAssertNil(PlanServerAddress.builtIn(value)) }
        // As Config/Base.xcconfig says to write it.
        let builtIn = PlanServerAddress.builtIn("contrail.example.workers.dev")
        XCTAssertEqual(builtIn?.absoluteString, "https://contrail.example.workers.dev")
        XCTAssertEqual(PlanServerAddress.inUse(builtIn: builtIn, typed: typed), builtIn)
        XCTAssertEqual(PlanServerAddress.inUse(builtIn: nil, typed: typed), typed)
        XCTAssertNil(PlanServerAddress.inUse(builtIn: nil, typed: nil))
    }

    func testAsksAgainAfterAnHourOrWithoutAnAnswer() {
        XCTAssertTrue(PlanRefresh.isDue(last: nil, now: t0))
        XCTAssertFalse(PlanRefresh.isDue(last: t0, now: t0.addingTimeInterval(3599)))
        XCTAssertTrue(PlanRefresh.isDue(last: t0, now: t0.addingTimeInterval(3600)))
        // The clock went back.
        XCTAssertTrue(PlanRefresh.isDue(last: t0, now: t0.addingTimeInterval(-60)))
    }

    // MARK: Gates

    func testOnlyEarlyWarningsAreHeldBack() {
        func event(_ kind: FlightEvent.Kind) -> FlightEvent { FlightEvent(date: t0, kind: kind, message: "") }
        var forecast = event(.delay)
        forecast.isForecast = true
        let announced: [FlightEvent.Kind] = [.delay, .earlier, .gateChange, .terminalChange, .boarding, .cancelled, .diverted,
                                             .aircraftChange, .tailAssigned, .baggageBelt, .checkInOpen, .departed, .takeoff,
                                             .landed, .arrived, .scheduleChange, .airportDisruption]
        let all = announced.map(event) + [event(.inboundLate), event(.arrivalPattern), forecast]
        XCTAssertEqual(PlanGate.alerts(all, earlyWarnings: true), all)
        XCTAssertEqual(PlanGate.alerts(all, earlyWarnings: false).map(\.kind), announced)
    }

    func testTheForecastEventIsMarkedAndTheAirlinesDelayIsNot() {
        var before = flight(leaving: t0.addingTimeInterval(5 * 3600))
        before.lastUpdated = t0
        var expected = before
        expected.forecast = DelayForecast(expectedMinutes: 40, buckets: [0.2, 0.2, 0.3, 0.2, 0.1], reasons: [], confidence: .high, computedAt: t0)
        let ours = FlightReconciler.diff(old: before, new: expected, now: t0).filter { $0.kind == .delay }
        XCTAssertEqual(ours.map(\.isForecast), [true])

        var late = before
        late.departure.revised = before.departure.scheduled.addingTimeInterval(45 * 60)
        let theirs = FlightReconciler.diff(old: before, new: late, now: t0).filter { $0.kind == .delay }
        XCTAssertEqual(theirs.count, 1)
        XCTAssertNil(theirs.first?.isForecast)
    }

    func testALockedFlightLosesOnlyOurForecast() {
        var f = flight()
        f.forecast = DelayForecast(expectedMinutes: 40, buckets: [0.2, 0.2, 0.3, 0.2, 0.1], reasons: ["Rain"], confidence: .low, computedAt: t0)
        f.events = [FlightEvent(date: t0, kind: .delay, message: "Departure moved 20 min later"),
                    FlightEvent(date: t0, kind: .delay, message: "Likely delay", isForecast: true)]
        XCTAssertEqual(PlanGate.visible(f, earlyWarnings: true), f)
        let shown = PlanGate.visible(f, earlyWarnings: false)
        XCTAssertNil(shown.forecast)
        XCTAssertEqual(shown.events.map(\.message), ["Departure moved 20 min later"])
        XCTAssertEqual(shown.departure, f.departure)
        // Siri then says what the airline shows, and nothing of ours.
        XCTAssertFalse(IsMyFlightDelayedIntent.answer(flights: [shown], now: t0.addingTimeInterval(-7200)).contains("forecast"))
    }

    func testAnEventSavedByAnOlderVersionStillLoads() throws {
        let json = #"{"id":"7F0C0E5A-9A55-4C0E-9B63-0A0B0C0D0E0F","date":0,"kind":"delay","message":"x"}"#
        XCTAssertNil(try JSONDecoder().decode(FlightEvent.self, from: Data(json.utf8)).isForecast)
    }

    func testTheMostRecentRecordingIsFree() {
        let list = [flight("UA 3"), flight("UA 2"), flight("UA 1")]
        XCTAssertTrue(PlanGate.canReplay(list[0].id, newestFirst: list, fullReplays: false))
        XCTAssertFalse(PlanGate.canReplay(list[1].id, newestFirst: list, fullReplays: false))
        XCTAssertTrue(PlanGate.canReplay(list[2].id, newestFirst: list, fullReplays: true))
        XCTAssertFalse(PlanGate.canReplay(UUID(), newestFirst: list, fullReplays: false))
        XCTAssertFalse(PlanGate.canReplay(UUID(), newestFirst: [], fullReplays: false))
    }

    // MARK: Prices

    func testThePricePerMonthIsNeverRoundedDown() {
        XCTAssertEqual(PlanPricing.perMonth(yearly: 999, fractionDigits: 2), Decimal(string: "83.25"))
        XCTAssertEqual(PlanPricing.perMonth(yearly: Decimal(string: "19.99")!, fractionDigits: 2), Decimal(string: "1.67"))
        XCTAssertEqual(PlanPricing.perMonth(yearly: 1000, fractionDigits: 0), 84)
    }

    func testTheSavingComesFromBothPrices() {
        XCTAssertEqual(PlanPricing.savingPercent(monthly: 149, yearly: 999), 44)
        XCTAssertNil(PlanPricing.savingPercent(monthly: 100, yearly: 1200))
        XCTAssertNil(PlanPricing.savingPercent(monthly: 100, yearly: 1300))
        XCTAssertNil(PlanPricing.savingPercent(monthly: 0, yearly: 999))
        XCTAssertNil(PlanPricing.savingPercent(monthly: 1000, yearly: 11_999))
    }

    func testTheSavingNeedsBothPlansInOneCurrency() {
        func product(_ period: PlanPeriod, _ price: Decimal, _ code: String) -> PlanProduct {
            PlanProduct(period: period, displayPrice: "\(price)", price: price,
                        priceFormat: Decimal.FormatStyle.Currency(code: code, locale: Locale(identifier: "en_US")))
        }
        XCTAssertEqual(PlanProduct.saving(in: [product(.monthly, 149, "INR"), product(.yearly, 999, "INR")]), 44)
        XCTAssertNil(PlanProduct.saving(in: [product(.monthly, 149, "INR"), product(.yearly, 999, "USD")]))
        XCTAssertNil(PlanProduct.saving(in: [product(.yearly, 999, "INR")]))
        XCTAssertNil(product(.monthly, 149, "INR").perMonth)
        XCTAssertEqual(product(.yearly, 24, "USD").perMonth, "$2.00")
    }

    func testCurrencyDecimals() {
        XCTAssertEqual(PlanPricing.fractionDigits(currencyCode: "INR"), 2)
        XCTAssertEqual(PlanPricing.fractionDigits(currencyCode: "JPY"), 0)
    }

    // MARK: Words

    func testTheStatusLineFollowsTheState() {
        func status(_ change: (inout PlanAnswer) -> Void) -> String {
            var a = premium()
            a.expiresAt = 1_829_600_000_000
            change(&a)
            return PlanCopy.status(a, locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)
        }
        XCTAssertEqual(status { _ in }, "Renews on 23 December 2027.")
        XCTAssertEqual(status { $0.renews = false }, "Ends on 23 December 2027.")
        XCTAssertEqual(status { $0.state = .cancelled }, "Premium won't renew. You have it until 23 December 2027.")
        XCTAssertEqual(status { $0.plan = "free"; $0.state = .expired }, "Your Premium plan ended on 23 December 2027.")
        XCTAssertEqual(status { $0.plan = "free"; $0.state = .none }, "You're on the free plan.")
        // The kept answer ran out offline: say so instead of promising a renewal.
        XCTAssertTrue(status { $0.plan = "free" }.hasPrefix("Contrail couldn't check your plan lately."))
    }

    func testAPlanOnHoldIsLockedAndSaysWhatToDo() throws {
        let a = try JSONDecoder().decode(PlanAnswer.self, from: Data(#"{"enabled":true,"plan":"free","features":[],"state":"on_hold","source":"google"}"#.utf8))
        XCTAssertEqual(a.state, .onHold)
        XCTAssertTrue(kept(a).access(.earlyWarnings, at: t0).isLocked)
        XCTAssertTrue(PlanCopy.status(a).hasPrefix("The renewal payment didn't go through"))
        XCTAssertEqual(PlanCopy.settingsValue(a), "Payment problem")
        // The store may still collect it, so deleting the account warns.
        XCTAssertNotNil(PlanCopy.accountDeletionWarning(a))
    }

    func testOtherPhoneStoresAreNotNamed() {
        XCTAssertNil(PlanCopy.boughtIn(.google))
        XCTAssertEqual(PlanCopy.managedElsewhere(.google), PlanCopy.managedElsewhere(.unknown))
    }

    func testAPlanBoughtElsewhereIsManagedInWordsOnly() throws {
        XCTAssertNil(PlanCopy.managedElsewhere(.apple))
        for source in [PlanSource.google, .stripe, .razorpay, .unknown] {
            let text = try XCTUnwrap(PlanCopy.managedElsewhere(source))
            XCTAssertFalse(text.contains("http") || text.contains("www"), text)
        }
    }

    func testDeletingTheAccountWarnsOnlyAboutStoreSubscriptions() {
        XCTAssertNil(PlanCopy.accountDeletionWarning(nil))
        XCTAssertNil(PlanCopy.accountDeletionWarning(PlanAnswer(enabled: true)))
        XCTAssertNotNil(PlanCopy.accountDeletionWarning(premium()))
        var web = premium()
        web.source = .stripe
        XCTAssertNil(PlanCopy.accountDeletionWarning(web))
        // One that has ended, or was cancelled, doesn't renew.
        for state in [PlanState.cancelled, .expired, .refunded] {
            var over = premium()
            over.state = state
            over.renews = false
            XCTAssertNil(PlanCopy.accountDeletionWarning(over), state.rawValue)
        }
    }

    // MARK: The feed's mark

    func testThePremiumMarkIsOptionalOnAuthors() throws {
        let marked = try JSONDecoder().decode(FeedAuthor.self, from: Data(#"{"id":"a","displayName":"Ana","premium":true}"#.utf8))
        XCTAssertEqual(marked.premium, true)
        let plain = try JSONDecoder().decode(FeedAuthor.self, from: Data(#"{"id":"a","displayName":"Ana"}"#.utf8))
        XCTAssertNil(plain.premium)
    }
}
