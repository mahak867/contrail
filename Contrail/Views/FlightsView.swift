import SwiftUI

struct FlightsView: View {
    @EnvironmentObject var model: AppModel
    @State private var showAdd = false
    @Namespace private var zoomNS

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            list(now: ctx.date)
        }
        .navigationTitle("Flights")
        .navigationDestination(for: UUID.self) { id in
            FlightDetailView(flightID: id).zoomDestination(id: id, namespace: zoomNS)
        }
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
        .sensoryFeedback(trigger: showAdd) { _, opened in
            opened ? SensoryFeedback.impact(weight: .light) : nil
        }
    }

    private func list(now: Date) -> some View {
        let active = model.active(now: now)
        let featured = SharedStore.featuredFlight(in: model.flights, now: now)
        return List {
            if model.provider.isDemo { demoSection }
            if let err = model.lastError {
                Section { Label(err, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn) }
            }
            if let featured {
                Section {
                    NavigationLink(value: featured.id) {
                        NextUpCard(flight: featured)
                    }
                    .zoomSource(id: featured.id, namespace: zoomNS)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            if active.isEmpty {
                Section { emptyState }
            } else {
                Section("Upcoming and in progress") {
                    ForEach(active) { f in
                        NavigationLink(value: f.id) {
                            FlightRow(flight: f, now: now, connection: model.connection(after: f))
                        }
                        .zoomSource(id: f.id, namespace: zoomNS, isEnabled: f.id != featured?.id)
                        .edgeFade()
                        .transition(.push(from: .bottom).combined(with: .opacity))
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
        .contrailAnimation(Theme.Motion.smooth, value: active.map(\.id))
    }

    private var demoSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                DemoBadge()
                Text("You're seeing demo data. Add a free flight-data key in Settings to track real flights.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            EmptyStateView(symbol: "airplane.departure", title: "No upcoming flights",
                           message: "Add one by flight number, route, boarding pass, or by pasting a confirmation email.")
            Button("Add a flight") { showAdd = true }.buttonStyle(.borderedProminent)
        }
        .padding(.vertical, 24)
    }
}

// MARK: - Next up hero

/// The featured flight as a large card with a live countdown to the next milestone.
struct NextUpCard: View {
    var flight: Flight

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            CardBody(flight: flight, now: ctx.date)
        }
    }

    struct Milestone {
        var label: String
        var date: Date
    }

    static func nextMilestone(_ f: Flight, now: Date) -> Milestone? {
        let ph = FlightClock.phase(f, at: now)
        switch ph {
        case .scheduled, .checkIn, .boarding, .gateClosed, .unknown:
            let boardingAt = FlightClock.boardingStart(f)
            if boardingAt > now && ph != .boarding && ph != .gateClosed { return Milestone(label: "Boarding in", date: boardingAt) }
            if f.departure.best > now { return Milestone(label: "Departs in", date: f.departure.best) }
            return nil
        case .taxiOut:
            let t = FlightClock.takeoff(f)
            return t > now ? Milestone(label: "Takeoff in", date: t) : nil
        case .enRoute:
            let l = FlightClock.landing(f)
            return l > now ? Milestone(label: "Lands in", date: l) : nil
        case .landed:
            return f.arrival.best > now ? Milestone(label: "At the gate in", date: f.arrival.best) : nil
        case .arrived, .cancelled, .diverted:
            return nil
        }
    }

    /// "0:42:10", or "2d 05h" when more than a day away.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h >= 24 { return "\(h / 24)d \(String(format: "%02d", h % 24))h" }
        return "\(h):\(String(format: "%02d", m)):\(String(format: "%02d", s))"
    }

    struct CardBody: View {
        var flight: Flight
        var now: Date

        var body: some View {
            let f = flight
            let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
            let ph = FlightClock.phase(f, at: now)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("NEXT UP").font(.caption.weight(.semibold)).kerning(0.8).foregroundStyle(Theme.muted)
                    Text(f.number).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                    StatusPill(flight: f, now: now)
                }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.departure.airport.code).font(.system(size: 36, weight: .bold, design: .rounded))
                        Text(Fmt.time(f.departure.best, tz: dTZ)).font(.subheadline.monospacedDigit())
                            .contrailNumeric(value: Fmt.time(f.departure.best, tz: dTZ))
                    }
                    Spacer()
                    Image(systemName: "airplane").foregroundStyle(Theme.route)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(f.arrival.airport.code).font(.system(size: 36, weight: .bold, design: .rounded))
                        Text(Fmt.time(f.arrival.best, tz: aTZ)).font(.subheadline.monospacedDigit())
                            .contrailNumeric(value: Fmt.time(f.arrival.best, tz: aTZ))
                    }
                }
                countdown(f, ph)
                RouteProgressBar(flight: f, now: now)
                HStack {
                    if let g = f.departure.gate, !ph.hasDeparted {
                        Label {
                            BoardText(text: "Gate \(g)", changedAt: f.lastGateChange, now: now)
                        } icon: {
                            Image(systemName: "door.right.hand.open").font(.caption).foregroundStyle(Theme.route)
                        }
                    }
                    Spacer()
                    Text(f.statusLine(now: now)).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary(f))
        }

        @ViewBuilder
        private func countdown(_ f: Flight, _ ph: FlightPhase) -> some View {
            if let m = NextUpCard.nextMilestone(f, now: now) {
                let text = NextUpCard.clock(m.date.timeIntervalSince(now))
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.label).font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    Text(text)
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.color(for: ph, delay: f.departure.delayMinutes))
                        .contrailNumeric(value: text, countsDown: true)
                }
            } else {
                Text(f.statusLine(now: now)).font(.title3.weight(.bold))
            }
        }

        private func accessibilitySummary(_ f: Flight) -> String {
            var s = "Next up: \(f.number), \(f.departure.airport.code) to \(f.arrival.airport.code). \(f.statusLine(now: now))"
            if let g = f.departure.gate, !FlightClock.phase(f, at: now).hasDeparted { s += ", gate \(g)" }
            return s
        }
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
                        .contrailNumeric(value: Fmt.time(f.departure.best, tz: dTZ))
                        .changedHighlight(since: f.lastTimeChange, now: now)
                }
                Spacer()
                Image(systemName: "airplane").foregroundStyle(Theme.route)
                Spacer()
                VStack(alignment: .trailing) {
                    Text(f.arrival.airport.code).font(.system(.title, design: .rounded).weight(.bold))
                    HStack(spacing: 2) {
                        Text(Fmt.time(f.arrival.best, tz: aTZ)).font(.subheadline.monospacedDigit())
                            .contrailNumeric(value: Fmt.time(f.arrival.best, tz: aTZ))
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
                if let g = f.departure.gate, !ph.hasDeparted {
                    BoardText(text: "Gate \(g)", changedAt: f.lastGateChange, now: now, font: .footnote.weight(.semibold))
                }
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
