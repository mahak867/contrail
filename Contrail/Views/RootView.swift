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
                await ScreenshotScenario.apply(to: model)
                if let code = ScreenshotScenario.airportCode {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    shotAirport = AirportDatabase.shared.airport(code)
                }
            }
            .onChange(of: onboardingDone) { _, done in ContrailTipState.onboarded = done }
    }

    // The body is split into small typed pieces: as one long modifier chain it was too much for the type checker.
    @ViewBuilder private var layout: some View {
        if sizeClass == .regular {
            splitLayout
        } else {
            tabLayout
        }
    }

    private var withFeedback: some View {
        layout
            .sensoryFeedback(trigger: model.myFlights.count, Self.feedback(.success))
            .sensoryFeedback(trigger: alertCount, Self.feedback(.warning))
    }

    /// Plays `feedback` only when the watched count goes up.
    private static func feedback(_ feedback: SensoryFeedback) -> (Int, Int) -> SensoryFeedback? {
        { old, new in new > old ? feedback : nil }
    }

    private var selectedFlight: Binding<Flight?> {
        Binding(get: { model.selectedFlightID.flatMap { model.flight($0) } }, set: { model.selectedFlightID = $0?.id })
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

    /// iPad and other regular widths: a sidebar of sections with the selected one in the detail column.
    private var splitLayout: some View {
        NavigationSplitView {
            List(selection: $section) {
                ForEach(AppSection.allCases) { s in
                    NavigationLink(value: s) { Label(s.title, systemImage: s.symbol) }
                }
            }
            .navigationTitle("Contrail")
            .listStyle(.sidebar)
        } detail: {
            NavigationStack { detail(for: section ?? .flights) }
                .id(section ?? .flights)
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
                    .buttonStyle(.borderedProminent).controlSize(.large)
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

    var body: some View {
        NavigationStack {
            List {
                if found.candidates.isEmpty {
                    Text("No flights found in \(found.fileName).").foregroundStyle(Theme.muted)
                } else {
                    Section {
                        CandidateList(candidates: found.candidates)
                    } header: {
                        Text("Found \(found.candidates.count) in \(found.fileName)").accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .navigationTitle("Add from file")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
