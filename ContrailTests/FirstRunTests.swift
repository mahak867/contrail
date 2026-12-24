import XCTest
@testable import Contrail

// When the welcome, What's new and the alerts ask appear, and how the demo trip is added and removed.

private func airport(_ code: String, tz: String = "UTC") -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "", lat: 0, lon: 0, tz: tz)
}

private let t0 = ISO8601DateFormatter().date(from: "2026-06-01T10:00:00Z")!

private func flight(_ number: String = "BA 117", from: String = "LHR", hours: Double = 2, friend: String? = nil) -> Flight {
    let dep = t0.addingTimeInterval(hours * 3600)
    var f = Flight(number: number, airlineName: "Test", airlineIATA: String(number.prefix(2)),
                   departure: FlightEndpoint(airport: airport(from), scheduled: dep),
                   arrival: FlightEndpoint(airport: airport("JFK"), scheduled: dep.addingTimeInterval(8 * 3600)))
    f.friendName = friend
    return f
}

final class FirstRunTests: XCTestCase {
    // MARK: Launch sheet

    func testNewPersonSeesTheWelcome() {
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: false, hasOwnFlights: false, whatsNewSeen: 0), .welcome)
    }

    func testWelcomeIsShownOnlyOnce() {
        // Finishing the welcome also marks this version's What's new as seen.
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: false, whatsNewSeen: FirstRun.whatsNewVersion), .none)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: FirstRun.whatsNewVersion), .none)
    }

    func testReturningPersonSeesWhatsNewOncePerVersion() {
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: 0), .whatsNew)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: 1, current: 2), .whatsNew)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: 2, current: 2), .none)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: 3, current: 2), .none)
    }

    func testSomeoneWithFlightsIsNotWelcomedAgain() {
        // Used the app before the welcome existed: What's new instead.
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: false, hasOwnFlights: true, whatsNewSeen: 0), .whatsNew)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: false, hasOwnFlights: true, whatsNewSeen: FirstRun.whatsNewVersion), .none)
    }

    func testScreenshotRunsShowOnlyWhatTheyAskFor() {
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: false, hasOwnFlights: false, whatsNewSeen: 0, screenshot: true), .none)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: 0, screenshot: true), .none)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: 9, screenshot: true, forced: .welcome), .welcome)
        XCTAssertEqual(FirstRun.launchSheet(welcomeDone: true, hasOwnFlights: true, whatsNewSeen: 9, screenshot: true, forced: .whatsNew), .whatsNew)
    }

    // MARK: Alerts ask

    func testAlertsAreAskedOnlyWithAFlightToAlertAbout() {
        XCTAssertFalse(FirstRun.offersAlerts(status: .notDetermined, alreadyAsked: false, upcomingTracked: 0))
        XCTAssertTrue(FirstRun.offersAlerts(status: .notDetermined, alreadyAsked: false, upcomingTracked: 1))
    }

    func testAlertsAreAskedOnce() {
        XCTAssertFalse(FirstRun.offersAlerts(status: .notDetermined, alreadyAsked: true, upcomingTracked: 3))
    }

    func testNoAskOnceIOSHasAnAnswerOrWhileUnknown() {
        XCTAssertFalse(FirstRun.offersAlerts(status: .allowed, alreadyAsked: false, upcomingTracked: 1))
        XCTAssertFalse(FirstRun.offersAlerts(status: .denied, alreadyAsked: false, upcomingTracked: 1))
        XCTAssertFalse(FirstRun.offersAlerts(status: nil, alreadyAsked: false, upcomingTracked: 1))
    }

    func testNoAskInScreenshotRuns() {
        XCTAssertFalse(FirstRun.offersAlerts(status: .notDetermined, alreadyAsked: false, upcomingTracked: 2, screenshot: true))
    }

    func testUpcomingTrackedLeavesOutSamplesAndLandedFlights() {
        let mine = flight("BA 117", hours: 2)
        let friends = flight("AA 100", hours: 5, friend: "Sam")
        let landed = flight("LH 400", hours: -20)
        let sample = flight("VL 12", hours: 1)
        let list = FirstRun.upcomingTracked([mine, friends, landed, sample], sampleIDs: [sample.id], now: t0)
        XCTAssertEqual(Set(list.map(\.id)), [mine.id, friends.id])
    }

    func testWelcomeGoesToAlertsPageOnlyAfterAnAdd() {
        XCTAssertTrue(FirstRun.welcomeAsksForAlerts(flightsBefore: 0, flightsAfter: 1, status: .notDetermined))
        XCTAssertFalse(FirstRun.welcomeAsksForAlerts(flightsBefore: 1, flightsAfter: 1, status: .notDetermined))
        XCTAssertFalse(FirstRun.welcomeAsksForAlerts(flightsBefore: 0, flightsAfter: 1, status: .allowed))
        XCTAssertFalse(FirstRun.welcomeAsksForAlerts(flightsBefore: 0, flightsAfter: 1, status: .denied))
    }

    // MARK: Sample trip

    func testSampleTripIsAddedBesideExistingFlights() {
        let mine = flight("BA 117")
        let sample = [flight("VL 12", hours: 1), flight("HY 431", hours: 3)]
        let result = FirstRun.SampleTrip.add(sample, to: [mine])
        XCTAssertEqual(result.flights.count, 3)
        XCTAssertEqual(result.added, sample.map(\.id))
        XCTAssertEqual(result.flights.first?.id, mine.id)
    }

    func testSampleTripSkipsAFlightAlreadySaved() {
        let mine = flight("VL 12", hours: 1)
        let result = FirstRun.SampleTrip.add([flight("VL 12", hours: 1), flight("HY 431", hours: 3)], to: [mine])
        XCTAssertEqual(result.flights.count, 2)
        XCTAssertEqual(result.added.count, 1)
        XCTAssertFalse(result.added.contains(mine.id))
    }

    func testSampleTripComesOffInOneGoAndLeavesYourFlights() {
        let mine = flight("BA 117")
        let sample = [flight("VL 12", hours: 1), flight("HY 431", hours: 3)]
        let added = FirstRun.SampleTrip.add(sample, to: [mine])
        let after = FirstRun.SampleTrip.remove(from: added.flights, ids: Set(added.added))
        XCTAssertEqual(after.map(\.id), [mine.id])
    }

    func testLiveIDsDropFlightsDeletedByHand() {
        let a = flight("VL 12"), b = flight("HY 431")
        XCTAssertEqual(FirstRun.SampleTrip.live(ids: [a.id, b.id], in: [b]), [b.id])
    }

    func testDemoTripIsNeverLookedUpWithARealKey() {
        let sample = UUID(), mine = UUID()
        // A real key: your own flights are looked up, the made-up demo trip is not (pull to refresh included).
        XCTAssertTrue(FirstRun.looksUp(mine, sampleIDs: [sample], providerIsDemo: false))
        XCTAssertFalse(FirstRun.looksUp(sample, sampleIDs: [sample], providerIsDemo: false))
        // Demo data: the demo source moves the demo trip along.
        XCTAssertTrue(FirstRun.looksUp(sample, sampleIDs: [sample], providerIsDemo: true))
    }

    func testDemoTripIsMadeOfDemoFlights() {
        let trip = FirstRun.SampleTrip.flights(now: t0)
        XCTAssertFalse(trip.isEmpty)
        XCTAssertTrue(trip.allSatisfy { $0.source == .demo && !$0.isFriend })
        XCTAssertTrue(trip.contains { $0.arrival.best > t0 }, "something to follow")
        XCTAssertTrue(trip.contains { $0.arrival.best < t0 }, "something for Passport")
    }

    // MARK: What's new and settings

    func testWhatsNewListsEachRecentFeatureOnce() {
        let items = FirstRun.whatsNew
        // Short enough to read on one screen, and it names this release's features.
        XCTAssertFalse(items.isEmpty)
        XCTAssertLessThanOrEqual(items.count, 6)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertTrue(items.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty && !$0.symbol.isEmpty })
        XCTAssertTrue(items.contains { $0.id == "feed" })
        XCTAssertGreaterThanOrEqual(FirstRun.whatsNewVersion, 2)
    }

    func testFirstRunFlagsLoadWithDefaultsFromOlderSettings() throws {
        // Settings saved before these keys existed decode with the defaults laid over them.
        var old = AppSettings()
        old.displayName = "Kai"
        var dict = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        dict.removeValue(forKey: "whatsNewSeen")
        dict.removeValue(forKey: "alertsAskDone")
        dict.removeValue(forKey: "sampleTripIDs")
        let json = try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: dict), encoding: .utf8))
        let s = try XCTUnwrap(SyncMerge.settings(fromJSON: json, keepingLocal: AppSettings()))
        XCTAssertEqual(s.displayName, "Kai")
        XCTAssertEqual(s.whatsNewSeen, 0)
        XCTAssertFalse(s.alertsAskDone)
        XCTAssertTrue(s.sampleTripIDs.isEmpty)
    }

    func testWhatsNewAndAlertsFlagsStayOnThisDevice() throws {
        var other = AppSettings()
        other.whatsNewSeen = 7
        other.alertsAskDone = true
        let id = UUID()
        other.sampleTripIDs = [id]
        var local = AppSettings()
        local.whatsNewSeen = 1
        let s = try XCTUnwrap(SyncMerge.settings(fromJSON: SyncMerge.settingsJSON(other), keepingLocal: local))
        XCTAssertEqual(s.whatsNewSeen, 1)
        XCTAssertFalse(s.alertsAskDone)
        // The demo trip's flights travel with sync, so the list of them does too (removal works on any device).
        XCTAssertEqual(s.sampleTripIDs, [id])
    }

    func testWhatsNewShowsFourFirstThenAll() {
        XCTAssertEqual(FirstRun.whatsNewShownFirst(total: 9, showsAll: false), 4)
        XCTAssertEqual(FirstRun.whatsNewShownFirst(total: 9, showsAll: true), 9)
        XCTAssertEqual(FirstRun.whatsNewShownFirst(total: 5, showsAll: false), 5)   // no See all for one more row
        XCTAssertEqual(FirstRun.whatsNewShownFirst(total: 3, showsAll: false), 3)
        XCTAssertLessThanOrEqual(FirstRun.whatsNewShownFirst(total: FirstRun.whatsNew.count, showsAll: false), 5)
    }
}