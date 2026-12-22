import SwiftUI
import MapKit

// The two views of "What's that plane?": the round sky chart (a compass bezel, the sky coloured by the sun, rings at
// 30° and 60° up, each plane as an outline sized by its type with a trail coloured by height and a line ahead) and a
// map of the same planes around you with range rings. The geometry and choices live in SkyChart (pure, tested).

// MARK: - Aircraft outlines

/// A plane's top-down outline, nose up, filled in `tint` with a thin dark edge so it reads on any sky.
struct SkyAircraftGlyph: View {
    var category: SkyAircraftCategory
    var tint: Color

    var body: some View {
        ZStack {
            SkySilhouetteShape(category: category).fill(tint)
            SkyPodsShape(category: category).fill(tint)
            SkySilhouetteShape(category: category).stroke(Theme.ground.opacity(0.6), lineWidth: 0.75)
        }
    }
}

struct SkySilhouetteShape: Shape {
    var category: SkyAircraftCategory

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let points = SkySilhouette.outline(category).map { p in
            CGPoint(x: rect.midX + CGFloat(p.x) * rect.width / 2, y: rect.midY + CGFloat(p.y) * rect.height / 2)
        }
        guard let first = points.first else { return path }
        path.move(to: first)
        for q in points.dropFirst() { path.addLine(to: q) }
        path.closeSubpath()
        return path
    }
}

struct SkyPodsShape: Shape {
    var category: SkyAircraftCategory

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for b in SkySilhouette.pods(category) {
            let r = CGRect(x: rect.midX + CGFloat(b.x) * rect.width / 2, y: rect.midY + CGFloat(b.y) * rect.height / 2,
                           width: CGFloat(b.w) * rect.width / 2, height: CGFloat(b.h) * rect.height / 2)
            path.addRoundedRect(in: r, cornerSize: CGSize(width: r.width / 2, height: r.width / 2))
        }
        return path
    }
}

extension SkyRGB {
    var color: Color { Color(red: r, green: g, blue: b) }
}

// MARK: - Sky chart

/// The round chart: straight up in the middle, the horizon on the rim, the way you face at the top.
struct SkyDome: View {
    var sightings: [SkySighting]
    var trails: SkyTrails
    var observer: Coord?
    var observerAltitudeM: Double
    var now: Date
    var chartHeading: Double
    var facing: Double?
    var focusID: String?
    var miles: Bool
    var onTap: (String) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The ring round the sky that carries the compass.
    static let bezel: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let r = side / 2 - Self.bezel - 2
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let sun = observer.map { SkyChart.sun(observer: $0, date: now) }
            let phase = SkyPhase.of(sunElevationDeg: sun?.elevationDeg ?? 30)
            ZStack {
                SkyBackdrop(radius: r, chartHeading: chartHeading, facing: facing, phase: phase,
                            sunAzimuth: sun?.azimuthDeg, sunElevation: sun?.elevationDeg, dark: scheme == .dark)
                SkyCompassLabels(radius: r, center: c, chartHeading: chartHeading)
                SkyPlanesLayer(sightings: sightings, trails: trails, observer: observer,
                               observerAltitudeM: observerAltitudeM, now: now, chartHeading: chartHeading,
                               focusID: focusID, radius: r, center: c, side: side, dark: scheme == .dark,
                               sunAzimuth: sun?.azimuthDeg, sunElevation: sun?.elevationDeg, onTap: onTap)
            }
            .animation(reduceMotion ? nil : .linear(duration: 0.25), value: chartHeading)
            .overlay(alignment: .topLeading) {
                Label(SkyText.phase(phase), systemImage: SkyText.phaseSymbol(phase))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.muted)
            }
            .overlay(alignment: .topTrailing) {
                Label(SkyText.range(miles: miles), systemImage: "scope")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.muted)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Everything under the planes: the bezel with its ticks, the sky's colour and the sun's glow, stars at night, the
/// "ahead of you" wedge, the rings and spokes.
private struct SkyBackdrop: View {
    var radius: CGFloat
    var chartHeading: Double
    var facing: Double?
    var phase: SkyPhase
    var sunAzimuth: Double?
    var sunElevation: Double?
    var dark: Bool

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = radius
            let ink = dark ? Color.white : Color.black
            func circle(_ rr: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
            }
            func point(_ bearing: Double, _ elevation: Double, _ rr: CGFloat) -> CGPoint {
                let p = SkyGeometry.chartPoint(bearingDeg: bearing, elevationDeg: elevation, heading: chartHeading,
                                               radius: Double(rr))
                return CGPoint(x: c.x + CGFloat(p.x), y: c.y + CGFloat(p.y))
            }

            // The bezel.
            let outer = circle(r + SkyDome.bezel)
            ctx.fill(outer, with: .color(Theme.card))
            ctx.stroke(outer, with: .color(Theme.line), lineWidth: 1)

            // The sky, lighter towards the horizon, with a warm glow on the sun's side.
            let disc = circle(r)
            let colors = SkyChart.skyColors(phase, dark: dark)
            ctx.fill(disc, with: .radialGradient(Gradient(colors: [colors.zenith.color, colors.horizon.color]),
                                                 center: c, startRadius: 0, endRadius: r))
            if let az = sunAzimuth, let el = sunElevation {
                let glow = SkyChart.sunGlow(sunElevationDeg: el)
                if glow > 0 {
                    let warm = dark ? Color(red: 1, green: 0.62, blue: 0.32) : Color(red: 1, green: 0.74, blue: 0.46)
                    var inner = ctx
                    inner.clip(to: disc)
                    inner.fill(disc, with: .radialGradient(Gradient(colors: [warm.opacity(0.42 * glow), warm.opacity(0)]),
                                                           center: point(az, max(0, el), r), startRadius: 0,
                                                           endRadius: r * 1.1))
                }
            }

            // Stars, turning with the sky.
            let starCount = Int(90 * phase.starFraction)
            if starCount > 0 {
                let h = GeoMath.rad(chartHeading)
                let starInk = dark ? Color.white : Color(red: 0.22, green: 0.27, blue: 0.42)
                for s in SkyChart.stars(count: starCount) {
                    let x = s.point.x * cos(h) + s.point.y * sin(h)
                    let y = s.point.y * cos(h) - s.point.x * sin(h)
                    let d = CGFloat(s.size)
                    let rect = CGRect(x: c.x + CGFloat(x) * r - d / 2, y: c.y + CGFloat(y) * r - d / 2, width: d, height: d)
                    ctx.fill(Path(ellipseIn: rect), with: .color(starInk.opacity(s.brightness * (dark ? 0.8 : 0.45))))
                }
            }

            // Where you face: a soft wedge 20° either side.
            if let f = facing {
                let pts = SkyChart.facingWedge(facing: f, chartHeading: chartHeading, radius: Double(r))
                var wedge = Path()
                for (i, p) in pts.enumerated() {
                    let q = CGPoint(x: c.x + CGFloat(p.x), y: c.y + CGFloat(p.y))
                    if i == 0 { wedge.move(to: q) } else { wedge.addLine(to: q) }
                }
                wedge.closeSubpath()
                ctx.fill(wedge, with: .linearGradient(Gradient(colors: [Theme.sky.opacity(0.02), Theme.sky.opacity(0.16)]),
                                                      startPoint: c, endPoint: point(f, 0, r)))
            }

            // Spokes every 30° from the 60° ring out, and faint rings every 15° between the labelled ones.
            for b in stride(from: 0.0, to: 360, by: 30) {
                var spoke = Path()
                spoke.move(to: point(b, 60, r))
                spoke.addLine(to: point(b, 0, r))
                ctx.stroke(spoke, with: .color(ink.opacity(0.07)), lineWidth: 1)
            }
            for e in [15.0, 45.0, 75.0] {
                ctx.stroke(circle(r * CGFloat((90 - e) / 90)), with: .color(ink.opacity(0.06)),
                           style: StrokeStyle(lineWidth: 0.75, dash: [1, 4]))
            }
            for e in [30.0, 60.0] {
                ctx.stroke(circle(r * CGFloat((90 - e) / 90)), with: .color(ink.opacity(0.22)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
            }
            // The horizon.
            ctx.stroke(disc, with: .color(ink.opacity(0.35)), lineWidth: 1.5)

            // Compass ticks on the bezel: every 10°, longer every 30°, longest at the cardinal points.
            for t in SkyChart.ticks {
                let len: CGFloat
                let width: CGFloat
                switch t.kind {
                case .minor: len = 4; width = 1
                case .major: len = 7; width = 1.25
                case .cardinal: len = 9; width = 2
                }
                var tick = Path()
                tick.move(to: point(Double(t.deg), 0, r + 1))
                tick.addLine(to: point(Double(t.deg), 0, r + 1 + len))
                let tint = t.deg == 0 ? Theme.route : Theme.muted
                ctx.stroke(tick, with: .color(tint.opacity(t.kind == .minor ? 0.6 : 1)), lineWidth: width)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The compass letters and the 30° numbers on the bezel, upright whichever way the chart turns.
private struct SkyCompassLabels: View {
    var radius: CGFloat
    var center: CGPoint
    var chartHeading: Double

    var body: some View {
        ZStack {
            ForEach(SkyChart.ticks.filter { $0.kind != .minor }, id: \.deg) { t in
                let p = SkyGeometry.chartPoint(bearingDeg: Double(t.deg), elevationDeg: 0, heading: chartHeading,
                                               radius: Double(radius + SkyDome.bezel * 0.66))
                label(t)
                    .position(x: center.x + CGFloat(p.x), y: center.y + CGFloat(p.y))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func label(_ t: SkyChart.Tick) -> some View {
        if t.kind == .cardinal {
            Text(cardinal(t.deg))
                .font(.system(size: 13, weight: t.deg == 0 ? .heavy : .bold, design: .rounded))
                .foregroundStyle(t.deg == 0 ? Theme.route : Color.primary)
        } else if let n = SkyChart.degreeLabel(t.deg) {
            Text(verbatim: n)
                .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.muted)
        }
    }

    private func cardinal(_ deg: Int) -> String {
        switch deg {
        case 90: return String(localized: "E", comment: "Compass letter: east")
        case 180: return String(localized: "S", comment: "Compass letter: south")
        case 270: return String(localized: "W", comment: "Compass letter: west")
        default: return String(localized: "N", comment: "Compass letter: north")
        }
    }
}

/// The planes over the sky: trails coloured by height, the line a minute ahead, the sun, your own spot, the ring
/// labels, each plane's outline and its callsign placed clear of the others.
private struct SkyPlanesLayer: View {
    var sightings: [SkySighting]
    var trails: SkyTrails
    var observer: Coord?
    var observerAltitudeM: Double
    var now: Date
    var chartHeading: Double
    var focusID: String?
    var radius: CGFloat
    var center: CGPoint
    var side: CGFloat
    var dark: Bool
    var sunAzimuth: Double?
    var sunElevation: Double?
    var onTap: (String) -> Void

    /// Your own spot in the middle, kept clear of callsigns: the dot and the word under it.
    private static let youBox = SkyBox(center: SkyPoint(x: 0, y: 7), w: 34, h: 30)

    var body: some View {
        let markers = sightings.map {
            SkyGeometry.chartPoint(bearingDeg: $0.bearingDeg, elevationDeg: $0.elevationDeg, heading: chartHeading,
                                   radius: Double(radius))
        }
        let labels = placeLabels(markers)
        ZStack {
            if let o = observer {
                SkyTrailCanvas(sightings: sightings, markers: markers, trails: trails, observer: o,
                               observerAltitudeM: observerAltitudeM, now: now, chartHeading: chartHeading,
                               radius: radius, dark: dark)
            }
            ringLabels(markers + Array(labels.values))
            if let az = sunAzimuth, let el = sunElevation, el > 0 {
                let p = SkyGeometry.chartPoint(bearingDeg: az, elevationDeg: el, heading: chartHeading, radius: Double(radius))
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.3))
                    .shadow(color: Color(red: 1, green: 0.7, blue: 0.3).opacity(0.6), radius: 6)
                    .position(x: center.x + CGFloat(p.x), y: center.y + CGFloat(p.y))
                    .accessibilityHidden(true)
            }
            youMarker
            ForEach(Array(sightings.enumerated()), id: \.element.id) { i, s in
                SkyMarker(sighting: s, chartHeading: chartHeading, focused: s.id == focusID)
                    .position(x: center.x + CGFloat(markers[i].x), y: center.y + CGFloat(markers[i].y))
                    .onTapGesture { onTap(s.id) }
            }
            ForEach(sightings) { s in
                if let p = labels[s.id] {
                    SkyChartLabel(sighting: s, focused: s.id == focusID)
                        .position(x: center.x + CGFloat(p.x), y: center.y + CGFloat(p.y))
                        .onTapGesture { onTap(s.id) }
                }
            }
        }
    }

    /// Callsigns beside their planes, the plane you face or tapped first, then nearest first.
    private func placeLabels(_ markers: [SkyPoint]) -> [String: SkyPoint] {
        var items: [SkyLabelLayout.Item] = []
        for (s, m) in zip(sightings, markers) {
            items.append(SkyChartLabel.layoutItem(s, anchor: m, focused: s.id == focusID))
        }
        let ordered = items.filter { $0.id == focusID } + items.filter { $0.id != focusID }
        let half = Double(side) / 2
        // Keep callsigns off the compass letters and numbers on the bezel.
        let bezelLabels = SkyChart.ticks.filter { $0.kind != .minor }.map { t -> SkyBox in
            let p = SkyGeometry.chartPoint(bearingDeg: Double(t.deg), elevationDeg: 0, heading: chartHeading,
                                           radius: Double(radius + SkyDome.bezel * 0.66))
            return SkyBox(center: p, w: t.kind == .cardinal ? 18 : 22, h: t.kind == .cardinal ? 18 : 13)
        }
        return SkyLabelLayout.place(ordered, bounds: SkyBox(x: -half, y: -half, w: Double(side), h: Double(side)),
                                    obstacles: [Self.youBox] + bezelLabels)
    }

    /// "30°" and "60°" on their rings, moved round to a spot no plane or callsign covers, or left out.
    @ViewBuilder private func ringLabels(_ taken: [SkyPoint]) -> some View {
        ForEach([60, 30], id: \.self) { deg in
            if let p = SkyGeometry.ringLabelPoint(ringRadius: Double(radius) * Double(90 - deg) / 90, markers: taken) {
                Text(verbatim: "\(deg)°")
                    .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Theme.card.opacity(0.75), in: Capsule())
                    .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
                    .position(x: center.x + CGFloat(p.x), y: center.y + CGFloat(p.y))
                    .accessibilityHidden(true)
            }
        }
    }

    private var youMarker: some View {
        VStack(spacing: 1) {
            Circle()
                .fill(Theme.sky)
                .frame(width: 9, height: 9)
                .overlay(Circle().stroke(Color.white, lineWidth: 2))
                .shadow(color: Theme.sky.opacity(0.6), radius: 4)
            Text(String(localized: "You"))
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.sky)
        }
        .position(x: center.x, y: center.y + 7)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Each plane's last two minutes, coloured by its height along the way and faint at the old end, and a dashed line
/// to where it will be in a minute.
private struct SkyTrailCanvas: View {
    var sightings: [SkySighting]
    var markers: [SkyPoint]
    var trails: SkyTrails
    var observer: Coord
    var observerAltitudeM: Double
    var now: Date
    var chartHeading: Double
    var radius: CGFloat
    var dark: Bool

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            func cg(_ p: SkyPoint) -> CGPoint { CGPoint(x: c.x + CGFloat(p.x), y: c.y + CGFloat(p.y)) }
            for (s, m) in zip(sightings, markers) {
                let yours = s.route?.isYours == true
                let trail = trails.trail(for: s.id, now: now)
                let path = SkyTrails.chartPath(trail, current: m, observer: observer, observerAltitudeM: observerAltitudeM,
                                               heading: chartHeading, radius: Double(radius))
                let alts = SkyChart.trailAltitudes(trail, currentAltitudeFt: s.plane.altitudeFt, includesCurrent: true)
                if path.count >= 2 {
                    let n = path.count - 1
                    for i in 0..<n {
                        var seg = Path()
                        seg.move(to: cg(path[i]))
                        seg.addLine(to: cg(path[i + 1]))
                        let a0 = SkyTrails.opacity(segment: max(0, i - 1), of: n)
                        let a1 = SkyTrails.opacity(segment: i, of: n)
                        let c0 = yours ? Theme.route : SkyChart.altitudeRGB(alts[i], dark: dark).color
                        let c1 = yours ? Theme.route : SkyChart.altitudeRGB(alts[i + 1], dark: dark).color
                        ctx.stroke(seg, with: .linearGradient(Gradient(colors: [c0.opacity(a0), c1.opacity(a1)]),
                                                              startPoint: cg(path[i]), endPoint: cg(path[i + 1])),
                                   style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    }
                }
                if let end = SkyChart.aheadPoint(of: s.plane, observer: observer, observerAltitudeM: observerAltitudeM,
                                                 heading: chartHeading, radius: Double(radius)) {
                    var line = Path()
                    line.move(to: cg(m))
                    line.addLine(to: cg(end))
                    let tint = SkyPalette.tint(for: s)
                    ctx.stroke(line, with: .color(tint.opacity(0.75)),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 3]))
                    let dot = CGRect(x: c.x + CGFloat(end.x) - 2, y: c.y + CGFloat(end.y) - 2, width: 4, height: 4)
                    ctx.fill(Path(ellipseIn: dot), with: .color(tint.opacity(0.75)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A plane on the chart: its outline, sized by type and turned along its track, on a soft disc in its height colour.
struct SkyMarker: View {
    var sighting: SkySighting
    var chartHeading: Double
    var focused: Bool

    static func glyphSize(_ s: SkySighting, focused: Bool) -> CGFloat {
        CGFloat(SkyAircraftCategory.of(typeCode: s.plane.typeCode).markerSize) * (focused ? 1.15 : 1)
    }

    /// Half the marker's drawn size, for keeping labels clear of it.
    static func radius(_ s: SkySighting, focused: Bool) -> Double {
        Double(glyphSize(s, focused: focused) + 10) / 2
    }

    var body: some View {
        let tint = SkyPalette.tint(for: sighting)
        let size = Self.glyphSize(sighting, focused: focused)
        ZStack {
            Circle()
                .fill(tint.opacity(focused ? 0.24 : 0.13))
                .frame(width: size + 10, height: size + 10)
            if focused {
                Circle().stroke(tint, lineWidth: 2).frame(width: size + 14, height: size + 14)
            }
            SkyAircraftGlyph(category: SkyAircraftCategory.of(typeCode: sighting.plane.typeCode), tint: tint)
                .frame(width: size, height: size)
                .rotationEffect(.degrees(SkyGeometry.screenTrack(sighting.plane.trackDeg ?? 0, heading: chartHeading)))
        }
        .frame(width: max(44, size + 14), height: max(44, size + 14))
        .contentShape(Circle())
        // The ring and the bigger outline spring in when a plane is picked (a short fade under Reduce Motion).
        .contrailAnimation(Theme.Motion.snappy, value: focused)
    }
}

/// A plane's callsign on the chart or map: its height band's shape (so the band reads without colour), an arrow when
/// climbing or descending, a small shield for a military plane, and the callsign.
struct SkyChartLabel: View {
    var sighting: SkySighting
    var focused: Bool

    static let height = 16.0

    static func text(_ s: SkySighting) -> String { s.plane.callsign ?? s.plane.id.uppercased() }

    static func layoutItem(_ s: SkySighting, anchor: SkyPoint, focused: Bool) -> SkyLabelLayout.Item {
        let trendExtra: Int = SkyTrend.of(s.plane.verticalRateFpm) == nil ? 0 : 1
        let militaryExtra: Int = SkyPlaneGroup.of(s.plane) == .military ? 1 : 0
        let extras: Int = 1 + trendExtra + militaryExtra
        return SkyLabelLayout.Item(id: s.id, anchor: anchor,
                                   width: SkyLabelLayout.estimatedWidth(characters: text(s).count, extras: extras),
                                   height: height, markerRadius: SkyMarker.radius(s, focused: focused))
    }

    var body: some View {
        let tint = SkyPalette.tint(for: sighting)
        HStack(spacing: 3) {
            SkyBandShape(band: SkyAltitudeBand.of(sighting.plane.altitudeFt))
                .fill(tint)
                .frame(width: 7, height: 7)
            if let t = SkyTrend.of(sighting.plane.verticalRateFpm) {
                Image(systemName: t == .climbing ? "arrow.up" : "arrow.down")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(tint)
            }
            if SkyPlaneGroup.of(sighting.plane) == .military {
                SkyMilitaryMark(size: 8)
            }
            Text(verbatim: Self.text(sighting))
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(focused ? tint : Color.primary.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 5)
        .frame(height: CGFloat(Self.height))
        .background(Theme.card.opacity(0.88), in: Capsule())
        .overlay(Capsule().stroke(focused ? tint.opacity(0.8) : Theme.line, lineWidth: focused ? 1 : 0.5))
    }
}

/// The small shield beside a military plane's callsign, in the label's own text colour so it never reads as another
/// height colour.
struct SkyMilitaryMark: View {
    var size: CGFloat

    var body: some View {
        Image(systemName: "shield.fill")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(Color.primary.opacity(0.7))
            .accessibilityHidden(true)
    }
}

// MARK: - Map

/// The same planes on a map around you: the 25 nm limit and range rings, trails coloured by height, the line two
/// minutes ahead, and callsigns kept clear of each other. Tap a plane for its details.
struct SkyMapView: View {
    var sightings: [SkySighting]
    var trails: SkyTrails
    var observer: Coord
    var facing: Double?
    var now: Date
    var miles: Bool
    var focusID: String?
    var onSelect: (String) -> Void

    @Environment(\.colorScheme) private var scheme
    /// The area the map shows now, kept as the map moves, for placing the callsigns.
    @State private var visible: MKCoordinateRegion?
    @State private var size: CGSize = .zero

    private struct HeadingLine: Identifiable {
        var id: String
        var coords: [CLLocationCoordinate2D]
        var tint: Color
    }

    private var startRegion: MKCoordinateRegion {
        let r = SkyChart.mapRegion(around: observer)
        return MKCoordinateRegion(center: r.center.cl,
                                  span: MKCoordinateSpan(latitudeDelta: r.latSpan, longitudeDelta: r.lonSpan))
    }

    var body: some View {
        let rings = SkyChart.rangeRingsKm(miles: miles)
        let layout = placeLabels(region: visible ?? startRegion, rings: rings + [SkyChart.rangeKm])
        let labels = layout.planes
        let nudges = layout.nudges
        // The selected plane is added last so it draws over the others.
        let drawOrder: [SkySighting] = sightings.filter { $0.id != focusID } + sightings.filter { $0.id == focusID }
        let yours = Set(sightings.filter { $0.route?.isYours == true }.map(\.id))
        let segments = sightings.flatMap { s in
            SkyChart.mapTrail(trails.trail(for: s.id, now: now), planeID: s.id, current: s.plane.coordinate,
                              currentAltitudeFt: s.plane.altitudeFt)
        }
        let lines: [HeadingLine] = sightings.compactMap { s -> HeadingLine? in
            guard let line = SkyPlaneInfo.headingLine(s.plane, minutes: 2) else { return nil }
            return HeadingLine(id: s.id, coords: line.map(\.cl), tint: SkyPalette.tint(for: s))
        }
        let dark = scheme == .dark
        Map(initialPosition: .region(startRegion), interactionModes: [.pan, .zoom]) {
            MapCircle(center: observer.cl, radius: SkyChart.rangeKm * 1_000)
                .foregroundStyle(Theme.sky.opacity(0.06))
                .stroke(Theme.sky.opacity(0.75), lineWidth: 1.5)
            ForEach(rings, id: \.self) { km in
                MapCircle(center: observer.cl, radius: km * 1_000)
                    .foregroundStyle(Color.clear)
                    .stroke(Theme.sky.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            ForEach(layout.rings, id: \.km) { ring in
                Annotation(Fmt.distance(ring.km, miles: miles),
                           coordinate: GeoMath.destination(from: observer, bearingDeg: ring.bearing, distanceKm: ring.km).cl,
                           anchor: .center) {
                    Text(verbatim: Fmt.distance(ring.km, miles: miles))
                        .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.sky)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Theme.card.opacity(0.85), in: Capsule())
                }
                .annotationTitles(.hidden)
            }
            ForEach(segments) { seg in
                MapPolyline(coordinates: [seg.from.cl, seg.to.cl])
                    .stroke(Self.trailColor(seg, yours: yours, dark: dark),
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(lines) { l in
                MapPolyline(coordinates: l.coords)
                    .stroke(l.tint.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, lineCap: .butt, dash: [3, 4]))
            }
            Annotation(String(localized: "You"), coordinate: observer.cl, anchor: .center) {
                SkyMapYou(facing: facing)
            }
            .annotationTitles(.hidden)
            ForEach(drawOrder) { s in
                Annotation(SkyChartLabel.text(s), coordinate: s.plane.coordinate.cl, anchor: .center) {
                    SkyMapPlane(sighting: s, focused: s.id == focusID, nudge: nudges[s.id], label: labels[s.id]) {
                        onSelect(s.id)
                    }
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls { MapScaleView() }
        .onMapCameraChange(frequency: .continuous) { context in
            visible = context.region
        }
        .background {
            GeometryReader { g in
                Color.clear
                    .onAppear { size = g.size }
                    .onChange(of: g.size) { _, new in size = new }
            }
        }
        .frame(height: 440)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 1)
        }
    }

    /// A trail piece's colour: magenta for your own flight, else the height colour, fainter at the old end.
    private static func trailColor(_ seg: SkyChart.MapSegment, yours: Set<String>, dark: Bool) -> Color {
        let base: Color = yours.contains(seg.planeID) ? Theme.route : SkyChart.altitudeRGB(seg.altitudeFt, dark: dark).color
        return base.opacity(min(1, seg.opacity + 0.25))
    }

    /// Where a range ring's distance is written: which ring, and at which bearing round it.
    fileprivate struct RingLabel {
        var km: Double
        var bearing: Double
    }

    /// Bearings tried for a ring's distance, in order.
    private static let ringBearings: [Double] = [0, 180, 90, 270, 45, 135, 225, 315]

    /// What `placeLabels` works out: label offsets and marker nudges by plane id (both from the plane's real place,
    /// in points), and where each ring's distance goes.
    fileprivate struct MapLayout {
        var planes: [String: SkyPoint]
        var nudges: [String: SkyPoint]
        var rings: [RingLabel]
    }

    /// Works out, on the map's current area and size: first which markers to nudge apart so none sits on another
    /// (`SkyMapDeclutter`), then the ring distances clear of the planes, then each callsign beside its marker clear of
    /// everything else (`SkyLabelLayout`, as on the sky chart). The selected plane goes first throughout.
    private func placeLabels(region: MKCoordinateRegion, rings: [Double]) -> MapLayout {
        let w = Double(size.width > 0 ? size.width : 360), h = Double(size.height > 0 ? size.height : 440)
        let center = Coord(lat: region.center.latitude, lon: region.center.longitude)
        func project(_ c: Coord) -> SkyPoint {
            SkyChart.mapPoint(c, center: center, latSpan: region.span.latitudeDelta, lonSpan: region.span.longitudeDelta,
                              width: w, height: h)
        }
        let ordered: [SkySighting] = sightings.filter { $0.id == focusID } + sightings.filter { $0.id != focusID }
        let youPoint = project(observer)
        let bounds = SkyBox(x: 0, y: 0, w: w, h: h)

        var markers: [SkyMapDeclutter.Marker] = []
        for s in ordered {
            let r: Double = SkyMapPlane.radius(s, focused: s.id == focusID)
            markers.append(SkyMapDeclutter.Marker(id: s.id, anchor: project(s.plane.coordinate), radius: r))
        }
        let youRadius: Double = SkyMapDeclutter.youRadius(facing: facing != nil)
        let nudges = SkyMapDeclutter.offsets(markers, bounds: bounds, obstacles: [(center: youPoint, radius: youRadius)])

        var items: [SkyLabelLayout.Item] = []
        // The small dot left where a nudged plane really is, kept clear of callsigns too.
        var leaderDots: [SkyBox] = []
        for (s, m) in zip(ordered, markers) {
            let shift = nudges[s.id] ?? SkyPoint(x: 0, y: 0)
            let drawn = SkyPoint(x: m.anchor.x + shift.x, y: m.anchor.y + shift.y)
            var item = SkyChartLabel.layoutItem(s, anchor: drawn, focused: s.id == focusID)
            item.markerRadius = m.radius + SkyMapDeclutter.labelPadding
            items.append(item)
            if nudges[s.id] != nil { leaderDots.append(SkyBox(center: m.anchor, w: 7, h: 7)) }
        }
        let you = SkyBox(center: youPoint, w: youRadius * 2, h: youRadius * 2)
        let markerBoxes: [SkyBox] = items.map { SkyBox(center: $0.anchor, w: $0.markerRadius * 2, h: $0.markerRadius * 2) }
        var taken: [SkyBox] = [you] + markerBoxes + leaderDots
        var ringBoxes: [SkyBox] = []
        var ringLabels: [RingLabel] = []
        for km in rings {
            let width = Double(Fmt.distance(km, miles: miles).count) * 6.5 + 10
            let spots = Self.ringBearings.map { project(GeoMath.destination(from: observer, bearingDeg: $0, distanceKm: km)) }
            if let i = SkyLabelLayout.firstClear(spots, w: width, h: 16, obstacles: taken, bounds: bounds) {
                let box = SkyBox(center: spots[i], w: width, h: 16)
                taken.append(box)
                ringBoxes.append(box)
                ringLabels.append(RingLabel(km: km, bearing: Self.ringBearings[i]))
            }
        }
        let placed = SkyLabelLayout.place(items, bounds: bounds, obstacles: [you] + leaderDots + ringBoxes)
        var out: [String: SkyPoint] = [:]
        for (item, m) in zip(items, markers) {
            // Offsets from the plane's real place, which is the centre of its annotation.
            if let p = placed[item.id] { out[item.id] = SkyPoint(x: p.x - m.anchor.x, y: p.y - m.anchor.y) }
        }
        return MapLayout(planes: out, nudges: nudges, rings: ringLabels)
    }
}

/// A plane on the map: its outline along its track, moved by `nudge` (with a short line back to where it really is)
/// when it would sit on another plane, and its callsign at `label`, if any. Both are offsets from the plane's real
/// place, which is the annotation's centre; the frame grows to hold a nudged marker so it can still be tapped.
private struct SkyMapPlane: View {
    var sighting: SkySighting
    var focused: Bool
    var nudge: SkyPoint?
    var label: SkyPoint?
    var onTap: () -> Void

    static func size(_ s: SkySighting) -> CGFloat {
        CGFloat(SkyAircraftCategory.of(typeCode: s.plane.typeCode).markerSize) * 0.9
    }

    /// The selected plane's marker is drawn this much bigger.
    static let focusScale = CGFloat(SkyMapDeclutter.focusScale)

    /// Half the marker's drawn size, for keeping other markers and labels clear of it.
    static func radius(_ s: SkySighting, focused: Bool = false) -> Double {
        SkyMapDeclutter.markerRadius(typeCode: s.plane.typeCode, focused: focused)
    }

    var body: some View {
        let tint: Color = SkyPalette.tint(for: sighting)
        let dx: CGFloat = CGFloat(nudge?.x ?? 0)
        let dy: CGFloat = CGFloat(nudge?.y ?? 0)
        let frameW: CGFloat = 44 + 2 * abs(dx)
        let frameH: CGFloat = 44 + 2 * abs(dy)
        ZStack {
            if nudge != nil {
                SkyLeaderShape(dx: dx, dy: dy)
                    .stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .frame(width: frameW, height: frameH)
                Circle()
                    .fill(tint)
                    .frame(width: 5, height: 5)
                    .overlay(Circle().stroke(Theme.card, lineWidth: 1))
            }
            marker(tint: tint)
                .offset(x: dx, y: dy)
            if let p = label {
                SkyChartLabel(sighting: sighting, focused: focused)
                    .offset(x: CGFloat(p.x), y: CGFloat(p.y))
            }
        }
        .frame(width: frameW, height: frameH)
        .contrailAnimation(Theme.Motion.snappy, value: nudge)
    }

    private func marker(tint: Color) -> some View {
        let size: CGFloat = Self.size(sighting)
        return ZStack {
            Circle()
                .fill(Theme.card.opacity(0.9))
                .frame(width: size + 8, height: size + 8)
                .shadow(color: .black.opacity(focused ? 0.3 : 0.15), radius: focused ? 6 : 3, y: 1)
            Circle()
                .stroke(tint.opacity(focused ? 1 : 0.6), lineWidth: focused ? 2 : 1)
                .frame(width: size + 8, height: size + 8)
            SkyAircraftGlyph(category: SkyAircraftCategory.of(typeCode: sighting.plane.typeCode), tint: tint)
                .frame(width: size, height: size)
                .rotationEffect(.degrees(sighting.plane.trackDeg ?? 0))
        }
        .scaleEffect(focused ? Self.focusScale : 1)
        .contrailAnimation(Theme.Motion.snappy, value: focused)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .onTapGesture(perform: onTap)
    }
}

/// A line from the middle of its frame out by `dx`, `dy`: from a plane's real place to its nudged marker.
private struct SkyLeaderShape: Shape {
    var dx: CGFloat
    var dy: CGFloat

    /// So the line follows the marker as it springs to a new spot.
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(dx, dy) }
        set {
            dx = newValue.first
            dy = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        p.move(to: c)
        p.addLine(to: CGPoint(x: c.x + dx, y: c.y + dy))
        return p
    }
}

/// Your spot on the map, with an arrow the way the top of the phone points when there's a compass.
private struct SkyMapYou: View {
    var facing: Double?

    var body: some View {
        ZStack {
            if let f = facing {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.sky)
                    .offset(y: -13)
                    .rotationEffect(.degrees(f))
            }
            Circle()
                .fill(Theme.sky)
                .frame(width: 14, height: 14)
                .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                .shadow(color: .black.opacity(0.25), radius: 2)
        }
        .frame(width: 40, height: 40)
        .allowsHitTesting(false)
    }
}

// MARK: - List

/// A small side view for a list row: you on the left, the edge of the range on the right, the plane placed by its
/// distance and height, with the line you'd look along.
struct SkySideBar: View {
    var sighting: SkySighting
    var tint: Color

    var body: some View {
        let p = SkyChart.sideView(groundKm: sighting.groundKm, altitudeFt: sighting.plane.altitudeFt)
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let ground = h - 1.5
            var base = Path()
            base.move(to: CGPoint(x: 0, y: ground))
            base.addLine(to: CGPoint(x: w, y: ground))
            ctx.stroke(base, with: .color(Theme.line), lineWidth: 1)
            let you = CGPoint(x: 2, y: ground)
            let plane = CGPoint(x: 2 + CGFloat(p.x) * (w - 6), y: ground - CGFloat(p.y) * (ground - 3))
            var sight = Path()
            sight.move(to: you)
            sight.addLine(to: plane)
            ctx.stroke(sight, with: .color(tint.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            ctx.fill(Path(ellipseIn: CGRect(x: you.x - 2, y: you.y - 2, width: 4, height: 4)), with: .color(Theme.sky))
            ctx.fill(Path(ellipseIn: CGRect(x: plane.x - 3, y: plane.y - 3, width: 6, height: 6)), with: .color(tint))
        }
        .accessibilityHidden(true)
    }
}
