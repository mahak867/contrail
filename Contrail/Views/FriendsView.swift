import SwiftUI
import UserNotifications
import UIKit

/// Friends without accounts: share a link, and whoever opens it tracks that flight with their own alerts.
/// Nothing goes through a Contrail server, because there isn't one.
struct FriendRoute: Hashable { var name: String }

struct FriendsView: View {
    @EnvironmentObject var model: AppModel
    @State private var pendingRemoval: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.shell) private var shell

    /// Names on received flights, in first-seen order.
    private var flightNames: [String] {
        var seen = Set<String>(), out: [String] = []
        for n in model.friendFlights.compactMap(\.friendName) {
            let t = n.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, seen.insert(t).inserted { out.append(t) }
        }
        return out
    }

    /// People with received flights who aren't in the list yet are added, in the order they appeared.
    private func syncPeople() {
        let known = Set(model.settings.friends.map(\.name))
        for n in flightNames where !known.contains(n) { model.settings.friends.append(FriendProfile(name: n)) }
    }

    private func levelBinding(_ name: String) -> Binding<FriendProfile.AlertLevel> {
        Binding(
            get: { model.settings.friends.first { $0.name == name }?.alertLevel ?? .basics },
            set: { new in
                if let i = model.settings.friends.firstIndex(where: { $0.name == name }) { model.settings.friends[i].alertLevel = new }
            }
        )
    }

    /// Friends' upcoming and in-flight legs for the shell's backdrop map.
    private func pushToMap() {
        guard shell.isShell else { return }
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        shell.showOnMap(model.friendFlights.filter { $0.arrival.best > cutoff }.sorted { $0.departure.best < $1.departure.best })
    }

    private func remove(_ name: String) {
        for f in model.friendFlights where f.friendName == name { model.delete(f) }
        model.settings.friends.removeAll { $0.name == name }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let friends = model.friendFlights.filter { $0.arrival.best > now.addingTimeInterval(-6 * 3600) }.sorted { $0.departure.best < $1.departure.best }
            let today = friends.filter { Calendar.current.isDateInToday($0.departure.best) || Calendar.current.isDateInToday($0.arrival.best) || (FlightClock.phase($0, at: now).hasDeparted && !FlightClock.phase($0, at: now).isFinished) }
            let todayIDs = Set(today.map(\.id))
            let later = friends.filter { !todayIDs.contains($0.id) }
            let orderedNames = model.settings.friends.map(\.name) + flightNames.filter { n in !model.settings.friends.contains { $0.name == n } }
            let regulars = FriendInsights.regulars(mine: model.myFlights, friends: model.friendFlights)
            List {
                if shell.isShell {
                    Section {
                        SheetHeader(title: String(localized: "Friends"), onShare: nil, onProfile: shell.openSettings)
                            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                Section {
                    Toggle("Show my flights here", isOn: $model.settings.showMyFlightsWithFriends)
                    if model.settings.showMyFlightsWithFriends {
                        let mine = model.active(now: now)
                        if mine.isEmpty { Text("No upcoming flights of yours.").font(.footnote).foregroundStyle(Theme.muted) }
                        ForEach(mine) { f in
                            NavigationLink(value: f.id) { FriendRow(flight: f, now: now, name: String(localized: "You")) }
                        }
                    }
                } header: { Text("You").accessibilityAddTraits(.isHeader) }

                if !today.isEmpty {
                    Section("Today") {
                        ForEach(today) { f in
                            NavigationLink(value: f.id) { FriendRow(flight: f, now: now) }
                                .swipeActions { Button("Remove", role: .destructive) { model.delete(f) } }
                        }
                    }
                }

                ForEach(orderedNames, id: \.self) { name in
                    let theirs = later.filter { $0.friendName == name }
                    if !theirs.isEmpty {
                        Section(name) {
                            ForEach(theirs) { f in
                                NavigationLink(value: f.id) { FriendRow(flight: f, now: now) }
                                    .swipeActions { Button("Remove", role: .destructive) { model.delete(f) } }
                            }
                        }
                    }
                }

                if friends.isEmpty {
                    Section("Friends' flights") {
                        EmptyStateView(symbol: "person.2.wave.2", title: String(localized: "No friends' flights yet"),
                                       message: String(localized: "When someone shares a Contrail flight link with you, open it and the flight lands here, with alerts and a pickup plan."))
                            .padding(.vertical, 12)
                        ShareLink(item: String(localized: "I'm tracking my flights with Contrail. Send me yours and I'll follow along.")) {
                            Label("Invite a friend", systemImage: "person.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .listRowSeparator(.hidden)
                    }
                }

                Section {
                    if model.settings.friends.isEmpty {
                        Text("People who share a flight with you appear here automatically.").font(.footnote).foregroundStyle(Theme.muted)
                    }
                    ForEach(model.settings.friends) { p in
                        personRow(p)
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Remove", role: .destructive) {
                                    if model.friendFlights.contains(where: { $0.friendName == p.name }) { pendingRemoval = p.name } else { remove(p.name) }
                                }
                            }
                    }
                    .onMove { model.settings.friends.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    HStack {
                        Text("People")
                        if shell.isShell {
                            Spacer()
                            EditButton().textCase(nil)
                        }
                    }
                } footer: {
                    Text("Alert level sets how much you hear about each person's flights. Tap Edit to reorder; the order here is the order of the groups above.")
                }

                if !regulars.isEmpty {
                    Section {
                        RunwayPodium(regulars: regulars)
                            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    } header: { Text("Runway regulars") } footer: {
                        Text("Airports you and the flights shared with you pass through most, and who went there most.")
                    }
                }

                Section {
                    TextField("Your name on shared flights", text: $model.settings.displayName)
                        .textContentType(.name)
                        .submitLabel(.done)
                    ForEach(model.active(now: now)) { f in
                        ShareLink(item: f.shareText(now: now) + "\n\n" + String(localized: "Track it in Contrail: ") + model.shareURL(for: f, from: model.settings.displayName).absoluteString) {
                            HStack {
                                Text("\(f.number)  \(f.departure.airport.code) → \(f.arrival.airport.code)")
                                Spacer()
                                Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("Share flight \(f.number), \(f.departure.airport.code) to \(f.arrival.airport.code)")
                    }
                } header: { Text("Share your flights") } footer: {
                    Text("Links include the flight and times only, never your seat or booking code. People without the app still get a readable status in the message.")
                }
            }
        }
        .scrollContentBackground(shell.isShell ? .hidden : .automatic)
        .navigationTitle("Friends")
        .navigationDestination(for: UUID.self) { FlightDetailView(flightID: $0) }
        .navigationDestination(for: FriendRoute.self) { FriendDetailView(name: $0.name) }
        .toolbar { if !shell.isShell { ToolbarItem(placement: .topBarTrailing) { EditButton() } } }
        .onAppear { syncPeople(); pushToMap() }
        .onChange(of: model.friendFlights.count) { _, _ in syncPeople() }
        .onChange(of: model.friendFlights.map(\.id)) { _, _ in pushToMap() }
        .confirmationDialog("Remove \(pendingRemoval ?? "this person")?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), titleVisibility: .visible) {
            Button("Remove and delete their flights", role: .destructive) {
                if let n = pendingRemoval { remove(n) }
                pendingRemoval = nil
            }
        } message: { Text("Their shared flights are deleted from this device too. They come back if they share them again.") }
    }

    private func personRow(_ p: FriendProfile) -> some View {
        let count = model.friendFlights.filter { $0.friendName == p.name }.count
        let summary = count == 0 ? String(localized: "No flights shared yet") : String(localized: "\(count) flights shared")
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
        return layout {
            NavigationLink(value: FriendRoute(name: p.name)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(.headline)
                    Text(summary).font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .accessibilityLabel("\(p.name), \(summary)")
            AlertLevelMenu(level: levelBinding(p.name))
        }
    }
}

/// Menu to pick how much to hear about one person's flights.
struct AlertLevelMenu: View {
    @Binding var level: FriendProfile.AlertLevel

    /// Each level has its own symbol so the choice never depends on colour.
    static func symbol(_ l: FriendProfile.AlertLevel) -> String {
        switch l {
        case .none: return "bell.slash"
        case .justLanded: return "airplane.arrival"
        case .basics: return "bell"
        case .everything: return "bell.badge"
        }
    }

    static func explanation(_ l: FriendProfile.AlertLevel) -> String {
        switch l {
        case .none: return String(localized: "No alerts")
        case .justLanded: return String(localized: "Only when they land")
        case .basics: return String(localized: "Delays, cancellations, takeoff and landing")
        case .everything: return String(localized: "Every change, including gates")
        }
    }

    var body: some View {
        Menu {
            Picker("Alerts", selection: $level) {
                ForEach(FriendProfile.AlertLevel.allCases) { Label($0.label, systemImage: AlertLevelMenu.symbol($0)).tag($0) }
            }
        } label: {
            Label(level.label, systemImage: AlertLevelMenu.symbol(level))
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
        .sensoryFeedback(.selection, trigger: level)
        .accessibilityLabel("Alert level")
        .accessibilityValue("\(level.label). \(AlertLevelMenu.explanation(level))")
        .accessibilityHint("Opens a menu to choose how much you hear about their flights")
    }
}

/// Top three airports as a podium: first in the middle and tallest.
struct RunwayPodium: View {
    var regulars: [RunwayRegular]
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var barScale: CGFloat = 1.0

    private func spoken(_ rank: Int) -> String {
        let r = regulars[rank]
        return String(localized: "Number \(rank + 1): \(r.airport.code), \(r.airport.city), \(r.visits) visits, most by \(r.topVisitor), \(r.topVisitorCount) times")
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            // A podium can't hold large text; stack it as a ranked list.
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(regulars.prefix(3).enumerated()), id: \.offset) { rank, r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(rank + 1). \(r.airport.code)").font(.system(.title3, design: .rounded).weight(.bold))
                        Text(r.airport.city).font(.caption).foregroundStyle(Theme.muted)
                        Text("\(r.visits) visits").font(.caption.monospacedDigit())
                        Text("Most: \(r.topVisitor) (\(r.topVisitorCount))").font(.caption).foregroundStyle(Theme.sky)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken(rank))
                }
            }
        } else {
            podium
        }
    }

    private var podium: some View {
        // Display order: 2nd, 1st, 3rd.
        let order = [1, 0, 2].filter { $0 < regulars.count }
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(order, id: \.self) { rank in
                let r = regulars[rank]
                VStack(spacing: 4) {
                    Text(r.airport.code).font(.system(.title3, design: .rounded).weight(.bold))
                    Text(r.airport.city).font(.caption2).foregroundStyle(Theme.muted).lineLimit(1)
                    Text("\(r.visits) visits").font(.caption.monospacedDigit())
                    Text("Most: \(r.topVisitor) (\(r.topVisitorCount))").font(.caption2).foregroundStyle(Theme.sky).lineLimit(1).minimumScaleFactor(0.7)
                    ZStack(alignment: .top) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(rank == 0 ? Theme.route : Theme.route.opacity(rank == 1 ? 0.6 : 0.4))
                        Text("\(rank + 1)").font(.system(.title2, design: .rounded).weight(.heavy)).foregroundStyle(.white).padding(.top, 6)
                    }
                    .frame(height: shown ? [78, 56, 40][rank] * barScale : 8)
                    .accessibilityHidden(true)
                    .contrailAnimation(Theme.Motion.stagger(rank), value: shown)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken(rank))
            }
        }
        .onAppear { shown = true }
    }
}

// MARK: - One person

struct FriendDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    var name: String

    private var level: Binding<FriendProfile.AlertLevel> {
        Binding(
            get: { model.settings.friends.first { $0.name == name }?.alertLevel ?? .basics },
            set: { new in
                if let i = model.settings.friends.firstIndex(where: { $0.name == name }) { model.settings.friends[i].alertLevel = new }
            }
        )
    }

    var body: some View {
        let now = Date()
        let theirs = model.friendFlights.filter { $0.friendName == name }.sorted { $0.departure.best > $1.departure.best }
        let miles = model.settings.usesMiles
        ScrollView {
            VStack(spacing: 14) {
                Card(title: String(localized: "Alerts"), systemImage: "bell") {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
                    layout {
                        Text("For \(name)'s flights")
                        if !typeSize.isAccessibilitySize { Spacer() }
                        AlertLevelMenu(level: level)
                    }
                }

                Card(title: String(localized: "Flights shared with you"), systemImage: "airplane") {
                    if theirs.isEmpty { Text("Nothing shared yet.").font(.footnote).foregroundStyle(Theme.muted) }
                    ForEach(theirs) { f in
                        NavigationLink(value: f.id) { FriendRow(flight: f, now: now) }.foregroundStyle(.primary)
                    }
                }

                sharedAirTime(theirs, now: now, miles: miles)
                connectionsCard(theirs)
            }
            .padding(16)
        }
        .background(Theme.ground)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func sharedAirTime(_ theirs: [Flight], now: Date, miles: Bool) -> some View {
        let t = FriendInsights.totals(theirs, now: now)
        let m = FriendInsights.totals(model.myFlights, now: now)
        Card(title: String(localized: "Shared air time"), systemImage: "person.2") {
            if t.flights == 0 {
                Text("Once a flight \(name) shared with you has landed, you can compare it with your own here.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                let rows: [(String, String, String)] = [
                    (String(localized: "Flights"), "\(t.flights)", "\(m.flights)"),
                    (String(localized: "Countries"), "\(t.countries.count)", "\(m.countries.count)"),
                    (String(localized: "Distance"), Fmt.distance(t.km, miles: miles), Fmt.distance(m.km, miles: miles)),
                    (String(localized: "Hours"), Fmt.number(t.hours, digits: 1), Fmt.number(m.hours, digits: 1))
                ]
                if typeSize.isAccessibilitySize {
                    ForEach(rows, id: \.0) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.0).font(.subheadline).foregroundStyle(Theme.muted)
                            Text("\(name): \(row.1)").font(.subheadline.weight(.semibold).monospacedDigit())
                            Text("You: \(row.2)").font(.subheadline.weight(.semibold).monospacedDigit())
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(row.0): \(name) \(row.1), you \(row.2)")
                    }
                } else {
                    Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            Color.clear.frame(height: 1).accessibilityHidden(true)
                            Text(name).font(.caption.weight(.semibold)).foregroundStyle(Theme.sky).lineLimit(1).accessibilityHidden(true)
                            Text("You").font(.caption.weight(.semibold)).foregroundStyle(Theme.route).accessibilityHidden(true)
                        }
                        ForEach(rows, id: \.0) { compareRow($0.0, $0.1, $0.2) }
                    }
                }
                let both = t.countries.intersection(m.countries).sorted()
                if !both.isEmpty {
                    Text(String(localized: "You've both flown in \(both.count) countries: \(both.joined(separator: ", "))")).font(.footnote)
                }
            }
            Text("This only covers flights \(name) shared with you, so their real totals are probably higher. Yours counts all of your completed flights.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func compareRow(_ label: String, _ a: String, _ b: String) -> some View {
        GridRow {
            Text(label).font(.subheadline).foregroundStyle(Theme.muted).gridColumnAlignment(.leading)
            Text(a).font(.subheadline.weight(.semibold).monospacedDigit()).accessibilityLabel("\(label), \(name): \(a)")
            Text(b).font(.subheadline.weight(.semibold).monospacedDigit()).accessibilityLabel("\(label), you: \(b)")
        }
    }

    static func ratingSymbol(_ r: ConnectionPlan.Rating) -> String {
        switch r {
        case .relaxed: return "checkmark.circle"
        case .normal: return "clock"
        case .tight: return "exclamationmark.triangle"
        case .risky: return "exclamationmark.octagon"
        }
    }

    @ViewBuilder
    private func connectionsCard(_ theirs: [Flight]) -> some View {
        let list = FriendInsights.connections(in: theirs, citizenship: model.settings.citizenship)
        if !list.isEmpty {
            Card(title: String(localized: "Connections"), systemImage: "arrow.triangle.swap") {
                ForEach(list) { c in
                    let plan = c.plan
                    let stacked = typeSize.isAccessibilitySize
                    let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                    layout {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(plan.first.arrival.airport.code): \(plan.first.number) → \(plan.next.number)").font(.subheadline.weight(.semibold))
                            Text("\(Fmt.dayYear(plan.first.arrival.best, tz: plan.first.arrival.airport.timeZone))").font(.caption).foregroundStyle(Theme.muted)
                        }
                        if !stacked { Spacer() }
                        Text(Fmt.duration(Double(plan.layoverMinutes) * 60)).font(.subheadline.monospacedDigit())
                        // Rating is an icon plus a word, with colour as the third cue.
                        Label(plan.rating.label, systemImage: Self.ratingSymbol(plan.rating)).font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .foregroundStyle(Theme.rating(plan.rating))
                            .background(Theme.rating(plan.rating).opacity(0.15), in: Capsule())
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Connection at \(plan.first.arrival.airport.code), flight \(plan.first.number) to \(plan.next.number), \(Fmt.dayYear(plan.first.arrival.best, tz: plan.first.arrival.airport.timeZone))")
                    .accessibilityValue(String(localized: "\(Fmt.duration(Double(plan.layoverMinutes) * 60)) layover, rated \(plan.rating.label)"))
                }
            }
        }
    }
}

struct FriendRow: View {
    var flight: Flight
    var now: Date
    /// Shown instead of the friend's name, e.g. "You".
    var name: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var sentence: String {
        let ph = FlightClock.phase(flight, at: now)
        let d = ph.hasDeparted ? flight.arrival.delayMinutes : flight.departure.delayMinutes
        let status = d >= 5 ? "\(ph.label), \(Fmt.delay(d))" : ph.label
        let who = name ?? flight.friendName ?? String(localized: "Friend")
        return String(localized: "\(who), flight \(flight.number) from \(flight.departure.airport.code) to \(flight.arrival.airport.code). \(status). Lands \(Fmt.time(flight.arrival.best, tz: flight.arrival.airport.timeZone)) local, \(Fmt.relative(flight.arrival.best, now: now)).", comment: "VoiceOver sentence about a friend's flight")
    }

    init(flight: Flight, now: Date, name: String? = nil) {
        self.flight = flight
        self.now = now
        self.name = name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
            layout {
                Label(name ?? flight.friendName ?? String(localized: "Friend"), systemImage: name == nil ? "person.crop.circle.fill" : "person.crop.circle.badge.checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(name == nil ? Theme.sky : Theme.route)
                if !typeSize.isAccessibilitySize { Spacer() }
                StatusPill(flight: flight, now: now)
            }
            Text("\(flight.number)  \(flight.departure.airport.code) → \(flight.arrival.airport.code)").font(.headline)
            let ph = FlightClock.phase(flight, at: now)
            if ph.hasDeparted && !ph.isFinished { RouteProgressBar(flight: flight, now: now, compact: true) }
            Text("Lands \(Fmt.time(flight.arrival.best, tz: flight.arrival.airport.timeZone)) local · \(Fmt.relative(flight.arrival.best, now: now))")
                .font(.footnote).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sentence)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var key = ""
    @State private var keySaved = false
    @State private var confirmReset = false
    @State private var notificationsDenied = false
    @State private var testSent = false

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    private func refreshAuthorization() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        notificationsDenied = s.authorizationStatus == .denied
    }

    private func sendTestAlert() async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined { _ = await Notifier.requestAuthorization() }
        await refreshAuthorization()
        guard !notificationsDenied else { return }
        Notifier.postGeneral(String(localized: "Test alert from Contrail"), String(localized: "Alerts are working. This is what a delay or gate change looks like."), thread: "contrail-test")
        testSent = true
    }

    var body: some View {
        Form {
            if notificationsDenied {
                Section {
                    Label("Notifications are off", systemImage: "bell.slash.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.warn)
                    Text("Contrail can't warn you about delays, gate changes or when to leave until you allow notifications.")
                        .font(.footnote)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: { Label("Open Settings", systemImage: "gearshape") }
                    .buttonStyle(.borderedProminent)
                }
                .accessibilityElement(children: .contain)
            }

            Section {
                Toggle("Use demo data", isOn: $model.settings.useDemoData)
                SecureField("AeroDataBox API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done)
                Button(keySaved ? String(localized: "Saved") : String(localized: "Save key")) {
                    model.apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !key.isEmpty { model.settings.useDemoData = false }
                    keySaved = true
                    Task { await model.refreshAll(force: true) }
                }
                .disabled(key.isEmpty)
                .sensoryFeedback(.success, trigger: keySaved)
                Link("Get a free key (RapidAPI › AeroDataBox)", destination: URL(string: "https://rapidapi.com/aedbx-aedbx/api/aerodatabox")!)
                    .accessibilityHint("Opens the AeroDataBox page in your browser")
                Toggle("Live positions from OpenSky (ADS-B)", isOn: $model.settings.useOpenSky)
                Toggle("FAA air traffic programs", isOn: $model.settings.useFAA)
                Toggle("Airport weather (METAR/TAF)", isOn: $model.settings.useWeather)
            } header: { Text("Flight data").accessibilityAddTraits(.isHeader) } footer: {
                Text((model.apiKey?.isEmpty == false ? String(localized: "A key is stored in your Keychain. Data now comes from \(model.provider.displayName).") : String(localized: "Without a key, Contrail runs on simulated flights so you can try everything. The free AeroDataBox tier covers a few hundred lookups a month.")) + " " + String(localized: "OpenSky shows the live plane position when ADS-B is available. FAA programs flag ground stops and delays at US airports. Weather adds the airport forecast to each flight."))
            }

            Section {
                Toggle("Delays and delay forecasts", isOn: $model.settings.alertDelays)
                Toggle("Gate and terminal changes", isOn: $model.settings.alertGates)
                Toggle("Where's my plane (late inbound)", isOn: $model.settings.alertInbound)
                Toggle("Aircraft swaps", isOn: $model.settings.alertAircraftSwap)
                Toggle("Connection risk", isOn: $model.settings.alertConnections)
            } header: { Text("Alerts: changes to your flight").accessibilityAddTraits(.isHeader) } footer: {
                Text("Delays: tells you when your flight slips, and early when one looks likely. Gates: a new gate or terminal. Late inbound: the plane that will operate your flight is running behind. Aircraft swaps: a different plane is assigned. Connection risk: a delay puts a tight connection in danger.")
            }

            Section {
                Toggle("Morning-of summary", isOn: $model.settings.alertMorningBrief)
                Toggle("When to leave", isOn: $model.settings.alertWhenToLeave)
                Toggle("Check-in opens", isOn: $model.settings.alertCheckIn)
                Toggle("Boarding", isOn: $model.settings.alertBoarding)
                Toggle("Gate departure, takeoff, landing, arrival", isOn: $model.settings.alertTakeoffLanding)
                Toggle("Baggage belt", isOn: $model.settings.alertBaggage)
            } header: { Text("Alerts: your journey").accessibilityAddTraits(.isHeader) } footer: {
                Text("A short briefing on the day of your flight, a nudge when it's time to leave for the airport, then check-in, boarding, each milestone in the air, and which belt your bags arrive on.")
            }

            Section {
                Toggle("Friends' flights", isOn: $model.settings.alertFriends)
                Toggle("Start Live Activities automatically", isOn: $model.settings.autoLiveActivities)
            } header: { Text("Alerts: friends and live view").accessibilityAddTraits(.isHeader) } footer: {
                Text("Friends: alerts for flights people share with you, at the level you set for each person. Live Activities: a countdown on your Lock Screen and Dynamic Island that starts for your next flight.")
            }

            Section {
                Button {
                    Task { await sendTestAlert() }
                } label: { Label("Send test alert", systemImage: "bell.badge") }
                .sensoryFeedback(.success, trigger: testSent)
                if testSent && !notificationsDenied {
                    Text("Sent. It should appear in a moment.").font(.footnote).foregroundStyle(Theme.muted)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            } footer: { Text("Posts a notification right now so you can check that sound, banners and Focus filters let Contrail through.") }

            Section {
                Toggle("Crew mode", isOn: $model.settings.crewMode)
            } footer: { Text("For pilots and cabin crew: turns off check-in and baggage alerts.") }

            Section {
                NavigationLink("Airport routine") { RoutineEditorView() }
                Stepper("Domestic buffer: \(model.settings.bufferDomestic) min", value: $model.settings.bufferDomestic, in: 30...240, step: 15)
                Stepper("International buffer: \(model.settings.bufferInternational) min", value: $model.settings.bufferInternational, in: 45...300, step: 15)
                Toggle("Plan with public transport", isOn: $model.settings.leaveByTransit)
                TextField("Citizenship (country), for connection timing", text: $model.settings.citizenship)
                    .submitLabel(.done)
            } header: { Text("Trip planning").accessibilityAddTraits(.isHeader) } footer: {
                Text("Buffers are the extra minutes you want at the airport before boarding closes. Citizenship helps estimate passport control on connections.")
            }

            Section {
                NavigationLink("App icon") { AppIconPicker() }
            } header: { Text("Appearance").accessibilityAddTraits(.isHeader) }

            Section {
                Toggle("Miles instead of kilometres", isOn: $model.settings.usesMiles)
            } header: { Text("Units").accessibilityAddTraits(.isHeader) }

            Section {
                Button("Restore sample flights") { confirmReset = true }
                    .confirmationDialog("Replace all flights with the samples?", isPresented: $confirmReset, titleVisibility: .visible) {
                        Button("Replace my flights", role: .destructive) { model.resetToSamples() }
                    } message: { Text("This deletes your flights on this device. Export them from Passport first if you want to keep them.") }
            } header: { Text("Data").accessibilityAddTraits(.isHeader) } footer: {
                Text("No account. Flights live on this device (and your Apple Watch). Requests go only to the data services above.")
            }

            Section {
                LabeledContent("Version", value: versionText)
                    .accessibilityElement(children: .combine)
                Text("Flight schedules and status: AeroDataBox via RapidAPI. Live positions: the OpenSky Network. Air traffic programs: FAA National Airspace System Status. Weather: NOAA Aviation Weather Center (METAR and TAF).")
                    .font(.footnote)
                Text("Airport data © OpenFlights contributors, used under the Open Database License (ODbL). Maps by Apple.")
                    .font(.footnote)
            } header: { Text("About").accessibilityAddTraits(.isHeader) } footer: {
                Text("Contrail is independent and isn't affiliated with any airline or data provider. Estimates are a guide, so always follow your airline's own information.")
            }
        }
        .navigationTitle("Settings")
        .onAppear { key = model.apiKey ?? "" }
        .task { await refreshAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshAuthorization() } }
        }
    }
}
