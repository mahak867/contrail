import SwiftUI
import UIKit
import TipKit

private struct ItineraryShare: Identifiable {
    let id = UUID()
    let text: String
}

struct FlightsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.shell) private var shell
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAdd = false
    /// True once the list has had its first moment on screen; rows stagger in only before that.
    @State private var introDone = false
    /// Notification permission, read on appear and on return to the app, for the one-time alerts ask.
    @State private var alertStatus: FirstRun.AlertStatus?
    @State private var removed: Flight?
    @State private var refreshTick = 0
    @State private var itinerary: ItineraryShare?
    @ObservedObject private var tripStore = TripStore.shared
    @State private var renamingTrip: TripGrouping.Trip?
    @Namespace private var zoomNS
    @Environment(\.flightPicker) private var picker
    /// Typed filter from the iPad list's search field; empty everywhere else.
    var query: String

    init(query: String = "") {
        self.query = query
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            list(now: ctx.date)
        }
        .modifier(FlightsNavigation(enabled: !shell.isShell, namespace: zoomNS))
        .navigationTitle(shell.isShell ? "" : String(localized: "Flights"))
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
                    withAnimation(sheetMotion) { removed = nil }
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
            if !Task.isCancelled { withAnimation(sheetMotion) { removed = nil } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if !shell.isShell {
                    Button { showAdd = true } label: { Label("Add flight", systemImage: "plus") }
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                if !shell.isShell {
                    if model.isRefreshing {
                        RefreshPlane()
                    } else {
                        // Pull to refresh is awkward with a pointer, so the split view has a button too (and Command-R).
                        Button {
                            Task {
                                await model.refreshAll(force: true)
                                refreshTick += 1
                            }
                        } label: { Label("Refresh now", systemImage: "arrow.clockwise") }
                    }
                }
            }
        }
        .sheet(isPresented: $showAdd) { AddFlightView() }
        .tripRenameAlert($renamingTrip)
        .sheet(item: $itinerary) { item in
            ActivitySheet(items: [item.text]).presentationDetents([.medium, .large])
        }
        .sensoryFeedback(trigger: showAdd) { _, opened in
            opened ? SensoryFeedback.impact(weight: .light) : nil
        }
        .task { alertStatus = await AlertsPermission.status() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { alertStatus = await AlertsPermission.status() } }
        }
    }

    /// Banners and cards sliding in or out; the short fade under Reduce Motion.
    private var sheetMotion: Animation { Theme.Motion.resolve(Theme.Motion.sheet, reduceMotion: reduceMotion) }

    private func remove(_ f: Flight) {
        withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) {
            removed = f
            model.delete(f)
        }
    }

    /// One line per flight in local times, no seat or booking reference.
    private func itineraryText(_ flights: [Flight]) -> String {
        flights.map { f in
            let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
            let from = f.departure.airport.city.isEmpty ? f.departure.airport.code : f.departure.airport.city
            let to = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
            return "\(f.number) · \(from) → \(to) · \(Fmt.day(f.departure.best, tz: dTZ)) \(Fmt.time(f.departure.best, tz: dTZ))\u{2013}\(Fmt.time(f.arrival.best, tz: aTZ))"
        }.joined(separator: "\n")
    }

    /// The Next up card is only for a flight leaving within 12 hours, or already under way.
    private func showsNextUp(_ f: Flight, now: Date) -> Bool {
        let ph = FlightClock.phase(f, at: now)
        if ph.isFinished || ph == .arrived { return false }
        return ph.hasDeparted || f.departure.best.timeIntervalSince(now) <= 12 * 3600
    }

    private var rowInsets: EdgeInsets { EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16) }

    private func list(now: Date) -> some View {
        let upcoming = model.focusFilter.visibleOwnFlights(model.active(now: now), now: now)
        let filtering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let active = FlightFilter.apply(upcoming, query: query)
        let featured = SharedStore.featuredFlight(in: model.flights, now: now)
        let card = filtering ? nil : featured.flatMap { showsNextUp($0, now: now) ? $0 : nil }
        let plans = model.connections
        let trips = tripStore.trips(model.flights)
        let sections = TripGrouping.sections(visible: active, trips: trips)
        let inset: CGFloat = typeSize.isAccessibilitySize ? 0 : FlightRow.separatorInset
        let delayed = AccessibilityRotors.delayed(rowFlights(sections), now: now)
        return List {
            if shell.isShell {
                SheetHeader(title: String(localized: "My Flights"),
                            onShare: upcoming.isEmpty ? nil : ({ itinerary = ItineraryShare(text: itineraryText(upcoming)) } as () -> Void),
                            onProfile: { shell.openSettings() })
                    .overlay(alignment: .bottomLeading) {
                        if model.isRefreshing {
                            RefreshPlane()
                                .offset(y: 14)
                                .transition(.opacity)
                        }
                    }
                    .padding(.bottom, 8)
                    .listRowInsets(rowInsets)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            firstRunRows(now: now)
            if model.focusFilter.onlyToday {
                FocusTodayRow()
                    .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            if let err = model.lastError {
                RefreshProblemRow(message: err, refreshing: model.isRefreshing) {
                    Task {
                        await model.refreshAll(force: true)
                        refreshTick += 1
                    }
                }
                .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            if let card {
                FlightLink(id: card.id) {
                    NextUpCard(flight: card)
                }
                .accessibilityIdentifier("nextUp")
                .zoomSource(id: card.id, namespace: zoomNS)
                .staggeredAppear(0, active: !introDone)
                .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
                .flightRowActions(card) { remove($0) }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            if active.isEmpty && filtering {
                ContentUnavailableView.search(text: query)
                    .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
            } else if active.isEmpty {
                emptyState
                    .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
            } else {
                TipView(RowActionsTip())
                    .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
                ForEach(Array(sections.enumerated()), id: \.element.id) { si, section in
                    switch section {
                    case .single(let f):
                        flightRows(f, index: si + (card == nil ? 0 : 1), now: now, card: card, plans: plans, inset: inset, showConnection: true)
                    case .trip(let t, let legs):
                        let collapsed = tripStore.collapsed.contains(t.id)
                        TripHeaderRow(trip: t, actions: TripActions.make(t, in: trips), collapsed: collapsed, now: now,
                                      onToggle: {
                                          withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { tripStore.toggleCollapsed(t.id) }
                                      },
                                      onRename: { renamingTrip = t })
                            .staggeredAppear(si + (card == nil ? 0 : 1), active: !introDone)
                            .listRowInsets(rowInsets)
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(Theme.hairline)
                        if !collapsed {
                            ForEach(legs) { f in
                                flightRows(f, index: si + (card == nil ? 0 : 1), now: now, card: card, plans: plans, inset: inset,
                                           showConnection: f.id != legs.last?.id)
                            }
                        }
                    }
                }
            }
            let past = model.focusFilter.showsPastFlights ? model.past(now: now) : []
            if !past.isEmpty {
                NavigationLink {
                    PastFlightsView()
                } label: {
                    Label("\(past.count) past flights", systemImage: "clock.arrow.circlepath")
                        .frame(minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("flights.past")
                .listRowInsets(rowInsets)
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(Theme.hairline)
            }
            AlertsArmedLine()
                .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        // VoiceOver rotor: jump between the late, cancelled and diverted flights without swiping past the rest.
        .accessibilityRotor(Text("Delayed flights")) {
            ForEach(delayed) { f in
                AccessibilityRotorEntry(Text(f.spokenSummary(now: now)), id: f.id)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.sheet)
        .contrailAnimation(Theme.Motion.smooth, value: active.map(\.id))
        .contrailAnimation(Theme.Motion.sheet, value: card?.id)
        .task {
            guard !introDone else { return }
            try? await Task.sleep(nanoseconds: UInt64(MotionPlan.introWindow * 1_000_000_000))
            introDone = true
        }
        .onAppear { shell.showOnMap(upcoming) }
        .onChange(of: upcoming.map(\.id)) { _, _ in shell.showOnMap(upcoming) }
    }

    /// The flights that have a row on screen, in list order (legs of a folded trip have none).
    private func rowFlights(_ sections: [TripGrouping.Section]) -> [Flight] {
        sections.flatMap { s -> [Flight] in
            switch s {
            case .single(let f): return [f]
            case .trip(let t, let legs): return tripStore.collapsed.contains(t.id) ? [] : legs
            }
        }
    }

    /// One flight's row, and the connection check after it when it has one.
    @ViewBuilder
    private func flightRows(_ f: Flight, index: Int, now: Date, card: Flight?, plans: [ConnectionPlan], inset: CGFloat, showConnection: Bool) -> some View {
        FlightLink(id: f.id) {
            FlightRow(flight: f, now: now)
        }
        .accessibilityIdentifier("flight.\(f.number)")
        // The Delayed flights rotor scrolls to the row with this id.
        .id(f.id)
        .zoomSource(id: f.id, namespace: zoomNS, isEnabled: f.id != card?.id)
        .staggeredAppear(index, active: !introDone)
        .edgeFade()
        .transition(.push(from: .bottom).combined(with: .opacity))
        .swipeActions { Button("Delete", role: .destructive) { remove(f) } }
        .flightRowActions(f) { remove($0) }
        .listRowInsets(rowInsets)
        .listRowBackground(picker?.rowBackground(f.id) ?? Color.clear)
        .listRowSeparatorTint(Theme.hairline)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + inset }
        if showConnection, let c = plans.first(where: { $0.first.id == f.id }) {
            // There is no deep link to the connection card, so this opens the next leg.
            FlightLink(id: c.next.id) {
                ConnectionRow(plan: c)
            }
            .accessibilityIdentifier("connection.\(c.first.number)")
            .listRowInsets(rowInsets)
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(Theme.hairline)
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + inset }
        }
    }

    /// The demo-data note, the sample trip banner and the one-time alerts ask, each only when it applies.
    @ViewBuilder
    private func firstRunRows(now: Date) -> some View {
        // Simulated lookups matter once you have flights of your own; the sample trip says so itself.
        if model.provider.isDemo && model.myFlights.contains(where: { !model.isSample($0) }) { demoRow }
        if model.hasSampleTrip {
            SampleTripBanner()
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
        if let next = alertsAskFlight(now: now) {
            AlertsAskCard(flight: next) { alertStatus = $0 }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }

    /// The flight the alerts ask names (the next one you track), when the ask should show at all.
    private func alertsAskFlight(now: Date) -> Flight? {
        let tracked = model.upcomingTracked(now: now)
        guard FirstRun.offersAlerts(status: alertStatus, alreadyAsked: model.settings.alertsAskDone,
                                    upcomingTracked: tracked.count, screenshot: ScreenshotScenario.isActive) else { return nil }
        return tracked.min { $0.departure.best < $1.departure.best }
    }

    /// Says the times are simulated, and (on iPhone) opens Settings, where the key goes, in one tap.
    @ViewBuilder
    private var demoRow: some View {
        let row = HStack(alignment: .top, spacing: 12) {
            DemoBadge()
            Text("You're seeing demo data. Add a free flight-data key in Settings > Flight data to track real flights.")
                .font(.footnote).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if shell.isShell {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
        }
        if shell.isShell {
            Button { shell.openSettings() } label: { row.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Settings")
                .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
        } else {
            row
                .listRowInsets(rowInsets).listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }

    /// The demo trip is offered only to someone with nothing saved yet.
    private var offersDemoTrip: Bool { model.myFlights.isEmpty && !model.hasSampleTrip }

    private func openAdd() {
        if shell.isShell { shell.openSearch() } else { showAdd = true }
    }

    /// What My Flights is for, and one way to start: add a flight (or, with nothing saved yet, look around a demo trip).
    @ViewBuilder
    private var emptyState: some View {
        if shell.isShell {
            // Sized so both buttons end above the floating tab bar while the sheet is at its lower stop.
            VStack(spacing: 12) {
                Image(systemName: "airplane.departure")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(LinearGradient(colors: [Theme.route, Theme.sky], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .padding(.top, 4)
                    .accessibilityHidden(true)
                Text("No upcoming flights").font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Add a flight and Contrail follows it for you: the gate, delays, the plane on its way and when to leave.")
                    .font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                emptyActions
                    .padding(.top, 6)
            }
            .frame(maxWidth: 360)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 24)
        } else {
            ContentUnavailableView {
                Label {
                    Text("No upcoming flights")
                } icon: {
                    Image(systemName: "airplane.departure").foregroundStyle(Theme.route)
                }
            } description: {
                Text("Add a flight and Contrail follows it for you: the gate, delays, the plane on its way and when to leave.")
            } actions: {
                emptyActions.frame(maxWidth: 360)
            }
        }
    }

    private var emptyActions: some View {
        VStack(spacing: 10) {
            Button { openAdd() } label: { Text("Add a flight").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill).controlSize(.large)
                .accessibilityIdentifier("flights.add")
            if offersDemoTrip {
                Button {
                    withAnimation(Theme.Motion.smooth) { model.loadSampleTrip() }
                } label: { Label("Try a demo trip", systemImage: "sparkles").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).tint(Theme.route).controlSize(.large)
                    .accessibilityIdentifier("flights.demoTrip")
            }
        }
    }
}

/// A refresh that failed: what went wrong in plain words, and a way to try again without hunting for pull to refresh.
private struct RefreshProblemRow: View {
    var message: String
    var refreshing: Bool
    var retry: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        layout {
            Label {
                Text(message)
                    .font(.footnote).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            }
            .padding(.vertical, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Warning: \(message)"))
            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
            Button("Try again", action: retry)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless).tint(Theme.route)
                .disabled(refreshing)
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 12)
        .background(Theme.warn.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("flights.refreshProblem")
    }
}

/// Registers the flight detail destination only outside the shell (the shell registers its own).
private struct FlightsNavigation: ViewModifier {
    var enabled: Bool
    var namespace: Namespace.ID

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.navigationDestination(for: UUID.self) { id in
                FlightDetailView(flightID: id).zoomDestination(id: id, namespace: namespace)
            }
        } else {
            content
        }
    }
}

// MARK: - Next up hero

/// The featured flight as a large card with a live countdown to the next milestone.
struct NextUpCard: View {
    var flight: Flight

    var body: some View {
        TimelineView(CountdownSchedule(target: Self.nextMilestone(flight, now: .now)?.date)) { ctx in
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

    /// "0:42:10", or "2d 5h" (just "1d" on the hour) when a day or more away: no zero-padded "00h".
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h >= 24 {
            let days = h / 24, hours = h % 24
            let units: Set<Duration.UnitsFormatStyle.Unit> = hours == 0 ? [.days] : [.days, .hours]
            return Duration.seconds(days * 86_400 + hours * 3_600).formatted(.units(allowed: units, width: .narrow))
        }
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
            let style = Theme.Hero.logbook
            HeroCard(style: style, shareTitle: nil) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("NEXT UP").font(.caption.weight(.semibold)).kerning(0.8).foregroundStyle(style.secondaryInk)
                    Text(f.number).font(.caption.weight(.semibold)).foregroundStyle(style.secondaryInk)
                    Spacer()
                    StatusPill(flight: f, now: now).heroChipBacking(style)
                }
                AdaptiveRoute {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.departure.airport.code).font(.system(size: codeSize, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Text(Fmt.timeWithZone(f.departure.best, tz: dTZ, place: f.departure.airport.city)).font(.subheadline.monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .contrailNumeric(value: Fmt.time(f.departure.best, tz: dTZ))
                    }
                } mid: {
                    Image(systemName: "airplane").foregroundStyle(style.glow).accessibilityHidden(true)
                } arr: {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(f.arrival.airport.code).font(.system(size: codeSize, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        HStack(spacing: 2) {
                            Text(Fmt.timeWithZone(f.arrival.best, tz: aTZ, place: f.arrival.airport.city)).font(.subheadline.monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .contrailNumeric(value: Fmt.time(f.arrival.best, tz: aTZ))
                            if let offset { DayOffsetBadge(offset: offset, onHero: true) }
                        }
                    }
                }
                countdown(f, ph)
                FlightArcProgress(flight: f, now: now, tint: style.glow, track: style.secondaryInk.opacity(0.45))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        if !ph.hasDeparted, ph != .cancelled || f.departure.gate != nil {
                            GateBadge(gate: f.departure.gate, terminal: f.departure.terminal,
                                      changed: GateBadge.isRecent(f.lastGateChange, now: now))
                        }
                        Spacer(minLength: 8)
                        Text(f.statusLine(now: now)).font(.footnote).foregroundStyle(style.secondaryInk)
                            .multilineTextAlignment(.trailing)
                    }
                    if let r = f.rowFreshness(now: now), r.level != .fresh {
                        StaleLine(level: r.level, age: r.age, onDark: true)
                    }
                }
            }
            .phaseChangeAnimation(ph)
            }
            .landedCelebration(phase: ph, tint: style.glow, cornerRadius: 26)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "Next up: \(f.spokenSummary(now: now))"))
        }

        @ViewBuilder
        private func countdown(_ f: Flight, _ ph: FlightPhase) -> some View {
            if let m = NextUpCard.nextMilestone(f, now: now) {
                let text = NextUpCard.clock(m.date.timeIntervalSince(now))
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.label).font(.footnote.weight(.semibold)).foregroundStyle(Theme.Hero.logbook.secondaryInk)
                    Text(text)
                        .font(.system(size: countdownSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .foregroundStyle(Theme.Hero.logbook.ink)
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
    var onDark = false

    var body: some View {
        Label("Updated \(Fmt.agoText(age))", systemImage: level == .stale ? "clock" : "circle.lefthalf.filled")
            .font(.caption.weight(.semibold))
            .foregroundStyle(onDark ? Theme.Hero.logbook.secondaryInk : (level == .stale ? Theme.muted : Theme.warn))
            .accessibilityLabel(level == .stale
                ? String(localized: "Last updated \(Fmt.spokenDuration(age)) ago, may be out of date")
                : String(localized: "Last updated \(Fmt.spokenDuration(age)) ago"))
    }
}

struct PastFlightsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.flightPicker) private var picker

    private struct YearGroup: Identifiable {
        var year: Int
        var flights: [Flight]
        var id: Int { year }
    }

    private func groups(_ flights: [Flight]) -> [YearGroup] {
        let byYear = Dictionary(grouping: flights) { f -> Int in
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = f.departure.airport.timeZone
            return cal.component(.year, from: f.departure.scheduled)
        }
        return byYear.keys.sorted(by: >).map { YearGroup(year: $0, flights: byYear[$0] ?? []) }
    }

    var body: some View {
        let inset: CGFloat = typeSize.isAccessibilitySize ? 0 : FlightRow.separatorInset
        let insets = EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
        List {
            ForEach(groups(model.past())) { g in
                Section {
                    ForEach(g.flights) { f in
                        FlightLink(id: f.id) {
                            PastFlightRow(flight: f, miles: model.settings.usesMiles)
                        }
                        .swipeActions { Button("Delete", role: .destructive) { model.delete(f) } }
                        .flightRowActions(f) { model.delete($0) }
                        .listRowInsets(insets)
                        .listRowBackground(picker?.rowBackground(f.id) ?? Color.clear)
                        .listRowSeparatorTint(Theme.hairline)
                        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + inset }
                    }
                } header: {
                    HStack {
                        Text(verbatim: String(g.year)).font(.headline)
                        Spacer()
                        Text(Fmt.flights(g.flights.count).uppercased())
                            .font(.caption.weight(.semibold)).kerning(0.6).foregroundStyle(Theme.muted)
                    }
                    .textCase(nil)
                    .foregroundStyle(Theme.ink)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.sheet)
        .navigationTitle("Past flights")
    }
}
