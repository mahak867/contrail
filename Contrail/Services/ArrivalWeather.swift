import Foundation

/// The weather forecast for when you land, from Open-Meteo (free, no key, no account).
/// Parsing is pure so it is easy to test; `fetch` is the only part that touches the network.
enum ArrivalWeather {
    struct Forecast: Equatable {
        var time: Date
        var tempC: Double
        /// Chance of rain or snow in that hour, 0 to 100.
        var precipitationChance: Int?
        /// WMO weather code.
        var code: Int

        var summary: String { ArrivalWeather.describe(code) }
        var symbol: String { ArrivalWeather.symbol(code) }
    }

    static func url(lat: Double, lon: Double) -> URL? {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", lat)), .init(name: "longitude", value: String(format: "%.4f", lon)),
            .init(name: "hourly", value: "temperature_2m,precipitation_probability,weather_code"),
            .init(name: "timeformat", value: "unixtime"), .init(name: "forecast_days", value: "16")
        ]
        return c.url
    }

    private struct Response: Decodable {
        struct Hourly: Decodable {
            var time: [Double]
            var temperature_2m: [Double?]
            var precipitation_probability: [Int?]?
            var weather_code: [Int?]
        }
        var hourly: Hourly
    }

    /// The hour closest to `at`, or nil when the forecast doesn't reach that far (more than 90 minutes away from any hour).
    static func parse(_ data: Data, at: Date) -> Forecast? {
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let h = r.hourly
        let n = min(h.time.count, h.temperature_2m.count, h.weather_code.count)
        guard n > 0 else { return nil }
        let target = at.timeIntervalSince1970
        var best: Int?
        for i in 0..<n where h.temperature_2m[i] != nil && h.weather_code[i] != nil {
            if best == nil || abs(h.time[i] - target) < abs(h.time[best!] - target) { best = i }
        }
        guard let i = best, abs(h.time[i] - target) <= 90 * 60, let t = h.temperature_2m[i], let code = h.weather_code[i] else { return nil }
        let rain = h.precipitation_probability.flatMap { i < $0.count ? $0[i] : nil }
        return Forecast(time: Date(timeIntervalSince1970: h.time[i]), tempC: t, precipitationChance: rain, code: code)
    }

    /// Every hour of the forecast that has a temperature and a weather code, earliest first.
    static func parseHours(_ data: Data) -> [Forecast] {
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        let h = r.hourly
        let n = min(h.time.count, h.temperature_2m.count, h.weather_code.count)
        var out: [Forecast] = []
        for i in 0..<n {
            guard let t = h.temperature_2m[i], let code = h.weather_code[i] else { continue }
            let rain = h.precipitation_probability.flatMap { i < $0.count ? $0[i] : nil }
            out.append(Forecast(time: Date(timeIntervalSince1970: h.time[i]), tempC: t, precipitationChance: rain, code: code))
        }
        return out.sorted { $0.time < $1.time }
    }

    /// The hours around landing for the strip: `before` hours ahead of the hour closest to `landing` and `after` hours
    /// following it. Empty when no hour is within 90 minutes of landing (the forecast doesn't reach that far).
    static func window(_ hours: [Forecast], around landing: Date, before: Int = 1, after: Int = 4) -> [Forecast] {
        let sorted = hours.sorted { $0.time < $1.time }
        guard let i = closestIndex(sorted, to: landing) else { return [] }
        let lo = max(0, i - max(0, before)), hi = min(sorted.count - 1, i + max(0, after))
        return Array(sorted[lo...hi])
    }

    /// The hour closest to `date`, when one is within 90 minutes of it.
    static func closestIndex(_ hours: [Forecast], to date: Date) -> Int? {
        guard let i = hours.indices.min(by: { abs(hours[$0].time.timeIntervalSince(date)) < abs(hours[$1].time.timeIntervalSince(date)) }),
              abs(hours[i].time.timeIntervalSince(date)) <= 90 * 60 else { return nil }
        return i
    }

    /// The hours around landing at the arrival airport. Shares its request (and the HTTP cache) with `fetch`.
    static func fetchStrip(for a: AirportRef, landing: Date) async -> [Forecast] {
        guard a.lat != 0 || a.lon != 0, let u = url(lat: a.lat, lon: a.lon),
              landing.timeIntervalSinceNow < 15 * 86400, landing.timeIntervalSinceNow > -3 * 3600 else { return [] }
        guard let data = try? await HTTP.get(u, ttl: 1800) else { return [] }
        return window(parseHours(data), around: landing)
    }

    /// Made-up hours for screenshot runs (`-contrail.shot.weather`): a shower passing through around landing.
    static func demoStrip(landing: Date) -> [Forecast] {
        let hour = (landing.timeIntervalSince1970 / 3600).rounded() * 3600
        let temps: [Double] = [17.6, 16.4, 15.2, 15.8, 17.1, 18.3]
        let rain: [Int] = [10, 35, 70, 45, 15, 5]
        let codes: [Int] = [2, 3, 61, 80, 2, 1]
        return (0..<6).map { k in
            Forecast(time: Date(timeIntervalSince1970: hour + Double(k - 1) * 3600), tempC: temps[k], precipitationChance: rain[k], code: codes[k])
        }
    }

    static func fetch(for a: AirportRef, at: Date) async -> Forecast? {
        guard a.lat != 0 || a.lon != 0, let u = url(lat: a.lat, lon: a.lon),
              at.timeIntervalSinceNow < 15 * 86400, at.timeIntervalSinceNow > -3 * 3600 else { return nil }
        guard let data = try? await HTTP.get(u, ttl: 1800) else { return nil }
        return parse(data, at: at)
    }

    /// Plain words for a WMO weather code.
    static func describe(_ code: Int) -> String {
        switch code {
        case 0: return String(localized: "Clear")
        case 1, 2: return String(localized: "Partly cloudy")
        case 3: return String(localized: "Cloudy")
        case 45, 48: return String(localized: "Fog")
        case 51...57: return String(localized: "Drizzle")
        case 61...67, 80...82: return String(localized: "Rain")
        case 71...77, 85, 86: return String(localized: "Snow")
        case 95...99: return String(localized: "Thunderstorms")
        default: return String(localized: "Mixed weather")
        }
    }

    static func symbol(_ code: Int) -> String {
        switch code {
        case 0: return "sun.max"
        case 1, 2: return "cloud.sun"
        case 3: return "cloud"
        case 45, 48: return "cloud.fog"
        case 51...57: return "cloud.drizzle"
        case 61...67, 80...82: return "cloud.rain"
        case 71...77, 85, 86: return "cloud.snow"
        case 95...99: return "cloud.bolt.rain"
        default: return "cloud.sun"
        }
    }
}
