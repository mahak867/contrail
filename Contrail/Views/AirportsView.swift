import SwiftUI
import MapKit

/// How an airport is doing. Every level has its own icon and word, so colour is never the only cue.
enum AirportCondition {
    case normal, delays, disrupted, noData

    var label: String {
        switch self {
        case .normal: String(localized: "Normal")
        case .delays: String(localized: "Delays")
        case .disrupted: String(localized: "Disrupted")
        case .noData: String(localized: "No data yet")
        }
    }
    var symbol: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .delays: "exclamationmark.triangle.fill"
        case .disrupted: "exclamationmark.octagon.fill"
        case .noData: "questionmark.circle"
        }
    }
    var color: Color {
        switch self {
        case .normal: Theme.ok
        case .delays: Theme.warn
        case .disrupted: Theme.bad
        case .noData: Theme.muted
        }
    }
}

/// Airport intelligence: your airports' status, US air traffic programs, weather and flight boards.
struct AirportsView: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""
    @State private var mapSelection: AirportRef?
    @State private var searching = false
    @State private var lastUpdated: Date?
    @AppStorage("airports.viewMode") private var mode: ViewMode = .list
    @Environment(\.dynamicTypeSize) private var typeSize

    enum ViewMode: String { case list, map }

    private static func isStop(_ p: FAAProgram) -> Bool { p.kind == "Ground stop" || p.kind == "Airport closure" }

    /// Normal, delays (amber), disrupted (red) or no data, with the words and icon that go with it.
    func condition(_ a: AirportRef) -> AirportCondition {
        let programs = model.faaPrograms.filter { !a.iata.isEmpty && $0.airport == a.iata }
        let stats = model.airportStats[a.code], w = model.weather[a.code]
        if programs.contains(where: Self.isStop) { return .disrupted }
        let index = [stats?.departureIndex, stats?.arrivalIndex].compactMap { $0 }.max() ?? 0
        let median = stats?.departureMedianMin ?? 0
        if index >= 3 || median >= 45 || (w?.severity ?? 0) >= 0.5 { return .disrupted }
        if !programs.isEmpty || index >= 1.5 || median >= 15 || !(w?.concerns.isEmpty ?? true) { return .delays }
        if stats == nil && w == nil && programs.isEmpty { return .noData }
        return .normal
    }

    private static func spokenProgram(_ p: FAAProgram) -> String {
        var s = String(localized: "\(p.airport): \(p.kindLabel)")
        if let r = p.reason { s += ", " + String(localized: "reason: \(r.lowercased())") }
        if let d = p.detail { s += ". \(d)" }
        return s
    }

    /// One sentence for VoiceOver: the airport, its condition and the reason when there is one.
    func spokenStatus(_ a: AirportRef) -> String {
        let programs = model.faaPrograms.filter { !a.iata.isEmpty && $0.airport == a.iata }
        var s = String(localized: "\(a.code), \(a.city): \(condition(a).label)", comment: "VoiceOver: airport code, city, condition")
        if let p = programs.first { s += ", \(p.kindLabel)" }
        else if let c = model.weather[a.code]?.concerns.first { s += ", \(c)" }
        return s
    }

    @ViewBuilder
    var statusMap: some View {
        let pins = tracked.filter { $0.lat != 0 || $0.lon != 0 }
        if !pins.isEmpty {
            Section {
                Map(initialPosition: .automatic) {
                    ForEach(pins) { a in
                        Annotation(a.code, coordinate: a.coordinate.cl) {
                            Button { mapSelection = a } label: {
                                let c = condition(a)
                                // Icon inside the pin: the shape changes with the condition, not just the colour.
                                Image(systemName: c.symbol)
                                    .font(.system(size: 20))
                                    .foregroundStyle(.white, c.color)
                                    .background(Circle().fill(.white).padding(2))
                                    .shadow(color: .black.opacity(0.3), radius: 2)
                                    .padding(6)
                            }
                            .accessibilityLabel(spokenStatus(a))
                            .accessibilityHint("Opens airport details")
                        }
                    }
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                .frame(height: typeSize.isAccessibilitySize ? 300 : 220)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            } header: { Text("Status map").accessibilityAddTraits(.isHeader) } footer: {
                let legend = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
                legend {
                    ForEach([AirportCondition.normal, .delays, .disrupted], id: \.label) { c in
                        Label(c.label, systemImage: c.symbol).foregroundStyle(c.color)
                    }
                }
                .font(.caption2)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Legend: Normal, Delays, Disrupted. Each pin shows its own status when selected.")
            }
        }
    }

    var tracked: [AirportRef] {
        var seen = Set<String>(), out: [AirportRef] = []
        let codes = model.settings.favoriteAirports + model.active().flatMap { [$0.departure.airport.code, $0.arrival.airport.code] }
        for c in codes where !seen.contains(c) {
            seen.insert(c)
            if let a = AirportDatabase.shared.airport(c) { out.append(a) }
        }
        return out
    }

    var body: some View {
        Group {
            if mode == .map && query.isEmpty {
                DelayMapView(airports: tracked) { mapSelection = $0 }
            } else {
                listBody
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if query.isEmpty {
                Picker("View", selection: $mode) {
                    Text("List").tag(ViewMode.list)
                    Text("Map").tag(ViewMode.map)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Theme.ground)
                .sensoryFeedback(.selection, trigger: mode)
            }
        }
        .navigationTitle("Airports")
        .searchable(text: $query, isPresented: $searching, prompt: "Search by code, city or name")
        .autocorrectionDisabled()
        .navigationDestination(item: $mapSelection) { AirportDetailView(airport: $0) }
    }

    private var listBody: some View {
        List {
            if !query.isEmpty {
                let found = AirportDatabase.shared.search(query)
                Section {
                    ForEach(found) { a in
                        NavigationLink { AirportDetailView(airport: a) } label: { AirportRow(airport: a) }
                    }
                    if found.isEmpty { ContentUnavailableView.search(text: query) }
                } header: { Text(found.isEmpty ? String(localized: "No results") : String(localized: "\(found.count) results")).accessibilityAddTraits(.isHeader) }
            } else {
                statusMap
                Section {
                    if tracked.isEmpty {
                        VStack(spacing: 12) {
                            EmptyStateView(symbol: "star.circle", title: String(localized: "No airports yet"),
                                           message: String(localized: "The airports on your flights appear here, along with any you star. Search for one to start."))
                            Button { searching = true } label: { Label("Find an airport", systemImage: "magnifyingglass") }
                                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                        }
                        .padding(.vertical, 12)
                        .listRowSeparator(.hidden)
                    }
                    ForEach(tracked) { a in
                        NavigationLink { AirportDetailView(airport: a) } label: { AirportRow(airport: a) }
                            .accessibilityIdentifier("airport.\(a.code)")
                    }
                } header: { Text("Your airports").accessibilityAddTraits(.isHeader) } footer: {
                    VStack(alignment: .leading, spacing: 2) {
                        if model.settings.favoriteAirports.isEmpty && !tracked.isEmpty { Text("Open an airport and tap the star to keep it here.") }
                        Text(lastUpdated.map { String(localized: "Updated \(Fmt.time($0, tz: .current))") } ?? String(localized: "Pull down to refresh"))
                    }
                }
                Section {
                    if model.faaPrograms.isEmpty {
                        Label("No ground stops or delay programs right now", systemImage: "checkmark.circle").foregroundStyle(Theme.ok).font(.subheadline)
                    }
                    ForEach(model.faaPrograms) { p in
                        NavigationLink {
                            if let a = AirportDatabase.shared.airport(p.airport) { AirportDetailView(airport: a) } else { Text(p.plain).padding() }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                let stop = Self.isStop(p)
                                Label("\(p.airport) · \(p.kindLabel)", systemImage: stop ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(stop ? Theme.bad : Theme.warn)
                                if let r = p.reason { Text(r.capitalized).font(.caption).foregroundStyle(Theme.muted) }
                                if let d = p.detail { Text(d).font(.caption).foregroundStyle(Theme.muted) }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Self.spokenProgram(p))
                        }
                    }
                } header: { Text("US air traffic control (FAA)").accessibilityAddTraits(.isHeader) } footer: { Text("Live from the FAA National Airspace System status feed.") }
            }
        }
        .refreshable {
            await model.refreshAll(force: true)
            lastUpdated = .now
            AccessibilityNotification.Announcement(String(localized: "Updated \(Fmt.time(.now, tz: .current))")).post()
        }
    }
}

struct AirportRow: View {
    @EnvironmentObject var model: AppModel
    var airport: AirportRef
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Status words, an icon and a tint, or nil when there is nothing to say.
    private var status: (text: String, symbol: String, color: Color)? {
        let a = airport
        let programs = model.faaPrograms.filter { !a.iata.isEmpty && $0.airport == a.iata }
        if let p = programs.first {
            let stop = p.kind == "Ground stop" || p.kind == "Airport closure"
            return (p.kindLabel, stop ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill", stop ? Theme.bad : Theme.warn)
        }
        if let c = model.weather[a.code]?.concerns.first { return (c, "cloud.bolt.fill", Theme.warn) }
        if let s = model.airportStats[a.code]?.departureMedianMin {
            return s >= 15 ? (String(localized: "Delays ~\(s) min"), "exclamationmark.triangle.fill", Theme.warn) : (String(localized: "Normal"), "checkmark.circle.fill", Theme.ok)
        }
        return nil
    }

    var body: some View {
        let a = airport
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(a.code)  \(a.city)").font(.headline)
                Text(a.name).font(.caption).foregroundStyle(Theme.muted).lineLimit(stacked ? 3 : 1)
            }
            if !stacked { Spacer() }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 2) {
                Text(Fmt.time(.now, tz: a.timeZone)).font(.subheadline.monospacedDigit())
                if let s = status {
                    Label(s.text, systemImage: s.symbol).font(.caption.weight(.semibold)).foregroundStyle(s.color)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(a.city), \(a.name), \(a.code)")
        .accessibilityValue(String(localized: "Local time \(Fmt.time(.now, tz: a.timeZone))") + (status.map { ". \($0.text)" } ?? ""))
        .rowHover()
    }
}

struct AirportDetailView: View {
    @EnvironmentObject var model: AppModel
    var airport: AirportRef
    @State private var board: AirportBoard?
    @State private var showArrivals = false
    @State private var boardError: String?
    @State private var loadingBoard = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Wide enough for "12:59 PM" in semibold, so the time never wraps and every row's place name starts at one x.
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth: CGFloat = 84

    var isFavorite: Bool { model.settings.favoriteAirports.contains(airport.code) }

    /// The weather report in everyday words and the user's units; the pilots' codes stay under "Pilot details".
    private func weatherNow(_ w: AirportWeather) -> some View {
        let miles = model.settings.usesMiles
        let notReported = String(localized: "Not reported")
        let sky = KeyValue(key: String(localized: "Sky"), value: ConditionsCard.skyText(w.category) ?? notReported)
        let temp = KeyValue(key: String(localized: "Temperature"), value: w.tempC.map { ArrivalWeatherStrip.temperature($0) } ?? notReported, mono: true)
        let wind = KeyValue(key: String(localized: "Wind"), value: w.windKt.map { Fmt.wind(knots: $0, gustKnots: w.gustKt, miles: miles) } ?? notReported, mono: true)
        let vis = KeyValue(key: String(localized: "Visibility"), value: w.visibilitySM.map { Fmt.visibility(statuteMiles: $0, miles: miles) } ?? notReported, mono: true)
        return VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { sky; temp; wind; vis }
            } else {
                HStack(alignment: .top) { sky; temp }
                HStack(alignment: .top) { wind; vis }
            }
            if !w.concerns.isEmpty { Label(w.concerns.joined(separator: " · "), systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn) }
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(w.raw).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
                    if let taf = w.taf { Text(taf).font(.caption2.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            } label: {
                Text("Pilot details").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
            }
            .tint(Theme.muted)
        }
    }

    private func spokenRow(_ r: BoardRow, late: Int, tz: TimeZone) -> String {
        let when = Fmt.time(r.best, tz: tz)
        let who = r.other.city.isEmpty ? r.other.code : r.other.city
        var s = showArrivals
            ? String(localized: "Arrives \(when), from \(who), flight \(r.number), \(r.airline). \(r.statusLabel)", comment: "VoiceOver: board row for an arrival")
            : String(localized: "Departs \(when), to \(who), flight \(r.number), \(r.airline). \(r.statusLabel)", comment: "VoiceOver: board row for a departure")
        if late >= 15 { s += ", " + String(localized: "\(late) minutes late") }
        if let g = r.gate { s += ", " + String(localized: "gate \(g)") }
        return s
    }

    var body: some View {
        ScrollViewReader { proxy in
            content
                .task {
                    // Screenshot runs: load what the requested section needs, scroll to it, then say the screen is ready.
                    guard let section = ScreenshotScenario.airportSection else { return }
                    if section == "insights", board == nil {
                        board = try? await model.provider.board(airport, from: .now.addingTimeInterval(-1800), hours: 6)
                    }
                    for delay: UInt64 in [1_000_000_000, 1_000_000_000] {
                        try? await Task.sleep(nanoseconds: delay)
                        proxy.scrollTo(section, anchor: .top)
                    }
                    ScreenshotScenario.markReady()
                }
        }
    }

    private var content: some View {
        let a = airport
        return ScrollView {
            VStack(spacing: 14) {
                Map(initialPosition: .region(MKCoordinateRegion(center: a.coordinate.cl, latitudinalMeters: 9000, longitudinalMeters: 9000))) {
                    Marker(a.code, systemImage: "airplane", coordinate: a.coordinate.cl).tint(Theme.route)
                }
                .mapStyle(.hybrid)
                .frame(height: typeSize.isAccessibilitySize ? 260 : 200)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .accessibilityHidden(true)   // decorative; the status, weather and board cards say everything in text

                Card(title: String(localized: "Status"), systemImage: "gauge.with.dots.needle.33percent") {
                    let programs = model.faaPrograms.filter { $0.airport == a.iata }
                    if programs.isEmpty, model.weather[a.code]?.concerns.isEmpty ?? true, (model.airportStats[a.code]?.departureMedianMin ?? 0) < 15 {
                        Label("Running normally", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.ok).font(.headline)
                    }
                    ForEach(programs) { p in Label(p.plain, systemImage: "exclamationmark.octagon.fill").foregroundStyle(Theme.bad).font(.subheadline) }
                    if let s = model.airportStats[a.code] {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                KeyValue(key: String(localized: "Departures, median delay"), value: s.departureMedianMin.map { String(localized: "\($0) min") } ?? "—", mono: true)
                                KeyValue(key: String(localized: "Arrivals, median delay"), value: s.arrivalMedianMin.map { String(localized: "\($0) min") } ?? "—", mono: true)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                KeyValue(key: String(localized: "Departures, median delay"), value: s.departureMedianMin.map { String(localized: "\($0) min") } ?? "—", mono: true)
                                KeyValue(key: String(localized: "Arrivals, median delay"), value: s.arrivalMedianMin.map { String(localized: "\($0) min") } ?? "—", mono: true)
                            }
                        }
                        if let i = s.departureIndex {
                            DelayIndexBar(value: i)
                        }
                        if let c = s.cancelledDepartures, c > 0 { Label("\(c) departures cancelled today", systemImage: "xmark.circle").font(.footnote).foregroundStyle(Theme.warn) }
                        if !model.provider.isDemo { AeroDataBoxCredit() }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            KeyValue(key: String(localized: "Local time"), value: "\(Fmt.time(.now, tz: a.timeZone)) \(Fmt.tzAbbrev(.now, tz: a.timeZone, place: a.city))", mono: true,
                                     spoken: Fmt.spokenTime(.now, tz: a.timeZone))
                            KeyValue(key: String(localized: "Daylight"), value: SunMath.isDaylight(at: a.coordinate, date: .now) ? String(localized: "Day") : String(localized: "Night"))
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            KeyValue(key: String(localized: "Local time"), value: "\(Fmt.time(.now, tz: a.timeZone)) \(Fmt.tzAbbrev(.now, tz: a.timeZone, place: a.city))", mono: true,
                                     spoken: Fmt.spokenTime(.now, tz: a.timeZone))
                            KeyValue(key: String(localized: "Daylight"), value: SunMath.isDaylight(at: a.coordinate, date: .now) ? String(localized: "Day") : String(localized: "Night"))
                        }
                    }
                }

                Card(title: String(localized: "Weather outlook, next 30 hours"), systemImage: "cloud.sun.rain") {
                    OutlookSection(airport: a, weather: model.weather[a.code], weatherOn: model.settings.useWeather, moment: nil, momentTitle: nil, now: .now)
                    Text("From the airport's official forecast (TAF).").font(.caption2).foregroundStyle(Theme.muted)
                }
                .id("outlook")

                Card(title: String(localized: "Weather now"), systemImage: "cloud.sun.rain") {
                    if let w = model.weather[a.code] {
                        weatherNow(w)
                    } else {
                        Text(a.icao.isEmpty ? String(localized: "No weather station code for this airport.") : String(localized: "Loading weather…")).font(.footnote).foregroundStyle(Theme.muted)
                    }
                }

                Card(title: String(localized: "Flight board"), systemImage: "list.bullet.rectangle") {
                    Picker("Board", selection: $showArrivals) { Text("Departures").tag(false); Text("Arrivals").tag(true) }.pickerStyle(.segmented)
                        .sensoryFeedback(.selection, trigger: showArrivals)
                    if let board {
                        let rows = showArrivals ? board.arrivals : board.departures
                        if rows.isEmpty { Text("Nothing in the next few hours.").font(.footnote).foregroundStyle(Theme.muted) }
                        ForEach(rows.sorted { $0.scheduled < $1.scheduled }) { r in
                            let late = r.revised.map { Int($0.timeIntervalSince(r.scheduled) / 60) } ?? 0
                            let stacked = typeSize.isAccessibilitySize
                            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
                            layout {
                                Text(Fmt.time(r.best, tz: a.timeZone)).font(.subheadline.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(late >= 15 ? Theme.warn : .primary)
                                    .lineLimit(1).fixedSize()
                                    .frame(width: stacked ? nil : timeWidth, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(r.other.city.isEmpty ? r.other.code : r.other.city) (\(r.other.code))").font(.subheadline)
                                    Text("\(r.number) · \(r.airline)").font(.caption).foregroundStyle(Theme.muted)
                                }
                                if !stacked { Spacer() }
                                VStack(alignment: stacked ? .leading : .trailing, spacing: 1) {
                                    HStack(spacing: 3) {
                                        if late >= 15 { Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Theme.warn) }
                                        Text(r.statusLabel).font(.caption.weight(.semibold))
                                    }
                                    if let g = r.gate { Text("Gate \(g)").font(.caption).foregroundStyle(Theme.muted) }
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(spokenRow(r, late: late, tz: a.timeZone))
                        }
                    } else if let boardError {
                        Label(boardError, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn)
                    } else {
                        Button {
                            loadingBoard = true
                            Task {
                                do { board = try await model.provider.board(a, from: .now.addingTimeInterval(-1800), hours: 6) }
                                catch { boardError = error.localizedDescription }
                                loadingBoard = false
                            }
                        } label: { if loadingBoard { ProgressView().accessibilityLabel("Loading the board") } else { Label("Load the next 6 hours", systemImage: "arrow.down.circle") } }
                        .buttonStyle(.bordered)
                    }
                }

                if let board {
                    let rows = showArrivals ? board.arrivals : board.departures
                    if !rows.isEmpty {
                        Card(title: String(localized: "Board at a glance"), systemImage: "chart.bar.xaxis") {
                            BoardInsightsView(rows: rows, tz: a.timeZone, arrivals: showArrivals)
                        }
                        .id("insights")
                    }
                }

                VStack(spacing: 6) {
                    Button {
                        let item = MKMapItem(placemark: MKPlacemark(coordinate: a.coordinate.cl))
                        item.name = a.name
                        item.openInMaps()
                    } label: { Label("Open in Maps", systemImage: "map") }
                    .buttonStyle(.bordered)
                    Text("Terminal maps and directions.")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(16)
            .readableWidth()
        }
        .background(Theme.ground)
        .navigationTitle("\(a.code) · \(a.city)")
        .navigationBarTitleDisplayMode(.inline)
        // A solid bar: scrolled rows don't show through the title half legible.
        .toolbarBackground(Theme.ground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            Button {
                if isFavorite { model.settings.favoriteAirports.removeAll { $0 == a.code } } else { model.settings.favoriteAirports.append(a.code) }
            } label: { Image(systemName: isFavorite ? "star.fill" : "star") }
            .accessibilityLabel(isFavorite ? String(localized: "Remove from your airports") : String(localized: "Add to your airports"))
            .sensoryFeedback(.selection, trigger: isFavorite)
        }
        .task { await model.loadConditions(a) }
    }
}

struct DelayIndexBar: View {
    var value: Double   // 0…5

    /// The same thresholds as the status map, in words.
    private var level: (text: String, symbol: String) {
        if value >= 3 { return (String(localized: "Severe"), "exclamationmark.octagon.fill") }
        if value >= 1.5 { return (String(localized: "Elevated"), "exclamationmark.triangle.fill") }
        return (String(localized: "Normal"), "checkmark.circle.fill")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Disruption index").font(.caption).foregroundStyle(Theme.muted)
                Spacer()
                Label("\(level.text) · \(Fmt.number(value, digits: 1)) of 5", systemImage: level.symbol).font(.caption.weight(.semibold))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    LinearGradient(colors: [Theme.ok, Theme.warn, Theme.bad], startPoint: .leading, endPoint: .trailing).clipShape(Capsule()).opacity(0.35)
                    Circle().fill(Theme.route).frame(width: 14, height: 14).offset(x: max(0, min(g.size.width - 14, g.size.width * value / 5 - 7)))
                }
            }.frame(height: 14)
            HStack { Text("Normal"); Spacer(); Text("Severe") }.font(.caption2).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disruption index")
        .accessibilityValue("\(level.text), \(Fmt.number(value, digits: 1)) out of 5")
    }
}
