import XCTest
@testable import Contrail

// MARK: - Helpers

private func airport(_ code: String, _ lat: Double, _ lon: Double, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "", lat: lat, lon: lon, tz: tz)
}

private let iso: ISO8601DateFormatter = ISO8601DateFormatter()
private func date(_ s: String) -> Date { iso.date(from: s)! }

private let LHR = airport("LHR", 51.4700, -0.4543, tz: "Europe/London")
private let JFK = airport("JFK", 40.6398, -73.7789, tz: "America/New_York")

private func flight(_ number: String = "BA 117", from: AirportRef = LHR, to: AirportRef = JFK,
                    dep: Date = date("2026-06-01T10:00:00Z"), block: TimeInterval = 8 * 3600) -> Flight {
    Flight(number: number, airlineName: "Test", airlineIATA: "BA",
           departure: FlightEndpoint(airport: from, scheduled: dep),
           arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(block)))
}

// MARK: - Geodesy

final class GeoMathTests: XCTestCase {
    func testDistanceLHRtoJFK() {
        let km = GeoMath.distanceKm(LHR.coordinate, JFK.coordinate)
        XCTAssertEqual(km, 5540, accuracy: 5540 * 0.01)
    }

    func testBearingLHRtoJFK() {
        XCTAssertEqual(GeoMath.bearing(LHR.coordinate, JFK.coordinate), 288, accuracy: 1)
        XCTAssertEqual(GeoMath.bearing(Coord(lat: 0, lon: 0), Coord(lat: 10, lon: 0)), 0, accuracy: 0.01)
        XCTAssertEqual(GeoMath.bearing(Coord(lat: 0, lon: 0), Coord(lat: 0, lon: 10)), 90, accuracy: 0.01)
    }

    func testGreatCircleMidpoint() {
        let m = GeoMath.interpolate(Coord(lat: 0, lon: 0), Coord(lat: 0, lon: 90), 0.5)
        XCTAssertEqual(m.lat, 0, accuracy: 0.001)
        XCTAssertEqual(m.lon, 45, accuracy: 0.001)
        let mid = GeoMath.interpolate(LHR.coordinate, JFK.coordinate, 0.5)
        let a = GeoMath.distanceKm(LHR.coordinate, mid), b = GeoMath.distanceKm(mid, JFK.coordinate)
        XCTAssertEqual(a, b, accuracy: 1)
    }

    func testDestination() {
        let p = GeoMath.destination(from: Coord(lat: 0, lon: 0), bearingDeg: 90, distanceKm: 111.195)
        XCTAssertEqual(p.lat, 0, accuracy: 0.001)
        XCTAssertEqual(p.lon, 1, accuracy: 0.01)
    }
}

// MARK: - Gates

final class GateNormalizerTests: XCTestCase {
    func testStripsTerminalLetter() {
        XCTAssertEqual(GateNormalizer.normalize(gate: "A36", terminal: "A"), "36")
        XCTAssertEqual(GateNormalizer.normalize(gate: "36", terminal: "A"), "36")
        XCTAssertEqual(GateNormalizer.normalize(gate: "a36", terminal: "A"), "36")
    }

    func testKeepsLetterWhenTerminalDiffers() {
        XCTAssertEqual(GateNormalizer.normalize(gate: "B12", terminal: "A"), "B12")
        XCTAssertEqual(GateNormalizer.normalize(gate: "B12", terminal: nil), "B12")
        XCTAssertEqual(GateNormalizer.normalize(gate: "12", terminal: "1"), "12")
    }

    func testCleaning() {
        XCTAssertEqual(GateNormalizer.normalize(gate: "  gate b 12 ", terminal: nil), "B12")
        XCTAssertEqual(GateNormalizer.normalize(gate: "B05", terminal: nil), "B5")
        XCTAssertEqual(GateNormalizer.normalize(gate: "", terminal: nil), "")
        XCTAssertTrue(GateNormalizer.same("A36", "A", "36", "A"))
    }

    func testFlipBackWithinFifteenMinutes() {
        let t = date("2026-06-01T10:00:00Z")
        let log = [GateSighting(side: "dep", gate: "B12", norm: "B12", at: t),
                   GateSighting(side: "dep", gate: "C3", norm: "C3", at: t.addingTimeInterval(120)),
                   GateSighting(side: "dep", gate: "B12", norm: "B12", at: t.addingTimeInterval(600))]
        XCTAssertEqual(GateNormalizer.flipBack(log, side: "dep"), "C3")
        var late = log
        late[2].at = t.addingTimeInterval(120 + 20 * 60)
        XCTAssertNil(GateNormalizer.flipBack(late, side: "dep"))
    }

    func testFlipBackIsNotAlerted() {
        var old = flight()
        old.departure.gate = "B12"
        old.source = .live
        let t = Date()
        // X -> Y
        var y = old; y.departure.gate = "C3"
        let m1 = FlightReconciler.merge(old: old, new: y, now: t)
        XCTAssertEqual(FlightReconciler.diff(old: old, new: m1, now: t).filter { $0.kind == .gateChange }.count, 1)
        // Y -> X within 15 minutes
        var x = m1; x.departure.gate = "B12"
        let m2 = FlightReconciler.merge(old: m1, new: x, now: t.addingTimeInterval(300))
        let ev = FlightReconciler.diff(old: m1, new: m2, now: t.addingTimeInterval(300))
        XCTAssertTrue(ev.filter { $0.kind == .gateChange }.isEmpty)
        XCTAssertTrue(ev.contains { $0.kind == .note && $0.message.contains("briefly showed C3") })
    }
}

// MARK: - Sanity

final class FlightSanityTests: XCTestCase {
    func testPlausibleFlight() {
        XCTAssertTrue(FlightSanity.check(flight()).isEmpty)
    }

    func testArrivalBeforeDeparture() {
        XCTAssertFalse(FlightSanity.check(flight(block: -3600)).isEmpty)
    }

    func testBlockTimeBounds() {
        XCTAssertFalse(FlightSanity.check(flight(block: 10 * 60)).isEmpty)
        XCTAssertFalse(FlightSanity.check(flight(block: 23 * 3600)).isEmpty)
        XCTAssertTrue(FlightSanity.check(flight(block: 21 * 3600)).isEmpty)
    }

    func testScheduleShiftOver36Hours() {
        let old = flight()
        let wrongDay = flight(dep: old.departure.scheduled.addingTimeInterval(48 * 3600))
        XCTAssertFalse(FlightSanity.check(old: old, new: wrongDay).isEmpty)
        let nearby = flight(dep: old.departure.scheduled.addingTimeInterval(2 * 3600))
        XCTAssertTrue(FlightSanity.check(old: old, new: nearby).isEmpty)
    }

    func testMergeRejectsWrongDayAndKeepsPrevious() {
        var old = flight(); old.source = .live
        var wrong = flight(dep: old.departure.scheduled.addingTimeInterval(48 * 3600)); wrong.source = .live
        let m = FlightReconciler.merge(old: old, new: wrong)
        XCTAssertEqual(m.departure.scheduled, old.departure.scheduled)
        XCTAssertTrue(m.events.contains { $0.kind == .note })
    }
}

// MARK: - Merge rules

final class ReconcilerTests: XCTestCase {
    func testScheduledNeverOverwrittenAndGateNeverWiped() {
        var old = flight(); old.source = .live
        old.departure.gate = "B12"
        var new = flight(dep: old.departure.scheduled.addingTimeInterval(3600)); new.source = .live
        let m = FlightReconciler.merge(old: old, new: new)
        XCTAssertEqual(m.departure.scheduled, old.departure.scheduled)
        XCTAssertEqual(m.departure.revised, new.departure.scheduled)
        XCTAssertEqual(m.departure.gate, "B12")
    }

    func testActualNotInventedAndNotWiped() {
        var old = flight(); old.source = .live
        old.departure.actual = old.departure.scheduled.addingTimeInterval(600)
        var new = flight(); new.source = .live
        let m = FlightReconciler.merge(old: old, new: new)
        XCTAssertEqual(m.departure.actual, old.departure.actual)
    }

    func testCodeshareCancellationNeedsOperatingLeg() {
        var old = flight("QF 1"); old.source = .live
        var new = old
        new.phase = .cancelled; new.phaseIsReported = true; new.isCodeshared = true; new.operatingVerified = false
        XCTAssertNotEqual(FlightReconciler.merge(old: old, new: new).phase, .cancelled)
        new.operatingVerified = true
        XCTAssertEqual(FlightReconciler.merge(old: old, new: new).phase, .cancelled)
    }

    func testDiversionKeepsFiledArrival() {
        var old = flight(); old.source = .live
        var new = old
        new.arrival.airport = airport("BOS", 42.36, -71.01, tz: "America/New_York")
        new.phase = .diverted; new.phaseIsReported = true
        let m = FlightReconciler.merge(old: old, new: new)
        XCTAssertEqual(m.arrival.airport.code, "JFK")
        XCTAssertEqual(m.divertedTo?.code, "BOS")
        XCTAssertEqual(FlightReconciler.diff(old: old, new: m).filter { $0.kind == .diverted }.count, 1)
        XCTAssertTrue(FlightReconciler.diff(old: m, new: m).filter { $0.kind == .diverted }.isEmpty)
    }

    func testStampChangedOnlyWhenValueChanges() {
        var old = flight(); old.source = .live
        old.departure.gate = "A36"; old.departure.terminal = "A"
        Provenance.stampProvided(&old, source: "AeroDataBox", at: date("2026-06-01T08:00:00Z"))
        var new = old; new.departure.gate = "36"
        Provenance.stampProvided(&new, source: "AeroDataBox", at: .now)
        let m = FlightReconciler.merge(old: old, new: new)
        XCTAssertEqual(m.departure.gate, "A36")
        XCTAssertEqual(m.stamp(.depGate)?.changedAt, date("2026-06-01T08:00:00Z"))
    }

    func testCombinedBody() {
        let evs = [FlightEvent(date: .now, kind: .delay, message: "x", short: "Delayed 25 min"),
                   FlightEvent(date: .now, kind: .gateChange, message: "y", short: "Gate B12 → C3")]
        XCTAssertEqual(FlightReconciler.combinedBody(evs), "Gate B12 → C3 · Delayed 25 min")
    }

    func testNumberAliases() {
        var f = flight("QF 1"); f.operatingNumber = "BA 117"; f.marketingNumbers = ["AA 6155"]
        XCTAssertTrue(f.matches(number: "ba117"))
        XCTAssertTrue(f.matches(number: "AA 06155"))
        XCTAssertFalse(f.matches(number: "BA 118"))
    }
}

// MARK: - Formatting, DST, position

final class TimeTests: XCTestCase {
    func testDayOffsetOvernight() {
        // Departs 23:00 London, lands 02:00 New York the next local day.
        let dep = date("2026-06-01T22:00:00Z"), arr = date("2026-06-02T06:00:00Z")
        XCTAssertEqual(Fmt.dayOffset(from: dep, aTZ: LHR.timeZone, to: arr, bTZ: JFK.timeZone), "+1")
        XCTAssertNil(Fmt.dayOffset(from: date("2026-06-01T10:00:00Z"), aTZ: LHR.timeZone, to: date("2026-06-01T18:00:00Z"), bTZ: JFK.timeZone))
    }

    func testDSTTransitionDay() {
        // US clocks go forward on 8 March 2026.
        XCTAssertTrue(FlightClock.isDSTTransitionDay(date("2026-03-08T15:00:00Z"), tz: JFK.timeZone))
        XCTAssertFalse(FlightClock.isDSTTransitionDay(date("2026-03-10T15:00:00Z"), tz: JFK.timeZone))
        let f = flight(from: LHR, to: JFK, dep: date("2026-03-08T09:00:00Z"), block: 8 * 3600)
        XCTAssertTrue(FlightClock.isDSTTransitionDay(f))
        XCTAssertFalse(FlightClock.isDSTTransitionDay(flight()))
    }
}

final class PositionTests: XCTestCase {
    private func airborne(fixAge: TimeInterval, speed: Double?) -> (Flight, Date) {
        let fixTime = date("2026-06-01T12:00:00Z")
        var f = flight(from: airport("AAA", 0, -20, tz: "UTC"), to: airport("BBB", 0, 40, tz: "UTC"),
                       dep: fixTime.addingTimeInterval(-3600), block: 6 * 3600)
        f.phase = .enRoute; f.phaseIsReported = true; f.lastUpdated = fixTime.addingTimeInterval(fixAge)
        f.position = LivePosition(lat: 0, lon: 0, altitudeFt: 36000, groundSpeedKt: speed, trackDeg: 90, verticalRateFpm: 0,
                                  onGround: false, reportedAt: fixTime, source: "OpenSky ADS-B")
        return (f, fixTime.addingTimeInterval(fixAge))
    }

    func testFreshFixIsLive() {
        let (f, now) = airborne(fixAge: 60, speed: 480)
        let e = FlightClock.positionEstimate(f, at: now)
        XCTAssertTrue(e.isLive)
        XCTAssertFalse(e.isDeadReckoned)
        XCTAssertTrue(FlightClock.position(f, at: now).isLive)
    }

    func testStaleFixIsDeadReckoned() {
        let (f, now) = airborne(fixAge: 600, speed: 480)
        let e = FlightClock.positionEstimate(f, at: now)
        XCTAssertFalse(e.isLive)
        XCTAssertTrue(e.isDeadReckoned)
        XCTAssertEqual(e.positionAge ?? 0, 600, accuracy: 1)
        XCTAssertEqual(e.coord.lat, 0, accuracy: 0.01)
        XCTAssertEqual(e.coord.lon, 1.332, accuracy: 0.02)
        XCTAssertTrue(FlightClock.isDeadReckoned(f, at: now))
    }

    func testNoSpeedFallsBackToSchedule() {
        let (f, now) = airborne(fixAge: 600, speed: nil)
        let e = FlightClock.positionEstimate(f, at: now)
        XCTAssertFalse(e.isDeadReckoned)
        XCTAssertFalse(e.isLive)
    }
}

// MARK: - Import and ledger

final class ImportTests: XCTestCase {
    func testBoardingPass() {
        func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }
        let raw = "M1" + pad("DESMARAIS/LUC", 20) + "E" + pad("ABC123", 7) + "YUL" + "FRA" + pad("AC", 3) + pad("0834", 5) + "226" + "F" + "001A" + "0025 " + "100"
        let c = ImportParser.parseBoardingPass(raw, now: date("2026-08-01T00:00:00Z"))
        XCTAssertNotNil(c)
        XCTAssertEqual(c?.number, "AC 834")
        XCTAssertEqual(c?.bookingCode, "ABC123")
        XCTAssertEqual(c?.seat, "1A")
        XCTAssertEqual(c?.cabin, "First")
        // The date is noon at the departure airport (Montreal), so read the day there, not in the test machine's zone.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Toronto")!
        if let d = c?.date { XCTAssertEqual(cal.ordinality(of: .day, in: .year, for: d), 226) }
        XCTAssertNil(ImportParser.parseBoardingPass("not a pass"))
    }
}

final class ForecastLedgerTests: XCTestCase {
    func testSummaryMaths() {
        func entry(_ expected: Int, _ actual: Int?) -> ForecastLedger.Entry {
            ForecastLedger.Entry(flightID: UUID().uuidString, number: "X 1", route: "A-B", scheduledDeparture: .now, recordedAt: .now,
                                 leadMinutes: 100, expectedMinutes: expected, buckets: [1, 0, 0, 0, 0], actualDelayMinutes: actual)
        }
        let s = ForecastLedger.summary(of: [entry(20, 25), entry(0, 40), entry(10, 10), entry(30, nil)])
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s.within15, 2)
        XCTAssertEqual(s.meanAbsError, 15, accuracy: 0.001)
        let none = ForecastLedger.summary(of: [])
        XCTAssertEqual(none.count, 0)
        XCTAssertEqual(none.meanAbsError, 0)
    }

    func testRecordThenResolve() {
        let suite = "ContrailTests.ledger"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        defer { store.removePersistentDomain(forName: suite) }

        let now = Date()
        var f = flight(dep: now.addingTimeInterval(90 * 60))
        f.source = .live
        f.forecast = DelayForecast(expectedMinutes: 25, buckets: [0.2, 0.3, 0.3, 0.15, 0.05], reasons: [], confidence: .medium, computedAt: now)
        XCTAssertTrue(ForecastLedger.record(f, now: now, store: store))
        XCTAssertFalse(ForecastLedger.record(f, now: now, store: store), "recorded only once")
        XCTAssertEqual(ForecastLedger.summary(store: store).count, 0, "not counted until the flight leaves")

        f.departure.actual = f.departure.scheduled.addingTimeInterval(30 * 60)
        XCTAssertTrue(ForecastLedger.resolve(f, now: now, store: store))
        let s = ForecastLedger.summary(store: store)
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s.within15, 1)
        XCTAssertEqual(s.meanAbsError, 5, accuracy: 0.001)

        var early = flight(dep: now.addingTimeInterval(5 * 3600)); early.source = .live
        early.forecast = f.forecast
        XCTAssertFalse(ForecastLedger.record(early, now: now, store: store), "more than 2 h out")
    }
}

final class UnconfirmedTests: XCTestCase {
    func testWindowAndAge() {
        let now = date("2026-06-01T09:00:00Z")
        var f = flight(dep: date("2026-06-01T10:00:00Z")); f.source = .live
        f.setStamp(.status, source: "AeroDataBox", at: now.addingTimeInterval(-45 * 60), changed: true)
        XCTAssertTrue(f.isUnconfirmed(now: now))
        f.setStamp(.status, source: "AeroDataBox", at: now.addingTimeInterval(-5 * 60), changed: false)
        XCTAssertFalse(f.isUnconfirmed(now: now))
        XCTAssertFalse(f.isUnconfirmed(now: date("2026-05-30T09:00:00Z")), "outside the window")
        f.source = .demo
        f.stamps = nil
        XCTAssertFalse(f.isUnconfirmed(now: now), "never for demo flights")
    }
}

final class MergeIdentityTests: XCTestCase {
    func testCodeshareKeepsUserNumber() {
        var old = flight("AA 6155"); old.source = .live
        var new = old
        new.number = "BA 117"
        let m = FlightReconciler.merge(old: old, new: new)
        XCTAssertEqual(m.number, "AA 6155")
        XCTAssertEqual(m.operatingNumber, "BA 117")
        XCTAssertTrue(m.matches(number: "BA117"))
    }

    func testLiveSourceCorrectsHandEnteredArrival() {
        var old = flight(); old.source = .manual
        var new = old; new.source = .live
        new.arrival.airport = airport("BOS", 42.36, -71.01, tz: "America/New_York")
        new.phase = .enRoute; new.phaseIsReported = true
        let m = FlightReconciler.merge(old: old, new: new)
        XCTAssertEqual(m.arrival.airport.code, "BOS")
        XCTAssertNil(m.divertedTo)
    }
}
