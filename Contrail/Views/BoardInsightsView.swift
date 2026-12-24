import SwiftUI

/// An airport board at a glance: late flights hour by hour, the busiest airlines and the most delayed places.
struct BoardInsightsView: View {
    var rows: [BoardRow]
    var tz: TimeZone
    var arrivals: Bool
    @Environment(\.colorScheme) private var scheme

    private static func hourLabel(_ d: Date, tz: TimeZone) -> String {
        let f = DateFormatter()
        f.timeZone = tz
        f.locale = .current
        f.setLocalizedDateFormatFromTemplate("j")
        return f.string(from: d)
    }

    static func headline(_ s: BoardInsights.Summary, arrivals: Bool) -> String {
        arrivals ? String(localized: "\(s.late) of \(s.flights) arrivals running 15+ min late")
                 : String(localized: "\(s.late) of \(s.flights) departures running 15+ min late")
    }

    static func spokenHour(_ h: BoardInsights.Hour, tz: TimeZone) -> String {
        let when = Fmt.time(h.start, tz: tz)
        return String(localized: "\(when): \(h.flights) flights, \(h.late) late, median \(h.medianDelay) min")
    }

    var body: some View {
        let s = BoardInsights.summary(rows)
        let hours = BoardInsights.hours(rows, tz: tz)
        let most = max(1, hours.map(\.flights).max() ?? 1)
        let airlines = BoardInsights.busiestAirlines(rows)
        let delayed = BoardInsights.mostDelayed(rows)
        VStack(alignment: .leading, spacing: 12) {
            Text(Self.headline(s, arrivals: arrivals)).font(.headline)
                .foregroundStyle(s.flights > 0 && Double(s.late) / Double(s.flights) >= 0.3 ? Theme.warn : Color.primary)
            if s.cancelled > 0 {
                Label("\(s.cancelled) cancelled", systemImage: "xmark.circle").font(.footnote).foregroundStyle(Theme.bad)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(hours) { h in
                    VStack(spacing: 4) {
                        // The bar's height is its flights, so the number on top is the flight count. The median
                        // delay is in the spoken summary for each hour.
                        Text(h.flights > 0 ? String(h.flights) : " ").font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted)
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 3).fill(Theme.sky.opacity(scheme == .dark ? 0.4 : 0.55))
                                .frame(height: max(4, 70 * CGFloat(h.flights) / CGFloat(most)))
                            if h.late > 0 {
                                RoundedRectangle(cornerRadius: 3).fill(Theme.warn)
                                    .frame(height: max(4, 70 * CGFloat(h.late) / CGFloat(most)))
                            }
                        }
                        Text(Self.hourLabel(h.start, tz: tz)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.spokenHour(h, tz: tz))
                }
            }
            .frame(height: 110, alignment: .bottom)
            .chartAudio(ChartAudio.board(hours, headline: Self.headline(s, arrivals: arrivals), hourLabel: { Self.hourLabel($0, tz: tz) }))
            Text("Each bar is one hour's flights, with the count on top. The amber part is running 15+ min late.")
                .font(.caption2).foregroundStyle(Theme.muted)
            if !airlines.isEmpty {
                Text("Busiest airlines").font(.subheadline.weight(.semibold))
                ForEach(airlines) { t in
                    HStack {
                        Text(t.name).font(.subheadline)
                        Spacer()
                        Text(Fmt.flights(t.flights)).font(.subheadline.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if !delayed.isEmpty {
                Text(arrivals ? String(localized: "Most delayed arrivals from") : String(localized: "Most delayed departures to"))
                    .font(.subheadline.weight(.semibold))
                ForEach(delayed) { t in
                    HStack {
                        Text(t.name).font(.subheadline)
                        Spacer()
                        Text("about \(t.averageDelay) min late").font(.subheadline.monospacedDigit()).foregroundStyle(Theme.warn)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
