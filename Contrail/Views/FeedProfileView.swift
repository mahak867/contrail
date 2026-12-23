import SwiftUI
import UIKit

// A person's profile on the flight feed: a night-sky header with their photo, name, home airport, bio, counts and
// a Follow button, their travel counts, and a grid of their photos (see docs/DESIGN.md, "Flight feed").
// Pieces are in FeedProfileParts.swift; state in App/FeedProfileModel.swift.

struct FeedProfileView: View {
    let author: FeedAuthor
    @StateObject private var model: FeedProfileModel
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var editing = false
    @State private var naming = false
    @State private var openPost: FeedGridPost?
    @State private var confirmsBlock = false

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
        }
        .refreshable { await model.load() }
        .sheet(isPresented: $editing) { FeedProfileEditSheet(model: model) }
        .sheet(isPresented: $naming) { FeedNameSheet() }
        .sheet(item: $openPost) { tile in FeedProfilePostSheet(postID: tile.id) }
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
        } else if let failure = model.failure {
            EmptyStateView(symbol: "person.crop.circle.badge.exclamationmark", title: author.displayName, message: failure)
                .padding(.top, 60)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
        }
    }

    private func follow(_ on: Bool) {
        if store.account == nil {
            naming = true
        } else {
            Task { await model.setFollowing(on) }
        }
    }

    @ViewBuilder private var moreMenu: some View {
        if let p = model.profile {
            Menu {
                if p.viewer.isMe {
                    Button { editing = true } label: { Label("Edit profile", systemImage: "pencil") }
                } else if p.viewer.blockedByMe {
                    Button { Task { await model.setBlocked(false) } } label: { Label("Unblock \(p.displayName)", systemImage: "hand.raised.slash") }
                } else {
                    Button(role: .destructive) {
                        if store.account == nil { naming = true } else { confirmsBlock = true }
                    } label: {
                        Label("Block \(p.displayName)", systemImage: "hand.raised")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .accessibilityLabel(Text("More"))
            .accessibilityIdentifier("profile.more")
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

    @ViewBuilder private func grid(_ p: FeedProfile) -> some View {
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
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Two by two on a phone, one row of four on wide windows, so the four tiles never split three and one.
    private var tileColumns: [GridItem] {
        let n: Int = sizeClass == .regular ? 4 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: n)
    }

    var body: some View {
        if profile.viewer.canSeeDetails {
            LazyVGrid(columns: tileColumns, spacing: 8) {
                tile(symbol: "airplane", value: profile.stats.flights, label: String(localized: "Flights"), tint: Theme.route)
                tile(symbol: "building.2", value: profile.stats.airports, label: String(localized: "Airports"), tint: Theme.sky)
                tile(symbol: "point.topleft.down.to.point.bottomright.curvepath", value: profile.stats.routes,
                     label: String(localized: "Routes"), tint: Theme.gold)
                tile(symbol: "globe.europe.africa.fill", value: profile.stats.countries, label: String(localized: "Countries"), tint: Theme.ok)
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.fill").font(.title3).foregroundStyle(Theme.route).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Private profile").font(.subheadline.weight(.semibold))
                    Text("Their followers, routes and travel counts show only to people they follow. Their posts are public.")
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

    private func tile(symbol: String, value: Int?, label: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(verbatim: value.map { FeedProfileRules.count($0) } ?? "\u{2014}")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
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

/// A post opened from a grid: the same card as the feed, with likes, comments, report and delete.
struct FeedProfilePostSheet: View {
    let postID: String
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var post: FeedPost?
    @State private var failure: String?
    @State private var showsComments = false
    @State private var reporting = false
    @State private var deleting = false
    @State private var naming = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if let post {
                    FeedPostCard(
                        post: post,
                        isFollowing: store.followingIDs.contains(post.author.id),
                        onLike: { needsAccount { Task { await like(post) } } },
                        onComments: { showsComments = true },
                        onReport: { needsAccount { reporting = true } },
                        onBlock: { needsAccount { Task { await block(post) } } },
                        onFollow: { on in needsAccount { Task { await store.setFollowing(on, post.author) } } },
                        onDelete: { deleting = true }
                    )
                    .padding(16)
                } else if let failure {
                    EmptyStateView(symbol: "photo", title: String(localized: "Post"), message: failure).padding(.top, 40)
                } else {
                    ProgressView().padding(.top, 60)
                }
            }
            .background(Theme.sheet)
            .navigationTitle(Text("Post"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
            .sheet(isPresented: $showsComments) {
                if let post { FeedCommentsSheet(post: post) }
            }
            .sheet(isPresented: $naming) { FeedNameSheet() }
            .confirmationDialog(Text("Report this post?"), isPresented: $reporting, titleVisibility: .visible) {
                ForEach(FeedReportReason.allCases) { reason in
                    Button(reason.title) {
                        Task { if let post { _ = await store.report(post, reason: reason) } }
                    }
                }
            } message: {
                Text("Your report is anonymous.")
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

    private func needsAccount(_ action: () -> Void) {
        if store.account == nil { naming = true } else { action() }
    }

    private func load() async {
        guard let service = store.service as? FeedProfileService else { return }
        do {
            post = try await service.post(id: postID)
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Likes at once on screen, then settles on the server's count.
    private func like(_ p: FeedPost) async {
        guard let service = store.service else { return }
        let liked = !p.likedByMe
        post?.likedByMe = liked
        post?.likes = max(0, p.likes + (liked ? 1 : -1))
        do {
            let r = try await service.setLiked(liked, postID: p.id)
            post?.likedByMe = r.liked
            post?.likes = r.likes
        } catch {
            post?.likedByMe = p.likedByMe
            post?.likes = p.likes
        }
    }

    private func block(_ p: FeedPost) async {
        await store.block(p.author)
        dismiss()
    }
}
