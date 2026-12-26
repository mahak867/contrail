import SwiftUI

/// The comparison's picture: each person's distance wound around one Earth, theirs in cyan and yours in magenta.
struct CompareOrbitsView: View {
    var mineKm: Int
    var theirsKm: Int

    private static let land: Path = {
        var p = Path()
        for ring in CompareGlobeLand.rings {
            for i in stride(from: 0, to: ring.count - 1, by: 2) {
                let at = CGPoint(x: ring[i], y: ring[i + 1])
                if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
            }
            p.closeSubpath()
        }
        return p
    }()

    var body: some View {
        let trails = CompareTrails.make(laps: [mineKm, theirsKm].map { Double($0) / GeoMath.earthCircumferenceKm })
        Canvas { ctx, size in
            let scale = size.width / CompareTrails.size.width, c = CompareTrails.centre
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: c.x, y: c.y)
            ctx.rotate(by: .degrees(CompareTrails.tilt))
            ctx.translateBy(x: -c.x, y: -c.y)
            draw(trails, front: false, in: ctx)
            drawEarth(in: ctx)
            draw(trails, front: true, in: ctx)
        }
        .aspectRatio(CompareTrails.size.width / CompareTrails.size.height, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func draw(_ trails: [CompareTrails.Trail], front: Bool, in ctx: GraphicsContext) {
        for (who, trail) in trails.enumerated() {
            let color = who == 0 ? Theme.route : Theme.sky
            for bit in trail.bits where bit.isFront == front {
                var p = Path()
                p.move(to: bit.from)
                p.addLine(to: bit.to)
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: bit.width * 1.4, lineCap: .round))
            }
            guard trail.endsInFront == front else { continue }
            var plane = ctx
            plane.translateBy(x: trail.end.x, y: trail.end.y)
            plane.rotate(by: .degrees(trail.heading))
            plane.draw(Text(Image(systemName: "airplane")).font(.system(size: 38, weight: .semibold)).foregroundColor(color), at: .zero)
        }
    }

    private func drawEarth(in outer: GraphicsContext) {
        let r = CompareTrails.earth, c = CompareTrails.centre
        var ctx = outer
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: .degrees(-CompareTrails.tilt))
        let disc = Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
        ctx.clip(to: disc)
        let light = CGPoint(x: -r * 0.3, y: -r * 0.46)
        ctx.fill(disc, with: .radialGradient(Gradient(stops: [
            .init(color: Color(hex: 0x5F9FD6), location: 0), .init(color: Color(hex: 0x1D5792), location: 0.45), .init(color: Color(hex: 0x081A33), location: 1),
        ]), center: light, startRadius: 0, endRadius: r * 1.6))
        ctx.fill(Self.land.applying(CGAffineTransform(scaleX: r, y: r)), with: .color(Color(hex: 0xDBE7EE).opacity(0.86)))
        let night = Color(hex: 0x020816)
        ctx.fill(disc, with: .radialGradient(Gradient(stops: [
            .init(color: night.opacity(0), location: 0.35), .init(color: night.opacity(0.82), location: 1),
        ]), center: light, startRadius: 0, endRadius: r * 1.68))
    }
}
