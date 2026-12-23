import SwiftUI

extension WeatherOutlook.Impact {
    var color: Color {
        switch self {
        case .clear: return Theme.ok
        case .minor: return Theme.sky
        case .moderate: return Theme.warn
        case .severe: return Theme.bad
        }
    }

    var systemImage: String {
        switch self {
        case .clear: return "checkmark.circle.fill"
        case .minor: return "info.circle.fill"
        case .moderate: return "exclamationmark.triangle.fill"
        case .severe: return "exclamationmark.octagon.fill"
        }
    }
}

/// The hours a forecast covers as one coloured bar, with a magenta tick at one moment (your departure or landing).
/// Decorative: the rows and sentences next to it say the same in words.
struct OutlookStrip: View {
    var windows: [WeatherOutlook.Window]
    var marker: Date?
    var tz: TimeZone

    var body: some View {
        if let first = windows.first, let last = windows.last {
            let span = max(1, last.end.timeIntervalSince(first.start))
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.line)
                            ForEach(windows) { w in
                                Rectangle()
                                    .fill(w.assessment.impact.color.opacity(w.assessment.likelihood == .expected ? 0.85 : 0.45))
                                    .frame(width: max(1, g.size.width * w.end.timeIntervalSince(w.start) / span))
                                    .offset(x: g.size.width * w.start.timeIntervalSince(first.start) / span)
                            }
                        }
                        .frame(height: 12)
                        .clipShape(Capsule())
                        if let marker, marker >= first.start, marker <= last.end {
                            let x = g.size.width * marker.timeIntervalSince(first.start) / span
                            Capsule().fill(Theme.route)
                                .frame(width: 4, height: 22)
                                .offset(x: min(max(0, x - 2), max(0, g.size.width - 4)))
                        }
                    }
                    .frame(width: g.size.width, height: 22, alignment: .leading)
                }
                .frame(height: 22)
                HStack {
                    Text("\(Fmt.day(first.start, tz: tz)) \(Fmt.time(first.start, tz: tz))")
                    Spacer()
                    Text("\(Fmt.day(last.end, tz: tz)) \(Fmt.time(last.end, tz: tz))")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.muted)
            }
            .accessibilityHidden(true)
        }
    }
}

/// One stretch of the forecast that could slow flights down: what, how sure, and when.
struct OutlookWindowRow: View {
    var window: WeatherOutlook.Window
    var tz: TimeZone

    static func range(_ w: WeatherOutlook.Window, tz: TimeZone) -> String {
        "\(Fmt.day(w.start, tz: tz)) \(Fmt.time(w.start, tz: tz)) – \(Fmt.time(w.end, tz: tz))"
    }

    var body: some View {
        let a = window.assessment
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: a.hazard?.systemImage ?? "cloud")
                .foregroundStyle(a.impact.color)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.phrase).font(.subheadline.weight(.semibold))
                Text(Self.range(window, tz: tz)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What one airport's forecast says around a moment, the strip of the hours ahead and the stretches that matter.
struct OutlookSection: View {
    var airport: AirportRef
    var weather: AirportWeather?
    var weatherOn: Bool
    /// Your departure or landing; nil on the airport screen.
    var moment: Date?
    var momentTitle: String?
    var now: Date

    static let horizon: TimeInterval = 30 * 3600

    var body: some View {
        let tz = airport.timeZone
        VStack(alignment: .leading, spacing: 8) {
            if let momentTitle {
                HStack(alignment: .firstTextBaseline) {
                    Text(airport.code).font(.headline)
                    Text(momentTitle).font(.subheadline).foregroundStyle(Theme.muted)
                    Spacer()
                }
            }
            if let w = weather {
                if let raw = w.taf, let fc = WeatherOutlook.parse(raw, reference: now) {
                    if let moment {
                        if let at = WeatherOutlook.around(fc, moment) {
                            Label(at.impact == .clear ? String(localized: "No weather concerns around then") : at.phrase, systemImage: at.impact.systemImage)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(at.impact.color)
                            if at.impact >= .moderate {
                                Text(at.impact.label).font(.footnote).foregroundStyle(Theme.muted)
                            }
                        } else {
                            Text("The forecast for \(airport.code) runs until \(Fmt.time(fc.validTo, tz: tz)) and doesn't reach your time yet. It's updated every few hours.")
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                    let all = WeatherOutlook.windows(fc, from: now, to: now.addingTimeInterval(Self.horizon))
                    OutlookStrip(windows: all, marker: moment, tz: tz)
                    let concerns = all.filter { $0.assessment.impact >= .minor }
                    if concerns.isEmpty {
                        Text("Nothing in the forecast that usually slows flights.").font(.footnote).foregroundStyle(Theme.muted)
                    } else {
                        ForEach(concerns.prefix(4)) { OutlookWindowRow(window: $0, tz: tz) }
                    }
                } else {
                    Text(w.taf == nil ? String(localized: "\(airport.code) doesn't publish a forecast.") : String(localized: "Couldn't read the forecast for \(airport.code)."))
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            } else if !weatherOn {
                Text("Airport weather is off in Settings.").font(.footnote).foregroundStyle(Theme.muted)
            } else if airport.icao.isEmpty {
                Text("No weather station code for this airport.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                Text("Loading the forecast…").font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }
}

/// Flight detail: the forecast at both ends, around your departure and your landing.
struct OutlookCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    var now: Date

    /// The worst of the two ends, for the card's status bar.
    static func worst(_ f: Flight, weather: [String: AirportWeather], now: Date) -> WeatherOutlook.Impact {
        var worst = WeatherOutlook.Impact.clear
        for (a, moment) in [(f.departure.airport, f.departure.best), (f.arrival.airport, FlightClock.landing(f))] {
            guard let raw = weather[a.code]?.taf, let fc = WeatherOutlook.parse(raw, reference: now),
                  let at = WeatherOutlook.around(fc, moment) else { continue }
            worst = max(worst, at.impact)
        }
        return worst
    }

    var body: some View {
        let f = flight
        let worst = Self.worst(f, weather: model.weather, now: now)
        let departed = FlightClock.phase(f, at: now).hasDeparted
        DetailCard(title: String(localized: "Weather outlook"), systemImage: "cloud.sun.rain", accent: worst >= .moderate ? worst.color : nil) {
            if !departed {
                OutlookSection(airport: f.departure.airport, weather: model.weather[f.departure.airport.code], weatherOn: model.settings.useWeather,
                               moment: f.departure.best,
                               momentTitle: String(localized: "Departure \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone))"), now: now)
                Divider()
            }
            OutlookSection(airport: f.arrival.airport, weather: model.weather[f.arrival.airport.code], weatherOn: model.settings.useWeather,
                           moment: FlightClock.landing(f),
                           momentTitle: String(localized: "Wheels down \(Fmt.time(FlightClock.landing(f), tz: f.arrival.airport.timeZone))", comment: "Outlook: the runway landing time, which is earlier than the at-the-gate arrival time shown above"), now: now)
            Text("From each airport's official forecast (TAF). The magenta mark is your time. A forecast can change, so check again closer to the day.")
                .font(.caption2).foregroundStyle(Theme.muted)
        }
        .task {
            await model.loadConditions(f.departure.airport)
            await model.loadConditions(f.arrival.airport)
        }
    }
}
