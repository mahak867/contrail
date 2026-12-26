import SwiftUI
import MapKit

// MARK: - Sections and detents

enum ShellTab: String, CaseIterable, Identifiable {
    case flights, friends, passport
    var id: String { rawValue }
    var title: String {
        switch self {
        case .flights: return String(localized: "My Flights")
        case .friends: return String(localized: "Friends")
        case .passport: return String(localized: "Passport")
        }
    }
    var symbol: String {
        switch self {
        case .flights: return "airplane.departure"
        case .friends: return "person.2.fill"
        case .passport: return "globe.europe.africa.fill"
        }
    }
}

enum ShellDetent: String {
    case peek, full
}

/// A flight to show, apart from plain ids so that it has a destination of its own.
struct OpenedFlight: Hashable, Identifiable { var id: UUID }

// MARK: - Shell

/// Map-first iPhone shell: full-screen map backdrop, a draggable sheet with the selected section,
/// and a floating capsule tab bar with a separate search button.
struct MapShell: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @SceneStorage("shell.tab") private var tab: ShellTab = .flights
    @SceneStorage("shell.detent.flights") private var flightsDetent: ShellDetent = .peek
    @SceneStorage("shell.detent.friends") private var friendsDetent: ShellDetent = .full
    @SceneStorage("shell.detent.passport") private var passportDetent: ShellDetent = .peek

    @State private var mapFlights: [Flight] = []
    @State private var camera: MapCameraPosition = .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 25, longitude: 15), distance: 28_000_000, heading: 0, pitch: 0))
    @AppStorage(KeepskyMapStyle.storageKey) private var mapStyle: KeepskyMapStyle = .satellite3D
    @AppStorage(KeepskyMapStyle.trafficKey) private var roadTraffic = false
    @State private var mapHeading = 0.0
    @State private var now = Date()
    @State private var showSearch = false
    @State private var showSettings = false
    /// The flight opened from the list, through the window.
    @State private var opened: OpenedFlight?
    @StateObject private var opener = FlightOpener()
    @GestureState private var dragY: CGFloat = 0
    @Namespace private var tabNS
    /// Which airports print their code on the map, and how many nearby airports each code stands for. Nil until the
    /// map has been measured, when every airport shows its own code.
    @State private var labelCounts: [String: Int]?
    /// The box an airport label covers on screen; two labels closer than this would overlap.
    @ScaledMetric(relativeTo: .caption2) private var labelBoxWidth: CGFloat = 34
    @ScaledMetric(relativeTo: .caption2) private var labelBoxHeight: CGFloat = 26

    private let peekFraction: CGFloat = 0.45
    private let stripHeight: CGFloat = 8
    private let barHeight: CGFloat = 64
    private let barBottomGap: CGFloat = 8

    private var detent: ShellDetent {
        get {
            switch tab {
            case .flights: return flightsDetent
            case .friends: return friendsDetent
            case .passport: return passportDetent
            }
        }
        nonmutating set {
            switch tab {
            case .flights: flightsDetent = newValue
            case .friends: friendsDetent = newValue
            case .passport: passportDetent = newValue
            }
        }
    }

    private var actions: ShellActions {
        ShellActions(
            openSettings: { showSettings = true },
            openSearch: { showSearch = true },
            showOnMap: { flights in setMapFlights(flights) },
            isShell: true
        )
    }

    var body: some View {
        NavigationStack {
            ZStack {
                backdrop
                // Read the safe area here (not ignored), then lay the overlay out over the whole screen.
                GeometryReader { geo in
                    let insets = geo.safeAreaInsets
                    let full = CGSize(width: geo.size.width + insets.leading + insets.trailing,
                                      height: geo.size.height + insets.top + insets.bottom)
                    let metrics = Metrics(size: full, topInset: insets.top,
                                          peekFraction: peekFraction, strip: stripHeight)
                    ZStack(alignment: .topLeading) {
                        mapStyleButton(metrics: metrics)
                        sheet(metrics: metrics, bottomInset: insets.bottom)
                        tabBar(bottomInset: insets.bottom)
                    }
                    .frame(width: full.width, height: full.height, alignment: .topLeading)
                    .ignoresSafeArea()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { FlightDetailView(flightID: $0) }
            .navigationDestination(item: $opened) { FlightDetailView(flightID: $0.id, opener: opener) }
        }
        .overlay { FlightOpeningOverlay(opener: opener) }
        .sensoryFeedback(.selection, trigger: tab)
        .sheet(isPresented: $showSearch) {
            AddFlightView().presentationDetents([.large])
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { ShellSettingsSheet() }
        }
        .onAppear {
            if let t = ScreenshotScenario.tab { tab = t }
        }
        // Command-N and Command-F from a hardware keyboard both open search, where flights are added
        // (Command-R is handled in RootView for every layout).
        .onChange(of: model.pendingCommand) { _, command in
            guard command == .addFlight || command == .find else { return }
            model.pendingCommand = nil
            showSearch = true
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                now = Date()
            }
        }
    }

    // MARK: Geometry

    private struct Metrics {
        var size: CGSize
        var topInset: CGFloat
        var peekFraction: CGFloat
        var strip: CGFloat
        var fullTop: CGFloat { topInset + strip }
        var peekTop: CGFloat { max(fullTop + 120, size.height * peekFraction) }
        func top(for d: ShellDetent) -> CGFloat { d == .full ? fullTop : peekTop }
    }

    /// Sheet top for the current detent plus the live drag, rubber-banded beyond both ends.
    private func liveTop(_ m: Metrics) -> CGFloat {
        let raw = m.top(for: detent) + dragY
        if raw < m.fullTop { return m.fullTop - rubber(m.fullTop - raw) }
        if raw > m.peekTop { return m.peekTop + rubber(raw - m.peekTop) }
        return raw
    }

    private func rubber(_ x: CGFloat) -> CGFloat {
        let limit: CGFloat = 60
        return limit * (1 - 1 / (x / limit + 1))
    }

    // MARK: Sheet

    private func sheet(metrics m: Metrics, bottomInset: CGFloat) -> some View {
        let top = liveTop(m)
        let shape = UnevenRoundedRectangle(topLeadingRadius: 32, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 32, style: .continuous)
        return VStack(spacing: 0) {
            grabber(metrics: m)
            content
                .environment(\.shell, actions)
                .environment(\.openFlight, tab == .flights ? { id in
                    opener.open(id, still: reduceMotion || ScreenshotScenario.isActive) { opened = OpenedFlight(id: $0) }
                } : nil)
                // The end of the content stops clear of the bar and of the fade above it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: barLift(bottomInset: bottomInset) + barHeight + 24)
                }
        }
        .frame(width: m.size.width, height: max(0, m.size.height - top), alignment: .top)
        .overlay(alignment: .bottom) { barFade(bottomInset: bottomInset) }
        .background(Theme.sheet, in: shape)
        .clipShape(shape)
        .overlay(alignment: .top) {
            shape.strokeBorder(Theme.hairline, lineWidth: 0.5).allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 16, y: -2)
        .offset(y: top)
        .keepskyAnimation(Theme.Motion.smooth, value: detent)
        .keepskyAnimation(Theme.Motion.smooth, value: tab)
    }

    @ViewBuilder
    private var content: some View {
        Group {
            switch tab {
            case .flights: FlightsView()
            case .friends: FriendsView()
            case .passport: PassportView()
            }
        }
        .id(tab)
        .transition(.opacity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func grabber(metrics m: Metrics) -> some View {
        Capsule()
            .fill(Color.secondary.opacity(0.45))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .updating($dragY) { value, state, _ in state = value.translation.height }
                    .onEnded { value in
                        let projected = m.top(for: detent) + value.predictedEndTranslation.height
                        let mid = (m.fullTop + m.peekTop) / 2
                        let target: ShellDetent = projected < mid ? .full : .peek
                        withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { detent = target }
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Sheet handle"))
            .accessibilityIdentifier("shell.grabber")
            .accessibilityValue(Text(detent == .full ? String(localized: "Expanded") : String(localized: "Showing map")))
            .accessibilityAdjustableAction { dir in
                withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) {
                    detent = dir == .increment ? .full : .peek
                }
            }
            .accessibilityAction(named: Text("Expand")) {
                withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { detent = .full }
            }
            .accessibilityAction(named: Text("Show map")) {
                withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { detent = .peek }
            }
    }

    // MARK: Tab bar

    /// How far the bar sits above the bottom edge of the screen.
    private func barLift(bottomInset: CGFloat) -> CGFloat { max(bottomInset - 14, barBottomGap) }

    /// Behind the floating bar the sheet's content fades into the sheet colour, so text scrolling under the glass
    /// fades out instead of showing through it half legible. Solid from the bar's middle down, fading out above it.
    private func barFade(bottomInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Theme.sheet.opacity(0), Theme.sheet], startPoint: .top, endPoint: .bottom)
                .frame(height: 56)
            Theme.sheet
                .frame(height: barLift(bottomInset: bottomInset) + barHeight / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func tabBar(bottomInset: CGFloat) -> some View {
        VStack {
            Spacer(minLength: 0)
            KeepskyGlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    HStack(spacing: 2) {
                        ForEach(ShellTab.allCases) { t in tabItem(t) }
                    }
                    .padding(4)
                    .keepskyGlass(in: Capsule(), interactive: true)

                    Button {
                        showSearch = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.title3.weight(.semibold))
                            .frame(width: barHeight, height: barHeight)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keepskyGlass(in: Circle(), interactive: true)
                    .accessibilityLabel("Search flights")
                    .accessibilityIdentifier("shell.search")
                    // The bar stops growing at xLarge; a long press shows it big for people using larger text.
                    .accessibilityShowsLargeContentViewer { Label("Search flights", systemImage: "magnifyingglass") }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .padding(.horizontal, 16)
            .padding(.bottom, barLift(bottomInset: bottomInset))
        }
    }

    private func tabItem(_ t: ShellTab) -> some View {
        let selected = tab == t
        return Button {
            guard tab != t else { return }
            withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { tab = t }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: t.symbol).font(.system(size: 20, weight: .semibold))
                Text(t.title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(selected ? Theme.sky : Color.primary.opacity(contrast == .increased ? 1 : 0.78))
            .frame(maxWidth: .infinity, minHeight: barHeight - 8)
            .padding(.horizontal, 10)
            .background {
                if selected {
                    // A cyan tint, not a dark blob: it reads as selected on the light glass too.
                    Capsule().fill(Theme.sky.opacity(contrast == .increased ? 0.26 : 0.16))
                        .overlay(Capsule().strokeBorder(Theme.sky.opacity(0.28), lineWidth: 0.5))
                        .matchedGeometryEffect(id: "tabPill", in: tabNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityIdentifier("tab.\(t.rawValue)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityShowsLargeContentViewer { Label(t.title, systemImage: t.symbol) }
    }

    // MARK: Map

    private func mapStyleButton(metrics m: Metrics) -> some View {
        VStack {
            HStack {
                Spacer()
                MapStyleMenu(size: 48)
            }
            Spacer()
        }
        .padding(.top, m.topInset + 8)
        .padding(.trailing, 16)
    }

    private var backdrop: some View {
        let routes = uniqueRoutes
        let airports = uniqueAirports
        let airborne = mapFlights.prefix(80).filter { FlightClock.phase($0, at: now) == .enRoute }
        let counts = labelCounts
        return MapReader { proxy in
            Map(position: $camera) {
                ForEach(routes, id: \.key) { r in
                    GlowRoute(from: r.from, to: r.to, progress: r.progress)
                }
                ForEach(airports, id: \.code) { a in
                    // Before the map is measured every airport shows its code; after, only each group's lead does.
                    let more: Int? = counts == nil ? 0 : counts?[a.code]
                    Annotation(a.code, coordinate: a.coord.cl) { ShellAirportDot(code: a.code, more: more) }
                        .annotationTitles(.hidden)
                }
                ForEach(airborne) { f in
                    let pos = FlightClock.position(f, at: now)
                    let heading = GeoMath.bearing(pos.coord, (f.divertedTo ?? f.arrival.airport).coordinate)
                    Annotation(f.number, coordinate: pos.coord.cl) {
                        AltitudePlaneMarker(heading: heading, mapHeading: mapHeading,
                                            altitudeFt: FlightClock.estimatedTelemetry(f, at: now).altitudeFt,
                                            isLive: pos.isLive, estimated: !pos.isLive, reduceMotion: reduceMotion, size: 20)
                    }
                    .annotationTitles(.hidden)
                }
            }
            .keepskyMapStyle(mapStyle, traffic: roadTraffic)
            .onMapCameraChange { ctx in
                mapHeading = ctx.camera.heading
                groupLabels(airports, proxy: proxy)
            }
            // A new set of routes: measure again once the camera has had a moment to start its move.
            .task(id: airports.map(\.code)) {
                try? await Task.sleep(nanoseconds: 700_000_000)
                groupLabels(uniqueAirports, proxy: proxy)
            }
        }
        // The dots, arcs and planes are drawn for the eye only; VoiceOver gets one summary instead of unlabelled pins.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flight map")
        .accessibilityValue(Self.spokenMapSummary(mapFlights, now: now))
        .ignoresSafeArea()
    }

    /// What the backdrop map shows, in one sentence: "Routes drawn: 3. In the air: BA 117 to New York."
    static func spokenMapSummary(_ flights: [Flight], now: Date) -> String {
        let shown = Array(flights.prefix(80))
        guard !shown.isEmpty else { return String(localized: "No flights shown", comment: "VoiceOver: the map has no routes on it") }
        let routes = Set(shown.map { "\($0.departure.airport.code)-\($0.arrival.airport.code)" }).count
        var parts = [String(localized: "Routes drawn: \(routes)", comment: "VoiceOver: how many routes the map draws")]
        let airborne = shown.filter { FlightClock.phase($0, at: now) == .enRoute }
        if !airborne.isEmpty {
            let names = airborne.prefix(3).map { f -> String in
                let to = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
                return String(localized: "\(f.number) to \(to)")
            }
            var list = names.joined(separator: ", ")
            if airborne.count > 3 { list += ", " + String(localized: "and \(airborne.count - 3) more", comment: "VoiceOver: more flights in the air than are named") }
            parts.append(String(localized: "In the air: \(list)", comment: "VoiceOver: flights in the air on the map"))
        }
        return parts.joined(separator: ". ")
    }

    private struct RouteKey { var key: String; var from: Coord; var to: Coord; var progress: GlowRoute.Progress }
    private struct AirportKey { var code: String; var coord: Coord; var weight: Int }

    /// One arc per airport pair, at most 80. Solid once flown, solid up to the plane while airborne, dashed before departure.
    private var uniqueRoutes: [RouteKey] {
        var index: [String: Int] = [:], out: [RouteKey] = []
        for f in mapFlights.prefix(80) {
            let a = f.departure.airport, b = f.arrival.airport
            let k = "\(a.code)-\(b.code)"
            let ph = FlightClock.phase(f, at: now)
            let state: GlowRoute.Progress = ph == .enRoute ? .partial(FlightClock.position(f, at: now).coord)
                : (ph == .landed || ph == .arrived ? .complete : .planned)
            if let i = index[k] {
                // Airborne beats flown beats planned.
                if case .partial = out[i].progress { continue }
                if case .partial = state { out[i].progress = state }
                else if state == .complete { out[i].progress = .complete }
            } else {
                index[k] = out.count
                out.append(RouteKey(key: k, from: a.coordinate, to: b.coordinate, progress: state))
            }
        }
        return out
    }

    /// Each airport once, with how many of the shown flights use it.
    private var uniqueAirports: [AirportKey] {
        var index: [String: Int] = [:], out: [AirportKey] = []
        for f in mapFlights.prefix(80) {
            for a in [f.departure.airport, f.arrival.airport] {
                if let i = index[a.code] {
                    out[i].weight += 1
                } else {
                    index[a.code] = out.count
                    out.append(AirportKey(code: a.code, coord: a.coordinate, weight: 1))
                }
            }
        }
        return out
    }

    /// Works out which airport codes would print over each other where the camera is now, and keeps one label per
    /// group ("LHR +2"). Map labels stop growing at xxLarge text, so the box does too.
    private func groupLabels(_ airports: [AirportKey], proxy: MapProxy) {
        var items: [MapLabelGroups.Item] = []
        for a in airports {
            guard let p = proxy.convert(a.coord.cl, to: .local) else { continue }
            items.append(MapLabelGroups.Item(code: a.code, point: p, weight: a.weight))
        }
        // Nothing measured yet (the map isn't on screen): keep what is shown.
        if items.isEmpty && !airports.isEmpty { return }
        let box = CGSize(width: min(labelBoxWidth, 46), height: min(labelBoxHeight, 34))
        let next = MapLabelGroups.labelCounts(MapLabelGroups.groups(items, box: box))
        guard next != labelCounts else { return }
        withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { labelCounts = next }
    }

    private func setMapFlights(_ flights: [Flight]) {
        let changedSet = flights.map(\.id) != mapFlights.map(\.id)
        mapFlights = flights
        if changedSet { fitCamera(flights) }
    }

    /// Fly to a 3D framing of the routes: globe-high for long hauls, tilted for regional ones. The sheet covers the lower
    /// part of the screen, so the view is slid south to leave the routes in the part that stays visible.
    private func fitCamera(_ flights: [Flight]) {
        var pts: [Coord] = []
        for f in flights.prefix(80) {
            let a = f.departure.airport.coordinate, b = f.arrival.airport.coordinate
            pts.append(contentsOf: [a, GeoMath.interpolate(a, b, 0.5), b])
        }
        var bearing: Double?
        if flights.count == 1, let f = flights.first {
            bearing = GeoMath.bearing(f.departure.airport.coordinate, f.arrival.airport.coordinate)
        }
        let target = GlobeFraming.frame(fitting: pts, routeBearing: bearing, bottomBias: 0.6)?.position
            ?? .camera(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 25, longitude: 15), distance: 28_000_000, heading: 0, pitch: 0))
        MapFly.move(reduceMotion: reduceMotion, slow: true) { camera = target }
    }
}

// MARK: - Pieces

private struct ShellAirportDot: View {
    var code: String
    /// Nil when a nearby airport's label stands for this one, so only the dot shows. Otherwise how many nearby
    /// airports this label also stands for.
    var more: Int?

    private var label: String {
        guard let more, more > 0 else { return code }
        return String(localized: "\(code) +\(more)", comment: "Map label: an airport code and how many airports nearby it also stands for, as in LHR +2")
    }

    var body: some View {
        VStack(spacing: 2) {
            Circle().fill(Theme.card).frame(width: 12, height: 12)
                .overlay(Circle().stroke(Theme.mapLine, lineWidth: 3))
            // A hidden label keeps its space, so the dot stays exactly where it was.
            Text(label).font(.caption2.weight(.bold)).foregroundStyle(.white)
                .lineLimit(1).fixedSize()
                .shadow(color: .black.opacity(0.7), radius: 2)
                .opacity(more == nil ? 0 : 1)
        }
        // Map labels don't grow to accessibility sizes: at those sizes they cover the map.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityHidden(true)
    }
}

private struct ShellSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SettingsView()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
    }
}
