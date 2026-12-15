import XCTest
import AppIntents
import TipKit
@testable import Contrail

// MARK: - Helpers

private func airport(_ code: String, city: String, tz: String, country: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(city) airport", city: city, country: country, lat: 0, lon: 0, tz: tz)
}

private let LHR = airport("LHR", city: "London", tz: "Europe/London", country: "GB")
private let JFK = airport("JFK", city: "New York", tz: "America/New_York", country: "US")
private let CDG = airport("CDG", city: "Paris", tz: "Europe/Paris", country: "FR")
private let BOS = airport("BOS", city: "Boston", tz: "America/New_York", country: "US")
private let T0 = ISO8601DateFormatter().date(from: "2026-06-01T12:00:00Z")!

/// A flight leaving `inHours` after T0 (negative: in the past) and taking `block` hours gate to gate.
private func flight(_ number: String = "BA 117", from: AirportRef = LHR, to: AirportRef = JFK, inHours: Double,
                    block: Double = 8, friend: String? = nil, seat: String? = nil) -> Flight {
    let dep = T0.addingTimeInterval(inHours * 3600)
    var f = Flight(number: number, airlineName: "British Airways", airlineIATA: String(number.prefix(2)),
                   departure: FlightEndpoint(airport: from, scheduled: dep),
                   arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(block * 3600)))
    f.friendName = friend
    f.seat = seat
    return f
}

private func cancelled(_ f: Flight) -> Flight { var f = f; f.phase = .cancelled; return f }

// MARK: - Entity

final class FlightEntityTests: XCTestCase {

    func testEntityCarriesTheFlightsFacts() {
        var f = flight(inHours: 2, seat: "31K")
        f.departure.gate = "B32"
        f.departure.terminal = "5"
        f.departure.revised = f.departure.scheduled.addingTimeInterval(25 * 60)
        f.arrival.baggageBelt = "7"
        let e = FlightEntity(flight: f, now: T0, alerts: .important)
        XCTAssertEqual(e.id, f.id)
        XCTAssertEqual(e.number, "BA 117")
        XCTAssertEqual(e.airline, "British Airways")
        XCTAssertEqual(e.fromCode, "LHR")
        XCTAssertEqual(e.fromCity, "London")
        XCTAssertEqual(e.toCode, "JFK")
        XCTAssertEqual(e.toCity, "New York")
        XCTAssertEqual(e.departureGate, "B32")
        XCTAssertEqual(e.departureTerminal, "5")
        XCTAssertEqual(e.baggageBelt, "7")
        XCTAssertEqual(e.delayMinutes, 25)
        XCTAssertEqual(e.scheduledDeparture, f.departure.scheduled)
        XCTAssertEqual(e.departure, f.departure.best)
        XCTAssertEqual(e.arrival, f.arrival.best)
        XCTAssertEqual(e.phase, .checkIn)
        XCTAssertFalse(e.hasLanded)
        XCTAssertNil(e.landedIn)
        XCTAssertFalse(e.isFriend)
        XCTAssertNil(e.friendName)
        XCTAssertEqual(e.seat, "31K")
        XCTAssertEqual(e.alerts, .important)
        XCTAssertEqual(e.status, f.statusLine(now: T0))
        XCTAssertEqual(e.link.absoluteString, "contrail://open?id=\(f.id.uuidString)")
        XCTAssertFalse(e.departureLocalTime.isEmpty)
        XCTAssertFalse(e.arrivalLocalTime.isEmpty)
    }

    func testFriendsFlightKeepsTheSeatPrivate() {
        let f = flight(inHours: 2, friend: "Sam", seat: "12A")
        let e = FlightEntity(flight: f, now: T0)
        XCTAssertTrue(e.isFriend)
        XCTAssertEqual(e.friendName, "Sam")
        XCTAssertNil(e.seat)
        XCTAssertTrue(e.subtitle.hasPrefix("Sam · LHR → JFK"))
    }

    func testSharedTextNeverHasTheSeatOrBookingCode() {
        var f = flight(inHours: 2, seat: "31K")
        f.bookingCode = "QXZ9PL"
        let e = FlightEntity(flight: f, now: T0, sharedBy: "Ana")
        XCTAssertFalse(e.shareMessage.contains("31K"))
        XCTAssertFalse(e.shareMessage.contains("QXZ9PL"))
        XCTAssertTrue(e.shareMessage.contains("BA 117"))
        XCTAssertTrue(e.shareMessage.contains(e.shareLink.absoluteString))
        XCTAssertEqual(e.shareLink.scheme, "contrail")
        XCTAssertEqual(e.shareLink.host, "flight")
        XCTAssertTrue(e.shareLink.absoluteString.contains("by=Ana"))
    }

    func testLivePageWinsOverTheAppLink() {
        let page = URL(string: "https://contrail.example.workers.dev/s/abc#key")!
        let e = FlightEntity(flight: flight(inHours: 2), now: T0, livePage: page)
        XCTAssertEqual(e.shareLink, page)
        XCTAssertTrue(e.shareMessage.hasSuffix(page.absoluteString))
        XCTAssertTrue(e.shareMessage.contains("Follow it live: "))
    }

    @MainActor
    func testFollowLinkMatchesTheAppsShareLink() {
        let f = flight(inHours: 2)
        XCTAssertEqual(FlightEntity.followLink(for: f, sharedBy: "Ana"), AppModel.shared.shareURL(for: f, from: "Ana"))
        XCTAssertEqual(FlightEntity.followLink(for: f, sharedBy: ""), AppModel.shared.shareURL(for: f, from: ""))
    }

    func testSubtitleShowsTheGateOnlyBeforeDeparture() {
        var f = flight(inHours: 2)
        f.departure.gate = "B32"
        XCTAssertTrue(FlightEntity(flight: f, now: T0).subtitle.contains("Gate B32"))
        XCTAssertFalse(FlightEntity(flight: f, now: T0.addingTimeInterval(4 * 3600)).subtitle.contains("Gate B32"))
    }

    func testLandedFlightSaysWhereItLanded() {
        let f = flight(inHours: -9)
        let e = FlightEntity(flight: f, now: T0)
        XCTAssertEqual(e.phase, .arrived)
        XCTAssertTrue(e.hasLanded)
        XCTAssertEqual(e.landedIn, "New York")

        var diverted = flight(inHours: -9)
        diverted.phase = .diverted
        diverted.divertedTo = BOS
        diverted.arrival.runway = T0.addingTimeInterval(-3600)
        let d = FlightEntity(flight: diverted, now: T0)
        XCTAssertTrue(d.hasLanded)
        XCTAssertEqual(d.landedIn, "Boston")
    }

    func testPhaseAndAlertEnumsCoverEveryCase() {
        for p in FlightPhase.allCases {
            XCTAssertEqual(FlightPhaseAppEnum(p).flightPhase, p)
            XCTAssertNotNil(FlightPhaseAppEnum.caseDisplayRepresentations[FlightPhaseAppEnum(p)])
        }
        for l in NotificationPolicy.FlightLevel.allCases {
            XCTAssertEqual(FlightAlertsAppEnum(l).level, l)
            XCTAssertNotNil(FlightAlertsAppEnum.caseDisplayRepresentations[FlightAlertsAppEnum(l)])
        }
    }
}

// MARK: - Query

final class FlightQueryMatchingTests: XCTestCase {
    private let ba = flight(inHours: 2)
    private let af = flight("AF 22", from: CDG, to: JFK, inHours: 30)
    private let sams = flight("UA 900", from: JFK, to: BOS, inHours: 5, friend: "Sam Lee")

    func testFlightNumberInAnySpelling() {
        for q in ["ba117", "BA 117", "BA0117", "ba-117", "  BA 117  "] {
            XCTAssertTrue(IntentFlightSearch.matches(ba, query: q), q)
            XCTAssertFalse(IntentFlightSearch.matches(af, query: q), q)
        }
    }

    func testCodeshareNumberFindsTheFlight() {
        var f = ba
        f.marketingNumbers = ["AA 6155"]
        XCTAssertTrue(IntentFlightSearch.matches(f, query: "aa6155"))
    }

    func testCityAirportAirlineAndFriend() {
        XCTAssertTrue(IntentFlightSearch.matches(ba, query: "New York"))
        XCTAssertTrue(IntentFlightSearch.matches(ba, query: "new york"))
        XCTAssertTrue(IntentFlightSearch.matches(ba, query: "JFK"))
        XCTAssertTrue(IntentFlightSearch.matches(ba, query: "lhr"))
        XCTAssertTrue(IntentFlightSearch.matches(ba, query: "London"))
        XCTAssertTrue(IntentFlightSearch.matches(ba, query: "British"))
        XCTAssertTrue(IntentFlightSearch.matches(ba, query: "London to New York"))
        XCTAssertTrue(IntentFlightSearch.matches(sams, query: "Sam"))
        XCTAssertTrue(IntentFlightSearch.matches(af, query: "paris"))
        XCTAssertFalse(IntentFlightSearch.matches(ba, query: "Paris"))
        XCTAssertFalse(IntentFlightSearch.matches(ba, query: "Sam"))
        XCTAssertFalse(IntentFlightSearch.matches(ba, query: "Tokyo"))
    }

    func testAccentsAreIgnored() {
        let gru = airport("GRU", city: "São Paulo", tz: "America/Sao_Paulo", country: "BR")
        let f = flight("LA 8084", from: LHR, to: gru, inHours: 3, block: 12)
        XCTAssertTrue(IntentFlightSearch.matches(f, query: "sao paulo"))
    }

    func testSuggestedPutsYourFlightsFirst() {
        let flying = flight("BA 1", inHours: -2)                    // in the air
        let next = flight("BA 2", inHours: 3)
        let later = flight("BA 3", inHours: 40)
        let friendNext = flight("UA 4", from: JFK, to: BOS, inHours: 1, friend: "Sam")
        let landed = flight("BA 5", inHours: -10)                   // landed 2 h ago
        let old = flight("BA 6", inHours: -24 * 10)                 // ten days ago
        let order = IntentFlightSearch.suggested([old, landed, friendNext, later, next, flying], now: T0).map(\.number)
        XCTAssertEqual(order, ["BA 1", "BA 2", "BA 3", "UA 4", "BA 5"])
        let all = IntentFlightSearch.all([old, landed, friendNext, later, next, flying], now: T0).map(\.number)
        XCTAssertEqual(all.last, "BA 6")
        XCTAssertEqual(all.count, 6)
    }

    func testMatchingKeepsTheSuggestedOrder() {
        let tomorrow = flight("BA 117", inHours: 26)
        let lastWeek = flight("BA 117", inHours: -24 * 7)
        let hits = IntentFlightSearch.matching("BA 117", in: [lastWeek, af, tomorrow, ba], now: T0)
        XCTAssertEqual(hits.map(\.id), [ba.id, tomorrow.id, lastWeek.id])
    }
}

// MARK: - Landing

final class FlightLandingTests: XCTestCase {

    func testRecentlyLandedWindow() {
        let landed = flight(inHours: -10)   // gate arrival 2 h before T0
        XCTAssertEqual(FlightLanding.recentlyLanded([landed], now: T0, withinHours: 3)?.id, landed.id)
        XCTAssertNil(FlightLanding.recentlyLanded([landed], now: T0, withinHours: 1))
    }

    func testRecentlyLandedPicksTheNewestAndSkipsFlightsInTheAir() {
        let earlier = flight("BA 1", inHours: -11)
        let newer = flight("BA 2", inHours: -9)
        let flying = flight("BA 3", inHours: -1)
        XCTAssertEqual(FlightLanding.recentlyLanded([earlier, flying, newer], now: T0, withinHours: 6)?.number, "BA 2")
        XCTAssertNil(FlightLanding.recentlyLanded([flying], now: T0, withinHours: 6))
    }

    func testFriendsCountOnlyWhenAskedFor() {
        let friends = flight(inHours: -9, friend: "Sam")
        XCTAssertNil(FlightLanding.recentlyLanded([friends], now: T0, withinHours: 3))
        XCTAssertEqual(FlightLanding.recentlyLanded([friends], now: T0, withinHours: 3, includeFriends: true)?.id, friends.id)
    }

    func testCancelledNeverLands() {
        XCTAssertNil(FlightLanding.landedAt(cancelled(flight(inHours: -10)), now: T0))
    }

    func testDivertedCountsOnceItHasALandingTime() {
        var f = flight(inHours: -6)
        f.phase = .diverted
        f.divertedTo = BOS
        XCTAssertNil(FlightLanding.landedAt(f, now: T0))
        f.arrival.runway = T0.addingTimeInterval(-1800)
        XCTAssertEqual(FlightLanding.landedAt(f, now: T0), T0.addingTimeInterval(-1800))
    }

    func testUpcomingLeavesOutLandedCancelledAndFriends() {
        let flying = flight("BA 1", inHours: -2)
        let next = flight("BA 2", inHours: 3)
        let later = flight("BA 3", inHours: 30)
        let gone = cancelled(flight("BA 4", inHours: 5))
        let landed = flight("BA 5", inHours: -10)
        let friend = flight("UA 6", inHours: 1, friend: "Sam")
        let all = [later, gone, landed, friend, next, flying]
        XCTAssertEqual(FlightLanding.upcoming(all, now: T0).map(\.number), ["BA 1", "BA 2", "BA 3"])
        XCTAssertEqual(FlightLanding.upcoming(all, now: T0, includeFriends: true).map(\.number), ["BA 1", "UA 6", "BA 2", "BA 3"])
        XCTAssertEqual(FlightLanding.upcoming(all, now: T0, limit: 1).map(\.number), ["BA 1"])
    }
}

// MARK: - What Siri says

final class FlightIntentAnswerTests: XCTestCase {

    func testHasLandedYes() {
        let f = flight(inHours: -10)
        let a = LandingAnswer.answer(flights: [f], now: T0)
        XCTAssertTrue(a.landed)
        XCTAssertEqual(a.flightID, f.id)
        XCTAssertTrue(a.line.hasPrefix("Yes. BA 117 landed in New York"), a.line)
        XCTAssertTrue(a.line.contains("It got in on time."), a.line)
    }

    func testHasLandedNotYetInTheAir() {
        let a = LandingAnswer.answer(flights: [flight(inHours: -2)], now: T0)
        XCTAssertFalse(a.landed)
        XCTAssertTrue(a.line.hasPrefix("Not yet. BA 117 is on its way to New York and should land in "), a.line)
    }

    func testHasLandedNotYetBeforeDeparture() {
        let a = LandingAnswer.answer(flights: [flight(inHours: 3)], now: T0)
        XCTAssertFalse(a.landed)
        XCTAssertTrue(a.line.hasPrefix("Not yet. BA 117 hasn't left London. It's due in New York at "), a.line)
    }

    func testHasLandedPrefersYourFlightThenAFriends() {
        let mine = flight("BA 1", inHours: -2)
        let sams = flight("UA 2", from: JFK, to: BOS, inHours: -1, block: 1.5, friend: "Sam")
        XCTAssertEqual(LandingAnswer.pick([sams, mine], now: T0)?.id, mine.id)
        XCTAssertEqual(LandingAnswer.pick([sams, flight("BA 3", inHours: 30)], now: T0)?.id, sams.id)
        XCTAssertTrue(LandingAnswer.answer(flights: [sams], now: T0).line.contains("Sam's flight UA 2"))
    }

    func testHasLandedForAChosenCancelledFlight() {
        let f = cancelled(flight(inHours: 2))
        let a = LandingAnswer.answer(flights: [f], now: T0, chosen: f.id)
        XCTAssertFalse(a.landed)
        XCTAssertEqual(a.line, "BA 117 is cancelled.")
    }

    func testHasLandedWithNothingToTalkAbout() {
        let a = LandingAnswer.answer(flights: [flight(inHours: -24 * 5)], now: T0)
        XCTAssertFalse(a.landed)
        XCTAssertNil(a.flightID)
        XCTAssertEqual(a.line, "You have no flights in the air or on the way in Contrail.")
    }

    func testUpcomingLines() {
        XCTAssertEqual(FlightAnswers.upcomingLine([], now: T0), "You have no upcoming flights in Contrail.")
        let one = FlightAnswers.upcomingLine([flight(inHours: 3)], now: T0)
        XCTAssertTrue(one.hasPrefix("Your next flight is BA 117 to New York, leaving LHR "), one)
        let two = FlightAnswers.upcomingLine([flight(inHours: -1), flight("AF 22", from: CDG, inHours: 30)], now: T0)
        XCTAssertEqual(two, "You have 2 upcoming flights. The next is BA 117 to New York, in the air now.")
    }

    func testRecentlyLandedLines() {
        XCTAssertEqual(FlightAnswers.recentlyLandedLine(nil, hours: 3, now: T0), "None of your flights landed in the last 3 hours.")
        let line = FlightAnswers.recentlyLandedLine(flight(inHours: -10), hours: 3, now: T0)
        XCTAssertTrue(line.hasPrefix("BA 117 landed in New York "), line)
        XCTAssertTrue(line.hasSuffix(" ago."), line)
    }

    func testAlertLines() {
        XCTAssertEqual(FlightAnswers.alertsLine(.muted, number: "BA 117"),
                       "Alerts for BA 117 are muted. Contrail will still tell you if it's cancelled or diverted.")
        XCTAssertEqual(FlightAnswers.alertsLine(.important, number: "BA 117"), "BA 117 will only alert you about urgent changes.")
        XCTAssertEqual(FlightAnswers.alertsLine(.everything, number: "BA 117"), "All alerts are back on for BA 117.")
    }

    func testAlertTargetIsTheChosenOrYourNextFlight() {
        let next = flight("BA 1", inHours: 3)
        let later = flight("BA 2", inHours: 30)
        let friend = flight("UA 3", inHours: 1, friend: "Sam")
        XCTAssertEqual(FlightAnswers.alertTarget(flights: [later, friend, next], now: T0, chosen: nil)?.id, next.id)
        XCTAssertEqual(FlightAnswers.alertTarget(flights: [later, friend, next], now: T0, chosen: friend.id)?.id, friend.id)
        XCTAssertNil(FlightAnswers.alertTarget(flights: [], now: T0, chosen: nil))
    }

    func testTrackedLineSaysWhenItsADemoFlight() {
        let f = flight(inHours: 26)
        XCTAssertTrue(FlightAnswers.trackedLine(f, demo: false).hasPrefix("Now tracking BA 117 from London to New York, leaving "))
        XCTAssertFalse(FlightAnswers.trackedLine(f, demo: false).contains("demo"))
        XCTAssertTrue(FlightAnswers.trackedLine(f, demo: true).hasSuffix("Contrail is in demo mode, so this is a simulated flight."))
    }
}

// MARK: - Track a flight

final class TrackFlightRequestTests: XCTestCase {
    private let airports: (String) -> AirportRef? = { ["LHR": LHR, "JFK": JFK, "CDG": CDG][$0] }
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func make(_ number: String, date: Date? = nil, from: String? = nil) -> Result<TrackFlightRequest, TrackFlightRequest.Problem> {
        TrackFlightRequest.make(number: number, date: date, from: from, now: T0, calendar: utc, airport: airports)
    }

    func testNumbersAreNormalised() throws {
        XCTAssertEqual(try make("ba117").get().number, "BA 117")
        XCTAssertEqual(try make("  BA 0117 ").get().number, "BA 117")
        XCTAssertEqual(try make("6E2134").get().number, "6E 2134")
    }

    func testBadNumbersAreRefused() {
        for bad in ["", "hello", "117", "BA", "ABCDEFGHIJKLM 1"] {
            XCTAssertEqual(make(bad), .failure(.badNumber), bad)
        }
    }

    func testNoDateMeansTodayThenTomorrow() throws {
        let r = try make("BA 117").get()
        XCTAssertFalse(r.dateGiven)
        XCTAssertEqual(r.days.map(\.day), [1, 2])
        XCTAssertEqual(r.days.first?.month, 6)
    }

    func testDateWithinAYear() throws {
        let r = try make("BA 117", date: T0.addingTimeInterval(10 * 86_400)).get()
        XCTAssertTrue(r.dateGiven)
        XCTAssertEqual(r.days.map(\.day), [11])
        XCTAssertEqual(make("BA 117", date: T0.addingTimeInterval(400 * 86_400)), .failure(.tooFarAhead))
        XCTAssertEqual(make("BA 117", date: T0.addingTimeInterval(-400 * 86_400)), .failure(.tooFarBack))
    }

    func testOriginAirport() throws {
        XCTAssertEqual(try make("BA 117", from: "lhr").get().origin?.code, "LHR")
        XCTAssertNil(try make("BA 117", from: "  ").get().origin)
        XCTAssertEqual(make("BA 117", from: "XXX"), .failure(.badAirport))
        XCTAssertEqual(make("BA 117", from: "L"), .failure(.badAirport))
    }

    func testExistingFlightIsFound() throws {
        let saved = flight(inHours: 2)
        let r = try make("ba 117").get()
        XCTAssertEqual(r.existing(in: [saved], now: T0)?.id, saved.id)
        XCTAssertNil(r.existing(in: [flight(inHours: 2, friend: "Sam")], now: T0))
        XCTAssertNil(r.existing(in: [flight("BA 118", inHours: 2)], now: T0))
        XCTAssertNil(try make("BA 117", from: "CDG").get().existing(in: [saved], now: T0))
        // Without a date, one that has already landed doesn't count.
        XCTAssertNil(r.existing(in: [flight(inHours: -10)], now: T0))
    }

    func testPickLeg() throws {
        let first = flight(inHours: 2)
        let second = flight(from: JFK, to: BOS, inHours: 11, block: 1.5)
        XCTAssertEqual(try make("BA 117").get().pickLeg([first]), .one(first))
        XCTAssertEqual(try make("BA 117", from: "JFK").get().pickLeg([first, second]), .one(second))
        guard case .ask(let line) = try make("BA 117").get().pickLeg([first, second]) else { return XCTFail("should ask") }
        XCTAssertEqual(line, "BA 117 flies more than one leg that day: LHR → JFK, JFK → BOS. Which airport are you leaving from?")
        guard case .ask(let other) = try make("BA 117", from: "CDG").get().pickLeg([first, second]) else { return XCTFail("should ask") }
        XCTAssertTrue(other.hasPrefix("BA 117 doesn't leave from CDG that day."))
    }

    func testProblemsHaveWords() {
        for p in [TrackFlightRequest.Problem.badNumber, .badAirport, .tooFarBack, .tooFarAhead] {
            XCTAssertFalse(p.message.isEmpty)
        }
        XCTAssertEqual(try make("BA 117").get().notFoundLine(now: T0), "I couldn't find BA 117 today or tomorrow. Add the date from your ticket.")
    }
}

// MARK: - Shortcuts surface

final class ShortcutsSurfaceTests: XCTestCase {

    func testAtMostTenAppShortcuts() {
        XCTAssertLessThanOrEqual(ContrailShortcuts.appShortcuts.count, 10)
        XCTAssertEqual(ContrailShortcuts.appShortcuts.count, 10)
    }

    func testRecipesNameRealActions() {
        let titles: Set<String> = [
            GetRecentlyLandedFlightIntent.title.key, GetUpcomingFlightsIntent.title.key, NextGateIntent.title.key,
            MuteFlightAlertsIntent.title.key, ImportFlightsFromTextIntent.title.key
        ]
        XCTAssertEqual(Set(ShortcutRecipe.all.map(\.id)).count, ShortcutRecipe.all.count)
        for r in ShortcutRecipe.all {
            XCTAssertFalse(r.steps.isEmpty, r.id)
            XCTAssertFalse(r.actions.isEmpty, r.id)
            for a in r.actions { XCTAssertTrue(titles.contains(a), "\(r.id) names \(a)") }
        }
        XCTAssertEqual(ShortcutRecipe.textWhenLanded.trigger, "When Airplane Mode is turned off")
        XCTAssertEqual(ShortcutRecipe.shortcutsAppURL.scheme, "shortcuts")
    }

    func testTipOpensTheRecipes() {
        XCTAssertEqual(SiriShortcutsTip().actions.map(\.id), [SiriShortcutsTip.recipesAction])
    }

    @MainActor
    func testQueryReadsTheAppsFlights() async throws {
        let saved = AppModel.shared.flights
        defer { AppModel.shared.flights = saved }
        let f = flight("ZZ 4321", inHours: 3)
        AppModel.shared.flights = [f]
        let byID = try await FlightQuery().entities(for: [f.id])
        XCTAssertEqual(byID.map(\.id), [f.id])
        let byText = try await FlightQuery().entities(matching: "zz4321")
        XCTAssertEqual(byText.map(\.number), ["ZZ 4321"])
        let all = try await FlightQuery().allEntities()
        XCTAssertEqual(all.count, 1)
    }
}
