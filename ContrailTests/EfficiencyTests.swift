import XCTest
@testable import Contrail

private let T0 = Date(timeIntervalSince1970: 1_780_000_000)

private func port(_ code: String, tz: String = "Europe/London") -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "United Kingdom", lat: 51, lon: 0, tz: tz)
}

/// A two-hour flight leaving `inHours` after T0.
private func flight(_ number: String = "BA 117", inHours: Double, friend: String? = nil) -> Flight {
    let dep = T0.addingTimeInterval(inHours * 3600)
    var f = Flight(number: number, airlineName: "Test Air", airlineIATA: "BA",
                   departure: FlightEndpoint(airport: port("LHR"), scheduled: dep),
                   arrival: FlightEndpoint(airport: port("EDI"), scheduled: dep.addingTimeInterval(2 * 3600)))
    f.friendName = friend
    return f
}

// MARK: - Response cache

final class ResponseCacheTests: XCTestCase {
    func testFreshUntilExpiryThenStale() {
        var c = ResponseCache()
        c.store("a", data: Data([1, 2, 3]), ttl: 60, now: T0)
        XCTAssertEqual(c.fresh("a", now: T0.addingTimeInterval(59)), Data([1, 2, 3]))
        XCTAssertNil(c.fresh("a", now: T0.addingTimeInterval(61)))
        XCTAssertEqual(c.stale("a"), Data([1, 2, 3]), "an expired copy is kept for revalidation and backoff")
    }

    func testZeroTTLIsNotStored() {
        var c = ResponseCache()
        c.store("a", data: Data([1]), ttl: 0, now: T0)
        XCTAssertNil(c.stale("a"))
        XCTAssertEqual(c.totalBytes, 0)
    }

    func testEvictsLeastRecentlyUsedByCount() {
        var c = ResponseCache(maxEntries: 2, maxBytes: 1_000)
        c.store("a", data: Data([1]), ttl: 60, now: T0)
        c.store("b", data: Data([2]), ttl: 60, now: T0.addingTimeInterval(1))
        _ = c.fresh("a", now: T0.addingTimeInterval(2))       // a is now the most recently used
        c.store("c", data: Data([3]), ttl: 60, now: T0.addingTimeInterval(3))
        XCTAssertNotNil(c.stale("a"))
        XCTAssertNil(c.stale("b"))
        XCTAssertNotNil(c.stale("c"))
        XCTAssertEqual(c.entries.count, 2)
    }

    func testEvictsByBytesAndSkipsHugeBodies() {
        var c = ResponseCache(maxEntries: 10, maxBytes: 100)
        c.store("big", data: Data(count: 60), ttl: 60, now: T0)
        XCTAssertNil(c.stale("big"), "a body over a quarter of the budget is not cached")
        for i in 0..<6 { c.store("k\(i)", data: Data(count: 20), ttl: 60, now: T0.addingTimeInterval(Double(i))) }
        XCTAssertLessThanOrEqual(c.totalBytes, 100)
        XCTAssertNil(c.stale("k0"))
        XCTAssertNotNil(c.stale("k5"))
    }

    func testReplacingAnEntryKeepsByteCountRight() {
        var c = ResponseCache()
        c.store("a", data: Data(count: 10), ttl: 60, now: T0)
        c.store("a", data: Data(count: 4), ttl: 60, now: T0)
        XCTAssertEqual(c.totalBytes, 4)
        c.remove("a")
        XCTAssertEqual(c.totalBytes, 0)
    }

    func testValidatorsAndRevalidation() {
        var c = ResponseCache()
        c.store("a", data: Data([9]), ttl: 10, etag: "\"v1\"", lastModified: "Tue, 01 Dec 2026 10:00:00 GMT", now: T0)
        XCTAssertEqual(c.validators("a")?.etag, "\"v1\"")
        XCTAssertEqual(c.validators("a")?.lastModified, "Tue, 01 Dec 2026 10:00:00 GMT")
        XCTAssertNil(c.fresh("a", now: T0.addingTimeInterval(20)))
        XCTAssertEqual(c.revalidated("a", ttl: 30, now: T0.addingTimeInterval(20)), Data([9]))
        XCTAssertEqual(c.fresh("a", now: T0.addingTimeInterval(45)), Data([9]), "a 304 makes the copy fresh again")
        c.store("b", data: Data([1]), ttl: 10, now: T0)
        XCTAssertNil(c.validators("b"))
        XCTAssertNil(c.revalidated("missing", ttl: 30, now: T0))
    }
}

// MARK: - Backoff

final class HostBackoffTests: XCTestCase {
    func testDelaysDoubleUpToTheCap() {
        XCTAssertEqual(HostBackoff.delay(afterFailures: 0), 0)
        XCTAssertEqual(HostBackoff.delay(afterFailures: 1), 30)
        XCTAssertEqual(HostBackoff.delay(afterFailures: 2), 60)
        XCTAssertEqual(HostBackoff.delay(afterFailures: 3), 120)
        XCTAssertEqual(HostBackoff.delay(afterFailures: 10), 15 * 60)
        XCTAssertEqual(HostBackoff.delay(afterFailures: 500), 15 * 60)
    }

    func testOnlyRateLimitsAndServerErrorsBackOff() {
        XCTAssertTrue(HostBackoff.backsOff(status: 429))
        XCTAssertTrue(HostBackoff.backsOff(status: 503))
        XCTAssertFalse(HostBackoff.backsOff(status: 404))
        XCTAssertFalse(HostBackoff.backsOff(status: 200))
        XCTAssertFalse(HostBackoff.backsOff(status: 401))
    }

    func testBlocksUntilTheDelayAndClearsOnSuccess() {
        var b = HostBackoff()
        b.recordFailure("api", status: 429, now: T0)
        XCTAssertTrue(b.isBlocked("api", now: T0.addingTimeInterval(29)))
        XCTAssertFalse(b.isBlocked("api", now: T0.addingTimeInterval(31)))
        XCTAssertFalse(b.isBlocked("other", now: T0))
        b.recordFailure("api", status: 503, now: T0.addingTimeInterval(31))
        XCTAssertTrue(b.isBlocked("api", now: T0.addingTimeInterval(31 + 59)))
        XCTAssertEqual(b.lastStatus["api"], 503)
        b.recordSuccess("api")
        XCTAssertFalse(b.isBlocked("api", now: T0.addingTimeInterval(32)))
        XCTAssertNil(b.failures["api"])
    }

    func testRetryAfterHeaderWinsAndIsCapped() {
        var b = HostBackoff()
        b.recordFailure("api", status: 429, retryAfter: 5, now: T0)
        XCTAssertFalse(b.isBlocked("api", now: T0.addingTimeInterval(6)))
        b.recordFailure("api", status: 429, retryAfter: 86_400, now: T0)
        XCTAssertFalse(b.isBlocked("api", now: T0.addingTimeInterval(15 * 60 + 1)))
    }

    func testParsesRetryAfterSecondsAndDates() {
        XCTAssertEqual(HostBackoff.retryAfter("120", now: T0), 120)
        XCTAssertNil(HostBackoff.retryAfter(nil, now: T0))
        XCTAssertNil(HostBackoff.retryAfter("soon", now: T0))
        let now = Date(timeIntervalSince1970: 1_000_000_000)   // Sun, 09 Sep 2001 01:46:40 GMT
        XCTAssertEqual(HostBackoff.retryAfter("Sun, 09 Sep 2001 01:47:40 GMT", now: now) ?? -1, 60, accuracy: 0.5)
    }
}

// MARK: - Request coalescing

private actor Counter {
    var n = 0
    func bump() { n += 1 }
}

final class RequestCoalescerTests: XCTestCase {
    func testConcurrentIdenticalRequestsShareOneRun() async throws {
        let coalescer = RequestCoalescer<String, Int>()
        let counter = Counter()
        let results = try await withThrowingTaskGroup(of: Int.self) { group -> [Int] in
            for _ in 0..<8 {
                group.addTask {
                    try await coalescer.run("same") {
                        await counter.bump()
                        try await Task.sleep(nanoseconds: 500_000_000)
                        return 42
                    }
                }
            }
            var out: [Int] = []
            for try await r in group { out.append(r) }
            return out
        }
        XCTAssertEqual(results, Array(repeating: 42, count: 8))
        let runs = await counter.n
        XCTAssertEqual(runs, 1, "eight callers, one request")
        let pending = await coalescer.pending
        XCTAssertEqual(pending, 0)
    }

    func testDifferentKeysAndLaterCallsRunAgain() async throws {
        let coalescer = RequestCoalescer<String, Int>()
        let counter = Counter()
        _ = try await coalescer.run("a") { await counter.bump(); return 1 }
        _ = try await coalescer.run("b") { await counter.bump(); return 2 }
        _ = try await coalescer.run("a") { await counter.bump(); return 3 }
        let runs = await counter.n
        XCTAssertEqual(runs, 3)
    }

    func testCacheKeyIgnoresHeaderOrder() {
        let u = URL(string: "https://example.com/x?a=1")!
        XCTAssertEqual(HTTP.cacheKey(u, headers: ["A": "1", "B": "2"]), HTTP.cacheKey(u, headers: ["B": "2", "A": "1"]))
        XCTAssertNotEqual(HTTP.cacheKey(u, headers: ["A": "1"]), HTTP.cacheKey(u, headers: ["A": "2"]))
    }
}

// MARK: - Formatter cache

final class FormatterCacheTests: XCTestCase {
    func testReusesFormattersPerTemplateZoneAndLocale() {
        let cache = FormatterCache()
        let london = TimeZone(identifier: "Europe/London")!, tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let a = cache.date(template: "jmm", tz: london)
        XCTAssertTrue(a === cache.date(template: "jmm", tz: london))
        XCTAssertFalse(a === cache.date(template: "jmm", tz: tokyo))
        XCTAssertFalse(a === cache.date(template: "jmm", tz: london, locale: Locale(identifier: "ja_JP")))
        XCTAssertFalse(a === cache.date(template: "EEE d MMM", tz: london))
        XCTAssertTrue(cache.decimal(minFraction: 1, maxFraction: 1) === cache.decimal(minFraction: 1, maxFraction: 1))
    }

    func testCachedOutputMatchesAFreshFormatter() {
        let tz = TimeZone(identifier: "Asia/Kolkata")!
        let fresh = DateFormatter()
        fresh.timeZone = tz
        fresh.locale = .current
        fresh.setLocalizedDateFormatFromTemplate("jmm")
        XCTAssertEqual(Fmt.time(T0, tz: tz), fresh.string(from: T0))
        XCTAssertEqual(DateParse.localDay(T0, tz: tz), "2026-05-29")
        XCTAssertEqual(DateParse.localMinute(T0, tz: TimeZone(identifier: "UTC")!), "2026-05-28T20:26")
    }

    func testStartsOverPastTheLimit() {
        let cache = FormatterCache(limit: 3)
        for id in ["Europe/London", "Asia/Tokyo", "America/New_York", "Europe/Paris"] {
            _ = cache.date(fixed: "yyyy", tz: TimeZone(identifier: id)!)
        }
        XCTAssertLessThanOrEqual(cache.count, 3)
    }
}

// MARK: - Efficiency policy

final class EfficiencyPolicyTests: XCTestCase {
    func testWidgetDigestIgnoresFieldsWidgetsDontShow() {
        let f = flight(inHours: 2)
        let base = EfficiencyPolicy.widgetDigest([f], now: T0)
        var moved = f
        moved.position = LivePosition(lat: 1, lon: 2, onGround: false, reportedAt: T0, source: "test")
        moved.lastUpdated = T0
        moved.forecast = DelayForecast(expectedMinutes: 12, buckets: [1, 0, 0, 0, 0], reasons: [], confidence: .low, computedAt: T0)
        moved.setStamp(.depTime, source: "test", at: T0, changed: false)
        XCTAssertEqual(EfficiencyPolicy.widgetDigest([moved], now: T0), base)

        var gate = f
        gate.departure.gate = "B32"
        XCTAssertNotEqual(EfficiencyPolicy.widgetDigest([gate], now: T0), base)
        var late = f
        late.departure.revised = f.departure.scheduled.addingTimeInterval(1800)
        XCTAssertNotEqual(EfficiencyPolicy.widgetDigest([late], now: T0), base)
    }

    func testWidgetDigestIgnoresFriendsAndLongPastFlights() {
        let mine = flight(inHours: 5)
        let base = EfficiencyPolicy.widgetDigest([mine], now: T0)
        XCTAssertEqual(EfficiencyPolicy.widgetDigest([mine, flight("AI 1", inHours: 1, friend: "Sam")], now: T0), base)
        XCTAssertEqual(EfficiencyPolicy.widgetDigest([mine, flight("AI 2", inHours: -30)], now: T0), base)
    }

    func testSpotlightOnlyReindexesChangedFlightsAndRemovesDeleted() {
        let a = flight("BA 1", inHours: 3), b = flight("BA 2", inHours: 30)
        let first = EfficiencyPolicy.spotlightChanges([a, b], indexed: [:], now: T0)
        XCTAssertEqual(Set(first.index.map(\.id)), [a.id, b.id])
        XCTAssertTrue(first.remove.isEmpty)

        // Minutes later nothing changed: the old "Departs in 2h 05m" would have forced a full re-index.
        let again = EfficiencyPolicy.spotlightChanges([a, b], indexed: first.digests, now: T0.addingTimeInterval(600))
        XCTAssertTrue(again.index.isEmpty)

        var a2 = a
        a2.departure.revised = a.departure.scheduled.addingTimeInterval(3600)
        let changed = EfficiencyPolicy.spotlightChanges([a2], indexed: first.digests, now: T0)
        XCTAssertEqual(changed.index.map(\.id), [a.id])
        XCTAssertEqual(changed.remove, [b.id])
    }

    func testSpotlightStatusDoesNotDependOnTheMinute() {
        let f = flight(inHours: 5)
        XCTAssertEqual(EfficiencyPolicy.spotlightStatus(f, now: T0), EfficiencyPolicy.spotlightStatus(f, now: T0.addingTimeInterval(1800)))
        var c = f
        c.phase = .cancelled
        XCTAssertEqual(EfficiencyPolicy.spotlightStatus(c, now: T0), FlightPhase.cancelled.label)
    }

    func testBackgroundRefreshFollowsTheNearestFlight() {
        func delay(_ flights: [Flight], airports: Bool = false) -> TimeInterval {
            EfficiencyPolicy.backgroundRefreshDelay(flights, now: T0, watchesAirports: airports)
        }
        XCTAssertEqual(delay([]), 6 * 3600)
        XCTAssertEqual(delay([], airports: true), 30 * 60)
        XCTAssertEqual(delay([flight(inHours: 3)]), 10 * 60)
        XCTAssertEqual(delay([flight(inHours: -1)]), 10 * 60, "in the air")
        XCTAssertEqual(delay([flight(inHours: 20)]), 30 * 60)
        XCTAssertEqual(delay([flight(inHours: 72)]), 2 * 3600)
        XCTAssertEqual(delay([flight(inHours: 24 * 20)]), 6 * 3600)
        XCTAssertEqual(delay([flight(inHours: 24 * 20), flight(inHours: 4)]), 10 * 60)
        XCTAssertEqual(delay([flight(inHours: -30)]), 6 * 3600, "long finished flights don't count")
        var cancelled = flight(inHours: 2)
        cancelled.phase = .cancelled
        XCTAssertEqual(delay([cancelled]), 6 * 3600)
    }

    func testActivityRelevancePrefersTheFlightInProgress() {
        let inAir = flight(inHours: -1), soon = flight(inHours: 1), later = flight(inHours: 4)
        let r = { (f: Flight) in EfficiencyPolicy.activityRelevance(f, now: T0) }
        XCTAssertGreaterThan(r(inAir), r(soon))
        XCTAssertGreaterThan(r(soon), r(later))
        XCTAssertGreaterThanOrEqual(r(flight(inHours: 48)), 10)
    }

    func testActivityUpdatesOnlyForRealChanges() {
        let f = flight(inHours: 3)
        let old = FlightActivityAttributes.ContentState(flight: f, now: T0)
        var same = old
        same.progress += 0.001
        XCTAssertFalse(EfficiencyPolicy.activityNeedsUpdate(old: old, new: same, lastUpdate: T0, now: T0.addingTimeInterval(60)))

        var gate = old
        gate.gate = "A1"
        XCTAssertTrue(EfficiencyPolicy.activityNeedsUpdate(old: old, new: gate, lastUpdate: T0, now: T0.addingTimeInterval(1)))

        var progressed = old
        progressed.progress += 0.05
        XCTAssertTrue(EfficiencyPolicy.activityNeedsUpdate(old: old, new: progressed, lastUpdate: T0, now: T0.addingTimeInterval(1)))

        var text = old
        text.headline = "Departs in 2h 58m"
        XCTAssertFalse(EfficiencyPolicy.activityNeedsUpdate(old: old, new: text, lastUpdate: T0, now: T0.addingTimeInterval(120)))
        XCTAssertTrue(EfficiencyPolicy.activityNeedsUpdate(old: old, new: text, lastUpdate: T0, now: T0.addingTimeInterval(301)))
        XCTAssertTrue(EfficiencyPolicy.activityNeedsUpdate(old: old, new: text, lastUpdate: nil, now: T0))
    }
}

// MARK: - Countdown and widget schedules

final class SchedulesTests: XCTestCase {
    func testCountdownTicksSecondsOnlyInsideADay() {
        let target = T0.addingTimeInterval(3 * 86400)
        XCTAssertEqual(CountdownSchedule.interval(at: T0, target: target, lowFrequency: false), 60)
        XCTAssertEqual(CountdownSchedule.interval(at: T0, target: T0.addingTimeInterval(3600), lowFrequency: false), 1)
        // 24 h + 20 s away: the next tick lands right on the 24-hour mark.
        XCTAssertEqual(CountdownSchedule.interval(at: T0, target: T0.addingTimeInterval(86400 + 20), lowFrequency: false), 20)
        XCTAssertEqual(CountdownSchedule.interval(at: T0, target: T0.addingTimeInterval(-5), lowFrequency: false), 1)
        XCTAssertEqual(CountdownSchedule.interval(at: T0, target: nil, lowFrequency: false), 30)
        XCTAssertEqual(CountdownSchedule.interval(at: T0, target: T0.addingTimeInterval(60), lowFrequency: true), 60)
    }

    func testCountdownScheduleEntries() {
        let it = CountdownSchedule(target: T0.addingTimeInterval(86400 + 90)).entries(from: T0, mode: .normal)
        let dates = (0..<4).compactMap { _ in it.next() }.map { $0.timeIntervalSince(T0) }
        XCTAssertEqual(dates, [0, 60, 90, 91])
    }

    func testWidgetTimelineIsDenseOnlyAroundAFlight() {
        let busy = WidgetSchedule.plan([flight(inHours: 5)], now: T0)
        XCTAssertEqual(busy.dates.count, 24)
        XCTAssertEqual(busy.reloadAfter, T0.addingTimeInterval(2 * 3600))

        let quiet = WidgetSchedule.plan([], now: T0)
        XCTAssertEqual(quiet.reloadAfter, T0.addingTimeInterval(6 * 3600))
        XCTAssertEqual(quiet.dates.count, 6)

        // A flight 26 hours out: rebuild when it comes within a day, 2 hours from now.
        let soon = WidgetSchedule.plan([flight(inHours: 26)], now: T0)
        XCTAssertEqual(soon.reloadAfter, T0.addingTimeInterval(2 * 3600))
        XCTAssertEqual(soon.dates.count, 2)

        // Friends' flights don't make the widget busy.
        XCTAssertEqual(WidgetSchedule.plan([flight(inHours: 1, friend: "Sam")], now: T0).dates.count, 6)
    }

    func testWidgetRelevance() {
        XCTAssertEqual(WidgetSchedule.relevance(nil, at: T0), 0)
        XCTAssertEqual(WidgetSchedule.relevance(flight(inHours: -1), at: T0), 100)
        XCTAssertEqual(WidgetSchedule.relevance(flight(inHours: 2), at: T0), 80)
        XCTAssertEqual(WidgetSchedule.relevance(flight(inHours: 10), at: T0), 30)
        XCTAssertEqual(WidgetSchedule.relevance(flight(inHours: 72), at: T0), 0)
    }
}

// MARK: - Controls and Focus filter

final class OSIntegrationTests: XCTestCase {
    func testNextFlightControlValue() {
        XCTAssertEqual(NextFlightControlValue.current(flights: [], now: T0).symbol, "airplane")
        var f = flight(inHours: 3)
        f.departure.gate = "B32"
        let gate = NextFlightControlValue.current(flights: [f], now: T0)
        XCTAssertTrue(gate.title.hasPrefix("BA 117 · "))
        XCTAssertTrue(gate.title.contains("B32"))
        XCTAssertEqual(gate.symbol, "airplane.departure")
        let air = NextFlightControlValue.current(flights: [flight(inHours: -1)], now: T0)
        XCTAssertEqual(air.title, "BA 117 → EDI")
        XCTAssertEqual(air.symbol, "airplane")
    }

    func testFocusFilterStateRoundTripsAndFilters() throws {
        let suite = "contrail.tests.focus.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(FocusFilterState.load(defaults), FocusFilterState())
        let s = FocusFilterState(hideFriends: true, muteFriendAlerts: true)
        s.save(defaults)
        XCTAssertEqual(FocusFilterState.load(defaults), s)
        XCTAssertFalse(s.allowsFriendAlert())
        XCTAssertTrue(s.visibleFriendFlights([flight(inHours: 1, friend: "Sam")]).isEmpty)
        XCTAssertEqual(FocusFilterState().visibleFriendFlights([flight(inHours: 1, friend: "Sam")]).count, 1)
        XCTAssertTrue(FocusFilterState().allowsFriendAlert())
    }

    func testAirportSearchStillFindsByCityNameAndCode() {
        let db = AirportDatabase.shared
        XCTAssertEqual(db.search("LHR").first?.iata, "LHR")
        XCTAssertTrue(db.search("london").contains { $0.iata == "LHR" })
        XCTAssertTrue(db.search("Heathrow").contains { $0.iata == "LHR" })
        XCTAssertTrue(db.search("  ").isEmpty)
        XCTAssertLessThanOrEqual(db.search("a", limit: 5).count, 5)
    }
}
