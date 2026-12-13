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
