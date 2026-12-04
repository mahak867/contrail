import SwiftUI
import UIKit
import TipKit

struct FlightsView: View {
    @EnvironmentObject var model: AppModel
    @State private var showAdd = false
    @State private var showCalendar = false
    @State private var removed: Flight?
    @State private var refreshTick = 0
    @Namespace private var zoomNS

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            list(now: ctx.date)
        }
        .navigationTitle("Flights")
        .navigationDestination(for: UUID.self) { id in
            FlightDetailView(flightID: id).zoomDestination(id: id, namespace: zoomNS)
        }
        .refreshable {
            await model.refreshAll(force: true)
            refreshTick += 1
        }
        .sensoryFeedback(trigger: refreshTick) { _, _ in
            model.lastError == nil ? SensoryFeedback.success : SensoryFeedback.warning
        }
        .safeAreaInset(edge: .bottom) {
            if let r = removed {
                UndoSnackbar(message: String(localized: "\(r.number) removed · Undo")) {
                    model.add(r)
                    withAnimation(Theme.Motion.snappy) { removed = nil }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: removed?.id) {
            guard let r = removed else { return }
            AccessibilityNotification.Announcement(String(localized: "\(r.number) removed. Undo is available.")).post()
            // Longer when VoiceOver is on, since reaching the button takes time.
            let seconds: UInt64 = UIAccessibility.isVoiceOverRunning ? 10 : 5
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if !Task.isCancelled { withAnimation(Theme.Motion.snappy) { removed = nil } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showAdd = true } label: { Label("Add flight", systemImage: "plus") }
            }
            ToolbarItem(placement: .topBarLeading) {
                if model.isRefreshing { ProgressView().accessibilityLabel("Refreshing flights") }
            }
        }
        .sheet(isPresented: $showAdd) { AddFlightView() }
        .sheet(isPresented: $showCalendar) { CalendarImportSheet() }
        .sensoryFeedback(trigger: showAdd) { _, opened in
            opened ? SensoryFeedback.impact(weight: .light) : nil
        }
    }

    private func remove(_ f: Flight) {
        withAnimation(Theme.Motion.smooth) {
            removed = f
            model.delete(f)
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
                    .flightRowActions(featured) { remove($0) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            if active.isEmpty {
                Section { emptyState }
            } else {
                Section {
                    TipView(RowActionsTip())
                        .listRowBackground(Color.clear)
                }
                Section("Upcoming and in progress") {
                    ForEach(active) { f in
                        NavigationLink(value: f.id) {
                            FlightRow(flight: f, now: now, connection: model.connection(after: f))
                        }
                        .zoomSource(id: f.id, namespace: zoomNS, isEnabled: f.id != featured?.id)
                        .edgeFade()
                        .transition(.push(from: .bottom).combined(with: .opacity))
                        .swipeActions { Button("Delete", role: .destructive) { remove(f) } }
                        .flightRowActions(f) { remove($0) }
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
            Section {
                AlertsArmedLine()
            }
            .listRowBackground(Color.clear)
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
        ContentUnavailableView {
            Label {
                Text("No upcoming flights")
            } icon: {
                Image(systemName: "airplane.departure").foregroundStyle(Theme.route)
            }
        } description: {
            Text("Add one by flight number, route, boarding pass, or by pasting a confirmation email.")
        } actions: {
            VStack(spacing: 10) {
                Button { showAdd = true } label: { Text("Add your first flight").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Theme.route).controlSize(.large)
                Button {
                    if let id = SampleFlight.load(into: model) { model.selectedFlightID = id }
                } label: { Text("Try a sample flight").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).tint(Theme.route).controlSize(.large)
                Button { showCalendar = true } label: { Label("Import from Calendar", systemImage: "calendar") }
                    .buttonStyle(.borderless)
            }
            .frame(maxWidth: 360)
        }
        .listRowBackground(Color.clear)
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
        enum Kind { case boarding, departs, takeoff, lands, atGate }
        var kind: Kind
        var date: Date

        var label: String {
            switch kind {
            case .boarding: return String(localized: "Boarding in")
            case .departs: return String(localized: "Departs in")
            case .takeoff: return String(localized: "Takeoff in")
            case .lands: return String(localized: "Lands in")
            case .atGate: return String(localized: "At the gate in")
            }
        }

        /// VoiceOver phrase; `duration` is already spoken text such as "42 minutes".
        func spoken(_ duration: String) -> String {
            switch kind {
            case .boarding: return String(localized: "boarding in \(duration)")
            case .departs: return String(localized: "departs in \(duration)")
            case .takeoff: return String(localized: "takeoff in \(duration)")
            case .lands: return String(localized: "lands in \(duration)")
            case .atGate: return String(localized: "at the gate in \(duration)")
            }
        }
    }

    static func nextMilestone(_ f: Flight, now: Date) -> Milestone? {
        let ph = FlightClock.phase(f, at: now)
        switch ph {
        case .scheduled, .checkIn, .boarding, .gateClosed, .unknown:
            let boardingAt = FlightClock.boardingStart(f)
            if boardingAt > now && ph != .boarding && ph != .gateClosed { return Milestone(kind: .boarding, date: boardingAt) }
            if f.departure.best > now { return Milestone(kind: .departs, date: f.departure.best) }
            return nil
        case .taxiOut:
            let t = FlightClock.takeoff(f)
            return t > now ? Milestone(kind: .takeoff, date: t) : nil
        case .enRoute:
            let l = FlightClock.landing(f)
            return l > now ? Milestone(kind: .lands, date: l) : nil
        case .landed:
            return f.arrival.best > now ? Milestone(kind: .atGate, date: f.arrival.best) : nil
        case .arrived, .cancelled, .diverted:
            return nil
        }
    }

    /// "0:42:10", or "2d 05h" when more than a day away.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h >= 24 { return String(localized: "\(h / 24)d \(String(format: "%02d", h % 24))h", comment: "Countdown, days and zero-padded hours, e.g. 2d 05h") }
        return "\(h):\(String(format: "%02d", m)):\(String(format: "%02d", s))"
    }

    struct CardBody: View {
        var flight: Flight
        var now: Date
        @ScaledMetric(relativeTo: .largeTitle) var codeSize: CGFloat = 36
        @ScaledMetric(relativeTo: .largeTitle) var countdownSize: CGFloat = 40

        var body: some View {
            let f = flight
            let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
            let ph = FlightClock.phase(f, at: now)
            let offset = Fmt.dayOffset(from: f.departure.best, aTZ: dTZ, to: f.arrival.best, bTZ: aTZ)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("NEXT UP").font(.caption.weight(.semibold)).kerning(0.8).foregroundStyle(Theme.muted)
                    Text(f.number).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                    StatusPill(flight: f, now: now)
                }
                AdaptiveRoute {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.departure.airport.code).font(.system(size: codeSize, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Text(Fmt.timeWithZone(f.departure.best, tz: dTZ)).font(.subheadline.monospacedDigit())
                            .contrailNumeric(value: Fmt.time(f.departure.best, tz: dTZ))
                    }
                } mid: {
                    Image(systemName: "airplane").foregroundStyle(Theme.route).accessibilityHidden(true)
                } arr: {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(f.arrival.airport.code).font(.system(size: codeSize, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        HStack(spacing: 2) {
                            Text(Fmt.timeWithZone(f.arrival.best, tz: aTZ)).font(.subheadline.monospacedDigit())
                                .contrailNumeric(value: Fmt.time(f.arrival.best, tz: aTZ))
                            if let offset { DayOffsetBadge(offset: offset) }
                        }
                    }
                }
                countdown(f, ph)
                RouteProgressBar(flight: f, now: now)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        if !ph.hasDeparted, ph != .cancelled || f.departure.gate != nil {
                            GateBadge(gate: f.departure.gate, terminal: f.departure.terminal,
                                      changed: GateBadge.isRecent(f.lastGateChange, now: now))
                        }
                        Spacer(minLength: 8)
                        Text(f.statusLine(now: now)).font(.footnote).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.trailing)
                    }
                    if let r = f.rowFreshness(now: now), r.level != .fresh {
                        StaleLine(level: r.level, age: r.age)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "Next up: \(f.spokenSummary(now: now))"))
        }

        @ViewBuilder
        private func countdown(_ f: Flight, _ ph: FlightPhase) -> some View {
            if let m = NextUpCard.nextMilestone(f, now: now) {
                let text = NextUpCard.clock(m.date.timeIntervalSince(now))
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.label).font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    Text(text)
                        .font(.system(size: countdownSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .foregroundStyle(Theme.color(for: ph, delay: f.departure.delayMinutes))
                        .contrailNumeric(value: text, countsDown: true)
                }
            } else {
                Text(f.statusLine(now: now)).font(.title3.weight(.bold))
            }
        }
    }
}

/// "Updated 3 min ago", shown only when a flight's data is aging or stale.
struct StaleLine: View {
    var level: Freshness
    var age: TimeInterval

    var body: some View {
        Label("Updated \(Fmt.agoText(age))", systemImage: level == .stale ? "clock" : "circle.lefthalf.filled")
            .font(.caption.weight(.semibold))
            .foregroundStyle(level == .stale ? Theme.muted : Theme.warn)
            .accessibilityLabel(level == .stale
                ? String(localized: "Last updated \(Fmt.spokenDuration(age)) ago, may be out of date")
                : String(localized: "Last updated \(Fmt.spokenDuration(age)) ago"))
    }
}

struct FlightRow: View {
    var flight: Flight
    var now: Date
    var connection: ConnectionPlan?

    var body: some View {
        let f = flight
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        let ph = FlightClock.phase(f, at: now)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(f.number).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                if f.source == .demo { DemoBadge() }
                Spacer()
                StatusPill(flight: f, now: now)
            }
            AdaptiveRoute {
                VStack(alignment: .leading) {
                    Text(f.departure.airport.code).font(.system(.title, design: .rounded).weight(.bold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(Fmt.timeWithZone(f.departure.best, tz: dTZ)).font(.subheadline.monospacedDigit())
                        .contrailNumeric(value: Fmt.time(f.departure.best, tz: dTZ))
                        .changedHighlight(since: f.lastTimeChange, now: now)
                }
            } mid: {
                Image(systemName: "airplane").foregroundStyle(Theme.route).accessibilityHidden(true)
            } arr: {
                VStack(alignment: .trailing) {
                    Text(f.arrival.airport.code).font(.system(.title, design: .rounded).weight(.bold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    HStack(spacing: 2) {
                        Text(Fmt.timeWithZone(f.arrival.best, tz: aTZ)).font(.subheadline.monospacedDigit())
                            .contrailNumeric(value: Fmt.time(f.arrival.best, tz: aTZ))
                        if let off = Fmt.dayOffset(from: f.departure.best, aTZ: dTZ, to: f.arrival.best, bTZ: aTZ) {
                            DayOffsetBadge(offset: off)
                        }
                    }
                }
            }
            if ph.hasDeparted && !ph.isFinished { RouteProgressBar(flight: f, now: now, compact: true) }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(f.statusLine(now: now)).font(.footnote).foregroundStyle(Theme.muted)
                Spacer()
                if let g = f.departure.gate, !ph.hasDeparted {
                    GateBadge(gate: g, terminal: f.departure.terminal, size: .compact,
                              changed: GateBadge.isRecent(f.lastGateChange, now: now))
                }
            }
            if let r = f.rowFreshness(now: now), r.level != .fresh {
                StaleLine(level: r.level, age: r.age)
            }
            if let c = connection {
                Label("\(c.rating.connectionLabel) · \(Fmt.duration(Double(c.layoverMinutes) * 60)) at \(c.first.arrival.airport.code)", systemImage: c.rating == .risky ? "exclamationmark.triangle.fill" : "arrow.triangle.branch")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.rating(c.rating))
            }
            if let fo = f.forecast, fo.expectedMinutes >= 15, !ph.hasDeparted, f.departure.delayMinutes < 15 {
                Label("Forecast: about \(fo.expectedMinutes) min late", systemImage: "wand.and.stars")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(f.spokenSummary(now: now) + (connection.map { ", " + $0.rating.connectionLabel } ?? ""))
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
                    .accessibilityElement(children: .combine)
                }
                .swipeActions { Button("Delete", role: .destructive) { model.delete(f) } }
            }
        }
        .navigationTitle("Past flights")
    }
}
