import XCTest
@testable import Keepsky

// MARK: - Helpers

private func airport(_ code: String, _ lat: Double, _ lon: Double, tz: String, country: String = "") -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: country, lat: lat, lon: lon, tz: tz)
}

private let LHR = airport("LHR", 51.4700, -0.4543, tz: "Europe/London", country: "United Kingdom")
private let JFK = airport("JFK", 40.6398, -73.7789, tz: "America/New_York", country: "United States")
private let SFO = airport("SFO", 37.6213, -122.3790, tz: "America/Los_Angeles", country: "United States")
private let SIN = airport("SIN", 1.3644, 103.9915, tz: "Asia/Singapore", country: "Singapore")
private let SYD = airport("SYD", -33.9399, 151.1753, tz: "Australia/Sydney", country: "Australia")
private let ANC = airport("ANC", 61.1743, -149.9963, tz: "America/Anchorage", country: "United States")
private let ICN = airport("ICN", 37.4602, 126.4407, tz: "Asia/Seoul", country: "South Korea")
private let OSL = airport("OSL", 60.1939, 11.1004, tz: "Europe/Oslo", country: "Norway")
private let YHZ = airport("YHZ", 44.8808, -63.5086, tz: "America/Halifax", country: "Canada")

private let iso = ISO8601DateFormatter()
private func date(_ s: String) -> Date { iso.date(from: s)! }

/// A finished flight of yours that left on time at `dep` (UTC) and took the typical block time.
private func flight(_ a: AirportRef, _ b: AirportRef, _ dep: String, delay: Int = 0, early: Int = 0, number: String = "CT 1") -> Flight {
    let d = date(dep)
    let block = Double(GeoMath.typicalBlockMinutes(distanceKm: GeoMath.distanceKm(a.coordinate, b.coordinate))) * 60
    var f = Flight(number: number, airlineName: "Test", airlineIATA: "CT",
                   departure: FlightEndpoint(airport: a, scheduled: d),
                   arrival: FlightEndpoint(airport: b, scheduled: d.addingTimeInterval(block)))
    f.departure.actual = d.addingTimeInterval(Double(delay) * 60)
    f.arrival.actual = d.addingTimeInterval(block + Double(delay - early) * 60)
    f.source = .live
    return f
}

private func traits(_ f: Flight, history: [Flight]? = nil) -> [PrintTrait] {
    let p = KeepskyPrint.make(for: f)
    return PrintTraits.evaluate(flight: f, samples: p.samples, path: p.geoPath, history: history)
}

// MARK: - The print

final class KeepskyPrintTests: XCTestCase {
    func testSameFlightGivesTheSamePrint() {
        let f = flight(LHR, JFK, "2026-06-20T18:00:00Z", delay: 75)
        let a = KeepskyPrint.make(for: f, history: [f], weather: .rain)
        let b = KeepskyPrint.make(for: f, history: [f], weather: .rain)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.cacheKey, b.cacheKey)
        XCTAssertEqual(a.sealCode.count, 4)
        // A different flight on the same route gets different stars and a different seal.
        var g = f
        g.id = UUID()
        XCTAssertNotEqual(KeepskyPrint.seed(for: f), KeepskyPrint.seed(for: g))
    }

    func testSampleTimesRunFromTakeoffToLanding() {
        let f = flight(LHR, JFK, "2026-06-20T18:00:00Z")
        let s = KeepskyPrint.make(for: f).samples
        XCTAssertEqual(s.count, 24)
        XCTAssertEqual(s.first!.time, FlightClock.takeoff(f))
        XCTAssertEqual(s.last!.time.timeIntervalSince(FlightClock.landing(f)), 0, accuracy: 0.001)
        XCTAssertEqual(s.first!.fraction, 0)
        XCTAssertEqual(s.last!.fraction, 1, accuracy: 1e-9)
        for (x, y) in zip(s, s.dropFirst()) { XCTAssertLessThan(x.time, y.time) }
        XCTAssertEqual(s.first!.coord.lat, LHR.lat, accuracy: 0.01)
        XCTAssertEqual(s.last!.coord.lon, JFK.lon, accuracy: 0.01)
    }

    func testLondonToNewYorkSummerEveningIsASunsetFlight() {
        let t = traits(flight(LHR, JFK, "2026-06-20T18:00:00Z"))
        XCTAssertTrue(t.contains(.sunset))
        XCTAssertFalse(t.contains(.sunrise))
        XCTAssertFalse(t.contains(.redEye))
    }

    func testNewYorkToLondonOvernightIsARedEyeWithSunrise() {
        // 22:00 in New York in December.
        let t = traits(flight(JFK, LHR, "2026-12-11T03:00:00Z"))
        XCTAssertTrue(t.contains(.redEye))
        XCTAssertTrue(t.contains(.sunrise))
        XCTAssertFalse(t.contains(.sunset))
        XCTAssertFalse(t.contains(.chasingSun))   // eastbound
    }

    func testRedEyeNeedsALateDepartureAndFourHoursAloft() {
        XCTAssertFalse(PrintTraits.isRedEye(flight(JFK, LHR, "2026-12-11T15:00:00Z")))   // 10:00 local
        XCTAssertFalse(PrintTraits.isRedEye(flight(SFO, airport("LAX", 33.9416, -118.4085, tz: "America/Los_Angeles"), "2026-12-11T06:30:00Z")))   // 22:30 local, but short
    }

    func testSanFranciscoToSingaporeCrossesTheDateLineButNotTheEquator() {
        let f = flight(SFO, SIN, "2026-03-01T06:00:00Z")
        let p = KeepskyPrint.make(for: f)
        XCTAssertTrue(PrintTraits.crossesDateLine(p.geoPath))
        XCTAssertFalse(PrintTraits.crossesEquator(p.geoPath))
        let t = traits(f)
        XCTAssertTrue(t.contains(.dateLine))
        XCTAssertFalse(t.contains(.equator))
        XCTAssertTrue(t.contains(.ultraLongHaul))
        XCTAssertFalse(t.contains(.longHaul))   // ultra long haul replaces it
    }

    func testSingaporeToSydneyCrossesTheEquator() {
        let t = traits(flight(SIN, SYD, "2026-12-15T00:00:00Z"))
        XCTAssertTrue(t.contains(.equator))
        XCTAssertFalse(t.contains(.dateLine))
        XCTAssertTrue(t.contains(.longHaul))
    }

    func testPolarOnlyWhenASamplePassesTheArcticCircle() {
        let low = KeepskyPrint.make(for: flight(ANC, ICN, "2026-03-01T06:00:00Z"))
        XCTAssertFalse(low.samples.contains { abs($0.coord.lat) > 66.5 })
        XCTAssertFalse(PrintTraits.isPolar(low.samples))
        let high = KeepskyPrint.make(for: flight(ANC, OSL, "2026-03-01T06:00:00Z"))
        XCTAssertTrue(high.samples.contains { $0.coord.lat > 66.5 })
        XCTAssertTrue(PrintTraits.isPolar(high.samples))
        XCTAssertEqual(high.traits.first, .polar)   // the rarest trait shows first
    }

    func testDelayLoopsCapAtFour() {
        XCTAssertEqual(KeepskyPrint.loops(delayMinutes: -20).count, 0)
        XCTAssertEqual(KeepskyPrint.loops(delayMinutes: 29).count, 0)
        XCTAssertEqual(KeepskyPrint.loops(delayMinutes: 30).count, 1)
        XCTAssertEqual(KeepskyPrint.loops(delayMinutes: 95).count, 3)
        XCTAssertEqual(KeepskyPrint.loops(delayMinutes: 600).count, 4)
        let late = flight(LHR, JFK, "2026-06-20T18:00:00Z", delay: 200)
        XCTAssertEqual(KeepskyPrint.make(for: late).loops.count, 4)
        XCTAssertTrue(traits(late).contains(.holding))
        XCTAssertFalse(traits(flight(LHR, JFK, "2026-06-20T18:00:00Z", delay: 59)).contains(.holding))
        for f in KeepskyPrint.loops(delayMinutes: 600) { XCTAssertTrue((0...1).contains(f)) }
    }

    func testDivertedFlightEndsAtTheDiversionAirport() {
        var f = flight(LHR, JFK, "2026-06-20T18:00:00Z")
        f.phase = .diverted
        f.phaseIsReported = true
        f.divertedTo = YHZ
        let p = KeepskyPrint.make(for: f)
        XCTAssertEqual(p.geoPath.last!.lat, YHZ.lat, accuracy: 1e-6)
        XCTAssertEqual(p.geoPath.last!.lon, YHZ.lon, accuracy: 1e-6)
        XCTAssertEqual(p.toCode, "YHZ")
        XCTAssertTrue(p.diverted)
        XCTAssertTrue(p.traits.contains(.diverted))
        XCTAssertEqual(p.samples.last!.coord.lat, YHZ.lat, accuracy: 0.01)
        // The kinked trail is not the planned great circle.
        XCTAssertNotEqual(p.geoPath.count, KeepskyPrint.pathSegments + 1)
        XCTAssertEqual(p.points.count, p.geoPath.count)
        XCTAssertEqual(p.fractions.count, p.geoPath.count)
    }

    func testCaptionAndMarksKeepContrast() {
        for sky in PrintSky.allCases {
            XCTAssertGreaterThanOrEqual(PrintRGB.contrast(sky.ink, sky.color), 4.5, "\(sky)")
        }
        XCTAssertGreaterThanOrEqual(PrintRGB.contrast(.white, .mat), 4.5)
        // Secondary caption text is white at 78% over the mat.
        let m = PrintRGB.mat, a = 0.78
        let secondary = PrintRGB(r: a + (1 - a) * m.r, g: a + (1 - a) * m.g, b: a + (1 - a) * m.b)
        XCTAssertGreaterThanOrEqual(PrintRGB.contrast(secondary, .mat), 4.5)
    }

    func testSkyBands() {
        XCTAssertEqual(PrintSky.band(elevation: -40), .night)
        XCTAssertEqual(PrintSky.band(elevation: -12.1), .night)
        XCTAssertEqual(PrintSky.band(elevation: -5), .twilight)
        XCTAssertEqual(PrintSky.band(elevation: -0.5), .golden)
        XCTAssertEqual(PrintSky.band(elevation: 5.9), .golden)
        XCTAssertEqual(PrintSky.band(elevation: 30), .day)
    }

    func testStarsOnlyOverTheNightPart() {
        let night = KeepskyPrint.make(for: flight(SFO, SIN, "2026-03-01T06:00:00Z"))
        XCTAssertFalse(night.stars.isEmpty)
        for s in night.stars {
            let i = min(night.samples.count - 1, Int(s.x * Double(night.samples.count)))
            XCTAssertEqual(night.samples[i].sky, .night)
        }
        let day = KeepskyPrint.make(for: flight(SIN, SYD, "2026-12-15T00:00:00Z"))
        XCTAssertTrue(day.stars.isEmpty)
    }

    func testProjectionFitsTheUnitSquareNorthUp() {
        for (a, b) in [(LHR, JFK), (JFK, LHR), (SFO, SIN), (SIN, SYD), (ANC, OSL)] {
            let pts = KeepskyPrint.project(GeoMath.greatCircle(a.coordinate, b.coordinate))
            XCTAssertEqual(pts.count, 97)
            for p in pts {
                XCTAssertTrue((-1e-9...1 + 1e-9).contains(p.x) && (-1e-9...1 + 1e-9).contains(p.y), "\(a.code)-\(b.code)")
            }
        }
        // Real compass direction: westbound starts on the right, eastbound on the left, a flight south ends lower down.
        let west = KeepskyPrint.project(GeoMath.greatCircle(LHR.coordinate, JFK.coordinate))
        XCTAssertGreaterThan(west.first!.x, west.last!.x)
        let east = KeepskyPrint.project(GeoMath.greatCircle(JFK.coordinate, LHR.coordinate))
        XCTAssertLessThan(east.first!.x, east.last!.x)
        let south = KeepskyPrint.project(GeoMath.greatCircle(SIN.coordinate, SYD.coordinate))
        XCTAssertLessThan(south.first!.y, south.last!.y)
        // Same airport at both ends still gives something to draw.
        let same = KeepskyPrint.project([LHR.coordinate, LHR.coordinate, LHR.coordinate])
        XCTAssertLessThan(same.first!.x, same.last!.x)
    }

    func testSkyTintFollowsTheSunAndTrailScaleFollowsDistance() {
        XCTAssertNotEqual(PrintSky.tint(elevation: 10), PrintSky.tint(elevation: 40))
        XCTAssertNotEqual(PrintSky.tint(elevation: -4), PrintSky.tint(elevation: 3))
        XCTAssertEqual(PrintSky.tint(elevation: -40), PrintSky.tint(elevation: -18))
        for e in stride(from: -30.0, through: 70, by: 0.5) {
            let c = PrintSky.tint(elevation: e)
            XCTAssertGreaterThanOrEqual(PrintRGB.contrast(PrintSky.ink(on: c), c), 4.5, "\(e)")
        }
        XCTAssertLessThan(KeepskyPrint.trailScale(km: 400), KeepskyPrint.trailScale(km: 5000))
        XCTAssertEqual(KeepskyPrint.trailScale(km: 15000), 1)
    }

    func testOverlayKeepsEveryPathOnOneProjection() {
        let paths = [GeoMath.greatCircle(LHR.coordinate, JFK.coordinate), GeoMath.greatCircle(SIN.coordinate, SYD.coordinate, segments: 10)]
        let o = KeepskyPrint.overlay(paths)
        XCTAssertEqual(o.map(\.count), [97, 11])
        for p in o.flatMap({ $0 }) { XCTAssertTrue((-1e-9...1 + 1e-9).contains(p.x) && (-1e-9...1 + 1e-9).contains(p.y)) }
        XCTAssertTrue(KeepskyPrint.overlay([]).isEmpty)
    }

    func testOnlyYourOwnFinishedFlightsGetAPrint() {
        let now = date("2026-12-15T12:00:00Z")
        var landed = flight(LHR, JFK, "2026-12-15T03:00:00Z")
        landed.arrival.actual = nil
        landed.departure.actual = nil
        // Still taxiing in: landed 10 minutes ago, gate arrival still ahead.
        landed.arrival.scheduled = now.addingTimeInterval(3 * 60)
        landed.arrival.runway = now.addingTimeInterval(-10 * 60)
        XCTAssertEqual(FlightClock.phase(landed, at: now), .landed)
        XCTAssertFalse(KeepskyPrint.isEligible(landed, now: now))
        landed.arrival.runway = now.addingTimeInterval(-16 * 60)
        landed.arrival.scheduled = now.addingTimeInterval(60)
        XCTAssertTrue(KeepskyPrint.isEligible(landed, now: now))

        let done = flight(LHR, JFK, "2026-12-01T10:00:00Z")
        XCTAssertTrue(KeepskyPrint.isEligible(done, now: now))
        var friend = done
        friend.friendName = "Sam"
        XCTAssertFalse(KeepskyPrint.isEligible(friend, now: now))
        var cancelled = done
        cancelled.phase = .cancelled
        XCTAssertFalse(KeepskyPrint.isEligible(cancelled, now: now))
        let future = flight(LHR, JFK, "2026-12-20T10:00:00Z")
        XCTAssertFalse(KeepskyPrint.isEligible(Flight(number: future.number, airlineName: "", airlineIATA: "", departure: FlightEndpoint(airport: LHR, scheduled: future.departure.scheduled), arrival: FlightEndpoint(airport: JFK, scheduled: future.arrival.scheduled)), now: now))
    }

    func testNewAirportAndCountryComeFromYourEarlierFlights() {
        let first = flight(LHR, JFK, "2026-01-10T10:00:00Z")
        let back = flight(JFK, LHR, "2026-01-20T10:00:00Z")
        let away = flight(LHR, SIN, "2026-02-10T10:00:00Z")
        let all = [first, back, away]
        XCTAssertFalse(traits(back, history: all).contains(.newAirport))
        XCTAssertFalse(traits(back, history: all).contains(.newCountry))
        XCTAssertTrue(traits(away, history: all).contains(.newAirport))
        XCTAssertTrue(traits(away, history: all).contains(.newCountry))
        XCTAssertTrue(traits(first, history: all).contains(.newAirport))   // your first flight is all new
        XCTAssertFalse(traits(away).contains(.newAirport))   // unknown history says nothing
    }

    func testAheadOfScheduleAndChasingTheSun() {
        XCTAssertTrue(traits(flight(LHR, JFK, "2026-06-20T18:00:00Z", early: 12)).contains(.early))
        XCTAssertFalse(traits(flight(LHR, JFK, "2026-06-20T18:00:00Z", early: 5)).contains(.early))
        // Westbound into a December sunset: the sun stays low the whole way.
        XCTAssertTrue(traits(flight(LHR, JFK, "2026-12-10T15:00:00Z")).contains(.chasingSun))
        // The same route overnight is in the dark from the start.
        XCTAssertFalse(traits(flight(LHR, JFK, "2026-12-10T23:00:00Z")).contains(.chasingSun))
    }

    func testAtMostThreeTraitsRarestFirst() {
        var f = flight(ANC, OSL, "2026-03-01T06:00:00Z", delay: 120)
        f.departure.actual = f.departure.scheduled.addingTimeInterval(120 * 60)
        let p = KeepskyPrint.make(for: f, history: [f])
        XCTAssertLessThanOrEqual(p.traits.count, PrintTraits.maxShown)
        let all = PrintTraits.evaluate(flight: f, samples: p.samples, path: p.geoPath, history: [f])
        XCTAssertEqual(Array(all.prefix(3)), p.traits)
        let order = PrintTrait.allCases
        XCTAssertEqual(all, all.sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! })
    }

    func testSealNumberIsYourPlaceInTheLogbook() {
        let a = flight(LHR, JFK, "2026-01-10T10:00:00Z")
        let b = flight(JFK, LHR, "2026-01-20T10:00:00Z")
        var friend = flight(LHR, SIN, "2026-01-15T10:00:00Z")
        friend.friendName = "Sam"
        var cancelled = flight(LHR, SIN, "2026-01-16T10:00:00Z")
        cancelled.phase = .cancelled
        let all = [b, friend, cancelled, a]
        XCTAssertEqual(KeepskyPrint.sealNumber(for: a, among: all), 1)
        XCTAssertEqual(KeepskyPrint.sealNumber(for: b, among: all), 2)
        XCTAssertEqual(KeepskyPrint.sealLabel(42), "0042")
    }

    func testWeatherTexture() {
        XCTAssertEqual(PrintWeather.from(wmoCode: 0), .clear)
        XCTAssertEqual(PrintWeather.from(wmoCode: 3), .cloud)
        XCTAssertEqual(PrintWeather.from(wmoCode: 45), .fog)
        XCTAssertEqual(PrintWeather.from(wmoCode: 63), .rain)
        XCTAssertEqual(PrintWeather.from(wmoCode: 73), .snow)
        XCTAssertEqual(PrintWeather.from(wmoCode: 96), .thunder)
        XCTAssertEqual(PrintWeather.from(metar: "+TSRA", category: "IFR", ceilingFt: 800), .thunder)
        XCTAssertEqual(PrintWeather.from(metar: "-SN BR", category: nil, ceilingFt: nil), .snow)
        XCTAssertEqual(PrintWeather.from(metar: "BR", category: nil, ceilingFt: nil), .fog)
        XCTAssertEqual(PrintWeather.from(metar: nil, category: "VFR", ceilingFt: 1500), .cloud)
        XCTAssertEqual(PrintWeather.from(metar: nil, category: "VFR", ceilingFt: nil), .clear)

        let landing = date("2026-12-15T12:00:00Z")
        let near = AirportWeather(raw: "", category: "VFR", weather: "-RA", observed: landing.addingTimeInterval(-3600))
        let old = AirportWeather(raw: "", category: "VFR", weather: "-RA", observed: landing.addingTimeInterval(-5 * 3600))
        XCTAssertEqual(PrintWeather.atLanding(near, landing: landing), .rain)
        XCTAssertNil(PrintWeather.atLanding(old, landing: landing))
        XCTAssertNil(PrintWeather.atLanding(nil, landing: landing))
    }

    func testGalleryIsNewestFirstAndFiltersByTrait() {
        let now = date("2026-12-15T12:00:00Z")
        let a = flight(LHR, JFK, "2026-06-20T18:00:00Z")
        let b = flight(SFO, SIN, "2026-03-01T06:00:00Z")
        var friend = flight(SIN, SYD, "2026-07-01T00:00:00Z")
        friend.friendName = "Sam"
        let prints = PrintGallery.prints(flights: [b, friend, a], now: now)
        XCTAssertEqual(prints.map(\.fromCode), ["LHR", "SFO"])
        XCTAssertEqual(PrintGallery.filter(prints, by: .dateLine).map(\.fromCode), ["SFO"])
        XCTAssertTrue(PrintGallery.filter(prints, by: .polar).isEmpty)
        let present = PrintGallery.traits(in: prints)
        XCTAssertTrue(present.contains(.dateLine))
        XCTAssertFalse(present.contains(.polar))
    }

    func testYearInContrailsSlide() {
        let a = flight(LHR, JFK, "2026-06-20T18:00:00Z")
        let b = flight(SIN, SYD, "2026-07-01T00:00:00Z")
        let story = YearStory(year: 2026, flights: [a, b], now: date("2026-12-15T12:00:00Z"))
        let card = story.contrailsCard(id: 6)
        XCTAssertEqual(card?.id, 6)
        guard case .contrails(let paths)? = card?.visual else { return XCTFail("no contrails visual") }
        XCTAssertEqual(paths.count, 2)
        XCTAssertNil(YearStory(year: 2024, flights: [a, b], now: date("2026-12-15T12:00:00Z")).contrailsCard(id: 0))
    }
}
