#if canImport(AlarmKit)
import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

/// Lock Screen and Dynamic Island look of Contrail's wake-up alarm while it counts down (Snooze 10) or is paused.
/// AlarmKit asks the app's widget extension for this presentation whenever an alarm has a countdown; the ringing
/// alert itself is drawn by the system with the title and buttons set in `WakeAlarms`.
@available(iOS 26.0, *)
struct WakeAlarmLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<WakeAlarmMetadata>.self) { ctx in
            WakeAlarmLockScreen(meta: ctx.attributes.metadata, state: ctx.state)
                .activityBackgroundTint(WTheme.bg)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(ctx.attributes.metadata.flatMap { URL(string: "contrail://open?id=\($0.flightID.uuidString)") })
        } dynamicIsland: { ctx in
            let meta = ctx.attributes.metadata
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(meta?.number ?? String(localized: "Wake-up"), systemImage: "alarm.fill")
                        .font(.headline).foregroundStyle(WTheme.route)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    WakeAlarmCountdown(state: ctx.state).font(.title3.monospacedDigit().weight(.semibold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let meta {
                        Text("Departs \(meta.fromCode) at \(Fmt.time(meta.departure, tz: TimeZone(identifier: meta.fromTZ) ?? .current))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "alarm.fill").foregroundStyle(WTheme.route)
            } compactTrailing: {
                WakeAlarmCountdown(state: ctx.state).monospacedDigit().frame(maxWidth: 56)
            } minimal: {
                Image(systemName: "alarm.fill").foregroundStyle(WTheme.route)
            }
            .keylineTint(WTheme.route)
        }
    }
}

/// The snooze countdown, "Paused", or the ring time.
@available(iOS 26.0, *)
struct WakeAlarmCountdown: View {
    var state: AlarmPresentationState

    var body: some View {
        if case .countdown(let c) = state.mode, c.fireDate > Date() {
            Text(timerInterval: Date()...c.fireDate, countsDown: true)
                .foregroundStyle(WTheme.sky)
                .contentTransition(.numericText(countsDown: true))
        } else if case .paused = state.mode {
            Text("Paused").foregroundStyle(WTheme.warn)
        } else {
            Image(systemName: "alarm.waves.left.and.right").foregroundStyle(WTheme.route)
                .accessibilityLabel(Text("Ringing"))
        }
    }
}

@available(iOS 26.0, *)
struct WakeAlarmLockScreen: View {
    var meta: WakeAlarmMetadata?
    var state: AlarmPresentationState

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "alarm.fill").font(.title).foregroundStyle(WTheme.route)
            VStack(alignment: .leading, spacing: 2) {
                Text(meta.map { String(localized: "Flight \($0.number) today") } ?? String(localized: "Wake-up"))
                    .font(.headline)
                if let meta {
                    Text("Departs \(meta.fromCode) at \(Fmt.time(meta.departure, tz: TimeZone(identifier: meta.fromTZ) ?? .current))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            WakeAlarmCountdown(state: state)
                .font(.title2.monospacedDigit().weight(.bold))
                .frame(maxWidth: 110, alignment: .trailing)
        }
        .padding(16)
        .foregroundStyle(.white)
    }
}
#endif
