import SwiftUI

struct FlightDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var flightID: UUID
    /// Set when the flight was opened from the list, so the page plays its half of the opening.
    var opener: FlightOpener? = nil
    /// The window heads the page; the map is a button away.
    @State private var showsMap = ScreenshotScenario.opensMap
    @State private var opening: OpeningStage = .open
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var calendarMessage: String?
    @State private var liveOn = false
    @State private var refreshTick = 0
    @State private var alertLevel: NotificationPolicy.FlightLevel = .everything
    /// Gate the map should centre on; set by tapping the gate badge.
    @State private var focusGate: String?
    /// The detent the person picked; nil until they do, so the phase decides (and may change it as the flight progresses).
    @State private var chosenDetent: DetailDetent? = DetailPanelMemory.lastDetent
    @State private var stripHeight: CGFloat = 150
    @State private var livePageOpen = false
    @ObservedObject private var liveShares = LiveShareManager.shared
    @ObservedObject private var schedules = ScheduleStore.shared
    /// Recorded ADS-B tracks, for the replay.
    @ObservedObject private var trackStore = TrackStore.shared
    @State private var replayOpen = false
    /// Where the panel's Cards, Flight day and Alerts rotors find their stops.
    @Namespace private var rotorSpace

    /// waiting: only the mark. growing: the window coming in, shade down. open: at rest.
    enum OpeningStage { case waiting, growing, open }

    init(flightID: UUID, opener: FlightOpener? = nil) {
        self.flightID = flightID
        self.opener = opener
        _opening = State(initialValue: opener?.arriving == flightID ? .waiting : .open)
    }

    private func playOpening() {
        guard let opener, opening == .waiting else { return }
        Task {
            // One turn of the run loop, so this page is on screen before the mark above it goes.
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard opener.landed(flightID) else { opening = .open; return }
            withAnimation(.timingCurve(0.65, 0, 0.2, 1, duration: 0.38)) { opening = .growing }
            try? await Task.sleep(nanoseconds: 400_000_000)
            withAnimation(.timingCurve(0.3, 0, 0.15, 1, duration: 0.42)) { opening = .open }
        }
    }

    var body: some View {
        if let f = model.flight(flightID) {
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                content(f, now: ctx.date)
            }
            .flightHandoff(f)
            .navigationTitle(f.number)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { toolbar(f) }
            .refreshable {
                await model.refresh(id: f.id, force: true)
                await liveShares.syncAll(model.flights)
                refreshTick += 1
            }
            .task(id: model.pendingGateFocus) {
                // Opened from a "Show gate on map" alert: zoom to the gate the flight is using now.
                guard model.pendingGateFocus == f.id else { return }
                model.pendingGateFocus = nil
                let departed = FlightClock.phase(f).hasDeparted
                if let g = departed ? f.arrival.gate : f.departure.gate {
                    chosenDetent = .collapsed
                    showsMap = true
                    focusGate = g
                }
            }
            .sensoryFeedback(trigger: refreshTick) { _, _ in
                model.lastError == nil ? SensoryFeedback.success : SensoryFeedback.warning
            }
            .sheet(isPresented: $editing) { EditFlightSheet(flight: f) }
            .sheet(isPresented: $livePageOpen) { LivePageSheet(flightID: f.id) }
            .sheet(isPresented: $replayOpen) {
                if let t = trackStore.track(f.id), FlightReplay.isReplayable(t) {
                    FlightReplayView(flight: f, track: t, startFraction: ScreenshotScenario.opensReplay ? 0.42 : 0)
                }
            }
            .task {
                // Screenshot runs: open the replay once the flight is on screen.
                guard ScreenshotScenario.opensReplay else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                if FlightReplay.isReplayable(trackStore.track(f.id)) { replayOpen = true }
            }
            .sensoryFeedback(trigger: editing) { _, opened in
                opened ? SensoryFeedback.impact(weight: .light) : nil
            }
            .onAppear { liveOn = LiveActivities.isRunning(f); alertLevel = Notifier.alertLevel(f.id); playOpening() }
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
        ToolbarItem(placement: .principal) {
            Text(f.number).font(.headline)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .keepskyGlass(in: Capsule())
                .accessibilityAddTraits(.isHeader)
        }
        ToolbarItem(placement: .primaryAction) {
            FlightShareButton(flight: f) {
                Image(systemName: "square.and.arrow.up")
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Share flight")
                    .modifier(FloatingControl(shape: Circle()))
            }
            .accessibilityIdentifier("detail.share")
            .accessibilityShowsLargeContentViewer { Label("Share flight", systemImage: "square.and.arrow.up") }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if !f.isFriend {
                    Picker(selection: Binding(get: { alertLevel }, set: { level in
                        alertLevel = level
                        Notifier.setAlertLevel(level, id: f.id)
                        model.rescheduleReminders(for: f.id)
                    })) {
                        ForEach(NotificationPolicy.FlightLevel.allCases) { level in
                            Label(level.label, systemImage: level.systemImage).tag(level)
                        }
                    } label: {
                        Label("Alerts for this flight", systemImage: alertLevel.systemImage)
                    }
                    .pickerStyle(.menu)
                }
                Button {
                    if liveOn { Task { await LiveActivities.stop(f) } } else { LiveActivities.start(f) }
                    liveOn.toggle()
                } label: { Label(liveOn ? String(localized: "End Live Activity") : String(localized: "Start Live Activity"), systemImage: "platter.filled.top.iphone") }
                Button {
                    Task {
                        do { try await CalendarSync.add(f); calendarMessage = String(localized: "Added \(f.number) to your calendar.") }
                        catch { calendarMessage = error.localizedDescription }
                    }
                } label: { Label("Add to Calendar", systemImage: "calendar.badge.plus") }
                // Replay: once the flight has left and Keepsky recorded enough of its track.
                if FlightClock.phase(f).hasDeparted, FlightReplay.isReplayable(trackStore.track(f.id)) {
                    Button { replayOpen = true } label: { Label("Replay flight", systemImage: "play.circle") }
                }
                // Live web page: only with a Keepsky server set (or a page still running from before).
                if liveShares.isAvailable || liveShares.record(for: f.id) != nil {
                    Button { livePageOpen = true } label: {
                        Label(liveShares.record(for: f.id) != nil ? String(localized: "Live page on") : String(localized: "Share live page"),
                              systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                Button { editing = true } label: { Label("Edit seat, notes and times", systemImage: "pencil") }
                Button {
                    Task {
                        await model.refresh(id: f.id, force: true)
                        await liveShares.syncAll(model.flights)
                    }
                } label: { Label("Refresh now", systemImage: "arrow.clockwise") }
                Divider()
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete flight", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Flight actions").modifier(FloatingControl(shape: Circle())) }
            .accessibilityIdentifier("detail.actions")
            .accessibilityShowsLargeContentViewer { Label("Flight actions", systemImage: "ellipsis.circle") }
        }
        if model.selectedFlightID != nil {
            ToolbarItem(placement: .cancellationAction) { Button { model.selectedFlightID = nil } label: {
                Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44).accessibilityLabel("Done")
            }.modifier(FloatingControl(shape: Circle())).accessibilityIdentifier("detail.done")
             .accessibilityShowsLargeContentViewer { Label("Done", systemImage: "xmark") } }
        }
    }

    // MARK: Map-first layout

    private func detent(for ph: FlightPhase) -> DetailDetent { chosenDetent ?? DetailLayout.defaultDetent(for: ph) }

    private func choose(_ d: DetailDetent) {
        chosenDetent = d
        DetailPanelMemory.lastDetent = d
    }

    @ViewBuilder
    func content(_ f: Flight, now: Date) -> some View {
        let ph = FlightClock.phase(f, at: now)
        let current = detent(for: ph)
        GeometryReader { geo in
            // The details go down the side when this screen is wide enough (iPad, large iPhones in landscape), and
            // in a bottom panel otherwise, including a narrow iPad column.
            let wide = AdaptiveLayout.detailPanel(widthClass: sizeClass == .regular ? .regular : .compact, width: geo.size.width) == .side
            let top = geo.safeAreaInsets.top, bottom = geo.safeAreaInsets.bottom
            let metrics = DetailPanelMetrics(available: max(0, geo.size.height - top - bottom), bottomInset: bottom,
                                             strip: stripHeight, topReserve: wide ? 0 : DetailPanelMetrics.toolbarReserve)
            ZStack(alignment: wide ? .topLeading : .bottom) {
                // The route stays clear of the panel: the map's safe area shrinks by what the panel covers.
                if wide || showsMap {
                    FlightMapView(flight: f, now: now, focusGate: $focusGate)
                        // Keep the map's own buttons and badges below the floating close, share and more buttons.
                        .safeAreaPadding(.top, top + DetailPanelMetrics.toolbarReserve)
                        .safeAreaPadding(wide ? Edge.Set.leading : Edge.Set.bottom, wide ? 392 : metrics.height(current))
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                } else {
                    WindowBackdrop(flight: f, now: now, size: geo.size, safeTop: top, panel: metrics.height(.half),
                                   grown: opening != .waiting, arriving: opening != .open)
                        .transition(.opacity)
                }
                if !wide && current != .full {
                    lookSwitch
                        .padding(.leading, 16)
                        .padding(.bottom, metrics.height(current) + 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .opacity(opening == .open ? 1 : 0)
                }
                DetailPanel(detent: current, metrics: metrics, sidebar: wide,
                            onDetent: choose, onStripHeight: { stripHeight = $0 },
                            scrollTarget: ScreenshotScenario.card.map(AnyHashable.init)) {
                    DetailStrip(flight: f, now: now) { gate in
                        showsMap = true
                        focusGate = gate
                        // Lower the panel so the gate on the map is not hidden behind it.
                        if !wide && current != .collapsed {
                            withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { choose(.collapsed) }
                        }
                    }
                } content: {
                    cardList(f, now: now, ph: ph, bottomInset: bottom)
                }
                // The details come up under the window as it settles.
                .opacity(opening == .waiting ? 1 - FlightOpener.veil : 1)
                .offset(y: opening == .waiting ? 14 : 0)
                .padding(.top, wide ? sidebarTop(safeTop: top) : 0)
                .padding(.bottom, wide ? bottom + 8 : 0)
                .padding(.leading, wide ? 12 : 0)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: wide ? .topLeading : .bottom)
        }
        .ignoresSafeArea()
        .background(Theme.sheet)
    }

    /// The way between the window and the map.
    private var lookSwitch: some View {
        Button {
            withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { showsMap.toggle() }
        } label: {
            Label(showsMap ? String(localized: "Show the window") : String(localized: "Show the map"), systemImage: showsMap ? "sun.horizon.fill" : "map.fill")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .keepskyGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("detail.look")
    }

    /// Where the side panel starts: below the navigation bar and its floating close, share and more buttons. A split
    /// view column on iPad can report no top safe area here, so the status bar's height is assumed there; a phone in
    /// landscape has no status bar.
    private func sidebarTop(safeTop: CGFloat) -> CGFloat {
        let status = verticalSizeClass == .compact ? safeTop : max(safeTop, 24)
        return status + DetailPanelMetrics.toolbarReserve
    }

    private func cardList(_ f: Flight, now: Date, ph: FlightPhase, bottomInset: CGFloat) -> some View {
        let before = model.connection(before: f), after = model.connection(after: f)
        let predicted = f.departure.gate == nil && GatePredictor.likelyGate(f, history: model.histories[f.id] ?? []) != nil
        let kinds = DetailLayout.cards(for: ph, flight: f, hasIncomingConnection: before != nil, hasOutgoingConnection: after != nil,
                                       predictedGate: predicted, now: now)
        return VStack(spacing: 14) {
            // Beside the map on an iPad there is room for a row of windows at the top of the panel.
            if sizeClass == .regular {
                CabinWindow(flight: f, now: now, count: 3).frame(height: 190).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            if let mins = AccuracyBridge.unconfirmedMinutes(f, now: now) {
                UnconfirmedBanner(minutes: mins)
            }
            // The airline changed the schedule against what was booked: first, until the flight leaves.
            if !f.isFriend, !ph.hasDeparted, let change = ScheduleWatch.change(in: schedules.record(f.id)) {
                ScheduleChangeCard(flight: f, change: change)
            }
            ForEach(kinds, id: \.self) { kind in
                // The keepsake pass sits right under the flight's own card.
                if kind == kinds.first(where: { $0 != .header }) { KeepsakePassCard(flight: f, now: now, surface: Theme.card) }
                card(kind, f, now: now, ph: ph, before: before, after: after)
                    // One container per card, so UI tests (and VoiceOver's rotor) can find each card as a whole.
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("card.\(kind.rawValue)")
                    // The scroll target reaches 12 points above the card, so a card scrolled to the top keeps a gap
                    // under the pinned header instead of touching it.
                    .padding(.top, 12)
                    .id(kind)
                    .padding(.top, -12)
                    .accessibilityRotorEntry(id: AccessibilityRotors.cardID(kind), in: rotorSpace)
            }
            AlertsArmedLine().padding(.top, 4)
            Text(sourceLine(f)).font(.caption2).foregroundStyle(Theme.muted).multilineTextAlignment(.center).padding(.top, 4)
        }
        // VoiceOver rotors: jump straight to a card, a flight-day step or an alert instead of swiping line by line.
        .accessibilityRotor(Text("Cards")) {
            ForEach(AccessibilityRotors.cards(kinds)) { e in
                AccessibilityRotorEntry(Text(e.label), id: e.id, in: rotorSpace)
            }
        }
        .accessibilityRotor(Text("Flight day")) {
            ForEach(milestoneEntries(f, now: now, shown: kinds.contains(.milestones))) { e in
                AccessibilityRotorEntry(Text(e.label), id: e.id, in: rotorSpace)
            }
        }
        .accessibilityRotor(Text("Alerts")) {
            ForEach(alertEntries(f, shown: kinds.contains(.events))) { e in
                AccessibilityRotorEntry(Text(e.label), id: e.id, in: rotorSpace)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 24 + bottomInset)
    }

    private func alertEntries(_ f: Flight, shown: Bool) -> [AccessibilityRotors.Entry] {
        shown ? AccessibilityRotors.alerts(f.events) : []
    }

    private func milestoneEntries(_ f: Flight, now: Date, shown: Bool) -> [AccessibilityRotors.Entry] {
        guard shown else { return [] }
        return AccessibilityRotors.milestones(MilestonesCard(flight: f, now: now).items.map { (title: $0.title, time: $0.time, tz: $0.tz) })
    }

    @ViewBuilder
    private func card(_ kind: DetailCardKind, _ f: Flight, now: Date, ph: FlightPhase, before: ConnectionPlan?, after: ConnectionPlan?) -> some View {
        switch kind {
        case .header: HeaderCard(flight: f, now: now, history: model.histories[f.id] ?? [])
        case .rights: RightsCard(flight: f)
        case .alternates: AlternatesCard(flight: f, cancelled: ph == .cancelled)
        case .telemetry: TelemetryCard(flight: f, now: now, miles: model.settings.usesMiles)
        case .incomingConnection: if let c = before { ConnectionCard(plan: c, now: now, incoming: true) }
        case .forecast: if let fo = f.forecast { ForecastCard(flight: f, forecast: fo) }
        case .arrivalForecast: ArrivalForecastCard(flight: f)
        case .inbound: InboundCard(flight: f, now: now)
        case .outgoingConnection: if let c = after { ConnectionCard(plan: c, now: now, incoming: false) }
        case .milestones: MilestonesCard(flight: f, now: now, pulse: !(ph == .enRoute || ph == .taxiOut || ph == .boarding || ph == .gateClosed),
                                         rotorSpace: rotorSpace)
        case .gate: GateCard(flight: f, history: model.histories[f.id] ?? [], now: now)
        case .airportGuide: AirportGuideCard(flight: f, now: now, before: before, after: after)
        case .conditions: ConditionsCard(flight: f)
        case .outlook: OutlookCard(flight: f, now: now)
        case .hazards: RouteHazardsCard(flight: f, now: now)
        case .leave: LeaveCard(flight: f)
        case .pickup: PickupCard(flight: f)
        case .helpers: TripHelpersCard(flight: f, phase: ph, now: now)
        case .aircraft: AircraftCard(flight: f, now: now, miles: model.settings.usesMiles)
        case .windowSide: WindowSideCard(flight: f)
        case .history: HistoryCard(flight: f)
        case .arrival: ArrivalCard(flight: f).phrasebookSlot(f)
        case .footprint: FootprintCard(flight: f, miles: model.settings.usesMiles)
        case .events: EventsCard(flight: f, rotorSpace: rotorSpace)
        case .personal: PersonalCard(flight: f) { editing = true }
        }
    }

    func sourceLine(_ f: Flight) -> String {
        let src = f.source == .demo ? String(localized: "demo (simulated)") : (f.source == .live ? model.provider.displayName : String(localized: "entered by you"))
        var s = String(localized: "Data: \(src)")
        if let p = f.position { s += " · " + String(localized: "Position: \(Fmt.sourceName(p.source))") }
        if let u = f.lastUpdated { s += " · " + String(localized: "Updated \(Fmt.relative(u))") }
        return s
    }
}

/// Glass backing for the floating top controls. iOS 26 already draws its own glass behind bar buttons.
private struct FloatingControl<S: Shape>: ViewModifier {
    var shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
        } else {
            content.padding(.horizontal, 8).padding(.vertical, 5).keepskyGlass(in: shape, interactive: true)
        }
    }
}

// MARK: - Header

struct HeaderCard: View {
    var flight: Flight
    var now: Date
    var history: [Flight] = []

    var body: some View {
        let f = flight
        let ph = FlightClock.phase(f, at: now)
        let delay = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
        // The strip pinned above already shows the route, times, status and gate in large type, so this card keeps
        // to what it adds: who flies it, the flight time, progress, the status in words and every time in detail.
        DetailCard(accent: Theme.color(for: ph, delay: delay)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.airlineName.isEmpty ? f.airlineIATA : f.airlineName).font(.subheadline).foregroundStyle(Theme.muted)
                        if let friend = f.friendName { Label("\(friend)'s flight", systemImage: "person.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.sky) }
                    }
                    Spacer(minLength: 8)
                    if f.source == .demo { DemoBadge() }
                }
                CodeshareLine(flight: f)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Flight time").font(.subheadline).foregroundStyle(Theme.muted)
                    Text(Fmt.duration(f.bestDuration)).font(.subheadline.monospacedDigit().weight(.semibold))
                }
                FlightArcProgress(flight: f, now: now)
                Text(f.statusLine(now: now)).font(.headline)
                    .contentTransition(.numericText())
                    .keepskyAnimation(Theme.Motion.snappy, value: f.statusLine(now: now))
            }
            .phaseChangeAnimation(ph)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(f.spokenSummary(now: now, detailed: true))
            if ph == .cancelled {
                Text("This flight is cancelled. Check the airline app for rebooking options.").font(.footnote).foregroundStyle(Theme.bad)
            }
            if ph == .diverted, let d = f.divertedTo {
                Text("Diverted to \(d.name).").font(.footnote).foregroundStyle(Theme.bad)
            }
            Divider()
            TimesBlock(flight: f, now: now)
            DSTNoteView(flight: f)
            FreshnessBadge(flight: f, fields: [.depTime, .arrTime, .depGate, .arrGate, .depTerminal, .arrTerminal, .status], now: now)
            if DataCredits.showsAeroDataBox(f) { AeroDataBoxCredit() }
        }
        .landedCelebration(phase: ph, cornerRadius: 20)
    }
}

extension FlightEndpoint {
    /// True once the best time has moved a minute or more from the schedule; the scheduled time is then shown struck through.
    var hasShifted: Bool { abs(best.timeIntervalSince(scheduled)) >= 60 }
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
    /// A history-based guess at the gate, shown dashed and labelled "predicted" while no gate is published.
    var predictedGate: String? = nil
    var showGateEmpty = true
    @ScaledMetric(relativeTo: .largeTitle) var codeSize: CGFloat = 40

    private var timeState: String {
        if endpoint.actual != nil { return String(localized: "Actual") }
        if let r = endpoint.revised, r != endpoint.scheduled { return String(localized: "Estimated") }
        return String(localized: "Scheduled")
    }

    var body: some View {
        let e = endpoint
        let late = e.hasShifted
        VStack(alignment: alignment, spacing: 3) {
            Text(e.airport.code)
                .font(.system(size: codeSize, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
            if !e.airport.city.isEmpty {
                Text(e.airport.city).font(.subheadline).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Fmt.time(e.best, tz: tz)).font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(e.delayMinutes >= 15 ? Theme.warn : .primary)
                    .keepskyNumeric(value: Fmt.time(e.best, tz: tz))
                    .changedHighlight(since: timeChangedAt, now: now)
                    .fixedSize()
                if let dayOffset { DayOffsetBadge(offset: dayOffset) }
            }
            if showDelay && late {
                Text(Fmt.time(e.scheduled, tz: tz)).font(.caption.monospacedDigit()).strikethrough().foregroundStyle(Theme.muted)
                    .accessibilityLabel("Originally scheduled \(Fmt.time(e.scheduled, tz: tz))")
            }
            Text("\(timeState) · \(Fmt.tzAbbrev(e.best, tz: tz, place: e.airport.city)) · \(Fmt.day(e.best, tz: tz))")
                .font(.caption).foregroundStyle(Theme.muted)
                .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            VStack(alignment: alignment, spacing: 4) {
                if let t = e.terminal { BoardText(text: String(localized: "Terminal \(t)"), changedAt: terminalChangedAt, now: now) }
                if let g = e.gate {
                    BoardText(text: String(localized: "Gate \(g)"), changedAt: gateChangedAt, now: now, color: Theme.route)
                } else if let p = predictedGate {
                    PredictedChip(value: p)
                } else if showGateEmpty {
                    EmptyValue(text: String(localized: "Gate not published yet"))
                        .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
                }
            }
        }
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
        let speedValue: String = t.speedKt > 0 ? SkyDetailText.speed(knots: t.speedKt, miles: miles) : String(localized: "Not reported")
        let ground = SkyPlaneInfo.groundSpeed(knots: t.speedKt, miles: miles)
        let speedUnit: UnitSpeed = ground.isMiles ? .milesPerHour : .kilometersPerHour
        let speedSpoken: String? = t.speedKt > 0 ? Fmt.spokenMeasurement(ground.value.rounded(), speedUnit) : nil
        DetailCard(title: pos.isLive ? String(localized: "Live position") : String(localized: "Estimated position"), systemImage: pos.isLive ? "dot.radiowaves.left.and.right" : "location") {
            if !pos.isLive {
                Text("No recent signal from the plane. Values below are estimates along the planned route.").font(.footnote).foregroundStyle(Theme.muted)
            }
            AdaptiveRow {
                KeyValue(key: String(localized: "Altitude"), value: t.altitudeFt > 0 ? SkyText.altitude(t.altitudeFt) : String(localized: "Not reported"), mono: true,
                         spoken: t.altitudeFt > 0 ? Fmt.spokenMeasurement((t.altitudeFt / 100).rounded() * 100, UnitLength.feet) : nil)
                KeyValue(key: String(localized: "Ground speed"), value: speedValue, mono: true, spoken: speedSpoken)
            }
            AdaptiveRow {
                KeyValue(key: String(localized: "Distance left"), value: Fmt.distance(left, miles: miles), mono: true)
                KeyValue(key: String(localized: "Landing"), value: Fmt.relative(FlightClock.landing(f), now: now), mono: true,
                         spoken: Fmt.spokenRelative(FlightClock.landing(f), now: now))
            }
            AdaptiveRow {
                KeyValue(key: String(localized: "Outside"), value: daylight ? String(localized: "Daylight") : String(localized: "Dark"))
                KeyValue(key: String(localized: "Time at destination"), value: Fmt.timeWithZone(now, tz: f.arrival.airport.timeZone), mono: true,
                         spoken: Fmt.spokenTime(now, tz: f.arrival.airport.timeZone))
            }
            if let v = f.position?.verticalRateFpm, abs(v) > 300, let rate = SkyDetailText.rate(v) {
                Label(rate, systemImage: v > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.footnote).foregroundStyle(Theme.sky)
            }
            FreshnessBadge(flight: f, fields: [.position], now: now)
        }
    }
}

// MARK: - Milestones

struct MilestonesCard: View {
    var flight: Flight
    var now: Date
    /// False while another looping effect (map ring, boarding pulse) is on screen.
    var pulse = true
    /// Where the panel's Flight day rotor finds each step.
    var rotorSpace: Namespace.ID? = nil
    @State var lineIn = false
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    struct Item: Identifiable { var id: String { title }; var title: String; var time: Date; var tz: TimeZone; var actual: Bool; var detail: String?; var scheduled: Date? = nil }

    var items: [Item] {
        let f = flight
        let d = f.departure.airport.timeZone, a = f.arrival.airport.timeZone
        let intl = FlightClock.isInternational(f)
        var list: [Item] = [
            Item(title: String(localized: "Check-in opens"), time: FlightClock.checkInOpens(f), tz: d, actual: false, detail: f.departure.checkInDesk.map { String(localized: "Desk \($0)") }),
            Item(title: String(localized: "Bag drop closes"), time: FlightClock.checkInCloses(f, international: intl), tz: d, actual: false, detail: nil),
            Item(title: String(localized: "Boarding"), time: FlightClock.boardingStart(f), tz: d, actual: false, detail: f.departure.gate.map { String(localized: "Gate \($0)") }),
            Item(title: String(localized: "Leaves the gate"), time: f.departure.best, tz: d, actual: f.departure.actual != nil, detail: FlightClock.taxiOutMinutes(f).map { String(localized: "\($0) min taxi") }, scheduled: f.departure.scheduled),
            Item(title: String(localized: "Takeoff"), time: FlightClock.takeoff(f), tz: d, actual: f.departure.runway != nil, detail: f.departure.runwayName.map { String(localized: "Runway \($0)") }),
            Item(title: String(localized: "Landing"), time: FlightClock.landing(f), tz: a, actual: f.arrival.runway != nil, detail: f.arrival.runwayName.map { String(localized: "Runway \($0)") }),
            Item(title: String(localized: "At the gate"), time: f.arrival.best, tz: a, actual: f.arrival.actual != nil, detail: f.arrival.gate.map { String(localized: "Gate \($0)") }, scheduled: f.arrival.scheduled),
        ]
        list.append(Item(title: String(localized: "Bags on belt"), time: FlightClock.bagsOnBelt(f), tz: a, actual: false, detail: f.arrival.baggageBelt.map { String(localized: "Belt \($0)") }))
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

    private func tag(_ it: Item) -> String? {
        if it.actual { return String(localized: "Actual") }
        return it.time > now ? String(localized: "Estimated") : nil
    }

    private func isStruck(_ it: Item) -> Bool {
        guard let s = it.scheduled else { return false }
        return abs(it.time.timeIntervalSince(s)) >= 60
    }

    /// "Boarding, up next, estimated 10:40 AM London time, Gate B32". The check mark and the halo are visual only, so
    /// whether a step is done or next is said in words, and the zone is named instead of abbreviated.
    private func spoken(_ it: Item, passed: Bool, current: Bool) -> String {
        let place = it.tz.identifier == flight.arrival.airport.timeZone.identifier && it.tz.identifier != flight.departure.airport.timeZone.identifier
            ? flight.arrival.airport.city : flight.departure.airport.city
        let state = passed ? String(localized: "done", comment: "VoiceOver: a flight-day step that has happened")
            : (current ? String(localized: "up next", comment: "VoiceOver: the next flight-day step") : "")
        var s = [it.title, state, tag(it) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        s += " " + Fmt.spokenTime(it.time, tz: it.tz, place: place.isEmpty ? nil : place)
        if isStruck(it), let sc = it.scheduled { s += ", " + String(localized: "originally scheduled \(Fmt.time(sc, tz: it.tz))") }
        if let d = it.detail { s += ", \(d)" }
        return s
    }

    @ViewBuilder
    private func rowText(_ it: Item, isNext: Bool) -> some View {
        let title = Text(it.title).font(.subheadline.weight(isNext ? .bold : .regular))
        let time = VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 1) {
            HStack(spacing: 6) {
                if isStruck(it), let sc = it.scheduled {
                    Text(Fmt.time(sc, tz: it.tz)).font(.caption.monospacedDigit()).strikethrough().foregroundStyle(Theme.muted)
                }
                Text(Fmt.timeWithZone(it.time, tz: it.tz)).font(.subheadline.monospacedDigit())
                    .keepskyNumeric(value: Fmt.time(it.time, tz: it.tz))
            }
            if let t = tag(it) { Text(t).font(.caption2.weight(.semibold)).foregroundStyle(it.actual ? Theme.ok : Theme.muted) }
        }
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) { title; time }
        } else {
            HStack(alignment: .firstTextBaseline) { title; Spacer(minLength: 8); time }
        }
    }

    var body: some View {
        DetailCard(title: String(localized: "Flight day"), systemImage: "list.bullet.clipboard") {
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
                            rowText(it, isNext: i == nextIndex)
                            if let d = it.detail { Text(d).font(.caption).foregroundStyle(Theme.muted) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(spoken(it, passed: i < nextIndex, current: i == nextIndex))
                    .rotorEntry(AccessibilityRotors.milestoneID(it.title), in: rotorSpace)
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
    @ScaledMetric(relativeTo: .caption) var dot: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) var check: CGFloat = 7

    var body: some View {
        ZStack {
            if current {
                PulseRing(color: Theme.route, active: pulse && !reduceMotion, filled: true).frame(width: dot + 4, height: dot + 4)
            }
            Circle()
                .fill(passed ? Theme.route : (current ? Theme.card : Theme.line))
                .overlay(Circle().stroke(passed || current ? Theme.route : Theme.line, lineWidth: 2))
                .frame(width: dot, height: dot)
            Image(systemName: "checkmark")
                .font(.system(size: check, weight: .heavy))
                .foregroundStyle(.white)
                .opacity(passed ? 1 : 0)
                .symbolEffect(.bounce, value: reduceMotion ? false : passed)
        }
        .frame(width: dot + 4, height: dot + 4)
        .accessibilityHidden(true)
        .keepskyAnimation(Theme.Motion.snappy, value: passed)
    }
}

/// Line between two milestones that fills from the top down to "now".
struct MilestoneConnector: View {
    var fraction: Double

    var body: some View {
        let clamped = CGFloat(min(max(fraction, 0), 1))
        Rectangle().fill(Theme.line)
            .frame(width: 2)
            .frame(minHeight: 28, maxHeight: .infinity)
            .overlay(alignment: .top) {
                GeometryReader { g in
                    Rectangle().fill(Theme.route).frame(width: 2, height: g.size.height * clamped)
                }
            }
            .accessibilityHidden(true)
            .keepskyAnimation(Theme.Motion.smooth, value: fraction)
    }
}
