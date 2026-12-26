import Foundation

/// Made-up METAR and TAF built around the current time, so screenshot runs always show the weather outlook with
/// something in it. Only used by `ScreenshotScenario`; demo mode otherwise reads the real weather.
enum DemoWeather {
    enum Kind { case fog, storms }

    /// Which screenshot airports get which weather.
    static func kind(for code: String) -> Kind? {
        switch code {
        case "SFO", "DEL": return .fog
        case "ORD": return .storms
        default: return nil
        }
    }

    private static var utc: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    /// Start of the UTC hour.
    static func hourFloor(_ d: Date) -> Date {
        Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
    }

    /// "1306": day of the month and hour, in UTC.
    static func dayHour(_ d: Date) -> String {
        let c = utc.dateComponents([.day, .hour], from: d)
        return String(format: "%02d%02d", c.day ?? 1, c.hour ?? 0)
    }

    /// "130600": day, hour and minute, in UTC.
    static func dayHourMinute(_ d: Date) -> String {
        let c = utc.dateComponents([.day, .hour, .minute], from: d)
        return String(format: "%02d%02d%02d", c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
    }

    static func taf(icao: String, now: Date, kind: Kind) -> String {
        let t0 = hourFloor(now)
        func h(_ n: Double) -> Date { t0.addingTimeInterval(n * 3600) }
        func span(_ a: Double, _ b: Double) -> String { "\(dayHour(h(a)))/\(dayHour(h(b)))" }
        let head = "TAF \(icao) \(dayHourMinute(h(-1)))Z \(span(0, 30))"
        switch kind {
        case .fog:
            return "\(head) VRB03KT 0300 FG VV001 BECMG \(span(3, 4)) 3000 BR SCT008 FM\(dayHourMinute(h(8))) 27008KT 9999 NSW FEW030 "
                + "TEMPO \(span(20, 26)) 0800 FG BKN003="
        case .storms:
            return "\(head) 22012KT P6SM SCT050 TEMPO \(span(3, 8)) 22025G38KT 2SM +TSRA BKN025CB FM\(dayHourMinute(h(9))) 30010KT P6SM FEW040 "
                + "PROB30 \(span(14, 18)) 3SM TSRA BKN030CB="
        }
    }

    /// Current conditions to match the forecast's first hours.
    static func weather(for a: AirportRef, now: Date) -> AirportWeather? {
        guard let kind = kind(for: a.code), !a.icao.isEmpty else { return nil }
        var w: AirportWeather
        switch kind {
        case .fog:
            w = AirportWeather(raw: "METAR \(a.icao) \(dayHourMinute(hourFloor(now)))Z 00000KT 0300 FG VV001 08/07 Q1019")
            w.category = "LIFR"; w.tempC = 8; w.windKt = 0; w.visibilitySM = 0.2; w.weather = "FG"; w.ceilingFt = 100
        case .storms:
            w = AirportWeather(raw: "METAR \(a.icao) \(dayHourMinute(hourFloor(now)))Z 22012KT 10SM SCT050 27/18 A2992")
            w.category = "VFR"; w.tempC = 27; w.windKt = 12; w.windDir = 220; w.visibilitySM = 10
        }
        w.observed = hourFloor(now)
        w.taf = taf(icao: a.icao, now: now, kind: kind)
        return w
    }
}
