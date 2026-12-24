import XCTest
@testable import Contrail

// Pure logic behind the configurable Next flight widget, Today's trip, the trip countdown, the Latest print widget
// and the Show my gate control.

private func airport(_ code: String, _ city: String, _ country: String, _ lat: Double, _ lon: Double, _ tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(city) airport", city: city, country: country, lat: lat, lon: lon, tz: tz)
}

private let LHR = airport("LHR", "London", "United Kingdom", 51.47, -0.4543, "Europe/London")
private let DXB = airport("DXB", "Dubai", "United Arab Emirates", 25.2532, 55.3657, "Asia/Dubai")
private let NRT = airport("NRT", "Tokyo", "Japan", 35.772, 140.3929, "Asia/Tokyo")
private let SFO = airport("SFO", "San Francisco", "United States", 37.6213, -122.379, "America/Los_Angeles")
private let ORD = airport("ORD", "Chicago", "United States", 41.9742, -87.9073, "America/Chicago")
private let BOS = airport("BOS", "Boston", "United States", 42.3656, -71.0096, "America/New_York")
private let JFK = airport("JFK", "New York", "United States", 40.6413, -73.7781, "America/New_York")
private let LGA = airport("LGA", "New York", "United States", 40.7769, -73.874, "America/New_York")

/// Monday 1 June 2026, 12:00 UTC (13:00 in London).
private let T0 = ISO8601DateFormatter().date(from: "2026-06-01T12:00:00Z")!
private func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

/// A flight leaving at `dep` and taking `block` hours gate to gate.
private func flight(_ number: String, _ from: AirportRef, _ to: AirportRef, dep: Date, block: Double = 2,
                    friend: String? = nil) -> Flight {
    var f = Flight(number: number, airlineName: "Test Air", airlineIATA: String(number.prefix(2)),
                   departure: FlightEndpoint(airport: from, scheduled: dep),
                   arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(block * 3600)))
    f.friendName = friend
    return f
}

private func leaving(_ number: String, _ from: AirportRef = LHR, _ to: AirportRef = JFK, inHours h: Double, block: Double = 8,
                     friend: String? = nil) -> Flight {
    flight(number, from, to, dep: T0.addingTimeInterval(h * 3600), block: block, friend: friend)
}

// MARK: - Configurable Next flight widget

final class WidgetFlightPickTests: XCTestCase {

    func testNextIsYourFeaturedFlightAndIgnoresFriends() {
        let mine = leaving("BA 117", inHours: 5)
        let theirs = leaving("AA 100", inHours: -2, friend: "Dana")   // a friend in the air
        let r = WidgetFlightPick.resolve(source: .next, flightID: nil, friend: nil, flights: [theirs, mine], now: T0)
        XCTAssertEqual(r.flight?.id, mine.id)
        XCTAssertEqual(WidgetFlightPick.resolve(source: .next, flightID: nil, friend: nil, flights: [theirs], now: T0), .nothingUpcoming)
    }

    func testChosenFlightIsShownEvenWhenItIsAFriendsOrOld() {
        let mine = leaving("BA 117", inHours: 5)
        let theirs = leaving("AA 100", inHours: -48, friend: "Dana")
        let flights = [mine, theirs]
        XCTAssertEqual(WidgetFlightPick.resolve(source: .chosen, flightID: theirs.id, friend: nil, flights: flights, now: T0).flight?.id, theirs.id)
        XCTAssertEqual(WidgetFlightPick.resolve(source: .chosen, flightID: UUID(), friend: nil, flights: flights, now: T0), .flightRemoved)
        XCTAssertEqual(WidgetFlightPick.resolve(source: .chosen, flightID: nil, friend: nil, flights: flights, now: T0), .flightRemoved)
    }

    func testFriendFollowsTheirFlightInTheAirThenTheirNext() {
        let air = leaving("AA 100", inHours: -2, friend: "Dana")
        let later = leaving("AA 200", inHours: 30, friend: "Dana")
        let other = leaving("LH 1", inHours: 1, friend: "Sam")
        let flights = [later, other, air, leaving("BA 1", inHours: 1)]
        // Names match without regard to case or spaces.
        XCTAssertEqual(WidgetFlightPick.resolve(source: .friend, flightID: nil, friend: " dana ", flights: flights, now: T0).flight?.id, air.id)
        // Once that one has landed more than 6 hours ago, the next one.
        let afterLanding = T0.addingTimeInterval(13 * 3600)
        XCTAssertEqual(WidgetFlightPick.resolve(source: .friend, flightID: nil, friend: "Dana", flights: flights, now: afterLanding).flight?.id, later.id)
    }

    func testFriendWithNothingOrNoFriendChosen() {
        let flights = [leaving("AA 100", inHours: -100, friend: "Dana")]
        XCTAssertEqual(WidgetFlightPick.resolve(source: .friend, flightID: nil, friend: "Dana", flights: flights, now: T0), .friendQuiet("Dana"))
        XCTAssertEqual(WidgetFlightPick.resolve(source: .friend, flightID: nil, friend: "  ", flights: flights, now: T0), .noFriendChosen)
        XCTAssertEqual(WidgetFlightPick.resolve(source: .friend, flightID: nil, friend: nil, flights: flights, now: T0), .noFriendChosen)
    }

    func testFriendsAreListedOnceInAlphabeticalOrder() {
        let flights = [leaving("A 1", inHours: 1, friend: "sam"), leaving("A 2", inHours: 2, friend: "Ana"),
                       leaving("A 3", inHours: 3, friend: "Sam"), leaving("A 4", inHours: 4)]
        XCTAssertEqual(WidgetFlightPick.friends(in: flights), ["Ana", "sam"])
    }

    func testPickerOrderAndWhatIsLeftOut() {
        let myAir = leaving("M AIR", inHours: -2)
        let theirAir = leaving("F AIR", inHours: -1, friend: "Dana")
        let mySoon = leaving("M SOON", inHours: 3)
        let myLater = leaving("M LATER", inHours: 30)
        let theirSoon = leaving("F SOON", inHours: 2, friend: "Dana")
        let landed = leaving("M LANDED", inHours: -12)
        var cancelled = leaving("M CXL", inHours: 4)
        cancelled.phase = .cancelled
        let old = leaving("M OLD", inHours: -100)
        let list = WidgetFlightPick.pickable([old, landed, theirSoon, myLater, cancelled, mySoon, theirAir, myAir], now: T0)
        XCTAssertEqual(list.map(\.number), ["M AIR", "F AIR", "M SOON", "M LATER", "F SOON", "M LANDED"])
    }

    func testSubtitleNamesTheRouteDayAndFriend() {
        let f = flight("AA 100", LHR, JFK, dep: iso("2026-06-01T08:00:00Z"), friend: "Dana")
        let s = WidgetFlightPick.subtitle(f)
        XCTAssertTrue(s.hasPrefix("Dana · LHR → JFK · "), s)
    }

    func testRelevantFlightsAndFriendSchedule() {
        let theirs = leaving("AA 100", inHours: 3, friend: "Dana")
        let flights = [theirs, leaving("BA 1", inHours: 200)]
        let relevant = WidgetFlightPick.relevant(source: .friend, flightID: nil, friend: "Dana", flights: flights)
        XCTAssertEqual(relevant.map(\.id), [theirs.id])
        XCTAssertEqual(WidgetFlightPick.relevant(source: .chosen, flightID: theirs.id, friend: nil, flights: flights).count, 1)
        XCTAssertEqual(WidgetFlightPick.relevant(source: .next, flightID: nil, friend: nil, flights: flights).count, 1)
        // A friend's flight 3 hours out gets the 5-minute entries only when friends count.
        XCTAssertEqual(WidgetSchedule.plan(relevant, now: T0, includeFriends: true).dates.count, 24)
        XCTAssertLessThan(WidgetSchedule.plan(relevant, now: T0).dates.count, 24)
    }
}

// MARK: - Trip countdown

final class TripCountdownTests: XCTestCase {

    /// London → Dubai → Tokyo, leaving Sunday 7 June at 10:00 UTC (11:00 in London).
    private func tokyoTrip() -> [Flight] {
        let leg1 = flight("EK 2", LHR, DXB, dep: iso("2026-06-07T10:00:00Z"), block: 7)
        let leg2 = flight("EK 318", DXB, NRT, dep: leg1.arrival.scheduled.addingTimeInterval(3 * 3600), block: 9)
        return [leg2, leg1]
    }

    func testDaysAreCalendarDaysAtTheDepartureAirport() {
        let tz = TimeZone(identifier: "Europe/London")!
        XCTAssertEqual(TripCountdown.daysUntil(iso("2026-06-07T10:00:00Z"), from: T0, in: tz), 6)
        // 23:30 in London the night before is still one day to go; half an hour later it's the day itself.
        XCTAssertEqual(TripCountdown.daysUntil(iso("2026-06-07T10:00:00Z"), from: iso("2026-06-06T22:30:00Z"), in: tz), 1)
        XCTAssertEqual(TripCountdown.daysUntil(iso("2026-06-07T10:00:00Z"), from: iso("2026-06-06T23:30:00Z"), in: tz), 0)
    }

    func testCountsDownToTheTripsLastStop() throws {
        let s = try XCTUnwrap(TripCountdown.state(tokyoTrip(), now: T0))
        XCTAssertEqual(s.mode, .countdown(days: 6))
        XCTAssertEqual(s.destination, "Tokyo")
        XCTAssertEqual(s.destinationCode, "NRT")
        XCTAssertEqual(s.flight.number, "EK 2")
        XCTAssertEqual(s.legs, 2)
        XCTAssertEqual(TripCountdown.caption(days: 6, destination: "Tokyo"), "days to Tokyo")
        XCTAssertEqual(TripCountdown.caption(days: 1, destination: "Tokyo"), "day to Tokyo")
    }

    func testTurnsLiveOnTravelDayAndStaysLiveThroughTheTrip() throws {
        let morning = try XCTUnwrap(TripCountdown.state(tokyoTrip(), now: iso("2026-06-07T05:00:00Z")))
        XCTAssertEqual(morning.mode, .live)
        XCTAssertEqual(morning.flight.number, "EK 2")
        // Second leg in the air: live, on that leg.
        let air = try XCTUnwrap(TripCountdown.state(tokyoTrip(), now: iso("2026-06-07T22:00:00Z")))
        XCTAssertEqual(air.mode, .live)
        XCTAssertEqual(air.flight.number, "EK 318")
        XCTAssertNil(TripCountdown.state([], now: T0))
    }

    func testTimelineTicksAtEachMidnightAtTheDepartureAirport() throws {
        let s = try XCTUnwrap(TripCountdown.state(tokyoTrip(), now: T0))
        let plan = TripCountdown.timeline(for: s, now: T0)
        XCTAssertEqual(plan.dates.count, 7)                       // now and the next six midnights
        XCTAssertEqual(plan.dates[0], T0)
        XCTAssertEqual(plan.dates[1], iso("2026-06-01T23:00:00Z")) // midnight in London (BST)
        XCTAssertEqual(plan.dates[6], iso("2026-06-06T23:00:00Z"))
        XCTAssertEqual(plan.reloadAfter, plan.dates[6])
        // On the day itself the number reads 0 days: the widget is live by then.
        XCTAssertEqual(TripCountdown.state(tokyoTrip(), now: plan.dates[6])?.mode, .live)
    }

    func testTimelineIsCappedAtAWeek() throws {
        let far = [flight("EK 2", LHR, DXB, dep: iso("2026-06-21T10:00:00Z"), block: 7)]
        let s = try XCTUnwrap(TripCountdown.state(far, now: T0))
        XCTAssertEqual(s.mode, .countdown(days: 20))
        XCTAssertEqual(TripCountdown.timeline(for: s, now: T0).dates.count, 8)
    }
}

// MARK: - Today's trip

final class TodayTripTests: XCTestCase {

    private func pair(_ a: AirportRef, _ hub: AirportRef, _ b: AirportRef, layoverMinutes: Double, to second: AirportRef? = nil) -> (Flight, Flight) {
        let first = flight("HY 1", a, hub, dep: T0.addingTimeInterval(3600), block: 4)
        let next = flight("HY 2", second ?? hub, b, dep: first.arrival.scheduled.addingTimeInterval(layoverMinutes * 60), block: 3)
        return (first, next)
    }

    func testDomesticConnectionRatings() {
        let (a, b) = pair(SFO, ORD, BOS, layoverMinutes: 95)
        let ok = TodayTrip.connection(a, b)
        XCTAssertEqual(ok.neededMinutes, 35)       // off the aircraft, walk to the gate, boarding closes
        XCTAssertEqual(ok.layoverMinutes, 95)
        XCTAssertEqual(ok.marginMinutes, 60)
        XCTAssertEqual(ok.rating, .ok)
        XCTAssertNil(ok.changeTo)
        let (c, d) = pair(SFO, ORD, BOS, layoverMinutes: 45)
        XCTAssertEqual(TodayTrip.connection(c, d).rating, .tight)
        let (e, f) = pair(SFO, ORD, BOS, layoverMinutes: 30)
        XCTAssertEqual(TodayTrip.connection(e, f).rating, .risky)
    }

    func testCancelledNextFlightIsRisky() {
        var (a, b) = pair(SFO, ORD, BOS, layoverMinutes: 180)
        b.phase = .cancelled
        a.departure.gate = "C18"
        XCTAssertEqual(TodayTrip.connection(a, b).rating, .risky)
    }

    func testBorderCrossingsAddTheirSteps() {
        // Into the US: passport control, bags and customs, recheck and security.
        let (a, b) = pair(LHR, JFK, BOS, layoverMinutes: 120)
        XCTAssertEqual(TodayTrip.neededMinutes(a, b), 105)
        // International to international through Dubai: transfer security only.
        let (c, d) = pair(LHR, DXB, NRT, layoverMinutes: 120)
        XCTAssertEqual(TodayTrip.neededMinutes(c, d), 47)
    }

    func testTerminalAndAirportChanges() {
        var (a, b) = pair(SFO, ORD, BOS, layoverMinutes: 120)
        a.arrival.terminal = "1"
        b.departure.terminal = "3"
        XCTAssertEqual(TodayTrip.neededMinutes(a, b), 45)
        let (c, d) = pair(SFO, JFK, BOS, layoverMinutes: 120, to: LGA)
        let conn = TodayTrip.connection(c, d)
        XCTAssertEqual(conn.changeTo, "LGA")
        XCTAssertGreaterThan(conn.neededMinutes, 60 + 25)
        XCTAssertTrue(TodayTrip.summary(conn).contains("LGA"), TodayTrip.summary(conn))
    }

    func testLeaveByUsesYourAirportBuffer() {
        let domestic = flight("HY 1", SFO, ORD, dep: T0)
        let intl = flight("BA 1", LHR, JFK, dep: T0)
        XCTAssertEqual(TodayTrip.leaveBy(domestic, buffers: (90, 150)), T0.addingTimeInterval(-135 * 60))
        XCTAssertEqual(TodayTrip.leaveBy(intl, buffers: (90, 150)), T0.addingTimeInterval(-195 * 60))
        XCTAssertEqual(TodayTrip.leaveBy(intl, buffers: (60, 120)), T0.addingTimeInterval(-165 * 60))
    }

    func testBuffersComeFromTheSavedSettings() {
        let saved = try! JSONSerialization.data(withJSONObject: ["bufferDomestic": 60, "bufferInternational": 120, "crewMode": true] as [String: Any])
        let b = TodayTrip.buffers(fromSettings: saved)
        XCTAssertEqual(b.domestic, 60)
        XCTAssertEqual(b.international, 120)
        let d = TodayTrip.buffers(fromSettings: nil)
        XCTAssertEqual(d.domestic, 90)
        XCTAssertEqual(d.international, 150)
        let odd = TodayTrip.buffers(fromSettings: try! JSONSerialization.data(withJSONObject: ["bufferDomestic": 9999]))
        XCTAssertEqual(odd.domestic, 90)
        XCTAssertEqual(TodayTrip.buffers(fromSettings: Data("not json".utf8)).international, 150)
    }

    func testTheDaysLegsConnectionAndLeaveTime() throws {
        let (a, b) = pair(SFO, ORD, BOS, layoverMinutes: 95)
        let later = flight("HY 9", BOS, SFO, dep: b.arrival.scheduled.addingTimeInterval(5 * 86400))
        let day = try XCTUnwrap(TodayTrip.day([later, b, a], now: T0))
        XCTAssertEqual(day.legs.map(\.number), ["HY 1", "HY 2"])
        XCTAssertEqual(day.connections.count, 1)
        XCTAssertEqual(day.connections[0].rating, .ok)
        XCTAssertEqual(day.currentIndex, 0)
        XCTAssertEqual(day.route, "SFO → ORD → BOS")
        XCTAssertTrue(day.isToday)
        XCTAssertEqual(day.leaveBy, a.departure.best.addingTimeInterval(-135 * 60))
        // Once the first leg has left, there is no leave time; the second leg becomes current once the first lands.
        let inAir = try XCTUnwrap(TodayTrip.day([a, b], now: T0.addingTimeInterval(2 * 3600)))
        XCTAssertNil(inAir.leaveBy)
        let between = try XCTUnwrap(TodayTrip.day([a, b], now: a.arrival.scheduled.addingTimeInterval(30 * 60)))
        XCTAssertEqual(between.currentIndex, 1)
        XCTAssertNil(TodayTrip.day([], now: T0))
    }

    func testNextTripOnALaterDayIsNotToday() throws {
        let f = flight("HY 1", SFO, ORD, dep: T0.addingTimeInterval(3 * 86400))
        XCTAssertFalse(try XCTUnwrap(TodayTrip.day([f], now: T0)).isToday)
    }
}

// MARK: - Latest print

final class PrintSketchTests: XCTestCase {

    func testEligibilityMatchesTheAppsPrints() {
        var landedJustNow = leaving("A 2", inHours: -8.1)     // touched down a few minutes ago
        landedJustNow.arrival.runway = T0.addingTimeInterval(-5 * 60)
        var cancelled = leaving("A 5", inHours: -20)
        cancelled.phase = .cancelled
        let cases = [leaving("A 1", inHours: -12), landedJustNow, leaving("A 3", inHours: -2),
                     leaving("A 4", inHours: -12, friend: "Dana"), cancelled, leaving("A 6", inHours: 5)]
        for f in cases {
            XCTAssertEqual(PrintSketch.isEligible(f, now: T0), ContrailPrint.isEligible(f, now: T0), f.number)
        }
        XCTAssertTrue(PrintSketch.isEligible(cases[0], now: T0))
        XCTAssertFalse(PrintSketch.isEligible(cases[2], now: T0))
    }

    func testNewestIsYourLatestFinishedFlight() throws {
        let older = leaving("A 1", inHours: -60)
        let newer = leaving("A 2", inHours: -12)
        let flying = leaving("A 3", inHours: -2)
        let friends = leaving("A 4", inHours: -11, friend: "Dana")
        let s = try XCTUnwrap(PrintSketch.newest([older, flying, friends, newer], now: T0))
        XCTAssertEqual(s.flightID, newer.id)
        XCTAssertEqual(s.sealNumber, 2)
        XCTAssertEqual(s.sealLabel, "0002")
        XCTAssertEqual(s.sealNumber, ContrailPrint.sealNumber(for: newer, among: [older, flying, friends, newer]))
        XCTAssertNil(PrintSketch.newest([flying, friends], now: T0))
    }

    func testShapeMatchesTheAppsPrint() {
        let f = flight("BA 117", LHR, JFK, dep: iso("2026-05-30T10:00:00Z"), block: 8)
        let sketch = PrintSketch.make(for: f, among: [f])
        let print = ContrailPrint.make(for: f)
        XCTAssertEqual(sketch.points.count, PrintSketch.pathSegments + 1)
        XCTAssertEqual(print.points.count, ContrailPrint.pathSegments + 1)
        let step = ContrailPrint.pathSegments / PrintSketch.pathSegments
        for (i, p) in sketch.points.enumerated() {
            XCTAssertEqual(p.x, print.points[i * step].x, accuracy: 0.01)
            XCTAssertEqual(p.y, print.points[i * step].y, accuracy: 0.01)
        }
        XCTAssertLessThan(sketch.points[0].x, sketch.points[sketch.points.count - 1].x)   // departure on the left
        XCTAssertEqual(sketch.skies.count, PrintSketch.sampleCount)
        XCTAssertEqual(sketch.fromCode, "LHR")
        XCTAssertEqual(sketch.toCode, "JFK")
    }

    func testSkyBandsAndLoops() {
        XCTAssertEqual(PrintSketch.Sky.band(elevation: -20), .night)
        XCTAssertEqual(PrintSketch.Sky.band(elevation: -5), .twilight)
        XCTAssertEqual(PrintSketch.Sky.band(elevation: 3), .golden)
        XCTAssertEqual(PrintSketch.Sky.band(elevation: 30), .day)
        for sky in PrintSketch.Sky.allCases {
            XCTAssertEqual(sky.rawValue, PrintSky.band(elevation: sky == .night ? -20 : sky == .twilight ? -5 : sky == .golden ? 3 : 30).rawValue)
        }
        var late = leaving("A 1", inHours: -12)
        late.departure.revised = late.departure.scheduled.addingTimeInterval(65 * 60)
        XCTAssertEqual(PrintSketch.make(for: late, among: [late]).loops, 2)
        late.departure.revised = late.departure.scheduled.addingTimeInterval(300 * 60)
        XCTAssertEqual(PrintSketch.make(for: late, among: [late]).loops, 4)
    }

    func testCornerInkFollowsTheSkyUnderIt() {
        let f = flight("BA 117", LHR, JFK, dep: iso("2026-05-30T10:00:00Z"), block: 8)
        var s = PrintSketch.make(for: f, among: [f])
        s.skies = [.night, .night, .twilight, .golden, .day]
        XCTAssertEqual(s.departureSky, .night)
        XCTAssertEqual(s.landingSky, .day)
        XCTAssertEqual(s.sky(at: 0), .night)
        XCTAssertEqual(s.sky(at: 0.5), .twilight)
        XCTAssertEqual(s.sky(at: 0.7), .golden)
        XCTAssertEqual(s.sky(at: 1), .day)
        XCTAssertEqual(s.sky(at: -1), .night)       // clamped
        XCTAssertEqual(s.sky(at: 2), .day)
        // The route on the night half gets white ink; the date on the day half gets navy.
        XCTAssertFalse(s.departureSky.inkIsDark)
        XCTAssertTrue(s.landingSky.inkIsDark)
        s.skies = [.golden]
        XCTAssertEqual(s.sky(at: 0.9), .golden)
        s.skies = []
        XCTAssertEqual(s.sky(at: 0.5), .night)
        XCTAssertEqual(s.departureSky, .night)
    }

    func testNextChangeIsWhenTheNextFlightIsReady() {
        let flying = leaving("A 1", inHours: -2)      // lands at T0 + 6h
        XCTAssertEqual(PrintSketch.nextChange([flying], now: T0), T0.addingTimeInterval(6 * 3600))
        let soon = leaving("A 2", inHours: -7)         // at the gate at T0 + 1h
        XCTAssertEqual(PrintSketch.nextChange([flying, soon], now: T0), soon.arrival.best)
        XCTAssertEqual(PrintSketch.nextChange([], now: T0), T0.addingTimeInterval(6 * 3600))
    }
}

// MARK: - Show my gate control

final class GateGlanceTests: XCTestCase {

    func testNoFlight() {
        let g = GateGlance.current(flights: [], now: T0)
        XCTAssertEqual(g.value, "")
        XCTAssertNil(g.flightID)
        XCTAssertEqual(g.caption, "No upcoming flights")
    }

    func testDepartureGateIsTheValue() {
        var f = leaving("BA 117", inHours: 2)
        f.departure.gate = "B32"
        let g = GateGlance.current(flights: [f], now: T0)
        XCTAssertEqual(g.value, "B32")
        XCTAssertEqual(g.caption, "BA 117 · LHR → JFK")
        XCTAssertEqual(g.flightID, f.id)
        XCTAssertFalse(g.changed)
    }

    func testRecentGateChangeIsFlagged() {
        var f = leaving("BA 117", inHours: 2)
        f.departure.gate = "B40"
        f.gateLog = [GateSighting(side: "dep", gate: "B32", norm: "B32", at: T0.addingTimeInterval(-3600)),
                     GateSighting(side: "dep", gate: "B40", norm: "B40", at: T0.addingTimeInterval(-10 * 60))]
        let g = GateGlance.current(flights: [f], now: T0)
        XCTAssertTrue(g.changed)
        XCTAssertEqual(g.value, "B40")
        XCTAssertTrue(g.caption.contains("gate changed"), g.caption)
        // An hour later it's just the gate again.
        XCTAssertFalse(GateGlance.current(flights: [f], now: T0.addingTimeInterval(3600)).changed)
    }

    func testNoGateYetAndArrivalGateInTheAir() {
        let f = leaving("BA 117", inHours: 2)
        XCTAssertEqual(GateGlance.current(flights: [f], now: T0).value, "–")
        var air = leaving("BA 117", inHours: -2)
        air.arrival.gate = "7"
        let g = GateGlance.current(flights: [air], now: T0)
        XCTAssertEqual(g.value, "7")
        XCTAssertEqual(g.symbol, "airplane.arrival")
        XCTAssertTrue(g.caption.contains("JFK"), g.caption)
    }
}
