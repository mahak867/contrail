import AppIntents
import SwiftUI
import WidgetKit

/// "Show my gate" (iOS 18): a Control Center, Lock Screen and Action button control whose value is your gate, set
/// large, with the flight under it. Tapping it opens Contrail on that flight, as the Next flight control does.
/// The value comes from `GateGlance` (Shared, unit tested).
@available(iOS 18.0, *)
struct ShowGateControl: ControlWidget {
    static let kind = "app.contrail.control.gate"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { glance in
            ControlWidgetButton(action: OpenNextFlightIntent()) {
                Label {
                    Text(glance.value.isEmpty ? String(localized: "My gate") : glance.value)
                    Text(glance.caption)
                } icon: {
                    Image(systemName: glance.symbol)
                }
            }
            .tint(glance.changed ? WTheme.warn : WTheme.sky)
        }
        .displayName("Show my gate")
        .description("Your gate, big, for the current or next flight. Tap to open the flight.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: GateGlance {
            GateGlance(value: "B32", caption: String(localized: "Gate"), flightID: nil, changed: false, symbol: "door.left.hand.open")
        }

        func currentValue() async throws -> GateGlance {
            GateGlance.current(flights: SharedStore.loadFlights(), now: .now)
        }
    }
}
