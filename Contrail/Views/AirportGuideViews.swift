import SwiftUI
import MapKit

// MARK: - State

/// One airport of the guide as the views show it: what is known so far and whether the lookup is done.
struct AirportGuideStopState: Equatable, Identifiable {
    enum Status: Equatable {
        /// The flight is more than a week away: nothing is looked up yet.
        case later
        case loading
        case ready
        /// OpenStreetMap couldn't be reached and nothing was kept from before.
        case failed
    }

    var resolved: AirportGuide.Resolved
    var status: Status

    var id: String { resolved.id }

    /// The line under the airport that says where the guide stands, or nil when the places say it all.
    static func statusText(_ s: AirportGuideStopState) -> String? {
        let r = s.resolved
        let code = r.stop.airport.code
        switch s.status {
        case .later: return String(localized: "Places near your gate show up in the week before the flight.")
        case .loading: return String(localized: "Looking up \(code) on OpenStreetMap…")
        case .failed: return String(localized: "Couldn't reach OpenStreetMap for \(code). Contrail tries again later.")
        case .ready: return AirportGuide.emptyLine(r) ?? AirportGuide.unmappedGateLine(r)
        }
    }
}

/// Gates from `GateLocator`, places from `AirportPlaces`, put together by `AirportGuide.resolve`.
enum AirportGuideLoader {
    static func initial(_ stops: [AirportGuide.Stop], loads: Bool) -> [AirportGuideStopState] {
        stops.map { AirportGuideStopState(resolved: AirportGuide.resolve($0, gates: [], data: nil), status: loads ? .loading : .later) }
    }

    static func load(_ stop: AirportGuide.Stop) async -> AirportGuideStopState {
        let a = stop.airport
        let gates = await GateLocator.shared.knownGates(airportCode: a.code, near: a.coordinate)
        let answer = await AirportPlaces.shared.guide(airportCode: a.code, near: a.coordinate)
        switch answer {
        case .loaded(let data):
            return AirportGuideStopState(resolved: AirportGuide.resolve(stop, gates: gates, data: data), status: .ready)
        case .failed:
            return AirportGuideStopState(resolved: AirportGuide.resolve(stop, gates: gates, data: nil), status: .failed)
        }
    }
}

// MARK: - Card in the flight details

/// Your terminal and gate at each airport of the flight, the walk to the gate, and the nearest lounge, food, pharmacy,
/// charging and quiet room, from OpenStreetMap. Opens the full guide with a map.
struct AirportGuideCard: View {
    var flight: Flight
    var now: Date
    var before: ConnectionPlan?
    var after: ConnectionPlan?
    @State private var states: [AirportGuideStopState] = []
    @State private var pageOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stops: [AirportGuide.Stop] { AirportGuide.stops(for: flight, before: before, after: after) }
    private var loads: Bool { AirportGuide.shouldLoad(flight, now: now) }

    /// Changes when anything the guide depends on changes: an airport, a terminal, a gate, or the week before the flight starting.
    private var loadKey: String {
        stops.map { "\($0.id)|\($0.terminal ?? "")|\($0.gate ?? "")|\($0.fromGate ?? "")" }.joined(separator: ",") + (loads ? "+" : "-")
    }

    var body: some View {
        let shown = states.isEmpty ? AirportGuideLoader.initial(stops, loads: loads) : states
        DetailCard(title: String(localized: "Airport guide"), systemImage: "building.2") {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                if i > 0 { Divider() }
                AirportGuideStopSummary(state: s)
            }
            Button { pageOpen = true } label: { Label("Open airport guide", systemImage: "map") }
                .font(.footnote.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityHint(Text("Shows a map with the places near your gate"))
                .accessibilityIdentifier("airportGuide.open")
            DataCreditLink(text: String(localized: "Places and gates © OpenStreetMap contributors"), url: DataCredits.openStreetMap)
        }
        .task(id: loadKey) { await load() }
        .sheet(isPresented: $pageOpen) {
            AirportGuideView(stops: stops, loads: loads, initial: shown)
        }
    }

    private func load() async {
        let list = stops
        states = AirportGuideLoader.initial(list, loads: loads)
        guard loads else { return }
        for (i, stop) in list.enumerated() {
            let s = await AirportGuideLoader.load(stop)
            guard !Task.isCancelled, states.indices.contains(i) else { return }
            withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { states[i] = s }
        }
        // Screenshot runs: open the full guide once the card has filled in.
        if ScreenshotScenario.opensAirportGuide {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            pageOpen = true
        }
    }
}

/// One airport on the card: where you are, the walk, and the nearest of each kind.
private struct AirportGuideStopSummary: View {
    var state: AirportGuideStopState

    var body: some View {
        let r = state.resolved
        VStack(alignment: .leading, spacing: 6) {
            Text(AirportGuide.roleTitle(r.stop)).font(.headline)
            Text(AirportGuide.whereLine(r.stop)).font(.subheadline).foregroundStyle(Theme.muted)
            if let w = r.walk {
                Label(AirportGuide.walkLine(w, stop: r.stop), systemImage: w.likelyTrain ? "tram" : "figure.walk")
                    .font(.subheadline)
                    .foregroundStyle(Theme.sky)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let text = AirportGuideStopState.statusText(state) {
                Text(text).font(.footnote).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(AirportGuide.picks(r.places)) { p in
                AirportGuidePlaceRow(ranked: p, compact: true)
            }
        }
    }
}

/// One place: its symbol, name, what it is, and the walk to it.
struct AirportGuidePlaceRow: View {
    var ranked: AirportGuide.RankedPlace
    var compact = false

    var body: some View {
        let p = ranked.place
        let detail = AirportGuide.detailLine(ranked)
        let aside = ranked.otherTerminal || ranked.beforeSecurity
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: p.kind.systemImage)
                .foregroundStyle(aside ? Theme.muted : Theme.sky)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.displayName).font(compact ? .subheadline : .body).lineLimit(2)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(Theme.muted).lineLimit(compact ? 1 : 3)
                }
            }
            Spacer(minLength: 8)
            Text("\(ranked.minutes) min").font(.subheadline.monospacedDigit()).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.displayName)
        .accessibilityValue(Self.spokenValue(ranked))
    }

    /// "Lounge, Level 3, 4 minutes walk": what VoiceOver says after the name.
    static func spokenValue(_ r: AirportGuide.RankedPlace) -> String {
        let walk = String(localized: "\(Fmt.spokenDuration(Double(r.minutes) * 60)) walk")
        let detail = AirportGuide.detailLine(r).replacingOccurrences(of: " · ", with: ", ")
        return detail.isEmpty ? walk : detail + ", " + walk
    }
}

// MARK: - Full page

/// The full guide: pick an airport, see your gate and the places around it on a small map, filter by kind.
struct AirportGuideView: View {
    var stops: [AirportGuide.Stop]
    var loads: Bool
    @State private var states: [AirportGuideStopState]
    @State private var selected = 0
    @State private var kind: GuidePlaceKind?
    @Environment(\.dismiss) private var dismiss

    /// How many places the list and map show at most.
    static let listLimit = 40

    init(stops: [AirportGuide.Stop], loads: Bool, initial: [AirportGuideStopState]) {
        self.stops = stops
        self.loads = loads
        _states = State(initialValue: initial.isEmpty ? AirportGuideLoader.initial(stops, loads: loads) : initial)
        // A connection is usually what you open the guide for.
        _selected = State(initialValue: initial.firstIndex { $0.resolved.stop.role == .connection } ?? 0)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if states.count > 1 {
                        Picker("Airport", selection: $selected) {
                            ForEach(Array(states.enumerated()), id: \.element.id) { i, s in
                                Text(s.resolved.stop.airport.code).tag(i)
                            }
                        }
                        .pickerStyle(.segmented)
                        .sensoryFeedback(.selection, trigger: selected)
                        .accessibilityIdentifier("airportGuide.airports")
                    }
                    if states.indices.contains(selected) {
                        stopPage(states[selected])
                    }
                    footer
                }
                .padding(16)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.ground)
            .navigationTitle("Airport guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task { await reload() }
        .onChange(of: selected) { kind = nil }
    }

    private func reload() async {
        guard loads else { return }
        for (i, stop) in stops.enumerated() where states.indices.contains(i) {
            // The card usually has the answer already; the loaders answer from their caches then.
            let s = await AirportGuideLoader.load(stop)
            guard !Task.isCancelled, states.indices.contains(i) else { return }
            states[i] = s
        }
    }

    @ViewBuilder
    private func stopPage(_ s: AirportGuideStopState) -> some View {
        let r = s.resolved
        let all = r.places
        let shown = kind.map { k in all.filter { $0.place.kind == k } } ?? all
        let listed = Array(shown.prefix(Self.listLimit))
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(r.stop.airport.code)
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                Text(AirportGuide.roleTitle(r.stop)).font(.headline).foregroundStyle(Theme.muted)
            }
            Text(r.stop.airport.name).font(.subheadline).foregroundStyle(Theme.muted)
            Text(AirportGuide.whereLine(r.stop)).font(.title3.weight(.semibold)).padding(.top, 4)
            if let w = r.walk {
                Label(AirportGuide.walkLine(w, stop: r.stop), systemImage: w.likelyTrain ? "tram" : "figure.walk")
                    .font(.subheadline).foregroundStyle(Theme.sky)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)

        AirportGuideMap(resolved: r, places: listed)
            .id(r.id + "-" + (kind?.rawValue ?? "all") + "-\(all.count)")

        if let text = AirportGuideStopState.statusText(s) {
            Label(text, systemImage: s.status == .failed ? "wifi.exclamationmark" : "info.circle")
                .font(.footnote).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }

        if !all.isEmpty {
            kindChips(counts: AirportGuide.counts(all), total: all.count)
            VStack(spacing: 0) {
                ForEach(Array(listed.enumerated()), id: \.element.id) { i, p in
                    if i > 0 { Divider().padding(.leading, 32) }
                    AirportGuidePlaceRow(ranked: p).padding(.vertical, 10)
                }
                if listed.isEmpty {
                    Text("None mapped near your gate.").font(.subheadline).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            if shown.count > listed.count {
                Text("The \(Self.listLimit) nearest are shown.").font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    private func kindChips(counts: [GuidePlaceKind: Int], total: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: String(localized: "All"), systemImage: "square.grid.2x2", count: total, value: nil)
                ForEach(GuidePlaceKind.allCases) { k in
                    if let n = counts[k], n > 0 {
                        chip(title: k.label, systemImage: k.systemImage, count: n, value: k)
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: kind)
    }

    private func chip(title: String, systemImage: String, count: Int, value: GuidePlaceKind?) -> some View {
        let on = kind == value
        return Button {
            kind = value
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.caption.weight(.semibold))
                Text(title)
                Text(count, format: .number).monospacedDigit().foregroundStyle(on ? Theme.route : Theme.muted)
            }
            .font(.subheadline.weight(on ? .semibold : .regular))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(on ? Theme.route : Color.primary)
            .background(on ? Theme.route.opacity(0.14) : Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Theme.route.opacity(0.5) : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityLabel(Text(title))
        .accessibilityValue(String(count))
        .accessibilityAddTraits(on ? .isSelected : [])
        .contrailAnimation(Theme.Motion.snappy, value: on)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Walk times assume a brisk pace with a carry-on, along corridors that run longer than a straight line. Security is taken as the middle of your terminal, since OpenStreetMap rarely maps checkpoints.")
            Text("Places, gates and terminals come from OpenStreetMap and may be incomplete or out of date: check the signs at the airport. Lounge access rules vary.")
            if let url = URL(string: "https://www.openstreetmap.org/copyright") {
                Link(destination: url) {
                    Text("© OpenStreetMap contributors, available under the Open Database License (ODbL)")
                        .multilineTextAlignment(.leading)
                }
                .frame(minHeight: 44, alignment: .leading)
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 4)
    }
}

// MARK: - Map

/// Your gate (magenta), where you walk from, and the places in the list, on a small map.
private struct AirportGuideMap: View {
    var resolved: AirportGuide.Resolved
    var places: [AirportGuide.RankedPlace]

    /// What the map frames: you and the nearest dozen places, so one far-off café doesn't zoom it out.
    private static func points(_ r: AirportGuide.Resolved, _ places: [AirportGuide.RankedPlace]) -> [Coord] {
        var pts: [Coord] = [r.anchor]
        if let g = r.gate { pts.append(g) }
        if let f = r.fromGate { pts.append(f) }
        if r.stop.role == .departure, let s = r.security { pts.append(s) }
        pts += places.filter { !$0.otherTerminal && !$0.beforeSecurity }.prefix(12).map(\.place.coordinate)
        return pts
    }

    var body: some View {
        let r = resolved
        let framed = AirportGuide.frame(Self.points(r, places)) ?? (center: r.anchor, meters: 800)
        let walkStart: Coord? = r.stop.role == .connection ? r.fromGate : (r.stop.role == .departure ? r.security : nil)
        let gateIcon = r.stop.role == .arrival ? "airplane.arrival" : "airplane.departure"
        Map(initialPosition: .region(MKCoordinateRegion(center: framed.center.cl, latitudinalMeters: framed.meters, longitudinalMeters: framed.meters)),
            interactionModes: [.pan, .zoom]) {
            if let a = walkStart, let g = r.gate {
                MapPolyline(coordinates: [a.cl, g.cl])
                    .stroke(Theme.route, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 6]))
            }
            ForEach(places) { p in
                Marker(p.place.displayName, systemImage: p.place.kind.systemImage, coordinate: p.place.coordinate.cl)
                    .tint(p.otherTerminal || p.beforeSecurity ? Theme.muted : Theme.sky)
            }
            if r.stop.role == .departure, let s = r.security {
                Annotation(String(localized: "Security"), coordinate: s.cl) {
                    AirportGuideDot(icon: "checkmark.shield", tint: Theme.sky)
                }
            }
            if let f = r.fromGate, let name = r.stop.fromGate {
                Annotation(String(localized: "Gate \(name)"), coordinate: f.cl) {
                    AirportGuideDot(icon: "airplane.arrival", tint: Theme.sky)
                }
            }
            if let g = r.gate, let name = r.stop.gate {
                Annotation(String(localized: "Gate \(name)"), coordinate: g.cl) {
                    AirportGuideDot(icon: gateIcon, tint: Theme.route)
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement()
        .accessibilityLabel(Text("Map of \(r.stop.airport.code) with your gate and \(places.count) places nearby"))
    }
}

private struct AirportGuideDot: View {
    var icon: String
    var tint: Color

    var body: some View {
        Image(systemName: icon)
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(7)
            .background(Circle().fill(tint))
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
    }
}
