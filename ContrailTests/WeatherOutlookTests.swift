import XCTest
@testable import Contrail

private func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

final class WeatherOutlookTests: XCTestCase {
    private let ref = utc("2026-12-13T05:00:00Z")

    /// Morning fog at Delhi that lifts to mist, clears by afternoon, and may come back before dawn.
    private let delhi = """
    TAF VIDP 130500Z 1306/1412 VRB03KT 0300 FG VV001
      BECMG 1308/1310 1500 BR SCT010
      FM131500 27006KT 6000 NSW FEW030
      TEMPO 1400/1406 0500 FG BKN002=
    """

    func testParsesValidityAndGroups() throws {
        let f = try XCTUnwrap(WeatherOutlook.parse(delhi, reference: ref))
        XCTAssertEqual(f.validFrom, utc("2026-12-13T06:00:00Z"))
        XCTAssertEqual(f.validTo, utc("2026-12-14T12:00:00Z"))
        XCTAssertEqual(f.periods.map(\.kind), [.base, .becoming, .from, .temporary])
        let base = f.periods[0]
        XCTAssertEqual(base.conditions.visibilityM, 300)
        XCTAssertEqual(base.conditions.ceilingFt, 100)
        XCTAssertEqual(base.conditions.weather, ["FG"])
        XCTAssertEqual(base.end, utc("2026-12-13T15:00:00Z"), "the base group runs until the FM group")
    }

    func testDelhiFogAssessments() throws {
        let f = try XCTUnwrap(WeatherOutlook.parse(delhi, reference: ref))
        let dawn = WeatherOutlook.assessment(f, at: utc("2026-12-13T07:00:00Z"))
        XCTAssertEqual(dawn.impact, .severe)
        XCTAssertEqual(dawn.hazard, .denseFog)
        XCTAssertEqual(dawn.likelihood, .expected)

        // BECMG brings 1500 m in mist and scattered cloud only, so the fog's low ceiling goes too.
        let midday = WeatherOutlook.assessment(f, at: utc("2026-12-13T12:00:00Z"))
        XCTAssertEqual(midday.impact, .minor)
        XCTAssertEqual(midday.hazard, .haze)

        XCTAssertEqual(WeatherOutlook.assessment(f, at: utc("2026-12-13T18:00:00Z")).impact, .clear)

        let night = WeatherOutlook.assessment(f, at: utc("2026-12-14T03:00:00Z"))
        XCTAssertEqual(night.impact, .severe)
        XCTAssertEqual(night.hazard, .denseFog)
        XCTAssertEqual(night.likelihood, .atTimes)

        XCTAssertEqual(WeatherOutlook.assessment(f, at: utc("2026-12-14T13:00:00Z")), .calm)
    }

    func testWindowsAndConcerns() throws {
        let f = try XCTUnwrap(WeatherOutlook.parse(delhi, reference: ref))
        let all = WeatherOutlook.windows(f, from: f.validFrom, to: f.validTo)
        XCTAssertEqual(all.first?.start, f.validFrom)
        XCTAssertEqual(all.last?.end, f.validTo)
        for (a, b) in zip(all, all.dropFirst()) { XCTAssertEqual(a.end, b.start) }

        let bad = WeatherOutlook.concerns(f, from: f.validFrom, to: f.validTo)
        XCTAssertEqual(bad.count, 3)
        XCTAssertEqual(bad[0].end, utc("2026-12-13T08:00:00Z"))
        XCTAssertEqual(bad[1].assessment.impact, .minor)
        XCTAssertEqual(bad[2].start, utc("2026-12-14T00:00:00Z"))
        XCTAssertEqual(bad[2].end, utc("2026-12-14T06:00:00Z"))
    }

    func testAroundLooksEitherSideAndNotPastTheForecast() throws {
        let f = try XCTUnwrap(WeatherOutlook.parse(delhi, reference: ref))
        // 23:30 is clear itself, but the fog comes back within the hour after.
        let a = try XCTUnwrap(WeatherOutlook.around(f, utc("2026-12-13T23:30:00Z")))
        XCTAssertEqual(a.impact, .severe)
        XCTAssertNil(WeatherOutlook.around(f, utc("2026-12-14T14:00:00Z")))
    }

    func testThunderstormsTempoAndProb() throws {
        let raw = "TAF KORD 131720Z 1318/1424 22012KT P6SM SCT050 TEMPO 1320/1323 22025G38KT 2SM +TSRA BKN025CB "
            + "FM140200 30010KT P6SM FEW040 PROB30 1408/1412 3SM TSRA BKN030CB"
        let f = try XCTUnwrap(WeatherOutlook.parse(raw, reference: utc("2026-12-13T17:00:00Z")))
        XCTAssertEqual(WeatherOutlook.assessment(f, at: utc("2026-12-13T19:00:00Z")).impact, .clear)

        let storm = WeatherOutlook.assessment(f, at: utc("2026-12-13T21:00:00Z"))
        XCTAssertEqual(storm.impact, .severe)
        XCTAssertEqual(storm.hazard, .thunderstorms)
        XCTAssertEqual(storm.likelihood, .atTimes)
        XCTAssertEqual(WeatherOutlook.expectedDelayMinutes(storm), 30, accuracy: 0.001)

        XCTAssertEqual(WeatherOutlook.assessment(f, at: utc("2026-12-14T03:00:00Z")).impact, .clear)

        let maybe = WeatherOutlook.assessment(f, at: utc("2026-12-14T09:00:00Z"))
        XCTAssertEqual(maybe.impact, .severe)
        XCTAssertEqual(maybe.likelihood, .possible)
        XCTAssertEqual(maybe.probability, 30)
        XCTAssertEqual(WeatherOutlook.expectedDelayMinutes(maybe), 15, accuracy: 0.001)
        XCTAssertTrue(maybe.phrase.hasPrefix(WeatherOutlook.Hazard.thunderstorms.label))
    }

    func testProbTempoIsReadAsOneGroup() throws {
        let raw = "TAF EDDF 130500Z 1306/1412 25008KT 9999 SCT030 PROB40 TEMPO 1312/1316 SHSN"
        let f = try XCTUnwrap(WeatherOutlook.parse(raw, reference: ref))
        XCTAssertEqual(f.periods.map(\.kind), [.base, .probabilityTemporary(40)])
        let a = WeatherOutlook.assessment(f, at: utc("2026-12-13T13:00:00Z"))
        XCTAssertEqual(a.hazard, .snowIce)
        XCTAssertEqual(a.probability, 40)
    }

    func testCavokTempoDoesNotHideBecmgMist() throws {
        let raw = "TAF EGLL 130500Z 1306/1412 24010KT CAVOK BECMG 1310/1312 4000 BR BKN008 TEMPO 1314/1318 CAVOK"
        let f = try XCTUnwrap(WeatherOutlook.parse(raw, reference: ref))
        XCTAssertEqual(WeatherOutlook.assessment(f, at: utc("2026-12-13T07:00:00Z")).impact, .clear)
        let later = WeatherOutlook.assessment(f, at: utc("2026-12-13T15:00:00Z"))
        XCTAssertEqual(later.impact, .minor)
        XCTAssertEqual(later.likelihood, .expected)
    }

    func testMergeOnlyChangesWhatTheGroupStates() {
        var base = WeatherOutlook.Conditions()
        base.visibilityM = 300; base.ceilingFt = 100; base.weather = ["FG"]; base.windKt = 3
        var visOnly = WeatherOutlook.Conditions()
        visOnly.visibilityM = 2000
        let m = WeatherOutlook.merge(base, visOnly)
        XCTAssertEqual(m.visibilityM, 2000)
        XCTAssertEqual(m.ceilingFt, 100)
        XCTAssertEqual(m.weather, ["FG"])
        XCTAssertEqual(m.windKt, 3)

        var clouds = WeatherOutlook.Conditions()
        WeatherOutlook.apply("FEW020", to: &clouds)
        XCTAssertNil(WeatherOutlook.merge(base, clouds).ceilingFt)
    }

    func testStatuteMiles() {
        XCTAssertEqual(WeatherOutlook.statuteMiles("P6SM"), 6)
        XCTAssertEqual(WeatherOutlook.statuteMiles("3SM"), 3)
        XCTAssertEqual(WeatherOutlook.statuteMiles("1/2SM"), 0.5)
        XCTAssertEqual(WeatherOutlook.statuteMiles("M1/4SM"), 0.25)
        XCTAssertEqual(WeatherOutlook.statuteMiles("11/2SM"), 1.5)
        XCTAssertNil(WeatherOutlook.statuteMiles("9999"))

        let raw = "TAF KJFK 131130Z 1312/1418 18005KT 1 1/2SM BR OVC004"
        let f = WeatherOutlook.parse(raw, reference: ref)
        XCTAssertEqual(f?.periods.first?.conditions.visibilityM, 2414)
        XCTAssertEqual(f?.periods.first?.conditions.ceilingFt, 400)
    }

    func testWind() {
        XCTAssertEqual(WeatherOutlook.wind("24015G28KT")?.speed, 15)
        XCTAssertEqual(WeatherOutlook.wind("24015G28KT")?.gust, 28)
        XCTAssertEqual(WeatherOutlook.wind("VRB03KT")?.speed, 3)
        XCTAssertNil(WeatherOutlook.wind("VRB03KT")?.gust)
        XCTAssertEqual(WeatherOutlook.wind("05008MPS")?.speed, 16)
        XCTAssertNil(WeatherOutlook.wind("9999"))
        XCTAssertNil(WeatherOutlook.wind("TSRA"))
    }

    func testWeatherCodes() {
        for code in ["-RA", "+TSRA", "VCSH", "FG", "FZDZ", "BR", "SHSN", "TS"] { XCTAssertTrue(WeatherOutlook.isWeather(code), code) }
        for code in ["VIDP", "TAF", "CAVOK", "1306/1412", "VCBI", "NSW"] { XCTAssertFalse(WeatherOutlook.isWeather(code), code) }
        XCTAssertEqual(WeatherOutlook.cloudCeiling("BKN008"), 800)
        XCTAssertEqual(WeatherOutlook.cloudCeiling("OVC003CB"), 300)
        XCTAssertEqual(WeatherOutlook.cloudCeiling("VV002"), 200)
        XCTAssertNil(WeatherOutlook.cloudCeiling("SCT008"))
    }

    func testAssessRules() {
        var c = WeatherOutlook.Conditions()
        c.weather = ["FZRA"]
        XCTAssertEqual(WeatherOutlook.assess(c).impact, .severe)
        XCTAssertEqual(WeatherOutlook.assess(c).hazard, .snowIce)

        c = WeatherOutlook.Conditions()
        c.visibilityM = 400
        XCTAssertEqual(WeatherOutlook.assess(c).hazard, .lowVisibility, "no fog reported, so just low visibility")

        c = WeatherOutlook.Conditions()
        c.windKt = 20; c.gustKt = 42
        XCTAssertEqual(WeatherOutlook.assess(c).impact, .moderate)
        XCTAssertEqual(WeatherOutlook.assess(c).hazard, .strongWind)

        c = WeatherOutlook.Conditions()
        c.weather = ["VCTS"]
        XCTAssertEqual(WeatherOutlook.assess(c).impact, .moderate)

        XCTAssertEqual(WeatherOutlook.assess(WeatherOutlook.Conditions()).impact, .clear)
    }

    func testMonthRollover() throws {
        let f = try XCTUnwrap(WeatherOutlook.parse("TAF VABB 311700Z 3118/0124 27010KT 6000 HZ NSC", reference: utc("2026-12-31T17:00:00Z")))
        XCTAssertEqual(f.validFrom, utc("2026-12-31T18:00:00Z"))
        XCTAssertEqual(f.validTo, utc("2027-01-02T00:00:00Z"))
        XCTAssertEqual(WeatherOutlook.resolve(day: 31, hour: 18, reference: utc("2027-01-01T01:00:00Z")), utc("2026-12-31T18:00:00Z"))
    }

    func testRejectsNilAndGarbage() {
        XCTAssertNil(WeatherOutlook.parse("TAF VIDP 130500Z NIL=", reference: ref))
        XCTAssertNil(WeatherOutlook.parse("hello world", reference: ref))
        XCTAssertNil(WeatherOutlook.parse("TAF XXXX 130500Z 1306/1612 CAVOK", reference: ref), "longer than 36 hours")
    }

    func testDemoForecastsParse() throws {
        let now = utc("2026-12-13T05:20:00Z")
        let fog = try XCTUnwrap(WeatherOutlook.parse(DemoWeather.taf(icao: "VIDP", now: now, kind: .fog), reference: now))
        XCTAssertEqual(WeatherOutlook.assessment(fog, at: now.addingTimeInterval(3600)).hazard, .denseFog)
        let storms = try XCTUnwrap(WeatherOutlook.parse(DemoWeather.taf(icao: "KORD", now: now, kind: .storms), reference: now))
        XCTAssertEqual(WeatherOutlook.assessment(storms, at: now.addingTimeInterval(4 * 3600)).hazard, .thunderstorms)
        XCTAssertFalse(WeatherOutlook.concerns(storms, from: now, to: now.addingTimeInterval(30 * 3600)).isEmpty)
    }
}
