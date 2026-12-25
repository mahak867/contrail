import XCTest
import CoreSpotlight
import UniformTypeIdentifiers
@testable import Keepsky

// MARK: - Helpers

private func place(_ code: String, city: String, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(city) airport", city: city, country: "", lat: 0, lon: 0, tz: tz)
}

private let London = place("LHR", city: "London", tz: "Europe/London")
private let NewYork = place("JFK", city: "New York", tz: "America/New_York")
private let Paris = place("CDG", city: "Paris", tz: "Europe/Paris")
private let Airports = ["LHR": London, "JFK": NewYork, "CDG": Paris]
private func lookup(_ code: String) -> AirportRef? { Airports[code] }

/// 2026-06-01 12:00 UTC.
private let Noon = ISO8601DateFormatter().date(from: "2026-06-01T12:00:00Z")!

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func trip(_ number: String = "BA 117", from: AirportRef = London, to: AirportRef = NewYork, inHours: Double,
                  block: Double = 8, friend: String? = nil) -> Flight {
    let dep = Noon.addingTimeInterval(inHours * 3600)
    var f = Flight(number: number, airlineName: "British Airways", airlineIATA: String(number.prefix(2)),
                   departure: FlightEndpoint(airport: from, scheduled: dep),
                   arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(block * 3600)))
    f.friendName = friend
    return f
}

private func privateTrip() -> Flight {
    var f = trip(inHours: 5)
    f.seat = "31K"
    f.bookingCode = "QXZ9PL"
    f.notes = "Window please, gift for Mum"
    f.cabin = "business"
    return f
}

// MARK: - Flight file (AirDrop)

final class FlightFileTests: XCTestCase {

    func testRoundTripKeepsTheFlight() throws {
        let page = URL(string: "https://keepsky.example.workers.dev/s/abc#key")!
        let f = privateTrip()
        let file = FlightFile(flight: f, sharedBy: "  Ana  ", livePage: page)
        let back = try XCTUnwrap(FlightFile.decode(file.encoded()))
        XCTAssertEqual(back, file)
        XCTAssertEqual(back.by, "Ana")
        XCTAssertEqual(back.page, page.absoluteString)

        let offer = try XCTUnwrap(back.offer(isDemo: false, airport: lookup))
        XCTAssertEqual(offer.flight.number, "BA 117")
        XCTAssertEqual(offer.flight.airlineName, "British Airways")
        XCTAssertEqual(offer.flight.airlineIATA, "BA")
        XCTAssertEqual(offer.flight.departure.airport.code, "LHR")
        XCTAssertEqual(offer.flight.arrival.airport.code, "JFK")
        XCTAssertEqual(offer.flight.departure.scheduled, f.departure.scheduled)
        XCTAssertEqual(offer.flight.arrival.scheduled, f.arrival.scheduled)
        XCTAssertEqual(offer.flight.friendName, "Ana")
        XCTAssertTrue(offer.flight.isFriend)
        XCTAssertEqual(offer.flight.source, .live)
        XCTAssertEqual(offer.livePage, page)
        XCTAssertEqual(back.offer(isDemo: true, airport: lookup)?.flight.source, .manual)
    }

    func testFileNeverCarriesSeatBookingCodeOrNotes() throws {
        let data = FlightFile(flight: privateTrip(), sharedBy: "Ana", livePage: nil).encoded()
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        for secret in ["31K", "QXZ9PL", "Window please", "business", "seat", "booking", "notes"] {
            XCTAssertFalse(text.contains(secret), "file leaks \(secret)")
        }
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["v", "number", "airline", "from", "to", "dep", "arr", "by"])
        let offer = try XCTUnwrap(FlightFile.decode(data)?.offer(isDemo: false, airport: lookup))
        XCTAssertNil(offer.flight.seat)
        XCTAssertNil(offer.flight.bookingCode)
        XCTAssertNil(offer.flight.notes)
        XCTAssertNil(offer.flight.cabin)
    }

    func testSameFlightGivesTheSameBytes() {
        let f = trip(inHours: 3)
        XCTAssertEqual(FlightFile(flight: f, sharedBy: "Ana", livePage: nil).encoded(),
                       FlightFile(flight: f, sharedBy: "Ana", livePage: nil).encoded())
    }

    func testOnlyHttpsLivePagesAreKept() {
        XCTAssertNil(FlightFile.safePage(URL(string: "http://example.com/s/abc")))
        XCTAssertNil(FlightFile.safePage(URL(string: "javascript:alert(1)")))
        XCTAssertNil(FlightFile.safePage(URL(string: "https://user:pw@example.com/s")))
        XCTAssertNil(FlightFile.safePage(URL(string: "https://example.com/" + String(repeating: "a", count: 600))))
        XCTAssertNil(FlightFile.safePage(nil))
        XCTAssertNotNil(FlightFile.safePage(URL(string: "https://example.com/s/abc#k")))

        let file = FlightFile(number: "BA 117", from: "LHR", to: "JFK", dep: 1_780_000_000, arr: 1_780_028_800,
                              page: "http://evil.example/phish")
        XCTAssertNil(file.offer(isDemo: false, airport: lookup)?.livePage)
        XCTAssertNotNil(file.offer(isDemo: false, airport: lookup))
    }

    func testUntrustedFilesAreRejected() {
        let good = FlightFile(number: "BA 117", from: "LHR", to: "JFK", dep: 1_780_000_000, arr: 1_780_028_800)
        XCTAssertNotNil(good.offer(isDemo: false, airport: lookup))

        var f = good; f.number = "not a flight"
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))
        f = good; f.number = "BA 1171234567890"
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))
        f = good; f.from = "ZZZ"
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))
        f = good; f.to = "LHR"
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))
        f = good; f.arr = f.dep
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))
        f = good; f.arr = f.dep + 30 * 3600
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))
        f = good; f.dep = .infinity
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))
        f = good; f.dep = 9e12; f.arr = 9e12 + 3600
        XCTAssertNil(f.offer(isDemo: false, airport: lookup))

        XCTAssertNil(FlightFile.decode(Data()))
        XCTAssertNil(FlightFile.decode(Data("hello".utf8)))
        XCTAssertNil(FlightFile.decode(Data(#"{"v":0,"number":"BA 117","from":"LHR","to":"JFK","dep":1,"arr":2}"#.utf8)))
        XCTAssertNil(FlightFile.decode(Data(repeating: 0x20, count: FlightFile.maxBytes + 1)))
    }

    func testNewerFilesWithExtraFieldsStillOpen() throws {
        let json = #"{"v":2,"number":"ba117","from":"lhr","to":"jfk","dep":1780000000,"arr":1780028800,"by":"Sam","gate":"B32"}"#
        let offer = try XCTUnwrap(FlightFile.decode(Data(json.utf8))?.offer(isDemo: false, airport: lookup))
        XCTAssertEqual(offer.flight.number, "BA 117")
        XCTAssertEqual(offer.flight.departure.airport.code, "LHR")
        XCTAssertNil(offer.flight.departure.gate)
    }

    func testSenderNameIsTrimmedAndCapped() throws {
        let long = String(repeating: "x", count: 80)
        let file = FlightFile(number: "BA 117", from: "LHR", to: "JFK", dep: 1_780_000_000, arr: 1_780_028_800, by: "Ana\n" + long)
        let name = try XCTUnwrap(file.offer(isDemo: false, airport: lookup)?.flight.friendName)
        XCTAssertEqual(name.count, 40)
        XCTAssertFalse(name.contains("\n"))

        let anonymous = FlightFile(number: "BA 117", from: "LHR", to: "JFK", dep: 1_780_000_000, arr: 1_780_028_800, by: "  ")
        XCTAssertEqual(anonymous.offer(isDemo: false, airport: lookup)?.flight.friendName, String(localized: "A friend"))
        XCTAssertNil(FlightFile(flight: trip(inHours: 1), sharedBy: "   ", livePage: nil).by)
    }

    func testFileNameAndType() throws {
        XCTAssertEqual(FlightFile(flight: trip(inHours: 1), sharedBy: "", livePage: nil).suggestedFileName, "BA117.keepskyflight")
        XCTAssertEqual(FlightFile(number: "/../", from: "LHR", to: "JFK", dep: 0, arr: 1).suggestedFileName, "flight.keepskyflight")
        XCTAssertTrue(FlightFile.isFlightFile(URL(fileURLWithPath: "/tmp/BA117.KEEPSKYFLIGHT")))
        XCTAssertTrue(FlightFile.isFlightFile(URL(fileURLWithPath: "/tmp/BA117.contrailflight")), "a file from the app's old name still opens")
        XCTAssertFalse(FlightFile.isFlightFile(URL(fileURLWithPath: "/tmp/booking.pdf")))
        XCTAssertEqual(UTType.keepskyFlight.identifier, "app.keepsky.flight")
        XCTAssertTrue(UTType.keepskyFlight.conforms(to: .data))
    }

    func testWriteThenReadGivesTheSameFile() throws {
        let file = FlightFile(flight: trip(inHours: 2), sharedBy: "Ana", livePage: nil)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file.write(in: dir)
        XCTAssertEqual(url.lastPathComponent, "BA117.keepskyflight")
        XCTAssertEqual(FlightFile.read(url), file)
    }

    func testOfferFindsTheSameFlightAlreadySaved() throws {
        let saved = trip(inHours: 2)
        let offer = try XCTUnwrap(FlightFile(flight: saved, sharedBy: "Ana", livePage: nil).offer(isDemo: false, airport: lookup))
        XCTAssertEqual(offer.existing(in: [trip("AF 1", from: Paris, inHours: 2), saved])?.id, saved.id)
        XCTAssertNil(offer.existing(in: [trip(inHours: 2 + 24)]))
        XCTAssertNil(offer.existing(in: [trip(from: Paris, inHours: 2)]))
        XCTAssertNil(offer.existing(in: []))
    }

    func testAirDropPrefersTheLivePage() {
        let page = URL(string: "https://keepsky.example/s/abc#k")!
        XCTAssertEqual(FlightSharePlan.airDrop(livePage: page), .link(page))
        XCTAssertEqual(FlightSharePlan.airDrop(livePage: nil), .file)
        XCTAssertEqual(FlightSharePlan.airDrop(livePage: URL(string: "http://localhost:8787/s/abc")), .file)
    }

    func testEntityCarriesAFileWithoutPrivateDetails() {
        let page = URL(string: "https://keepsky.example/s/abc#k")!
        let e = FlightEntity(flight: privateTrip(), now: Noon, sharedBy: "Ana", livePage: page)
        XCTAssertEqual(e.flightFile.number, "BA 117")
        XCTAssertEqual(e.flightFile.by, "Ana")
        XCTAssertEqual(e.flightFile.page, page.absoluteString)
        let text = String(decoding: e.flightFile.encoded(), as: UTF8.self)
        XCTAssertFalse(text.contains("31K"))
        XCTAssertFalse(text.contains("QXZ9PL"))
    }

    /// The model's first save runs inside `AppModel.shared`'s own initializer, so the Spotlight snapshot it builds has
    /// to come from the flights handed in (reading `AppModel.shared` there crashed the app at launch).
    @MainActor func testSnapshotFromHandedInFlights() {
        let flights = [trip(inHours: 5), trip("AF 11", from: Paris, to: NewYork, inHours: 30)]
        let store = FlightIntentStore.snapshot(flights: flights, sharedBy: "Ana", now: Noon)
        let entities = flights.map(store.entity(for:))
        XCTAssertEqual(entities.map(\.id), flights.map(\.id))
        XCTAssertEqual(entities.map(\.flightFile.by), ["Ana", "Ana"])
    }
}

// MARK: - Handoff

final class FlightHandoffTests: XCTestCase {

    func testUserInfoNamesTheFlight() {
        let f = trip(inHours: 2)
        let info = FlightHandoff.userInfo(for: f)
        XCTAssertEqual(info[FlightHandoff.Key.id], f.id.uuidString)
        XCTAssertEqual(info[FlightHandoff.Key.number], "BA 117")
        XCTAssertEqual(info[FlightHandoff.Key.from], "LHR")
        XCTAssertEqual(info[FlightHandoff.Key.departure], String(Int(f.departure.scheduled.timeIntervalSince1970)))
    }

    func testContinuingFindsTheFlightByIdThenByNumber() {
        let mine = trip(inHours: 2)
        let other = trip("AF 1", from: Paris, inHours: 5)
        XCTAssertEqual(FlightHandoff.flightID(from: FlightHandoff.userInfo(for: mine), in: [other, mine]), mine.id)

        // Another device saved the same flight under its own id.
        var there = mine
        there.id = UUID()
        there.departure.revised = there.departure.scheduled.addingTimeInterval(1800)
        XCTAssertEqual(FlightHandoff.flightID(from: FlightHandoff.userInfo(for: there), in: [other, mine]), mine.id)

        // Your own copy wins over a friend's on the same flight.
        let friends = trip(inHours: 2, friend: "Sam")
        XCTAssertEqual(FlightHandoff.flightID(from: FlightHandoff.userInfo(for: there), in: [friends, mine]), mine.id)
        XCTAssertEqual(FlightHandoff.flightID(from: FlightHandoff.userInfo(for: there), in: [friends]), friends.id)

        // A different day or origin is a different flight.
        XCTAssertNil(FlightHandoff.flightID(from: FlightHandoff.userInfo(for: trip(inHours: 2 + 48)), in: [mine]))
        XCTAssertNil(FlightHandoff.flightID(from: FlightHandoff.userInfo(for: trip(from: Paris, inHours: 2)), in: [mine]))
    }

    func testBrokenActivitiesOpenNothing() {
        let mine = trip(inHours: 2)
        XCTAssertNil(FlightHandoff.flightID(from: nil, in: [mine]))
        XCTAssertNil(FlightHandoff.flightID(from: [:], in: [mine]))
        XCTAssertNil(FlightHandoff.flightID(from: [FlightHandoff.Key.id: "nope"], in: [mine]))
        XCTAssertNil(FlightHandoff.flightID(from: [FlightHandoff.Key.id: UUID().uuidString], in: [mine]))
        XCTAssertNil(FlightHandoff.flightID(from: [FlightHandoff.Key.number: "BA 117", FlightHandoff.Key.from: "LHR",
                                                   FlightHandoff.Key.departure: "soon"], in: [mine]))
    }

    func testTitleAndKeywords() {
        XCTAssertEqual(FlightHandoff.title(for: trip(inHours: 1)), "BA 117 · LHR → JFK")
        XCTAssertEqual(FlightHandoff.title(for: trip(inHours: 1, friend: "Sam")), "Sam · BA 117 · LHR → JFK")
        let k = FlightHandoff.keywords(for: trip(inHours: 1))
        XCTAssertTrue(k.isSuperset(of: ["BA 117", "117", "LHR", "JFK", "London", "New York", "British Airways"]))
        XCTAssertFalse(k.contains(""))
    }

    func testActivityIsSetUpForHandoffSearchAndSiri() {
        let f = trip(inHours: 2)
        let a = NSUserActivity(activityType: FlightHandoff.activityType)
        FlightHandoff.configure(a, flight: f, livePage: URL(string: "https://keepsky.example/s/abc#k"))
        XCTAssertEqual(a.title, "BA 117 · LHR → JFK")
        XCTAssertEqual(a.userInfo?[FlightHandoff.Key.id] as? String, f.id.uuidString)
        XCTAssertEqual(a.requiredUserInfoKeys, Set(FlightHandoff.userInfo(for: f).keys))
        XCTAssertTrue(a.isEligibleForHandoff)
        XCTAssertTrue(a.isEligibleForSearch)
        XCTAssertTrue(a.isEligibleForPrediction)
        XCTAssertEqual(a.persistentIdentifier, f.id.uuidString)
        XCTAssertEqual(a.webpageURL?.host, "keepsky.example")

        let plain = NSUserActivity(activityType: FlightHandoff.activityType)
        FlightHandoff.configure(plain, flight: f, livePage: URL(string: "http://localhost/s/abc"))
        XCTAssertNil(plain.webpageURL)
    }
}

// MARK: - Spotlight

final class FlightSpotlightCardTests: XCTestCase {

    func testCardDescribesTheFlight() {
        let f = trip(inHours: 3)
        let card = FlightSpotlightCard.make(f, now: Noon)
        XCTAssertEqual(card.title, "BA 117 LHR → JFK")
        XCTAssertTrue(card.description.contains("London"))
        XCTAssertTrue(card.description.contains("New York"))
        XCTAssertTrue(card.description.hasSuffix(EfficiencyPolicy.spotlightStatus(f, now: Noon)))
        XCTAssertEqual(card.start, f.departure.best)
        XCTAssertEqual(card.end, f.arrival.best)
        XCTAssertEqual(card.keywords, ["BA 117", "117", "British Airways", "BA", "London", "New York", "LHR", "JFK"])
    }

    func testFriendsNameIsSearchableAndBlanksAreDropped() {
        var f = trip(inHours: 3, friend: "Sam")
        f.airlineName = ""
        let k = FlightSpotlightCard.make(f, now: Noon).keywords
        XCTAssertTrue(k.contains("Sam"))
        XCTAssertFalse(k.contains(""))
        XCTAssertEqual(k.count, Set(k.map { $0.lowercased() }).count)
    }

    func testCardDoesNotChangeFromMinuteToMinute() {
        let f = trip(inHours: 3)
        XCTAssertEqual(FlightSpotlightCard.make(f, now: Noon), FlightSpotlightCard.make(f, now: Noon.addingTimeInterval(60)))
    }

    func testAttributeSetCarriesTheCard() {
        let card = FlightSpotlightCard.make(trip(inHours: 3), now: Noon)
        let a = card.attributeSet()
        XCTAssertEqual(a.title, card.title)
        XCTAssertEqual(a.displayName, card.title)
        XCTAssertEqual(a.contentDescription, card.description)
        XCTAssertEqual(a.keywords, card.keywords)
        XCTAssertEqual(a.startDate, card.start)
        XCTAssertEqual(a.endDate, card.end)
    }

    func testEntityIndexesItsCard() {
        let f = trip(inHours: 3)
        let e = FlightEntity(flight: f, now: Noon)
        XCTAssertEqual(e.spotlightCard, FlightSpotlightCard.make(f, now: Noon))
        if #available(iOS 18.0, *) {
            XCTAssertEqual(e.attributeSet.title, "BA 117 LHR → JFK")
        }
    }
}

// MARK: - Siri suggestions

final class TravelDayTests: XCTestCase {

    func testOwnFlightLeavingTodayIsATravelDay() {
        XCTAssertTrue(TravelDay.isTravelDay([trip(inHours: 9)], now: Noon, calendar: utc))      // 21:00 today
        XCTAssertFalse(TravelDay.isTravelDay([trip(inHours: -6, block: 1)], now: Noon, calendar: utc))   // landed this morning
    }

    func testEarlyFlightTomorrowCountsTheEveningBefore() {
        let evening = Noon.addingTimeInterval(9 * 3600)                                           // 21:00
        XCTAssertTrue(TravelDay.isTravelDay([trip(inHours: 18)], now: evening, calendar: utc))   // 06:00 tomorrow
        XCTAssertFalse(TravelDay.isTravelDay([trip(inHours: 30)], now: evening, calendar: utc))  // 18:00 tomorrow
    }

    func testInTheAirOrJustLandedCounts() {
        XCTAssertTrue(TravelDay.isTravelDay([trip(inHours: -2)], now: Noon, calendar: utc))
        XCTAssertTrue(TravelDay.isTravelDay([trip(inHours: -8.5)], now: Noon, calendar: utc))    // in 30 min ago
        XCTAssertFalse(TravelDay.isTravelDay([trip(inHours: -11)], now: Noon, calendar: utc))    // in 3 h ago
    }

    func testFriendsCancelledAndFarOffFlightsDont() {
        XCTAssertFalse(TravelDay.isTravelDay([trip(inHours: 2, friend: "Sam")], now: Noon, calendar: utc))
        var cancelled = trip(inHours: 2)
        cancelled.phase = .cancelled
        XCTAssertFalse(TravelDay.isTravelDay([cancelled], now: Noon, calendar: utc))
        XCTAssertFalse(TravelDay.isTravelDay([trip(inHours: 72)], now: Noon, calendar: utc))
        XCTAssertFalse(TravelDay.isTravelDay([], now: Noon, calendar: utc))
    }

    func testDonatesOncePerDay() {
        let flights = [trip(inHours: 4)]
        XCTAssertEqual(TravelDay.dayKey(Noon, calendar: utc), "2026-06-01")
        XCTAssertTrue(TravelDay.shouldDonate(flights, now: Noon, lastDonatedDay: nil, calendar: utc))
        XCTAssertTrue(TravelDay.shouldDonate(flights, now: Noon, lastDonatedDay: "2026-05-31", calendar: utc))
        XCTAssertFalse(TravelDay.shouldDonate(flights, now: Noon, lastDonatedDay: "2026-06-01", calendar: utc))
        XCTAssertFalse(TravelDay.shouldDonate([trip(inHours: 72)], now: Noon, lastDonatedDay: nil, calendar: utc))
    }
}
