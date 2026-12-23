import XCTest
@testable import Contrail

private func airport(_ code: String, _ lat: Double, _ lon: Double, city: String? = nil) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: city ?? code, country: "United States", lat: lat, lon: lon, tz: "America/Chicago")
}

private let SFO = airport("SFO", 37.6188, -122.3750)
private let ORD = airport("ORD", 41.9786, -87.9048, city: "Chicago")
private let MDW = airport("MDW", 41.7868, -87.7522, city: "Chicago")
private let FRA = airport("FRA", 50.0333, 8.5706)
private let start = Date(timeIntervalSince1970: 1_780_000_000)

private func flight(_ number: String, _ from: AirportRef, _ to: AirportRef, at dep: Date = start) -> Flight {
    Flight(number: number, airlineName: "Halcyon", airlineIATA: "HY",
           departure: FlightEndpoint(airport: from, scheduled: dep),
           arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(4 * 3600)))
}

/// SFO to O'Hare (gate C18, T1), then O'Hare (or `hub2`) onwards from gate M11 in T5.
private func connection(hub2: AirportRef = ORD) -> (Flight, Flight, ConnectionPlan) {
    var a = flight("HY 431", SFO, ORD)
    a.departure.terminal = "1"; a.departure.gate = "D14"
    a.arrival.terminal = "1"; a.arrival.gate = "C18"
    var b = flight("HY 88", hub2, FRA, at: a.arrival.scheduled.addingTimeInterval(95 * 60))
    b.departure.terminal = "5"; b.departure.gate = "M11"
    return (a, b, ConnectionAnalyzer.plan(a, b, citizenship: ""))
}

/// A point `meters` east of `c` along its parallel.
private func east(_ c: Coord, _ meters: Double) -> Coord {
    Coord(lat: c.lat, lon: c.lon + meters / (111_320 * cos(c.lat * .pi / 180)))
}

private func place(_ id: String, _ kind: GuidePlaceKind, _ name: String?, at c: Coord, terminal: String? = nil, airside: Bool? = nil) -> GuidePlace {
    GuidePlace(id: "node/\(id)", kind: kind, name: name, lat: c.lat, lon: c.lon, terminal: terminal, level: nil, airside: airside, openingHours: nil)
}

private let gateM11 = Coord(lat: 41.9741, lon: -87.8926)

final class AirportGuideTests: XCTestCase {
    // MARK: Tags and parsing

    func testKindsFromTags() {
        XCTAssertEqual(AirportGuide.kind(for: ["amenity": "lounge"]), .lounge)
        XCTAssertEqual(AirportGuide.kind(for: ["aeroway": "lounge"]), .lounge)
        XCTAssertEqual(AirportGuide.kind(for: ["amenity": "cafe"]), .food)
        XCTAssertEqual(AirportGuide.kind(for: ["amenity": "fast_food"]), .food)
        XCTAssertEqual(AirportGuide.kind(for: ["amenity": "pharmacy"]), .pharmacy)
        XCTAssertEqual(AirportGuide.kind(for: ["shop": "chemist"]), .pharmacy)
        XCTAssertEqual(AirportGuide.kind(for: ["healthcare": "pharmacy"]), .pharmacy)
        XCTAssertEqual(AirportGuide.kind(for: ["amenity": "device_charging_station"]), .charging)
        XCTAssertEqual(AirportGuide.kind(for: ["amenity": "place_of_worship"]), .quiet)
        XCTAssertEqual(AirportGuide.kind(for: ["room": "prayer"]), .quiet)
        // Car chargers in the garage are not phone charging.
        XCTAssertNil(AirportGuide.kind(for: ["amenity": "charging_station"]))
        XCTAssertNil(AirportGuide.kind(for: ["shop": "clothes"]))
        XCTAssertNil(AirportGuide.kind(for: [:]))
    }

    func testParseReadsNodesWaysAndTerminals() throws {
        let json = """
        {"version":0.6,"elements":[
          {"type":"node","id":1,"lat":41.97,"lon":-87.89,"tags":{"amenity":"cafe","name":"Prairie Coffee","level":"2","airside":"yes","opening_hours":"05:00-21:00"}},
          {"type":"way","id":2,"center":{"lat":41.971,"lon":-87.891},"tags":{"aeroway":"lounge","operator":"Halcyon Club","terminal":"5"}},
          {"type":"node","id":3,"lat":41.972,"lon":-87.892,"tags":{"amenity":"restaurant","airside":"no"}},
          {"type":"node","id":4,"lat":41.973,"lon":-87.893,"tags":{"shop":"clothes","name":"Not a guide place"}},
          {"type":"node","id":5,"lat":41.974,"lon":-87.894},
          {"type":"node","id":1,"lat":41.97,"lon":-87.89,"tags":{"amenity":"cafe","name":"Prairie Coffee"}},
          {"type":"way","id":9,"center":{"lat":41.9747,"lon":-87.8937},"tags":{"aeroway":"terminal","name":"Terminal 5","ref":"5"}},
          {"type":"node","id":6,"lat":41.975,"lon":-87.895,"tags":{"amenity":"fast_food","operator":"Concessions Inc"}}
        ]}
        """
        let d = try XCTUnwrap(AirportGuide.parse(Data(json.utf8)))
        XCTAssertEqual(d.places.map(\.id), ["node/1", "way/2", "node/3", "node/6"])
        let cafe = d.places[0]
        XCTAssertEqual(cafe.kind, .food)
        XCTAssertEqual(cafe.name, "Prairie Coffee")
        XCTAssertEqual(cafe.level, "2")
        XCTAssertEqual(cafe.airside, true)
        XCTAssertEqual(cafe.openingHours, "05:00-21:00")
        XCTAssertEqual(d.places[1].kind, .lounge)
        XCTAssertEqual(d.places[1].name, "Halcyon Club", "a lounge is named by its operator when it has no name")
        XCTAssertEqual(d.places[1].terminal, "5")
        XCTAssertEqual(d.places[1].lat, 41.971, accuracy: 1e-9)
        XCTAssertNil(d.places[2].name)
        XCTAssertEqual(d.places[2].displayName, GuidePlaceKind.food.singular)
        XCTAssertEqual(d.places[2].airside, false)
        XCTAssertNil(d.places[3].name, "a food place's operator is the concession company, not its name")
        XCTAssertEqual(d.terminals, [GuideTerminal(name: "Terminal 5", ref: "5", lat: 41.9747, lon: -87.8937)])
    }

    func testParseTreatsOverpassErrorsAndJunkAsFailure() {
        let timeout = #"{"elements":[],"remark":"runtime error: Query timed out in \"query\" at line 1 after 25 seconds."}"#
        XCTAssertNil(AirportGuide.parse(Data(timeout.utf8)))
        XCTAssertNil(AirportGuide.parse(Data("<html>busy</html>".utf8)))
        // A clean empty answer is real: nothing is mapped there.
        XCTAssertEqual(AirportGuide.parse(Data(#"{"elements":[]}"#.utf8)), GuideData(places: [], terminals: []))
    }

    func testQueryLooksNearGatesAndTerminalsOnly() {
        let q = AirportGuide.overpassQuery(near: Coord(lat: 41.9786, lon: -87.9048))
        XCTAssertTrue(q.hasPrefix("[out:json][timeout:25];"))
        XCTAssertTrue(q.contains("(around:4000,41.97860,-87.90480)"))
        XCTAssertTrue(q.contains("(around:4000,41.97860,-87.90480);)->.anchors;"))
        XCTAssertTrue(q.contains(";)->.places;"))
        XCTAssertFalse(q.contains(";;"))
        XCTAssertTrue(q.contains("(around.anchors:250)"))
        XCTAssertTrue(q.contains("device_charging_station"))
        XCTAssertTrue(q.contains(".places out center tags;"))
        XCTAssertTrue(q.hasSuffix("out center tags;"))
        // Small longitudes are written out, never in exponent form.
        XCTAssertTrue(AirportGuide.overpassQuery(near: Coord(lat: 51.47, lon: -0.00001)).contains("51.47000,-0.00001"))
    }

    // MARK: Stops

    func testPlainFlightHasDepartureAndArrival() {
        var f = flight("HY 1", SFO, ORD)
        f.departure.terminal = "2"; f.departure.gate = "D10"; f.arrival.gate = "B4"
        let s = AirportGuide.stops(for: f, before: nil, after: nil)
        XCTAssertEqual(s.map(\.role), [.departure, .arrival])
        XCTAssertEqual(s[0].gate, "D10")
        XCTAssertEqual(s[0].terminal, "2")
        XCTAssertEqual(s[1].gate, "B4")
        XCTAssertNil(s[1].fromGate)
    }

    func testConnectionAfterUsesTheNextFlightsGateAndYourArrivalGate() {
        let (a, b, plan) = connection()
        let s = AirportGuide.stops(for: a, before: nil, after: plan)
        XCTAssertEqual(s.map(\.role), [.departure, .connection])
        XCTAssertEqual(s[1].airport.code, "ORD")
        XCTAssertEqual(s[1].gate, "M11")
        XCTAssertEqual(s[1].terminal, "5")
        XCTAssertEqual(s[1].fromGate, "C18")
        XCTAssertEqual(s[1].fromTerminal, "1")
        // The second leg sees the same connection as its departure.
        let s2 = AirportGuide.stops(for: b, before: plan, after: nil)
        XCTAssertEqual(s2.map(\.role), [.connection, .arrival])
        XCTAssertEqual(s2[0].gate, "M11")
        XCTAssertEqual(s2[0].fromGate, "C18")
    }

    func testConnectionToAnotherAirportIsAPlainArrival() {
        let (a, _, plan) = connection(hub2: MDW)
        XCTAssertTrue(plan.differentAirport)
        XCTAssertEqual(AirportGuide.stops(for: a, before: nil, after: plan).map(\.role), [.departure, .arrival])
    }

    func testAirportWithoutAPositionIsLeftOut() {
        let nowhere = AirportRef(iata: "XXX", icao: "", name: "X", city: "X", country: "", lat: 0, lon: 0, tz: "UTC")
        XCTAssertEqual(AirportGuide.stops(for: flight("HY 2", SFO, nowhere), before: nil, after: nil).map(\.role), [.departure])
    }

    func testLooksUpOnlyInTheWeekBeforeTheFlight() {
        let f = flight("HY 3", SFO, ORD)
        XCTAssertFalse(AirportGuide.shouldLoad(f, now: start.addingTimeInterval(-8 * 24 * 3600)))
        XCTAssertTrue(AirportGuide.shouldLoad(f, now: start.addingTimeInterval(-6 * 24 * 3600)))
        XCTAssertTrue(AirportGuide.shouldLoad(f, now: start.addingTimeInterval(3600)))
    }

    // MARK: Security and walks

    func testSecurityIsTheTerminalBuildingThenTheMiddleOfItsGates() {
        let t5 = GuideTerminal(name: "Terminal 5", ref: nil, lat: 41.9747, lon: -87.8937)
        let t1 = GuideTerminal(name: "Terminal 1", ref: "T1", lat: 41.98, lon: -87.905)
        XCTAssertEqual(AirportGuide.securityPoint(terminal: "5", terminals: [t1, t5], gates: []), t5.coordinate)
        XCTAssertEqual(AirportGuide.securityPoint(terminal: "Terminal 1", terminals: [t1, t5], gates: []), t1.coordinate)
        let gates = [GateRecord(ref: "M1", terminal: "5", lat: 41.97, lon: -87.89), GateRecord(ref: "M3", terminal: "5", lat: 41.98, lon: -87.88)]
        let mid = AirportGuide.securityPoint(terminal: "5", terminals: [], gates: gates)
        XCTAssertEqual(mid?.lat ?? 0, 41.975, accuracy: 1e-9)
        XCTAssertEqual(mid?.lon ?? 0, -87.885, accuracy: 1e-9)
        // No terminal known: only a lone terminal building can be meant.
        XCTAssertEqual(AirportGuide.securityPoint(terminal: nil, terminals: [t5], gates: gates), t5.coordinate)
        XCTAssertNil(AirportGuide.securityPoint(terminal: nil, terminals: [t1, t5], gates: gates))
    }

    func testWalkPerRole() {
        let gate = gateM11, other = east(gateM11, 600)
        let conn = AirportGuide.Stop(role: .connection, airport: ORD, terminal: "5", gate: "M11", fromGate: "C18", fromTerminal: "1")
        let w = AirportGuide.walk(conn, gate: gate, fromGate: other, security: nil)
        XCTAssertEqual(w, GateWalk.estimate(from: other, to: gate, terminalChange: true))
        XCTAssertNil(AirportGuide.walk(conn, gate: gate, fromGate: nil, security: other))

        let dep = AirportGuide.Stop(role: .departure, airport: ORD, terminal: "5", gate: "M11")
        XCTAssertEqual(AirportGuide.walk(dep, gate: gate, fromGate: nil, security: other), GateWalk.estimate(from: other, to: gate, terminalChange: false))
        XCTAssertNil(AirportGuide.walk(dep, gate: nil, fromGate: nil, security: other))

        let arr = AirportGuide.Stop(role: .arrival, airport: ORD, terminal: "5", gate: "M11")
        XCTAssertNil(AirportGuide.walk(arr, gate: gate, fromGate: other, security: other))
        XCTAssertFalse(AirportGuide.terminalsDiffer("T5", "5"))
        XCTAssertFalse(AirportGuide.terminalsDiffer(nil, "5"))
    }

    // MARK: Ranking

    func testNearestFirstWithUnreachablePlacesAfter() {
        let places = [
            place("far", .food, "Far Grill", at: east(gateM11, 400), terminal: "5"),
            place("near", .food, "Near Coffee", at: east(gateM11, 60), terminal: "5"),
            place("t1", .food, "Other Terminal Pizza", at: east(gateM11, 30), terminal: "1"),
            place("land", .food, "Landside Bagels", at: east(gateM11, 20), airside: false),
            place("mid", .lounge, "Club", at: east(gateM11, 150)),
        ]
        let r = AirportGuide.rank(places, from: gateM11, terminal: "5", flyingOut: true)
        XCTAssertEqual(r.map(\.place.id), ["node/near", "node/mid", "node/far", "node/land", "node/t1"])
        XCTAssertTrue(r[3].beforeSecurity)
        XCTAssertTrue(r[4].otherTerminal)
        XCTAssertEqual(r[0].minutes, GateWalk.estimate(from: gateM11, to: places[1].coordinate, terminalChange: false).minutes)

        // After landing, a place before security is just as good.
        let arriving = AirportGuide.rank(places, from: gateM11, terminal: "5", flyingOut: false)
        XCTAssertEqual(arriving.first?.place.id, "node/land")
        XCTAssertFalse(arriving.first?.beforeSecurity ?? true)

        let lounges = AirportGuide.rank(places, from: gateM11, terminal: "5", flyingOut: true, kinds: [.lounge])
        XCTAssertEqual(lounges.map(\.place.id), ["node/mid"])
    }

    func testOnePlaceMappedTwiceIsListedOnce() {
        let places = [
            place("a", .food, "Prairie Coffee", at: east(gateM11, 50)),
            place("b", .food, "prairie coffee", at: east(gateM11, 70)),
            place("c", .food, "Prairie Coffee", at: east(gateM11, 500)),
            place("d", .food, nil, at: east(gateM11, 55)),
            place("e", .food, nil, at: east(gateM11, 56)),
        ]
        let ids = AirportGuide.rank(places, from: gateM11, terminal: nil, flyingOut: true).map(\.place.id)
        XCTAssertEqual(ids, ["node/a", "node/d", "node/e", "node/c"], "same name within 40 m is one place; unnamed ones are kept")
    }

    func testPicksAreTheNearestOfEachKind() {
        let places = [
            place("f1", .food, "A", at: east(gateM11, 50)),
            place("f2", .food, "B", at: east(gateM11, 60)),
            place("l", .lounge, "Club", at: east(gateM11, 300)),
            place("p", .pharmacy, "Pharmacy", at: east(gateM11, 120)),
            place("q", .quiet, "Chapel", at: east(gateM11, 900)),
            place("c", .charging, nil, at: east(gateM11, 20), terminal: "1"),
        ]
        let r = AirportGuide.rank(places, from: gateM11, terminal: "5", flyingOut: true)
        XCTAssertEqual(AirportGuide.picks(r).map(\.place.id), ["node/f1", "node/p", "node/l"])
        XCTAssertEqual(AirportGuide.picks(r, limit: 10).map(\.place.id), ["node/f1", "node/p", "node/l", "node/q", "node/c"])
        XCTAssertEqual(AirportGuide.counts(r), [.food: 2, .lounge: 1, .pharmacy: 1, .quiet: 1, .charging: 1])
    }

    // MARK: Putting it together

    func testResolveTheSampleDepartureAtSFO() {
        let gates = [GateRecord(ref: "D14", terminal: "1", lat: 37.6170, lon: -122.3832)]
        let stop = AirportGuide.Stop(role: .departure, airport: SFO, terminal: "1", gate: "D14")
        let r = AirportGuide.resolve(stop, gates: gates, data: AirportGuideSamples.sfo)
        XCTAssertTrue(r.anchorIsGate)
        XCTAssertTrue(r.hasData)
        XCTAssertEqual(r.security, Coord(lat: 37.6155, lon: -122.3863))
        XCTAssertEqual(r.walk, GateWalk.estimate(from: Coord(lat: 37.6155, lon: -122.3863), to: gates[0].coordinate, terminalChange: false))
        XCTAssertEqual(r.places.count, AirportGuideSamples.sfo.places.count)
        XCTAssertEqual(r.places.last?.place.name, "Arrivals Café", "before security goes last when you're flying out")
        XCTAssertNil(AirportGuide.emptyLine(r))
        XCTAssertNil(AirportGuide.unmappedGateLine(r))
    }

    func testResolveWithoutDataOrGate() {
        let stop = AirportGuide.Stop(role: .departure, airport: SFO, terminal: "1", gate: "D99")
        let waiting = AirportGuide.resolve(stop, gates: [], data: nil)
        XCTAssertFalse(waiting.hasData)
        XCTAssertNil(waiting.walk)
        XCTAssertEqual(waiting.anchor, SFO.coordinate)
        XCTAssertNil(AirportGuide.emptyLine(waiting), "nothing is said about OSM before it has answered")
        XCTAssertNil(AirportGuide.unmappedGateLine(waiting))

        let empty = AirportGuide.resolve(stop, gates: [], data: GuideData(places: [], terminals: []))
        XCTAssertEqual(AirportGuide.emptyLine(empty), String(localized: "OpenStreetMap has no lounges, food or other places mapped near the gates at SFO yet."))
        XCTAssertEqual(AirportGuide.unmappedGateLine(empty), String(localized: "Gate D99 isn't on OpenStreetMap, so walks are measured from the middle of the airport."))

        let withTerminal = AirportGuide.resolve(stop, gates: [], data: AirportGuideSamples.sfo)
        XCTAssertFalse(withTerminal.anchorIsGate)
        XCTAssertEqual(withTerminal.anchor, Coord(lat: 37.6155, lon: -122.3863))
        XCTAssertEqual(AirportGuide.unmappedGateLine(withTerminal), String(localized: "Gate D99 isn't on OpenStreetMap, so walks are measured from the middle of the terminal."))
    }

    func testFrameFitsEveryPoint() {
        XCTAssertNil(AirportGuide.frame([]))
        let one = AirportGuide.frame([gateM11])
        XCTAssertEqual(one?.meters, 500)
        let two = AirportGuide.frame([gateM11, east(gateM11, 1000)])
        XCTAssertEqual(two?.meters ?? 0, 1300, accuracy: 5)
        XCTAssertEqual(two?.center.lat ?? 0, gateM11.lat, accuracy: 1e-9)
    }

    // MARK: Words

    func testLines() {
        let dep = AirportGuide.Stop(role: .departure, airport: SFO, terminal: "T1", gate: "D14")
        XCTAssertEqual(AirportGuide.roleTitle(dep), String(localized: "Leaving from SFO"))
        XCTAssertEqual(AirportGuide.roleWord(dep), String(localized: "Departure"))
        XCTAssertEqual(AirportGuide.roleWord(AirportGuide.Stop(role: .connection, airport: ORD, terminal: nil, gate: nil)),
                       String(localized: "Connection"))
        XCTAssertEqual(AirportGuide.whereLine(dep), String(localized: "Terminal 1") + " · " + String(localized: "Gate D14"))
        let noGate = AirportGuide.Stop(role: .arrival, airport: ORD, terminal: nil, gate: nil)
        XCTAssertEqual(AirportGuide.whereLine(noGate), String(localized: "Gate not published yet"))

        let short = GateWalk.estimate(from: gateM11, to: east(gateM11, 300), terminalChange: false)
        XCTAssertEqual(AirportGuide.walkLine(short, stop: dep), String(localized: "About \(short.minutes) min walk from security to gate D14"))
        let conn = AirportGuide.Stop(role: .connection, airport: ORD, terminal: "5", gate: "M11", fromGate: "C18", fromTerminal: "1")
        let far = GateWalk.estimate(from: gateM11, to: east(gateM11, 2_000), terminalChange: true)
        XCTAssertEqual(AirportGuide.walkLine(far, stop: conn), String(localized: "About \(far.minutes) min from gate C18 to gate M11, likely by train or walkway"))
    }

    func testDetailLineSaysWhyAPlaceIsLower() {
        var p = place("x", .lounge, "Club", at: gateM11, terminal: "1", airside: false)
        p.level = "3"
        let r = AirportGuide.RankedPlace(place: p, walkMeters: 100, minutes: 2, beforeSecurity: true, otherTerminal: true)
        XCTAssertEqual(AirportGuide.detailLine(r), [String(localized: "Lounge"), String(localized: "Level 3"),
                                                   String(localized: "In Terminal 1"), String(localized: "Before security")].joined(separator: " · "))
        let unnamed = AirportGuide.RankedPlace(place: place("y", .charging, nil, at: gateM11), walkMeters: 10, minutes: 2, beforeSecurity: false, otherTerminal: false)
        XCTAssertEqual(AirportGuide.detailLine(unnamed), "", "an unnamed place already shows its kind as its name")
    }

    func testOpeningHoursFollowThePhonesClock() {
        let open = AirportGuide.clockTime(hour: 5, minute: 0), close = AirportGuide.clockTime(hour: 23, minute: 30)
        XCTAssertEqual(AirportGuide.hoursText("05:00-23:30"), "\(open)\u{2013}\(close)")
        XCTAssertEqual(AirportGuide.hoursText("24/7"), String(localized: "Open 24 hours"))
        XCTAssertEqual(AirportGuide.hoursText("Mo-Fr 06:00-20:00"),
                       "Mo\u{2013}Fr \(AirportGuide.clockTime(hour: 6, minute: 0))\u{2013}\(AirportGuide.clockTime(hour: 20, minute: 0))")
        XCTAssertEqual(AirportGuide.clockTime(hour: 0, minute: 0), AirportGuide.hoursText("24:00"))
        XCTAssertEqual(AirportGuide.hoursText("closed"), "closed")
        var p = place("z", .food, "Cafe", at: gateM11)
        p.openingHours = "04:30-22:00"
        let r = AirportGuide.RankedPlace(place: p, walkMeters: 50, minutes: 1, beforeSecurity: false, otherTerminal: false)
        XCTAssertFalse(AirportGuide.detailLine(r).contains("04:30-22:00"))
        XCTAssertTrue(AirportGuide.detailLine(r).contains(AirportGuide.clockTime(hour: 22, minute: 0)))
    }

    // MARK: Cache rules

    func testCacheAsksAtMostOncePerDay() {
        let data = GuideData(places: [place("a", .food, "A", at: gateM11)], terminals: [])
        let empty = GuideData(places: [], terminals: [])
        typealias P = AirportPlaces.Policy
        let day: TimeInterval = 24 * 3600
        XCTAssertEqual(P.decide(nil, now: start), .fetch)
        // A fresh answer is used for a week.
        let fresh = AirportPlaces.CacheFile(attempted: start, fetched: start, data: data)
        XCTAssertEqual(P.decide(fresh, now: start.addingTimeInterval(6 * day)), .cached(data))
        XCTAssertEqual(P.decide(fresh, now: start.addingTimeInterval(8 * day)), .fetch)
        // An empty answer only for a day.
        let none = AirportPlaces.CacheFile(attempted: start, fetched: start, data: empty)
        XCTAssertEqual(P.decide(none, now: start.addingTimeInterval(0.5 * day)), .cached(empty))
        XCTAssertEqual(P.decide(none, now: start.addingTimeInterval(1.5 * day)), .fetch)
        // A failed attempt today: the old answer, however old, or nothing; never a second request.
        let stale = AirportPlaces.CacheFile(attempted: start.addingTimeInterval(20 * day), fetched: start, data: data)
        XCTAssertEqual(P.decide(stale, now: start.addingTimeInterval(20.5 * day)), .cached(data))
        let failed = AirportPlaces.CacheFile(attempted: start, fetched: nil, data: nil)
        XCTAssertEqual(P.decide(failed, now: start.addingTimeInterval(0.9 * day)), .failed)
        XCTAssertEqual(P.decide(failed, now: start.addingTimeInterval(1.1 * day)), .fetch)
    }

    func testRecordKeepsTheOldAnswerWhenARequestFails() {
        let data = GuideData(places: [place("a", .food, "A", at: gateM11)], terminals: [])
        let old = AirportPlaces.CacheFile(attempted: start, fetched: start, data: data)
        let later = start.addingTimeInterval(10 * 24 * 3600)
        XCTAssertEqual(AirportPlaces.Policy.record(old, answer: nil, now: later),
                       AirportPlaces.CacheFile(attempted: later, fetched: start, data: data))
        let new = GuideData(places: [], terminals: [])
        XCTAssertEqual(AirportPlaces.Policy.record(old, answer: new, now: later),
                       AirportPlaces.CacheFile(attempted: later, fetched: later, data: new))
        XCTAssertEqual(AirportPlaces.Policy.record(nil, answer: nil, now: later), AirportPlaces.CacheFile(attempted: later))
    }

    // MARK: Detail panel

    func testGuideCardIsForYourOwnUpcomingFlights() {
        let f = flight("HY 431", SFO, ORD)
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: f).contains(.airportGuide))
        XCTAssertTrue(DetailLayout.cards(for: .landed, flight: f).contains(.airportGuide))
        XCTAssertFalse(DetailLayout.cards(for: .arrived, flight: f).contains(.airportGuide))
        var friend = f
        friend.friendName = "Sam"
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: friend).contains(.airportGuide))
        XCTAssertEqual(AccessibilityRotors.cardTitle(.airportGuide), String(localized: "Airport guide"))
    }
}
