import SwiftUI

// MARK: - Pure motion choices

/// The decisions behind Contrail's motion, kept pure so tests can pin them down: which token a change of phase gets,
/// when a moment is celebrated, how lists stagger in, and the geometry of the hero arc. Views read these; the springs
/// themselves stay in `Theme.Motion`.
enum MotionPlan {
    /// The `Theme.Motion` tokens by name, so the choice can be compared in tests (`Animation` values cannot).
    enum Token: String, CaseIterable {
        case snappy, smooth, bouncy, sheet, reduced

        var animation: Animation {
            switch self {
            case .snappy: return Theme.Motion.snappy
            case .smooth: return Theme.Motion.smooth
            case .bouncy: return Theme.Motion.bouncy
            case .sheet: return Theme.Motion.sheet
            case .reduced: return Theme.Motion.reduced
            }
        }
    }

    /// Reduce Motion swaps every token for the short opacity-led fade.
    static func resolve(_ token: Token, reduceMotion: Bool) -> Token { reduceMotion ? .reduced : token }

    /// Spring for a change of phase. Touchdown lands with a small bounce; bad news (cancelled, diverted) arrives firmly
    /// and never bounces; taxi, climb and arrival glide; everything on the ground stays snappy.
    static func token(forPhaseChange from: FlightPhase?, to: FlightPhase) -> Token {
        guard let from, from != to else { return .snappy }
        if celebrates(from: from, to: to) { return .bouncy }
        switch to {
        case .cancelled, .diverted: return .snappy
        case .taxiOut, .enRoute, .landed, .arrived: return .smooth
        default: return .snappy
        }
    }

    /// True only for a touchdown seen live: the flight was moving (taxiing out or in the air) and is now down.
    /// Opening a flight that has already landed celebrates nothing, and landed -> arrived does not celebrate twice.
    static func celebrates(from: FlightPhase?, to: FlightPhase) -> Bool {
        guard let from, to == .landed || to == .arrived else { return false }
        return from == .taxiOut || from == .enRoute
    }

    /// Value that drives the status symbol's one-shot bounce. Nil under Reduce Motion, so the bounce never fires.
    static func phaseEffectKey(_ phase: FlightPhase, reduceMotion: Bool) -> FlightPhase? {
        reduceMotion ? nil : phase
    }

    // MARK: Lists

    /// Rows after this one appear together with it, so a long list is never slow to fill in.
    static let staggerCap = 8
    /// Seconds between consecutive rows.
    static let staggerStep = 0.04

    static func staggerDelay(_ index: Int) -> Double {
        staggerStep * Double(min(max(index, 0), staggerCap))
    }

    /// How far a row rises as it appears; zero under Reduce Motion (it only fades).
    static func appearLift(reduceMotion: Bool) -> CGFloat { reduceMotion ? 0 : 10 }

    /// Seconds after a list first shows during which rows stagger in. Rows that appear later (scrolling, refreshes)
    /// show at once, so nothing animates while the person scrolls.
    static let introWindow: TimeInterval = 0.9

    // MARK: Loops

    /// Shimmer and the refresh plane loop only while there is something to wait for, and never under Reduce Motion.
    static func loops(active: Bool, reduceMotion: Bool) -> Bool { active && !reduceMotion }

    // MARK: Landed celebration

    /// The three beats of the landed glow. It starts and ends invisible, so the return to `rest` shows nothing.
    enum Celebration: CaseIterable {
        case rest, glow, spread

        var opacity: Double {
            switch self { case .rest: return 0; case .glow: return 0.9; case .spread: return 0 }
        }

        /// Scale of the glow ring; held at 1 under Reduce Motion so it only fades.
        func scale(reduceMotion: Bool) -> CGFloat {
            if reduceMotion { return 1 }
            switch self { case .rest: return 0.98; case .glow: return 1.0; case .spread: return 1.05 }
        }

        func animation(reduceMotion: Bool) -> Animation {
            if reduceMotion { return Theme.Motion.reduced }
            switch self {
            case .rest: return .easeOut(duration: 0.01)
            case .glow: return Theme.Motion.bouncy
            case .spread: return .easeOut(duration: 0.9)
            }
        }
    }

    // MARK: Hero arc

    /// Progress clamped to 0...1, with NaN as 0.
    static func clamp(_ p: Double) -> Double {
        guard p.isFinite else { return p == .infinity ? 1 : 0 }
        return min(max(p, 0), 1)
    }

    /// Point at parameter `t` on the hero arc: a quadratic curve from the bottom-left to the bottom-right of `size`,
    /// touching the top edge halfway. With the control point one height above the top, x = w·t and y = h·(1 − 2t)².
    static func arcPoint(_ t: Double, in size: CGSize) -> CGPoint {
        let k = clamp(t)
        let d = 1 - 2 * k
        return CGPoint(x: Double(size.width) * k, y: Double(size.height) * d * d)
    }

    /// Direction of travel at `t`, in radians, measured like `rotationEffect` (0 points right, positive turns clockwise).
    static func arcAngle(_ t: Double, in size: CGSize) -> Double {
        let k = clamp(t)
        let dx = Double(size.width)
        let dy = -4 * Double(size.height) * (1 - 2 * k)
        if dx == 0 && dy == 0 { return 0 }
        return atan2(dy, dx)
    }

    /// Length of the arc from 0 to `t`, by sampling (accurate to well under a point at card sizes).
    static func arcLength(to t: Double, in size: CGSize, samples: Int = 64) -> Double {
        let k = clamp(t)
        guard k > 0, samples > 0 else { return 0 }
        var length = 0.0
        var prev = arcPoint(0, in: size)
        for i in 1...samples {
            let p = arcPoint(k * Double(i) / Double(samples), in: size)
            length += hypot(Double(p.x - prev.x), Double(p.y - prev.y))
            prev = p
        }
        return length
    }

    /// Curve parameter at which `fraction` of the arc's length has been covered. `trim(to:)` cuts a path by length,
    /// so the plane sits exactly at the tip of the flown line instead of drifting ahead of it near the ends.
    static func arcParameter(forFraction fraction: Double, in size: CGSize) -> Double {
        let f = clamp(fraction)
        let total = arcLength(to: 1, in: size)
        guard total > 0, f > 0 else { return 0 }
        guard f < 1 else { return 1 }
        let target = total * f
        var lo = 0.0, hi = 1.0
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if arcLength(to: mid, in: size, samples: 32) < target { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}

// MARK: - Hero arc

/// The arc the hero cards draw between the two airports. Matches `MotionPlan.arcPoint`.
struct FlightArcShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height))
        return p
    }
}

/// Route progress as a plane gliding along an arc: dashed ahead, solid behind. The plane follows the curve (and turns
/// with it) when progress changes, using `smooth`; under Reduce Motion it moves with the short fade instead.
/// It animates only when the progress value changes, so it costs nothing between updates.
struct FlightArcProgress: View {
    var flight: Flight
    var now: Date
    var tint: Color = Theme.route
    var track: Color = Theme.line
    @ScaledMetric(relativeTo: .footnote) private var planeSize: CGFloat = 16

    var body: some View {
        let p = MotionPlan.clamp(FlightClock.gateProgress(flight, at: now))
        ArcProgressTrack(progress: p, tint: tint, track: track, planeSize: planeSize)
            .frame(height: 26 + planeSize)
            .contrailAnimation(Theme.Motion.smooth, value: p)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Flight progress")
            .accessibilityValue("\(Int((p * 100).rounded())) percent of the way")
    }
}

private struct ArcProgressTrack: View, Animatable {
    var progress: Double
    var tint: Color
    var track: Color
    var planeSize: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let inset = planeSize / 2 + 2
            let size = CGSize(width: max(1, geo.size.width - inset * 2), height: max(1, geo.size.height - inset * 2))
            let t = MotionPlan.arcParameter(forFraction: progress, in: size)
            let point = MotionPlan.arcPoint(t, in: size)
            let angle = MotionPlan.arcAngle(t, in: size)
            ZStack(alignment: .topLeading) {
                FlightArcShape()
                    .stroke(track, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 5]))
                    .frame(width: size.width, height: size.height)
                    .offset(x: inset, y: inset)
                FlightArcShape()
                    .trim(from: 0, to: progress)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .frame(width: size.width, height: size.height)
                    .offset(x: inset, y: inset)
                Circle().fill(tint)
                    .frame(width: 6, height: 6)
                    .offset(x: inset - 3, y: inset + size.height - 3)
                Circle().fill(progress >= 1 ? tint : track)
                    .frame(width: 6, height: 6)
                    .offset(x: inset + size.width - 3, y: inset + size.height - 3)
                Image(systemName: "airplane")
                    .font(.system(size: planeSize, weight: .semibold))
                    .foregroundStyle(tint)
                    .rotationEffect(.radians(angle))
                    .frame(width: planeSize + 4, height: planeSize + 4)
                    .offset(x: inset + point.x - (planeSize + 4) / 2, y: inset + point.y - (planeSize + 4) / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Staggered appearance

private struct StaggeredAppear: ViewModifier {
    var index: Int
    var active: Bool
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let visible = shown || !active
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : MotionPlan.appearLift(reduceMotion: reduceMotion))
            .animation(Theme.Motion.resolve(Theme.Motion.stagger(index), reduceMotion: reduceMotion), value: shown)
            .onAppear { if active { shown = true } }
    }
}

// MARK: - Loading shimmer

/// Placeholder rows for a lookup in flight: the shape of the answer, with a soft light sweeping across while it loads.
/// The sweep runs only while this is on screen and stops under Reduce Motion (the rows then just sit dimmed).
struct LookupSkeleton: View {
    var rows = 2
    /// Already localized; read by VoiceOver in place of the shapes.
    var label: String
    @State private var sweep = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let loops = MotionPlan.loops(active: true, reduceMotion: reduceMotion)
        bars(Theme.line)
            .overlay {
                if loops {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, Color.white.opacity(0.5), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.5)
                            .offset(x: sweep ? geo.size.width : -geo.size.width * 0.5)
                    }
                    .mask { bars(.black) }
                    .allowsHitTesting(false)
                }
            }
            .opacity(loops ? 1 : 0.7)
            .onAppear {
                guard loops else { return }
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { sweep = true }
            }
            .onDisappear { sweep = false }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }

    private func bars(_ fill: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<max(rows, 1), id: \.self) { i in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill).frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 7) {
                        Capsule().fill(fill).frame(width: i % 2 == 0 ? 150 : 120, height: 12)
                        Capsule().fill(fill).frame(width: i % 2 == 0 ? 200 : 170, height: 9)
                        Capsule().fill(fill).frame(width: 96, height: 8)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Refresh plane

/// Small plane taking off on repeat while flights refresh, in place of a spinner. Under Reduce Motion it is the
/// standard spinner. The loop exists only while this view is shown (that is, while refreshing).
struct RefreshPlane: View {
    @State private var fly = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if MotionPlan.loops(active: true, reduceMotion: reduceMotion) {
                Image(systemName: "airplane")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Theme.route)
                    .rotationEffect(.degrees(-22))
                    .offset(x: fly ? 16 : -10, y: fly ? -7 : 3)
                    .opacity(fly ? 0 : 1)
                    .onAppear {
                        withAnimation(.easeIn(duration: 1.1).repeatForever(autoreverses: false)) { fly = true }
                    }
                    .onDisappear { fly = false }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: 32, height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Refreshing flights")
    }
}

// MARK: - Landed celebration

private struct LandedCelebration: ViewModifier {
    var phase: FlightPhase
    var tint: Color
    var cornerRadius: CGFloat
    @State private var burst = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(tint, lineWidth: 3)
                    .shadow(color: tint.opacity(0.6), radius: 10)
                    .phaseAnimator(MotionPlan.Celebration.allCases, trigger: burst) { view, step in
                        view
                            .opacity(step.opacity)
                            .scaleEffect(step.scale(reduceMotion: reduceMotion))
                    } animation: { step in
                        step.animation(reduceMotion: reduceMotion)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .sensoryFeedback(.success, trigger: burst)
            .onChange(of: phase) { old, new in
                if MotionPlan.celebrates(from: old, to: new) { burst += 1 }
            }
    }
}

// MARK: - Phase changes

/// Animates whatever changes with the phase using the token `MotionPlan` picks for that change. `settled` is the phase
/// on screen before this update (it catches up right after), so the choice sees where the flight came from.
private struct PhaseChangeAnimation: ViewModifier {
    var phase: FlightPhase
    @State private var settled: FlightPhase?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let token = MotionPlan.resolve(MotionPlan.token(forPhaseChange: settled, to: phase), reduceMotion: reduceMotion)
        content
            .animation(token.animation, value: phase)
            .onAppear { settled = phase }
            .onChange(of: phase) { _, new in settled = new }
    }
}

// MARK: - Modifiers

extension View {
    /// Fades (and, without Reduce Motion, lifts) the view in on first appearance, `index` steps after the first row.
    /// Pass `active: false` once the list has settled so rows scrolled into view later just appear.
    func staggeredAppear(_ index: Int, active: Bool = true) -> some View {
        modifier(StaggeredAppear(index: index, active: active))
    }

    /// Phase changes (boarding, departed, landed) animate with the spring chosen for that change.
    func phaseChangeAnimation(_ phase: FlightPhase) -> some View {
        modifier(PhaseChangeAnimation(phase: phase))
    }

    /// A one-off glow around the card, with a success tap, when the flight touches down while it is on screen.
    func landedCelebration(phase: FlightPhase, tint: Color = Theme.ok, cornerRadius: CGFloat) -> some View {
        modifier(LandedCelebration(phase: phase, tint: tint, cornerRadius: cornerRadius))
    }
}
