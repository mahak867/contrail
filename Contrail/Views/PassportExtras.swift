import SwiftUI
import Charts

// MARK: - Monthly chart

/// Flights or hours per month of the selected year, or per year for all-time. Bars rise in with the stagger token.
struct MonthlyChartCard: View {
    var stats: PassportStats
    var year: Int?

    enum Metric: String, CaseIterable, Identifiable {
        case flights = "Flights", hours = "Hours"
        var id: String { rawValue }
        var title: String { self == .flights ? String(localized: "Flights") : String(localized: "Hours") }
    }

    @State private var metric: Metric = .flights
    @State private var revealed: Set<Int> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func value(_ b: PassportBucket) -> Double { metric == .flights ? Double(b.flights) : b.hours }

    var body: some View {
        let buckets = stats.buckets(year: year)
        let top = max(1, buckets.map { value($0) }.max() ?? 1)
        // What VoiceOver reads and plays: the final values, never the mid-reveal bar heights.
        let audio = ChartAudio.passport(buckets, hours: metric == .hours, perYear: year == nil)
        Card(title: year == nil ? String(localized: "\(metric.title) per year") : String(localized: "\(metric.title) per month"), systemImage: "chart.bar.fill") {
            Picker("Measure", selection: $metric) {
                ForEach(Metric.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .sensoryFeedback(.selection, trigger: metric)

            if stats.flights.isEmpty {
                Text("Bars appear once you have completed flights.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                Chart(buckets) { b in
                    BarMark(x: .value("Period", b.label), y: .value(metric.title, revealed.contains(b.id) ? value(b) : 0))
                        .foregroundStyle(Theme.route)
                        .cornerRadius(4)
                        .accessibilityLabel(b.label)
                        .accessibilityValue(metric == .flights ? Fmt.flights(b.flights) : String(localized: "\(Fmt.number(b.hours, digits: 1)) hours"))
                }
                .chartYScale(domain: 0...(top * 1.15))
                .chartXAxis {
                    AxisMarks { _ in AxisValueLabel() }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine().foregroundStyle(Theme.line)
                        AxisValueLabel()
                    }
                }
                .font(.caption2)
                .frame(height: 170)
                .contrailAnimation(Theme.Motion.smooth, value: metric)
                // One spoken summary of the whole chart (final values, never the mid-reveal bar heights).
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(year == nil ? String(localized: "\(metric.title) per year chart") : String(localized: "\(metric.title) per month chart"))
                .accessibilityValue(audio.spokenValue)
                // Swift Charts makes its own Audio Graph, but from the animated heights; this one uses the final values.
                .accessibilityChartDescriptor(ChartAudioDescriptor(chart: audio))
                .task(id: "\(year ?? 0)-\(buckets.count)-\(stats.flights.count)") { reveal(buckets.map(\.id)) }
            }
        }
    }

    private func reveal(_ ids: [Int]) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { revealed = [] }
        for (i, id) in ids.enumerated() {
            withAnimation(Theme.Motion.resolve(Theme.Motion.stagger(i), reduceMotion: reduceMotion)) { _ = revealed.insert(id) }
        }
    }
}

// MARK: - Long layovers

struct LayoversCard: View {
    var stats: PassportStats
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let list = stats.longLayovers
        Card(title: String(localized: "Long layovers"), systemImage: "moon.zzz") {
            if list.isEmpty {
                Text("Connections of 8 to 24 hours between your flights show up here.").font(.footnote).foregroundStyle(Theme.muted)
            }
            ForEach(list.prefix(8)) { l in
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.airport.code).font(.system(.headline, design: .rounded).weight(.bold))
                        Text(l.airport.city).font(.caption).foregroundStyle(Theme.muted)
                    }
                    if !typeSize.isAccessibilitySize { Spacer() }
                    VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                        Text(Fmt.duration(Double(l.minutes) * 60)).font(.subheadline.weight(.semibold).monospacedDigit())
                        Text(Fmt.dayYear(l.date, tz: l.airport.timeZone)).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Layover at \(l.airport.city), \(l.airport.code), \(Fmt.spokenDuration(Double(l.minutes) * 60)), \(Fmt.dayYear(l.date, tz: l.airport.timeZone))")
            }
            if list.count > 8 { Text("and \(list.count - 8) more").font(.caption).foregroundStyle(Theme.muted) }
        }
    }
}

// MARK: - Travel reasons

struct ReasonsCard: View {
    var stats: PassportStats
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 22
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth: CGFloat = 78
    @ScaledMetric(relativeTo: .subheadline) private var countWidth: CGFloat = 52
    @Environment(\.dynamicTypeSize) private var typeSize

    static func icon(_ r: TravelReason) -> String {
        switch r {
        case .personal: return "figure.walk"
        case .business: return "briefcase.fill"
        case .crew: return "person.2.fill"
        }
    }

    var body: some View {
        let rows = stats.reasonBreakdown
        let maxFlights = max(1, rows.map(\.flights).max() ?? 1)
        Card(title: String(localized: "Why you fly"), systemImage: "briefcase") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { r in
                    let stacked = typeSize.isAccessibilitySize
                    let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        HStack(spacing: 10) {
                            Image(systemName: Self.icon(r.reason)).frame(width: iconWidth).foregroundStyle(Theme.route)
                            Text(r.reason.label).font(.subheadline.weight(.semibold)).frame(width: stacked ? nil : labelWidth, alignment: .leading)
                        }
                        GeometryReader { g in
                            Capsule().fill(Theme.route.opacity(0.75))
                                .frame(width: r.flights == 0 ? 0 : max(4, g.size.width * CGFloat(r.flights) / CGFloat(maxFlights)))
                        }.frame(height: 6)
                        VStack(alignment: stacked ? .leading : .trailing, spacing: 0) {
                            Text("\(r.flights)").font(.subheadline.monospacedDigit())
                            Text(Fmt.hours(r.hours)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted)
                        }.frame(minWidth: stacked ? nil : countWidth, alignment: stacked ? .leading : .trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "\(r.reason.label): \(Fmt.flights(r.flights)), \(Fmt.number(r.hours)) hours"))
                }
            }
            // The three bars as one chart element with an Audio Graph; each reason is still read in the value.
            .chartAudio(ChartAudio.reasons(rows))
            Text("Flights without a reason count as Personal. Set one on a flight's detail page.").font(.caption).foregroundStyle(Theme.muted)
        }
    }
}

// MARK: - Aircraft report

struct AircraftReportCard: View {
    var stats: PassportStats
    @ScaledMetric(relativeTo: .caption) private var hoursWidth: CGFloat = 62

    var body: some View {
        let report = stats.aircraftReport
        Card(title: String(localized: "Aircraft report"), systemImage: "airplane") {
            if report.types.isEmpty && report.distinctTails == 0 {
                Text("Aircraft types and tail numbers appear as your flights fill them in.").font(.footnote).foregroundStyle(Theme.muted)
            }
            ForEach(report.types.prefix(5)) { t in
                HStack {
                    Text(t.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer()
                    Text("\(t.flights)×").font(.subheadline.monospacedDigit())
                    Text(Fmt.hours(t.hours, digits: 1)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                        .frame(minWidth: hoursWidth, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "\(t.name): \(Fmt.flights(t.flights)), \(Fmt.number(t.hours, digits: 1)) hours"))
            }
            if report.distinctTails > 0 {
                Divider()
                HStack {
                    Label("Distinct tails flown", systemImage: "number")
                    Spacer()
                    Text("\(report.distinctTails)").font(.subheadline.weight(.semibold).monospacedDigit())
                }
                .font(.subheadline)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Distinct tails flown")
                .accessibilityValue("\(report.distinctTails)")
                if let t = report.topTail {
                    HStack {
                        Label("Most-flown tail", systemImage: "star")
                        Spacer()
                        Text("\(t.registration) · \(t.count)×").font(.subheadline.weight(.semibold).monospaced())
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Most-flown tail")
                    .accessibilityValue(String(localized: "\(t.registration), \(Fmt.flights(t.count))"))
                }
            }
        }
    }
}

// MARK: - Sticker

/// The year's routes on a flat world projection plus the headline numbers, on a transparent background.
/// Colours are fixed (not themed) because the image leaves the app and lands on any background.
struct StickerView: View {
    var label: String
    var flights: [Flight]
    var stats: PassportStats
    var miles: Bool

    private static let magenta = Color(red: 1.0, green: 0.31, blue: 0.72)
    private static let ink = Color(red: 0.05, green: 0.07, blue: 0.13)
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 38

    var body: some View {
        VStack(spacing: 8) {
            StickerRoutes(flights: flights)
                .frame(width: 280, height: 150)
            Text(label.uppercased()).font(.caption.weight(.heavy)).kerning(3).foregroundStyle(.white)
            Text("\(flights.count) flights")
                .font(.system(size: heroSize, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            HStack(spacing: 18) {
                stat(Fmt.distance(stats.totalKm, miles: miles), String(localized: "flown"))
                stat(Fmt.hours(stats.airborneHours), String(localized: "airborne"))
                stat("\(stats.countries.count)", String(localized: "countries"))
            }
            Text("CONTRAIL").font(.caption2.weight(.heavy)).kerning(3).foregroundStyle(Self.magenta)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sticker preview, \(label)")
        .accessibilityValue(String(localized: "\(Fmt.flights(flights.count)), \(Fmt.distance(stats.totalKm, miles: miles)) flown, \(Fmt.number(stats.airborneHours)) hours airborne, \(stats.countries.count) countries"))
        .shadow(color: Self.ink.opacity(0.85), radius: 1.5, x: 0, y: 1)
        .padding(20)
        .frame(width: 320)
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 1) {
            Text(v).font(.system(.subheadline, design: .rounded).weight(.bold)).monospacedDigit().foregroundStyle(.white)
            Text(l).font(.caption2).foregroundStyle(.white.opacity(0.85))
        }
    }
}

/// Great-circle routes in an equirectangular projection (longitude and latitude map straight to x and y).
struct StickerRoutes: View {
    var flights: [Flight]
    var line = Color(red: 1.0, green: 0.31, blue: 0.72)
    var dot = Color.white

    var body: some View {
        Canvas { ctx, size in
            let unique = Dictionary(grouping: flights) { f in [f.departure.airport.code, f.arrival.airport.code].sorted().joined(separator: "-") }
            guard !unique.isEmpty else { return }
            let maxN = Double(unique.values.map(\.count).max() ?? 1)
            let airports = Dictionary(flights.flatMap { [($0.departure.airport.code, $0.departure.airport), ($0.arrival.airport.code, $0.arrival.airport)] },
                                      uniquingKeysWith: { a, _ in a }).values

            // A route that crosses the antimeridian needs the whole world in frame.
            let crosses = unique.values.contains { g in
                guard let f = g.first else { return false }
                return abs(f.departure.airport.lon - f.arrival.airport.lon) > 180
            }
            var lonMin = airports.map(\.lon).min() ?? -180, lonMax = airports.map(\.lon).max() ?? 180
            if crosses { lonMin = -180; lonMax = 180 }
            let latMin = airports.map(\.lat).min() ?? -60, latMax = airports.map(\.lat).max() ?? 60
            let pad = 6.0
            let lonSpan = max(24, lonMax - lonMin + 2 * pad), latSpan = max(12, latMax - latMin + 2 * pad)
            let scale = min(size.width / lonSpan, size.height / latSpan)
            let ox = (size.width - lonSpan * scale) / 2, oy = (size.height - latSpan * scale) / 2
            func point(_ c: Coord) -> CGPoint {
                CGPoint(x: ox + (c.lon - (lonMin - pad)) * scale, y: oy + ((latMax + pad) - c.lat) * scale)
            }

            for g in unique.values {
                guard let f = g.first else { continue }
                let frac = Double(g.count) / maxN
                let pts = GeoMath.greatCircle(f.departure.airport.coordinate, f.arrival.airport.coordinate, segments: 64)
                var path = Path()
                for (i, c) in pts.enumerated() {
                    let p = point(c)
                    if i == 0 || abs(c.lon - pts[i - 1].lon) > 180 { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.stroke(path, with: .color(line.opacity(0.55 + 0.45 * frac)),
                           style: StrokeStyle(lineWidth: 1.2 + 1.8 * frac, lineCap: .round, lineJoin: .round))
            }
            for a in airports {
                let p = point(a.coordinate)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(dot))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Preview of the sticker plus a share button. The PNG keeps its transparent background.
struct StickerCard: View {
    var stats: PassportStats
    var year: Int?
    var miles: Bool
    @State private var image: Image?

    private var label: String { year.map(String.init) ?? String(localized: "All time") }
    private var renderKey: String { "\(label)-\(stats.flights.count)-\(Int(stats.totalKm))-\(miles)" }

    var body: some View {
        Card(title: String(localized: "Sticker"), systemImage: "seal") {
            if stats.flights.isEmpty {
                Text("Complete a flight and you can export a transparent sticker of your routes.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                StickerView(label: label, flights: stats.flights, stats: stats, miles: miles)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .background(Color(red: 0.05, green: 0.07, blue: 0.13).opacity(0.9), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if let image {
                    ShareLink(item: image, preview: SharePreview("My \(label.lowercased()) in the air", image: image)) {
                        Label("Share sticker (transparent PNG)", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .task(id: renderKey) { await renderSticker() }
    }

    @MainActor
    private func renderSticker() {
        guard !stats.flights.isEmpty else { image = nil; return }
        let r = ImageRenderer(content: StickerView(label: label, flights: stats.flights, stats: stats, miles: miles))
        r.scale = 3
        image = r.uiImage.map { Image(uiImage: $0) }
    }
}

// MARK: - Year card (share)

/// Preview of the year card with a light/dark choice and a privacy switch that shows only month and year.
struct YearCardShareCard: View {
    var stats: PassportStats
    var year: Int?
    var miles: Bool
    @AppStorage("passport.share.light") private var light = false
    @AppStorage("passport.share.hideDates") private var hideDates = true
    @State private var image: Image?

    private var scheme: ColorScheme { light ? .light : .dark }
    private var title: String { year.map(String.init) ?? String(localized: "All time") }
    private var renderKey: String { "\(title)-\(stats.flights.count)-\(Int(stats.totalKm))-\(miles)-\(light)-\(hideDates)" }

    var body: some View {
        Card(title: String(localized: "Year card"), systemImage: "rectangle.portrait") {
            if stats.flights.isEmpty {
                Text("Complete a flight and you can share a card of your year.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                Picker("Card appearance", selection: $light) {
                    Text("Dark").tag(false)
                    Text("Light").tag(true)
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: light)
                Toggle("Hide exact dates", isOn: $hideDates)
                    .sensoryFeedback(.selection, trigger: hideDates)
                Text(hideDates ? LocalizedStringKey("The card shows only the months and year of your flights.") : LocalizedStringKey("The card shows the first and last day you flew."))
                    .font(.caption).foregroundStyle(Theme.muted)
                ShareCard(label: title, stats: stats, miles: miles, scheme: scheme, hideExactDates: hideDates)
                    .frame(width: 360, height: 640)
                    .scaleEffect(0.5, anchor: .top)
                    // minWidth 0: the 360-point card must not widen the layout. It did, and pushed the whole Passport
                    // column past the screen's edges, so the title and chips sat closer to the edge than the cards.
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "Year card preview, \(title)"))
                    .accessibilityValue(String(localized: "\(Fmt.flights(stats.flights.count)), \(Fmt.distance(stats.totalKm, miles: miles)) flown, \(Fmt.number(stats.airborneHours)) hours airborne, \(stats.countries.count) countries"))
                if let image {
                    ShareLink(item: image, preview: SharePreview("My \(title.lowercased()) in the air", image: image)) {
                        Label("Share year card", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .task(id: renderKey) { await renderCard() }
    }

    @MainActor
    private func renderCard() {
        guard !stats.flights.isEmpty else { image = nil; return }
        let r = ImageRenderer(content: ShareCard(label: title, stats: stats, miles: miles, scheme: scheme, hideExactDates: hideDates).frame(width: 360, height: 640))
        r.scale = 3   // 1080 x 1920
        r.isOpaque = true
        image = r.uiImage.map { Image(uiImage: $0) }
    }
}
