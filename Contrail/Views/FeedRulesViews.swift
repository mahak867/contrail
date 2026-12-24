import SwiftUI

// The flight feed's rules (FeedAgreement): agreed to once before a first post, comment or display name, and readable
// again from the feed's menu. Screenshot runs and UI tests count as agreed.

/// The rules as list sections, then the privacy policy and a way to reach the developer.
struct FeedRulesSections: View {
    /// Before agreeing, the footer says what tapping I agree means.
    var asksAgreement: Bool

    var body: some View {
        Section {
            ForEach(FeedAgreement.rules) { rule in
                FeedRuleRow(rule: rule)
            }
        } footer: {
            if asksAgreement {
                Text(String(localized: "By tapping I agree, you accept these rules. Everyone on this Contrail server's feed can see what you post."))
            } else {
                Text(String(localized: "You have agreed to these rules."))
            }
        }
        Section {
            NavigationLink {
                PrivacyPolicyView()
            } label: {
                Label(String(localized: "Privacy policy"), systemImage: "lock.shield")
            }
            .accessibilityIdentifier("feed.rules.privacy")
            FeedContactLink()
        }
    }
}

private struct FeedRuleRow: View {
    let rule: FeedAgreement.Rule

    var body: some View {
        Label {
            Text(rule.text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: rule.symbol)
                .foregroundStyle(Theme.route)
        }
        .padding(.vertical, 2)
    }
}

/// "Contact or report a problem": a new mail to the developer's address.
struct FeedContactLink: View {
    var body: some View {
        if let mail = AppLinks.mail(subject: String(localized: "Flight feed: a problem")) {
            Link(destination: mail) {
                Label(String(localized: "Contact or report a problem"), systemImage: "envelope")
            }
        }
    }
}

/// The I agree button pinned under the rules.
struct FeedRulesAgreeBar: View {
    var onAgree: () -> Void

    var body: some View {
        Button(action: onAgree) {
            Text(String(localized: "I agree"))
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.routeFill)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityIdentifier("feed.rules.agree")
    }
}

/// The rules on their own: from the feed's menu (with Done once agreed), or before a first comment (with I agree).
struct FeedRulesSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var needsAgreement: Bool { FeedAgreement.needsAgreement(settings: model.settings) }

    var body: some View {
        NavigationStack {
            List {
                FeedRulesSections(asksAgreement: needsAgreement)
            }
            .navigationTitle(Text(String(localized: "Flight feed rules")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .bottom) {
                if needsAgreement {
                    FeedRulesAgreeBar { agree() }
                }
            }
        }
        .accessibilityIdentifier("feed.rulesSheet")
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if needsAgreement {
                Button(String(localized: "Cancel")) { dismiss() }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if !needsAgreement {
                Button(String(localized: "Done")) { dismiss() }
            }
        }
    }

    private func agree() {
        model.settings.feedRulesAgreed = FeedAgreement.rulesVersion
        dismiss()
    }
}

/// The privacy policy as a sheet, from the feed's menu.
struct PrivacyPolicySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PrivacyPolicyView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done")) { dismiss() }
                    }
                }
        }
    }
}

extension View {
    /// The feed rules and the privacy policy as sheets, opened from the feed's menu.
    func feedInfoSheets(rules: Binding<Bool>, privacy: Binding<Bool>, model: AppModel) -> some View {
        sheet(isPresented: rules) {
            FeedRulesSheet().environmentObject(model)
        }
        .sheet(isPresented: privacy) {
            PrivacyPolicySheet()
        }
    }
}
