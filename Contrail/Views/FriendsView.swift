import SwiftUI

/// Friends without accounts: share a link, and whoever opens it tracks that flight with their own alerts.
/// Nothing goes through a Contrail server, because there isn't one.
struct FriendsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let friends = model.friendFlights.filter { $0.arrival.best > now.addingTimeInterval(-6 * 3600) }.sorted { $0.departure.best < $1.departure.best }
            let today = friends.filter { Calendar.current.isDateInToday($0.departure.best) || Calendar.current.isDateInToday($0.arrival.best) || (FlightClock.phase($0, at: now).hasDeparted && !FlightClock.phase($0, at: now).isFinished) }
            List {
                if !today.isEmpty {
                    Section("Today") {
                        ForEach(today) { f in
                            NavigationLink(value: f.id) { FriendRow(flight: f, now: now) }
                                .swipeActions { Button("Remove", role: .destructive) { model.delete(f) } }
                        }
                    }
                }
                let later = friends.filter { f in !today.contains { $0.id == f.id } }
                Section(today.isEmpty ? "Friends' flights" : "Coming up") {
                    if friends.isEmpty {
                        EmptyStateView(symbol: "person.2.wave.2", title: "No friends' flights yet",
                                       message: "When someone shares a Contrail flight link with you, open it and the flight lands here, with alerts and a pickup plan.")
                            .padding(.vertical, 12)
                    }
                    ForEach(later) { f in
                        NavigationLink(value: f.id) { FriendRow(flight: f, now: now) }
                            .swipeActions { Button("Remove", role: .destructive) { model.delete(f) } }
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
    }
}

struct FriendRow: View {
    var flight: Flight
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(flight.friendName ?? "Friend", systemImage: "person.crop.circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.sky)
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
                Stepper("Domestic buffer: \(model.settings.bufferDomestic) min", value: $model.settings.bufferDomestic, in: 30...240, step: 15)
                Stepper("International buffer: \(model.settings.bufferInternational) min", value: $model.settings.bufferInternational, in: 45...300, step: 15)
                Toggle("Plan with public transport", isOn: $model.settings.leaveByTransit)
                TextField("Citizenship (country), for connection timing", text: $model.settings.citizenship)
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
