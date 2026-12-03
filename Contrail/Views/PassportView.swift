import SwiftUI
import MapKit
import UniformTypeIdentifiers

struct PassportView: View {
    @EnvironmentObject var model: AppModel
    @State private var year: Int? = nil
    @State private var query = ""
    @State private var showReview = false
    @State private var importing = false
    @State private var importFound: [ImportCandidate] = []
    @State private var importMessage: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var scoped: [Flight] {
        guard let year else { return model.flights }
        return model.flights.filter { Calendar.current.component(.year, from: $0.departure.scheduled) == year }
    }

    var body: some View {
        let stats = PassportStats(scoped)
        let miles = model.settings.usesMiles
        let tileColumns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible()), GridItem(.flexible())]
        ScrollView {
            VStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        YearChip(label: String(localized: "All time"), isAll: true, selected: year == nil) { withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { year = nil } }
                        ForEach(PassportStats.years(in: model.flights), id: \.self) { y in
                            YearChip(label: String(y), selected: year == y) { withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { year = y } }
                        }
                    }
                }

                if stats.flights.isEmpty && year == nil {
                    VStack(spacing: 14) {
                        EmptyStateView(symbol: "book.closed", title: String(localized: "Your Passport is empty"),
                                       message: String(localized: "Completed flights fill it with distance, airports, countries and more. Bring in your past flights to start."))
                        Button { importing = true } label: { Label("Import past flights (CSV)", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 24)
                } else {
                RoutesMap(flights: stats.flights)
                    .frame(height: typeSize.isAccessibilitySize ? 340 : 260)
                    .clipShape(RoundedRectangle(cornerRadius: 18))

                if !query.isEmpty {
                    let r = FlightSearch.run(query, in: scoped)
                    Card(title: r.explanation, systemImage: "magnifyingglass") {
                        if r.results.isEmpty { Text("No flights match.").foregroundStyle(Theme.muted) }
                        ForEach(r.results.prefix(25)) { f in
                            NavigationLink { FlightDetailView(flightID: f.id) } label: { PastRow(flight: f, miles: miles) }.foregroundStyle(.primary)
                        }
                    }
                }

                LazyVGrid(columns: tileColumns, spacing: 12) {
                    StatTile(value: "\(stats.flights.count)", label: String(localized: "Flights"), target: Double(stats.flights.count)) { "\(Int($0.rounded()))" }
                    StatTile(value: Fmt.distance(stats.totalKm, miles: miles), label: String(localized: "Distance"), target: stats.totalKm) { Fmt.distance($0, miles: miles) }
                    StatTile(value: Fmt.hours(stats.airborneHours), label: String(localized: "In the air"), target: stats.airborneHours) { Fmt.hours($0) }
                    StatTile(value: "\(stats.airports.count)", label: String(localized: "Airports"), target: Double(stats.airports.count)) { "\(Int($0.rounded()))" }
                    StatTile(value: "\(stats.countries.count)", label: String(localized: "Countries"), target: Double(stats.countries.count)) { "\(Int($0.rounded()))" }
                    StatTile(value: "\(stats.airlines.count)", label: String(localized: "Airlines"), target: Double(stats.airlines.count)) { "\(Int($0.rounded()))" }
                    StatTile(value: "\(Fmt.number(stats.earthLaps, digits: 2))×", label: String(localized: "Around the Earth"), target: stats.earthLaps) { "\(Fmt.number($0, digits: 2))×" }
                    StatTile(value: "\(Fmt.number(stats.moonShare * 100, digits: 1))%", label: String(localized: "Of the way to the Moon"), target: stats.moonShare * 100) { "\(Fmt.number($0, digits: 1))%" }
                    StatTile(value: "\(stats.timeZonesCrossed)", label: String(localized: "Time zones crossed"), target: Double(stats.timeZonesCrossed)) { "\(Int($0.rounded()))" }
                    StatTile(value: "\(stats.nightFlights)", label: String(localized: "Night departures"), target: Double(stats.nightFlights)) { "\(Int($0.rounded()))" }
                    if let r = stats.onTimeRate { StatTile(value: "\(Int((r * 100).rounded()))%", label: String(localized: "Arrived on time"), target: r * 100) { "\(Int($0.rounded()))%" } }
                    StatTile(value: "≈ \(Fmt.number(stats.co2Kg / 1000, digits: 1)) t", label: String(localized: "CO₂ (estimate)"), target: stats.co2Kg / 1000) { "≈ \(Fmt.number($0, digits: 1)) t" }
                }

                Card(title: String(localized: "Records"), systemImage: "trophy") {
                    if let l = stats.longest { RecordRow(title: String(localized: "Longest"), flight: l, miles: miles) }
                    if let s = stats.shortest, s.id != stats.longest?.id { RecordRow(title: String(localized: "Shortest"), flight: s, miles: miles) }
                    if let r = stats.routes.first { Text("Most flown route: \(r.name) (\(r.count)×)").font(.subheadline) }
                    if stats.flights.isEmpty { Text("Your completed flights build your Passport.").foregroundStyle(Theme.muted) }
                }

                MonthlyChartCard(stats: stats, year: year)
                TopList(title: String(localized: "Airports"), icon: "building.columns", items: stats.airports)
                TopList(title: String(localized: "Airlines"), icon: "airplane.circle", items: stats.airlines)
                TopList(title: String(localized: "Aircraft"), icon: "airplane", items: stats.aircraft)
                AircraftReportCard(stats: stats)
                ReasonsCard(stats: stats)
                LayoversCard(stats: stats)
                if !stats.countries.isEmpty {
                    Card(title: String(localized: "Countries"), systemImage: "flag") {
                        Text(stats.countries.joined(separator: " · ")).font(.subheadline)
                    }
                }

                StickerCard(stats: stats, year: year, miles: miles)
                }

                Card(title: String(localized: "Your data"), systemImage: "tray.full") {
                    Button { showReview = true } label: { Label("Year in review", systemImage: "sparkles") }
                    Button { importing = true } label: { Label("Import past flights (CSV)", systemImage: "square.and.arrow.down") }
                    if let url = exportURL() {
                        ShareLink(item: url) { Label("Export all flights (CSV)", systemImage: "square.and.arrow.up") }
                    }
                    Text("CSV import works with exports from myFlightradar24, OpenFlights, App in the Air, FlightMemory, Logmyflight, JetLovers, Flighty and most spreadsheets.").font(.caption).foregroundStyle(Theme.muted)
                    if let importMessage { Text(importMessage).font(.footnote).foregroundStyle(Theme.muted).accessibilityAddTraits(.updatesFrequently) }
                    if !importFound.isEmpty {
                        Text("Flights found").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        ForEach(importFound.prefix(5)) { c in ImportCandidateRow(candidate: c) }
                        if importFound.count > 5 { Text("and \(importFound.count - 5) more").font(.caption).foregroundStyle(Theme.muted) }
                        Button("Add all \(importFound.count) flights") {
                            for c in importFound { if var f = model.flight(from: c) { f.travelReason = f.travelReason ?? c.travelReason; model.flights.append(f) } }
                            model.persist()
                            importMessage = String(localized: "Added \(importFound.count) flights.")
                            importFound = []
                        }
                        .buttonStyle(.borderedProminent)
                        .sensoryFeedback(.success, trigger: importMessage)
                    }
                }
            }
            .padding(16)
        }
        .background(Theme.ground)
        .navigationTitle("Passport")
        .sensoryFeedback(.selection, trigger: year)
        .searchable(text: $query, prompt: "Try “longest flight this year” or “to Tokyo”")
        .sheet(isPresented: $showReview) { YearInReview(year: year ?? Calendar.current.component(.year, from: .now)) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText, .text]) { result in
            guard case .success(let url) = result else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                importMessage = String(localized: "Couldn't read that file."); return
            }
            importFound = ImportParser.parseCSV(text)
            importMessage = importFound.isEmpty ? String(localized: "No flights found. The file needs From and To columns.") : String(localized: "Found \(importFound.count) flights.")
        }
    }

    func exportURL() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Contrail flights.csv")
        do { try ImportParser.exportCSV(model.myFlights).write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }
}

struct YearChip: View {
    var label: String
    var isAll = false
    var selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : .primary)
                .background(selected ? Theme.route : Theme.card, in: Capsule())
        }
        .contrailAnimation(Theme.Motion.snappy, value: selected)
        .accessibilityLabel(isAll ? String(localized: "All time") : String(localized: "Year \(label)"))
        .accessibilityHint("Shows your stats for this period")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StatTile: View {
    var value: String
    var label: String
    /// When set, the number counts up from zero on first appear and between values after.
    var target: Double?
    var format: ((Double) -> String)?
    @State private var shown = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(value: String, label: String, target: Double? = nil, format: ((Double) -> String)? = nil) {
        self.value = value
        self.label = label
        self.target = target
        self.format = format
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            number
                .font(.system(.title2, design: .rounded).weight(.bold)).monospacedDigit().lineLimit(typeSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(typeSize.isAccessibilitySize ? 0.8 : 0.6)
            Text(label).font(.caption).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .onAppear { shown = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)   // the final number, never an intermediate count-up frame
    }

    @ViewBuilder
    private var number: some View {
        if let target, let format {
            let shownValue = shown ? target : 0
            CountingText(value: shownValue, format: format)
                .contrailAnimation(Animation.easeOut(duration: 0.9), value: shownValue)
        } else {
            Text(value)
        }
    }
}

struct RecordRow: View {
    var title: String
    var flight: Flight
    var miles: Bool
    @ScaledMetric(relativeTo: .subheadline) private var titleWidth = 80
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        layout {
            Text(title).font(.subheadline.weight(.semibold)).frame(width: typeSize.isAccessibilitySize ? nil : titleWidth, alignment: .leading)
            Text("\(flight.departure.airport.code) → \(flight.arrival.airport.code)").font(.subheadline.monospaced())
            if !typeSize.isAccessibilitySize { Spacer() }
            Text(Fmt.distance(flight.distanceKm, miles: miles)).font(.subheadline.monospacedDigit()).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) flight: \(flight.departure.airport.code) to \(flight.arrival.airport.code), \(Fmt.distance(flight.distanceKm, miles: miles))")
    }
}

/// One flight found in an imported file, spoken as a sentence.
struct ImportCandidateRow: View {
    var candidate: ImportCandidate

    private var sentence: String {
        var parts = [candidate.number.isEmpty ? String(localized: "Flight") : String(localized: "Flight \(candidate.number)")]
        if let f = candidate.from, let t = candidate.to { parts.append(String(localized: "from \(f.code) to \(t.code)")) }
        if let d = candidate.date { parts.append(String(localized: "on \(Fmt.dayYear(d))")) }
        return parts.joined(separator: " ")
    }

    var body: some View {
        HStack {
            Image(systemName: "airplane").foregroundStyle(Theme.route).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.number.isEmpty ? String(localized: "Flight") : candidate.number).font(.subheadline.weight(.semibold))
                if let f = candidate.from, let t = candidate.to {
                    Text("\(f.code) → \(t.code)").font(.caption.monospaced()).foregroundStyle(Theme.muted)
                }
            }
            Spacer()
            if let d = candidate.date { Text(Fmt.dayYear(d)).font(.caption).foregroundStyle(Theme.muted) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sentence)
    }
}

struct PastRow: View {
    var flight: Flight
    var miles: Bool
    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(flight.departure.airport.code) → \(flight.arrival.airport.code)  \(flight.number)").font(.subheadline.weight(.semibold))
                Text(Fmt.dayYear(flight.departure.scheduled, tz: flight.departure.airport.timeZone)).font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
            Text(Fmt.distance(flight.distanceKm, miles: miles)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flight \(flight.number), \(flight.departure.airport.code) to \(flight.arrival.airport.code), \(Fmt.dayYear(flight.departure.scheduled, tz: flight.departure.airport.timeZone)), \(Fmt.distance(flight.distanceKm, miles: miles))")
        .accessibilityAddTraits(.isLink)
    }
}

struct TopList: View {
    var title: String
    var icon: String
    var items: [PassportStats.Count]
    @State private var expanded = false
    @ScaledMetric(relativeTo: .subheadline) private var nameWidth = 120
    @ScaledMetric(relativeTo: .subheadline) private var countWidth = 30
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !items.isEmpty {
            Card(title: title, systemImage: icon) {
                let maxCount = items.first?.count ?? 1
                ForEach(items.prefix(expanded ? 30 : 5)) { it in
                    let stacked = typeSize.isAccessibilitySize
                    let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        Text(it.name).font(.subheadline.weight(.semibold)).lineLimit(stacked ? 3 : 1)
                            .frame(width: stacked ? nil : nameWidth, alignment: .leading)
                        HStack(spacing: 10) {
                            GeometryReader { g in
                                Capsule().fill(Theme.route.opacity(0.75)).frame(width: max(4, g.size.width * CGFloat(it.count) / CGFloat(maxCount)))
                            }.frame(height: 6)
                            Text("\(it.count)").font(.subheadline.monospacedDigit()).frame(minWidth: countWidth, alignment: .trailing)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(it.detail.isEmpty || it.detail == it.name ? it.name : "\(it.name), \(it.detail)")
                    .accessibilityValue(Fmt.flights(it.count))
                }
                if items.count > 5 {
                    Button(expanded ? String(localized: "Show less") : String(localized: "Show all \(items.count)")) { expanded.toggle() }.font(.footnote)
                        .accessibilityHint(expanded ? String(localized: "Collapses the \(title) list") : String(localized: "Expands the \(title) list"))
                }
            }
        }
    }
}

/// Every route you've flown, thicker and brighter the more often you've flown it. Flat map or pitched 3D.
struct RoutesMap: View {
    var flights: [Flight]
    @State private var threeD = false
    @State private var position: MapCameraPosition = .automatic
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let grouped = Dictionary(grouping: flights) { f -> String in [f.departure.airport.code, f.arrival.airport.code].sorted().joined(separator: "-") }
        let maxN = grouped.values.map(\.count).max() ?? 1
        let airports = Dictionary(flights.flatMap { [($0.departure.airport.code, $0.departure.airport), ($0.arrival.airport.code, $0.arrival.airport)] }, uniquingKeysWith: { a, _ in a })
        Map(position: $position) {
            ForEach(Array(grouped.keys).sorted(), id: \.self) { key in
                if let f = grouped[key]?.first {
                    let n = grouped[key]?.count ?? 1
                    MapPolyline(coordinates: GeoMath.greatCircle(f.departure.airport.coordinate, f.arrival.airport.coordinate, segments: 48).map(\.cl))
                        .stroke(Theme.route.opacity(0.35 + 0.65 * Double(n) / Double(maxN)), lineWidth: 1.5 + 3 * CGFloat(n) / CGFloat(maxN))
                }
            }
            ForEach(Array(airports.values), id: \.code) { a in
                Annotation(a.code, coordinate: a.coordinate.cl) { Circle().fill(Theme.route).frame(width: 6, height: 6) }
            }
        }
        .mapStyle(threeD
                  ? MapStyle.imagery(elevation: .realistic)
                  : MapStyle.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        // The numbers below the map say the same thing in text, so the map is one quiet element.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(flights.isEmpty ? String(localized: "Map of your routes, empty") : String(localized: "Map of your routes: \(grouped.count) routes between \(airports.count) airports"))
        .overlay(alignment: .topTrailing) {
            Picker("Map view", selection: $threeD) {
                Text("2D").tag(false)
                Text("3D").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 96)
            .padding(8)
            .accessibilityHint("Switches the map between flat and 3D")
            .sensoryFeedback(.selection, trigger: threeD)
        }
        .overlay {
            if flights.isEmpty {
                Text("Your routes will be drawn here").font(.footnote).padding(8).background(.thinMaterial, in: Capsule()).accessibilityHidden(true)
            }
        }
        .onChange(of: threeD) { _, on in
            withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) {
                position = on ? pitchedCamera(Array(airports.values)) : .automatic
            }
        }
    }

    /// Centre on the mean direction of the airports and back off far enough to see the farthest one.
    private func pitchedCamera(_ airports: [AirportRef]) -> MapCameraPosition {
        guard !airports.isEmpty else { return .automatic }
        var x = 0.0, y = 0.0, z = 0.0
        for a in airports {
            let la = GeoMath.rad(a.lat), lo = GeoMath.rad(a.lon)
            x += cos(la) * cos(lo); y += cos(la) * sin(lo); z += sin(la)
        }
        let n = Double(airports.count)
        let center = Coord(lat: GeoMath.deg(atan2(z / n, sqrt(x * x + y * y) / n)), lon: GeoMath.deg(atan2(y / n, x / n)))
        let reach = airports.map { GeoMath.distanceKm(center, $0.coordinate) }.max() ?? 500
        let distance = min(max(reach * 1000 * 2.6, 600_000), 22_000_000)
        return .camera(MapCamera(centerCoordinate: center.cl, distance: distance, heading: 0, pitch: 55))
    }
}

// MARK: - Year in review

struct YearInReview: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var year: Int
    @State private var page: Int? = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let flights = model.flights.filter { Calendar.current.component(.year, from: $0.departure.scheduled) == year }
        let s = PassportStats(flights)
        let miles = model.settings.usesMiles
        let pages: [(String, String, String)] = [
            ("\(year)", Fmt.flights(s.flights.count), String(localized: "Your year in the air")),
            (Fmt.distance(s.totalKm, miles: miles), String(localized: "flown"), String(localized: "That's \(Fmt.number(s.earthLaps, digits: 2)) times around the Earth")),
            (String(localized: "\(Fmt.number(s.airborneHours)) hours"), String(localized: "above the clouds"), String(localized: "About \(Fmt.number(s.airborneHours / 24, digits: 1)) days aloft")),
            (String(localized: "\(s.airports.count) airports"), String(localized: "in \(s.countries.count) countries"), s.airports.first.map { String(localized: "You passed through \($0.detail.isEmpty ? $0.name : $0.detail) the most: \($0.count) times") } ?? ""),
            (s.longest.map { "\($0.departure.airport.code) → \($0.arrival.airport.code)" } ?? "—", String(localized: "longest flight"), s.longest.map { Fmt.distance($0.distanceKm, miles: miles) } ?? ""),
            (s.airlines.first?.name ?? "—", String(localized: "your top airline"), s.aircraft.first.map { String(localized: "Favourite aircraft: \($0.name)") } ?? "")
        ]
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { index, p in
                            ReviewCard(big: p.0, middle: p.1, small: p.2, year: year)
                                .padding(24)
                                .containerRelativeFrame([.horizontal, .vertical])
                                .reviewPageEffect()
                                .id(index)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $page)
                PageDots(count: pages.count, current: page ?? 0)
                    .padding(.bottom, 12)
                    .accessibilityAdjustableAction { direction in
                        let cur = page ?? 0
                        withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                            switch direction {
                            case .increment: page = min(pages.count - 1, cur + 1)
                            case .decrement: page = max(0, cur - 1)
                            @unknown default: break
                            }
                        }
                    }
            }
            .background(Theme.ground)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if let img = shareImage(s, miles: miles) {
                        ShareLink(item: img, preview: SharePreview("My \(String(year)) in the air", image: img)) { Label("Share year in review", systemImage: "square.and.arrow.up").labelStyle(.iconOnly) }
                    }
                }
            }
        }
    }

    @MainActor
    func shareImage(_ s: PassportStats, miles: Bool) -> Image? {
        let card = ShareCard(year: year, stats: s, miles: miles).frame(width: 1080 / 3, height: 1920 / 3)
        let r = ImageRenderer(content: card)
        r.scale = 3
        return r.uiImage.map { Image(uiImage: $0) }
    }
}

struct ReviewCard: View {
    var big: String
    var middle: String
    var small: String
    var year: Int
    @ScaledMetric(relativeTo: .largeTitle) private var bigSize = 48

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("CONTRAIL · \(String(year))").font(.caption.weight(.bold)).kerning(2).foregroundStyle(.white.opacity(0.7))
            Spacer()
            Text(big).font(.system(size: bigSize, weight: .heavy, design: .rounded)).foregroundStyle(.white).minimumScaleFactor(0.4).lineLimit(3)
            Text(middle).font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
            Text(small).font(.body).foregroundStyle(.white.opacity(0.75))
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { ReviewBackground() }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(String(year)) in review: \(big) \(middle)"))
        .accessibilityValue(small)
    }
}

/// Mesh gradient on iOS 18, the plain two-colour gradient on iOS 17.
struct ReviewBackground: View {
    private static let navy = Color(red: 0.05, green: 0.07, blue: 0.13)
    private static let plum = Color(red: 0.45, green: 0.05, blue: 0.32)
    private static let rose = Color(red: 0.72, green: 0.12, blue: 0.48)
    private static let deep = Color(red: 0.09, green: 0.10, blue: 0.24)

    var body: some View {
        if #available(iOS 18.0, *) {
            MeshGradient(
                width: 3, height: 3,
                points: [
                    SIMD2<Float>(0.0, 0.0), SIMD2<Float>(0.5, 0.0), SIMD2<Float>(1.0, 0.0),
                    SIMD2<Float>(0.0, 0.5), SIMD2<Float>(0.6, 0.4), SIMD2<Float>(1.0, 0.5),
                    SIMD2<Float>(0.0, 1.0), SIMD2<Float>(0.5, 1.0), SIMD2<Float>(1.0, 1.0)
                ],
                colors: [
                    ReviewBackground.navy, ReviewBackground.deep, ReviewBackground.navy,
                    ReviewBackground.deep, ReviewBackground.plum, ReviewBackground.deep,
                    ReviewBackground.plum, ReviewBackground.rose, ReviewBackground.plum
                ]
            )
        } else {
            LinearGradient(colors: [ReviewBackground.navy, ReviewBackground.plum], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// Page indicator for the Year in Review pager.
struct PageDots: View {
    var count: Int
    var current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? Theme.route : Theme.line)
                    .frame(width: i == current ? 18 : 6, height: 6)
            }
        }
        .contrailAnimation(Theme.Motion.snappy, value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Year in review page")
        .accessibilityValue("\(current + 1) of \(count)")
    }
}

private struct ReviewPageEffect: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.scrollTransition(axis: .horizontal) { view, phase in
                view
                    .scaleEffect(phase.isIdentity ? 1 : 0.9)
                    .rotation3DEffect(.degrees(phase.value * -12), axis: (x: 0, y: 1, z: 0))
                    .opacity(phase.isIdentity ? 1 : 0.6)
            }
        }
    }
}

extension View {
    func reviewPageEffect() -> some View { modifier(ReviewPageEffect()) }
}

/// Story-sized card for sharing.
struct ShareCard: View {
    var year: Int
    var stats: PassportStats
    var miles: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MY \(String(year)) IN THE AIR").font(.caption.weight(.heavy)).kerning(2).foregroundStyle(.white.opacity(0.7))
            Text(Fmt.flights(stats.flights.count)).font(.system(size: 40, weight: .heavy, design: .rounded))
            row(Fmt.distance(stats.totalKm, miles: miles), String(localized: "flown"))
            row(Fmt.hours(stats.airborneHours), String(localized: "in the air"))
            row("\(stats.airports.count)", String(localized: "airports"))
            row("\(stats.countries.count)", String(localized: "countries"))
            row("\(Fmt.number(stats.earthLaps, digits: 2))×", String(localized: "around the Earth"))
            Spacer()
            Text("Tracked with Contrail").font(.caption).foregroundStyle(.white.opacity(0.6))
        }
        .foregroundStyle(.white)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.13), Color(red: 0.45, green: 0.05, blue: 0.32)], startPoint: .top, endPoint: .bottom))
    }

    func row(_ v: String, _ l: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(v).font(.title2.weight(.bold).monospacedDigit())
            Text(l).font(.body).foregroundStyle(.white.opacity(0.75))
        }
    }
}
