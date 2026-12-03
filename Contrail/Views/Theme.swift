import SwiftUI
import UIKit

/// Visual language: an airliner's navigation display. The active route is drawn in the magenta
/// that flight-management systems use for it; everything else stays quiet and legible.
enum Theme {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    static let route = dyn(0xC2187A, 0xFF4FB8)      // FMS magenta
    static let sky = dyn(0x0B7DA3, 0x4FD2FF)        // altitude / live data cyan
    static let ok = dyn(0x1A7F4B, 0x3CCF8E)
    static let warn = dyn(0xB26A00, 0xFFB547)
    static let bad = dyn(0xC62F2F, 0xFF6B6B)
    static let card = dyn(0xFFFFFF, 0x111A27)
    static let ground = dyn(0xEEF1F5, 0x070B12)
    static let line = dyn(0xD5DBE3, 0x223044)
    static let muted = dyn(0x5A6678, 0x8B98AB)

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
                Label(title.uppercased(), systemImage: systemImage ?? "circle")
                    .font(.caption.weight(.semibold))
                    .kerning(0.8)
                    .foregroundStyle(Theme.muted)
                    .labelStyle(.titleAndIcon)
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

    var body: some View {
        let ph = FlightClock.phase(flight, at: now)
        let d = ph.hasDeparted ? flight.arrival.delayMinutes : flight.departure.delayMinutes
        let text: String = {
            switch ph {
            case .scheduled, .checkIn: return d >= 5 ? Fmt.delay(d) : (ph == .checkIn ? "Check-in open" : "On time")
            case .arrived: return d >= 5 ? "Arrived \(Fmt.delay(d))" : "Arrived on time"
            default: return ph.label
            }
        }()
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(Theme.color(for: ph, delay: d))
            .background(Theme.color(for: ph, delay: d).opacity(0.14), in: Capsule())
            .accessibilityLabel("Status: \(text)")
    }
}

struct KeyValue: View {
    var key: String
    var value: String
    var mono = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(.caption).foregroundStyle(Theme.muted)
            Text(value).font(mono ? .body.monospacedDigit().weight(.semibold) : .body.weight(.semibold))
                .lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: compact ? 12 : 18)
        .accessibilityLabel("Flight progress \(Int(p * 100)) percent")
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
