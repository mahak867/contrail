import Foundation

/// A chart told in plain values: what VoiceOver plays as an Audio Graph and reads as the chart's summary.
/// Built from the same data the bars are drawn from, never from mid-animation heights. Pure, so it is easy to test;
/// `ChartAudioDescriptor` turns it into the system's chart descriptor.
struct ChartAudio: Equatable {
    /// How a value on the vertical axis is said aloud.
    enum Unit: Equatable {
        case percent, minutes, flights, hours, count
    }

    struct Point: Equatable {
        /// The category on the horizontal axis; always one of `categories`.
        var x: String
        var y: Double
        /// What VoiceOver says for this point when the person moves through the graph.
        var label: String
    }

    struct Series: Equatable {
        var name: String
        var points: [Point]
    }

    var title: String
    var summary: String
    var xTitle: String
    /// Horizontal axis categories, in drawing order, each one unique.
    var categories: [String]
    var yTitle: String
    var unit: Unit
    var yRange: ClosedRange<Double>
    var series: [Series]

    /// What VoiceOver reads as the chart's value: the summary, then every point of the first series in order,
    /// so swiping to the chart still tells the whole story without the Audio Graph.
    var spokenValue: String {
        ([summary] + (series.first?.points.map(\.label) ?? []))
            .map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
    }

    /// "62 percent", "1 hour 5 minutes", "3 flights", "4.5 hours".
    static func spoken(_ y: Double, unit: Unit) -> String {
        switch unit {
        case .percent: return String(localized: "\(Int(y.rounded())) percent")
        case .minutes: return Fmt.spokenDuration(max(0, y.rounded()) * 60)
        case .flights: return Fmt.flights(Int(y.rounded()))
        case .hours: return String(localized: "\(Fmt.number(y, digits: 1)) hours")
        case .count: return Fmt.number(y)
        }
    }

    /// The axis runs from zero to the highest value (0 to 100 for chances), and never collapses to nothing.
    static func range(_ values: [Double], unit: Unit) -> ClosedRange<Double> {
        if unit == .percent { return 0...100 }
        let top = values.max() ?? 0
        return 0...max(1, top)
    }

    /// The system wants each category once. Repeats (two "9 AM" hours across midnight) get a counter: "9 AM (2)".
    static func uniqued(_ labels: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return labels.map { l -> String in
            let n = (seen[l] ?? 0) + 1
            seen[l] = n
            return n == 1 ? l : "\(l) (\(n))"
        }
    }

    /// One series over labelled categories, with the axis and point labels filled in.
    static func single(title: String, summary: String, xTitle: String, yTitle: String, unit: Unit, seriesName: String,
                       labels: [String], values: [Double], pointLabels: [String]) -> ChartAudio {
        let cats = uniqued(labels)
        let points = zip(cats.indices, cats).map { i, c in
            Point(x: c, y: values[i], label: i < pointLabels.count ? pointLabels[i] : "\(labels[i]): \(spoken(values[i], unit: unit))")
        }
        return ChartAudio(title: title, summary: summary, xTitle: xTitle, categories: cats, yTitle: yTitle, unit: unit,
                          yRange: range(values, unit: unit), series: [Series(name: seriesName, points: points)])
    }
}

// MARK: - The app's charts

extension ChartAudio {
    /// The delay forecast's five bars: chance of on time, 15–29, 30–59, 60+ minutes late and cancelled.
    static func forecast(_ fo: DelayForecast) -> ChartAudio {
        let labels = Array(DelayForecast.bucketLabels.prefix(fo.buckets.count))
        let pct = fo.buckets.prefix(labels.count).map { ($0 * 100).rounded() }
        var summary = fo.expectedMinutes < 10 ? String(localized: "Likely on time") : String(localized: "About \(fo.expectedMinutes) min late")
        if let i = pct.indices.max(by: { pct[$0] < pct[$1] }) {
            summary += ". " + String(localized: "Most likely: \(labels[i]), \(Int(pct[i])) percent")
        }
        return single(title: String(localized: "Delay forecast"), summary: summary,
                      xTitle: String(localized: "Departure delay"), yTitle: String(localized: "Chance"), unit: .percent,
                      seriesName: String(localized: "Delay forecast"), labels: labels, values: pct,
                      pointLabels: zip(labels, pct).map { "\($0): " + spoken($1, unit: .percent) })
    }

    /// The on-time record: minutes late on arrival for each recent day, oldest first. Cancelled days sit at zero and say so.
    static func history(_ flights: [Flight]) -> ChartAudio {
        let days = flights.sorted { $0.departure.scheduled < $1.departure.scheduled }
        let labels = days.map { Fmt.day($0.departure.scheduled, tz: $0.departure.airport.timeZone) }
        let values = days.map { $0.phase == .cancelled ? 0 : Double(max(0, $0.arrival.delayMinutes)) }
        let summary = OnTimeSummary(days)
        var text = String(localized: "On time \(summary.onTime) of \(days.count) days")
        if summary.worstDelay >= 5 {
            text += ". " + String(localized: "Worst: \(Fmt.spokenDuration(Double(summary.worstDelay) * 60)) late")
        }
        if summary.cancelled > 0 { text += ". " + String(localized: "\(summary.cancelled) cancelled") }
        return single(title: String(localized: "On-time record"), summary: text,
                      xTitle: String(localized: "Day"), yTitle: String(localized: "Minutes late on arrival"), unit: .minutes,
                      seriesName: String(localized: "Arrival delay"), labels: labels, values: values,
                      pointLabels: days.map(spokenDay))
    }

    /// "Mon 15 Dec: 25 minutes late", "Tue 16 Dec: cancelled": one day of the on-time record, in words.
    static func spokenDay(_ x: Flight) -> String {
        let day = Fmt.day(x.departure.scheduled, tz: x.departure.airport.timeZone)
        let d = max(0, x.arrival.delayMinutes)
        let status: String
        if x.phase == .cancelled { status = String(localized: "cancelled") }
        else if d >= 5 { status = String(localized: "\(Fmt.spokenDuration(Double(d) * 60)) late") }
        else { status = String(localized: "on time") }
        return "\(day): \(status)"
    }

    /// Passport's monthly (or, for all time, yearly) bars of flights or hours.
    static func passport(_ buckets: [PassportBucket], hours: Bool, perYear: Bool) -> ChartAudio {
        let metric = hours ? String(localized: "Hours") : String(localized: "Flights")
        let unit: Unit = hours ? .hours : .flights
        let values = buckets.map { hours ? $0.hours : Double($0.flights) }
        let labels = buckets.map(\.label)
        let pointLabels = zip(labels, values).map { "\($0): " + spoken($1, unit: unit) }
        let best = values.indices.filter { values[$0] > 0 }.max { values[$0] < values[$1] }
        let summary = best.map { String(localized: "Highest: \(pointLabels[$0]).") } ?? String(localized: "No data")
        return single(title: perYear ? String(localized: "\(metric) per year") : String(localized: "\(metric) per month"),
                      summary: summary, xTitle: perYear ? String(localized: "Year") : String(localized: "Month"),
                      yTitle: metric, unit: unit, seriesName: metric, labels: labels, values: values, pointLabels: pointLabels)
    }

    /// Why you fly: flights per travel reason.
    static func reasons(_ rows: [ReasonSummary]) -> ChartAudio {
        let labels = rows.map { $0.reason.label }
        let values = rows.map { Double($0.flights) }
        let pointLabels = rows.map { String(localized: "\($0.reason.label): \(Fmt.flights($0.flights)), \(Fmt.number($0.hours)) hours") }
        let best = values.indices.filter { values[$0] > 0 }.max { values[$0] < values[$1] }
        let summary = best.map { String(localized: "Highest: \(pointLabels[$0]).") } ?? String(localized: "No data")
        return single(title: String(localized: "Why you fly"), summary: summary, xTitle: String(localized: "Reason"),
                      yTitle: String(localized: "Flights"), unit: .flights, seriesName: String(localized: "Flights"),
                      labels: labels, values: values, pointLabels: pointLabels)
    }

    /// The airport board hour by hour: all flights and the ones running 15+ minutes late, as two series.
    static func board(_ hours: [BoardInsights.Hour], headline: String, hourLabel: (Date) -> String) -> ChartAudio {
        let cats = uniqued(hours.map { hourLabel($0.start) })
        let total = zip(cats, hours).map { c, h in
            Point(x: c, y: Double(h.flights), label: String(localized: "\(c): \(h.flights) flights, \(h.late) late, median \(h.medianDelay) min"))
        }
        let late = zip(cats, hours).map { c, h in
            Point(x: c, y: Double(h.late), label: String(localized: "\(c): \(h.late) running late"))
        }
        return ChartAudio(title: String(localized: "Board at a glance"), summary: headline, xTitle: String(localized: "Hour"),
                          categories: cats, yTitle: String(localized: "Flights"), unit: .count,
                          yRange: range(hours.map { Double($0.flights) }, unit: .count),
                          series: [Series(name: String(localized: "Flights"), points: total),
                                   Series(name: String(localized: "Running late"), points: late)])
    }
}
