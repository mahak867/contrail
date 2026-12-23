import SwiftUI
import MapKit

/// Where the map's hazard layer stands.
enum HazardLayerState: Equatable {
    case loading, ready, failed, weatherOff
}

/// SIGMET and G-AIRMET areas (a soft fill with a dashed outline) and pilot reports (a diamond), each with a badge that
/// carries the hazard's symbol and a three-bar severity mark. The dash pattern and width of an outline also show the
/// severity, so nothing rests on colour alone.
struct HazardLayerContent: MapContent {
    var overlays: [HazardMapLayer.Overlay]
    /// 0.25 to 1, from the legend's slider.
    var opacity: Double

    var body: some MapContent {
        ForEach(overlays) { o in
            if o.shape == .area {
                MapPolygon(coordinates: o.outline.map(\.cl))
                    .foregroundStyle(o.severity.color.opacity(HazardMapLayer.fillOpacity(o, layer: opacity)))
            }
            if o.shape != .point {
                MapPolyline(coordinates: o.outline.map(\.cl))
                    .stroke(o.severity.color.opacity((o.onRoute ? 0.95 : 0.6) * opacity),
                            style: StrokeStyle(lineWidth: CGFloat(HazardMapLayer.lineWidth(o.severity)), lineCap: .round, lineJoin: .round,
                                               dash: HazardMapLayer.dash(o.severity).map { CGFloat($0) }))
            }
            Annotation(HazardMapLayer.title(o), coordinate: o.anchor.cl) {
                HazardMapBadge(overlay: o)
                    .opacity(0.45 + 0.55 * opacity)
            }
        }
    }
}

/// The badge on an area (a capsule with a dashed edge) or a pilot report (a diamond).
struct HazardMapBadge: View {
    var overlay: HazardMapLayer.Overlay

    var body: some View {
        let sev = overlay.severity
        let symbols = HStack(spacing: 3) {
            Image(systemName: overlay.report.kind.systemImage).font(.caption.weight(.bold))
            Image(systemName: "cellularbars", variableValue: sev.bars).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(sev.color)
        Group {
            if overlay.shape == .point {
                symbols
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background {
                        HazardDiamond()
                            .fill(Theme.card)
                            .overlay(HazardDiamond().stroke(sev.color, lineWidth: 2))
                            .frame(width: 46, height: 46)
                    }
                    .frame(width: 46, height: 46)
            } else {
                symbols
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(Theme.card.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(sev.color, style: StrokeStyle(lineWidth: 1.5,
                                                                            dash: HazardMapLayer.dash(sev).map { CGFloat($0) * 0.6 })))
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .accessibilityHidden(true)
    }
}

/// A square stood on its corner: the shape of a pilot report, in the badge and in the legend.
struct HazardDiamond: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.midY))
        p.closeSubpath()
        return p
    }
}

/// A short straight line, for the legend's outline samples.
private struct LegendStroke: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        return p
    }
}

/// The hazard layer's legend: what each shape means, the severities on the map in words, bars and outline patterns,
/// the layer's opacity, and where the data comes from. Starts folded to one line, so the map stays clear.
struct HazardLegend: View {
    var overlays: [HazardMapLayer.Overlay]
    var state: HazardLayerState
    @Binding var opacity: Double
    var startsExpanded = false
    @State private var unfolded: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let expanded = unfolded ?? startsExpanded
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { unfolded = !expanded }
            } label: {
                HStack(spacing: 6) {
                    Label("Hazards", systemImage: "wind").font(.footnote.weight(.semibold))
                        .lineLimit(1).fixedSize()
                    if state == .ready && !overlays.isEmpty {
                        Text(verbatim: "\(overlays.count)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.muted.opacity(0.2), in: Capsule())
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: expanded ? "chevron.down" : "chevron.up")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Hazard legend"))
            .accessibilityValue(Text(expanded ? String(localized: "Shown") : String(localized: "Hidden")))
            .accessibilityHint(Text("Shows or hides the legend"))

            if expanded {
                status
                ForEach(HazardMapLayer.legend(overlays), id: \.self) { item in row(item) }
                VStack(alignment: .leading, spacing: 0) {
                    Text("Layer opacity").font(.caption2).foregroundStyle(Theme.muted)
                    Slider(value: Binding(get: { opacity }, set: { opacity = HazardMapLayer.clampedOpacity($0) }), in: 0.25...1)
                        .tint(Theme.sky)
                        .accessibilityLabel(Text("Hazard layer opacity"))
                        .accessibilityValue(Text("\(Int((opacity * 100).rounded())) percent"))
                        .controlSize(.small)
                }
                Text("Forecasts and pilot reports from aviationweather.gov. Not a promise of a smooth ride.")
                    .font(.caption2).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        // Folded, the legend hugs its one line so "Hazards" never breaks; unfolded it keeps a readable column.
        .frame(maxWidth: expanded ? 220 : nil, alignment: .leading)
        .fixedSize(horizontal: !expanded, vertical: false)
        .contrailGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var status: some View {
        switch state {
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking forecasts and pilot reports…").font(.caption).foregroundStyle(Theme.muted)
            }
        case .weatherOff:
            Text("Weather data is off in Settings.").font(.caption).foregroundStyle(Theme.muted)
        case .failed:
            Text("Couldn't reach the Aviation Weather Center. It will try again in a while.").font(.caption).foregroundStyle(Theme.muted)
        case .ready:
            if overlays.isEmpty {
                Text("Nothing reported near your route right now.").font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder
    private func row(_ item: HazardMapLayer.LegendItem) -> some View {
        HStack(spacing: 8) {
            Group {
                switch item {
                case .forecastArea:
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(Theme.muted, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .frame(width: 22, height: 14)
                case .pilotReport:
                    HazardDiamond().stroke(Theme.muted, lineWidth: 1.5).frame(width: 16, height: 16)
                case .severity(let s):
                    HStack(spacing: 2) {
                        LegendStroke()
                            .stroke(s.color, style: StrokeStyle(lineWidth: CGFloat(HazardMapLayer.lineWidth(s)), lineCap: .round,
                                                                dash: HazardMapLayer.dash(s).map { CGFloat($0) * 0.6 }))
                            .frame(width: 14, height: 8)
                        Image(systemName: "cellularbars", variableValue: s.bars).font(.caption2).foregroundStyle(s.color)
                    }
                }
            }
            .frame(width: 30)
            .accessibilityHidden(true)
            Text(text(item)).font(.caption2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func text(_ item: HazardMapLayer.LegendItem) -> String {
        switch item {
        case .forecastArea: return String(localized: "Pilot warning or forecast area")
        case .pilotReport: return String(localized: "Pilot report, with its age")
        case .severity(let s): return HazardMapLayer.severityWord(s)
        }
    }
}
