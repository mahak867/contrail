import SwiftUI

/// Gate-change rule for the watch: the shared Flight.lastDepartureGateMove, flagged for 30 minutes like the Live Activity.
enum WatchGate {
    static let recentWindow: TimeInterval = 30 * 60

    /// `local` is a change the app itself saw arrive while it was open.
    static func recentlyChanged(_ f: Flight, local: Date?, now: Date) -> Bool {
        guard let d = [f.lastDepartureGateMove, local].compactMap({ $0 }).max() else { return false }
        return now.timeIntervalSince(d) < recentWindow
    }
}

/// High-contrast gate tile: solid fill, heavy rounded number, small label. Orange fill plus a warning glyph when the
/// gate moved recently (never colour alone). Always-On: outline only, so the screen stays dim.
struct WatchGateTile: View {
    var title: String
    var gate: String?
    var terminal: String?
    var changed: Bool = false
    /// Not confirmed for an hour (live data only): drawn grey with a clock, so an old gate never looks current.
    var stale: Bool = false
    @Environment(\.isLuminanceReduced) private var dimmed

    private var fill: Color { changed ? .orange : stale ? Color.gray : Color(red: 0.31, green: 0.82, blue: 1.0) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                if changed {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption2)
                        .symbolEffect(.bounce, value: gate)
                } else if stale {
                    Image(systemName: "clock").font(.caption2)
                }
                Text(title).font(.caption2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            Text(gate ?? "–")
                .font(.system(.title, design: .rounded).weight(.heavy))
                .lineLimit(1).minimumScaleFactor(0.4)
                .contentTransition(.numericText())
                .animation(.snappy, value: gate)
            if let t = terminal, !t.isEmpty {
                Text("T\(t)").font(.caption2.weight(.semibold)).lineLimit(1)
            }
        }
        .foregroundStyle(dimmed ? fill : Color.black)
        .padding(.vertical, 6).padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.3), value: changed)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            if dimmed { shape.stroke(fill, lineWidth: 2) } else { shape.fill(fill) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var label: String {
        guard let g = gate else { return String(localized: "Gate not assigned yet") }
        var s = terminal.map { String(localized: "Gate \(g), terminal \($0)") } ?? String(localized: "Gate \(g)")
        if changed { s += ". " + String(localized: "Gate changed recently") }
        else if stale { s += ". " + String(localized: "Not confirmed in the last hour") }
        return s
    }
}
