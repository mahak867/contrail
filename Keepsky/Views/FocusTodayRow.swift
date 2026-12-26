import SwiftUI

/// A quiet line at the top of My Flights while a Focus shows only today's flights, so nothing seems to have gone missing.
struct FocusTodayRow: View {
    var body: some View {
        Label {
            Text("A Focus is on: showing today's flights only.")
        } icon: {
            Image(systemName: "moon.circle.fill").foregroundStyle(Theme.sky)
        }
        .font(.footnote)
        .foregroundStyle(Theme.muted)
        .frame(minHeight: 32, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
