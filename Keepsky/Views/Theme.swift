import SwiftUI
import UIKit

/// Visual language: the view from a window seat. One accent, the blue of the Keepsky mark, for what you can press and
/// where you are; everything else is ink, grey and white, and colour comes from what a screen shows. Amber, green and
/// red only ever mean something. Routes on a map keep the magenta that flight-management systems use for them.
enum Theme {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    /// Like `dyn`, with stronger values for Increase Contrast (Settings > Accessibility > Display & Text Size).
    static func dyn(_ light: UInt32, _ dark: UInt32, highContrast hiLight: UInt32, _ hiDark: UInt32) -> Color {
        Color(UIColor { t in
            let high = t.accessibilityContrast == .high
            if t.userInterfaceStyle == .dark { return UIColor(hex: high ? hiDark : dark) }
            return UIColor(hex: high ? hiLight : light)
        })
    }

    static let route = dyn(0x1A4CA8, 0x8BB7F0, highContrast: 0x123A86, 0xB4D1F8)
    /// The line of a route on a map: FMS magenta, which no map colour comes near.
    static let mapLine = dyn(0xC2187A, 0xFF4FB8)
    /// The accent for filled buttons and badges that carry white text. The dark `route` is too light for that.
    /// White on this: light 8.1:1, dark 5.6:1.
    static let routeFill = dyn(0x1A4CA8, 0x2E63C6, highContrast: 0x123A86, 0x24509F)
    static let sky = route                          // altitude and live data
    static let ok = dyn(0x17683F, 0x66CF99)
    static let warn = dyn(0x94480A, 0xF1B27A)
    static let bad = dyn(0xB82A2A, 0xFF6B6B)
    static let card = dyn(0xFFFFFF, 0x16181C)
    static let ground = dyn(0xEEF1F5, 0x08090B)
    // Increase Contrast: darker (light mode) or brighter (dark mode) secondary text and dividers.
    static let line = dyn(0xD3D9E1, 0x30353D, highContrast: 0x9AA5B4, 0x5D6878)
    static let muted = dyn(0x566070, 0x98A2B1, highContrast: 0x38424F, 0xC3CCD8)
    /// Gate tile: near-black on light; in dark mode a raised tile with a pale edge (`GateBadge`), so it stands apart
    /// from the cards without the glare of a white block at night. White on it is over 14:1 in both.
    static let gateTile = dyn(0x0C0D0F, 0x262A31)
    static let gateInk = dyn(0xFFFFFF, 0xFFFFFF)

    static func color(for phase: FlightPhase, delay: Int) -> Color {
        switch phase {
        case .cancelled, .diverted: return bad
        case .enRoute, .taxiOut, .landed: return sky
        case .boarding, .gateClosed: return route
        case .arrived: return delay >= 15 ? warn : ok
        default: return delay >= 15 ? warn : ok
        }
    }

    static func rating(_ r: ConnectionPlan.Rating) -> Color {
        switch r { case .relaxed: return ok; case .normal: return sky; case .tight: return warn; case .risky: return bad }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - Components

struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Label(title, systemImage: systemImage ?? "circle")
                    .textCase(.uppercase)
                    .font(.caption.weight(.semibold))
                    .kerning(0.8)
                    .foregroundStyle(Theme.muted)
                    .labelStyle(.titleAndIcon)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHeading(.h2)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct StatusPill: View {
    var flight: Flight
    var now: Date = .now
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    static func symbol(for ph: FlightPhase) -> String {
        switch ph {
        case .scheduled, .checkIn, .boarding, .gateClosed, .taxiOut, .unknown: return "airplane.departure"
        case .enRoute: return "airplane"
        case .landed, .arrived: return "airplane.arrival"
        case .cancelled: return "xmark.circle"
        case .diverted: return "arrow.triangle.turn.up.right.diamond"
        }
    }

    /// Symbol that also carries lateness, so a delay is never shown by colour alone.
    static func symbol(for ph: FlightPhase, delay: Int) -> String {
        if delay >= 15 && (ph == .scheduled || ph == .checkIn || ph == .unknown) { return "clock.badge.exclamationmark" }
        if delay < 15 && (ph == .scheduled || ph == .checkIn) { return "checkmark.circle" }
        return symbol(for: ph)
    }

    /// What VoiceOver says for the pill: the same status with the delay in words ("25 minutes late", not "25m late").
    static func spokenText(phase ph: FlightPhase, delay d: Int) -> String {
        switch ph {
        case .scheduled, .checkIn: return d >= 5 ? Fmt.spokenDelay(d) : (ph == .checkIn ? String(localized: "Check-in open") : String(localized: "On time"))
        case .arrived: return d >= 5 ? String(localized: "Arrived \(Fmt.spokenDelay(d))", comment: "Argument is a delay such as 25m late") : String(localized: "Arrived on time")
        default: return ph.label
        }
    }

    var body: some View {
        let ph = FlightClock.phase(flight, at: now)
        let d = ph.hasDeparted ? flight.arrival.delayMinutes : flight.departure.delayMinutes
        let text: String = {
            switch ph {
            case .scheduled, .checkIn: return d >= 5 ? Fmt.delay(d) : (ph == .checkIn ? String(localized: "Check-in open") : String(localized: "On time"))
            case .arrived: return d >= 5 ? String(localized: "Arrived \(Fmt.delay(d))", comment: "Argument is a delay such as 25m late") : String(localized: "Arrived on time")
            default: return ph.label
            }
        }()
        let tint = Theme.color(for: ph, delay: d)
        let boarding = ph == .boarding || ph == .gateClosed
        HStack(spacing: 4) {
            // At accessibility text sizes the words matter more than the symbol, so the symbol steps aside.
            if !typeSize.isAccessibilitySize {
                Image(systemName: StatusPill.symbol(for: ph, delay: d))
                    .font(.caption2.weight(.bold))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.pulse, isActive: boarding && !reduceMotion && !ScreenshotScenario.calmMotion)
                    // One bounce when the phase changes (boarding, departed, landed); never under Reduce Motion.
                    .symbolEffect(.bounce, value: MotionPlan.phaseEffectKey(ph, reduceMotion: reduceMotion))
            }
            // One line always: a pill that breaks "In the air" one word per line is harder to read than a smaller one.
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10).padding(.vertical, 4)
        .foregroundStyle(tint)
        .background(tint.opacity(0.14), in: Capsule())
        .layoutPriority(1)
        .keepskyAnimation(Theme.Motion.snappy, value: text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status: \(StatusPill.spokenText(phase: ph, delay: d))")
    }
}

struct KeyValue: View {
    var key: String
    var value: String
    var mono = false
    /// What VoiceOver says for the value when the shown text is an abbreviation ("2h 05m", "GMT+1", "kt").
    var spoken: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(.caption).foregroundStyle(Theme.muted)
            Text(value).font(mono ? .body.monospacedDigit().weight(.semibold) : .body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(key)
        // A bare dash means "no value"; VoiceOver would read the dash itself.
        .accessibilityValue(spoken ?? (value == "\u{2014}" || value == "-" ? String(localized: "Not available") : value))
    }
}

struct RouteProgressBar: View {
    var flight: Flight
    var now: Date
    var compact = false

    var body: some View {
        let p = FlightClock.gateProgress(flight, at: now)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(height: compact ? 3 : 4)
                Capsule().fill(Theme.route).frame(width: max(0, geo.size.width * p), height: compact ? 3 : 4)
                Image(systemName: "airplane")
                    .font(compact ? .caption2 : .footnote)
                    .foregroundStyle(Theme.route)
                    .offset(x: min(max(0, geo.size.width * p - 8), geo.size.width - 16))
                    .accessibilityHidden(true)
            }
            .frame(maxHeight: .infinity)
            .keepskyAnimation(Theme.Motion.smooth, value: p)
        }
        .frame(height: compact ? 12 : 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flight progress")
        .accessibilityValue("\(Int((min(max(p, 0), 1) * 100).rounded())) percent of the way")
    }
}

struct DemoBadge: View {
    var body: some View {
        Text("DEMO")
            .font(.caption2.weight(.bold)).kerning(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(Theme.warn)
            .overlay(Capsule().stroke(Theme.warn, lineWidth: 1))
            .accessibilityLabel("Demo data")
    }
}

// MARK: - Motion tokens

extension Theme {
    /// Springs shared by every screen. Always pass them through `Motion.resolve` (or `.keepskyAnimation`)
    /// so Reduce Motion swaps them for a short fade.
    enum Motion {
        /// Taps, toggles, pills, small state changes.
        static let snappy = Animation.spring(response: 0.32, dampingFraction: 0.86)
        /// Cards appearing, progress, camera moves.
        static let smooth = Animation.spring(response: 0.5, dampingFraction: 0.9)
        /// Success moments: flight added, landed.
        static let bouncy = Animation.spring(response: 0.45, dampingFraction: 0.7)
        /// Sheets, cards and banners sliding in or out: settles quickly with no visible overshoot.
        static let sheet = Animation.spring(response: 0.42, dampingFraction: 0.88)
        /// Opacity-led replacement used when Reduce Motion is on.
        static let reduced = Animation.easeInOut(duration: 0.2)

        /// `smooth` delayed by 0.04 s per index, index capped at 8 (`MotionPlan.staggerDelay`).
        static func stagger(_ index: Int) -> Animation {
            smooth.delay(MotionPlan.staggerDelay(index))
        }

        static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
            reduceMotion ? reduced : animation
        }
    }
}

extension Flight {
    /// When a value of one of these kinds last changed, from the change log.
    func lastChange(of kinds: Set<FlightEvent.Kind>) -> Date? {
        events.filter { kinds.contains($0.kind) }.map(\.date).max()
    }

    var lastTimeChange: Date? { lastChange(of: [.delay, .earlier]) }
    var lastGateChange: Date? { lastChange(of: [.gateChange]) }
    var lastTerminalChange: Date? { lastChange(of: [.terminalChange]) }
}

// MARK: - Motion modifiers

private struct KeepskyAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var animation: Animation
    var value: V

    func body(content: Content) -> some View {
        content.animation(Theme.Motion.resolve(animation, reduceMotion: reduceMotion), value: value)
    }
}

private struct KeepskyNumericModifier<V: Equatable>: ViewModifier {
    var value: V
    var countsDown: Bool

    func body(content: Content) -> some View {
        content
            .contentTransition(.numericText(countsDown: countsDown))
            .modifier(KeepskyAnimationModifier(animation: Theme.Motion.smooth, value: value))
    }
}

private struct ChangedHighlightModifier: ViewModifier {
    var since: Date?
    var now: Date

    /// 1 right after the change, fading to 0 over ten minutes.
    private var strength: Double {
        guard let since else { return 0 }
        let elapsed = now.timeIntervalSince(since)
        guard elapsed >= 0, elapsed < 600 else { return 0 }
        return (1 - elapsed / 600).rounded(toPlaces: 2)
    }

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.warn.opacity(0.24 * strength))
            )
            .padding(.horizontal, -4)
            .modifier(KeepskyAnimationModifier(animation: Theme.Motion.smooth, value: strength))
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let m = pow(10.0, Double(places))
        return (self * m).rounded() / m
    }
}

private struct ZoomSourceModifier<ID: Hashable>: ViewModifier {
    var id: ID
    var namespace: Namespace.ID
    var isEnabled: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            if isEnabled {
                content.matchedTransitionSource(id: id, in: namespace)
            } else {
                content
            }
        } else {
            content
        }
    }
}

private struct ZoomDestinationModifier<ID: Hashable>: ViewModifier {
    var id: ID
    var namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

private struct EdgeFadeModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.scrollTransition { view, phase in
                view
                    .opacity(phase.isIdentity ? 1 : 0.55)
                    .scaleEffect(phase.isIdentity ? 1 : 0.96)
            }
        }
    }
}

extension View {
    /// Animates with a Theme.Motion token, swapped for a short fade under Reduce Motion.
    func keepskyAnimation<V: Equatable>(_ animation: Animation = Theme.Motion.smooth, value: V) -> some View {
        modifier(KeepskyAnimationModifier(animation: animation, value: value))
    }

    /// Digits roll when `value` changes. Pair the Text with `.monospacedDigit()` at the call site.
    func keepskyNumeric<V: Equatable>(value: V, countsDown: Bool = false) -> some View {
        modifier(KeepskyNumericModifier(value: value, countsDown: countsDown))
    }

    /// Amber "changed" tint that fades out over ten minutes after `since`.
    func changedHighlight(since: Date?, now: Date) -> some View {
        modifier(ChangedHighlightModifier(since: since, now: now))
    }

    /// iOS 18+: this view is the origin of a zoom transition. No-op on iOS 17.
    func zoomSource<ID: Hashable>(id: ID, namespace: Namespace.ID, isEnabled: Bool = true) -> some View {
        modifier(ZoomSourceModifier(id: id, namespace: namespace, isEnabled: isEnabled))
    }

    /// iOS 18+: the pushed screen zooms from its source. No-op on iOS 17.
    func zoomDestination<ID: Hashable>(id: ID, namespace: Namespace.ID) -> some View {
        modifier(ZoomDestinationModifier(id: id, namespace: namespace))
    }

    /// Slight scale and fade near the scroll edges.
    func edgeFade() -> some View {
        modifier(EdgeFadeModifier())
    }
}

// MARK: - Reusable pieces

/// Gate / terminal value: a new value pushes the old one out from the bottom.
struct BoardText: View {
    var text: String
    var changedAt: Date?
    var now: Date
    var font: Font = .caption.weight(.semibold)
    var color: Color = .primary

    var body: some View {
        ZStack {
            Text(text)
                .id(text)
                .transition(.push(from: .bottom))
        }
        .font(font)
        .foregroundStyle(color)
        .clipped()
        .keepskyAnimation(Theme.Motion.snappy, value: text)
        .changedHighlight(since: changedAt, now: now)
    }
}

/// Expanding ring. Loops only while `active`; static otherwise.
struct PulseRing: View {
    var color: Color
    var active: Bool
    var filled = false
    @State var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if filled {
                Circle().fill(color.opacity(0.35))
            } else {
                Circle().stroke(color, lineWidth: 2)
            }
        }
        .scaleEffect(on ? 2.0 : 1.0)
        .opacity(on ? 0 : 0.8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { update(active) }
        .onChange(of: active) { _, newValue in update(newValue) }
        .onChange(of: reduceMotion) { _, _ in update(active) }
    }

    private func update(_ isActive: Bool) {
        // Callers already pass `active: ... && !reduceMotion`; this also stops a running loop when the setting changes.
        if isActive && !reduceMotion && !ScreenshotScenario.calmMotion {
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { on = true }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { on = false }
        }
    }
}

/// Large symbol and one sentence. The symbol's variable colour runs only without Reduce Motion.
struct EmptyStateView: View {
    var symbol: String
    var title: String
    var message: String
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) var symbolSize: CGFloat = 52

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .regular))
                .foregroundStyle(Theme.route)
                .symbolEffect(.variableColor.iterative, isActive: !reduceMotion && !ScreenshotScenario.calmMotion)
                .accessibilityHidden(true)
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Text whose number counts between values (animate by changing `value` inside an animation).
struct CountingText: View, Animatable {
    var value: Double
    var format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { Text(format(value)) }
}

// MARK: - Scaled display type

/// SF Pro Rounded at a display size that still follows Dynamic Type (`.system(size:)` alone never scales).
private struct ScaledRoundedFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    var weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: .rounded))
    }
}

extension View {
    /// Rounded display type: `size` at the default text size, scaled with Dynamic Type like `style`.
    func scaledRoundedFont(_ size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle = .largeTitle) -> some View {
        modifier(ScaledRoundedFont(size: size, weight: weight, relativeTo: style))
    }
}

// MARK: - Liquid Glass

private struct KeepskyGlassModifier<S: Shape>: ViewModifier {
    var shape: S
    var interactive: Bool
    var tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            // Opaque under Reduce Transparency and Increase Contrast: text on glass over a busy map can be hard to read.
            content
                .background(Theme.card, in: shape)
                .overlay(shape.stroke(contrast == .increased ? Theme.muted : Theme.line, lineWidth: contrast == .increased ? 1 : 0.5))
        } else if #available(iOS 26.0, *) {
            let base: Glass = .regular
            let tinted: Glass = tint.map { base.tint($0) } ?? base
            content.glassEffect(interactive ? tinted.interactive() : tinted, in: shape)
        } else {
            content
                .background(.thinMaterial, in: shape)
                .overlay(shape.stroke(Theme.line, lineWidth: 0.5))
        }
    }
}

extension View {
    /// Liquid Glass on iOS 26+, thin material with a hairline below. Opaque card under Reduce Transparency.
    /// For the control layer only (floating buttons, pills, snackbars), never for list rows or cards.
    func keepskyGlass<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(KeepskyGlassModifier(shape: shape, interactive: interactive, tint: tint))
    }

    func keepskyGlass() -> some View {
        keepskyGlass(in: Capsule())
    }
}

/// Groups adjacent glass controls so they blend and render together (iOS 26+); plain content below.
struct KeepskyGlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

// MARK: - Filter chips

/// The one filter chip used across the app (print gallery, airport guide, sky filters, trending posts): a capsule
/// with an optional symbol and count. Picked: a soft magenta fill and a magenta edge, the count in magenta.
/// Callers add their own accessibility label, hint and identifier after it.
struct FilterChip: View {
    var title: String
    var systemImage: String? = nil
    var count: Int? = nil
    /// Colour for the symbol (aircraft in cyan, airports in magenta); muted when nil.
    var symbolTint: Color? = nil
    /// Airport codes and aircraft families in the heavy rounded type.
    var codeStyle = false
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(symbolTint ?? (selected ? Color.primary : Theme.muted))
                        .accessibilityHidden(true)
                }
                Text(verbatim: title)
                    .font(codeStyle ? Font.system(.subheadline, design: .rounded).weight(.heavy) : Font.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                if let count {
                    Text(verbatim: Fmt.number(Double(count)))
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .foregroundStyle(selected ? Theme.route : Theme.muted)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            // 12%: the magenta count on it stays at 4.6:1 or more in light mode (5.1:1 in dark).
            .background(selected ? Theme.route.opacity(0.12) : Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Theme.route : Theme.line, lineWidth: selected ? 1.5 : 1))
            // A full-height touch target round the smaller capsule.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .keepskyAnimation(Theme.Motion.snappy, value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    /// For a horizontal row of chips inside content padded by `inset`: the row runs to the screen edge and scrolls
    /// there, while its first and last chips still line up with the content.
    func chipRowBleed(_ inset: CGFloat = 16) -> some View {
        self
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .padding(.horizontal, -inset)
    }
}

// MARK: - Gate badge

/// Solid high-contrast gate tile: "GATE" over a heavy monospaced number, optional terminal segment.
struct GateBadge: View {
    enum Size { case compact, regular, hero }

    var gate: String?
    var terminal: String?
    var size: Size = .regular
    var changed = false
    var action: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption) private var compactNumber: CGFloat = 17
    @ScaledMetric(relativeTo: .title2) private var regularNumber: CGFloat = 26
    @ScaledMetric(relativeTo: .largeTitle) private var heroNumber: CGFloat = 44

    init(gate: String?, terminal: String? = nil, size: Size = .regular, changed: Bool = false, action: (() -> Void)? = nil) {
        self.gate = gate
        self.terminal = terminal
        self.size = size
        self.changed = changed
        self.action = action
    }

    /// True for ten minutes after a gate change.
    static func isRecent(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        let e = now.timeIntervalSince(date)
        return e >= 0 && e < 600
    }

    private var numberSize: CGFloat {
        switch size { case .compact: return compactNumber; case .regular: return regularNumber; case .hero: return heroNumber }
    }
    private var labelSize: CGFloat { max(9, numberSize * 0.34) }
    private var pad: CGFloat { size == .compact ? 6 : (size == .regular ? 8 : 12) }
    private var corner: CGFloat { size == .compact ? 8 : 12 }

    private var shownGate: String { (gate?.isEmpty == false ? gate : nil) ?? "\u{2014}" }

    private var spoken: String {
        guard let gate, !gate.isEmpty else { return String(localized: "Gate not yet assigned") }
        let base = (terminal?.isEmpty == false) ? String(localized: "Gate \(gate), terminal \(terminal ?? "")") : String(localized: "Gate \(gate)")
        // The amber ring and the bounce are visual only, so say it too.
        return changed ? String(localized: "\(base), just changed", comment: "VoiceOver: a gate that changed in the last few minutes, e.g. Gate B32, just changed") : base
    }

    private var tile: some View {
        HStack(spacing: 0) {
            if let terminal, !terminal.isEmpty {
                VStack(spacing: 0) {
                    Text("TERM").font(.system(size: labelSize * 0.85, weight: .bold, design: .rounded)).kerning(0.6)
                        .opacity(0.75)
                    Text(terminal).font(.system(size: numberSize * 0.6, weight: .heavy, design: .rounded))
                }
                .padding(.trailing, pad)
                // A fixed height: a bare Rectangle is flexible and would stretch the tile to fill whatever height it is offered.
                Rectangle().fill(Theme.gateInk.opacity(0.35)).frame(width: 1, height: numberSize * 1.3)
                    .padding(.trailing, pad)
            }
            VStack(spacing: 0) {
                Text("GATE").font(.system(size: labelSize, weight: .bold, design: .rounded)).kerning(1.2)
                    .opacity(0.75)
                Text(shownGate)
                    .font(.system(size: numberSize, weight: .heavy, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.6).lineLimit(1)
            }
        }
        .foregroundStyle(Theme.gateInk)
        .padding(.horizontal, pad + 2).padding(.vertical, pad - 2)
        .background(Theme.gateTile, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
        // Dark mode: a cyan edge lifts the navy tile off the card.
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(Theme.sky.opacity(colorScheme == .dark ? 0.7 : 0), lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: corner + 2, style: .continuous)
                .stroke(Theme.warn, lineWidth: 3)
                .padding(-3)
                .opacity(changed ? 1 : 0)
        )
        .phaseAnimator(changed && !reduceMotion ? [1.0, 1.08, 1.0] : [1.0], trigger: changed ? shownGate : nil) { view, scale in
            view.scaleEffect(scale)
        } animation: { _ in Theme.Motion.bouncy }
        .keepskyAnimation(Theme.Motion.snappy, value: shownGate)
        .sensoryFeedback(.warning, trigger: shownGate) { old, new in changed && old != new }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    var body: some View {
        if let action {
            Button(action: action) {
                tile.frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel(spoken)
            .accessibilityHint(String(localized: "Shows the gate on the map"))
        } else {
            tile
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
        }
    }
}
