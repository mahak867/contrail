import SwiftUI
import TipKit

/// Shared state the tips key off, so none of them appear while onboarding is still on screen.
enum ContrailTipState {
    @Parameter static var onboarded: Bool = false
}

/// Attach with `TipView(DetailPanelTip())` above the first card, or `.popoverTip(DetailPanelTip())` on the panel handle.
struct DetailPanelTip: Tip {
    var title: Text { Text("Swipe up for more") }
    var message: Text? { Text("Pull the panel up to see the gate, aircraft, weather and where each time came from.") }
    var image: Image? { Image(systemName: "chevron.up") }
    var rules: [Rule] { #Rule(ContrailTipState.$onboarded) { $0 == true } }
    var options: [any TipOption] { Tips.MaxDisplayCount(2) }
}

/// Attach with `.popoverTip(GateBadgeTip())` on the tappable gate badge in the detail view.
struct GateBadgeTip: Tip {
    var title: Text { Text("Tap the gate to see it on the map") }
    var message: Text? { Text("Contrail shows where the gate is and how far you are from it.") }
    var image: Image? { Image(systemName: "mappin.and.ellipse") }
    var rules: [Rule] { #Rule(ContrailTipState.$onboarded) { $0 == true } }
    var options: [any TipOption] { Tips.MaxDisplayCount(2) }
}

/// Shown inline in the Flights list.
struct RowActionsTip: Tip {
    var title: Text { Text("Touch and hold a flight") }
    var message: Text? { Text("Share it, copy the number, open the airport in Maps or add it to your calendar.") }
    var image: Image? { Image(systemName: "hand.tap") }
    var rules: [Rule] { #Rule(ContrailTipState.$onboarded) { $0 == true } }
    var options: [any TipOption] { Tips.MaxDisplayCount(2) }
}
