import SwiftUI
import MapKit
import UniformTypeIdentifiers

struct PassportView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.shell) private var shell
    @State private var year: Int? = nil
    @State private var query = ""
    @State private var showReview = false
    @State private var importing = false
    @State private var importFound: [ImportCandidate] = []
    @State private var importMessage: String?
    /// True until the first-appear count-up and card reveal have had their turn this session.
    @State private var introPending = !PassportIntro.hasPlayed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var scoped: [Flight] {
        guard let year else { return model.flights }
        return model.flights.filter { Calendar.current.component(.year, from: $0.departure.scheduled) == year }
    }

    private var reviewYear: Int {
        year ?? PassportStats.years(in: model.flights).first ?? Calendar.current.component(.year, from: .now)
    }

    var body: some View {
        let stats = PassportStats(scoped)
        let miles = model.settings.usesMiles
        let intro = introPending && !reduceMotion   // Reduce Motion shows the final state straight away
        ScrollView {
            VStack(spacing: 16) {
                if shell.isShell {
                    SheetHeader(title: String(localized: "Passport"),
                                onShare: { showReview = true },
                                onProfile: shell.openSettings)
                    inlineSearch
                } else {
                    // iPad and Mac: the title sits in the same column as the chips and cards, not out at the window's
                    // edge where the navigation bar's large title put it.
                    SheetHeader(title: String(localized: "Passport"), onShare: { showReview = true })
                }
                if model.hasSampleTrip { SampleTripBanner() }
                yearChips

                if stats.flights.isEmpty && year == nil {
                    VStack(spacing: 14) {
                        EmptyStateView(symbol: "book.closed", title: String(localized: "Your Passport is empty"),
                                       message: String(localized: "Every flight you take adds its distance, airports, countries and aircraft here. Bring in past trips to fill it now."))
                        Button { importing = true } label: { Label("Import past flights (CSV)", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                    }
                    .padding(.vertical, 24)
                } else {
                    if !shell.isShell {
                        RoutesMap(flights: stats.flights, animateIn: intro)
                            .frame(height: typeSize.isAccessibilitySize ? 340 : 260)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                    }

                    if !query.isEmpty { searchResults(miles: miles) }

                    LogbookHero(stats: stats, year: year, miles: miles, intro: intro)
                        .passportCardMotion(index: 0, intro: intro)
                    DelaysHero(stats: stats, scopeFlights: scoped, intro: intro)
                        .passportCardMotion(index: 1, intro: intro)
                    AircraftHero(stats: stats)
                        .passportCardMotion(index: 2, intro: intro)
                    RoutesHero(stats: stats)
                        .passportCardMotion(index: 3, intro: intro)

                    NavigationLink { BadgesView() } label: { BadgesEntryCard(flights: model.flights) }
                        .buttonStyle(.plain)
                    TripsEntryLink()
                    ReplaysEntryLink()

                    PastFlightsSection(flights: stats.flights)
                        .padding(.top, 8)
                    PrintGalleryLink()

                    StickerCard(stats: stats, year: year, miles: miles)
                    YearCardShareCard(stats: stats, year: year, miles: miles)
                }

                dataCard
            }
            .padding(16)
            .readableWidth()
        }
        .accessibilityIdentifier("passport.screen")
        .background(shell.isShell ? Color.clear : Theme.ground)
        .modifier(PassportChrome(isShell: shell.isShell, query: $query))
        .sensoryFeedback(.selection, trigger: year)
        // A year whose flights were all deleted has no chip any more, so fall back to All time.
        .onChange(of: model.flights.count) { _, _ in
            if let y = year, !PassportStats.years(in: model.flights).contains(y) { year = nil }
            drawOnMap()
        }
        .onChange(of: year) { _, _ in drawOnMap() }
        .fullScreenCover(isPresented: $showReview) { YearStoryView(year: reviewYear, flights: model.flights, miles: miles) }
        .onAppear {
            PassportIntro.hasPlayed = true
            drawOnMap()
        }
        .task {
            // Long enough for the count-up and card reveal; after that, cards that scroll into view show final numbers.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            introPending = false
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText, .text]) { result in
            guard case .success(let url) = result else { return }
            // A logbook of a few thousand rows takes a moment to read, so it is read off the main thread.
            Task {
                let found: [ImportCandidate]? = await Task.detached(priority: .userInitiated) { () -> [ImportCandidate]? in
                    ImportParser.readCSVFile(at: url)
                }.value
                guard let found else {
                    importMessage = String(localized: "Couldn't read that file.")
                    return
                }
                importFound = found
                importMessage = found.isEmpty ? String(localized: "No flights found. The file needs From and To columns.") : String(localized: "Found \(found.count) flights.")
            }
        }
    }

    /// The routes of the selected period go on the shell's backdrop map.
    private func drawOnMap() {
        guard shell.isShell else { return }
        shell.showOnMap(PassportStats(scoped).flights)
    }

    // MARK: Pieces

    private var yearChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                YearChip(label: String(localized: "All-Time"), isAll: true, selected: year == nil) { withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { year = nil } }
                    .chipScrollEffect()
                ForEach(PassportStats.years(in: model.flights), id: \.self) { y in
                    YearChip(label: String(y), selected: year == y) { withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { year = y } }
                        .chipScrollEffect()
                }
            }
        }
    }

    /// Without a navigation bar there is nowhere for `.searchable`, so the shell gets an inline field.
    private var inlineSearch: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField("Try “longest flight this year” or “to Tokyo”", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 44)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func searchResults(miles: Bool) -> some View {
        let r = FlightSearch.run(query, in: scoped)
        return Card(title: r.explanation, systemImage: "magnifyingglass") {
            if r.results.isEmpty { Text("No flights match.").foregroundStyle(Theme.muted) }
            ForEach(r.results.prefix(25)) { f in
                NavigationLink { FlightDetailView(flightID: f.id) } label: { PastRow(flight: f, miles: miles) }.foregroundStyle(.primary)
            }
        }
    }

    private var dataCard: some View {
        Card(title: String(localized: "Share & data"), systemImage: "tray.full") {
            Button { showReview = true } label: { Label("Year in review", systemImage: "sparkles") }
                .frame(minHeight: 44)
                .disabled(!model.flights.contains { !$0.isFriend && Calendar.current.component(.year, from: $0.departure.scheduled) == reviewYear })
            Button { importing = true } label: { Label("Import past flights (CSV)", systemImage: "square.and.arrow.down") }
                .frame(minHeight: 44)
            if !model.myFlights.isEmpty {
                ShareLink(item: FlightsCSV(flights: model.myFlights), preview: SharePreview("Contrail flights")) {
                    Label("Export all flights (CSV)", systemImage: "square.and.arrow.up")
                }
                .frame(minHeight: 44)
            }
            Text("CSV import works with exports from myFlightradar24, OpenFlights, App in the Air, FlightMemory, Logmyflight, JetLovers, Flighty and most spreadsheets.").font(.caption).foregroundStyle(Theme.muted)
            if let importMessage { Text(importMessage).font(.footnote).foregroundStyle(Theme.muted).accessibilityAddTraits(.updatesFrequently) }
            if !importFound.isEmpty {
                Text("Flights found").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(importFound.prefix(5)) { c in ImportCandidateRow(candidate: c) }
                if importFound.count > 5 { Text("and \(importFound.count - 5) more").font(.caption).foregroundStyle(Theme.muted) }
                Button("Add all \(importFound.count) flights") {
                    // Same flight on the same day is skipped, so importing one file twice adds nothing new.
                    for c in importFound {
                        guard var f = model.flight(from: c) else { continue }
                        let dup = model.flights.contains { e in
                            e.sharesNumber(with: f) && e.departure.airport.code == f.departure.airport.code
                                && Calendar.current.isDate(e.departure.scheduled, inSameDayAs: f.departure.scheduled) && !e.isFriend
                        }
                        if dup { continue }
                        f.travelReason = f.travelReason ?? c.travelReason
                        model.flights.append(f)
                    }
                    model.persist()
                    importMessage = String(localized: "Added \(importFound.count) flights.")
                    importFound = []
                }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                .sensoryFeedback(.success, trigger: importMessage)
            }
        }
    }
}

/// Inside the shell: no navigation title and no bar. Elsewhere: the title and the search field.
private struct PassportChrome: ViewModifier {
    var isShell: Bool
    @Binding var query: String

    func body(content: Content) -> some View {
        if isShell {
            content.toolbar(.hidden, for: .navigationBar)
        } else {
            content
                .navigationTitle("Passport")
                // The large title is drawn in the content column instead; the bar keeps only the search field.
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                    }
                }
                .searchable(text: $query, prompt: "Try “longest flight this year” or “to Tokyo”")
        }
    }
}

/// The CSV is written only when the share sheet asks for it, not on every redraw of the Passport.
struct FlightsCSV: Transferable {
    var flights: [Flight]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { item in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Contrail flights.csv")
            try ImportParser.exportCSV(item.flights).write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}

/// Remembers for the rest of the session that the Passport intro (count-up, route reveal) has played.
enum PassportIntro {
    static var hasPlayed = false
}

/// Chips fade and shrink a little as they leave the edge of the scroll view. Nothing under Reduce Motion.
private struct ChipScrollEffect: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.scrollTransition(axis: .horizontal) { view, phase in
                view.opacity(phase.isIdentity ? 1 : 0.5).scaleEffect(phase.isIdentity ? 1 : 0.9)
            }
        }
    }
}

extension View {
    fileprivate func chipScrollEffect() -> some View { modifier(ChipScrollEffect()) }
}

struct YearChip: View {
    var label: String
    var isAll = false
    var selected: Bool
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(label).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Theme.muted)
                .background {
                    if selected {
                        Capsule().fill(scheme == .dark ? Color.white.opacity(0.16) : Color(hex: 0x0B1220).opacity(0.88))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
    /// What VoiceOver says instead of `value` when that is an abbreviation ("25m late", "246 h").
    var spoken: String?
    var target: Double?
    var format: ((Double) -> String)?
    @State private var shown: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `animates: false` starts at the final number (used after the first appearance and under Reduce Motion).
    init(animates: Bool = true, value: String, label: String, spoken: String? = nil, target: Double? = nil, format: ((Double) -> String)? = nil) {
        _shown = State(initialValue: !animates)
        self.value = value
        self.label = label
        self.spoken = spoken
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
        // The final number, never an intermediate count-up frame; a bare dash is read as "Not available".
        .accessibilityValue(spoken ?? (value == "–" || value == "\u{2014}" ? String(localized: "Not available") : value))
    }

    @ViewBuilder
    private var number: some View {
        if let target, let format {
            let shownValue = shown ? target : 0
            CountingText(value: shownValue, format: format)
                .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.9), value: shownValue)
        } else {
            Text(value)
        }
    }
}

struct RecordRow: View {
    var title: String
    var flight: Flight
    var miles: Bool
    @ScaledMetric(relativeTo: .subheadline) private var titleWidth: CGFloat = 80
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
    @ScaledMetric(relativeTo: .subheadline) private var nameWidth: CGFloat = 120
    @ScaledMetric(relativeTo: .subheadline) private var countWidth: CGFloat = 30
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
    /// Routes drawn so far: whole numbers are finished routes, the fraction is the one being drawn. Infinity = all of them.
    @State private var drawn: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `animateIn` draws the routes one after another, oldest first, the first time the map appears.
    init(flights: [Flight], animateIn: Bool = false) {
        self.flights = flights
        self.animateIn = animateIn
        _drawn = State(initialValue: animateIn ? 0 : .infinity)
    }

    private var animateIn: Bool

    private struct Route {
        var key: String
        var from: AirportRef
        var to: AirportRef
        var count: Int
        var firstDate: Date
    }

    private func routes() -> [Route] {
        let grouped = Dictionary(grouping: flights) { f -> String in [f.departure.airport.code, f.arrival.airport.code].sorted().joined(separator: "-") }
        return grouped.compactMap { key, fs -> Route? in
            guard let f = fs.first else { return nil }
            return Route(key: key, from: f.departure.airport, to: f.arrival.airport, count: fs.count, firstDate: fs.map(\.departure.scheduled).min() ?? f.departure.scheduled)
        }
        .sorted { $0.firstDate < $1.firstDate || ($0.firstDate == $1.firstDate && $0.key < $1.key) }
    }

    /// MapKit polylines can't be trimmed, so the route being drawn is rebuilt with a growing prefix of its points.
    private func points(_ r: Route, index: Int) -> [CLLocationCoordinate2D] {
        let all = GeoMath.greatCircle(r.from.coordinate, r.to.coordinate, segments: 48).map(\.cl)
        let progress = drawn - Double(index)
        if progress >= 1 { return all }
        return Array(all.prefix(max(2, Int(Double(all.count) * progress))))
    }

    var body: some View {
        let list = routes()
        let maxN = list.map(\.count).max() ?? 1
        let reached = drawn.isFinite ? Int(drawn.rounded(.up)) : list.count
        let airports = Dictionary(list.prefix(reached).flatMap { [($0.from.code, $0.from), ($0.to.code, $0.to)] }, uniquingKeysWith: { a, _ in a })
        let allAirports = Dictionary(flights.flatMap { [($0.departure.airport.code, $0.departure.airport), ($0.arrival.airport.code, $0.arrival.airport)] }, uniquingKeysWith: { a, _ in a })
        Map(position: $position) {
            ForEach(Array(list.enumerated()), id: \.element.key) { i, r in
                if drawn > Double(i) {
                    MapPolyline(coordinates: points(r, index: i))
                        .stroke(Theme.route.opacity(0.35 + 0.65 * Double(r.count) / Double(maxN)), lineWidth: 1.5 + 3 * CGFloat(r.count) / CGFloat(maxN))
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
        .accessibilityLabel(flights.isEmpty ? String(localized: "Map of your routes, empty") : String(localized: "Map of your routes: \(list.count) routes between \(allAirports.count) airports"))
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
                Text("Your routes will be drawn here").font(.footnote).padding(8).contrailGlass(in: Capsule()).accessibilityHidden(true)
            }
        }
        .onChange(of: threeD) { _, on in
            withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) {
                position = on ? pitchedCamera(Array(allAirports.values)) : .automatic
            }
        }
        .task { await drawIn(routeCount: list.count) }
    }

    /// About 24 steps a second, eased out, two seconds at most. Reduce Motion skips straight to every route.
    private func drawIn(routeCount: Int) async {
        guard animateIn, drawn == 0 else { return }
        guard !reduceMotion, routeCount > 0 else { drawn = .infinity; return }
        let n = Double(routeCount)
        let frames = Int(min(2.0, 0.4 + 0.15 * n) * 24)
        try? await Task.sleep(nanoseconds: 400_000_000)   // let the map settle on its region first
        for i in 1...frames {
            if Task.isCancelled { drawn = .infinity; return }
            let t = Double(i) / Double(frames)
            drawn = n * (1 - (1 - t) * (1 - t))
            try? await Task.sleep(nanoseconds: 41_000_000)
        }
        drawn = .infinity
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

// MARK: - Share card

/// Story-sized card (360 x 640 pt, rendered at 3x = 1080 x 1920). Fixed palette, so the image looks the same wherever it lands.
struct ShareCard: View {
    var label: String
    var stats: PassportStats
    var miles: Bool
    var scheme: ColorScheme = .dark
    /// Month and year only, no days.
    var hideExactDates = true

    private var period: String? {
        let dates = stats.flights.map(\.departure.scheduled)
        guard let first = dates.min(), let last = dates.max() else { return nil }
        return PassportPeriod.label(first: first, last: last, hideExact: hideExactDates)
    }

    var body: some View {
        let p = StoryPalette.make(scheme)
        VStack(alignment: .leading, spacing: 14) {
            Text("MY \(label.uppercased()) IN THE AIR").font(.caption.weight(.heavy)).kerning(2).foregroundStyle(p.accent)
            if let period { Text(period).font(.footnote.weight(.medium)).foregroundStyle(p.secondary) }
            Text(Fmt.flights(stats.flights.count)).font(.system(size: 40, weight: .heavy, design: .rounded))
            row(Fmt.distance(stats.totalKm, miles: miles), String(localized: "flown"), p)
            row(Fmt.hours(stats.airborneHours), String(localized: "in the air"), p)
            row("\(stats.airports.count)", String(localized: "airports"), p)
            row("\(stats.countries.count)", String(localized: "countries"), p)
            row("\(Fmt.number(stats.earthLaps, digits: 2))\u{00D7}", String(localized: "around the Earth"), p)
            Spacer()
            Text("Tracked with Contrail").font(.caption).foregroundStyle(p.secondary)
        }
        .foregroundStyle(p.ink)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(p.background)
        .environment(\.colorScheme, scheme)
        .environment(\.dynamicTypeSize, .large)   // it is an image, so the type size must not depend on the sharer's settings
    }

    func row(_ v: String, _ l: String, _ p: StoryPalette) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(v).font(.title2.weight(.bold).monospacedDigit())
            Text(l).font(.body).foregroundStyle(p.secondary)
        }
    }
}
