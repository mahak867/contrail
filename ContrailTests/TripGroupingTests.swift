import XCTest
import CoreGraphics
@testable import Contrail

private func airport(_ code: String, _ city: String, _ lat: Double, _ lon: Double) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: city, country: "", lat: lat, lon: lon, tz: "UTC")
}

private let LHR = airport("LHR", "London", 51.47, -0.4543)
private let JFK = airport("JFK", "New York", 40.6398, -73.7789)
private let EWR = airport("EWR", "Newark", 40.6925, -74.1687)
private let BOS = airport("BOS", "Boston", 42.3656, -71.0096)
private let HND = airport("HND", "Tokyo", 35.5494, 139.7798)
private let SFO = airport("SFO", "San Francisco", 37.6213, -122.379)
private let ORD = airport("ORD", "Chicago", 41.9742, -87.9073)
private let SYD = airport("SYD", "Sydney", -33.9399, 151.1753)
private let SIN = airport("SIN", "Singapore", 1.3644, 103.9915)

private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
private let H: TimeInterval = 3600

private func leg(_ number: String, _ a: AirportRef, _ b: AirportRef, dep hours: Double, block: Double = 2, friend: String? = nil) -> Flight {
    let dep = t0.addingTimeInterval(hours * H)
    var f = Flight(number: number, airlineName: "Test", airlineIATA: "TT",
                   departure: FlightEndpoint(airport: a, scheduled: dep),
                   arrival: FlightEndpoint(airport: b, scheduled: dep.addingTimeInterval(block * H)))
    f.friendName = friend
    return f
}

final class TripGroupingTests: XCTestCase {
    func testConnectionAndReturnWithinTwoDaysIsOneTrip() {
        let out = leg("VL 1", LHR, JFK, dep: 0, block: 8)
        let on = leg("VL 2", JFK, HND, dep: 10, block: 14)
        let trips = TripGrouping.trips([on, out])
        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(trips[0].legs.map(\.number), ["VL 1", "VL 2"])
        XCTAssertEqual(trips[0].route, "LHR → JFK → HND")
        XCTAssertEqual(trips[0].doorToDoor, 24 * H)
        XCTAssertEqual(trips[0].layovers.count, 1)
        XCTAssertEqual(trips[0].layovers[0].duration, 2 * H)
        XCTAssertEqual(trips[0].layovers[0].airport.code, "JFK")
        XCTAssertFalse(trips[0].layovers[0].changesAirport)
        XCTAssertEqual(trips[0].destination.code, "HND")
        XCTAssertEqual(trips[0].cities, ["New York", "Tokyo"])
    }

    func testGapLongerThanTwoDaysStartsANewTrip() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8)
        let b = leg("B", JFK, LHR, dep: 8 + 49, block: 7)
        XCTAssertEqual(TripGrouping.trips([a, b]).count, 2)
        let c = leg("C", JFK, LHR, dep: 8 + 47, block: 7)
        XCTAssertEqual(TripGrouping.trips([a, c]).count, 1, "same 48 h rule as TripOverview")
    }

    func testRoundTripNamesTheFarthestStop() {
        let trips = TripGrouping.trips([leg("A", LHR, JFK, dep: 0, block: 8), leg("B", JFK, LHR, dep: 30, block: 7)])
        XCTAssertEqual(trips.count, 1)
        XCTAssertTrue(trips[0].isRoundTrip)
        XCTAssertEqual(trips[0].destination.code, "JFK")
    }

    func testNearbyAirportOpenJawStaysOneTripButFarAwayDoesNot() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8)
        let bos = leg("B", BOS, LHR, dep: 20, block: 7)
        let t = TripGrouping.trips([a, bos])
        XCTAssertEqual(t.count, 1, "JFK and Boston are close enough to cross by road")
        XCTAssertTrue(t[0].layovers[0].changesAirport)
        let sfo = leg("C", SFO, LHR, dep: 20, block: 10)
        XCTAssertEqual(TripGrouping.trips([a, sfo]).count, 2, "nobody gets from New York to San Francisco on the ground in a layover")
    }

    func testOverlappingFlightsAreKeptApartAndTheRightConnectionWins() {
        // Two journeys at once (the demo data has this): the Chicago leg must follow the San Francisco one.
        let sinSyd = leg("CB 907", SIN, SYD, dep: -10, block: 8)
        let lhrJfk = leg("VL 12", LHR, JFK, dep: -3, block: 7.5)
        let sfoOrd = leg("HY 431", SFO, ORD, dep: 1, block: 4.5)
        let ordLhr = leg("HY 88", ORD, LHR, dep: 7, block: 8)
        let jfkHnd = leg("VL 3", JFK, HND, dep: 26, block: 14)
        let trips = TripGrouping.trips([sinSyd, lhrJfk, sfoOrd, ordLhr, jfkHnd])
        XCTAssertEqual(trips.map { $0.legs.map(\.number) }, [["CB 907"], ["VL 12", "VL 3"], ["HY 431", "HY 88"]])
    }

    func testSameAirportBeatsAShorterGap() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8)       // lands JFK at 8
        let b = leg("B", BOS, EWR, dep: 3, block: 7)       // lands at Newark, next to JFK, at 10
        let c = leg("C", JFK, ORD, dep: 11, block: 3)      // leaves JFK at 11: belongs after A, though B landed later nearby
        let trips = TripGrouping.trips([a, b, c])
        XCTAssertEqual(trips.first { $0.legs.contains { $0.number == "C" } }?.legs.map(\.number), ["A", "C"])
    }

    func testFriendsFlightsAreLeftOut() {
        let mine = leg("A", LHR, JFK, dep: 0, block: 8)
        let theirs = leg("B", JFK, HND, dep: 10, block: 14, friend: "Sam")
        let trips = TripGrouping.trips([mine, theirs])
        XCTAssertEqual(trips.map { $0.legs.count }, [1])
    }

    func testCurrentLegIsTheFirstNotYetAtTheGate() {
        let trips = TripGrouping.trips([leg("A", LHR, JFK, dep: 0, block: 8), leg("B", JFK, HND, dep: 10, block: 14)])
        let t = trips[0]
        XCTAssertEqual(t.currentIndex(now: t0.addingTimeInterval(-H)), 0)
        XCTAssertEqual(t.currentIndex(now: t0.addingTimeInterval(9 * H)), 1)
        XCTAssertEqual(t.currentIndex(now: t0.addingTimeInterval(40 * H)), 1)
        XCTAssertTrue(t.isPast(now: t0.addingTimeInterval(40 * H)))
        XCTAssertFalse(t.isPast(now: t0.addingTimeInterval(20 * H)))
    }

    // MARK: Overrides

    func testSplitStartsANewTripAtThatLeg() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8), b = leg("B", JFK, HND, dep: 10, block: 14)
        var o = TripOverrides()
        o.split(before: b.id)
        XCTAssertEqual(TripGrouping.trips([a, b], overrides: o).count, 2)
    }

    func testJoinLinksTripsWhateverTheGap() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8), b = leg("B", SFO, HND, dep: 200, block: 11)
        var trips = TripGrouping.trips([a, b])
        XCTAssertEqual(trips.count, 2)
        let anchor = TripGrouping.joinAnchor(earlier: trips[0], later: trips[1])
        XCTAssertEqual(anchor, a.id)
        var o = TripOverrides()
        o.join(b.id, to: a.id)
        trips = TripGrouping.trips([a, b], overrides: o)
        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(trips[0].legs.map(\.number), ["A", "B"])
        // Splitting again undoes the join.
        o.split(before: b.id)
        XCTAssertEqual(TripGrouping.trips([a, b], overrides: o).count, 2)
        XCTAssertNil(o.joins[b.id.uuidString])
    }

    func testRenameAndReset() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8), b = leg("B", JFK, HND, dep: 10, block: 14)
        var o = TripOverrides()
        let trip = TripGrouping.trips([a, b])[0]
        o.rename(trip, to: "  Spring in Japan  ")
        XCTAssertEqual(TripGrouping.trips([a, b], overrides: o)[0].customName, "Spring in Japan")
        XCTAssertTrue(o.touches(trip))
        o.rename(trip, to: "   ")
        XCTAssertNil(TripGrouping.trips([a, b], overrides: o)[0].customName, "an empty name goes back to the automatic one")
        o.rename(trip, to: String(repeating: "x", count: 100))
        XCTAssertEqual(o.names[a.id.uuidString]?.count, TripOverrides.maxNameLength)
        o.split(before: b.id)
        o.reset(trip)
        XCTAssertTrue(o.isEmpty)
    }

    func testNameStaysWhenAnEarlierLegJoins() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8), b = leg("B", JFK, HND, dep: 10, block: 14)
        var o = TripOverrides()
        o.rename(TripGrouping.trips([b])[0], to: "Tokyo")
        XCTAssertEqual(TripGrouping.trips([a, b], overrides: o)[0].customName, "Tokyo")
    }

    func testOverridesRoundTripThroughJSONAndPrune() throws {
        let a = leg("A", LHR, JFK, dep: 0, block: 8), b = leg("B", JFK, HND, dep: 10, block: 14)
        var o = TripOverrides()
        o.rename(TripGrouping.trips([a, b])[0], to: "Trip")
        o.split(before: b.id)
        o.join(UUID(), to: a.id)
        let back = try JSONDecoder().decode(TripOverrides.self, from: JSONEncoder().encode(o))
        XCTAssertEqual(back, o)
        let pruned = o.pruned(keeping: [a.id, b.id])
        XCTAssertTrue(pruned.joins.isEmpty, "the joined flight no longer exists")
        XCTAssertEqual(pruned.splitBefore, [b.id.uuidString])
        // A broken part loses only itself.
        let partial = try JSONDecoder().decode(TripOverrides.self, from: Data(#"{"names":{"x":"Y"},"joins":7}"#.utf8))
        XCTAssertEqual(partial.names, ["x": "Y"])
        XCTAssertTrue(partial.joins.isEmpty)
    }

    // MARK: My Flights sections

    func testSectionsGroupTripLegsAtTheFirstLegsPlace() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8)
        let x = leg("X", SIN, SYD, dep: 1, block: 8)
        let b = leg("B", JFK, HND, dep: 10, block: 14)
        let trips = TripGrouping.trips([a, x, b])
        let sections = TripGrouping.sections(visible: [a, x, b], trips: trips)
        XCTAssertEqual(sections.count, 2)
        guard case .trip(let t, let legs) = sections[0] else { return XCTFail("trip first") }
        XCTAssertEqual(t.legs.map(\.number), ["A", "B"])
        XCTAssertEqual(legs.map(\.number), ["A", "B"])
        XCTAssertEqual(sections[1], .single(x))
    }

    func testSectionsShowOnlyVisibleLegsOfATrip() {
        let a = leg("A", LHR, JFK, dep: 0, block: 8), b = leg("B", JFK, HND, dep: 10, block: 14)
        let trips = TripGrouping.trips([a, b])
        let sections = TripGrouping.sections(visible: [b], trips: trips)
        guard case .trip(let t, let legs) = sections.first else { return XCTFail("trip expected") }
        XCTAssertEqual(t.legs.count, 2, "the header still describes the whole trip")
        XCTAssertEqual(legs.map(\.number), ["B"])
        XCTAssertTrue(TripGrouping.sections(visible: [a], trips: TripGrouping.trips([a])).allSatisfy { if case .single = $0 { return true } else { return false } })
    }

    // MARK: Words and sketch

    func testTripTextNamesAndSummaries() {
        let trips = TripGrouping.trips([leg("A", LHR, JFK, dep: 0, block: 8), leg("B", JFK, HND, dep: 10, block: 14)])
        XCTAssertTrue(TripText.name(trips[0]).contains("Tokyo"))
        XCTAssertNotNil(TripText.layovers(trips[0]))
        XCTAssertTrue(TripText.layovers(trips[0])!.contains("New York"))
        XCTAssertFalse(TripText.spoken(trips[0], now: t0).isEmpty)
        let single = TripGrouping.trips([leg("A", LHR, JFK, dep: 0, block: 8)])[0]
        XCTAssertNil(TripText.layovers(single))
    }

    func testSketchFitsTheBoxAndKeepsDateLineRoutesTogether() {
        let size = CGSize(width: 300, height: 120)
        let l = TripSketch.layout([leg("A", HND, SFO, dep: 0, block: 10)], in: size, inset: 10)
        XCTAssertEqual(l.stops.map(\.code), ["HND", "SFO"])
        let pts = l.legs.flatMap { $0 }
        XCTAssertTrue(pts.allSatisfy { $0.x >= 9.9 && $0.x <= 290.1 && $0.y >= 9.9 && $0.y <= 110.1 })
        // No jump across the whole box between neighbouring points (the date line is crossed smoothly).
        for path in l.legs {
            for (p, q) in zip(path, path.dropFirst()) { XCTAssertLessThan(abs(p.x - q.x), 60) }
        }
        XCTAssertEqual(TripSketch.wrap(350), -10)
        XCTAssertEqual(TripSketch.wrap(-190), 170)
        XCTAssertTrue(TripSketch.layout([], in: size).legs.isEmpty)
    }

    func testSketchPutsACodeBelowItsDotWhereTheLinesComeInFromAbove() {
        // An arc down into a valley, then up again: the valley's code goes below, the high stops keep theirs above.
        let first: [CGPoint] = [CGPoint(x: 0, y: 40), CGPoint(x: 10, y: 20), CGPoint(x: 20, y: 10), CGPoint(x: 30, y: 20), CGPoint(x: 40, y: 80)]
        let second: [CGPoint] = [CGPoint(x: 40, y: 80), CGPoint(x: 50, y: 60), CGPoint(x: 60, y: 55), CGPoint(x: 70, y: 60), CGPoint(x: 80, y: 90)]
        let legs = [first, second]
        XCTAssertTrue(TripSketch.labelBelow(CGPoint(x: 40, y: 80), legs: legs))
        // The first stop, where the line rises away from the dot, puts its code below too.
        XCTAssertTrue(TripSketch.labelBelow(CGPoint(x: 0, y: 40), legs: legs))
        // A stop on a hilltop, with the line going down on both sides, keeps its code above.
        let hill: [[CGPoint]] = [[CGPoint(x: 0, y: 50), CGPoint(x: 5, y: 30), CGPoint(x: 8, y: 20), CGPoint(x: 10, y: 10)],
                                 [CGPoint(x: 10, y: 10), CGPoint(x: 12, y: 20), CGPoint(x: 15, y: 30), CGPoint(x: 20, y: 50)]]
        XCTAssertFalse(TripSketch.labelBelow(CGPoint(x: 10, y: 10), legs: hill))
        // A flat line keeps it above; a point on no leg too.
        XCTAssertFalse(TripSketch.labelBelow(CGPoint(x: 0, y: 0), legs: [[CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)]]))
        XCTAssertFalse(TripSketch.labelBelow(CGPoint(x: 99, y: 99), legs: legs))
    }

    func testSketchArrowPointsTheWayTheLastLegFlies() throws {
        // Flying right to left: the tip is left of the rest of the head and short of the last stop.
        let head = try XCTUnwrap(TripSketch.arrowhead([[CGPoint(x: 100, y: 50), CGPoint(x: 50, y: 50), CGPoint(x: 0, y: 50)]]))
        XCTAssertEqual(head.count, 3)
        XCTAssertEqual(head[0].x, 6, accuracy: 0.001)
        XCTAssertTrue(head[1].x > head[0].x && head[2].x > head[0].x)
        XCTAssertNil(TripSketch.arrowhead([]))
        XCTAssertNil(TripSketch.arrowhead([[CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 1)]]))
        // The real trip in the screenshot, London to New York to Tokyo: New York sits in a valley.
        let l = TripSketch.layout([leg("A", LHR, JFK, dep: 0, block: 8), leg("B", JFK, HND, dep: 30, block: 14)],
                                  in: CGSize(width: 300, height: 120), inset: 20)
        let jfk = try XCTUnwrap(l.stops.first { $0.code == "JFK" })
        XCTAssertTrue(TripSketch.labelBelow(jfk.point, legs: l.legs))
    }
}

// MARK: - Long logbooks

/// The grouping skips trips that can no longer take a leg; these check it still finds exactly the trips that looking
/// at every earlier trip for each leg finds.
final class TripGroupingLogbookTests: XCTestCase {
    private struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    /// Every earlier trip is looked at for each leg, as the grouping did before it skipped closed trips.
    private func everyTripLookedAt(_ flights: [Flight], overrides: TripOverrides, maxGap: TimeInterval = TripGrouping.maxGap) -> [[UUID]] {
        let mine = flights.filter { !$0.isFriend }
            .sorted { ($0.departure.best, $0.id.uuidString) < ($1.departure.best, $1.id.uuidString) }
        var groups: [[Flight]] = []
        var groupOf: [UUID: Int] = [:]
        for f in mine {
            let key = f.id.uuidString
            var target: Int?
            if !overrides.splitBefore.contains(key) {
                if let anchor = overrides.joins[key].flatMap(UUID.init(uuidString:)), let g = groupOf[anchor] {
                    target = g
                } else {
                    var best: (index: Int, sameAirport: Bool, gap: TimeInterval)?
                    for (i, g) in groups.enumerated() {
                        guard let last = g.last, TripGrouping.linked(last, f, maxGap: maxGap) else { continue }
                        let same = last.arrival.airport.code == f.departure.airport.code
                        let gap = f.departure.best.timeIntervalSince(last.arrival.best)
                        if let b = best {
                            if (same && !b.sameAirport) || (same == b.sameAirport && gap < b.gap) { best = (i, same, gap) }
                        } else {
                            best = (i, same, gap)
                        }
                    }
                    target = best?.index
                }
            }
            if let t = target {
                groups[t].append(f)
                groupOf[f.id] = t
            } else {
                groups.append([f])
                groupOf[f.id] = groups.count - 1
            }
        }
        return groups.map { $0.map(\.id) }
    }

    private func sortedKeys(_ groups: [[UUID]]) -> [String] {
        groups.map { $0.map(\.uuidString).joined(separator: ",") }.sorted()
    }

    func testALongLogbookGroupsAsWhenEveryTripIsLookedAt() {
        let places = [LHR, JFK, EWR, BOS, HND, SFO, ORD, SYD, SIN]
        for seed in [1, 7, 42] as [UInt64] {
            var rng = SeededRandom(state: seed)
            var flights: [Flight] = []
            var hours = 0.0
            for i in 0..<400 {
                // Mostly short hops between legs, with now and then a stay of days or weeks, and some legs that overlap.
                let pause = [1.0, 3, 6, 20, 40, 47, 50, 120, 600][Int.random(in: 0..<9, using: &rng)]
                hours += Double.random(in: -1...pause, using: &rng)
                let a = places[Int.random(in: 0..<places.count, using: &rng)]
                var b = places[Int.random(in: 0..<places.count, using: &rng)]
                if b.code == a.code { b = places[(places.firstIndex { $0.code == a.code }! + 1) % places.count] }
                flights.append(leg("T \(i)", a, b, dep: hours, block: Double.random(in: 1...14, using: &rng)))
            }
            var overrides = TripOverrides()
            for _ in 0..<12 {
                overrides.splitBefore.insert(flights[Int.random(in: 0..<flights.count, using: &rng)].id.uuidString)
                let later = Int.random(in: 20..<flights.count, using: &rng)
                let earlier = later - Int.random(in: 1...15, using: &rng)
                overrides.joins[flights[later].id.uuidString] = flights[earlier].id.uuidString
            }
            let shuffled = flights.shuffled(using: &rng)
            let found = TripGrouping.trips(shuffled, overrides: overrides).map { $0.legs.map(\.id) }
            XCTAssertEqual(sortedKeys(found), sortedKeys(everyTripLookedAt(shuffled, overrides: overrides)), "seed \(seed)")
            XCTAssertEqual(found.reduce(0) { $0 + $1.count }, flights.count, "every leg in exactly one trip")
            let plain = TripGrouping.trips(shuffled).map { $0.legs.map(\.id) }
            XCTAssertEqual(sortedKeys(plain), sortedKeys(everyTripLookedAt(shuffled, overrides: TripOverrides())), "seed \(seed), no changes")
        }
    }
}
