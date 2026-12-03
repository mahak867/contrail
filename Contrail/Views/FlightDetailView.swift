import SwiftUI

struct FlightDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var flightID: UUID
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var calendarMessage: String?
    @State private var liveOn = false

    var body: some View {
        if let f = model.flight(flightID) {
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                content(f, now: ctx.date)
            }
            .navigationTitle(f.number)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(f) }
            .refreshable { await model.refresh(id: f.id, force: true) }
            .sheet(isPresented: $editing) { EditFlightSheet(flight: f) }
            .sensoryFeedback(trigger: editing) { _, opened in
                opened ? SensoryFeedback.impact(weight: .light) : nil
            }
            .onAppear { liveOn = LiveActivities.isRunning(f) }
            .confirmationDialog("Delete \(f.number)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete flight", role: .destructive) { model.delete(f); dismiss() }
            } message: { Text("It will also leave your Passport stats.") }
            .alert("Calendar", isPresented: Binding(get: { calendarMessage != nil }, set: { if !$0 { calendarMessage = nil } })) {
                Button("OK") {}
            } message: { Text(calendarMessage ?? "") }
        } else {
            ContentUnavailableView("Flight removed", systemImage: "airplane.slash")
        }
    }

    @ToolbarContentBuilder
    func toolbar(_ f: Flight) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ShareLink(item: f.shareText() + "\n\nTrack it in Contrail: " + model.shareURL(for: f, from: model.settings.displayName).absoluteString) {
                    Label("Share flight", systemImage: "square.and.arrow.up")
                }
                Button {
                    if liveOn { Task { await LiveActivities.stop(f) } } else { LiveActivities.start(f) }
                    liveOn.toggle()
                } label: { Label(liveOn ? "End Live Activity" : "Start Live Activity", systemImage: "platter.filled.top.iphone") }
                Button {
                    Task {
                        do { try await CalendarSync.add(f); calendarMessage = "Added \(f.number) to your calendar." }
                        catch { calendarMessage = error.localizedDescription }
                    }
                } label: { Label("Add to Calendar", systemImage: "calendar.badge.plus") }
                Button { editing = true } label: { Label("Edit seat, notes and times", systemImage: "pencil") }
                Button { Task { await model.refresh(id: f.id, force: true) } } label: { Label("Refresh now", systemImage: "arrow.clockwise") }
                Divider()
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete flight", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Flight actions") }
        }
        if model.selectedFlightID != nil {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { model.selectedFlightID = nil } }
        }
    }

    @ViewBuilder
    func content(_ f: Flight, now: Date) -> some View {
        let ph = FlightClock.phase(f, at: now)
        ScrollView {
            VStack(spacing: 14) {
                HeaderCard(flight: f, now: now)
                FlightMapView(flight: f, now: now)
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                if ph == .enRoute || ph == .taxiOut { TelemetryCard(flight: f, now: now, miles: model.settings.usesMiles) }
                if let c = model.connection(before: f) { ConnectionCard(plan: c, now: now, incoming: true) }
                if !ph.hasDeparted, let fo = f.forecast { ForecastCard(flight: f, forecast: fo) }
                if !ph.isFinished { ArrivalForecastCard(flight: f) }
                if !ph.hasDeparted { InboundCard(flight: f, now: now) }
                if let c = model.connection(after: f) { ConnectionCard(plan: c, now: now, incoming: false) }
                MilestonesCard(flight: f, now: now, pulse: !(ph == .enRoute || ph == .taxiOut || ph == .boarding || ph == .gateClosed))
                GateCard(flight: f, history: model.histories[f.id] ?? [])
                if !ph.isFinished { ConditionsCard(flight: f) }
                if !ph.hasDeparted && !f.isFriend { LeaveCard(flight: f) }
                if f.isFriend && !ph.isFinished { PickupCard(flight: f) }
                AircraftCard(flight: f)
                HistoryCard(flight: f)
                ArrivalCard(flight: f)
                FootprintCard(flight: f, miles: model.settings.usesMiles)
                EventsCard(flight: f)
                if !f.isFriend { PersonalCard(flight: f) { editing = true } }
                Text(sourceLine(f)).font(.caption2).foregroundStyle(Theme.muted).multilineTextAlignment(.center).padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Theme.ground)
    }

    func sourceLine(_ f: Flight) -> String {
        var s = "Data: \(f.source == .demo ? "demo (simulated)" : (f.source == .live ? model.provider.displayName : "entered by you"))"
        if let p = f.position { s += " · Position: \(p.source)" }
        if let u = f.lastUpdated { s += " · Updated \(Fmt.relative(u))" }
        return s
    }
}

// MARK: - Header

struct HeaderCard: View {
    var flight: Flight
    var now: Date

    var body: some View {
        let f = flight
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        let ph = FlightClock.phase(f, at: now)
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.airlineName.isEmpty ? f.airlineIATA : f.airlineName).font(.subheadline).foregroundStyle(Theme.muted)
                    if let friend = f.friendName { Label("\(friend)'s flight", systemImage: "person.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.sky) }
                }
                Spacer()
                if f.source == .demo { DemoBadge() }
                StatusPill(flight: f, now: now)
            }
            HStack(alignment: .top) {
                EndpointColumn(endpoint: f.departure, tz: dTZ, label: "Departs", alignment: .leading, showDelay: true,
                               now: now, timeChangedAt: f.lastTimeChange, gateChangedAt: f.lastGateChange, terminalChangedAt: f.lastTerminalChange)
                Spacer(minLength: 8)
                VStack(spacing: 4) {
                    Image(systemName: "airplane").foregroundStyle(Theme.route)
                    Text(Fmt.duration(f.bestDuration)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                }.padding(.top, 14)
                Spacer(minLength: 8)
                EndpointColumn(endpoint: f.arrival, tz: aTZ, label: ph.hasDeparted ? "Arrives" : "Arrives", alignment: .trailing, showDelay: true,
                               dayOffset: Fmt.dayOffset(from: f.departure.best, aTZ: dTZ, to: f.arrival.best, bTZ: aTZ),
                               now: now, timeChangedAt: f.lastTimeChange)
            }
            RouteProgressBar(flight: f, now: now)
            Text(f.statusLine(now: now)).font(.headline)
                .contrailAnimation(Theme.Motion.snappy, value: f.statusLine(now: now))
            if ph == .cancelled {
                Text("This flight is cancelled. Check the airline app for rebooking options.").font(.footnote).foregroundStyle(Theme.bad)
            }
            if ph == .diverted, let d = f.divertedTo {
                Text("Diverted to \(d.name).").font(.footnote).foregroundStyle(Theme.bad)
            }
        }
    }
}

struct EndpointColumn: View {
    var endpoint: FlightEndpoint
    var tz: TimeZone
    var label: String
    var alignment: HorizontalAlignment
    var showDelay: Bool
    var dayOffset: String? = nil
    var now: Date = .now
    var timeChangedAt: Date? = nil
    var gateChangedAt: Date? = nil
    var terminalChangedAt: Date? = nil

    var body: some View {
        let e = endpoint
        VStack(alignment: alignment, spacing: 3) {
            Text(e.airport.code).font(.system(size: 40, weight: .bold, design: .rounded))
            Text(e.airport.city).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1)
            HStack(spacing: 3) {
                Text(Fmt.time(e.best, tz: tz)).font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(e.delayMinutes >= 15 ? Theme.warn : .primary)
                    .contrailNumeric(value: Fmt.time(e.best, tz: tz))
                    .changedHighlight(since: timeChangedAt, now: now)
                if let dayOffset { Text(dayOffset).font(.caption.weight(.bold)).foregroundStyle(Theme.muted) }
            }
            if showDelay && abs(e.delayMinutes) >= 5 {
                Text(Fmt.time(e.scheduled, tz: tz)).font(.caption.monospacedDigit()).strikethrough().foregroundStyle(Theme.muted)
            }
            Text("\(Fmt.tzAbbrev(e.best, tz: tz)) · \(Fmt.day(e.best, tz: tz))").font(.caption).foregroundStyle(Theme.muted)
            HStack(spacing: 6) {
                if let t = e.terminal { BoardText(text: "T\(t)", changedAt: terminalChangedAt, now: now) }
                if let g = e.gate { BoardText(text: "Gate \(g)", changedAt: gateChangedAt, now: now, color: Theme.route) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Telemetry

struct TelemetryCard: View {
    var flight: Flight
    var now: Date
    var miles: Bool

    var body: some View {
        let f = flight
        let t = FlightClock.estimatedTelemetry(f, at: now)
        let pos = FlightClock.position(f, at: now)
        let left = GeoMath.distanceKm(pos.coord, f.arrival.airport.coordinate)
        let daylight = SunMath.isDaylight(at: pos.coord, date: now)
        Card(title: pos.isLive ? "Live from ADS-B" : "Estimated position", systemImage: pos.isLive ? "dot.radiowaves.left.and.right" : "location") {
            HStack {
                KeyValue(key: "Altitude", value: t.altitudeFt > 0 ? "\(Fmt.number((t.altitudeFt / 100).rounded() * 100)) ft" : "—", mono: true)
                KeyValue(key: "Ground speed", value: t.speedKt > 0 ? "\(Int(t.speedKt)) kt · \(Int(t.speedKt * 1.852)) km/h" : "—", mono: true)
            }
            HStack {
                KeyValue(key: "Distance left", value: Fmt.distance(left, miles: miles), mono: true)
                KeyValue(key: "Landing", value: Fmt.relative(FlightClock.landing(f), now: now), mono: true)
            }
            HStack {
                KeyValue(key: "Outside", value: daylight ? "Daylight" : "Dark")
                KeyValue(key: "Time at destination", value: Fmt.time(now, tz: f.arrival.airport.timeZone), mono: true)
            }
            if let v = f.position?.verticalRateFpm, abs(v) > 300 {
                Label(v > 0 ? "Climbing \(Int(v)) ft/min" : "Descending \(Int(-v)) ft/min", systemImage: v > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.footnote).foregroundStyle(Theme.sky)
            }
        }
    }
}

// MARK: - Milestones

struct MilestonesCard: View {
    var flight: Flight
    var now: Date
    /// False while another looping effect (map ring, boarding pulse) is on screen.
    var pulse = true
    @State var lineIn = false

    struct Item: Identifiable { var id: String { title }; var title: String; var time: Date; var tz: TimeZone; var actual: Bool; var detail: String? }

    var items: [Item] {
        let f = flight
        let d = f.departure.airport.timeZone, a = f.arrival.airport.timeZone
        let intl = FlightClock.isInternational(f)
        var list: [Item] = [
            Item(title: "Check-in opens", time: FlightClock.checkInOpens(f), tz: d, actual: false, detail: f.departure.checkInDesk.map { "Desk \($0)" }),
            Item(title: "Bag drop closes", time: FlightClock.checkInCloses(f, international: intl), tz: d, actual: false, detail: nil),
            Item(title: "Boarding", time: FlightClock.boardingStart(f), tz: d, actual: false, detail: f.departure.gate.map { "Gate \($0)" }),
            Item(title: "Gate departure", time: f.departure.best, tz: d, actual: f.departure.actual != nil, detail: FlightClock.taxiOutMinutes(f).map { "\($0) min taxi" }),
            Item(title: "Takeoff", time: FlightClock.takeoff(f), tz: d, actual: f.departure.runway != nil, detail: f.departure.runwayName.map { "Runway \($0)" }),
            Item(title: "Landing", time: FlightClock.landing(f), tz: a, actual: f.arrival.runway != nil, detail: f.arrival.runwayName.map { "Runway \($0)" }),
            Item(title: "Gate arrival", time: f.arrival.best, tz: a, actual: f.arrival.actual != nil, detail: f.arrival.gate.map { "Gate \($0)" }),
        ]
        list.append(Item(title: "Bags on belt", time: FlightClock.bagsOnBelt(f), tz: a, actual: false, detail: f.arrival.baggageBelt.map { "Belt \($0)" }))
        return list
    }

    /// Fill of the connector below item `i`: full once the next item has passed, partial between the two.
    func fill(_ i: Int, in all: [Item]) -> Double {
        guard lineIn, i + 1 < all.count else { return 0 }
        let t0 = all[i].time, t1 = all[i + 1].time
        if now >= t1 { return 1 }
        if now <= t0 { return 0 }
        let span = t1.timeIntervalSince(t0)
        return span > 0 ? now.timeIntervalSince(t0) / span : 1
    }

    var body: some View {
        Card(title: "Flight day", systemImage: "list.bullet.clipboard") {
            let all = items
            let nextIndex = all.firstIndex { $0.time > now } ?? all.count
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(all.enumerated()), id: \.element.id) { i, it in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(spacing: 0) {
                            MilestoneDot(passed: i < nextIndex, current: i == nextIndex, pulse: pulse)
                            if i < all.count - 1 {
                                MilestoneConnector(fraction: fill(i, in: all))
                            }
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            HStack {
                                Text(it.title).font(.subheadline.weight(i == nextIndex ? .bold : .regular))
                                Spacer()
                                Text(Fmt.time(it.time, tz: it.tz)).font(.subheadline.monospacedDigit())
                                    .contrailNumeric(value: Fmt.time(it.time, tz: it.tz))
                                Text(it.actual ? "actual" : (it.time > now ? "est." : "")).font(.caption2).foregroundStyle(Theme.muted).frame(width: 36, alignment: .leading)
                            }
                            if let d = it.detail { Text(d).font(.caption).foregroundStyle(Theme.muted) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .onAppear { lineIn = true }
        }
    }
}

/// Dot for one milestone: a check that bounces once when it is passed, a halo while it is the current one.
struct MilestoneDot: View {
    var passed: Bool
    var current: Bool
    var pulse: Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        ZStack {
            if current {
                PulseRing(color: Theme.route, active: pulse && !reduceMotion, filled: true).frame(width: 16, height: 16)
            }
            Circle()
                .fill(passed ? Theme.route : (current ? Theme.card : Theme.line))
                .overlay(Circle().stroke(passed || current ? Theme.route : Theme.line, lineWidth: 2))
                .frame(width: 12, height: 12)
            Image(systemName: "checkmark")
                .font(.system(size: 7, weight: .heavy))
                .foregroundStyle(.white)
                .opacity(passed ? 1 : 0)
                .symbolEffect(.bounce, value: reduceMotion ? false : passed)
        }
        .frame(width: 16, height: 16)
        .contrailAnimation(Theme.Motion.snappy, value: passed)
    }
}

/// Line between two milestones that fills from the top down to "now".
struct MilestoneConnector: View {
    var fraction: Double

    var body: some View {
        let clamped = CGFloat(min(max(fraction, 0), 1))
        Rectangle().fill(Theme.line)
            .frame(width: 2, height: 28)
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.route).frame(width: 2, height: 28 * clamped)
            }
            .contrailAnimation(Theme.Motion.smooth, value: fraction)
    }
}
