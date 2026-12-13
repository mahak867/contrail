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

/// Small refresh button for the medium widget (iOS 17 interactive widgets). It runs the refresh in the app.
struct WidgetRefreshButton: View {
    var body: some View {
        Button(intent: RefreshFlightsIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WTheme.sky)
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Refresh flights"))
    }
}
