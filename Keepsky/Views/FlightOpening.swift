import SwiftUI

// Opening a flight on iPhone: the Keepsky mark comes in over the list, grows into the cabin window (they are the same
// shape) and its face goes up like a shade. About a second; a tap jumps to the end. The list behind it only fades, and
// everything that moves is a transform or an opacity. With Reduce Motion the page simply opens.

/// Where an open flight's window sits, worked out the same way by the mark that comes in and the page it lands on.
enum WindowStage {
    /// The part of the screen above the details panel.
    static func area(size: CGSize, panel: CGFloat) -> CGRect { CGRect(x: 0, y: 0, width: size.width, height: max(200, size.height - panel + 26)) }

    /// The window with its surround, below the floating buttons.
    static func unit(in area: CGRect, safeTop: CGFloat) -> CGRect {
        let top = safeTop + 26, h = min(area.height - top - 14, area.width / WindowUnit.aspect)
        return CGRect(x: area.midX - h * WindowUnit.aspect / 2, y: top, width: h * WindowUnit.aspect, height: h)
    }

    static func pane(of unit: CGRect) -> CGRect {
        let o = WindowUnit.opening
        return CGRect(x: unit.minX + o.minX * unit.width, y: unit.minY + o.minY * unit.height, width: o.width * unit.width, height: o.height * unit.height)
    }
}

/// Plays the opening. One at a time, and only from the flights list: a flight opened from an alert, a link or
/// Spotlight comes up at once.
@MainActor final class FlightOpener: ObservableObject {
    enum Stage: Equatable { case idle, mark, landed }
    @Published private(set) var stage: Stage = .idle
    /// The flight whose page should play its half when it appears.
    private(set) var arriving: UUID?
    private var hurried = false
    static let markHeight: CGFloat = 126
    /// The list pales this far behind the mark, and the flight comes up from the same: neither is ever blank.
    static let veil = 0.68

    func open(_ id: UUID, still: Bool, push: @escaping (UUID) -> Void) {
        guard stage == .idle else { return }
        guard !still else { push(id); return }
        hurried = false
        arriving = id
        stage = .mark
        Task {
            await wait(0.34)
            var t = Transaction(animation: nil)
            t.disablesAnimations = true
            withTransaction(t) { push(id) }
            // The page takes over from the mark once it is up; this is only in case it never says so.
            try? await Task.sleep(nanoseconds: 900_000_000)
            if stage != .idle { finish() }
        }
    }

    /// The page is on screen with its own copy of the mark in the same place.
    func landed(_ id: UUID) -> Bool {
        guard arriving == id else { return false }
        arriving = nil
        stage = .idle
        return !hurried
    }

    func hurry() { hurried = true }
    private func finish() { arriving = nil; stage = .idle }
    private func wait(_ s: Double) async {
        let end = Date().addingTimeInterval(s)
        while Date() < end && !hurried { try? await Task.sleep(nanoseconds: 16_000_000) }
    }
}

/// The mark coming in over the list. Sits above the navigation stack.
struct FlightOpeningOverlay: View {
    @ObservedObject var opener: FlightOpener
    @State private var there = false

    var body: some View {
        if opener.stage == .mark {
            GeometryReader { g in
                let h = FlightOpener.markHeight
                ZStack {
                    Theme.sheet.opacity(there ? FlightOpener.veil : 0).animation(.easeIn(duration: 0.28).delay(0.04), value: there)
                    ShadeFace()
                        .clipShape(WindowOutline())
                        .shadow(color: WindowColour.hex(0x0E1C3C).opacity(0.35), radius: 18, y: 10)
                        .frame(width: h * WindowOutline.aspect, height: h)
                        .scaleEffect(there ? 1 : 0.5)
                        .opacity(there ? 1 : 0)
                        .position(FlightOpeningOverlay.centre(g.size))
                        .offset(y: there ? 0 : 60)
                        .animation(.timingCurve(0.16, 1, 0.3, 1, duration: 0.33), value: there)
                }
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { opener.hurry() }
            .onAppear { there = true }
            .onDisappear { there = false }
            .accessibilityHidden(true)
        }
    }

    static func centre(_ size: CGSize) -> CGPoint { CGPoint(x: size.width / 2, y: size.height * 0.36) }
}

/// The window's half of the opening, on the flight page: from the mark, to the window with its shade down.
struct WindowBackdrop: View {
    var flight: Flight
    var now: Date
    var size: CGSize
    var safeTop: CGFloat
    var panel: CGFloat
    /// 0 while only the mark shows, 1 once the window is in place.
    var grown: Bool
    var arriving: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let area = WindowStage.area(size: size, panel: panel), unit = WindowStage.unit(in: area, safeTop: safeTop), pane = WindowStage.pane(of: unit)
        let centre = FlightOpeningOverlay.centre(size), small = FlightOpener.markHeight / pane.height
        ZStack(alignment: .topLeading) {
            Theme.sheet
            WindowColour.wall(scheme).frame(height: area.height).opacity(grown ? 1 : 1 - FlightOpener.veil)
            WindowPane(flight: flight, now: now, arriving: arriving, rim: grown ? 1 : 0)
                .frame(width: unit.width, height: unit.height)
                .scaleEffect(grown ? 1 : small, anchor: .center)
                .offset(x: unit.minX + (grown ? 0 : centre.x - unit.midX), y: unit.minY + (grown ? 0 : centre.y - unit.midY))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// One window to press, without the wall around it.
private struct WindowPane: View {
    var flight: Flight
    var now: Date
    var arriving: Bool
    var rim: Double
    @State private var down = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let light = WindowLight(flight: flight, at: now), closed = down || arriving
        Button { withAnimation(shadeMotion) { down.toggle() } } label: {
            WindowUnit(light: light, shade: closed ? 1 : 0, slide: 0.76, rim: rim).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: down)
        .onAppear { if FlightClock.phase(flight, at: now) == .cancelled { down = true } }
        .accessibilityLabel(Text("Window shade"))
        .accessibilityValue(Text(down ? String(localized: "Closed") : String(localized: "Open. Outside: \(light.label)", comment: "VoiceOver, the window over a flight; the argument is Daylight, Sunset, Night and so on")))
        .accessibilityIdentifier("detail.window")
    }

    private var shadeMotion: Animation? { reduceMotion ? nil : .timingCurve(0.3, 0, 0.15, 1, duration: 0.42) }
}

private struct OpenFlightKey: EnvironmentKey { static let defaultValue: ((UUID) -> Void)? = nil }
extension EnvironmentValues {
    /// Set on the iPhone's own flights list: opens a flight through the window.
    var openFlight: ((UUID) -> Void)? {
        get { self[OpenFlightKey.self] }
        set { self[OpenFlightKey.self] = newValue }
    }
}
