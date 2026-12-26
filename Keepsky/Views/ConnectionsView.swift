import SwiftUI

// Friends with a feed account, at the top of the Friends screen: who wants to connect, who is connected, and comparing
// totals with them (App/FriendsModel.swift). Connecting and answering are free; starting a comparison is part of
// Premium, and the server decides who may.

/// What the section can open over the Friends screen.
enum ConnectionsSheet: Identifiable, Equatable {
    case connect
    case agree(Friend)

    var id: String {
        switch self {
        case .connect: return "connect"
        case .agree(let f): return f.id
        }
    }
}

/// Loads the friends and shows the section's sheets. On the whole list, as a modifier on a section is put on every row.
struct ConnectionsPresenter: ViewModifier {
    @Binding var sheet: ConnectionsSheet?
    @Binding var explainsPremium: Bool
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var friends = FriendsModel.shared
    @ObservedObject private var store = FlightFeedStore.shared

    func body(content: Content) -> some View {
        content
            .task(id: store.account?.id) { await friends.load(flights: model.myFlights) }
            .task { await openForScreenshot() }
            .sheet(item: $sheet) { shown in
                switch shown {
                case .connect: ConnectSheet().environmentObject(model).onDisappear { friends.clearMessages() }
                case .agree(let f): AgreeSheet(friend: f).environmentObject(model)
                }
            }
            .alert(Text("Comparing is part of Keepsky Premium"), isPresented: $explainsPremium) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Only the person who asks needs it. If a friend asks you, saying yes is free.")
            }
    }

    /// `-keepsky.shot.friends connect|agree`: opens that sheet over the list for the screenshot.
    private func openForScreenshot() async {
        guard let screen = ScreenshotScenario.friendsScreen, screen != "compare" else { return }
        while friends.list == nil, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 600_000_000)
        if screen == "connect" { sheet = .connect }
        if screen == "agree", let f = friends.list?.friends.first(where: { $0.comparing == .asks }) { sheet = .agree(f) }
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        ScreenshotScenario.markReady()
    }
}

/// The section in the Friends list.
struct ConnectionsSection: View {
    @Binding var sheet: ConnectionsSheet?
    @Binding var explainsPremium: Bool
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var friends = FriendsModel.shared
    @ObservedObject private var store = FlightFeedStore.shared

    private var people: [Friend] { friends.list?.friends ?? [] }
    private var requests: [FriendRequest] { friends.list?.requests ?? [] }

    var body: some View {
        Section {
            header
            if people.isEmpty && requests.isEmpty { empty }
            messages
            ForEach(requests) { r in
                FriendRequestRow(request: r, isBusy: friends.isWorking) { yes in
                    Task { await friends.answer(r, yes: yes, flights: model.myFlights) }
                }
                .friendListRow()
            }
            ForEach(people) { f in row(f).friendListRow() }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            FriendsSectionTitle(title: people.isEmpty ? String(localized: "Connect with your friends") : String(localized: "Your friends"), avatarName: nil)
            if !people.isEmpty || !requests.isEmpty {
                Button { sheet = .connect } label: { Label("Connect", systemImage: "plus").font(.subheadline.weight(.semibold)) }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .padding(.top, 14)
                    .accessibilityIdentifier("friends.connect")
            }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 2, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var empty: some View {
        if friends.isLoading && friends.list == nil {
            ProgressView().frame(maxWidth: .infinity, minHeight: 60).accessibilityLabel(Text("Loading your friends"))
                .friendListRow(separator: false)
        } else {
            Text("Send your link or show the code. Once you're connected, you can compare how far you've both flown.")
                .font(.subheadline).foregroundStyle(Theme.muted)
                .friendListRow(separator: false)
            Button { sheet = .connect } label: {
                Label("Connect", systemImage: "person.badge.plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(Theme.routeFill)
            .controlSize(.large)
            .accessibilityIdentifier("friends.connect")
            .friendListRow(separator: false)
        }
    }

    @ViewBuilder private var messages: some View {
        if let failure = friends.loadFailure, store.account != nil {
            VStack(alignment: .leading, spacing: 6) {
                FeedLinkFailureLabel(failure: failure)
                if failure.isRetryable {
                    Button("Try again") { Task { await friends.load(flights: model.myFlights) } }.buttonStyle(.borderless)
                }
            }
            .friendListRow(separator: false)
        }
        if sheet == nil {
            if let problem = friends.problem { FeedLinkFailureLabel(failure: problem).friendListRow(separator: false) }
            if let success = friends.success { SuccessLine(text: success).friendListRow(separator: false) }
        }
    }

    @ViewBuilder private func row(_ f: Friend) -> some View {
        if f.comparing == .on {
            NavigationLink(value: CompareRoute(id: f.id, name: f.displayName)) {
                who(f, f.totals.map { "\(FriendRules.flights($0.flights)), \(FriendRules.countries($0.countries))" } ?? String(localized: "Comparing"))
            }
            .accessibilityIdentifier("friends.compare.\(f.id)")
        } else {
            HStack(spacing: 12) {
                switch f.comparing {
                case .asked: who(f, String(localized: "Waiting for \(f.firstName) to say yes"))
                case .asks: who(f, String(localized: "Wants to compare with you"))
                default: who(f, String(localized: "Not comparing yet"))
                }
                Spacer(minLength: 8)
                action(f)
            }
        }
    }

    @ViewBuilder private func action(_ f: Friend) -> some View {
        switch f.comparing {
        case .asks:
            Button("Look") { sheet = .agree(f) }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                .accessibilityLabel(Text("Look at what \(f.firstName) asks"))
                .accessibilityIdentifier("friends.look.\(f.id)")
        case .asked:
            Menu {
                Button("Take it back", systemImage: "arrow.uturn.backward", role: .destructive) {
                    Task { _ = await friends.stop(f.id, flights: model.myFlights) }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("More for \(f.firstName)"))
        default:
            Button("Compare") {
                if friends.list?.mayAsk == true { sheet = .agree(f) } else { explainsPremium = true }
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(Text("Compare with \(f.firstName)"))
            .accessibilityIdentifier("friends.ask.\(f.id)")
        }
    }

    private func who(_ f: Friend, _ line: String) -> some View { FriendLine(author: f.author, line: line) }
}

/// Picture, name and one line under it.
private struct FriendLine: View {
    var author: FeedAuthor
    var line: String

    var body: some View {
        HStack(spacing: 12) {
            FeedAvatarImage(author: author, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: author.displayName).font(.headline).lineLimit(2)
                Text(verbatim: line).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct SuccessLine: View {
    var text: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
        }
        .font(.subheadline)
    }
}

private struct FriendRequestRow: View {
    var request: FriendRequest
    var isBusy: Bool
    var answer: (Bool) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                line
                Spacer(minLength: 8)
                buttons
            }
            VStack(alignment: .leading, spacing: 4) {
                line
                buttons
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("friends.request.\(request.id)")
    }

    private var line: some View {
        FriendLine(author: request.author, line: request.via == "link" ? String(localized: "Opened your link") : String(localized: "Typed your code"))
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Not now") { answer(false) }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text("Not now, \(request.displayName)"))
            Button("Accept") { answer(true) }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                .accessibilityLabel(Text("Accept \(request.displayName)"))
        }
        .disabled(isBusy)
        .fixedSize()
    }
}

// MARK: - Connect

/// Ways to connect: a code to scan, a link to send, or a friend's code to type. Nobody is added until the owner of the
/// code says yes.
struct ConnectSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var friends = FriendsModel.shared
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var typed = ""
    @State private var found: InvitePerson?
    @State private var askedOnce = false

    private var invite: FriendInvite? { friends.list?.invite }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if case .unavailable(let why) = store.mode {
                        FeedLinkFailureLabel(failure: .permanent(why.localizedDescription))
                    } else if store.account == nil {
                        nameFirst
                    } else {
                        if let problem = friends.problem { FeedLinkFailureLabel(failure: problem) }
                        if let success = friends.success { SuccessLine(text: success) }
                        yourLink
                        Divider()
                        theirCode
                    }
                }
                .padding(20)
                .readableWidth()
            }
            .background(Theme.sheet)
            .navigationTitle(Text("Connect with your friends"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $naming) { FeedNameSheet().environmentObject(model) }
            .task(id: store.account?.id) { await prepare() }
        }
        .accessibilityIdentifier("friends.connect.sheet")
    }

    private func prepare() async {
        guard store.account != nil else { return }
        if friends.list == nil { await friends.load(flights: model.myFlights) }
        if friends.list != nil, invite == nil, !askedOnce {
            askedOnce = true
            await friends.makeInvite()
        }
    }

    private var nameFirst: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("First, pick the name your friends will see. No sign-in needed.").font(.body)
            Button("Pick your name") { naming = true }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                .controlSize(.large)
                .accessibilityIdentifier("friends.pickname")
        }
    }

    @ViewBuilder private var yourLink: some View {
        if let invite {
            InviteTicket(invite: invite)
            if let link = invite.link {
                ShareLink(item: link) {
                    Label("Send your link", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                .controlSize(.large)
            }
            PrivacyLine(text: String(localized: "Your friend sees your name and picture. You say yes before they're added, and then you follow each other in the feed."))
            Button("Make a new link to stop this one") { Task { await friends.makeInvite() } }
                .font(.footnote.weight(.semibold))
                .disabled(friends.isWorking)
                .frame(minHeight: 44)
        } else if friends.isWorking || friends.isLoading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 180).accessibilityLabel(Text("Making your link"))
        } else {
            if let failure = friends.loadFailure { FeedLinkFailureLabel(failure: failure) }
            Button("Try again") {
                Task {
                    await friends.load(flights: model.myFlights)
                    if friends.list != nil, invite == nil { await friends.makeInvite() }
                }
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: A friend's code

    private var theirCode: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Have a friend's code?").font(.headline).accessibilityAddTraits(.isHeader)
            if let found {
                FriendLine(author: found.person, line: found.friends ? String(localized: "You're connected already") : String(localized: "They say yes, then you follow each other"))
                HStack(spacing: 8) {
                    Button("Not now") { self.found = nil }.buttonStyle(.bordered)
                    if !found.friends {
                        Button("Ask to connect") { ask(found.person) }
                            .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                            .accessibilityIdentifier("friends.ask")
                    }
                }
                .disabled(friends.isWorking)
            } else {
                HStack(spacing: 8) {
                    TextField("8 letters and numbers", text: $typed)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.go)
                        .onSubmit(look)
                        .accessibilityIdentifier("friends.code")
                    Button("Connect", action: look)
                        .buttonStyle(.bordered)
                        .disabled(FriendRules.readCode(typed) == nil || friends.isWorking)
                        .accessibilityIdentifier("friends.code.go")
                }
            }
        }
    }

    private func look() {
        guard FriendRules.readCode(typed) != nil else { return }
        Task { found = await friends.whoInvites(code: typed) }
    }

    private func ask(_ person: FeedAuthor) {
        Task {
            guard await friends.askToConnect(person, code: typed, flights: model.myFlights) else { return }
            typed = ""
            found = nil
        }
    }
}

/// The code as a boarding pass stub: the QR code to scan and the letters to type.
private struct InviteTicket: View {
    var invite: FriendInvite
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HeroCard(style: .routes, shareTitle: nil) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(spacing: 18))
            layout {
                if let url = invite.url, invite.link != nil, let image = QRCode.image(for: url) {
                    Image(uiImage: image)
                        .interpolation(.none).resizable().scaledToFit()
                        .frame(width: 132, height: 132)
                        .padding(8)
                        .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel(Text("A code your friend can scan with their camera"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(invite.link == nil ? String(localized: "Your friend types this code") : String(localized: "Scan with a phone camera, or type")).font(.footnote).foregroundStyle(Theme.Hero.routes.secondaryInk)
                    Text(verbatim: invite.code)
                        .font(.system(.title2, design: .monospaced).weight(.bold)).lineLimit(1).minimumScaleFactor(0.5)
                        .textSelection(.enabled)
                        .accessibilityLabel(Text(verbatim: FeedLinkRules.spoken(invite.code)))
                    Text("Works until \(invite.expires.formatted(date: .abbreviated, time: .omitted))").font(.footnote).foregroundStyle(Theme.Hero.routes.secondaryInk)
                }
            }
        }
    }
}

// MARK: - Before comparing

/// What comparing shares, before either person says yes to it.
struct AgreeSheet: View {
    let friend: Friend
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var friends = FriendsModel.shared
    @Environment(\.dismiss) private var dismiss

    private var asks: Bool { friend.comparing == .asks }

    var body: some View {
        let landed = FriendRules.card(from: model.myFlights).all.flights
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    part(String(localized: "You both see"), "checkmark", Theme.ok, [
                        String(localized: "Flights, distance and hours"),
                        String(localized: "How many countries and airports"),
                        String(localized: "Your longest flight's distance"),
                        String(localized: "The names of countries you've both flown to"),
                    ])
                    part(String(localized: "Never shared"), "xmark", Theme.muted, [
                        String(localized: "Your flights, dates or seats"),
                        String(localized: "Trips you have coming up"),
                        String(localized: "Where you are now"),
                    ])
                    VStack(alignment: .leading, spacing: 8) {
                        Text(landed == 0 ? String(localized: "This iPhone has no landed flights of yours, so your side starts at zero.")
                                         : String(localized: "Counted from \(FriendRules.flights(landed)) you've landed, as saved on this iPhone."))
                        if !asks { Text("\(friend.firstName) has to say yes too.") }
                        Text("Either of you can stop at any time, and your totals are then deleted from the server.")
                    }
                    .font(.footnote).foregroundStyle(Theme.muted)
                    if let problem = friends.problem { FeedLinkFailureLabel(failure: problem) }
                }
                .padding(20)
                .readableWidth()
            }
            .background(Theme.sheet)
            .safeAreaInset(edge: .bottom) { buttons }
            .navigationTitle(Text("Compare with \(friend.firstName)?"))
            .navigationBarTitleDisplayMode(.inline)
            // Leaves the question open, unlike "No thanks".
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }.disabled(friends.isWorking)
                }
            }
            .interactiveDismissDisabled(friends.isWorking)
        }
        .onAppear { friends.clearMessages() }
        .accessibilityIdentifier("friends.agree")
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Button { asks ? sayNo() : dismiss() } label: {
                Text(asks ? String(localized: "No thanks") : String(localized: "Not now")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Button { sayYes() } label: {
                Text(asks ? String(localized: "Compare") : String(localized: "Ask \(friend.firstName)")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(Theme.routeFill)
            .accessibilityIdentifier("friends.agree.yes")
        }
        .controlSize(.large)
        .disabled(friends.isWorking)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Theme.sheet)
    }

    private func sayYes() { Task { if await friends.agree(friend, flights: model.myFlights) { dismiss() } } }
    private func sayNo() { Task { if await friends.stop(friend.id, flights: model.myFlights) { dismiss() } } }

    private func part(_ title: String, _ symbol: String, _ tint: Color, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(lines, id: \.self) { line in
                Label {
                    Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: symbol).font(.footnote.weight(.bold)).foregroundStyle(tint)
                }
                .font(.subheadline)
            }
        }
    }
}
