import AppIntents
import SwiftUI
import WidgetKit

/// Control Center, Lock Screen and Action button control (iOS 18): shows the next flight's gate or time and opens it.
@available(iOS 18.0, *)
struct NextFlightControl: ControlWidget {
    static let kind = "app.contrail.control.nextFlight"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { value in
            ControlWidgetButton(action: OpenNextFlightIntent()) {
                Label(value.title, systemImage: value.symbol)
            }
        }
        .displayName("Next flight")
        .description("Shows your next flight's gate or time and opens it in Contrail.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: NextFlightControlValue {
            NextFlightControlValue(title: String(localized: "Next flight"), symbol: "airplane.departure")
        }

        func currentValue() async throws -> NextFlightControlValue {
            NextFlightControlValue.current(flights: SharedStore.loadFlights(), now: .now)
        }
    }
}

/// Refresh control: checks every flight in the app without opening it, and shows when they were last checked.
/// It doesn't bring the app forward, so watchOS 26 can also offer it on Apple Watch.
@available(iOS 18.0, *)
struct RefreshFlightsControl: ControlWidget {
    static let kind = "app.contrail.control.refresh"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { value in
            ControlWidgetButton(action: RefreshFlightsIntent()) {
                Label(value.title, systemImage: "arrow.clockwise")
            }
            .tint(WTheme.sky)
        }
        .displayName("Refresh flights")
        .description("Checks your flights for new times, gates and delays.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: RefreshControlValue { RefreshControlValue(title: String(localized: "Refresh flights"), checkedAt: nil) }

        func currentValue() async throws -> RefreshControlValue { RefreshControlValue.stored() }
    }
}

/// Live Activity control: one tap (or one Action button press) on travel day puts the next flight on the Lock Screen
/// and in the Dynamic Island; another takes it off.
@available(iOS 18.0, *)
struct LiveActivityControl: ControlWidget {
    static let kind = "app.contrail.control.liveActivity"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { isOn in
            ControlWidgetToggle(isOn: isOn, action: ToggleFlightLiveActivityIntent()) {
                Text("Flight Live Activity")
            } valueLabel: { on in
                Label(on ? String(localized: "On Lock Screen") : String(localized: "Off"),
                      systemImage: on ? "airplane.circle.fill" : "airplane.circle")
            }
            .tint(WTheme.route)
        }
        .displayName("Flight Live Activity")
        .description("Shows your current or next flight on the Lock Screen and in the Dynamic Island.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool { LiveActivityControlState.current() }
    }
}

/// Small refresh button for the medium widget (iOS 17 interactive widgets). It runs the refresh in the app.
struct WidgetRefreshButton: View {
    var size: CGFloat = 24

    var body: some View {
        Button(intent: RefreshFlightsIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WTheme.sky)
                .frame(width: size, height: size * 0.84)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Refresh flights"))
    }
}
