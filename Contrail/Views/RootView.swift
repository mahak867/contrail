import SwiftUI
import TipKit

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var section: AppSection? = .flights
    /// The welcome has been finished or skipped (the key the first onboarding used, so nobody sees it twice).
    @AppStorage("onboarding.done") private var onboardingDone = false
    /// The welcome or What's new, decided once per launch (FirstRun.launchSheet).
    @State private var launch: FirstRun.LaunchSheet = .none
    /// Screenshot runs only: an airport screen to show.
    @State private var shotAirport: AirportRef?
    /// Split view (iPad, Mac): whether the sections sidebar shows, the flight open beside the list, and its search.
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @State private var openFlight: UUID?
    @State private var flightQuery = ""
    @State private var findingFlights = false
    @State private var showAddFlight = false
    /// Window width, measured once the window is on screen (0 before).
    @State private var windowWidth: CGFloat = 0

    /// Grows whenever a gate change or delay lands in any flight's change log.
    private var alertCount: Int {
        var n = 0
        for flight in model.flights {
            for event in flight.events where event.kind == .gateChange || event.kind == .delay { n += 1 }
        }
        return n
    }

    var body: some View {
        withFeedback
            .badgeCelebrations()
            .widgetGalleryShot()
            .skyViewShot()
            .shareRecapSiriShots()
            .premiumShot()
            .sheet(item: selectedFlight) { f in
                NavigationStack { FlightDetailView(flightID: f.id) }
            }
            .sheet(item: $model.pendingFriendImport) { f in
                FriendImportSheet(flight: f)
            }
            .sheet(item: $model.pendingSharedImport) { found in
                SharedImportSheet(found: found)
            }
            .sheet(item: $shotAirport) { a in
                NavigationStack { AirportDetailView(airport: a) }
            }
            .sheet(isPresented: $showAddFlight) { AddFlightView() }
            .fullScreenCover(isPresented: showsWelcome) {
                OnboardingView(finish: finishOnboarding)
            }
            .sheet(isPresented: showsWhatsNew) {
                WhatsNewView(done: finishWhatsNew)
                    .presentationDragIndicator(.visible)
            }
            .task {
                launch = FirstRun.launchSheet(welcomeDone: onboardingDone,
                                              hasOwnFlights: model.flights.contains { !model.isSample($0) },
                                              whatsNewSeen: model.settings.whatsNewSeen,
                                              screenshot: ScreenshotScenario.isActive, forced: ScreenshotScenario.launchSheet)
                ContrailTipState.onboarded = onboardingDone && launch != .welcome
                if let t = ScreenshotScenario.tab { section = AppSection(t) }
                await ScreenshotScenario.apply(to: model)
                if let code = ScreenshotScenario.airportCode {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    shotAirport = AirportDatabase.shared.airport(code)
                }
            }
            .onChange(of: onboardingDone) { _, done in ContrailTipState.onboarded = done }
    }

    // The body is split into small typed pieces: as one long modifier chain it was too much for the type checker.
    private var mode: AdaptiveLayout.Mode {
        AdaptiveLayout.mode(widthClass: sizeClass == .regular ? .regular : .compact, width: windowWidth)
    }

    @ViewBuilder private var layout: some View {
        if mode == .split {
            splitLayout
        } else {
            tabLayout
        }
    }

    /// Measures the window and routes keyboard commands and flights opened from elsewhere (alerts, links, Spotlight).
    private var measured: some View {
        layout
            .background {
                GeometryReader { g in
                    Color.clear
                        .onAppear { windowWidth = g.size.width }
                        .onChange(of: g.size.width) { _, w in windowWidth = w }
                }
            }
            .onChange(of: model.pendingCommand) { _, command in handle(command) }
            .onChange(of: model.selectedFlightID) { _, _ in routeSelection() }
            .onChange(of: mode) { _, _ in
                routeSelection()
                updateColumns()
            }
            .onChange(of: section) { _, _ in updateColumns() }
            .onChange(of: windowWidth) { old, new in
                // Only when the window crosses the line (rotation, resizing), so a sidebar shown by hand stays.
                if AdaptiveLayout.sidebar(isFlights: section == .flights, windowWidth: old)
                    != AdaptiveLayout.sidebar(isFlights: section == .flights, windowWidth: new) { updateColumns() }
            }
    }

    private var withFeedback: some View {
        measured
            .sensoryFeedback(trigger: model.myFlights.count, Self.feedback(.success))
            .sensoryFeedback(trigger: alertCount, Self.feedback(.warning))
    }

    /// Plays `feedback` only when the watched count goes up.
    private static func feedback(_ feedback: SensoryFeedback) -> (Int, Int) -> SensoryFeedback? {
        { old, new in new > old ? feedback : nil }
    }

    /// The flight sheet is for the iPhone shell; the split view opens the flight beside the list instead.
    private var selectedFlight: Binding<Flight?> {
        Binding(get: { mode == .split ? nil : model.selectedFlightID.flatMap { model.flight($0) } },
                set: { model.selectedFlightID = $0?.id })
    }

    /// In the split view, a flight opened from an alert, link or Spotlight shows beside the list.
    private func routeSelection() {
        guard mode == .split, let id = model.selectedFlightID else { return }
        section = .flights
        openFlight = id
        model.selectedFlightID = nil
    }

    private func updateColumns() {
        guard mode == .split else { return }
        switch AdaptiveLayout.sidebar(isFlights: (section ?? .flights) == .flights, windowWidth: windowWidth) {
        case .automatic: columns = .automatic
        case .hidden: columns = .doubleColumn
        }
    }

    /// Command-N, -F and -R in the split view; the iPhone shell handles its own (MapShell).
    private func handle(_ command: AppCommand?) {
        guard let command else { return }
        if command == .refresh {
            model.pendingCommand = nil
            Task { await model.refreshAll(force: true) }
            return
        }
        guard mode == .split else { return }
        model.pendingCommand = nil
        switch command {
        case .addFlight:
            showAddFlight = true
        case .find:
            let switching = section != .flights
            section = .flights
            Task {
                // The search field belongs to the flights list, which has to be on screen first.
                if switching { try? await Task.sleep(nanoseconds: 350_000_000) }
                findingFlights = true
            }
        case .refresh:
            break
        }
    }

    /// Opens the featured flight beside the list when none is open, and moves off a flight that was deleted.
    private func showDefaultFlight() {
        let now = Date()
        let upcoming = model.active(now: now).map(\.id)
        let featured = SharedStore.featuredFlight(in: model.flights, now: now)?.id
        let pick = AdaptiveLayout.flightToShow(current: openFlight, featured: featured, upcoming: upcoming, all: Set(model.flights.map(\.id)))
        if pick != openFlight { openFlight = pick }
    }

    private var showsWelcome: Binding<Bool> {
        Binding(get: { launch == .welcome }, set: { if !$0 && launch == .welcome { finishOnboarding(.skipped) } })
    }

    private var showsWhatsNew: Binding<Bool> {
        Binding(get: { launch == .whatsNew }, set: { if !$0 && launch == .whatsNew { finishWhatsNew() } })
    }

    /// The welcome is done for good, and so is this version's What's new (it would only repeat the welcome).
    private func finishOnboarding(_ outcome: OnboardingView.Outcome) {
        launch = .none
        guard !ScreenshotScenario.isActive else { return }
        onboardingDone = true
        model.settings.whatsNewSeen = FirstRun.whatsNewVersion
        if outcome == .demoTrip { model.loadSampleTrip() }
    }

    private func finishWhatsNew() {
        launch = .none
        guard !ScreenshotScenario.isActive else { return }
        onboardingDone = true
        model.settings.whatsNewSeen = FirstRun.whatsNewVersion
    }

    /// iPhone and compact widths: map-first shell with a draggable sheet and floating tab bar.
    private var tabLayout: some View {
        MapShell()
    }

    /// iPad, Mac and other regular widths: a sidebar of sections. My Flights adds a column so its list and the open
    /// flight show together; the other sections fill the detail column.
    @ViewBuilder private var splitLayout: some View {
        if (section ?? .flights) == .flights {
            flightsSplit
        } else {
            sectionsSplit
        }
    }

    private var sidebar: some View {
        List(selection: $section) {
            ForEach(AppSection.allCases) { s in
                NavigationLink(value: s) { Label(s.title, systemImage: s.symbol) }
                    .accessibilityIdentifier("sidebar.\(s.rawValue)")
            }
        }
        .navigationTitle("Contrail")
        .listStyle(.sidebar)
    }

    private var sectionsSplit: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
        } detail: {
            NavigationStack { detail(for: section ?? .flights) }
                .id(section ?? .flights)
        }
    }

    private var flightsSplit: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
        } content: {
            NavigationStack {
                FlightsView(query: flightQuery)
                    .searchable(text: $flightQuery, isPresented: $findingFlights, prompt: Text("Find in your flights"))
            }
            .environment(\.flightPicker, FlightPicker(selected: openFlight) { openFlight = $0 })
            .navigationSplitViewColumnWidth(min: AdaptiveLayout.minimumListWidth,
                                            ideal: AdaptiveLayout.listWidth(for: windowWidth),
                                            max: AdaptiveLayout.maximumListWidth)
        } detail: {
            NavigationStack { openFlightDetail }
        }
        .onAppear { showDefaultFlight() }
        .onChange(of: model.flights.map(\.id)) { _, _ in showDefaultFlight() }
    }

    @ViewBuilder private var openFlightDetail: some View {
        if let id = openFlight, model.flight(id) != nil {
            FlightDetailView(flightID: id).id(id)
        } else {
            ContentUnavailableView {
                Label("No flight open", systemImage: "airplane")
            } description: {
                Text("Pick a flight in the list to see its live map, gate and delay forecast here.")
            }
            .background(Theme.sheet)
        }
    }

    @ViewBuilder
    private func detail(for s: AppSection) -> some View {
        switch s {
        case .flights: FlightsView()
        case .airports: AirportsView()
        case .passport: PassportView()
        case .friends: FriendsView()
        case .settings: SettingsView()
        }
    }
}

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case flights, airports, passport, friends, settings
    var id: String { rawValue }

    /// The split-view section that matches an iPhone shell tab.
    init(_ tab: ShellTab) {
        switch tab {
        case .flights: self = .flights
        case .friends: self = .friends
        case .passport: self = .passport
        }
    }

    var title: String {
        switch self {
        case .flights: return String(localized: "Flights")
        case .airports: return String(localized: "Airports")
        case .passport: return String(localized: "Passport")
        case .friends: return String(localized: "Friends")
        case .settings: return String(localized: "Settings")
        }
    }
    var symbol: String {
        switch self {
        case .flights: return "airplane"
        case .airports: return "building.columns"
        case .passport: return "globe.europe.africa"
        case .friends: return "person.2"
        case .settings: return "gearshape"
        }
    }
}

struct FriendImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var flight: Flight
    @ScaledMetric(relativeTo: .largeTitle) var iconSize: CGFloat = 54

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "person.crop.circle.badge.plus").font(.system(size: iconSize)).foregroundStyle(Theme.route)
                    .accessibilityHidden(true)
                Text("\(flight.friendName ?? String(localized: "A friend")) shared a flight").font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text("\(flight.number)  \(flight.departure.airport.code) → \(flight.arrival.airport.code)\n\(Fmt.day(flight.departure.scheduled, tz: flight.departure.airport.timeZone)), departs \(Fmt.timeWithZone(flight.departure.scheduled, tz: flight.departure.airport.timeZone))")
                    .multilineTextAlignment(.center).foregroundStyle(Theme.muted)
                Text("You'll get their gate, delay and landing alerts, and a pickup plan for when they arrive. Seat and booking code are never shared.")
                    .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
                Button {
                    model.add(flight)
                    dismiss()
                } label: { Text("Track this flight").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Theme.routeFill).controlSize(.large)
            }
            .padding(24)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

/// Flights found in a file you shared to Contrail. Nothing is added until you tap Add on one.
struct SharedImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    var found: SharedImport
    /// The rule-based results with the on-device model's checked suggestions merged in, once it has read the file.
    @State private var read: [ImportCandidate]?
    /// The rule-based list `read` was built from; forwarded emails can add to the sheet while it is open.
    @State private var readBase: [UUID] = []
    @State private var reading = false

    private var candidates: [ImportCandidate] {
        guard let read, readBase == found.candidates.map(\.id) else { return found.candidates }
        return read
    }

    var body: some View {
        NavigationStack {
            List {
                if reading {
                    LookupSkeleton(label: String(localized: "Reading the text on this device"))
                } else if candidates.isEmpty {
                    Text("No flights found in \(found.fileName).").foregroundStyle(Theme.muted)
                } else {
                    Section {
                        CandidateList(candidates: candidates)
                    } header: {
                        Text("Found \(candidates.count) in \(found.fileName)").accessibilityAddTraits(.isHeader)
                    } footer: {
                        if candidates.contains(where: { !$0.suggested.isEmpty }) {
                            Text("Suggested details were read by the on-device model. Check them before you add a flight.")
                        }
                    }
                }
            }
            .task(id: found.candidates.map(\.id)) {
                // Only when the rules missed something and the model runs on this phone; otherwise nothing changes.
                let base = found.candidates
                guard !found.text.isEmpty, OnDeviceFlightReader.shouldRead(after: base) else { return }
                reading = true
                let merged = await OnDeviceFlightReader.candidates(in: found.text, source: found.fileName, rule: base)
                reading = false
                guard !Task.isCancelled else { return }
                read = merged
                readBase = base.map(\.id)
            }
            .navigationTitle("Add from file")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
