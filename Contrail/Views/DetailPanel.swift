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

    func height(_ d: DetailDetent) -> CGFloat {
        let lo = strip + bottomInset
        let mid = max(available * 0.5 + bottomInset, lo + 120)
        let hi = max(available + bottomInset, mid + 120)
        switch d {
        case .collapsed: return lo
        case .half: return mid
        case .full: return hi
        }
    }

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

    private static var scrollSpace: String { "detailPanelScroll" }

    var body: some View {
        if sidebar { sidebarBody } else { sheetBody }
    }

    // MARK: Bottom panel

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 28, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 28, style: .continuous)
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
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                grabber
                    .popoverTip(DetailPanelTip())
                strip
            }
            .background(GeometryReader { g in Color.clear.preference(key: StripHeightKey.self, value: g.size.height) })
            .background(Theme.card)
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

            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    GeometryReader { g in
                        Color.clear.preference(key: ScrollTopKey.self, value: g.frame(in: .named(Self.scrollSpace)).minY)
                    }
                    .frame(height: 0)
                    content
                }
            }
            .coordinateSpace(.named(Self.scrollSpace))
            .onPreferenceChange(ScrollTopKey.self) { y in
                let top = y >= -1
                if top != atTop { atTop = top }
            }
            // Only the full detent scrolls; below it a drag moves the panel instead.
            .scrollDisabled(detent != .full || ownsDrag)
            .simultaneousGesture(panelDrag(fromContent: true))
            .accessibilityHidden(detent == .collapsed)
        }
        .onPreferenceChange(StripHeightKey.self) { onStripHeight($0) }
        .frame(height: hi, alignment: .top)
        .clipShape(shape)
        .background(alignment: .top) {
            shape.fill(Theme.ground)
                .shadow(color: .black.opacity(0.16), radius: 14, y: -3)
                .padding(.bottom, -120)
        }
        .offset(y: hi - visible)
        .sensoryFeedback(.selection, trigger: detent)
    }

    private var grabber: some View {
        Capsule().fill(Theme.muted.opacity(0.5))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .contentShape(Rectangle())
            .onTapGesture { move(to: detent == .full ? .half : detent.stepped(1)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Flight details panel")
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

    // MARK: Sidebar

    private var sidebarBody: some View {
        let card = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return VStack(spacing: 0) {
            strip.background(Theme.card)
            Divider()
            ScrollView { content }
        }
        .frame(width: 380)
        .frame(maxHeight: .infinity)
        .background(Theme.ground)
        .clipShape(card)
        .shadow(color: .black.opacity(0.18), radius: 16, y: 4)
    }
}

// MARK: - Summary strip

/// What stays visible when the panel is collapsed: state, route with best times, countdown and gate.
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(f.statusLine(now: now))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(2)
                    .contrailAnimation(Theme.Motion.snappy, value: f.statusLine(now: now))
                Spacer(minLength: 8)
                Text(f.number).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) { endpoints(f) }
                VStack(alignment: .leading, spacing: 6) { endpoints(f) }
            }
            .accessibilityElement(children: .combine)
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
    private func endpoints(_ f: Flight) -> some View {
        StripEndpoint(endpoint: f.departure, alignment: .leading)
        Image(systemName: "airplane").foregroundStyle(Theme.route).accessibilityHidden(true)
        StripEndpoint(endpoint: f.arrival, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
    }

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
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(m.spoken(Fmt.spokenDuration(max(0, secs))))
        }
    }

    @ViewBuilder
    private func gateBadge(_ f: Flight, _ ph: FlightPhase) -> some View {
        let gate = ph.hasDeparted ? f.arrival.gate : f.departure.gate
        let terminal = ph.hasDeparted ? f.arrival.terminal : f.departure.terminal
        let changedAt = ph.hasDeparted ? nil : f.lastGateChange
        let changed = changedAt.map { now >= $0 && now.timeIntervalSince($0) < 600 } ?? false
        let tap: (() -> Void)? = gate.map { g in { onGateTap(g) } }
        if gate != nil || (!ph.hasDeparted && ph != .cancelled) {
            GateBadge(gate: gate, terminal: terminal, size: .regular, changed: changed, action: tap)
                .popoverTip(GateBadgeTip())
        }
    }
}

/// Airport code with its best time; the scheduled time is struck through when it has moved.
private struct StripEndpoint: View {
    var endpoint: FlightEndpoint
    var alignment: HorizontalAlignment

    var body: some View {
        let e = endpoint, tz = e.airport.timeZone
        VStack(alignment: alignment, spacing: 0) {
            Text(e.airport.code).font(.system(.title2, design: .rounded).weight(.bold)).lineLimit(1)
            HStack(spacing: 5) {
                if e.hasShifted {
                    Text(Fmt.time(e.scheduled, tz: tz)).font(.caption.monospacedDigit()).strikethrough().foregroundStyle(Theme.muted)
                }
                Text(Fmt.time(e.best, tz: tz)).font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(e.delayMinutes >= 15 ? Theme.warn : .primary)
                    .contrailNumeric(value: Fmt.time(e.best, tz: tz))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(e.hasShifted
            ? "\(e.airport.code), \(Fmt.timeWithZone(e.best, tz: tz)), " + String(localized: "originally scheduled \(Fmt.time(e.scheduled, tz: tz))")
            : "\(e.airport.code), \(Fmt.timeWithZone(e.best, tz: tz))")
    }
}
