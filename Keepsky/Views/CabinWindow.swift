import SwiftUI

// The cabin window over an open flight: the sky at the plane's place and time, behind glass, with a shade that carries
// the Keepsky mark. The mark and the window are the same shape, so one turns into the other when a flight opens
// (FlightOpening.swift). The Mac app builds this file too, so it uses SwiftUI and Shared only.

/// What the window shows. Pure; the web app has the same rules in web/src/flights/window/light.ts.
struct WindowLight: Equatable {
    enum Sky: String { case night, dusk, sun, day }
    enum Words: Equatable { case daylight, sunrise, sunset, firstLight, twilight, night }

    /// The sky underneath, the one fading in over it, and how far that has come (0 to 1).
    var under: Sky
    var over: Sky
    var mix: Double
    /// How much low sun falls on the window's surround, 0 to 1.
    var glow: Double
    var words: Words

    /// Sun heights, in degrees, at which each picture is the whole view.
    private static let stops: [(Double, Sky)] = [(-14, .night), (-5, .dusk), (2, .sun), (16, .day)]

    init(sun: Double, rising: Bool) {
        glow = max(0, 1 - abs(sun - 3) / 9)
        words = sun > 6 ? .daylight : sun > -1 ? (rising ? .sunrise : .sunset) : sun > -8 ? (rising ? .firstLight : .twilight) : .night
        let s = Self.stops
        if sun <= s[0].0 { under = .night; over = .night; mix = 0; return }
        for i in 1..<s.count where sun < s[i].0 {
            under = s[i - 1].1; over = s[i].1; mix = (sun - s[i - 1].0) / (s[i].0 - s[i - 1].0)
            return
        }
        under = .day; over = .day; mix = 0
    }

    /// Now for a flight in the air, otherwise just after takeoff or at landing.
    init(flight f: Flight, at now: Date) {
        let ph = FlightClock.phase(f, at: now), place: Coord, date: Date
        switch ph {
        case .enRoute: place = FlightClock.position(f, at: now).coord; date = now
        case .landed, .arrived, .diverted: place = (f.divertedTo ?? f.arrival.airport).coordinate; date = FlightClock.landing(f)
        default: place = f.departure.airport.coordinate; date = FlightClock.takeoff(f)
        }
        let sun = SunMath.elevation(at: place, date: date)
        self.init(sun: sun, rising: SunMath.elevation(at: place, date: date.addingTimeInterval(600)) > sun)
    }

    var label: String {
        switch words {
        case .daylight: return String(localized: "Daylight")
        case .sunrise: return String(localized: "Sunrise")
        case .sunset: return String(localized: "Sunset")
        case .firstLight: return String(localized: "First light")
        case .twilight: return String(localized: "Twilight")
        case .night: return String(localized: "Night")
        }
    }
}

// MARK: - The mark

/// The rounded window outline, which is also the outline of the Keepsky mark.
struct WindowOutline: Shape {
    static let aspect: CGFloat = 610.0 / 830.0

    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + (x - 207) / 610 * r.width, y: r.minY + (y - 97) / 830 * r.height) }
        var o = Path()
        o.move(to: p(817, 512))
        o.addCurve(to: p(817, 533), control1: p(817, 518.8), control2: p(817, 525.8))
        o.addCurve(to: p(759.2, 848.4), control1: p(817.3, 635), control2: p(817.7, 767.9))
        o.addCurve(to: p(520.6, 927), control1: p(700.9, 927.2), control2: p(609.2, 927.1))
        o.addCurve(to: p(503.4, 927), control1: p(514.9, 927), control2: p(509.1, 927))
        o.addCurve(to: p(264.8, 848.4), control1: p(414.8, 927.1), control2: p(323.1, 927.2))
        o.addCurve(to: p(207, 533), control1: p(206.3, 767.9), control2: p(206.7, 635))
        o.addCurve(to: p(207, 491), control1: p(207, 519), control2: p(207, 505))
        o.addCurve(to: p(264.8, 175.6), control1: p(206.7, 389), control2: p(206.3, 256.1))
        o.addCurve(to: p(503.4, 97), control1: p(323.1, 96.8), control2: p(414.8, 96.9))
        o.addCurve(to: p(520.6, 97), control1: p(509.1, 97), control2: p(514.9, 97))
        o.addCurve(to: p(759.2, 175.6), control1: p(609.2, 96.9), control2: p(700.9, 96.8))
        o.addCurve(to: p(817, 491), control1: p(817.7, 256.1), control2: p(817.3, 389))
        o.addCurve(to: p(817, 512), control1: p(817, 498.2), control2: p(817, 505.2))
        o.closeSubpath()
        return o
    }
}

/// The white trail across the mark.
struct MarkTrail: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + (x - 207) / 610 * r.width, y: r.minY + (y - 97) / 830 * r.height) }
        var o = Path()
        o.move(to: p(215.3, 709.5))
        o.addCurve(to: p(436.7, 602.8), control1: p(294.3, 687.1), control2: p(368.2, 650))
        o.addCurve(to: p(739.1, 296.2), control1: p(555.2, 521.1), control2: p(654.7, 412))
        o.addLine(to: p(750.9, 303.8))
        o.addCurve(to: p(479.9, 656.5), control1: p(677, 432.5), control2: p(589, 555.3))
        o.addCurve(to: p(245.6, 816.1), control1: p(408.3, 722.7), control2: p(331.5, 776.2))
        o.addCurve(to: p(215.3, 709.5), control1: p(230.2, 784.4), control2: p(220.9, 747.7))
        o.closeSubpath()
        return o
    }
}

/// The face of the mark: the window's shade.
struct ShadeFace: View {
    static let sky = LinearGradient(stops: [.init(color: WindowColour.hex(0x1A4CA8), location: 0), .init(color: WindowColour.hex(0x6AA0DD), location: 0.6),
                                            .init(color: WindowColour.hex(0xC3D3E2), location: 0.85), .init(color: WindowColour.hex(0xF7DCBE), location: 1)],
                                    startPoint: .top, endPoint: .bottom)

    var body: some View { ZStack { Self.sky; MarkTrail().fill(.white) } }
}

enum WindowColour {
    static func hex(_ v: UInt32) -> Color { Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: 1) }

    /// The cabin wall around the window.
    static func wall(_ scheme: ColorScheme) -> LinearGradient {
        let c: [UInt32] = scheme == .dark ? [0x374860, 0x2B3A50, 0x1E2939] : [0xD3D5D7, 0xC9CBCD, 0xC0C3C6]
        return LinearGradient(stops: [.init(color: hex(c[0]), location: 0), .init(color: hex(c[1]), location: 0.45), .init(color: hex(c[2]), location: 1)],
                              startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - The window

/// One window with its surround. `shade` is how far the shade is down: 1 is closed.
struct WindowUnit: View, Animatable {
    /// Width to height of the picture of the surround, and where its opening sits in it.
    static let aspect: CGFloat = 750.0 / 920.0
    static let opening = CGRect(x: 0.204, y: 0.168, width: 0.592, height: 0.664)

    var light: WindowLight
    var shade: CGFloat
    /// Which part of the view this window has, for windows in a row.
    var slide: CGFloat = 0.62
    var rim: Double = 1

    var animatableData: AnimatablePair<CGFloat, Double> {
        get { .init(shade, rim) }
        set { shade = newValue.first; rim = newValue.second }
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let pane = CGSize(width: w * Self.opening.width, height: h * Self.opening.height)
            ZStack {
                ZStack {
                    sky(light.under, pane)
                    if light.mix > 0.02 { sky(light.over, pane).opacity(light.mix) }
                    glass
                    ShadeFace()
                        .overlay(alignment: .bottom) { LinearGradient(colors: [.white.opacity(0.9), WindowColour.hex(0xCBD8E8)], startPoint: .top, endPoint: .bottom).frame(height: pane.height * 0.022) }
                        .shadow(color: WindowColour.hex(0x041022).opacity(0.45), radius: 7, y: 5)
                        .offset(y: -(1 - shade) * pane.height * 1.01)
                }
                .frame(width: pane.width, height: pane.height)
                .clipShape(WindowOutline())
                Image("WindowRim").resizable().opacity(rim)
                Image("WindowSunlight").resizable().blendMode(.screen).opacity(light.glow * rim)
            }
            .frame(width: w, height: h)
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
    }

    private func sky(_ s: WindowLight.Sky, _ pane: CGSize) -> some View {
        let h = pane.height * 1.28, w = h * 1040 / 585
        return Image("WindowSky-\(s.rawValue)").resizable().frame(width: w, height: h).offset(x: (0.5 - slide) * (w - pane.width)).frame(width: pane.width, height: pane.height)
    }

    /// Two soft panes of light, and the shadow the surround throws on the glass.
    private var glass: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .white.opacity(0.12), location: 0.305), .init(color: .white.opacity(0.04), location: 0.44),
                                   .init(color: .clear, location: 0.445), .init(color: .clear, location: 0.5), .init(color: .white.opacity(0.08), location: 0.505),
                                   .init(color: .white.opacity(0.02), location: 0.56), .init(color: .clear, location: 0.565)],
                           startPoint: .init(x: 0, y: 0.25), endPoint: .init(x: 1, y: 0.75))
            WindowOutline().stroke(WindowColour.hex(0x041022).opacity(0.5), lineWidth: 12).blur(radius: 7)
        }
    }
}

/// The window or row of windows at the top of an open flight. Press it to pull the shade.
struct CabinWindow: View {
    var flight: Flight
    var now: Date
    var count = 1
    /// Closed while the flight is still opening; lifts once it is.
    var arriving = false
    @State private var down = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let light = WindowLight(flight: flight, at: now), closed = down || arriving
        Button { down.toggle() } label: {
            GeometryReader { g in
                let h = count == 1 ? min(g.size.height, g.size.width / WindowUnit.aspect) : g.size.height * 0.86
                ZStack {
                    WindowColour.wall(scheme)
                    HStack(spacing: 6) {
                        ForEach(0..<count, id: \.self) { i in
                            WindowUnit(light: light, shade: closed ? 1 : 0, slide: count == 1 ? 0.76 : 0.3 + 0.26 * CGFloat(i))
                                .animation(reduceMotion ? nil : .timingCurve(0.3, 0, 0.15, 1, duration: 0.42).delay(Double(i) * 0.045), value: closed)
                                .frame(width: h * WindowUnit.aspect, height: h)
                        }
                    }
                    .fixedSize()
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { if FlightClock.phase(flight, at: now) == .cancelled { down = true } }
        .accessibilityLabel(Text("Window shade"))
        .accessibilityValue(Text(down ? String(localized: "Closed") : String(localized: "Open. Outside: \(light.label)", comment: "VoiceOver, the window over a flight; the argument is Daylight, Sunset, Night and so on")))
        .accessibilityIdentifier("detail.window")
    }
}
