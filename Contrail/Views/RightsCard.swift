import SwiftUI

/// "Your rights" card: what the airline may owe you once a flight is badly delayed or cancelled,
/// under each set of rules that covers the trip, with a claim summary you can paste or send.
struct RightsCard: View {
    var flight: Flight

    var body: some View {
        let findings = PassengerRights.assess(flight)
        DetailCard(title: String(localized: "Your rights"), systemImage: "checkmark.shield", accent: Theme.warn, glow: Theme.Hero.delays.glow) {
            ForEach(Array(findings.enumerated()), id: \.element.regime) { index, finding in
                if index > 0 { Divider().overlay(Theme.hairline) }
                VStack(alignment: .leading, spacing: 6) {
                    Text(finding.regime.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                    Label(finding.headline, systemImage: finding.amount == nil ? "arrow.uturn.backward.circle" : "banknote")
                        .font(.headline)
                        .foregroundStyle(finding.amount == nil ? Color.primary : Theme.warn)
                    ForEach(finding.items, id: \.self) { item in
                        Label(item, systemImage: "circle.fill").font(.footnote).labelStyle(BulletLabel())
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ShareLink(item: PassengerRights.claimSummary(flight, findings: findings)) {
                Label(String(localized: "Share a claim summary"), systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(Theme.route)
            Text("Airlines don't owe compensation when the cause was outside their control, such as severe weather or an air traffic control restriction. This is a guide to the published rules, not legal advice.")
                .font(.caption2)
                .foregroundStyle(Theme.muted)
        }
    }
}
