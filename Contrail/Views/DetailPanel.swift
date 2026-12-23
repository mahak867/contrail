import SwiftUI
import TipKit

// MARK: - Remembered choice

/// The detent the person last picked by hand, kept for the rest of the app session.
@MainActor enum DetailPanelMemory {
    static var lastDetent: DetailDetent?
}

// MARK: - Metrics

/// Visible heights of the panel at each detent. All heights include the bottom safe-area inset,
/// because the panel runs to the screen edge.
struct DetailPanelMetrics {
    /// Screen height minus the top and bottom safe areas.
    var available: CGFloat
    var bottomInset: CGFloat
    /// Height of the grabber plus the summary strip.
    var strip: CGFloat
    /// Space kept clear at the top for the floating toolbar, so the open panel never slides under its buttons.
    var topReserve: CGFloat = 0

    func height(_ d: DetailDetent) -> CGFloat {
        let lo = strip + bottomInset
        let mid = max(available * 0.5 + bottomInset, lo + 120)
        let hi = max(available - topReserve + bottomInset, mid + 120)
        switch d {
        case .collapsed: return lo
        case .half: return mid
        case .full: return hi
        }
    }

    /// Room for the navigation bar's floating buttons above the open panel on iPhone.
    static let toolbarReserve: CGFloat = 60

    func nearest(to h: CGFloat) -> DetailDetent {
        DetailDetent.allCases.min { abs(height($0) - h) < abs(height($1) - h) } ?? .half
    }
}

private struct StripHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ScrollTopKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Panel

/// A bottom panel (leading sidebar at regular width) drawn over the map. Deliberately not a `.sheet`:
/// a sheet on a pushed screen lingers when you swipe back.
struct DetailPanel<Strip: View, Content: View>: View {
    var detent: DetailDetent
    var metrics: DetailPanelMetrics
    var sidebar = false
    var onDetent: (DetailDetent) -> Void
    var onStripHeight: (CGFloat) -> Void
    /// When set, the content scrolls to the view with this id once the panel is open (used for screenshots).
    var scrollTarget: AnyHashable? = nil
    @ViewBuilder var strip: Strip
    @ViewBuilder var content: Content

    @State private var drag: CGFloat = 0
    /// True once the panel (not the scroll view) owns the current drag.
    @State private var ownsDrag = false
    /// Translation already used up when the scroll view handed the drag over.
    @State private var anchor: CGFloat = 0
    @State private var atTop = true
    /// Goes false when a drag ends or is cancelled by the system; a cancel skips onEnded, so this resets the panel.
    @GestureState private var gestureActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// At accessibility text sizes the summary strip alone can be taller than the screen, which pushed its top under
    /// the floating close and share buttons. There it scrolls with the cards instead of staying pinned.
    private var stripScrolls: Bool { typeSize.isAccessibilitySize }

    /// How much of a scrolling strip the collapsed panel shows.
    private var scrollingStripCap: CGFloat { max(120, metrics.available * 0.35) }

    private static var scrollSpace: String { "detailPanelScroll" }

    var body: some View {
        if sidebar { sidebarBody } else { sheetBody }
    }

    // MARK: Bottom panel

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 32, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 32, style: .continuous)
    }

    /// Past either end the panel still follows the finger, but with growing resistance.
    static func rubber(_ raw: CGFloat, lo: CGFloat, hi: CGFloat) -> CGFloat {
        func band(_ x: CGFloat) -> CGFloat { let l: CGFloat = 90; return l * (1 - 1 / (x / l * 0.55 + 1)) }
        if raw > hi { return hi + band(raw - hi) }
        if raw < lo { return lo - band(lo - raw) }
        return raw
    }

    private var sheetBody: some View {
        let lo = metrics.height(.collapsed), hi = metrics.height(.full)
        let visible = Self.rubber(metrics.height(detent) - drag, lo: lo, hi: hi)
        let scrolls = stripScrolls
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                grabber
                    .popoverTip(DetailPanelTip())
                if !scrolls { strip }
            }
            .background(GeometryReader { g in Color.clear.preference(key: StripHeightKey.self, value: g.size.height) })
            .background(Theme.sheet)
            .contentShape(Rectangle())
            .simultaneousGesture(panelDrag(fromContent: false))
            .onChange(of: gestureActive) { _, active in
                // onEnded runs in the same update when a drag ends normally, so only a cancelled drag is left owning it.
                guard !active else { return }
                DispatchQueue.main.async {
                    guard ownsDrag else { return }
                    ownsDrag = false
                    move(to: detent)
                    drag = 0
                }
            }

            if !scrolls {
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        GeometryReader { g in
                            Color.clear.preference(key: ScrollTopKey.self, value: g.frame(in: .named(Self.scrollSpace)).minY)
                        }
                        .frame(height: 0)
                        if scrolls {
                            // The collapsed panel shows the grabber and the top of the strip.
                            strip
                                .padding(.top, 12)
                                .background(GeometryReader { g in
                                    Color.clear.preference(key: StripHeightKey.self, value: 36 + min(g.size.height, scrollingStripCap))
                                })
                            Rectangle().fill(Theme.hairline).frame(height: 1)
                        }
                        content
                    }
                }
                .accessibilityIdentifier("detail.cards")
                .task(id: scrollTarget) { await scrollToTarget(proxy) }
            }
            .overlay(alignment: .top) { edgeFade }
            .coordinateSpace(.named(Self.scrollSpace))
            .onPreferenceChange(ScrollTopKey.self) { y in
                let top = y >= -1
                if top != atTop { atTop = top }
            }
            // Only the full detent scrolls; below it a drag moves the panel instead.
            .scrollDisabled(detent != .full || ownsDrag)
            .simultaneousGesture(panelDrag(fromContent: true))
            // A scrolling strip is what the collapsed panel shows, so VoiceOver keeps it.
            .accessibilityHidden(detent == .collapsed && !scrolls)
        }
        .onPreferenceChange(StripHeightKey.self) { onStripHeight($0) }
        .frame(height: hi, alignment: .top)
        .clipShape(shape)
        .background(alignment: .top) {
            shape.fill(Theme.sheet)
                .shadow(color: .black.opacity(0.16), radius: 14, y: -3)
                .padding(.bottom, -120)
        }
        .offset(y: hi - visible)
        .sensoryFeedback(.selection, trigger: detent)
    }

    /// Cards scrolling up fade into the pinned header instead of butting against its edge.
    private var edgeFade: some View {
        LinearGradient(colors: [Theme.sheet, Theme.sheet.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: 12)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var grabber: some View {
        Capsule().fill(Color.secondary.opacity(0.45))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity, minHeight: 36)
            .contentShape(Rectangle())
            .onTapGesture { move(to: detent == .full ? .half : detent.stepped(1)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Flight details panel")
            .accessibilityIdentifier("detail.grabber")
            .accessibilityValue(detent.spokenName)
            .accessibilityHint("Swipe up or down to open or close the panel")
            .accessibilityAddTraits(.isButton)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(to: detent.stepped(1))
                case .decrement: move(to: detent.stepped(-1))
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text("Expand details")) { move(to: .full) }
            .accessibilityAction(named: Text("Collapse details")) { move(to: .collapsed) }
    }

    private func move(to target: DetailDetent) {
        guard target != detent || drag != 0 else { return }
        let far = abs(target.rawValue - detent.rawValue) > 1
        withAnimation(Theme.Motion.resolve(far ? Theme.Motion.smooth : Theme.Motion.snappy, reduceMotion: reduceMotion)) {
            drag = 0
            ownsDrag = false
            onDetent(target)
        }
        anchor = 0
    }

    /// Drag on the strip always moves the panel. On the content it does so below the full detent, and at the full
    /// detent once the list is scrolled to the top and is pulled down: the scroll view is switched off at that
    /// moment so the two never fight.
    private func panelDrag(fromContent: Bool) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { v in
                if !ownsDrag {
                    if fromContent && detent == .full && !(atTop && v.translation.height > 0) { return }
                    ownsDrag = true
                    anchor = fromContent && detent == .full ? v.translation.height : 0
                }
                drag = v.translation.height - anchor
            }
            .onEnded { v in
                guard ownsDrag else { return }
                // predictedEndTranslation folds the release velocity in, so a flick carries to the next detent.
                let predicted = metrics.height(detent) - (v.predictedEndTranslation.height - anchor)
                move(to: metrics.nearest(to: predicted))
                ownsDrag = false
                drag = 0
            }
    }

    /// Screenshot runs: scrolls the content to `scrollTarget`, then says the screen is ready.
    private func scrollToTarget(_ proxy: ScrollViewProxy) async {
        guard let target = scrollTarget else { return }
        // Cards lower down can still be growing (maps, loaded data), so scroll again once things settle.
        for delay: UInt64 in [800_000_000, 1_500_000_000] {
            try? await Task.sleep(nanoseconds: delay)
            proxy.scrollTo(target, anchor: .top)
        }
        ScreenshotScenario.markReady()
    }

    // MARK: Sidebar

    private var sidebarBody: some View {
        let card = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let scrolls = stripScrolls
        return VStack(spacing: 0) {
            if !scrolls {
                // The strip has no grabber above it here, so it gets its own top margin.
                strip.padding(.top, 14).background(Theme.sheet)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if scrolls {
                            strip.padding(.top, 14)
                            Rectangle().fill(Theme.hairline).frame(height: 1)
                        }
                        content
                    }
                }
                .accessibilityIdentifier("detail.cards")
                .task(id: scrollTarget) { await scrollToTarget(proxy) }
            }
            .overlay(alignment: .top) { edgeFade }
        }
        .frame(width: 380)
        .frame(maxHeight: .infinity)
        .background(Theme.sheet)
        .clipShape(card)
        .shadow(color: .black.opacity(0.18), radius: 16, y: 4)
    }
}

// MARK: - Summary strip

/// What stays visible when the panel is collapsed: airline, route title, times, countdown and gate.
struct DetailStrip: View {
    var flight: Flight
    var now: Date
    var onGateTap: (String) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let f = flight
        let ph = FlightClock.phase(f, at: now)
        let delay = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
        let tint = Theme.color(for: ph, delay: delay)
        let dayOffset = Fmt.dayOffset(from: f.departure.best, aTZ: f.departure.airport.timeZone, to: f.arrival.best, bTZ: f.arrival.airport.timeZone)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                AirlineBadge(iata: f.airlineIATA, name: f.airlineName, size: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(f.number).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if !f.airlineName.isEmpty {
                        Text(f.airlineName).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                StatusPill(flight: f, now: now)
            }
            RouteCityTitle(flight: f)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { endpoints(f, dayOffset: dayOffset) }
                VStack(alignment: .leading, spacing: 8) { endpoints(f, dayOffset: dayOffset) }
            }
            HStack(alignment: .bottom, spacing: 12) {
                countdown(f, tint: tint)
                Spacer(minLength: 8)
                gateBadge(f, ph)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func endpoints(_ f: Flight, dayOffset: String?) -> some View {
        StripEndpoint(endpoint: f.departure, alignment: .leading, dayOffset: nil)
        Image(systemName: "airplane").foregroundStyle(Theme.route).padding(.top, 10).accessibilityHidden(true)
        StripEndpoint(endpoint: f.arrival, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, dayOffset: dayOffset)
    }

    /// One live line: "Departs in 2h 10m" or "Lands in 1h 05m", counting down.
    @ViewBuilder
    private func countdown(_ f: Flight, tint: Color) -> some View {
        if let m = NextUpCard.nextMilestone(f, now: now) {
            let live = Date.now
            let secs = m.date.timeIntervalSince(live)
            VStack(alignment: .leading, spacing: 0) {
                Text(m.label).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                Group {
                    if secs > 86_400 {
                        Text(NextUpCard.clock(secs)).contrailNumeric(value: NextUpCard.clock(secs), countsDown: true)
                    } else {
                        Text(timerInterval: live...max(m.date, live), pauseTime: nil, countsDown: true, showsHours: true)
                            .contentTransition(.numericText(countsDown: true))
                    }
                }
                .font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(m.spoken(Fmt.spokenDuration(max(0, secs))))
        }
    }

    /// A cancelled flight shows no gate: it would send people to a gate with no plane. Before departure an
    /// unassigned gate still shows as a dash, so people know one is coming.
    static func showsGate(phase: FlightPhase, gate: String?) -> Bool {
        guard phase != .cancelled else { return false }
        return gate != nil || !phase.hasDeparted
    }

    @ViewBuilder
    private func gateBadge(_ f: Flight, _ ph: FlightPhase) -> some View {
        let gate = ph.hasDeparted ? f.arrival.gate : f.departure.gate
        let terminal = ph.hasDeparted ? f.arrival.terminal : f.departure.terminal
        let changedAt = ph.hasDeparted ? nil : f.lastGateChange
        let changed = changedAt.map { now >= $0 && now.timeIntervalSince($0) < 600 } ?? false
        let tap: (() -> Void)? = gate.map { g in { onGateTap(g) } }
        if Self.showsGate(phase: ph, gate: gate) {
            GateBadge(gate: gate, terminal: terminal, size: .regular, changed: changed, action: tap)
                .popoverTip(GateBadgeTip())
        }
    }
}

/// Airport code with large rounded time; the scheduled time is struck through when it has moved.
private struct StripEndpoint: View {
    var endpoint: FlightEndpoint
    var alignment: HorizontalAlignment
    var dayOffset: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let e = endpoint, tz = e.airport.timeZone
        VStack(alignment: alignment, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Fmt.time(e.best, tz: tz))
                    .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(e.delayMinutes >= 15 ? Theme.warn : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .contrailNumeric(value: Fmt.time(e.best, tz: tz))
                if let dayOffset { DayOffsetBadge(offset: dayOffset) }
            }
            HStack(spacing: 5) {
                Text(e.airport.code).font(.subheadline.weight(.semibold)).kerning(0.5)
                if e.hasShifted {
                    Text(Fmt.time(e.scheduled, tz: tz)).font(.caption.monospacedDigit()).strikethrough().foregroundStyle(Theme.muted)
                }
            }
            if let line = detailLine(e) {
                // Wraps at accessibility sizes instead of cutting off the gate.
                Text(line).font(.caption).foregroundStyle(Theme.muted).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(e, tz: tz))
    }

    private func detailLine(_ e: FlightEndpoint) -> String? {
        var parts: [String] = []
        if let t = e.terminal, !t.isEmpty { parts.append(String(localized: "Terminal \(t)")) }
        if let g = e.gate, !g.isEmpty { parts.append(String(localized: "Gate \(g)")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func label(_ e: FlightEndpoint, tz: TimeZone) -> String {
        // "London, LHR, 11:20 AM London time": the zone in words, not "GMT+1".
        let place = e.airport.city.isEmpty ? nil : e.airport.city
        var s = [place, e.airport.code].compactMap { $0 }.joined(separator: ", ") + ", " + Fmt.spokenTime(e.best, tz: tz, place: place)
        if e.hasShifted { s += ", " + String(localized: "originally scheduled \(Fmt.time(e.scheduled, tz: tz))") }
        if let dayOffset { s += ", " + Fmt.spokenOffset(dayOffset) }
        if let d = detailLine(e) { s += ", " + d }
        return s
    }
}
