import SwiftUI
import MapKit
import Charts
import Accessibility

extension ReplayMarker.Kind {
    var label: String {
        switch self {
        case .takeoff: return String(localized: "Takeoff")
        case .topOfClimb: return String(localized: "Top of climb")
        case .topOfDescent: return String(localized: "Top of descent")
        case .landing: return String(localized: "Landing")
        }
    }

    var systemImage: String {
        switch self {
        case .takeoff: return "airplane.departure"
        case .topOfClimb: return "arrow.up.to.line"
        case .topOfDescent: return "arrow.down.to.line"
        case .landing: return "airplane.arrival"
        }
    }
}

extension ReplayPhase {
    var label: String {
        switch self {
        case .beforeTakeoff: return String(localized: "Taxiing")
        case .climbing: return String(localized: "Climbing")
        case .cruising: return String(localized: "Cruising")
        case .descending: return String(localized: "Descending")
        case .landed: return String(localized: "Landed")
        }
    }

    var systemImage: String {
        switch self {
        case .beforeTakeoff: return "road.lanes"
        case .climbing: return "arrow.up.right"
        case .cruising: return "arrow.right"
        case .descending: return "arrow.down.right"
        case .landed: return "airplane.arrival"
        }
    }
}

/// Words for the replay. Kept apart from the views so they are easy to test.
enum ReplayText {
    /// The big number and its unit, apart, so the unit can be drawn smaller: ("35,000", "ft"), or ("On the ground", nil).
    static func altitudeParts(_ ft: Double) -> (value: String, unit: String?) {
        ft < 50 ? (String(localized: "On the ground"), nil) : (Fmt.number((ft / 100).rounded() * 100), "ft")
    }

    static func speedParts(_ kt: Double?) -> (value: String, unit: String?, secondary: String?) {
        guard let kt else { return (String(localized: "Not reported"), nil, nil) }
        return ("\(Int(kt.rounded()))", "kt", "\(Int((kt * 1.852).rounded())) km/h")
    }

    static func altitude(_ ft: Double) -> String {
        ft < 50 ? String(localized: "On the ground") : "\(Fmt.number((ft / 100).rounded() * 100)) ft"
    }

    static func speed(_ kt: Double?) -> String {
        guard let kt else { return String(localized: "Not reported") }
        return "\(Int(kt.rounded())) kt · \(Int((kt * 1.852).rounded())) km/h"
    }

    /// "1h 12m after takeoff", "8m before takeoff", or the time since the first fix when no takeoff was seen.
    static func elapsed(_ frame: ReplayFrame, takeoff: ReplayMarker?) -> String {
        guard let takeoff else { return String(localized: "\(Fmt.duration(frame.elapsed)) into the recording") }
        let d = frame.elapsed - takeoff.elapsed
        if abs(d) < 60 { return String(localized: "At takeoff") }
        return d > 0 ? String(localized: "\(Fmt.duration(d)) after takeoff") : String(localized: "\(Fmt.duration(-d)) before takeoff")
    }

    /// What VoiceOver says for a moment of the replay.
    static func spoken(_ frame: ReplayFrame, tz: TimeZone) -> String {
        var parts = [Fmt.spokenTime(frame.time, tz: tz)]
        if frame.altitudeFt < 50 {
            parts.append(String(localized: "On the ground"))
        } else {
            parts.append(Fmt.spokenMeasurement((frame.altitudeFt / 100).rounded() * 100, UnitLength.feet))
        }
        if let kt = frame.groundSpeedKt { parts.append(Fmt.spokenMeasurement(kt.rounded(), UnitSpeed.knots)) }
        parts.append(String(localized: "\(Int((frame.fraction * 100).rounded())) percent of the recording"))
        return parts.joined(separator: ", ")
    }

    /// The chart's spoken summary: how long, how high, how fast.
    static func summary(_ s: ReplaySummary) -> String {
        var parts = [String(localized: "Recorded for \(Fmt.spokenDuration(s.duration))."),
                     String(localized: "Highest \(Fmt.spokenMeasurement((s.maxAltitudeFt / 100).rounded() * 100, UnitLength.feet)).")]
        if let v = s.maxGroundSpeedKt {
            parts.append(String(localized: "Fastest \(Fmt.spokenMeasurement(v.rounded(), UnitSpeed.knots)) over the ground."))
        }
        return parts.joined(separator: " ")
    }
}

/// Audio Graph for the replay's profile, so VoiceOver users can hear the climb, cruise and descent.
struct ReplayAudioGraph: AXChartDescriptorRepresentable {
    enum Series { case altitude, speed }

    var series: Series
    var samples: [ReplaySample]
    var summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let minutes = max(1, samples.last?.minutes ?? 1)
        let values: [(x: Double, y: Double)] = samples.compactMap { s -> (x: Double, y: Double)? in
            switch series {
            case .altitude: return (x: s.minutes, y: s.altitudeFt)
            case .speed:
                guard let v = s.groundSpeedKt else { return nil }
                return (x: s.minutes, y: v)
            }
        }
        let top = max(1, values.map { $0.y }.max() ?? 1)
        let xAxis = AXNumericDataAxisDescriptor(title: String(localized: "Time since the first fix"), range: 0...minutes,
                                                gridlinePositions: [],
                                                valueDescriptionProvider: { Fmt.spokenDuration($0 * 60) })
        let yTitle = series == .altitude ? String(localized: "Altitude") : String(localized: "Ground speed")
        let yAxis = AXNumericDataAxisDescriptor(title: yTitle, range: 0...top, gridlinePositions: [],
                                                valueDescriptionProvider: { [series] v in
            series == .altitude ? Fmt.spokenMeasurement((v / 100).rounded() * 100, UnitLength.feet)
                : Fmt.spokenMeasurement(v.rounded(), UnitSpeed.knots)
        })
        let points = values.map { AXDataPoint(x: $0.x, y: $0.y) }
        let data = AXDataSeriesDescriptor(name: yTitle, isContinuous: true, dataPoints: points)
        return AXChartDescriptor(title: yTitle, summary: summary, xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: [data])
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {}
}

/// Plays back a flight's recorded ADS-B track: the plane moves along the path it actually flew while a scrubber and an
/// altitude and ground-speed profile follow it. Under Reduce Motion the plane jumps to each point with no glide.
struct FlightReplayView: View {
    var flight: Flight
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ContrailMapStyle.storageKey) private var mapStyle: ContrailMapStyle = .satellite3D
    @State private var elapsed: TimeInterval
    @State private var playing = false
    @State private var selection: Double?
    @State private var camera: MapCameraPosition
    @State private var mapHeading = 0.0
    @State private var shareImage: ShareableImage?
    @State private var mapSettled = false
    @State private var mapGeneration = 0

    private let points: [TrackPoint]
    private let altitudes: [Double]
    private let drawn: [TrackPoint]
    private let samples: [ReplaySample]
    private let speedSamples: [ReplaySample]
    private let markers: [ReplayMarker]
    private let stats: ReplaySummary
    private let sources: [String]

    init(flight: Flight, track: FlightTrack, startFraction: Double = 0) {
        self.flight = flight
        let pts = track.points
        points = pts
        altitudes = FlightReplay.filledAltitudes(pts)
        drawn = FlightReplay.drawable(pts)
        let profile = FlightReplay.profile(pts)
        samples = profile
        speedSamples = profile.filter { $0.groundSpeedKt != nil }
        markers = FlightReplay.markers(pts, flight: flight)
        let sum = FlightReplay.summary(pts)
        stats = sum
        var seen: [String] = []
        for p in pts { if let s = p.src, !seen.contains(s) { seen.append(s) } }
        sources = seen
        _elapsed = State(initialValue: sum.duration * min(1, max(0, startFraction)))
        let a = flight.departure.airport.coordinate, b = flight.arrival.airport.coordinate
        let fit = FlightReplay.drawable(pts, limit: 40).map(\.coord) + [a, b]
        let frame = GlobeFraming.frame(fitting: fit, routeBearing: GeoMath.bearing(a, b)) ?? GlobeFraming.airport(a)
        _camera = State(initialValue: frame.position)
    }

    private var span: TimeInterval { stats.duration }
    private var tz: TimeZone { flight.departure.airport.timeZone }
    private var takeoffMarker: ReplayMarker? { markers.first { $0.kind == .takeoff } }

    var body: some View {
        let fr = FlightReplay.frame(points, elapsed: elapsed, altitudes: altitudes)
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    replayMap(fr)
                        .frame(height: max(220, geo.size.height * 0.42))
                    ScrollView {
                        panel(fr)
                            .padding(16)
                            .readableWidth()
                    }
                    .background(Theme.sheet)
                }
            }
            .navigationTitle(String(localized: "Replay of \(flight.number)"))
            .navigationBarTitleDisplayMode(.inline)
            // A solid bar, so the title stays readable over a dark satellite map in light mode.
            .toolbarBackground(Theme.sheet, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { renderShare() } label: {
                        Image(systemName: "square.and.arrow.up").accessibilityLabel(Text("Share replay as an image"))
                    }
                }
            }
        }
        .task(id: playing) {
            guard playing else { return }
            let tick = FlightReplay.playbackTick(reduceMotion: reduceMotion)
            while !Task.isCancelled && playing {
                try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
                guard !Task.isCancelled, playing else { break }
                let step = FlightReplay.advance(elapsed, span: span, tick: tick)
                elapsed = step.elapsed
                if step.finished { playing = false }
            }
        }
        .onChange(of: selection) { _, v in
            guard let v else { return }
            playing = false
            elapsed = min(max(0, v * 60), span)
        }
        .sensoryFeedback(.selection, trigger: playing)
        .sheet(item: $shareImage) { item in
            ActivitySheet(items: [item.image, item.title]).presentationDetents([.medium, .large])
        }
        .task {
            // Screenshot runs: say the screen is ready even if the map never reports its first camera.
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            ScreenshotScenario.markReady()
        }
    }

    // MARK: Map

    /// The pins and the plane are added while the sheet is still sliding up and the globe has not loaded. MapKit can
    /// drop annotations added then (the light-mode replay showed the route lines but no pins or plane, and the map's own
    /// city names took their place), and a paused replay never changes them, so nothing put them back. Once the camera
    /// first settles, they are added again with new ids, and only then does a screenshot run call the screen ready.
    private func mapSettledOnce() {
        guard !mapSettled else { return }
        mapSettled = true
        mapGeneration += 1
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            ScreenshotScenario.markReady()
        }
    }

    private func replayMap(_ fr: ReplayFrame?) -> some View {
        let parts: (flown: [Coord], ahead: [Coord]) = fr.map { FlightReplay.split(drawn, at: $0) } ?? (flown: [], ahead: drawn.map(\.coord))
        let a = flight.departure.airport, b = flight.arrival.airport
        return Map(position: $camera) {
            if parts.ahead.count >= 2 {
                MapPolyline(coordinates: parts.ahead.map(\.cl))
                    .stroke(Theme.muted.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [3, 5]))
            }
            if parts.flown.count >= 2 {
                MapPolyline(coordinates: parts.flown.map(\.cl))
                    .stroke(Theme.route.opacity(0.25), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: parts.flown.map(\.cl))
                    .stroke(Theme.route, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            // Keyed by mapGeneration, so they are put on the map again once it has settled (see mapSettledOnce).
            ForEach(ReplayPin.pins(a, b, generation: mapGeneration), id: \.id) { pin in
                Annotation(pin.code, coordinate: pin.coord.cl, anchor: .center) { ReplayAirportDot(code: pin.code) }
                    .annotationTitles(.hidden)
            }
            if let fr {
                ForEach([mapGeneration], id: \.self) { _ in
                    Annotation(flight.number, coordinate: fr.coord.cl, anchor: .center) {
                        AltitudePlaneMarker(heading: fr.headingDeg, mapHeading: mapHeading, altitudeFt: fr.altitudeFt,
                                            isLive: false, reduceMotion: reduceMotion)
                    }
                    .annotationTitles(.hidden)
                }
            }
        }
        .contrailMapStyle(mapStyle, traffic: false)
        .onMapCameraChange { ctx in
            mapHeading = ctx.camera.heading
            mapSettledOnce()
        }
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        // The plane glides to each new point (one playback step, or a short glide when scrubbing); under Reduce Motion it jumps.
        .animation(reduceMotion ? nil : .linear(duration: playing ? FlightReplay.playbackTick(reduceMotion: false) : 0.2), value: fr?.coord)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Replay map"))
        .accessibilityValue(Text(fr.map { ReplayText.spoken($0, tz: tz) } ?? ""))
    }

    // MARK: Panel

    @ViewBuilder
    private func panel(_ fr: ReplayFrame?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let fr {
                readout(fr)
            }
            Card(title: String(localized: "Altitude and ground speed"), systemImage: "chart.xyaxis.line") {
                altitudeChart
                speedChart
                markerChips
            }
            scrubber(fr)
            summaryCard
        }
    }

    private func readout(_ fr: ReplayFrame) -> some View {
        let phase = ReplayPhase.at(fr.elapsed, markers: markers)
        let alt = ReplayText.altitudeParts(fr.altitudeFt)
        let spd = ReplayText.speedParts(fr.groundSpeedKt)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label(phase.label, systemImage: phase.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.sky)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.sky.opacity(0.14), in: Capsule())
                    .contentTransition(.opacity)
                Spacer(minLength: 8)
                Text(ReplayText.elapsed(fr, takeoff: takeoffMarker))
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
                GridRow(alignment: .top) {
                    statTile(String(localized: "Local time"), value: Fmt.time(fr.time, tz: tz), unit: nil,
                             secondary: Fmt.tzAbbrev(fr.time, tz: tz), spoken: Fmt.spokenTime(fr.time, tz: tz))
                    statTile(String(localized: "Altitude"), value: alt.value, unit: alt.unit, secondary: nil,
                             spoken: fr.altitudeFt < 50 ? nil : Fmt.spokenMeasurement((fr.altitudeFt / 100).rounded() * 100, UnitLength.feet))
                    statTile(String(localized: "Ground speed"), value: spd.value, unit: spd.unit, secondary: spd.secondary,
                             spoken: fr.groundSpeedKt.map { Fmt.spokenMeasurement($0.rounded(), UnitSpeed.knots) })
                }
            }
            ProgressView(value: fr.fraction)
                .tint(Theme.route)
                .accessibilityHidden(true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// One number in the readout: a small label, the value large with its unit smaller beside it, and an optional
    /// second line (the time zone, the speed in km/h). Each stays on one line and shrinks a little before it wraps.
    private func statTile(_ label: String, value: String, unit: String?, secondary: String?, spoken: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.muted)
                .lineLimit(1).minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText())
                if let unit {
                    Text(unit).font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            Text(secondary ?? " ")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.muted)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(spoken ?? ([value, unit, secondary].compactMap { $0 }.joined(separator: " "))))
    }

    private var minutesSpan: Double { max(1, span / 60) }
    /// Both charts' value labels take the same width, so their plot areas (and the scrubbed line) line up.
    private static let axisLabelWidth: CGFloat = 52
    private var currentMinutes: Double { elapsed / 60 }

    private var altitudeChart: some View {
        Chart {
            ForEach(samples) { s in
                AreaMark(x: .value("Minutes", s.minutes), y: .value("Altitude", s.altitudeFt))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [Theme.sky.opacity(0.4), Theme.sky.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Minutes", s.minutes), y: .value("Altitude", s.altitudeFt))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Theme.sky)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            ForEach(markers) { m in
                RuleMark(x: .value("Minutes", m.minutes))
                    .foregroundStyle(Theme.muted.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
            }
            RuleMark(x: .value("Minutes", currentMinutes))
                .foregroundStyle(Theme.route)
                .lineStyle(StrokeStyle(lineWidth: 2))
        }
        .chartXScale(domain: 0...minutesSpan)
        .chartYScale(domain: 0...max(10_000, stats.maxAltitudeFt * 1.15))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(verbatim: v < 1 ? "0 ft" : "\(Fmt.number(v / 1000))k ft").font(.caption2.monospacedDigit())
                            .frame(width: Self.axisLabelWidth, alignment: .trailing)
                    }
                }
            }
        }
        .chartXSelection(value: $selection)
        .frame(height: 150)
        .accessibilityChartDescriptor(ReplayAudioGraph(series: .altitude, samples: samples, summary: ReplayText.summary(stats)))
        .accessibilityLabel(Text("Altitude profile"))
    }

    @ViewBuilder
    private var speedChart: some View {
        if !speedSamples.isEmpty {
            Chart {
                ForEach(speedSamples) { s in
                    AreaMark(x: .value("Minutes", s.minutes), y: .value("Ground speed", s.groundSpeedKt ?? 0))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [Theme.route.opacity(0.22), Theme.route.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Minutes", s.minutes), y: .value("Ground speed", s.groundSpeedKt ?? 0))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(Theme.route)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                RuleMark(x: .value("Minutes", currentMinutes))
                    .foregroundStyle(Theme.route)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            .chartXScale(domain: 0...minutesSpan)
            .chartYScale(domain: 0...max(100, (stats.maxGroundSpeedKt ?? 0) * 1.2))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 2)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(verbatim: "\(Int(v)) kt").font(.caption2.monospacedDigit())
                                .frame(width: Self.axisLabelWidth, alignment: .trailing)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: FlightReplay.axisStepMinutes(span: span))) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(verbatim: v < 1 ? "0" : Fmt.duration(v * 60)).font(.caption2.monospacedDigit())
                        }
                    }
                }
            }
            .chartXSelection(value: $selection)
            .frame(height: 100)
            .accessibilityChartDescriptor(ReplayAudioGraph(series: .speed, samples: speedSamples, summary: ReplayText.summary(stats)))
            .accessibilityLabel(Text("Ground speed profile"))
        }
        HStack(spacing: 14) {
            Label("Altitude", systemImage: "square.fill").foregroundStyle(Theme.sky)
            Label("Ground speed", systemImage: "square.fill").foregroundStyle(Theme.route)
        }
        .font(.caption2)
        .accessibilityHidden(true)
    }

    /// Milestones in words, each a button that jumps the replay there.
    @ViewBuilder
    private var markerChips: some View {
        if !markers.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(markers) { m in
                        Button {
                            playing = false
                            withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { elapsed = m.elapsed }
                        } label: {
                            Label(m.kind.label + " · " + Fmt.duration(m.elapsed), systemImage: m.kind.systemImage)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .frame(minHeight: 32)
                                .background(Theme.sky.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(m.kind.label))
                        .accessibilityHint(Text("Moves the replay to this moment"))
                    }
                }
            }
        }
    }

    private func scrubber(_ fr: ReplayFrame?) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button { togglePlay() } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.route)
                        .frame(width: 48, height: 48)
                        .background(Theme.route.opacity(0.14), in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(playing ? String(localized: "Pause replay") : String(localized: "Play replay")))
                Slider(value: $elapsed, in: 0...max(1, span), onEditingChanged: { editing in if editing { playing = false } })
                    .tint(Theme.route)
                    .accessibilityLabel(Text("Replay position"))
                    .accessibilityValue(Text(fr.map { ReplayText.spoken($0, tz: tz) } ?? ""))
            }
            if let first = points.first, let last = points.last {
                HStack {
                    Text(Fmt.time(first.t, tz: tz))
                    Spacer()
                    Text(Fmt.time(last.t, tz: flight.arrival.airport.timeZone))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.muted)
                .padding(.leading, 60)
                .accessibilityHidden(true)
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func togglePlay() {
        if !playing { elapsed = FlightReplay.playStart(elapsed, span: span) }
        playing.toggle()
    }

    private var summaryCard: some View {
        Card(title: String(localized: "Recorded flight"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
            AdaptiveRow {
                KeyValue(key: String(localized: "Recorded"), value: Fmt.duration(stats.duration), mono: true,
                         spoken: Fmt.spokenDuration(stats.duration))
                KeyValue(key: String(localized: "Distance flown"), value: Fmt.distance(stats.distanceKm, miles: model.settings.usesMiles), mono: true)
            }
            AdaptiveRow {
                KeyValue(key: String(localized: "Highest"), value: ReplayText.altitude(stats.maxAltitudeFt), mono: true,
                         spoken: Fmt.spokenMeasurement((stats.maxAltitudeFt / 100).rounded() * 100, UnitLength.feet))
                KeyValue(key: String(localized: "Fastest"), value: ReplayText.speed(stats.maxGroundSpeedKt), mono: true,
                         spoken: stats.maxGroundSpeedKt.map { Fmt.spokenMeasurement($0.rounded(), UnitSpeed.knots) })
            }
            Text(creditText).font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(ADSBNetwork.allCases.filter { sources.contains($0.sourceLabel) }, id: \.self) { n in
                Link(n.sourceLabel, destination: n.homepage).font(.caption2.weight(.semibold))
            }
        }
    }

    private var creditText: String {
        let names = sources.map { $0 == "Demo" ? String(localized: "sample data") : $0 }
        let list = names.isEmpty ? String(localized: "ADS-B") : ListFormatter.localizedString(byJoining: names)
        return String(localized: "Positions as Contrail recorded them while tracking this flight, from \(list). Gaps between fixes are drawn as straight lines, so the path is close to what was flown, not exact.")
    }

    // MARK: Share

    @MainActor
    private func renderShare() {
        let card = ReplayShareCard(flight: flight, samples: samples, stats: stats, miles: model.settings.usesMiles)
        let r = ImageRenderer(content: card)
        r.scale = 3
        if let ui = r.uiImage {
            shareImage = ShareableImage(image: ui, title: String(localized: "Replay of \(flight.number)"))
        }
    }
}

/// An airport pin on the replay map. The id changes with the generation so the pin can be put on the map again.
struct ReplayPin {
    var id: String
    var code: String
    var coord: Coord

    static func pins(_ a: AirportRef, _ b: AirportRef, generation: Int) -> [ReplayPin] {
        [ReplayPin(id: "from-\(a.code)-\(generation)", code: a.code, coord: a.coordinate),
         ReplayPin(id: "to-\(b.code)-\(generation)", code: b.code, coord: b.coordinate)]
    }
}

/// The dot with its code drawn below it. A hidden copy of the code above keeps the dot itself on the airport.
private struct ReplayAirportDot: View {
    var code: String

    var body: some View {
        VStack(spacing: 2) {
            label.hidden()
            Circle().fill(Theme.card).frame(width: 12, height: 12)
                .overlay(Circle().stroke(Theme.route, lineWidth: 3))
            label
        }
        .accessibilityHidden(true)
    }

    private var label: some View {
        Text(verbatim: code)
            .font(.caption2.weight(.heavy))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.75), radius: 2)
            .fixedSize()
    }
}

/// The image that Share makes: the route, the altitude profile and the numbers on a dark hero background.
struct ReplayShareCard: View {
    var flight: Flight
    var samples: [ReplaySample]
    var stats: ReplaySummary
    var miles: Bool

    var body: some View {
        let style = Theme.Hero.logbook
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(flight.departure.airport.code) → \(flight.arrival.airport.code)")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                Text(verbatim: "\(flight.number) · \(Fmt.dayYear(flight.departure.scheduled, tz: flight.departure.airport.timeZone))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.secondaryInk)
            }
            Chart {
                ForEach(samples) { s in
                    AreaMark(x: .value("Minutes", s.minutes), y: .value("Altitude", s.altitudeFt))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [style.glow.opacity(0.6), style.glow.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Minutes", s.minutes), y: .value("Altitude", s.altitudeFt))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(style.glow)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 120)
            HStack(alignment: .top, spacing: 18) {
                stat(String(localized: "Recorded"), Fmt.duration(stats.duration))
                stat(String(localized: "Highest"), ReplayText.altitude(stats.maxAltitudeFt))
                stat(String(localized: "Distance flown"), Fmt.distance(stats.distanceKm, miles: miles))
            }
            Text("Recorded with ADS-B").font(.caption2).foregroundStyle(style.secondaryInk)
        }
        .foregroundStyle(style.ink)
        .frame(width: 360, alignment: .leading)
        .padding(24)
        .background { HeroBackground(style: style) }
        .overlay(alignment: .bottomTrailing) {
            Text("Contrail").font(.caption.weight(.bold)).foregroundStyle(style.secondaryInk).padding(14)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Theme.Hero.logbook.secondaryInk)
            Text(value).font(.subheadline.weight(.bold).monospacedDigit())
        }
    }
}

// MARK: - Passport

/// Passport's way into the replays: shown once at least one flown flight has a recorded track. Screenshot runs
/// (`-contrail.shot.replays YES`) open the list straight away.
struct ReplaysEntryLink: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var tracks = TrackStore.shared
    @State private var open = false

    var body: some View {
        let count = FlightReplay.replayableFlights(model.flights, tracks: tracks.tracks, now: .now).count
        if count > 0 {
            Button { open = true } label: { ReplaysEntryCard(count: count) }
                .buttonStyle(.plain)
                .navigationDestination(isPresented: $open) { FlightReplaysPage() }
                .onAppear {
                    if ScreenshotScenario.opensReplayList { open = true }
                }
        }
    }
}

struct ReplaysEntryCard: View {
    var count: Int

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "play.circle.fill")
                .font(.title2)
                .foregroundStyle(Theme.sky)
                .frame(width: 44, height: 44)
                .background(Theme.sky.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Flight replays").font(.headline)
                Text(Fmt.flights(count))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Flight replays"))
        .accessibilityValue(Text(Fmt.flights(count)))
        .accessibilityAddTraits(.isLink)
    }
}

/// Every flown flight with a recorded track, newest first; each opens its replay.
struct FlightReplaysPage: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var tracks = TrackStore.shared
    @ObservedObject private var plans = PlanStore.shared
    @State private var chosen: Flight?
    @State private var paywall = false

    var body: some View {
        let list = FlightReplay.replayableFlights(model.flights, tracks: tracks.tracks, now: .now)
        PassportDetailScaffold(title: String(localized: "Flight replays")) {
            Card(title: nil, systemImage: nil) {
                Text("Flights Contrail tracked live keep the path they actually flew. Play one back with its altitude and speed.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                ForEach(list) { f in
                    let locked = !PlanGate.canReplay(f.id, newestFirst: list, fullReplays: !plans.isLocked(.fullReplays))
                    Button { if locked { paywall = true } else { chosen = f } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.fill").font(.footnote).foregroundStyle(Theme.sky).frame(width: 28, height: 28)
                                .background(Theme.sky.opacity(0.12), in: Circle())
                                .accessibilityHidden(true)
                            PastRow(flight: f, miles: model.settings.usesMiles)
                            if locked { PremiumMark() }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(locked ? Text("Opens Contrail Premium") : Text("Plays back the recorded flight"))
                }
            }
        }
        .sheet(item: $chosen) { f in
            if let t = tracks.track(f.id) {
                FlightReplayView(flight: f, track: t)
            }
        }
        .premiumPaywall($paywall)
    }
}
