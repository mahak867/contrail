import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    /// Grows whenever a gate change or delay lands in any flight's change log.
    private var alertCount: Int {
        var n = 0
        for flight in model.flights {
            for event in flight.events where event.kind == .gateChange || event.kind == .delay { n += 1 }
        }
        return n
    }

    var body: some View {
        TabView {
            NavigationStack { FlightsView() }
                .tabItem { Label("Flights", systemImage: "airplane") }
            NavigationStack { AirportsView() }
                .tabItem { Label("Airports", systemImage: "building.columns") }
            NavigationStack { PassportView() }
                .tabItem { Label("Passport", systemImage: "globe.europe.africa") }
            NavigationStack { FriendsView() }
                .tabItem { Label("Friends", systemImage: "person.2") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .sensoryFeedback(trigger: model.myFlights.count) { old, new in
            new > old ? SensoryFeedback.success : nil
        }
        .sensoryFeedback(trigger: alertCount) { old, new in
            new > old ? SensoryFeedback.warning : nil
        }
        .sheet(item: Binding(get: { model.selectedFlightID.flatMap(model.flight) }, set: { model.selectedFlightID = $0?.id })) { f in
            NavigationStack { FlightDetailView(flightID: f.id) }
        }
        .sheet(item: $model.pendingFriendImport) { f in
            FriendImportSheet(flight: f)
        }
    }
}

struct FriendImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var flight: Flight

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 54)).foregroundStyle(Theme.route)
                Text("\(flight.friendName ?? "A friend") shared a flight").font(.title2.bold())
                Text("\(flight.number)  \(flight.departure.airport.code) → \(flight.arrival.airport.code)\n\(Fmt.day(flight.departure.scheduled, tz: flight.departure.airport.timeZone)), departs \(Fmt.time(flight.departure.scheduled, tz: flight.departure.airport.timeZone))")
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
