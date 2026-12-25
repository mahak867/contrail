import SwiftUI

// The row of filter chips over the sky chart, map and list in "What's that plane?": All, then one chip for each kind of
// plane about (airliners, business jets, private planes, helicopters, military) with how many there are. The groups
// and counts come from SkyPlaneFilter (pure, tested); the pick lives in the sky view only.

struct SkyFilterBar: View {
    /// The groups with a chip, in order.
    var groups: [SkyPlaneGroup]
    var counts: [SkyPlaneGroup: Int]
    /// The group shown now; nil for all planes.
    var selected: SkyPlaneGroup?
    var onSelect: (SkyPlaneGroup?) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: String(localized: "All"), count: total, group: nil)
                ForEach(groups, id: \.self) { g in
                    chip(title: SkyText.group(g), count: counts[g] ?? 0, group: g)
                }
            }
        }
        // The sky screen pads its content by 16 points; the row runs on to the screen edge.
        .chipRowBleed(16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Kinds of plane"))
    }

    private var total: Int {
        counts.values.reduce(0, +)
    }

    /// One chip: the group's name and its count (military planes with their shield), in the app's shared chip style.
    private func chip(title: String, count: Int, group: SkyPlaneGroup?) -> some View {
        FilterChip(title: title, systemImage: group == .military ? "shield.fill" : nil, count: count,
                   selected: selected == group) {
            onSelect(group)
        }
        .accessibilityLabel(SkyText.filterSpoken(title, count: count))
        .accessibilityHint(String(localized: "Shows only these planes on the chart, map and list"))
    }
}
