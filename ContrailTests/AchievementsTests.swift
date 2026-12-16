import XCTest
@testable import Contrail

// MARK: - Helpers

private func airport(_ code: String, _ country: String, _ lat: Double, _ lon: Double, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: country, lat: lat, lon: lon, tz: tz)
}

private let LHR = airport("LHR", "United Kingdom", 51.47, -0.4543, tz: "Europe/London")
private let JFK = airport("JFK", "United States", 40.6398, -73.7789, tz: "America/New_York")
private let SFO = airport("SFO", "United States", 37.619, -122.375, tz: "America/Los_Angeles")
private let LAX = airport("LAX", "United States", 33.9425, -118.408, tz: "America/Los_Angeles")
private let NRT = airport("NRT", "Japan", 35.765, 140.386, tz: "Asia/Tokyo")
private let HKG = airport("HKG", "Hong Kong", 22.308, 113.918, tz: "Asia/Hong_Kong")
private let SIN = airport("SIN", "Singapore", 1.3644, 103.9915, tz: "Asia/Singapore")
private let SYD = airport("SYD", "Australia", -33.9461, 151.1772, tz: "Australia/Sydney")
private let CDG = airport("CDG", "France", 49.0097, 2.5479, tz: "Europe/Paris")
private let FRA = airport("FRA", "Germany", 50.0333, 8.5706, tz: "Europe/Berlin")
private let MAD = airport("MAD", "Spain", 40.4719, -3.5626, tz: "Europe/Madrid")
private let GRU = airport("GRU", "Brazil", -23.4356, -46.4731, tz: "America/Sao_Paulo")

private let iso = ISO8601DateFormatter()
private func date(_ s: String) -> Date { iso.date(from: s)! }

private let now = date("2027-06-01T00:00:00Z")

/// A flight leaving at `dep` (UTC), `hours` gate to gate, landing `late` minutes after schedule.
private func flight(_ from: AirportRef, _ to: AirportRef, _ dep: String, hours: Double = 3, late: Int = 0,
                    source: DataSource = .live, airline: String = "XX", friend: String? = nil) -> Flight {
    let d = date(dep)
    let block = hours * 3600
    var f = Flight(number: "\(airline) 1", airlineName: "Airline \(airline)", airlineIATA: airline,
                   departure: FlightEndpoint(airport: from, scheduled: d),
                   arrival: FlightEndpoint(airport: to, scheduled: d.addingTimeInterval(block)))
    f.arrival.actual = d.addingTimeInterval(block + Double(late) * 60)
    f.source = source
    f.friendName = friend
    return f
}

/// `n` flights one day apart, starting on 1 Jan 2027.
private func series(_ n: Int, _ make: (Int, String) -> Flight) -> [Flight] {
    (0..<n).map { i in
        let day = Calendar(identifier: .gregorian).date(byAdding: .day, value: i, to: date("2027-01-01T10:00:00Z"))!
        return make(i, iso.string(from: day))
    }
}

private func board(_ fs: [Flight]) -> BadgeBoard { Achievements.evaluate(fs, now: now) }

// MARK: - Tiers and progress

final class BadgeTierTests: XCTestCase {
    func testAirportTiersNeedFiveThenTen() {
        let two = [flight(LHR, JFK, "2027-01-01T10:00:00Z"), flight(SFO, NRT, "2027-01-02T10:00:00Z")]
        var b = board(two).progress(.airports)
        XCTAssertEqual(b.value, 4)
        XCTAssertFalse(b.isUnlocked)
        XCTAssertEqual(b.nextTier?.threshold, 5)
        XCTAssertEqual(b.progress, 0.8, accuracy: 1e-9)

        let more = two + [flight(HKG, SIN, "2027-01-03T10:00:00Z")]
        b = board(more).progress(.airports)
        XCTAssertEqual(b.value, 6)
        XCTAssertEqual(b.level, 1)
        XCTAssertEqual(b.earned.first?.flightID, more[2].id, "the flight that reached five airports earns it")
        XCTAssertEqual(b.earned.first?.date, more[2].arrival.best)
        XCTAssertEqual(b.nextTier?.threshold, 10)
        XCTAssertEqual(b.progress, 0.6, accuracy: 1e-9)
    }

    func testThresholdsAreAscendingAndTierIDsUnique() {
        var ids = Set<String>()
        for family in BadgeFamily.allCases {
            XCTAssertEqual(family.thresholds, family.thresholds.sorted(), "\(family)")
            XCTAssertFalse(family.thresholds.isEmpty)
            for t in family.tiers { XCTAssertTrue(ids.insert(t.id).inserted, t.id) }
        }
        XCTAssertEqual(BadgeFamily.airports.thresholds, [5, 10, 25, 50, 100])
        XCTAssertEqual(board([]).totalCount, ids.count)
    }

    func testEveryTierHasACaptionAndEveryFamilyAName() {
        for family in BadgeFamily.allCases {
            XCTAssertFalse(family.name.isEmpty)
            XCTAssertFalse(family.howToEarn.isEmpty)
            for t in family.tiers {
                XCTAssertFalse(t.caption(miles: false).isEmpty, t.id)
                XCTAssertFalse(t.caption(miles: true).isEmpty, t.id)
            }
        }
    }

    func testDistanceOnceAroundTheEarth() {
        // London to Sydney is about 17,000 km; three of them pass 40,075 km.
        let fs = series(3) { i, d in i % 2 == 0 ? flight(LHR, SYD, d, hours: 22) : flight(SYD, LHR, d, hours: 23) }
        let b = board(fs).progress(.distance)
        XCTAssertEqual(b.level, 2)
        XCTAssertEqual(b.earned[0].flightID, fs[0].id, "10,000 km on the first flight")
        XCTAssertEqual(b.earned[1].flightID, fs[2].id, "around the Earth on the third")
        XCTAssertEqual(b.nextTier?.level, 3)
        XCTAssertGreaterThan(b.value, GeoMath.earthCircumferenceKm)
    }

    func testOneFlightCanEarnSeveralLevelsAtOnce() {
        let b = board([flight(LHR, SYD, "2027-01-01T10:00:00Z", hours: 22)]).progress(.longest)
        XCTAssertEqual(b.level, 5, "17,000 km clears every single-flight distance level")
        XCTAssertTrue(b.isComplete)
        XCTAssertNil(b.nextTier)
        XCTAssertEqual(b.progress, 1)
        XCTAssertTrue(Set(b.earned.map(\.date)).count == 1)
    }

    func testFlightsCountsAndFirstFlight() {
        let fs = series(10) { _, d in flight(CDG, FRA, d, hours: 1.2) }
        let b = board(fs).progress(.flights)
        XCTAssertEqual(b.level, 2)
        XCTAssertEqual(b.earned[0].flightID, fs[0].id)
        XCTAssertEqual(b.earned[1].flightID, fs[9].id)
    }

    func testCountriesContinentsAndAirlines() {
        let fs = [flight(LHR, JFK, "2027-01-01T10:00:00Z", airline: "AA"),
                  flight(JFK, GRU, "2027-01-03T10:00:00Z", airline: "BB"),
                  flight(GRU, MAD, "2027-01-05T10:00:00Z", airline: "aa"),
                  flight(MAD, SIN, "2027-01-07T10:00:00Z", airline: "CC")]
        let b = board(fs)
        XCTAssertEqual(b.progress(.countries).value, 5)   // UK, US, Brazil, Spain, Singapore
        XCTAssertEqual(b.progress(.countries).level, 2)
        XCTAssertEqual(b.progress(.continents).value, 4)  // Europe, North America, South America, Asia
        XCTAssertEqual(b.progress(.airlines).value, 3, "airline codes compare without case")
        XCTAssertEqual(b.progress(.airlines).level, 1)
    }

    func testSameLogbookGivesTheSameBoard() {
        let fs = series(6) { i, d in flight(i % 2 == 0 ? LHR : JFK, i % 2 == 0 ? JFK : LHR, d, hours: 7) }
        XCTAssertEqual(board(fs).badges, board(fs.reversed()).badges)
    }
}

// MARK: - What counts

final class BadgeEligibilityTests: XCTestCase {
    func testFriendsFlightsNeverCount() {
        let mine = flight(LHR, JFK, "2027-01-01T10:00:00Z")
        let friends = series(30) { _, d in flight(SFO, NRT, d, hours: 11, friend: "Sam") }
        let b = board([mine] + friends)
        XCTAssertEqual(b.progress(.flights).value, 1)
        XCTAssertEqual(b.progress(.airports).value, 2)
        XCTAssertEqual(b.progress(.dateLine).value, 0)
        XCTAssertTrue(b.earned.allSatisfy { $0.flightID == mine.id })
    }

    func testCancelledAndNotYetLandedFlightsDoNotCount() {
        var cancelled = flight(LHR, JFK, "2027-01-01T10:00:00Z")
        cancelled.phase = .cancelled
        let future = flight(LHR, SYD, "2027-07-01T10:00:00Z", hours: 22)
        let b = board([cancelled, future])
        XCTAssertEqual(b.earnedCount, 0)
        XCTAssertEqual(Achievements.countedFlights([cancelled, future], now: now).count, 0)
    }

    func testCountedFlightsAreInLandingOrder() {
        let a = flight(LHR, JFK, "2027-01-05T10:00:00Z")
        let b = flight(CDG, FRA, "2027-01-02T10:00:00Z")
        XCTAssertEqual(Achievements.countedFlights([a, b], now: now).map(\.id), [b.id, a.id])
    }
}

// MARK: - Streaks and timekeeping

final class BadgeStreakTests: XCTestCase {
    func testBestOnTimeRunIsKeptAfterALateFlight() {
        // on on on LATE on on on on on
        let lates = [0, 5, 15, 40, 0, -3, 10, 0, 2]
        let fs = series(lates.count) { i, d in flight(CDG, FRA, d, hours: 1.2, late: lates[i]) }
        let b = board(fs).progress(.onTime)
        XCTAssertEqual(b.value, 5)
        XCTAssertEqual(b.level, 2)
        XCTAssertEqual(b.earned[0].flightID, fs[2].id, "three in a row, fifteen minutes late still on time")
        XCTAssertEqual(b.earned[1].flightID, fs[8].id)
    }

    func testALateFlightNeverTakesABadgeAway() {
        let fs = series(4) { i, d in flight(CDG, FRA, d, hours: 1.2, late: i == 3 ? 120 : 0) }
        let b = board(fs).progress(.onTime)
        XCTAssertEqual(b.level, 1)
        XCTAssertEqual(b.value, 3)
    }

    func testFlightsWithoutRealTimesNeitherBreakNorExtendTheRun() {
        let kinds: [(Int, DataSource)] = [(0, .live), (0, .live), (90, .imported), (0, .manual), (0, .demo)]
        let fs = series(kinds.count) { i, d in flight(CDG, FRA, d, hours: 1.2, late: kinds[i].0, source: kinds[i].1) }
        let b = board(fs).progress(.onTime)
        XCTAssertEqual(b.value, 3, "two live and one demo flight in a row")
        XCTAssertEqual(b.earned.first?.flightID, fs[4].id)
    }

    func testEarlyArrivalsAndLongDelays() {
        let fs = [flight(CDG, FRA, "2027-01-01T10:00:00Z", late: -12),
                  flight(CDG, FRA, "2027-01-02T10:00:00Z", late: -9),
                  flight(CDG, FRA, "2027-01-03T10:00:00Z", late: 185),
                  flight(CDG, FRA, "2027-01-04T10:00:00Z", late: 400, source: .imported)]
        let b = board(fs)
        XCTAssertEqual(b.progress(.early).value, 1, "ten minutes early or more")
        XCTAssertEqual(b.progress(.longDelay).value, 1, "an imported flight's times say nothing")
        XCTAssertEqual(b.progress(.longDelay).earned.first?.flightID, fs[2].id)
    }
}

// MARK: - Journeys

final class BadgeJourneyTests: XCTestCase {
    func testDateLine() {
        XCTAssertTrue(LogbookTraits.crossesDateLine(flight(SFO, NRT, "2027-01-01T10:00:00Z", hours: 11)))
        XCTAssertTrue(LogbookTraits.crossesDateLine(flight(SYD, LAX, "2027-01-01T10:00:00Z", hours: 14)))
        XCTAssertFalse(LogbookTraits.crossesDateLine(flight(LHR, JFK, "2027-01-01T10:00:00Z", hours: 8)))
        XCTAssertFalse(LogbookTraits.crossesDateLine(flight(HKG, SYD, "2027-01-01T10:00:00Z", hours: 9)))
    }

    func testEquator() {
        XCTAssertTrue(LogbookTraits.crossesEquator(flight(SIN, SYD, "2027-01-01T10:00:00Z", hours: 8)))
        XCTAssertTrue(LogbookTraits.crossesEquator(flight(GRU, MAD, "2027-01-01T10:00:00Z", hours: 10)))
        XCTAssertFalse(LogbookTraits.crossesEquator(flight(LHR, SIN, "2027-01-01T10:00:00Z", hours: 13)))
        let b = board([flight(SIN, SYD, "2027-01-01T10:00:00Z", hours: 8), flight(SYD, SIN, "2027-01-03T10:00:00Z", hours: 8)])
        XCTAssertEqual(b.progress(.equator).value, 2)
        XCTAssertEqual(b.progress(.equator).level, 1)
    }

    func testPolar() {
        XCTAssertTrue(LogbookTraits.isPolar(flight(JFK, HKG, "2027-01-01T10:00:00Z", hours: 16)))
        XCTAssertFalse(LogbookTraits.isPolar(flight(LHR, LAX, "2027-01-01T10:00:00Z", hours: 11)))
    }

    func testRedEyeNeedsALateDepartureAndALongFlight() {
        // 22:30 in New York is 03:30 UTC in January.
        XCTAssertTrue(LogbookTraits.isRedEye(flight(JFK, LHR, "2027-01-11T03:30:00Z", hours: 7)))
        XCTAssertFalse(LogbookTraits.isRedEye(flight(JFK, LHR, "2027-01-11T03:30:00Z", hours: 3)), "too short")
        XCTAssertFalse(LogbookTraits.isRedEye(flight(JFK, LHR, "2027-01-10T23:00:00Z", hours: 7)), "18:00 local")
    }

    func testDawnDepartureUsesTheAirportsClock() {
        // 06:15 in Paris is 05:15 UTC in January.
        XCTAssertTrue(LogbookTraits.isDawnDeparture(flight(CDG, FRA, "2027-01-10T05:15:00Z")))
        XCTAssertFalse(LogbookTraits.isDawnDeparture(flight(CDG, FRA, "2027-01-10T06:15:00Z")), "07:15 local")
    }

    func testSameRouteBothWays() {
        let fs = [flight(LHR, JFK, "2027-01-01T10:00:00Z", hours: 8),
                  flight(LHR, JFK, "2027-01-03T10:00:00Z", hours: 8),
                  flight(JFK, LHR, "2027-01-05T10:00:00Z", hours: 7),
                  flight(JFK, LHR, "2027-01-07T10:00:00Z", hours: 7)]
        let b = board(fs).progress(.roundTrip)
        XCTAssertEqual(b.value, 1, "one route, however often")
        XCTAssertEqual(b.earned.first?.flightID, fs[2].id)
    }

    func testLongLayoverBetweenConnectingFlights() {
        let first = flight(LHR, CDG, "2027-01-01T08:00:00Z", hours: 1.2)
        let long = flight(CDG, FRA, "2027-01-01T11:40:00Z", hours: 1.2)   // 2 h 28 min after landing
        let short = flight(FRA, MAD, "2027-01-01T13:40:00Z", hours: 2.5)  // 48 min
        let other = flight(LHR, JFK, "2027-01-01T20:00:00Z", hours: 8)    // leaves from somewhere else
        XCTAssertEqual(LogbookTraits.layoverMinutes(from: first, to: long), 148)
        XCTAssertNil(LogbookTraits.layoverMinutes(from: short, to: other))
        let b = board([first, long, short, other]).progress(.layover)
        XCTAssertEqual(b.value, 1)
        XCTAssertEqual(b.earned.first?.flightID, long.id)
    }

    func testContinentsFromTimeZones() {
        XCTAssertEqual(EarthContinent.of(timeZone: "America/Sao_Paulo"), .southAmerica)
        XCTAssertEqual(EarthContinent.of(timeZone: "America/Argentina/Ushuaia"), .southAmerica)
        XCTAssertEqual(EarthContinent.of(timeZone: "America/New_York"), .northAmerica)
        XCTAssertEqual(EarthContinent.of(timeZone: "America/Panama"), .northAmerica)
        XCTAssertEqual(EarthContinent.of(timeZone: "Pacific/Auckland"), .oceania)
        XCTAssertEqual(EarthContinent.of(timeZone: "Pacific/Galapagos"), .southAmerica)
        XCTAssertEqual(EarthContinent.of(timeZone: "Asia/Nicosia"), .europe)
        XCTAssertEqual(EarthContinent.of(timeZone: "Atlantic/Reykjavik"), .europe)
        XCTAssertEqual(EarthContinent.of(timeZone: "Indian/Mauritius"), .africa)
        XCTAssertEqual(EarthContinent.of(timeZone: "Indian/Maldives"), .asia)
        XCTAssertEqual(EarthContinent.of(timeZone: "Africa/Nairobi"), .africa)
        XCTAssertNil(EarthContinent.of(timeZone: "UTC"))
    }
}

// MARK: - Celebrations

final class BadgeCelebrationTests: XCTestCase {
    private let history = series(4) { _, d in flight(CDG, FRA, d, hours: 1.2) }

    func testFirstCheckIsQuietAndMarksHistoryAsSeen() {
        let r = Achievements.celebrations(for: board(history), ledger: CelebrationLedger(), now: now)
        XCTAssertTrue(r.show.isEmpty, "an existing logbook doesn't flood the screen")
        XCTAssertEqual(r.ledger.since, now)
        XCTAssertEqual(r.ledger.celebrated, Set(board(history).earned.map(\.id)))
    }

    func testALandingAfterTheFirstCheckIsCelebratedOnce() {
        let primed = Achievements.celebrations(for: board(history), ledger: CelebrationLedger(), now: date("2027-02-01T00:00:00Z")).ledger
        // Six more flights: the tenth flight lands after the first check and earns "10 flights".
        let more = history + series(6) { i, _ in flight(FRA, CDG, "2027-03-\(String(format: "%02d", i + 1))T10:00:00Z", hours: 1.2) }
        let first = Achievements.celebrations(for: board(more), ledger: primed, now: now)
        XCTAssertTrue(first.show.contains { $0.id == "flights.2" })
        XCTAssertEqual(first.show.filter { $0.tier.family == .flights }.count, 1)

        let again = Achievements.celebrations(for: board(more), ledger: first.ledger, now: now)
        XCTAssertTrue(again.show.isEmpty, "no double celebration")
        XCTAssertEqual(again.ledger, first.ledger)
    }

    func testOnlyTheHighestNewLevelOfAFamilyPopsUp() {
        let primed = CelebrationLedger(since: date("2027-01-01T00:00:00Z"), celebrated: [])
        let ultra = [flight(LHR, SYD, "2027-02-01T10:00:00Z", hours: 22)]
        let r = Achievements.celebrations(for: board(ultra), ledger: primed, now: now)
        let longest = r.show.filter { $0.tier.family == .longest }
        XCTAssertEqual(longest.map(\.tier.level), [5])
        XCTAssertTrue(r.ledger.celebrated.isSuperset(of: ["longest.1", "longest.2", "longest.3", "longest.4", "longest.5"]))
    }

    func testImportedHistoryEarnsBadgesWithoutAPopUp() {
        let primed = CelebrationLedger(since: date("2027-05-01T00:00:00Z"), celebrated: [])
        let imported = series(12) { _, d in flight(LHR, JFK, d, hours: 8, source: .imported) }
        let r = Achievements.celebrations(for: board(imported), ledger: primed, now: now)
        XCTAssertTrue(r.show.isEmpty)
        XCTAssertTrue(r.ledger.celebrated.contains("flights.2"))
        XCTAssertEqual(board(imported).progress(.flights).level, 2)
    }

    func testFriendsLandingIsNeverCelebrated() {
        let primed = Achievements.celebrations(for: board([]), ledger: CelebrationLedger(), now: date("2027-01-01T00:00:00Z")).ledger
        let friend = flight(LHR, SYD, "2027-02-01T10:00:00Z", hours: 22, friend: "Sam")
        XCTAssertTrue(Achievements.celebrations(for: board([friend]), ledger: primed, now: now).show.isEmpty)
    }

    func testNewlyEarnedByOneFlight() {
        let tenth = flight(FRA, CDG, "2027-03-01T10:00:00Z", hours: 1.2)
        let fs = series(9) { _, d in flight(CDG, FRA, d, hours: 1.2) } + [tenth]
        let new = Achievements.newlyEarned(by: tenth, in: fs, now: now)
        XCTAssertTrue(new.contains { $0.id == "flights.2" })
        XCTAssertTrue(new.allSatisfy { $0.flightID == tenth.id })
        XCTAssertFalse(new.contains { $0.id == "flights.1" })
    }

    func testLedgerSurvivesSaveAndLoad() {
        let defaults = UserDefaults(suiteName: "AchievementsTests")!
        defaults.removePersistentDomain(forName: "AchievementsTests")
        XCTAssertEqual(CelebrationStore.load(defaults), CelebrationLedger())
        let l = CelebrationLedger(since: now, celebrated: ["airports.1", "flights.2"])
        CelebrationStore.save(l, defaults)
        XCTAssertEqual(CelebrationStore.load(defaults), l)
        defaults.removePersistentDomain(forName: "AchievementsTests")
    }
}

// MARK: - Demo trip

final class BadgeDemoTripTests: XCTestCase {
    func testDemoTripEarnsBadgesFromItsLandedFlights() {
        let demo = DemoProvider.sampleFlights(now: .now)
        let b = Achievements.evaluate(demo, now: .now)
        XCTAssertGreaterThan(b.earnedCount, 3)
        XCTAssertGreaterThanOrEqual(b.progress(.flights).value, 9)
        XCTAssertGreaterThanOrEqual(b.progress(.countries).level, 3)
        XCTAssertEqual(b.progress(.equator).level, 1, "Singapore to Sydney")
        XCTAssertTrue(b.earned.allSatisfy { e in demo.contains { $0.id == e.flightID && $0.arrival.best <= .now } })
    }
}
