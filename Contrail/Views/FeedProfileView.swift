import SwiftUI
import UIKit

// A person's profile on the flight feed: a night-sky header with their photo, name, home airport, bio, counts and
// a Follow button, their travel counts, and a grid of their photos (see docs/DESIGN.md, "Flight feed").
// Pieces are in FeedProfileParts.swift; state in App/FeedProfileModel.swift.

struct FeedProfileView: View {
    let author: FeedAuthor
    @StateObject private var model: FeedProfileModel
    @ObservedObject private var store = FlightFeedStore.shared
    /// Handed on to the sheets: the name sheet and comments read the feed rules from the app's settings.
    @EnvironmentObject private var app: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var editing = false
    @State private var naming = false
    @State private var openPost: FeedGridPost?
    @State private var confirmsBlock = false
    @State private var reportsAccount = false
    /// What to do once a display name is set (a follow, report or block tapped before there was an account).
    @State private var afterName: (() -> Void)?

    init(author: FeedAuthor) {
        self.author = author
        _model = StateObject(wrappedValue: FeedProfileModel(accountID: author.id))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.sheet)
        .navigationTitle(Text(verbatim: model.profile?.displayName ?? author.displayName))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .task {
            if model.profile == nil { await model.load() }
            if ScreenshotScenario.feedScreen == "profile-report" {
                try? await Task.sleep(nanoseconds: 400_000_000)
                reportsAccount = true
            }
        }
        .refreshable { await model.load() }
        .feedToast($store.toast)
        .sheet(isPresented: $editing) { FeedProfileEditSheet(model: model) }
        .sheet(isPresented: $naming, onDismiss: {
            if store.account != nil { afterName?() }
            afterName = nil
        }) {
            FeedNameSheet().environmentObject(app)
        }
        .sheet(isPresented: $reportsAccount) {
            FeedReportPersonSheet { reason in Task { await reportAccount(reason) } }
        }
        .sheet(item: $openPost) { tile in FeedProfilePostSheet(postID: tile.id).environmentObject(app) }
        .alert(Text("Block this person?"), isPresented: $confirmsBlock) {
            Button("Block", role: .destructive) { Task { await model.setBlocked(true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You won't see \(author.displayName)'s posts or comments, and they won't see yours. You can unblock them from the feed's menu.")
        }
        .accessibilityIdentifier("profile.screen")
    }

    @ViewBuilder private var content: some View {
        if let p = model.profile {
            FeedProfileHeader(profile: p, followers: model.followers, isFollowing: model.isFollowing,
                              onFollow: { follow(!model.isFollowing) }, onEdit: { editing = true })
            if p.viewer.blockedByMe {
                blockedNote(p)
            } else {
                FeedTravelStrip(profile: p)
                grid(p)
            }
        } else if let failure = model.loadFailure {
            FeedFailureView(failure: failure, retry: { await model.load() })
                .padding(.top, 60)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
        }
    }

    private func follow(_ on: Bool) {
        withAccount { Task { await model.setFollowing(on) } }
    }

    /// Runs `action` now, or after the person picks a display name.
    private func withAccount(_ action: @escaping () -> Void) {
        if store.account != nil {
            action()
        } else {
            afterName = action
            naming = true
        }
    }

    @ViewBuilder private var moreMenu: some View {
        if let p = model.profile {
            Menu {
                if p.viewer.isMe {
                    Button { editing = true } label: { Label("Edit profile", systemImage: "pencil") }
                } else {
                    Button {
                        withAccount { reportsAccount = true }
                    } label: {
                        Label("Report this person", systemImage: "flag")
                    }
                    .accessibilityIdentifier("feed.profile.report")
                    if p.viewer.blockedByMe {
                        Button { Task { await model.setBlocked(false) } } label: { Label("Unblock \(p.displayName)", systemImage: "hand.raised.slash") }
                    } else {
                        Button(role: .destructive) {
                            withAccount { confirmsBlock = true }
                        } label: {
                            Label("Block \(p.displayName)", systemImage: "hand.raised")
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            // Quiet like the feed's toolbar: the Follow button is the screen's one magenta action.
            .tint(Color.primary)
            .accessibilityLabel(Text("More"))
            .accessibilityIdentifier("profile.more")
        }
    }

    private func reportAccount(_ reason: FeedReportReason) async {
        let person: FeedAuthor = model.profile?.author ?? author
        if await store.reportAccount(person, reason: reason) {
            store.toast = FeedToast.reported(String(localized: "Thanks. Your report has been sent."))
        } else {
            store.toast = FeedToast.failure(.failed(store.lastError ?? FlightFeedError.noServer.localizedDescription))
            store.lastError = nil
        }
    }

    private func blockedNote(_ p: FeedProfile) -> some View {
        VStack(spacing: 12) {
            Text("You blocked \(p.displayName). You don't see each other's posts or comments.")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            Button("Unblock") { Task { await model.setBlocked(false) } }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: Grid

    private var columns: [GridItem] {
        let n = sizeClass == .regular ? 4 : 3
        return Array(repeating: GridItem(.flexible(), spacing: 3), count: n)
    }

    /// The posts header and the photo grid, close together under the travel counts.
    private func grid(_ p: FeedProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            gridContent(p)
        }
    }

    @ViewBuilder private func gridContent(_ p: FeedProfile) -> some View {
        HStack {
            Text("Posts").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(verbatim: FeedProfileRules.count(p.stats.posts)).font(.subheadline).foregroundStyle(Theme.muted).monospacedDigit()
        }
        if model.tiles.isEmpty && !model.isLoading {
            (p.viewer.isMe ? Text("Your posts show here. Tap + in the feed to post a photo from one of your flights.") : Text("No posts yet."))
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
        LazyVGrid(columns: columns, spacing: 3) {
            ForEach(model.tiles) { tile in
                Button { openPost = tile } label: { FeedGridTile(tile: tile) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile.tile.\(tile.id)")
                    .onAppear {
                        if tile.id == model.tiles.last?.id, model.hasMore { Task { await model.loadMore() } }
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        if model.isLoading && model.profile != nil {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
    }
}

// MARK: - Header

/// The night-sky header: photo in a magenta-to-cyan ring, name, home airport, bio, counts and the main button.
struct FeedProfileHeader: View {
    let profile: FeedProfile
    var followers: Int
    var isFollowing: Bool
    var onFollow: () -> Void
    var onEdit: () -> Void

    private let style = Theme.Hero.routes

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            identity
            if !profile.bio.isEmpty {
                Text(verbatim: profile.bio)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            counts
            action
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(style.ink)
        .background { HeroBackground(style: style) }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile.header")
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 16) {
            FeedAvatarImage(avatar: profile.avatar, author: profile.author, size: 84)
                .padding(4)
                .overlay(Circle().strokeBorder(ring, lineWidth: 3))
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: profile.displayName)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                    .premiumMark(profile.premium).environment(\.colorScheme, .dark)   // the night hero's bright gold
                if let home = profile.homeAirport {
                    homeChip(home)
                }
                badges
            }
            Spacer(minLength: 0)
        }
    }

    private var ring: LinearGradient {
        LinearGradient(colors: [Color(hex: 0xFF4FB8), Color(hex: 0x4FD2FF)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func homeChip(_ code: String) -> some View {
        let city = AirportDatabase.shared.airport(code)?.city ?? ""
        return HStack(spacing: 6) {
            Image(systemName: "house.fill").font(.caption2).accessibilityHidden(true)
            Text(verbatim: code).font(.system(.caption, design: .rounded).weight(.heavy))
            if !city.isEmpty {
                Text(verbatim: city).font(.caption).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Home airport: \(city.isEmpty ? code : city)"))
    }

    @ViewBuilder private var badges: some View {
        if profile.isPrivate || (profile.viewer.followsMe && !profile.viewer.isMe) {
            HStack(spacing: 8) {
                if profile.isPrivate {
                    Label("Private", systemImage: "lock.fill")
                }
                if profile.viewer.followsMe && !profile.viewer.isMe {
                    Text("Follows you")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(style.secondaryInk)
        }
    }

    private var counts: some View {
        HStack(spacing: 0) {
            stat(value: profile.stats.posts, label: String(localized: "Posts"))
            peopleLink(.followers, value: followers)
            peopleLink(.following, value: profile.stats.following)
        }
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private func peopleLink(_ kind: FeedPeopleKind, value: Int) -> some View {
        if profile.viewer.canSeeDetails {
            NavigationLink {
                FeedPeopleView(kind: kind, accountID: profile.id, title: kind.title)
            } label: {
                stat(value: value, label: kind.title)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("profile.\(kind.rawValue)")
        } else {
            stat(value: value, label: kind.title)
        }
    }

    private func stat(value: Int, label: String) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: FeedProfileRules.count(value))
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(style.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: value.formatted()))
    }

    @ViewBuilder private var action: some View {
        if profile.viewer.isMe {
            Button(action: onEdit) {
                Label("Edit profile", systemImage: "pencil")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("profile.edit")
        } else {
            FeedFollowButton(isFollowing: isFollowing, onHero: true, action: onFollow)
                .accessibilityIdentifier("profile.follow")
        }
    }
}

// MARK: - Travel counts

/// Flights, airports, routes and countries from the person's flight posts, or a note when the profile is private.
struct FeedTravelStrip: View {
    let profile: FeedProfile
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if profile.viewer.canSeeDetails {
            counts
        } else {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.fill").font(.title3).foregroundStyle(Theme.muted).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Private profile").font(.subheadline.weight(.semibold))
                    Text("Their followers, who they follow, home airport, routes map and travel counts show only to people they follow. Their posts stay public.")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .accessibilityElement(children: .combine)
        }
    }

    /// The four counts in one card, side by side (two by two at the largest text sizes), so they never outweigh the
    /// photos below.
    private var counts: some View {
        Group {
            if typeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 12) {
                    cells
                }
            } else {
                HStack(spacing: 0) {
                    cells
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var cells: some View {
        cell(value: profile.stats.flights, label: String(localized: "Flights"))
        cell(value: profile.stats.airports, label: String(localized: "Airports"))
        cell(value: profile.stats.routes, label: String(localized: "Routes"))
        cell(value: profile.stats.countries, label: String(localized: "Countries"))
    }

    /// One count: the number over its label.
    private func cell(value: Int?, label: String) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: value.map { FeedProfileRules.count($0) } ?? "\u{2014}")
                .font(.system(.headline, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: value.map { $0.formatted() } ?? String(localized: "Not available")))
    }
}

// MARK: - Grid tile

/// One square of the photo grid: the photo, or the flight's route in big type for a post without one.
struct FeedGridTile: View {
    let tile: FeedGridPost

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { face }
            .overlay(alignment: .topTrailing) {
                if tile.isHeld {
                    Image(systemName: "eye.slash")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Color.black.opacity(0.45), in: Circle())
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: spoken))
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var face: some View {
        if let photo = tile.photo {
            FeedPhotoView(photo: photo, postID: tile.id)
        } else {
            ZStack {
                LinearGradient(colors: Theme.Hero.aircraft.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                if let f = tile.flight {
                    VStack(spacing: 2) {
                        Text(verbatim: f.from)
                        Image(systemName: "airplane").font(.caption)
                        Text(verbatim: f.to)
                    }
                    .font(.system(.headline, design: .rounded).weight(.heavy))
                    .foregroundStyle(.white)
                } else {
                    Image(systemName: "text.quote").font(.title2).foregroundStyle(.white.opacity(0.8))
                }
            }
        }
    }

    private var spoken: String {
        var parts: [String] = []
        if let f = tile.flight { parts.append(String(localized: "Flight \(f.number), \(f.from) to \(f.to)")) }
        parts.append(tile.photo != nil ? String(localized: "Photo") : String(localized: "Post"))
        parts.append(String(localized: "Likes: \(tile.likes)"))
        if tile.isHeld { parts.append(String(localized: "Held for review")) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - One post

/// A post opened from a grid: the same card as the feed, with the same likes, comments, report, block and delete.
struct FeedProfilePostSheet: View {
    let postID: String
    @ObservedObject private var store = FlightFeedStore.shared
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var loaded: FeedPost?
    @State private var failure: FeedFailure?
    @State private var showsComments = false
    @State private var reporting = false
    @State private var blocking: FeedAuthor?
    @State private var deleting = false
    @State private var naming = false
    /// What to do once a display name is set (a like, follow, report or block tapped before there was an account).
    @State private var afterName: (() -> Void)?
    @State private var toast: FeedToast?

    /// The feed's copy when it has one, so a like here and on the feed are the same like (offline too).
    private var post: FeedPost? { store.posts.first { $0.id == postID } ?? loaded }

    var body: some View {
        NavigationStack {
            content
                .background(Theme.sheet)
                .navigationTitle(Text("Post"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .task { await load() }
                .feedToast($toast)
                .sheet(isPresented: $showsComments) {
                    if let post { FeedCommentsSheet(post: post).environmentObject(app) }
                }
                .sheet(isPresented: $naming, onDismiss: {
                    if store.account != nil { afterName?() }
                    afterName = nil
                }) {
                    FeedNameSheet().environmentObject(app)
                }
                .confirmationDialog(Text("Report this post?"), isPresented: $reporting, titleVisibility: .visible) {
                    ForEach(FeedReportReason.allCases) { reason in
                        Button(reason.title) { Task { await report(reason) } }
                    }
                } message: {
                    Text("Your report is anonymous.")
                }
                .alert(Text("Block this person?"), isPresented: present($blocking), presenting: blocking) { author in
                    Button("Block", role: .destructive) { Task { await block(author) } }
                    Button("Cancel", role: .cancel) {}
                } message: { author in
                    Text("You won't see \(author.displayName)'s posts or comments, and they won't see yours. You can unblock them from the feed's menu.")
                }
                .alert(Text("Delete this post?"), isPresented: $deleting) {
                    Button("Delete", role: .destructive) {
                        Task {
                            if let post { await store.delete(post) }
                            dismiss()
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The photo, likes and comments go too.")
                }
        }
        .presentationDetents([.large])
    }

    private var content: some View {
        ScrollView {
            if let post {
                card(post).padding(16)
            } else if let failure {
                FeedFailureView(failure: failure, retry: { await load() }).padding(.top, 40)
            } else {
                ProgressView().padding(.top, 60)
            }
        }
    }

    private func card(_ post: FeedPost) -> some View {
        FeedPostCard(
            post: post,
            isFollowing: store.followingIDs.contains(post.author.id),
            onLike: { withAccount { Task { await like(post) } } },
            onComments: { showsComments = true },
            onReport: { withAccount { reporting = true } },
            onBlock: { withAccount { blocking = post.author } },
            onFollow: { on in withAccount { Task { await follow(on, post.author) } } },
            onDelete: { deleting = true }
        )
    }

    private func present<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    /// Runs `action` now, or after the person picks a display name.
    private func withAccount(_ action: @escaping () -> Void) {
        if store.account != nil {
            action()
        } else {
            afterName = action
            naming = true
        }
    }

    /// The store's toast would show behind this sheet, so it shows here instead.
    private func takeStoreToast() {
        guard let shown = store.toast else { return }
        toast = shown
        store.toast = nil
    }

    private func load() async {
        guard let service = store.service as? FeedProfileService else { return }
        do {
            loaded = try await service.post(id: postID)
            failure = nil
        } catch {
            if post == nil { failure = store.classify(error) }
        }
    }

    /// A post the feed has goes through the feed's likes (shown at once, kept for later offline). One it doesn't
    /// have likes here at once, then settles on the server's count, or goes back with a toast.
    private func like(_ p: FeedPost) async {
        if store.posts.contains(where: { $0.id == p.id }) {
            await store.toggleLike(p)
            takeStoreToast()
            return
        }
        guard let service = store.service else { return }
        let liked = !p.likedByMe
        loaded?.likedByMe = liked
        loaded?.likes = max(0, p.likes + (liked ? 1 : -1))
        do {
            let r = try await service.setLiked(liked, postID: p.id)
            loaded?.likedByMe = r.liked
            loaded?.likes = r.likes
        } catch {
            loaded?.likedByMe = p.likedByMe
            loaded?.likes = p.likes
            toast = FeedToast.failure(store.classify(error))
        }
    }

    private func follow(_ on: Bool, _ author: FeedAuthor) async {
        await store.setFollowing(on, author)
        takeStoreToast()
    }

    private func report(_ reason: FeedReportReason) async {
        guard let post else { return }
        if await store.report(post, reason: reason) {
            toast = FeedToast.reported(String(localized: "Thanks. Posts reported by several people are hidden until they're checked."))
        } else {
            toast = FeedToast.failure(.failed(store.lastError ?? FlightFeedError.noServer.localizedDescription))
            store.lastError = nil
        }
    }

    private func block(_ author: FeedAuthor) async {
        if await store.block(author) {
            dismiss()
        } else {
            takeStoreToast()
        }
    }
}


// MARK: - Report a person

/// The reasons for reporting someone's photo, name or bio, on a solid sheet so the choices read clearly over any profile.
struct FeedReportPersonSheet: View {
    var onPick: (FeedReportReason) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Report this person?").font(.title3.weight(.semibold))
                Text("For their photo, name or bio. Your report is anonymous.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(FeedReportReason.allCases.enumerated()), id: \.element) { index, reason in
                    if index > 0 { Divider().padding(.leading, 16) }
                    Button {
                        dismiss()
                        onPick(reason)
                    } label: {
                        HStack {
                            Text(reason.title).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("feed.profile.report.\(reason.rawValue)")
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Button("Cancel", role: .cancel) { dismiss() }
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
        }
        // Medium fits the four reasons; at large text sizes the sheet can grow and its contents scroll.
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.sheet)
    }
}
