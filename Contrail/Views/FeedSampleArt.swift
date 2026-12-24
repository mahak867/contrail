import SwiftUI

// Drawn stand-ins for photos in the local feed, screenshots and UI tests: six original scenes from a window seat,
// each in its own light so layouts can be judged with variety. Shapes and gradients only, no image files.
//
//   0  sunrise past a wing          3  a tail fin at the gate at dusk
//   1  city lights from above        4  snow peaks at dawn
//   2  cloud tops with a contrail    5  a coastline from above

struct SampleFlightArt: View {
    var index: Int

    static let sceneCount = 6

    /// The scene for an index, wrapping (and safe for negative numbers).
    static func scene(for index: Int) -> Int {
        ((index % sceneCount) + sceneCount) % sceneCount
    }

    var body: some View {
        scene
            .clipped()
            // Flattened into one layer, so scrolling past many scenes doesn't redraw every blur.
            .drawingGroup()
            .accessibilityHidden(true)
    }

    @ViewBuilder private var scene: some View {
        switch Self.scene(for: index) {
        case 0: SampleWingSunrise()
        case 1: SampleNightCity()
        case 2: SampleCloudTops()
        case 3: SampleTailAtGate()
        case 4: SampleSnowPeaks()
        default: SampleCoastline()
        }
    }
}

/// A closed shape through points given as fractions of the frame.
private func sampleShape(_ points: [CGPoint], in size: CGSize) -> Path {
    Path { p in
        guard let first = points.first else { return }
        p.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
        for pt in points.dropFirst() {
            p.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
        }
        p.closeSubpath()
    }
}

// MARK: - 0 Sunrise past a wing

private struct SampleWingSunrise: View {
    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = geo.size.width
            let h: CGFloat = geo.size.height
            ZStack {
                LinearGradient(colors: [Color(hex: 0x29387A), Color(hex: 0xED7A6B), Color(hex: 0xFDC77A)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(hex: 0xFFE59E).opacity(0.45))
                    .frame(width: w * 0.46, height: w * 0.46)
                    .blur(radius: w * 0.08)
                    .position(x: w * 0.68, y: h * 0.6)
                Circle().fill(Color(hex: 0xFFE9A8))
                    .frame(width: w * 0.12, height: w * 0.12)
                    .position(x: w * 0.68, y: h * 0.6)
                clouds(w: w, h: h)
                wing(size: geo.size)
            }
        }
    }

    private func clouds(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(Color.white.opacity(0.18 + 0.08 * Double(i)))
                    .frame(width: w * (0.7 + 0.15 * CGFloat(i)), height: h * 0.05)
                    .blur(radius: 6)
                    .position(x: w * (0.35 + 0.12 * CGFloat(i)), y: h * (0.72 + 0.07 * CGFloat(i)))
            }
        }
    }

    private func wing(size: CGSize) -> some View {
        // A swept wing with a rounded-off tip, seen from a window seat.
        let outline: [CGPoint] = [CGPoint(x: 0, y: 0.6), CGPoint(x: 0.8, y: 0.86), CGPoint(x: 0.88, y: 0.875),
                                  CGPoint(x: 0.9, y: 0.895), CGPoint(x: 0.74, y: 0.97), CGPoint(x: 0.6, y: 1.0), CGPoint(x: 0, y: 1.0)]
        return ZStack {
            sampleShape(outline, in: size)
                .fill(LinearGradient(colors: [Color(hex: 0x262838), Color(hex: 0x14151F)], startPoint: .top, endPoint: .bottom))
            // Warm light along the wing's leading edge.
            Path { p in
                p.move(to: CGPoint(x: 0, y: size.height * 0.6))
                p.addLine(to: CGPoint(x: size.width * 0.8, y: size.height * 0.86))
            }
            .stroke(Color(hex: 0xFFB27A).opacity(0.7), lineWidth: max(1, size.width * 0.006))
        }
    }
}

// MARK: - 1 City lights from above

private struct SampleNightCity: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x05070F), Color(hex: 0x0E1430), Color(hex: 0x141A33), Color(hex: 0x0A0D1C)],
                           startPoint: .top, endPoint: .bottom)
            // A faint glow where the horizon meets the city.
            LinearGradient(colors: [.clear, Color(hex: 0xE58A4E).opacity(0.35), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(maxHeight: .infinity)
                .scaleEffect(x: 1, y: 0.22, anchor: UnitPoint(x: 0.5, y: 0.26))
            Canvas { context, size in
                SampleNightCity.draw(in: &context, size: size)
            }
        }
    }

    /// The bay, the lights and the highway. Positions come from a fixed seed, so every frame and every device draws
    /// the same city.
    static func draw(in context: inout GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        // The bay runs off the lower right, its edge softened.
        let bay = CGRect(x: w * 0.56, y: h * 0.6, width: w * 0.86, height: h * 0.56)
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: max(2, w * 0.02)))
            layer.fill(Path(ellipseIn: bay), with: .color(Color(hex: 0x060915)))
        }

        var seed: UInt64 = 0x5EED
        func next() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % 10_000) / 10_000
        }
        let warm = Color(hex: 0xFFC46E)
        let white = Color(hex: 0xFFF1D2)
        let cool = Color(hex: 0x9FE3FF)
        let scale = max(0.6, w / 360)
        for i in 0..<320 {
            let t = next()
            let x = next() * w
            // Denser and smaller towards the horizon, as seen from a descending plane.
            let y = h * (0.3 + 0.7 * t * t)
            let point = CGPoint(x: x, y: y)
            let dx: CGFloat = (x - bay.midX) / (bay.width / 2)
            let dy: CGFloat = (y - bay.midY) / (bay.height / 2)
            if dx * dx + dy * dy < 1 { continue }
            let depth = (y / h - 0.3) / 0.7
            let r = (0.5 + 1.6 * depth) * scale
            let colour: Color = i % 11 == 0 ? cool : (i % 4 == 0 ? white : warm)
            context.fill(Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)),
                         with: .color(colour.opacity(0.55 + 0.45 * Double(next()))))
        }

        // A highway curving in from the bottom left, with a soft glow.
        var road = Path()
        road.move(to: CGPoint(x: -4, y: h * 0.96))
        road.addCurve(to: CGPoint(x: w * 0.62, y: h * 0.34),
                      control1: CGPoint(x: w * 0.34, y: h * 0.86), control2: CGPoint(x: w * 0.3, y: h * 0.48))
        context.stroke(road, with: .color(warm.opacity(0.22)), lineWidth: 6 * scale)
        context.stroke(road, with: .color(warm.opacity(0.9)), lineWidth: 1.2 * scale)

        // A string of lights along the shore, and their reflections in the water.
        for k in 0..<28 {
            let angle = Double.pi * (1.02 + 0.5 * Double(k) / 27)
            let x = bay.midX + bay.width / 2 * CGFloat(cos(angle))
            let y = bay.midY + bay.height / 2 * CGFloat(sin(angle))
            let r = 1.1 * scale
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(white.opacity(0.9)))
            if k % 3 == 0 {
                let streak = CGRect(x: x - 0.5 * scale, y: y + 3 * scale, width: 1 * scale, height: h * 0.05)
                context.fill(Path(streak), with: .color(warm.opacity(0.22)))
            }
        }
    }
}

// MARK: - 2 Cloud tops with a contrail

private struct SampleCloudTops: View {
    /// Puffs of cloud: centre x, centre y and radius, as fractions of the width (radius) and frame (x, y).
    private static let puffs: [(CGFloat, CGFloat, CGFloat)] = [
        (0.05, 0.86, 0.22), (0.28, 0.8, 0.2), (0.5, 0.84, 0.24), (0.74, 0.78, 0.2), (0.96, 0.84, 0.22),
        (0.16, 0.98, 0.26), (0.62, 1.0, 0.28), (0.4, 0.72, 0.14), (0.86, 0.7, 0.12),
    ]
    /// A lower bank further off, paler, so the cloud tops have depth.
    private static let farPuffs: [(CGFloat, CGFloat, CGFloat)] = [
        (0.0, 0.64, 0.12), (0.18, 0.62, 0.1), (0.34, 0.64, 0.11), (0.58, 0.62, 0.1), (0.78, 0.6, 0.12), (1.0, 0.63, 0.11),
    ]

    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = geo.size.width
            let h: CGFloat = geo.size.height
            ZStack {
                LinearGradient(colors: [Color(hex: 0x1F66C4), Color(hex: 0x6FB4EE), Color(hex: 0xDCEEFC)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(Color.white.opacity(0.55))
                    .frame(width: w * 0.5, height: w * 0.5)
                    .blur(radius: w * 0.1)
                    .position(x: w * 0.22, y: h * 0.18)
                Circle().fill(Color.white)
                    .frame(width: w * 0.09, height: w * 0.09)
                    .position(x: w * 0.22, y: h * 0.18)
                contrail(w: w, h: h)
                puffLayer(Self.farPuffs, w: w, h: h, colour: Color(hex: 0xDCE8F6), dy: 0)
                // Shade under each puff: the white layer sits a little higher than a pale blue one.
                puffLayer(Self.puffs, w: w, h: h, colour: Color(hex: 0xC9DAEE), dy: 0)
                puffLayer(Self.puffs, w: w, h: h, colour: .white, dy: -h * 0.018)
            }
        }
    }

    private func contrail(w: CGFloat, h: CGFloat) -> some View {
        Capsule()
            .fill(LinearGradient(colors: [Color.white.opacity(0), Color.white.opacity(0.9)], startPoint: .leading, endPoint: .trailing))
            .frame(width: w * 0.62, height: max(1.5, h * 0.008))
            .rotationEffect(.degrees(-16))
            .position(x: w * 0.6, y: h * 0.34)
    }

    private func puffLayer(_ puffs: [(CGFloat, CGFloat, CGFloat)], w: CGFloat, h: CGFloat, colour: Color, dy: CGFloat) -> some View {
        ZStack {
            ForEach(0..<puffs.count, id: \.self) { i in
                let puff = puffs[i]
                Circle().fill(colour)
                    .frame(width: w * puff.2 * 2, height: w * puff.2 * 2)
                    .position(x: w * puff.0, y: h * puff.1 + dy)
            }
        }
        .blur(radius: max(1, w * 0.012))
    }
}

// MARK: - 3 A tail fin at the gate, at dusk

private struct SampleTailAtGate: View {
    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = geo.size.width
            let h: CGFloat = geo.size.height
            ZStack {
                LinearGradient(colors: [Color(hex: 0x2A1948), Color(hex: 0xA9405E), Color(hex: 0xF39446)],
                               startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.7))
                Circle().fill(Color(hex: 0xFFD27A).opacity(0.5))
                    .frame(width: w * 0.4, height: w * 0.4)
                    .blur(radius: w * 0.07)
                    .position(x: w * 0.3, y: h * 0.66)
                ground(w: w, h: h)
                terminal(w: w, h: h)
                fin(size: geo.size)
            }
        }
    }

    private func ground(w: CGFloat, h: CGFloat) -> some View {
        LinearGradient(colors: [Color(hex: 0x231B2C), Color(hex: 0x0E0B13)], startPoint: .top, endPoint: .bottom)
            .frame(width: w, height: h * 0.3)
            .position(x: w / 2, y: h * 0.85)
    }

    /// The terminal's low roofline with lit windows, and the jet bridge reaching out from the left.
    private func terminal(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(Color(hex: 0x17121F))
                .frame(width: w, height: h * 0.08)
                .position(x: w / 2, y: h * 0.66)
            ForEach(0..<9, id: \.self) { i in
                Rectangle().fill(Color(hex: 0xFFCF85).opacity(i % 3 == 1 ? 0.5 : 0.85))
                    .frame(width: w * 0.05, height: h * 0.018)
                    .position(x: w * (0.05 + 0.1 * CGFloat(i)), y: h * 0.655)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: 0x231C2B))
                .frame(width: w * 0.42, height: h * 0.07)
                .position(x: w * 0.2, y: h * 0.56)
            Rectangle().fill(Color(hex: 0x231C2B))
                .frame(width: w * 0.025, height: h * 0.16)
                .position(x: w * 0.34, y: h * 0.67)
        }
    }

    private func fin(size: CGSize) -> some View {
        let finShape: [CGPoint] = [CGPoint(x: 0.5, y: 0.86), CGPoint(x: 0.8, y: 0.16), CGPoint(x: 0.95, y: 0.16),
                                   CGPoint(x: 1.04, y: 0.86)]
        let stripe: [CGPoint] = [CGPoint(x: 0.66, y: 0.62), CGPoint(x: 0.97, y: 0.36), CGPoint(x: 0.99, y: 0.46),
                                 CGPoint(x: 0.72, y: 0.72)]
        let fuselage: [CGPoint] = [CGPoint(x: 0.36, y: 0.84), CGPoint(x: 1.1, y: 0.8), CGPoint(x: 1.1, y: 1.0),
                               CGPoint(x: 0.42, y: 1.0)]
        return ZStack {
            sampleShape(finShape, in: size)
                .fill(LinearGradient(colors: [Color(hex: 0x1D7A80), Color(hex: 0x0C3F48)], startPoint: .top, endPoint: .bottom))
            sampleShape(stripe, in: size).fill(Color(hex: 0xF3F5F8).opacity(0.92))
            Circle().fill(Color(hex: 0xE8C27A))
                .frame(width: size.width * 0.07, height: size.width * 0.07)
                .position(x: size.width * 0.87, y: size.height * 0.27)
            // Sunset light along the fin's leading edge.
            Path { p in
                p.move(to: CGPoint(x: size.width * 0.5, y: size.height * 0.86))
                p.addLine(to: CGPoint(x: size.width * 0.8, y: size.height * 0.16))
            }
            .stroke(Color(hex: 0xFFB070).opacity(0.85), lineWidth: max(1, size.width * 0.007))
            sampleShape(fuselage, in: size)
                .fill(LinearGradient(colors: [Color(hex: 0x4A3E52), Color(hex: 0x1A1520)], startPoint: .top, endPoint: .bottom))
            Path { p in
                p.move(to: CGPoint(x: size.width * 0.36, y: size.height * 0.84))
                p.addLine(to: CGPoint(x: size.width * 1.1, y: size.height * 0.8))
            }
            .stroke(Color(hex: 0xFFB070).opacity(0.6), lineWidth: max(1, size.width * 0.005))
        }
    }
}

// MARK: - 4 Snow peaks at dawn

private struct SampleSnowPeaks: View {
    private static let farRidge: [CGPoint] = [
        CGPoint(x: -0.02, y: 0.62), CGPoint(x: 0.12, y: 0.46), CGPoint(x: 0.22, y: 0.54), CGPoint(x: 0.38, y: 0.34),
        CGPoint(x: 0.52, y: 0.5), CGPoint(x: 0.66, y: 0.4), CGPoint(x: 0.8, y: 0.52), CGPoint(x: 0.92, y: 0.42),
        CGPoint(x: 1.02, y: 0.5),
    ]
    private static let nearRidge: [CGPoint] = [
        CGPoint(x: -0.02, y: 0.78), CGPoint(x: 0.18, y: 0.56), CGPoint(x: 0.34, y: 0.74), CGPoint(x: 0.5, y: 0.58),
        CGPoint(x: 0.7, y: 0.8), CGPoint(x: 0.86, y: 0.6), CGPoint(x: 1.02, y: 0.74),
    ]

    var body: some View {
        GeometryReader { geo in
            let size: CGSize = geo.size
            ZStack {
                LinearGradient(colors: [Color(hex: 0x8EA2E0), Color(hex: 0xE9C6DC), Color(hex: 0xFBE6D4)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(hex: 0xFFF2DC).opacity(0.7))
                    .frame(width: size.width * 0.32, height: size.width * 0.32)
                    .blur(radius: size.width * 0.06)
                    .position(x: size.width * 0.72, y: size.height * 0.3)
                range(Self.farRidge, rock: [Color(hex: 0x8C98C6), Color(hex: 0x6B77A8)], size: size)
                Capsule().fill(Color.white.opacity(0.5))
                    .frame(width: size.width * 1.1, height: size.height * 0.07)
                    .blur(radius: size.width * 0.03)
                    .position(x: size.width * 0.5, y: size.height * 0.62)
                range(Self.nearRidge, rock: [Color(hex: 0x4B5A8C), Color(hex: 0x27305A)], size: size)
            }
        }
    }

    /// A ridge filled down to the bottom edge, with snow on each peak.
    private func range(_ ridge: [CGPoint], rock: [Color], size: CGSize) -> some View {
        let outline: [CGPoint] = ridge + [CGPoint(x: 1.02, y: 1.02), CGPoint(x: -0.02, y: 1.02)]
        let snow: [[CGPoint]] = Self.caps(ridge)
        return ZStack {
            sampleShape(outline, in: size)
                .fill(LinearGradient(colors: rock, startPoint: .top, endPoint: .bottom))
            ForEach(0..<snow.count, id: \.self) { i in
                sampleShape(snow[i], in: size).fill(Color.white.opacity(0.94))
            }
        }
    }

    /// A ragged snow cap for each point higher than both its neighbours.
    static func caps(_ ridge: [CGPoint]) -> [[CGPoint]] {
        guard ridge.count >= 3 else { return [] }
        var out: [[CGPoint]] = []
        for i in 1..<(ridge.count - 1) {
            let peak = ridge[i], left = ridge[i - 1], right = ridge[i + 1]
            guard peak.y < left.y, peak.y < right.y else { continue }
            func along(_ to: CGPoint, _ t: CGFloat) -> CGPoint {
                CGPoint(x: peak.x + (to.x - peak.x) * t, y: peak.y + (to.y - peak.y) * t)
            }
            let l = along(left, 0.34), r = along(right, 0.3)
            let dip = CGPoint(x: (l.x + peak.x) / 2, y: l.y - (l.y - peak.y) * 0.25)
            let notch = CGPoint(x: (r.x + peak.x) / 2 + 0.01, y: r.y + 0.015)
            out.append([peak, r, notch, CGPoint(x: peak.x, y: (l.y + r.y) / 2), dip, l])
        }
        return out
    }
}

// MARK: - 5 A coastline from above

private struct SampleCoastline: View {
    var body: some View {
        GeometryReader { geo in
            let size: CGSize = geo.size
            ZStack {
                LinearGradient(colors: [Color(hex: 0x0A3F6B), Color(hex: 0x167F9E), Color(hex: 0x4CC3C0)],
                               startPoint: .leading, endPoint: UnitPoint(x: 0.6, y: 0.5))
                Self.coast(size).stroke(Color.white.opacity(0.35), lineWidth: max(2, size.width * 0.05))
                    .offset(x: -size.width * 0.03)
                    .blur(radius: max(1, size.width * 0.01))
                Self.land(size)
                    .fill(LinearGradient(colors: [Color(hex: 0x5E8A45), Color(hex: 0x8C9A58), Color(hex: 0xA48D5C)],
                                         startPoint: .top, endPoint: .bottom))
                fields(size)
                Self.coast(size).stroke(Color(hex: 0xEBD9A6), lineWidth: max(2, size.width * 0.028))
                Self.coast(size).stroke(Color.white.opacity(0.85), lineWidth: max(1, size.width * 0.006))
                    .offset(x: -size.width * 0.022)
                cloud(size, x: 0.24, y: 0.3, scale: 1)
                cloud(size, x: 0.8, y: 0.74, scale: 0.8)
            }
        }
    }

    static func coast(_ size: CGSize) -> Path {
        let w = size.width, h = size.height
        return Path { p in
            p.move(to: CGPoint(x: w * 0.64, y: -4))
            p.addCurve(to: CGPoint(x: w * 0.5, y: h * 0.44),
                       control1: CGPoint(x: w * 0.72, y: h * 0.16), control2: CGPoint(x: w * 0.4, y: h * 0.26))
            p.addCurve(to: CGPoint(x: w * 0.44, y: h + 4),
                       control1: CGPoint(x: w * 0.62, y: h * 0.62), control2: CGPoint(x: w * 0.32, y: h * 0.8))
        }
    }

    static func land(_ size: CGSize) -> Path {
        var p = coast(size)
        p.addLine(to: CGPoint(x: size.width + 4, y: size.height + 4))
        p.addLine(to: CGPoint(x: size.width + 4, y: -4))
        p.closeSubpath()
        return p
    }

    /// A few fields and a road inland, faint so the coast leads.
    private func fields(_ size: CGSize) -> some View {
        let w = size.width, h = size.height
        return ZStack {
            Rectangle().fill(Color(hex: 0x3F6E3A).opacity(0.6))
                .frame(width: w * 0.16, height: h * 0.12)
                .rotationEffect(.degrees(12))
                .position(x: w * 0.82, y: h * 0.2)
            Rectangle().fill(Color(hex: 0xC2B072).opacity(0.5))
                .frame(width: w * 0.14, height: h * 0.1)
                .rotationEffect(.degrees(12))
                .position(x: w * 0.88, y: h * 0.4)
            Rectangle().fill(Color(hex: 0x4E7D3E).opacity(0.55))
                .frame(width: w * 0.18, height: h * 0.1)
                .rotationEffect(.degrees(-8))
                .position(x: w * 0.72, y: h * 0.56)
            Path { p in
                p.move(to: CGPoint(x: w * 0.6, y: h * 0.48))
                p.addLine(to: CGPoint(x: w * 1.02, y: h * 0.3))
            }
            .stroke(Color(hex: 0xE6DCC2).opacity(0.7), lineWidth: max(1, w * 0.005))
        }
    }

    /// A small cloud with its shadow on the ground or sea below.
    private func cloud(_ size: CGSize, x: CGFloat, y: CGFloat, scale: CGFloat) -> some View {
        let w = size.width, h = size.height
        let cw = w * 0.2 * scale, ch = w * 0.11 * scale
        return ZStack {
            Ellipse().fill(Color.black.opacity(0.22))
                .frame(width: cw, height: ch)
                .blur(radius: max(1, w * 0.012))
                .position(x: w * x + w * 0.05, y: h * y + w * 0.06)
            Ellipse().fill(Color.white.opacity(0.9))
                .frame(width: cw, height: ch)
                .blur(radius: max(1, w * 0.008))
                .position(x: w * x, y: h * y)
        }
    }
}
