import SwiftUI

/// The weather hour by hour around landing, inside the On arrival card: the hour before, the landing hour (marked)
/// and the four after, each with its sky, temperature and chance of rain. From Open-Meteo (free, no key). Shows
/// nothing at all until there is a forecast, so a landing beyond the forecast's reach leaves the card as it was.
struct ArrivalWeatherStrip: View {
    var flight: Flight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hours: [ArrivalWeather.Forecast] = []

    var body: some View {
        let f = flight
        let landing = FlightClock.landing(f)
        let tz = f.arrival.airport.timeZone
        let landingIndex = ArrivalWeather.closestIndex(hours, to: landing)
        Group {
            if !hours.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    Text("Weather around landing").font(.subheadline.weight(.semibold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(hours.enumerated()), id: \.element.time) { i, h in
                                HourCell(hour: h, tz: tz, isLanding: i == landingIndex)
                            }
                        }
                    }
                    .scrollClipDisabled()
                    OpenMeteoCredit()
                }
                .transition(.opacity)
            }
        }
        .task(id: f.id.uuidString + "\(Int(landing.timeIntervalSince1970 / 1800))") {
            let loaded = ScreenshotScenario.demoWeather
                ? ArrivalWeather.demoStrip(landing: landing)
                : await ArrivalWeather.fetchStrip(for: f.arrival.airport, landing: landing)
            withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { hours = loaded }
        }
    }

    static func temperature(_ c: Double) -> String {
        Measurement(value: c, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func hourLabel(_ d: Date, tz: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = tz
        return d.formatted(style)
    }

    private struct HourCell: View {
        var hour: ArrivalWeather.Forecast
        var tz: TimeZone
        var isLanding: Bool

        var body: some View {
            let time = ArrivalWeatherStrip.hourLabel(hour.time, tz: tz)
            let temp = ArrivalWeatherStrip.temperature(hour.tempC)
            let rain = hour.precipitationChance ?? 0
            VStack(spacing: 4) {
                Text(isLanding ? String(localized: "Land") : time)
                    .font(.caption2.weight(isLanding ? .bold : .regular).monospacedDigit())
                    .foregroundStyle(isLanding ? Theme.route : Theme.muted)
                    .lineLimit(1)
                Image(systemName: hour.symbol)
                    .symbolRenderingMode(.multicolor)
                    .font(.title3)
                    .frame(height: 24)
                Text(temp).font(.subheadline.weight(.semibold).monospacedDigit())
                Text(verbatim: rain >= 20 ? "\(rain)%" : " ")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.sky)
            }
            .frame(minWidth: 52)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isLanding ? Theme.route.opacity(0.12) : Theme.line.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isLanding ? Theme.route.opacity(0.6) : .clear, lineWidth: 1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility(time: time, temp: temp, rain: rain))
        }

        private func accessibility(time: String, temp: String, rain: Int) -> String {
            let when = isLanding ? String(localized: "When you land, \(time)") : time
            if rain >= 20 { return String(localized: "\(when): \(hour.summary), \(temp), \(rain)% chance of rain") }
            return String(localized: "\(when): \(hour.summary), \(temp)")
        }
    }
}
