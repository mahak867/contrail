import SwiftUI

/// Feed menu › Linked devices: link a browser or another phone to this device's feed account with a code, see and
/// sign out the devices that have it, or use an account from another device here (Services/FeedLinks.swift).
struct FeedLinksSheet: View {
    /// The feed's routes, to load its posts again after this device changed accounts.
    var routes: [String]
    @ObservedObject private var store = FlightFeedStore.shared
    @ObservedObject private var network = FeedConnectivity.shared
    @StateObject private var model = FeedLinksModel()
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var signingOut: FeedLinkedDevice?
    @State private var confirmsJoin = false

    var body: some View {
        NavigationStack {
            List {
                messages
                if store.account != nil {
                    codeSection
                    devicesSection
                }
                if model.hasOtherAccount {
                    switchSection
                }
                if store.account == nil || !model.hasOtherAccount {
                    joinSection
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .navigationTitle(Text("Linked devices"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await model.load() }
            .task { await model.load() }
            .task(id: model.shown) { await model.watchForNewDevice() }
            .onChange(of: network.isOnline) { _, online in
                if online { Task { await model.load() } }
            }
            .alert(Text("Sign out this device?"), isPresented: signOutShown, presenting: signingOut) { device in
                Button("Sign out", role: .destructive) { Task { await model.signOut(device) } }
                Button("Cancel", role: .cancel) {}
            } message: { device in
                Text("\(device.title) can't use this feed account any more, unless you link it again.")
            }
            .alert(Text("Use the other account on this device?"), isPresented: $confirmsJoin) {
                Button("Use the other account") { join() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The feed account \(store.account?.displayName ?? "") stays separate: its posts stay up and nothing is merged. You can switch back to it here.")
            }
        }
        .accessibilityIdentifier("feed.links")
    }

    private var signOutShown: Binding<Bool> {
        Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } })
    }

    // MARK: Messages

    @ViewBuilder private var messages: some View {
        if !network.isOnline {
            note(String(localized: "You're offline. Linking devices needs a connection."), symbol: "wifi.slash", tint: Theme.muted)
        }
        if let success = model.success {
            note(success, symbol: "checkmark.circle.fill", tint: Theme.ok)
        }
        if let problem = model.problem {
            Section { FeedLinkFailureLabel(failure: problem) }
                .listRowBackground(Theme.card)
        }
    }

    private func note(_ text: String, symbol: String, tint: Color) -> some View {
        Section {
            Label {
                Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
        }
        .listRowBackground(Theme.card)
    }

    // MARK: A code for another device

    private var codeSection: some View {
        Section {
            if let shown = model.shown {
                FeedLinkCodeView(shown: shown)
            }
            Button {
                Task { await model.makeCode() }
            } label: {
                if model.shown == nil {
                    Label("Link a browser or phone", systemImage: "plus.circle")
                } else {
                    Label("Get a new code", systemImage: "arrow.clockwise")
                }
            }
            .disabled(model.isWorking || !network.isOnline)
            .accessibilityIdentifier("feed.links.make")
        } footer: {
            if model.shown == nil {
                Text("A code lets another browser or phone post, like and comment from your feed account.")
            } else {
                Text("On the other device, open the flight feed in Contrail, choose Linked devices, then “Use an account from another device”, and type this code.")
            }
        }
        .listRowBackground(Theme.card)
    }

    // MARK: Devices

    private var devicesSection: some View {
        Section {
            ForEach(model.devices) { device in
                FeedLinkedDeviceRow(device: device, isBusy: model.isWorking || !network.isOnline,
                                    canSignOut: model.devices.first(where: \.current)?.kind == "device") { signingOut = device }
            }
            if let failure = model.loadFailure {
                FeedLinkFailureLabel(failure: failure)
                if failure.isRetryable {
                    Button("Try again") { Task { await model.load() } }
                        .disabled(model.isLoading)
                }
            } else if model.devices.isEmpty && model.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(Text("Loading"))
            }
        } header: {
            Text("Devices with this account").accessibilityAddTraits(.isHeader)
        } footer: {
            Text("Only the device that made the account can sign out the others. Sign out any you don't know from there.")
        }
        .listRowBackground(Theme.card)
    }

    // MARK: An account from another device

    private var joinSection: some View {
        Section {
            TextField("Code from the other device", text: $typed)
                .font(.body.monospaced())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityIdentifier("feed.links.code")
            Button("Use that account") {
                if store.account == nil { join() } else { confirmsJoin = true }
            }
            .disabled(FeedLinkRules.cleanCode(typed) == nil || model.isWorking || !network.isOnline)
            .accessibilityIdentifier("feed.links.join")
        } header: {
            Text("Use an account from another device").accessibilityAddTraits(.isHeader)
        } footer: {
            if let name = store.account?.displayName {
                Text("On the other device, choose “Link a browser or phone” and type its code here. The account \(name) stays separate, and you can switch back to it.")
            } else {
                Text("This device has no feed account yet. If you have one on another device, choose “Link a browser or phone” there and type its code here.")
            }
        }
        .listRowBackground(Theme.card)
    }

    private func join() {
        Task {
            if await model.join(code: typed, routes: routes) { typed = "" }
        }
    }

    // MARK: This device's other account

    private var switchSection: some View {
        Section {
            Button {
                Task { await model.switchAccount(routes: routes) }
            } label: {
                Label("Switch to the other account", systemImage: "arrow.left.arrow.right")
            }
            .disabled(model.isWorking || !network.isOnline)
            .accessibilityIdentifier("feed.links.switch")
        } footer: {
            Text("This device can open two feed accounts, one at a time. Their posts stay separate.")
        }
        .listRowBackground(Theme.card)
    }
}

/// The code in large type, how long it still works, and the warning not to give it away.
private struct FeedLinkCodeView: View {
    let shown: FeedLinksModel.ShownCode

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = FeedLinkRules.secondsLeft(until: shown.deadline, now: context.date)
            VStack(spacing: 10) {
                Text(verbatim: shown.code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .strikethrough(left == 0)
                    .foregroundStyle(left == 0 ? Theme.muted : Color.primary)
                    .privacySensitive()
                    .accessibilityLabel(Text(verbatim: FeedLinkRules.spoken(shown.code)))
                    .accessibilityIdentifier("feed.links.shown")
                if left > 0 {
                    Text("Works for another \(FeedLinkRules.countdown(left))")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                        .accessibilityAddTraits(.updatesFrequently)
                } else {
                    Text("This code has expired. Get a new one.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.warn)
                }
                Label("Never share this code with anyone. Whoever types it can use your feed account.", systemImage: "exclamationmark.shield")
                    .font(.footnote)
                    .foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

private struct FeedLinkedDeviceRow: View {
    let device: FeedLinkedDevice
    var isBusy: Bool
    /// Only the account's first device signs others out; the server refuses it from any other.
    var canSignOut: Bool
    var onSignOut: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                about
                Spacer(minLength: 8)
                signOutButton
            }
            // Large text: the button goes under the name.
            VStack(alignment: .leading, spacing: 8) {
                about
                signOutButton
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("feed.links.device.\(device.id)")
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: device.title).font(.body)
            if device.current {
                Text("This device").font(.footnote).foregroundStyle(Theme.ok)
            } else {
                Text("Since \(device.added.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var signOutButton: some View {
        if !device.current && canSignOut {
            Button("Sign out", role: .destructive, action: onSignOut)
                .buttonStyle(.bordered)
                .disabled(isBusy)
                .accessibilityLabel(Text("Sign out \(device.title)"))
        }
    }
}

/// What went wrong, with a wait that counts down by itself after a 429.
private struct FeedLinkFailureLabel: View {
    let failure: FeedFailure

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Label {
                Text(failure.message(now: context.date)).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: failure.isRateLimited ? "hourglass" : "exclamationmark.triangle")
            }
            .font(.subheadline)
            .foregroundStyle(Theme.warn)
        }
    }
}
