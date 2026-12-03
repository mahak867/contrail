import SwiftUI

struct FlightsView: View {
    @EnvironmentObject var model: AppModel
    @State private var showAdd = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let active = model.active(now: now)
            List {
                if model.provider.isDemo {
                    Section {
                        HStack(alignment: .top, spacing: 12) {
                            DemoBadge()
                            Text("You're seeing demo data. Add a free flight-data key in Settings to track real flights.")
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                }
                if let err = model.lastError {
                    Section { Label(err, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn) }
                }
                if active.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "airplane.departure").font(.largeTitle).foregroundStyle(Theme.route)
                            Text("No upcoming flights").font(.headline)
                            Text("Add one by flight number, route, boarding pass, or by pasting a confirmation email.")
                                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
                            Button("Add a flight") { showAdd = true }.buttonStyle(.borderedProminent)
                        }.frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                } else {
                    Section("Upcoming and in progress") {
                        ForEach(active) { f in
                            NavigationLink(value: f.id) {
                                FlightRow(flight: f, now: now, connection: model.connection(after: f))
                            }
                            .swipeActions { Button("Delete", role: .destructive) { model.delete(f) } }
                        }
                    }
                }
                let past = model.past(now: now)
                if !past.isEmpty {
                    Section {
                        NavigationLink {
                            PastFlightsView()
                        } label: {
                            Label("\(past.count) past flights", systemImage: "clock.arrow.circlepath")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
        .navigationTitle("Flights")
        .navigationDestination(for: UUID.self) { FlightDetailView(flightID: $0) }
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showAdd = true } label: { Label("Add flight", systemImage: "plus") }
            }
            ToolbarItem(placement: .topBarLeading) {
                if model.isRefreshing { ProgressView() }
            }
        }
        .sheet(isPresented: $showAdd) { AddFlightView() }
    }
}

struct FlightRow: View {
    var flight: Flight
    var now: Date
    var connection: ConnectionPlan?

    var body: some View {
        let f = flight
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(f.number).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                if f.source == .demo { DemoBadge() }
                Spacer()
                StatusPill(flight: f, now: now)
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading) {
                    Text(f.departure.airport.code).font(.system(.title, design: .rounded).weight(.bold))
                    Text(Fmt.time(f.departure.best, tz: dTZ)).font(.subheadline.monospacedDigit())
                }
                Spacer()
                Image(systemName: "airplane").foregroundStyle(Theme.route)
                Spacer()
                VStack(alignment: .trailing) {
                    Text(f.arrival.airport.code).font(.system(.title, design: .rounded).weight(.bold))
                    HStack(spacing: 2) {
                        Text(Fmt.time(f.arrival.best, tz: aTZ)).font(.subheadline.monospacedDigit())
                        if let off = Fmt.dayOffset(from: f.departure.best, aTZ: dTZ, to: f.arrival.best, bTZ: aTZ) {
                            Text(off).font(.caption2.weight(.bold)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            let ph = FlightClock.phase(f, at: now)
            if ph.hasDeparted && !ph.isFinished { RouteProgressBar(flight: f, now: now, compact: true) }
            HStack(spacing: 8) {
                Text(f.statusLine(now: now)).font(.footnote).foregroundStyle(Theme.muted)
                Spacer()
                if let g = f.departure.gate, !ph.hasDeparted { Text("Gate \(g)").font(.footnote.weight(.semibold)) }
            }
            if let c = connection {
                Label("\(c.rating.rawValue) connection · \(Fmt.duration(Double(c.layoverMinutes) * 60)) at \(c.first.arrival.airport.code)", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.rating(c.rating))
            }
            if let fo = f.forecast, fo.expectedMinutes >= 15, !ph.hasDeparted, f.departure.delayMinutes < 15 {
                Label("Forecast: about \(fo.expectedMinutes) min late", systemImage: "wand.and.stars")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct PastFlightsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            ForEach(model.past()) { f in
                NavigationLink(value: f.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(f.departure.airport.code) → \(f.arrival.airport.code)").font(.headline)
                            Spacer()
                            Text(Fmt.dayYear(f.departure.scheduled, tz: f.departure.airport.timeZone)).font(.footnote).foregroundStyle(Theme.muted)
                        }
                        Text("\(f.number) · \(f.airlineName) · \(Fmt.distance(f.distanceKm, miles: model.settings.usesMiles))")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                .swipeActions { Button("Delete", role: .destructive) { model.delete(f) } }
            }
        }
        .navigationTitle("Past flights")
    }
}
