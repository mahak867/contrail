import SwiftUI
import UserNotifications
import WatchKit

/// Long-look notification for Contrail's alerts on the watch. The iPhone's notification names the flight
/// (`flightID` in its user info); the watch already holds that flight, so the look is drawn from it: the new gate
/// big, the old one struck through, the walk from your previous gate, the new time. The actions (Show gate, Mute)
/// come from the iPhone's category, so muting from the wrist mutes on the iPhone.
class ContrailNotificationController: WKUserNotificationHostingController<WatchNotificationView> {
    private var model = WatchNotificationModel(style: .general, title: "", body: "")

    override var body: WatchNotificationView { WatchNotificationView(model: model) }

    override func didReceive(_ notification: UNNotification) {
        let c = notification.request.content
        let id = (c.userInfo["flightID"] as? String).flatMap(UUID.init(uuidString:))
        let flights = SharedStore.loadFlights()
        let flight = id.flatMap { id in flights.first { $0.id == id } }
        model = WatchNotificationModel.make(category: c.categoryIdentifier, title: c.title, body: c.body, flight: flight,
                                            flights: flights, info: SharedStore.loadWatchInfo(), now: Date())
        setNeedsBodyUpdate()
        // The system has already tapped once for the notification; follow with this alert's own pattern so the
        // kind of news can be told without reading.
        if let kind = model.haptic {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { WatchHapticPlayer.play(kind) }
        }
    }
}

final class GateNotificationController: ContrailNotificationController {}
final class BoardingNotificationController: ContrailNotificationController {}
final class DelayNotificationController: ContrailNotificationController {}
final class CancelledNotificationController: ContrailNotificationController {}
final class DivertedNotificationController: ContrailNotificationController {}
final class GeneralNotificationController: ContrailNotificationController {}
final class CombinedNotificationController: ContrailNotificationController {}

struct WatchNotificationView: View {
    var model: WatchNotificationModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    private var accent: Color {
        switch model.style {
        case .gate, .delay: return .orange
        case .boarding: return .yellow
        case .landed: return .green
        case .cancelled, .diverted: return .red
        case .general: return WatchStyle.sky
        }
    }

    private var symbol: String {
        switch model.style {
        case .gate: return WatchAlertKind.gateChange.symbol
        case .boarding: return WatchAlertKind.boarding.symbol
        case .delay: return WatchAlertKind.delayWorse.symbol
        case .landed: return WatchAlertKind.landed.symbol
        case .cancelled: return WatchAlertKind.cancelled.symbol
        case .diverted: return WatchAlertKind.diverted.symbol
        case .general: return "airplane"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol).foregroundStyle(accent).accessibilityHidden(true)
                    .symbolEffect(.bounce, value: shown)
                Text(model.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            if let r = model.route {
                Text(r).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            if let v = model.tileValue {
                tile(v)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.85)
                    .opacity(shown || reduceMotion ? 1 : 0)
            }
            if let w = model.walkText {
                Label(w, systemImage: model.walkSymbol ?? "figure.walk").font(.caption.weight(.semibold)).monospacedDigit()
            }
            if model.timeLine != nil || model.delayText != nil {
                HStack(spacing: 6) {
                    if let t = model.timeLine { Text(t).monospacedDigit() }
                    if let d = model.delayText { Text(d).foregroundStyle(accent) }
                }
                .font(.footnote.weight(.semibold))
            }
            if !model.body.isEmpty {
                Text(model.body).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { shown = true } }
    }

    /// The fact to act on, drawn big: the new gate (old one struck through), the arrival gate, the belt.
    private func tile(_ value: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(spacing: 0) {
                Text(model.tileTitle ?? "").font(.caption2.weight(.bold))
                Text(value)
                    .font(.system(size: 40, weight: .heavy, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.4)
                if let t = model.terminal, !t.isEmpty {
                    Text("T\(t)").font(.caption2.weight(.semibold))
                }
            }
            .foregroundStyle(Color.black)
            .padding(.vertical, 6).padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(accent))
            if let old = model.oldValue {
                VStack(spacing: 0) {
                    Text("WAS").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    Text(old).font(.system(.title3, design: .rounded).weight(.bold)).strikethrough()
                        .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tileSpoken(value))
    }

    private func tileSpoken(_ value: String) -> String {
        var s = "\(model.tileTitle ?? "") \(value)"
        if let t = model.terminal, !t.isEmpty { s += ", " + String(localized: "terminal \(t)") }
        if let old = model.oldValue { s += ", " + String(localized: "was \(old)") }
        return s
    }
}
