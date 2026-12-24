import SwiftUI
import PhotosUI
import UIKit

// Pieces of the profile screens: the avatar, the Follow button, people lists, people to follow, and the edit sheet.
// The screen itself is in FeedProfileView.swift; state in App/FeedProfileModel.swift.

// MARK: - Avatar

/// A person's avatar: their photo when they set one, otherwise the feed's coloured initial. `avatar` defaults to the
/// one the author carries (posts from newer servers send it).
struct FeedAvatarImage: View {
    var avatar: FeedAvatarPhoto? = nil
    var author: FeedAuthor
    var size: CGFloat = 36
    @ObservedObject private var store = FlightFeedStore.shared

    var body: some View {
        Group {
            if let shown = avatar ?? author.avatar {
                photo(shown)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                FeedAvatar(author: author, size: size)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func photo(_ a: FeedAvatarPhoto) -> some View {
        if a.url.hasPrefix("sample:") {
            SampleFlightArt(index: Int(a.url.dropFirst("sample:".count)) ?? 0)
        } else if a.url.hasPrefix("local:"), store.mode == .local, let image = FeedAvatarImages.shared.local {
            Image(uiImage: image).resizable().scaledToFill()
        } else if store.canLoad(a.displayURL), let url = URL(string: a.displayURL) {
            FeedAvatarRemote(url: url, author: author, size: size)
        } else {
            FeedAvatar(author: author, size: size)
        }
    }
}

/// An avatar from the server through the feed's image cache (FeedImageLoader), so a face seen on one card is not
/// fetched again for the next, and survives the link's signature rolling over. The initial shows until it arrives.
struct FeedAvatarRemote: View {
    let url: URL
    let author: FeedAuthor
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var longSide: Int { max(1, Int((size * displayScale).rounded(.up))) }

    var body: some View {
        let shown: UIImage? = image ?? FeedImageLoader.shared.cachedImage(url, longSide: longSide)
        ZStack {
            if let shown {
                Image(uiImage: shown).resizable().scaledToFill()
            } else {
                FeedAvatar(author: author, size: size)
            }
        }
        .task(id: url) {
            if let loaded = try? await FeedImageLoader.shared.image(url, longSide: longSide) { image = loaded }
        }
    }
}

// MARK: - Follow button

/// Follow or Following. On a profile, filled magenta to follow; the small one on posts and lists is a tinted capsule
/// (magenta words on a faint magenta fill) so the photo, not the button, leads. Quiet with a tick once you follow.
struct FeedFollowButton: View {
    var isFollowing: Bool
    /// Small capsule for a post's header or a list row; large for the profile header.
    var compact = false
    /// On a dark hero surface, the quiet state uses white instead of the card colours.
    var onHero = false
    /// Words for the follow state in place of "Follow" (Activity says "Follow back").
    var followTitle: String? = nil
    var action: () -> Void

    private var title: Text {
        if isFollowing { return Text("Following") }
        if let followTitle { return Text(verbatim: followTitle) }
        return Text("Follow")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isFollowing ? "checkmark" : "plus")
                    .font((compact ? Font.caption : Font.subheadline).weight(.bold))
                    .contentTransition(.symbolEffect(.replace))
                title
                    .lineLimit(1)
            }
            .font((compact ? Font.caption : Font.subheadline).weight(.semibold))
            .padding(.horizontal, compact ? 12 : 18)
            .frame(minHeight: compact ? 30 : 44)
            .frame(maxWidth: compact ? nil : .infinity)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
            .overlay(Capsule().strokeBorder(border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .sensoryFeedback(.selection, trigger: isFollowing)
        .contrailAnimation(Theme.Motion.snappy, value: isFollowing)
        .accessibilityLabel(title)
        .accessibilityHint(isFollowing ? Text("Double-tap to unfollow.") : Text("Double-tap to follow."))
    }

    private var foreground: Color {
        if !isFollowing { return compact ? Theme.route : .white }
        return onHero ? .white : .primary
    }

    private var background: Color {
        if !isFollowing { return compact ? Theme.route.opacity(0.14) : Theme.routeFill }
        return onHero ? Color.white.opacity(0.14) : Theme.card
    }

    private var border: Color {
        if !isFollowing { return .clear }
        return onHero ? Color.white.opacity(0.28) : Theme.line
    }
}

// MARK: - People

/// One person in a list: avatar, name, home airport, a line of bio and a Follow button.
struct FeedPersonRow: View {
    let person: FeedPerson
    var detail: String?
    var onFollow: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink {
                FeedProfileView(author: person.author)
            } label: {
                HStack(spacing: 12) {
                    FeedAvatarImage(avatar: person.avatar, author: person.author, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: person.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let line = subtitle {
                            Text(verbatim: line).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("people.row.\(person.id)")
            if !person.isMe {
                FeedFollowButton(isFollowing: person.followedByMe, compact: true) { onFollow(!person.followedByMe) }
                    .accessibilityIdentifier("people.follow.\(person.id)")
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let detail { parts.append(detail) } else if let home = person.homeAirport { parts.append(home) }
        if !person.bio.isEmpty { parts.append(person.bio) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Followers or following of one profile, newest first, page by page.
struct FeedPeopleView: View {
    let title: String
    @StateObject private var model: FeedPeopleModel
    @ObservedObject private var store = FlightFeedStore.shared
    /// Handed on to the name sheet, which reads the feed rules from the app's settings.
    @EnvironmentObject private var app: AppModel
    @State private var naming = false
    /// The follow tapped before there was an account, done once a display name is set.
    @State private var afterName: (() -> Void)?

    init(kind: FeedPeopleKind, accountID: String, title: String) {
        self.title = title
        _model = StateObject(wrappedValue: FeedPeopleModel(kind: kind, accountID: accountID))
    }

    var body: some View {
        List {
            if model.hidden {
                Label("This profile is private. Only people they follow see this list.", systemImage: "lock.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            } else if model.loaded && model.people.isEmpty {
                (model.kind == .followers ? Text("No followers yet.") : Text("Not following anyone yet."))
                    .foregroundStyle(Theme.muted)
            }
            ForEach(model.people) { p in
                FeedPersonRow(person: p) { on in
                    if store.account == nil {
                        afterName = { Task { await model.setFollowing(on, p) } }
                        naming = true
                    } else {
                        Task { await model.setFollowing(on, p) }
                    }
                }
                .onAppear {
                    if p.id == model.people.last?.id, model.hasMore { Task { await model.loadMore() } }
                }
            }
            if model.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let failure = model.failure {
                Text(failure).font(.footnote).foregroundStyle(Theme.bad)
            }
        }
        .listStyle(.plain)
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayMode(.inline)
        .task { if !model.loaded { await model.load() } }
        .refreshable { await model.load() }
        .sheet(isPresented: $naming, onDismiss: {
            if store.account != nil { afterName?() }
            afterName = nil
        }) {
            FeedNameSheet().environmentObject(app)
        }
        .accessibilityIdentifier("people.\(model.kind.rawValue)")
    }
}

// MARK: - People to follow

/// A row of people to follow, side by side: from your airport, on your routes, then popular.
struct FeedSuggestedPeople: View {
    var onOpen: (FeedAuthor) -> Void
    /// Runs the follow now, or after the person picks a display name.
    var withAccount: (@escaping () -> Void) -> Void
    @ObservedObject private var store = FlightFeedStore.shared
    @State private var people: [FeedPerson] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if people.isEmpty {
                // Something on screen while the list loads, so the task below runs.
                Color.clear.frame(height: 0)
            } else {
                Text("People to follow")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(people) { p in card(p) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, people.isEmpty ? 0 : 14)
        .accessibilityIdentifier("feed.suggested")
        .task {
            guard !loaded else { return }
            loaded = true
            people = (try? await (store.service as? FeedProfileService)?.suggestedPeople()) ?? []
        }
    }

    private func card(_ p: FeedPerson) -> some View {
        let following = store.followingIDs.contains(p.id)
        let reason = FeedSuggestionReason(rawValue: p.reason ?? "popular") ?? .popular
        return VStack(spacing: 8) {
            Button { onOpen(p.author) } label: {
                VStack(spacing: 6) {
                    FeedAvatarImage(avatar: p.avatar, author: p.author, size: 56)
                    Text(verbatim: p.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(verbatim: reason.label(code: p.reasonCode)).font(.caption2).foregroundStyle(Theme.muted)
                        .lineLimit(2).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            FeedFollowButton(isFollowing: following, compact: true) {
                withAccount { Task { await store.setFollowing(!following, p.author) } }
            }
        }
        .padding(12)
        .frame(width: 148)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

// MARK: - Edit profile

/// Your photo, name, bio, home airport and whether your profile is private.
struct FeedProfileEditSheet: View {
    @ObservedObject var model: FeedProfileModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var bio = ""
    @State private var home = ""
    @State private var isPrivate = false
    @State private var removesPhoto = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var picked: UIImage?
    @State private var saving = false
    @State private var started = false

    private var cleanName: String? { FeedRules.cleanName(name) }
    private var cleanBio: String? { FeedProfileRules.cleanBio(bio) }
    private var airport: (code: String?, valid: Bool) { FeedProfileRules.cleanAirport(home) }
    private var canSave: Bool { !saving && cleanName != nil && cleanBio != nil && airport.valid }

    var body: some View {
        NavigationStack {
            Form {
                photoSection
                Section {
                    TextField("Display name", text: $name)
                        .textContentType(.nickname)
                        .accessibilityIdentifier("profile.edit.name")
                    TextField("Bio", text: $bio, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("profile.edit.bio")
                } footer: {
                    Text(verbatim: bioFooter)
                        .foregroundStyle(cleanBio == nil ? Theme.bad : Theme.muted)
                }
                Section {
                    TextField("Home airport", text: $home)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("profile.edit.home")
                } header: {
                    Text("Home airport")
                } footer: {
                    Text(verbatim: homeFooter)
                        .foregroundStyle(airport.valid ? Theme.muted : Theme.bad)
                }
                Section {
                    Toggle("Private profile", isOn: $isPrivate)
                        .accessibilityIdentifier("profile.edit.private")
                } footer: {
                    Text("Only people you follow see your followers, who you follow, your home airport, your routes map and your travel counts. Your posts, and the flights on them, stay public.")
                }
                if let failure = model.failure {
                    Section { Text(failure).foregroundStyle(Theme.bad) }
                }
            }
            .navigationTitle(Text("Edit profile"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(!canSave)
                        .accessibilityIdentifier("profile.edit.save")
                }
            }
            .onAppear(perform: start)
            .onChange(of: pickerItem) { _, item in
                Task { await load(item) }
            }
        }
    }

    private var photoSection: some View {
        Section {
            HStack(spacing: 16) {
                avatarPreview
                VStack(alignment: .leading, spacing: 8) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("Choose photo", systemImage: "photo.on.rectangle")
                    }
                    .accessibilityIdentifier("profile.edit.photo")
                    if picked != nil || (model.profile?.avatar != nil && !removesPhoto) {
                        Button(role: .destructive) {
                            picked = nil
                            pickerItem = nil
                            removesPhoto = true
                        } label: {
                            Label("Remove photo", systemImage: "trash")
                        }
                    }
                }
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        } footer: {
            Text("Shown round, cropped to the middle. It's public, like your posts.")
        }
    }

    @ViewBuilder private var avatarPreview: some View {
        let author = FeedAuthor(id: model.accountID, displayName: cleanName ?? (model.profile?.displayName ?? "?"))
        if let picked {
            Image(uiImage: picked).resizable().scaledToFill()
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            FeedAvatarImage(avatar: removesPhoto ? nil : model.profile?.avatar, author: author, size: 72)
        }
    }

    private var bioFooter: String {
        let used = FeedRules.tidy(bio).count
        return String(localized: "\(used) of \(FeedProfileRules.maxBio) characters, up to 4 lines. No links.")
    }

    private var homeFooter: String {
        let a = airport
        if !a.valid { return FeedProfileError.badAirport.localizedDescription }
        guard let code = a.code else { return String(localized: "Shown on your profile, and helps people near you find you.") }
        if let place = AirportDatabase.shared.airport(code) {
            let city = place.city.isEmpty ? place.name : place.city
            return "\(code) · \(city)"
        }
        return code
    }

    private func start() {
        guard !started, let p = model.profile else { return }
        started = true
        name = p.displayName
        bio = p.bio
        home = p.homeAirport ?? ""
        isPrivate = p.isPrivate
    }

    private func load(_ item: PhotosPickerItem?) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return }
        picked = image
        removesPhoto = false
    }

    /// Sends only what changed.
    private func save() async {
        guard let p = model.profile, let cleanName, let cleanBio else { return }
        saving = true
        defer { saving = false }
        var edit = FeedProfileEdit()
        if cleanBio != p.bio { edit.bio = cleanBio }
        let code = airport.code
        if code != p.homeAirport {
            if let code {
                edit.homeAirport = .set(code)
            } else {
                edit.homeAirport = .clear
            }
        }
        if isPrivate != p.isPrivate { edit.isPrivate = isPrivate }
        if removesPhoto && picked == nil && p.avatar != nil { edit.avatarPhotoID = .clear }
        if await model.save(name: cleanName, edit: edit, avatar: picked) { dismiss() }
    }
}
