import SwiftUI
import Charts
import Accessibility

// The "Seen this session" card in the plane details: the plane's height and ground speed since Contrail opened, each
// a chart that ends on the current reading the headline shows. Behind the lines, the stretches where the plane climbed,
// held its height or descended are shaded; touch and drag across a chart to read an earlier reading. VoiceOver reads
// a summary and plays each chart as an Audio Graph. The numbers come from `SkySessionSeries`; the marks are small
// structs over precomputed points so each chart stays quick to build.

// MARK: - Height and speed this session

struct SkyDetailHistory: View {
    var points: [SkyLogPoint]
    var plane: SkyPlane
    var miles: Bool

    var body: some View {
        let alt: [SkySeriesPoint] = SkySessionSeries.series(SkySessionSeries.altitudes(points),
                                                             current: plane.altitudeFt, at: plane.reportedAt)
        let speed: [SkySeriesPoint] = SkySessionSeries.series(SkySessionSeries.speeds(points),
                                                               current: plane.groundSpeedKt, at: plane.reportedAt)
        let bands: [SkyPhaseBand] = SkySessionSeries.phases(alt)
        // The speed chart shares the shading only when both charts end at the same moment.
        let speedBands: [SkyPhaseBand] = speed.last?.at == alt.last?.at ? bands : []
        let drawn: Bool = SkySessionSeries.caption(alt) != nil || SkySessionSeries.caption(speed) != nil
        let speedNow: String = plane.groundSpeedKt.map { SkyDetailText.knots($0) } ?? String(localized: "Not reported")
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Seen this session"))
                .textCase(.uppercase)
                .font(.caption.weight(.semibold)).kerning(0.8)
                .foregroundStyle(Theme.muted)
                .accessibilityAddTraits(.isHeader)
            // Only the top chart names its stretches; the one under it shares the same shading.
            SkySparkRow(kind: .altitude, current: SkyText.altitude(plane.altitudeFt), series: alt, bands: bands,
                        namesBands: true, miles: miles)
            Divider().overlay(Theme.line)
            SkySparkRow(kind: .speed, current: speedNow, series: speed, bands: speedBands, namesBands: false,
                        miles: miles)
            if drawn {
                SkyPhaseLegend(trends: SkySessionSeries.trendsSeen(bands))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .skyCard()
    }
}

/// Which chart: its words, colour, size and units. Height is always in feet and speed in knots, as on the rest of
/// the sheet; the speed callout adds km/h or mph.
enum SkySessionChartKind {
    case altitude, speed

    var title: String {
        switch self {
        case .altitude: return String(localized: "Altitude")
        case .speed: return String(localized: "Ground speed")
        }
    }

    var symbol: String {
        switch self {
        case .altitude: return "arrow.up.and.down"
        case .speed: return "speedometer"
        }
    }

    var tint: Color {
        switch self {
        case .altitude: return Theme.sky
        case .speed: return Theme.route
        }
    }

    /// The value axis is never shorter than this, so a plane holding steady draws a flat line, not noise blown up.
    var minSpan: Double {
        switch self {
        case .altitude: return 600
        case .speed: return 30
        }
    }

    var chartHeight: CGFloat {
        switch self {
        case .altitude: return 136
        case .speed: return 96
        }
    }

    /// The altitude chart is filled under its line; the speed chart is a line alone.
    var fillsArea: Bool { self == .altitude }

    /// "11,500 ft", "310 kt".
    func format(_ v: Double) -> String {
        switch self {
        case .altitude: return SkyText.altitude(v)
        case .speed: return SkyDetailText.knots(v)
        }
    }

    /// A value axis label: short, as the headline beside the chart already gives the unit ("15K", "310").
    func axisLabel(_ v: Double) -> String {
        switch self {
        case .altitude:
            let style = FloatingPointFormatStyle<Double>().notation(.compactName).precision(.fractionLength(0...1))
            return v.formatted(style)
        case .speed:
            let style = FloatingPointFormatStyle<Double>().precision(.fractionLength(0))
            return v.formatted(style)
        }
    }

    /// "11,500 feet", "310 knots", for VoiceOver.
    func spoken(_ v: Double) -> String {
        switch self {
        case .altitude: return Fmt.spokenMeasurement((v / 100).rounded() * 100, UnitLength.feet)
        case .speed: return Fmt.spokenMeasurement(v.rounded(), UnitSpeed.knots)
        }
    }
}

/// Words for the session charts.
enum SkySessionChartText {
    /// The time axis' title, for VoiceOver.
    static var timeTitle: String { String(localized: "Time before now") }

    /// "now" or "5m ago" for a place on the time axis, in minutes before the newest reading.
    static func ago(minutes: Double) -> String {
        Fmt.relative(Date(timeIntervalSinceReferenceDate: minutes * 60), now: Date(timeIntervalSinceReferenceDate: 0))
    }

    /// "now" or "5 minutes ago", for VoiceOver.
    static func spokenAgo(minutes: Double) -> String {
        Fmt.spokenRelative(Date(timeIntervalSinceReferenceDate: minutes * 60), now: Date(timeIntervalSinceReferenceDate: 0))
    }

    static func phase(_ t: SkyTrend) -> String {
        switch t {
        case .climbing: return String(localized: "Climb", comment: "Chart legend: the stretch where a plane climbed")
        case .level: return String(localized: "Level", comment: "Chart legend: the stretch where a plane held its height")
        case .descending: return String(localized: "Descent", comment: "Chart legend: the stretch where a plane descended")
        }
    }

    /// Climb green, descent amber; level stays a quiet grey, so it never blends into the cyan height line.
    static func phaseColor(_ t: SkyTrend) -> Color {
        switch t {
        case .climbing: return Theme.ok
        case .level: return Theme.muted
        case .descending: return Theme.warn
        }
    }

    /// How strongly a stretch is shaded behind the line, here and in the key.
    static let phaseFillOpacity = 0.08

    /// The reading under a finger: "11,200 ft", or "305 kt · 565 km/h".
    static func callout(_ kind: SkySessionChartKind, value: Double, miles: Bool) -> String {
        switch kind {
        case .altitude: return kind.format(value)
        case .speed: return "\(kind.format(value)) · \(SkyDetailText.speed(knots: value, miles: miles))"
        }
    }

    /// What VoiceOver reads for a chart: where it starts and ends, its lowest and highest reading and, for height,
    /// the climb, level and descent stretches in order.
    static func summary(_ kind: SkySessionChartKind, series: [SkySeriesPoint], bands: [SkyPhaseBand]) -> String {
        var parts: [String] = []
        if let c = SkySessionSeries.caption(series) {
            let from: String = kind.spoken(c.from)
            let to: String = kind.spoken(c.to)
            let over: String = Fmt.spokenDuration(c.over)
            parts.append(String(localized: "From \(from) to \(to) over \(over)."))
        }
        if series.count >= 2, let r = SkySessionSeries.valueRange(series) {
            let lo: String = kind.spoken(r.lowerBound)
            let hi: String = kind.spoken(r.upperBound)
            parts.append(String(localized: "Lowest \(lo), highest \(hi)."))
        }
        if kind == .altitude {
            let names: [String] = bands.map { phase($0.trend) }
            if !names.isEmpty {
                let list: String = ListFormatter.localizedString(byJoining: names)
                parts.append(String(localized: "Phases: \(list)."))
            }
        }
        return parts.joined(separator: " ")
    }
}

/// One chart's row: its name and current reading, the chart, and a caption with the first and last readings.
struct SkySparkRow: View {
    var kind: SkySessionChartKind
    var current: String
    var series: [SkySeriesPoint]
    var bands: [SkyPhaseBand]
    /// Writes each wide enough stretch's name along the top of the chart.
    var namesBands: Bool
    var miles: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(kind.title, systemImage: kind.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 8)
                Text(current)
                    .font(.system(.headline, design: .rounded).weight(.bold))
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            if let caption = SkySessionSeries.caption(series),
               let axis = SkySessionSeries.axis(series, minSpan: kind.minSpan) {
                SkySparkline(kind: kind, series: series, bands: bands, namesBands: namesBands, axis: axis, miles: miles)
                    .frame(height: kind.chartHeight)
                Text(SkyDetailText.range(from: kind.format(caption.from), to: kind.format(caption.to), over: caption.over))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
                    // The chart's own summary says the same, in words that read well aloud.
                    .accessibilityHidden(true)
            } else {
                Text(String(localized: "Draws here as more positions come in."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The chart itself: phase shading (named along the top when `namesBands`), the smoothed line (filled under it for
/// height), a dot on the current reading, short value labels down the trailing side, three or four time ticks ending
/// at "now", light gridlines, and a rule with the reading under a finger dragged across it.
struct SkySparkline: View {
    var kind: SkySessionChartKind
    var series: [SkySeriesPoint]
    var bands: [SkyPhaseBand]
    var namesBands: Bool
    var axis: SkyChartAxis
    var miles: Bool

    /// Where a finger is on the time axis while it drags across the chart, in minutes before now.
    @State private var scrubMinutes: Double?

    var body: some View {
        let picked: SkySeriesPoint? = scrubMinutes.flatMap { SkySessionSeries.nearest(series, toMinutes: $0) }
        let xDomain: ClosedRange<Double> = SkySessionSeries.timeDomain(series)
        let xTicks: [Double] = SkySessionSeries.timeTicks(series)
        let named: [SkyPhaseBand] = namesBands ? SkySessionSeries.labelledBands(bands, domain: xDomain) : []
        let top: Double = Self.plotTop(axis, roomForNames: !named.isEmpty)
        let summary: String = SkySessionChartText.summary(kind, series: series, bands: bands)
        plot(picked: picked, named: named, top: top)
            .chartXScale(domain: xDomain)
            .chartYScale(domain: axis.lower...top)
            .chartXAxis { timeAxis(xTicks, domain: xDomain) }
            .chartYAxis { valueAxis(axis.ticks) }
            .chartXSelection(value: $scrubMinutes)
            .sensoryFeedback(.selection, trigger: picked?.id)
            .contrailAnimation(Theme.Motion.smooth, value: series.count)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "\(kind.title) chart"))
            .accessibilityValue(summary)
            .accessibilityChartDescriptor(SkySessionAudioGraph(kind: kind, series: series, axis: axis, summary: summary))
    }

    /// The top of the plot: the axis' top, with a strip above it for the stretch names when there are any.
    static func plotTop(_ axis: SkyChartAxis, roomForNames: Bool) -> Double {
        guard roomForNames else { return axis.upper }
        let height: Double = axis.upper - axis.lower
        return axis.upper + height * SkySessionSeries.bandLabelHeadroom
    }

    private func plot(picked: SkySeriesPoint?, named: [SkyPhaseBand], top: Double) -> some View {
        let xLabel: String = SkySessionChartText.timeTitle
        let yLabel: String = kind.title
        let tint: Color = kind.tint
        let callout: String = picked.map { SkySessionChartText.callout(kind, value: $0.value, miles: miles) } ?? ""
        let when: String = picked.map { SkySessionChartText.ago(minutes: $0.minutes) } ?? ""
        return Chart {
            SkyPhaseBandMarks(bands: bands, lower: axis.lower, upper: top, xLabel: xLabel, yLabel: yLabel)
            SkyPhaseNameMarks(bands: named, lower: axis.lower, upper: top, xLabel: xLabel, yLabel: yLabel)
            if kind.fillsArea {
                SkySeriesAreaMarks(series: series, floor: axis.lower, tint: tint, xLabel: xLabel, yLabel: yLabel)
            }
            SkySeriesLineMarks(series: series, tint: tint, xLabel: xLabel, yLabel: yLabel)
            if let last = series.last {
                SkyCurrentMarks(point: last, tint: tint, xLabel: xLabel, yLabel: yLabel)
            }
            if let picked {
                SkyScrubMarks(point: picked, tint: tint, value: callout, time: when, xLabel: xLabel, yLabel: yLabel)
            }
        }
    }

    private func timeAxis(_ ticks: [Double], domain: ClosedRange<Double>) -> some AxisContent {
        AxisMarks(values: ticks) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                .foregroundStyle(Theme.line)
            AxisTick()
                .foregroundStyle(Theme.line)
            AxisValueLabel(anchor: Self.timeAnchor(value, domain: domain), collisionResolution: .disabled) {
                Text(Self.timeLabel(value))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    private func valueAxis(_ ticks: [Double]) -> some AxisContent {
        let kind: SkySessionChartKind = self.kind
        return AxisMarks(position: .trailing, values: ticks) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                .foregroundStyle(Theme.line)
            AxisValueLabel {
                Text(Self.valueLabel(value, kind: kind))
                    .font(.system(.caption2, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    /// The end labels hang inward ("now" ends at the plot's trailing edge) so neither is cut off or dropped.
    private static func timeAnchor(_ value: AxisValue, domain: ClosedRange<Double>) -> UnitPoint {
        guard let m = value.as(Double.self) else { return .top }
        switch SkySessionSeries.tickEdge(m, domain: domain) {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }

    private static func timeLabel(_ value: AxisValue) -> String {
        guard let m = value.as(Double.self) else { return "" }
        return SkySessionChartText.ago(minutes: m)
    }

    private static func valueLabel(_ value: AxisValue, kind: SkySessionChartKind) -> String {
        guard let v = value.as(Double.self) else { return "" }
        return kind.axisLabel(v)
    }
}

// MARK: - Marks

/// Climb, level and descent stretches, softly shaded the full height of the plot with a thin line of their colour
/// along the top, so the stretches still read where the shading is faint.
struct SkyPhaseBandMarks: ChartContent {
    var bands: [SkyPhaseBand]
    var lower: Double
    var upper: Double
    var xLabel: String
    var yLabel: String

    var body: some ChartContent {
        ForEach(bands) { b in
            SkyPhaseBandMark(band: b, lower: lower, upper: upper, xLabel: xLabel, yLabel: yLabel)
        }
    }
}

/// One stretch: its shading and the line along its top.
struct SkyPhaseBandMark: ChartContent {
    var band: SkyPhaseBand
    var lower: Double
    var upper: Double
    var xLabel: String
    var yLabel: String

    private var color: Color { SkySessionChartText.phaseColor(band.trend) }

    @ChartContentBuilder var body: some ChartContent {
        RectangleMark(xStart: .value(xLabel, band.startMinutes), xEnd: .value(xLabel, band.endMinutes),
                      yStart: .value(yLabel, lower), yEnd: .value(yLabel, upper))
            .foregroundStyle(color.opacity(SkySessionChartText.phaseFillOpacity))
        RectangleMark(xStart: .value(xLabel, band.startMinutes), xEnd: .value(xLabel, band.endMinutes),
                      y: .value(yLabel, upper), height: .fixed(2))
            .foregroundStyle(color.opacity(0.7))
    }
}

/// The names of the wider stretches ("Climb", "Level"), written just under the line along their top.
struct SkyPhaseNameMarks: ChartContent {
    var bands: [SkyPhaseBand]
    var lower: Double
    var upper: Double
    var xLabel: String
    var yLabel: String

    var body: some ChartContent {
        ForEach(bands) { b in
            RectangleMark(xStart: .value(xLabel, b.startMinutes), xEnd: .value(xLabel, b.endMinutes),
                          yStart: .value(yLabel, lower), yEnd: .value(yLabel, upper))
                .foregroundStyle(Color.clear)
                .annotation(position: .overlay, alignment: .top) {
                    SkyPhaseName(trend: b.trend)
                }
        }
    }
}

/// A stretch's name at the top of its shading.
struct SkyPhaseName: View {
    var trend: SkyTrend

    var body: some View {
        Text(SkySessionChartText.phase(trend))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(SkySessionChartText.phaseColor(trend))
            .lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .padding(.top, 4)
            .accessibilityHidden(true)
    }
}

/// A soft gradient from the line down to the bottom of the plot.
struct SkySeriesAreaMarks: ChartContent {
    var series: [SkySeriesPoint]
    var floor: Double
    var tint: Color
    var xLabel: String
    var yLabel: String

    var body: some ChartContent {
        ForEach(series) { p in
            AreaMark(x: .value(xLabel, p.minutes), yStart: .value(yLabel, floor), yEnd: .value(yLabel, p.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(gradient)
        }
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: [tint.opacity(0.32), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom)
    }
}

/// The readings as one smoothed line; monotone, so the curve never overshoots a reading.
struct SkySeriesLineMarks: ChartContent {
    var series: [SkySeriesPoint]
    var tint: Color
    var xLabel: String
    var yLabel: String

    var body: some ChartContent {
        ForEach(series) { p in
            LineMark(x: .value(xLabel, p.minutes), y: .value(yLabel, p.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(tint)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A dot with a soft halo on the current reading, at the right-hand end of the line.
struct SkyCurrentMarks: ChartContent {
    var point: SkySeriesPoint
    var tint: Color
    var xLabel: String
    var yLabel: String

    @ChartContentBuilder var body: some ChartContent {
        PointMark(x: .value(xLabel, point.minutes), y: .value(yLabel, point.value))
            .symbolSize(140)
            .foregroundStyle(tint.opacity(0.22))
        PointMark(x: .value(xLabel, point.minutes), y: .value(yLabel, point.value))
            .symbolSize(45)
            .foregroundStyle(tint)
    }
}

/// The rule and dot under a finger, with the reading and its time above the plot.
struct SkyScrubMarks: ChartContent {
    var point: SkySeriesPoint
    var tint: Color
    var value: String
    var time: String
    var xLabel: String
    var yLabel: String

    @ChartContentBuilder var body: some ChartContent {
        RuleMark(x: .value(xLabel, point.minutes))
            .foregroundStyle(Theme.muted.opacity(0.7))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                SkyScrubCallout(value: value, time: time)
            }
        PointMark(x: .value(xLabel, point.minutes), y: .value(yLabel, point.value))
            .symbolSize(70)
            .foregroundStyle(tint)
    }
}

/// "11,200 ft" over "3m ago", in a small card.
struct SkyScrubCallout: View {
    var value: String
    var time: String

    var body: some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
            Text(time)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .fixedSize()
    }
}

/// Which colour is which stretch, drawn the way the chart draws them, and how to read an earlier value. VoiceOver
/// hears both in each chart's summary.
struct SkyPhaseLegend: View {
    var trends: [SkyTrend]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !trends.isEmpty {
                HStack(spacing: 16) {
                    ForEach(trends, id: \.self) { t in
                        Label {
                            Text(SkySessionChartText.phase(t))
                        } icon: {
                            SkyPhaseSwatch(color: SkySessionChartText.phaseColor(t))
                        }
                        .labelStyle(SkyTightLabelStyle())
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            Text(String(localized: "Touch and drag across a chart to read earlier values."))
                .font(.caption2)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityHidden(true)
    }
}

/// A small copy of a stretch on the chart: the same faint fill with the same line along its top.
struct SkyPhaseSwatch: View {
    var color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(color.opacity(SkySessionChartText.phaseFillOpacity * 2.5))
            .overlay(alignment: .top) {
                Rectangle().fill(color.opacity(0.7)).frame(height: 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .frame(width: 14, height: 10)
    }
}

/// Icon and title close together, centred on each other.
struct SkyTightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

// MARK: - Audio Graph

/// Plays a session chart as rising and falling tones for VoiceOver, the person moving through it reading by reading.
struct SkySessionAudioGraph: AXChartDescriptorRepresentable {
    var kind: SkySessionChartKind
    var series: [SkySeriesPoint]
    var axis: SkyChartAxis
    var summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let kind: SkySessionChartKind = self.kind
        let xAxis = AXNumericDataAxisDescriptor(title: SkySessionChartText.timeTitle,
                                                range: SkySessionSeries.timeDomain(series),
                                                gridlinePositions: SkySessionSeries.timeTicks(series),
                                                valueDescriptionProvider: { SkySessionChartText.spokenAgo(minutes: $0) })
        let yAxis = AXNumericDataAxisDescriptor(title: kind.title, range: axis.domain, gridlinePositions: axis.ticks,
                                                valueDescriptionProvider: { kind.spoken($0) })
        let points: [AXDataPoint] = series.map { AXDataPoint(x: $0.minutes, y: $0.value) }
        let data = AXDataSeriesDescriptor(name: kind.title, isContinuous: true, dataPoints: points)
        return AXChartDescriptor(title: kind.title, summary: summary, xAxis: xAxis, yAxis: yAxis,
                                 additionalAxes: [], series: [data])
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {}
}
