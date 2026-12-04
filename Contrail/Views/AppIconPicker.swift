import SwiftUI
import UIKit

/// Lets the user switch between Contrail's alternate home-screen icons.
/// Previews come from `IconPreview-*` image sets because app icons can't be loaded with `Image(name)`.
struct AppIconPicker: View {
    @EnvironmentObject var model: AppModel
    @State private var current: String? = nil
    @State private var failed = false
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 72

    private struct Choice: Identifiable {
        let name: String?          // nil = primary icon
        let title: String
        let preview: String
        var id: String { name ?? "AppIcon" }
    }

    private let choices: [Choice] = [
        Choice(name: nil, title: String(localized: "Default"), preview: "IconPreview-Default"),
        Choice(name: "AppIcon-Night", title: String(localized: "Night"), preview: "IconPreview-Night"),
        Choice(name: "AppIcon-Sunrise", title: String(localized: "Sunrise"), preview: "IconPreview-Sunrise"),
    ]

    init() {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if UIApplication.shared.supportsAlternateIcons {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: iconSize + 16, maximum: iconSize + 48), spacing: 16)], spacing: 16) {
                    ForEach(choices) { c in
                        Button { select(c) } label: { tile(c) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(c.title) icon")
                            .accessibilityHint(isSelected(c) ? String(localized: "Current app icon") : String(localized: "Changes the app icon"))
                            .accessibilityAddTraits(isSelected(c) ? [.isSelected] : [])
                    }
                }
                if failed {
                    Label("Couldn't change the icon. Try again in a moment.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.bad)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            } else {
                Text("Alternate icons aren't available on this device.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .onAppear { current = UIApplication.shared.alternateIconName ?? model.settings.appIcon }
        .sensoryFeedback(.selection, trigger: current)
    }

    private func isSelected(_ c: Choice) -> Bool { c.name == current }

    private func tile(_ c: Choice) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Image(c.preview)
                    .resizable().scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(isSelected(c) ? Theme.route : Color.primary.opacity(0.12), lineWidth: isSelected(c) ? 3 : 1)
                    )
                if isSelected(c) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Theme.route)
                        .offset(x: 6, y: 6)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: iconSize + 8, height: iconSize + 8)
            Text(c.title).font(.caption).foregroundStyle(isSelected(c) ? Color.primary : Color.secondary)
        }
        .frame(maxWidth: .infinity)
        .contrailAnimation(Theme.Motion.snappy, value: current)
    }

    private func select(_ c: Choice) {
        guard c.name != current else { return }
        failed = false
        UIApplication.shared.setAlternateIconName(c.name) { error in
            DispatchQueue.main.async {
                if error == nil {
                    current = c.name
                    model.settings.appIcon = c.name
                } else {
                    failed = true
                }
            }
        }
    }
}
