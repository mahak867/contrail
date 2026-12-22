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
                SkyFilterChip(title: String(localized: "All"), count: total, selected: selected == nil) {
                    onSelect(nil)
                }
                ForEach(groups, id: \.self) { g in
                    SkyFilterChip(title: SkyText.group(g), count: counts[g] ?? 0, military: g == .military,
                                  selected: selected == g) {
                        onSelect(g)
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
        .frame(maxWidth: 720)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Kinds of plane"))
    }

    private var total: Int {
        counts.values.reduce(0, +)
    }
}

/// One chip: the group's name and its count, filled in the sky colour when picked.
private struct SkyFilterChip: View {
    var title: String
    var count: Int
    var military = false
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if military {
                    Image(systemName: "shield.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(selected ? Color.primary : Theme.muted)
                }
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                Text(verbatim: Fmt.number(Double(count)))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(selected ? Theme.sky : Theme.muted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(chipFill, in: Capsule())
            .overlay(Capsule().stroke(selected ? Theme.sky.opacity(0.8) : Theme.line, lineWidth: selected ? 1.5 : 1))
            // A full-height touch target round the smaller pill.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .contrailAnimation(Theme.Motion.snappy, value: selected)
        .accessibilityLabel(SkyText.filterSpoken(title, count: count))
        .accessibilityHint(String(localized: "Shows only these planes on the chart, map and list"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var chipFill: Color {
        selected ? Theme.sky.opacity(0.16) : Theme.card
    }
}
