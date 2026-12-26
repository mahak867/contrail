import SwiftUI
import AppKit

// MARK: - Palette (the iPhone app's Theme is in the app target, which the Mac doesn't build)

enum MacTheme {
    static let route = Color("AccentColor")
    static let sky = route
    static let ok = Color(red: 0.24, green: 0.81, blue: 0.56)
    static let warn = Color(red: 1.0, green: 0.71, blue: 0.28)
    static let bad = Color(red: 1.0, green: 0.42, blue: 0.42)

    static func color(_ ph: FlightPhase, delay: Int) -> Color {
        switch ph {
        case .cancelled, .diverted: return bad
        case .enRoute, .taxiOut, .landed: return sky
        case .boarding, .gateClosed: return route
        case .arrived: return .secondary
        default: return delay >= 15 ? warn : ok
        }
    }
}

// MARK: - Menu bar panel

struct MenuBarPanel: View {
    @EnvironmentObject private var store: MacStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let f = store.featured {
                Button { open(f.id) } label: { NextFlightCard(flight: f, now: store.now) }
                    .buttonStyle(.plain)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No upcoming flights").font(.headline)
                    Group {
                        if store.isSyncConfigured {
                            Text("Flights you add on your iPhone show up here after it syncs.")
                        } else {
                            Text("Connect your sync server in Settings to see your iPhone's flights, or look up a flight in the Keepsky window.")
                        }
                    }
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            let others = Array(store.upcoming.filter { $0.id != store.featured?.id }.prefix(6))
            if !others.isEmpty {
                Text("Coming up").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                VStack(spacing: 2) {
                    ForEach(others) { f in
                        Button { open(f.id) } label: { FlightRow(flight: f, now: store.now) }
                            .buttonStyle(.plain)
                    }
                }
            }
            Divider()
            HStack(spacing: 10) {
                SyncStatusText()
                Spacer(minLength: 6)
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh now").accessibilityLabel("Refresh now").disabled(store.isRefreshing)
                Button("Open Keepsky") { open(nil) }
                SettingsLink { Image(systemName: "gearshape") }.help("Settings").accessibilityLabel("Settings")
                Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "power") }
                    .help("Quit Keepsky").accessibilityLabel("Quit Keepsky")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 360)
    }

    private func open(_ id: UUID?) {
        if let id { store.selectedID = id }
        openWindow(id: MacWindowID.main)
        NSApplication.shared.activate()
    }
}

struct SyncStatusText: View {
    @EnvironmentObject private var store: MacStore

    var body: some View {
        Group {
            if store.isRefreshing {
                Text("Syncing…")
            } else if let e = store.lastError {
                Text(verbatim: e).foregroundStyle(MacTheme.bad)
            } else if let d = store.lastSync {
                Text("Last synced \(Fmt.ago(d, now: store.now))")
            } else if !store.isSyncConfigured {
                Text("Not connected to a sync server")
            } else {
                Text("Not updated yet")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(2)
    }
}

/// The featured flight: route, status with countdown, gate, delay and progress.
struct NextFlightCard: View {
    let flight: Flight
    let now: Date

    var body: some View {
        let ph = FlightClock.phase(flight, at: now)
        let delay = flight.departure.delayMinutes
        let tint = MacTheme.color(ph, delay: delay)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: flight.number).font(.title3.weight(.bold))
                Text(verbatim: flight.friendName ?? flight.airlineName).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(verbatim: ph.label).font(.caption.weight(.semibold)).foregroundStyle(tint)
            }
            HStack(alignment: .top) {
                EndpointColumn(endpoint: flight.departure, alignment: .leading)
                Spacer()
                Image(systemName: "airplane").foregroundStyle(tint).padding(.top, 6)
                Spacer()
                EndpointColumn(endpoint: flight.arrival, alignment: .trailing)
            }
            ProgressView(value: ph.hasDeparted ? FlightClock.airProgress(flight, at: now) : 0).tint(tint)
            Text(verbatim: flight.statusLine(now: now)).font(.callout.weight(.medium))
            HStack(spacing: 12) {
                if let g = flight.departure.gate, !g.isEmpty {
                    Label { Text("Gate \(g)") } icon: { Image(systemName: "door.left.hand.open") }
                        .foregroundStyle(MacTheme.route)
                } else if !ph.hasDeparted {
                    Text("Gate not published yet").foregroundStyle(.secondary)
                }
                if let t = flight.departure.terminal, !t.isEmpty {
                    Text("Terminal \(t)").foregroundStyle(.secondary)
                }
                Spacer()
                if abs(delay) >= 5 {
                    Text(verbatim: Fmt.delay(delay)).foregroundStyle(delay >= 15 ? MacTheme.warn : MacTheme.ok)
                }
            }
            .font(.caption.weight(.medium))
        }
        .padding(12)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct EndpointColumn: View {
    let endpoint: FlightEndpoint
    let alignment: HorizontalAlignment

    var body: some View {
        let tz = endpoint.airport.timeZone
        VStack(alignment: alignment, spacing: 2) {
            Text(verbatim: endpoint.airport.code).font(.title2.weight(.bold)).monospaced()
            Text(verbatim: endpoint.airport.city).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 4) {
                if abs(endpoint.delayMinutes) >= 5 {
                    Text(verbatim: Fmt.time(endpoint.scheduled, tz: tz)).strikethrough().foregroundStyle(.secondary)
                }
                Text(verbatim: Fmt.time(endpoint.best, tz: tz)).fontWeight(.semibold)
            }
            .font(.caption)
        }
    }
}

struct FlightRow: View {
    let flight: Flight
    let now: Date

    var body: some View {
        let ph = FlightClock.phase(flight, at: now)
        let tz = flight.departure.airport.timeZone
        let delay = flight.departure.delayMinutes
        HStack(spacing: 8) {
            Circle().fill(MacTheme.color(ph, delay: delay)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(flight.departure.airport.code) → \(flight.arrival.airport.code)").fontWeight(.semibold)
                Text(verbatim: "\(flight.number) · \(Fmt.day(flight.departure.best, tz: tz)) \(Fmt.time(flight.departure.best, tz: tz))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let friend = flight.friendName {
                Text(verbatim: friend).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if !ph.hasDeparted, !ph.isFinished, let g = flight.departure.gate, !g.isEmpty {
                Text("Gate \(g)").font(.caption.weight(.medium)).foregroundStyle(MacTheme.route)
            } else {
                Text(verbatim: ph.label).font(.caption).foregroundStyle(MacTheme.color(ph, delay: delay))
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }
}

// MARK: - Main window

struct MainWindowView: View {
    @EnvironmentObject private var store: MacStore
    @State private var showLookup = false

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selectedID) {
                Section("Upcoming") {
                    ForEach(store.upcoming) { f in row(f) }
                }
                let past = Array(store.past.prefix(30))
                if !past.isEmpty {
                    Section("Earlier") {
                        ForEach(past) { f in row(f) }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300)
            .overlay {
                if store.flights.isEmpty {
                    ContentUnavailableView {
                        Label("No flights yet", systemImage: "airplane")
                    } description: {
                        Text("Connect your sync server in Settings, or look up a flight by number.")
                    }
                }
            }
        } detail: {
            if let f = store.selected {
                MacFlightDetail(flight: f, now: store.now, isLocal: store.isLocal(f.id))
            } else {
                ContentUnavailableView("Pick a flight", systemImage: "airplane.circle")
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button { showLookup = true } label: { Label("Look up a flight", systemImage: "magnifyingglass") }
                Button { Task { await store.refresh() } } label: { Label("Refresh now", systemImage: "arrow.clockwise") }
                    .disabled(store.isRefreshing)
            }
        }
        .sheet(isPresented: $showLookup) {
            LookupSheet().environmentObject(store)
        }
        .onOpenURL { store.open($0) }
    }

    private func row(_ f: Flight) -> some View {
        FlightRow(flight: f, now: store.now)
            .tag(f.id)
            .contextMenu {
                if store.isLocal(f.id) {
                    Button("Remove from this Mac", role: .destructive) { store.removeLocal(f.id) }
                }
            }
    }
}

struct MacFlightDetail: View {
    let flight: Flight
    let now: Date
    let isLocal: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                CabinWindow(flight: flight, now: now, count: 3)
                    .frame(height: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .modifier(WindowArrival(id: flight.id))
                NextFlightCard(flight: flight, now: now)
                KeepsakePassCard(flight: flight, now: now, surface: Color(nsColor: .controlBackgroundColor))
                HStack(alignment: .top, spacing: 24) {
                    endpointDetails(String(localized: "Departure"), flight.departure)
                    endpointDetails(String(localized: "Arrival"), flight.arrival)
                }
                if let a = flight.aircraft, a.model != nil || a.registration != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Aircraft").font(.headline)
                        Text(verbatim: [a.model, a.registration].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                        if let file = PlaneModel.file(for: a.typeCode) {
                            PlaneStage(file: file, name: a.model ?? String(localized: "the aircraft"), tail: PlaneModel.tail(flight.airlineIATA))
                                .frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).padding(.top, 6)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let m = flight.minutesSinceUpdate(now: now) {
                        let when = now.addingTimeInterval(-Double(m) * 60)
                        Text("Updated \(Fmt.ago(when, now: now))")
                    } else {
                        Text("Not updated yet")
                    }
                    if isLocal { Text("Added on this Mac") } else { Text("From your sync server") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .navigationTitle(Text(verbatim: "\(flight.number) \(flight.departure.airport.code) → \(flight.arrival.airport.code)"))
    }

    private func endpointDetails(_ title: String, _ e: FlightEndpoint) -> some View {
        let tz = e.airport.timeZone
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.headline)
            Text(verbatim: e.airport.name).foregroundStyle(.secondary).lineLimit(2)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Scheduled").foregroundStyle(.secondary)
                    Text(verbatim: "\(Fmt.day(e.scheduled, tz: tz)) \(Fmt.time(e.scheduled, tz: tz)) \(Fmt.tzAbbrev(e.scheduled, tz: tz))")
                }
                if e.best != e.scheduled {
                    GridRow {
                        Text("Expected").foregroundStyle(.secondary)
                        Text(verbatim: "\(Fmt.time(e.best, tz: tz)) · \(Fmt.delay(e.delayMinutes))")
                    }
                }
                if let t = e.terminal, !t.isEmpty {
                    GridRow { Text("Terminal").foregroundStyle(.secondary); Text(verbatim: t) }
                }
                if let g = e.gate, !g.isEmpty {
                    GridRow { Text("Gate").foregroundStyle(.secondary); Text(verbatim: g).foregroundStyle(MacTheme.route) }
                }
                if let b = e.baggageBelt, !b.isEmpty {
                    GridRow { Text("Belt").foregroundStyle(.secondary); Text(verbatim: b) }
                }
            }
            .font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// On the Mac the row of windows is already there when another flight is picked, so opening one only fades it in.
struct WindowArrival: ViewModifier {
    var id: UUID
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.id(id).opacity(shown ? 1 : 0)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { shown = true } }
    }
}

// MARK: - Lookup

struct LookupSheet: View {
    @EnvironmentObject private var store: MacStore
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var day = Date()
    @State private var results: [Flight] = []
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Flight lookup").font(.title2.weight(.semibold))
            HStack {
                TextField("Flight number, like BA 117", text: $number)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                DatePicker("Date", selection: $day, displayedComponents: .date).labelsHidden()
                Button("Search", action: search)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || FlightNumber.parse(number) == nil)
            }
            if !store.hasProviderKey {
                Text("Add your free AeroDataBox key in Settings to look up flights on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if busy { ProgressView().controlSize(.small) }
            if let message { Text(verbatim: message).foregroundStyle(.secondary) }
            ForEach(results) { f in
                HStack {
                    FlightRow(flight: f, now: Date())
                    Button("Add") {
                        store.add(f)
                        dismiss()
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private func search() {
        guard !busy, FlightNumber.parse(number) != nil else { return }
        busy = true
        message = nil
        Task {
            do {
                results = try await store.lookup(number: number, day: day)
                if results.isEmpty { message = NetError.notFound.localizedDescription }
            } catch {
                results = []
                message = error.localizedDescription
            }
            busy = false
        }
    }
}

// MARK: - Settings

struct MacSettingsView: View {
    @EnvironmentObject private var store: MacStore
    @State private var server = ""
    @State private var syncKey = ""
    @State private var providerKey = ""
    @State private var syncMessage: String?

    var body: some View {
        Form {
            Section("Your server") {
                TextField("Server address", text: $server, prompt: Text(verbatim: "https://keepsky.example.workers.dev"))
                SecureField("Sync key", text: $syncKey, prompt: Text(verbatim: "CS1-…"))
                Text("Copy the sync key from Keepsky on your iPhone, in Settings › Sync and email import. This Mac only reads your flights; it never changes them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Connect") {
                        syncMessage = store.connect(server: server, syncKey: syncKey)
                        if syncMessage == nil { syncKey = "" }
                    }
                    .disabled(server.isEmpty || syncKey.isEmpty)
                    if store.isSyncConfigured {
                        Button("Stop syncing", role: .destructive) { store.disconnect() }
                    }
                }
                if let syncMessage { Text(verbatim: syncMessage).font(.caption).foregroundStyle(MacTheme.bad) }
                if store.isSyncConfigured { SyncStatusText() }
            }
            Section("Flight lookup") {
                SecureField("AeroDataBox API key", text: $providerKey)
                Link("Get a free key (RapidAPI › AeroDataBox)", destination: URL(string: "https://rapidapi.com/aedbx-aedbx/api/aerodatabox")!)
                HStack {
                    Button("Save") {
                        store.setProviderKey(providerKey)
                        providerKey = ""
                    }
                    .disabled(providerKey.isEmpty)
                    if store.hasProviderKey {
                        Button("Remove", role: .destructive) { store.setProviderKey("") }
                    }
                }
                Group {
                    if store.hasProviderKey {
                        Text("Your key is saved in the Keychain on this Mac.")
                    } else {
                        Text("Only needed to look up flights on this Mac. Synced flights work without it.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Section("Alerts") {
                Toggle("Gate changes, delays and boarding", isOn: $store.alertsOn)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear { server = store.serverAddress }
    }
}
