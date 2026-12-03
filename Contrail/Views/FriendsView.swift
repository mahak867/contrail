import SwiftUI

/// Friends without accounts: share a link, and whoever opens it tracks that flight with their own alerts.
/// Nothing goes through a Contrail server, because there isn't one.
struct FriendRoute: Hashable { var name: String }

struct FriendsView: View {
    @EnvironmentObject var model: AppModel
    @State private var pendingRemoval: String?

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
                Section {
                    Toggle("Show my flights here", isOn: $model.settings.showMyFlightsWithFriends)
                    if model.settings.showMyFlightsWithFriends {
                        let mine = model.active(now: now)
                        if mine.isEmpty { Text("No upcoming flights of yours.").font(.footnote).foregroundStyle(Theme.muted) }
                        ForEach(mine) { f in
                            NavigationLink(value: f.id) { FriendRow(flight: f, now: now, name: "You") }
                        }
                    }
                } header: { Text("You") }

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
                        EmptyStateView(symbol: "person.2.wave.2", title: "No friends' flights yet",
                                       message: "When someone shares a Contrail flight link with you, open it and the flight lands here, with alerts and a pickup plan.")
                            .padding(.vertical, 12)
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
                } header: { Text("People") } footer: {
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
                    ForEach(model.active(now: now)) { f in
                        ShareLink(item: f.shareText(now: now) + "\n\nTrack it in Contrail: " + model.shareURL(for: f, from: model.settings.displayName).absoluteString) {
                            HStack {
                                Text("\(f.number)  \(f.departure.airport.code) → \(f.arrival.airport.code)")
                                Spacer()
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                    }
                } header: { Text("Share your flights") } footer: {
                    Text("Links include the flight and times only, never your seat or booking code. People without the app still get a readable status in the message.")
                }
            }
        }
        .navigationTitle("Friends")
        .navigationDestination(for: UUID.self) { FlightDetailView(flightID: $0) }
        .navigationDestination(for: FriendRoute.self) { FriendDetailView(name: $0.name) }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .onAppear(perform: syncPeople)
        .onChange(of: model.friendFlights.count) { _, _ in syncPeople() }
        .confirmationDialog("Remove \(pendingRemoval ?? "this person")?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), titleVisibility: .visible) {
            Button("Remove and delete their flights", role: .destructive) {
                if let n = pendingRemoval { remove(n) }
                pendingRemoval = nil
            }
        } message: { Text("Their shared flights are deleted from this device too. They come back if they share them again.") }
    }

    private func personRow(_ p: FriendProfile) -> some View {
        let count = model.friendFlights.filter { $0.friendName == p.name }.count
        return HStack {
            NavigationLink(value: FriendRoute(name: p.name)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(.headline)
                    Text(count == 0 ? "No flights shared yet" : "\(count) flight\(count == 1 ? "" : "s") shared").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            AlertLevelMenu(level: levelBinding(p.name))
        }
    }
}

/// Menu to pick how much to hear about one person's flights.
struct AlertLevelMenu: View {
    @Binding var level: FriendProfile.AlertLevel

    var body: some View {
        Menu {
            Picker("Alerts", selection: $level) {
                ForEach(FriendProfile.AlertLevel.allCases) { Text($0.label).tag($0) }
            }
        } label: {
            Label(level.label, systemImage: level == .none ? "bell.slash" : "bell")
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(.selection, trigger: level)
        .accessibilityLabel("Alert level")
        .accessibilityValue(level.label)
    }
}

/// Top three airports as a podium: first in the middle and tallest.
struct RunwayPodium: View {
    var regulars: [RunwayRegular]
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Display order: 2nd, 1st, 3rd.
        let order = [1, 0, 2].filter { $0 < regulars.count }
        HStack(alignment: .bottom, spacing: 8) {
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
                    .frame(height: shown ? [78, 56, 40][rank] : 8)
                    .contrailAnimation(Theme.Motion.stagger(rank), value: shown)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Number \(rank + 1): \(r.airport.code), \(r.visits) visits, most by \(r.topVisitor)")
            }
        }
        .onAppear { shown = true }
    }
}

// MARK: - One person

struct FriendDetailView: View {
    @EnvironmentObject var model: AppModel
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
                Card(title: "Alerts", systemImage: "bell") {
                    HStack {
                        Text("For \(name)'s flights")
                        Spacer()
                        AlertLevelMenu(level: level)
                    }
                }

                Card(title: "Flights shared with you", systemImage: "airplane") {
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
        Card(title: "Shared air time", systemImage: "person.2") {
            if t.flights == 0 {
                Text("Once a flight \(name) shared with you has landed, you can compare it with your own here.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Color.clear.frame(height: 1)
                        Text(name).font(.caption.weight(.semibold)).foregroundStyle(Theme.sky).lineLimit(1)
                        Text("You").font(.caption.weight(.semibold)).foregroundStyle(Theme.route)
                    }
                    compareRow("Flights", "\(t.flights)", "\(m.flights)")
                    compareRow("Countries", "\(t.countries.count)", "\(m.countries.count)")
                    compareRow("Distance", Fmt.distance(t.km, miles: miles), Fmt.distance(m.km, miles: miles))
                    compareRow("Hours", Fmt.number(t.hours, digits: 1), Fmt.number(m.hours, digits: 1))
                }
                let both = t.countries.intersection(m.countries).sorted()
                if !both.isEmpty {
                    Text("You've both flown in \(both.count) \(both.count == 1 ? "country" : "countries"): \(both.joined(separator: ", "))").font(.footnote)
                }
            }
            Text("This only covers flights \(name) shared with you, so their real totals are probably higher. Yours counts all of your completed flights.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func compareRow(_ label: String, _ a: String, _ b: String) -> some View {
        GridRow {
            Text(label).font(.subheadline).foregroundStyle(Theme.muted).gridColumnAlignment(.leading)
            Text(a).font(.subheadline.weight(.semibold).monospacedDigit())
            Text(b).font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }

    @ViewBuilder
    private func connectionsCard(_ theirs: [Flight]) -> some View {
        let list = FriendInsights.connections(in: theirs, citizenship: model.settings.citizenship)
        if !list.isEmpty {
            Card(title: "Connections", systemImage: "arrow.triangle.swap") {
                ForEach(list) { c in
                    let plan = c.plan
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(plan.first.arrival.airport.code): \(plan.first.number) → \(plan.next.number)").font(.subheadline.weight(.semibold))
                            Text("\(Fmt.dayYear(plan.first.arrival.best, tz: plan.first.arrival.airport.timeZone))").font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Text(Fmt.duration(Double(plan.layoverMinutes) * 60)).font(.subheadline.monospacedDigit())
                        Text(plan.rating.rawValue).font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .foregroundStyle(Theme.rating(plan.rating))
                            .background(Theme.rating(plan.rating).opacity(0.15), in: Capsule())
                    }
                    .accessibilityElement(children: .combine)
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

    init(flight: Flight, now: Date, name: String? = nil) {
        self.flight = flight
        self.now = now
        self.name = name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(name ?? flight.friendName ?? "Friend", systemImage: name == nil ? "person.crop.circle.fill" : "person.crop.circle.badge.checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(name == nil ? Theme.sky : Theme.route)
                Spacer()
                StatusPill(flight: flight, now: now)
            }
            Text("\(flight.number)  \(flight.departure.airport.code) → \(flight.arrival.airport.code)").font(.headline)
            let ph = FlightClock.phase(flight, at: now)
            if ph.hasDeparted && !ph.isFinished { RouteProgressBar(flight: flight, now: now, compact: true) }
            Text("Lands \(Fmt.time(flight.arrival.best, tz: flight.arrival.airport.timeZone)) local · \(Fmt.relative(flight.arrival.best, now: now))")
                .font(.footnote).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var key = ""
    @State private var keySaved = false
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                Toggle("Use demo data", isOn: $model.settings.useDemoData)
                SecureField("AeroDataBox API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(keySaved ? "Saved" : "Save key") {
                    model.apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !key.isEmpty { model.settings.useDemoData = false }
                    keySaved = true
                    Task { await model.refreshAll(force: true) }
                }
                .disabled(key.isEmpty)
                Link("Get a free key (RapidAPI › AeroDataBox)", destination: URL(string: "https://rapidapi.com/aedbx-aedbx/api/aerodatabox")!)
                Toggle("Live positions from OpenSky (ADS-B)", isOn: $model.settings.useOpenSky)
                Toggle("FAA air traffic programs", isOn: $model.settings.useFAA)
                Toggle("Airport weather (METAR/TAF)", isOn: $model.settings.useWeather)
            } header: { Text("Flight data") } footer: {
                Text(model.apiKey?.isEmpty == false ? "A key is stored in your Keychain. Data now comes from \(model.provider.displayName)." : "Without a key, Contrail runs on simulated flights so you can try everything. The free AeroDataBox tier covers a few hundred lookups a month.")
            }

            Section("Alerts") {
                Toggle("Morning-of summary", isOn: $model.settings.alertMorningBrief)
                Toggle("Delays and delay forecasts", isOn: $model.settings.alertDelays)
                Toggle("Gate and terminal changes", isOn: $model.settings.alertGates)
                Toggle("Where's my plane (late inbound)", isOn: $model.settings.alertInbound)
                Toggle("Check-in opens", isOn: $model.settings.alertCheckIn)
                Toggle("Boarding", isOn: $model.settings.alertBoarding)
                Toggle("Gate departure, takeoff, landing, arrival", isOn: $model.settings.alertTakeoffLanding)
                Toggle("Baggage belt", isOn: $model.settings.alertBaggage)
                Toggle("Aircraft swaps", isOn: $model.settings.alertAircraftSwap)
                Toggle("Connection risk", isOn: $model.settings.alertConnections)
                Toggle("When to leave", isOn: $model.settings.alertWhenToLeave)
                Toggle("Friends' flights", isOn: $model.settings.alertFriends)
                Toggle("Start Live Activities automatically", isOn: $model.settings.autoLiveActivities)
            }

            Section {
                Toggle("Crew mode", isOn: $model.settings.crewMode)
            } footer: { Text("For pilots and cabin crew: turns off check-in and baggage alerts.") }

            Section("Trip planning") {
                NavigationLink("Airport routine") { RoutineEditorView() }
                Stepper("Domestic buffer: \(model.settings.bufferDomestic) min", value: $model.settings.bufferDomestic, in: 30...240, step: 15)
                Stepper("International buffer: \(model.settings.bufferInternational) min", value: $model.settings.bufferInternational, in: 45...300, step: 15)
                Toggle("Plan with public transport", isOn: $model.settings.leaveByTransit)
                TextField("Citizenship (country), for connection timing", text: $model.settings.citizenship)
            }

            Section("Appearance") {
                NavigationLink("App icon") { AppIconPicker() }
            }

            Section("Units") {
                Toggle("Miles instead of kilometres", isOn: $model.settings.usesMiles)
            }

            Section {
                Button("Restore sample flights") { confirmReset = true }
                    .confirmationDialog("Replace all flights with the samples?", isPresented: $confirmReset, titleVisibility: .visible) {
                        Button("Replace my flights", role: .destructive) { model.resetToSamples() }
                    } message: { Text("This deletes your flights on this device. Export them from Passport first if you want to keep them.") }
            } header: { Text("Data") } footer: {
                Text("No account. Flights live on this device (and your Apple Watch). Requests go only to the data services above. Airport data © OpenFlights contributors (ODbL).")
            }
        }
        .navigationTitle("Settings")
        .onAppear { key = model.apiKey ?? "" }
    }
}
