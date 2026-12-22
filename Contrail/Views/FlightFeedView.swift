import SwiftUI
import PhotosUI
import UIKit

// The flight feed: photos from people's flights, opened from Friends (see docs/DESIGN.md, "Flight feed").
// Models and requests are in Services/FlightFeed.swift; state in App/FlightFeedStore.swift.

/// The row at the top of Friends that opens the feed.
struct FlightFeedEntryRow: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "photo.stack.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(LinearGradient(colors: [Theme.route, Theme.sky], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Flight feed").font(.headline)
                Text("Photos from people's flights. Post yours.").font(.footnote).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

// MARK: - Feed

struct FlightFeedView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = FlightFeedStore.shared
    @State private var composing = false
    @State private var naming = false
    @State private var showsBlocked = false
    @State private var commentsFor: FeedPost?
    @State private var reporting: FeedPost?
    @State private var blocking: FeedAuthor?
    @State private var deleting: FeedPost?
    @State private var confirmsAccountDelete = false
    @State private var showsActivity = false
    @State private var showsRules = false
    @State private var showsPrivacy = false
    @State private var notice: String?
    /// The profile pushed from a post's author or the account menu (FeedProfileView.swift).
    @State private var profileFor: FeedAuthor?
    @Environment(\.openURL) private var openURL
    /// What to do once a display name is set (a like or a follow tapped before there was an account).
    @State private var afterName: (() -> Void)?

    private var routes: [String] { FeedRules.routes(of: model.flights) }
    private var isAvailable: Bool { store.mode == .local || store.mode == .remote }

    var body: some View {
        content
            .background(Theme.sheet)
            .navigationTitle(Text("Flight feed"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if isAvailable { accountMenu }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isAvailable { FeedActivityButton { showsActivity = true } }
                }
                ToolbarItem(placement: .primaryAction) {
                    if isAvailable {
                        Button { composing = true } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                            .accessibilityLabel(Text("New post"))
                            .accessibilityIdentifier("feed.compose")
                    }
                }
            }
            .task {
                await store.connect()
                await store.refresh(routes: routes)
                await openForScreenshot()
            }
            .onChange(of: store.scope) { _, _ in
                Task { await store.refresh(routes: routes) }
            }
            .navigationDestination(isPresented: $showsActivity) { FeedActivityView() }
            .sheet(isPresented: $composing) {
                FeedComposer().environmentObject(model)
            }
            .sheet(isPresented: $naming, onDismiss: {
                if store.account != nil { afterName?() }
                afterName = nil
            }) {
                FeedNameSheet().environmentObject(model)
            }
            .sheet(item: $commentsFor) { post in
                FeedCommentsSheet(post: post).environmentObject(model)
            }
            .sheet(isPresented: $showsBlocked) {
                FeedBlockedSheet()
            }
            .navigationDestination(item: $profileFor) { author in FeedProfileView(author: author) }
            .feedInfoSheets(rules: $showsRules, privacy: $showsPrivacy, model: model)
            .confirmationDialog(Text("Report this post?"), isPresented: present($reporting), titleVisibility: .visible, presenting: reporting) { post in
                ForEach(FeedReportReason.allCases) { reason in
                    Button(reason.title) {
                        Task {
                            if await store.report(post, reason: reason) {
                                notice = String(localized: "Thanks. Posts reported by several people are hidden until they're checked.")
                            }
                        }
                    }
                }
            } message: { _ in
                Text("Your report is anonymous.")
            }
            .alert(Text("Block this person?"), isPresented: present($blocking), presenting: blocking) { author in
                Button("Block", role: .destructive) { Task { await store.block(author) } }
                Button("Cancel", role: .cancel) {}
            } message: { author in
                Text("You won't see \(author.displayName)'s posts or comments, and they won't see yours. You can unblock them from the feed's menu.")
            }
            .alert(Text("Delete this post?"), isPresented: present($deleting), presenting: deleting) { post in
                Button("Delete", role: .destructive) { Task { await store.delete(post) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The photo, likes and comments go too.")
            }
            .alert(Text("Delete your feed account?"), isPresented: $confirmsAccountDelete) {
                Button("Delete", role: .destructive) { Task { await store.deleteAccount() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your posts, photos, comments and likes are deleted from the server. Your flights stay in Contrail.")
            }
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

    @ViewBuilder private var content: some View {
        switch store.mode {
        case .unavailable(let reason):
            ScrollView {
                EmptyStateView(symbol: "photo.stack", title: String(localized: "Flight feed"), message: reason.localizedDescription)
                    .padding(.top, 60)
                    .padding(.horizontal, 24)
            }
        case .local, .remote:
            feed
        }
    }

    private var feed: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                FeedScopeBar(scope: $store.scope)

                if store.scope == .forYou {
                    FeedTrendingRow { Task { await store.refresh(routes: routes) } }
                }

                if let message = notice ?? store.lastError {
                    HStack(alignment: .top) {
                        Text(message).font(.footnote).foregroundStyle(notice != nil ? Theme.muted : Theme.warn)
                        Spacer(minLength: 8)
                        Button { notice = nil; store.lastError = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                            .accessibilityLabel(Text("Dismiss"))
                    }
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                if store.scope == .following {
                    FeedSuggestedPeople { profileFor = $0 }
                }

                if store.posts.isEmpty && !store.isLoading {
                    EmptyStateView(symbol: "photo.on.rectangle.angled", title: emptyTitle, message: emptyMessage)
                        .padding(.top, 40)
                }

                ForEach(store.posts) { post in
                    FeedPostCard(
                        post: post,
                        isFollowing: store.followingIDs.contains(post.author.id),
                        onLike: { withAccount { Task { await store.toggleLike(post) } } },
                        onComments: { commentsFor = post },
                        onReport: { withAccount { reporting = post } },
                        onBlock: { withAccount { blocking = post.author } },
                        onFollow: { on in withAccount { Task { await store.setFollowing(on, post.author) } } },
                        onDelete: { deleting = post },
                        onOpenProfile: { profileFor = post.author }
                    )
                    .onAppear {
                        if post.id == store.posts.last?.id, store.hasMore { Task { await store.loadMore(routes: routes) } }
                    }
                }

                if store.isLoading {
                    ProgressView().padding()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable { await store.refresh(routes: routes) }
        .accessibilityIdentifier("feed.screen")
    }

    private var emptyTitle: String {
        switch store.scope {
        case .forYou: return String(localized: "Nothing for you yet")
        case .everyone: return String(localized: "No posts yet")
        case .following: return String(localized: "Nobody followed yet")
        case .myRoutes: return String(localized: "Nothing on your routes yet")
        case .mine: return String(localized: "You haven't posted yet")
        }
    }

    private var emptyMessage: String {
        switch store.scope {
        case .forYou: return String(localized: "The best posts from the last few days show here, with more from people and places you follow and fly.")
        case .everyone: return String(localized: "Be the first: tap + and post a photo from one of your flights.")
        case .following: return String(localized: "Follow people from a post's menu and their posts show here.")
        case .myRoutes: return routes.isEmpty
            ? String(localized: "Add flights to Contrail and posts on the same routes show here.")
            : String(localized: "Posts from people who flew the routes in your Passport show here.")
        case .mine: return String(localized: "Tap + to post a photo from one of your flights.")
        }
    }

    private var accountMenu: some View {
        Menu {
            if let a = store.account {
                Text("Posting as \(a.displayName)")
                Button { profileFor = FeedAuthor(id: a.id, displayName: a.displayName) } label: {
                    Label("Your profile", systemImage: "person.crop.circle")
                }
                Button { naming = true } label: { Label("Change display name", systemImage: "pencil") }
                Button { showsBlocked = true } label: { Label("Blocked people", systemImage: "hand.raised") }
                Button(role: .destructive) { confirmsAccountDelete = true } label: { Label("Delete my feed account", systemImage: "trash") }
            } else {
                Button { naming = true } label: { Label("Pick a display name", systemImage: "person.crop.circle.badge.plus") }
            }
            Section {
                Button { showsRules = true } label: { Label(String(localized: "Feed rules"), systemImage: "list.bullet.rectangle") }
                    .accessibilityIdentifier("feed.menu.rules")
                Button { showsPrivacy = true } label: { Label(String(localized: "Privacy policy"), systemImage: "lock.shield") }
                    .accessibilityIdentifier("feed.menu.privacy")
                Button { contactDeveloper() } label: { Label(String(localized: "Contact or report a problem"), systemImage: "envelope") }
                    .accessibilityIdentifier("feed.menu.contact")
            }
        } label: {
            Image(systemName: "person.crop.circle").font(.title3)
        }
        .accessibilityLabel(Text("Feed account"))
        .accessibilityIdentifier("feed.account")
    }

    /// A new mail to the developer; when no mail app takes it, the notice gives the address instead.
    private func contactDeveloper() {
        guard let url = AppLinks.mail(subject: String(localized: "Flight feed: a problem")) else { return }
        openURL(url) { accepted in
            if !accepted {
                notice = String(localized: "No mail app is set up. Write to \(AppLinks.contactEmail).")
            }
        }
    }

    /// `-contrail.shot.feed compose|comments|profile` opens the composer, the first post's comments or its author's
    /// profile for the screenshot.
    @MainActor private func openForScreenshot() async {
        guard let screen = ScreenshotScenario.feedScreen else { return }
        try? await Task.sleep(nanoseconds: 600_000_000)
        switch screen {
        case "compose": composing = true
        case "comments": commentsFor = store.posts.first
        case "activity": showsActivity = true
        case "profile": profileFor = store.posts.first?.author
        default: break
        }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        ScreenshotScenario.markReady()
    }
}

// MARK: - Post card

struct FeedPostCard: View {
    let post: FeedPost
    var isFollowing: Bool
    var onLike: () -> Void
    var onComments: () -> Void
    var onReport: () -> Void
    var onBlock: () -> Void
    var onFollow: (Bool) -> Void
    var onDelete: () -> Void
    /// Opens the author's profile from their name; nil where the card is already shown from a profile.
    var onOpenProfile: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if post.isHeld {
                Label("Held for review. Only you can see this post until it's checked.", systemImage: "eye.slash")
                    .font(.footnote)
                    .foregroundStyle(Theme.warn)
            }
            if let photo = post.photo {
                FeedPhotoView(photo: photo, postID: post.id)
                    .aspectRatio(photo.displayAspect, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel(Text("Photo"))
            }
            if let flight = post.flight {
                FeedFlightStrip(tag: flight)
            }
            if !post.caption.isEmpty {
                Text(verbatim: post.caption)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("feed.post.\(post.id)")
    }

    private var header: some View {
        HStack(spacing: 10) {
            author
            Spacer(minLength: 8)
            if !post.mine && !isFollowing {
                FeedFollowButton(isFollowing: false, compact: true) { onFollow(true) }
                    .accessibilityIdentifier("feed.follow.\(post.id)")
            }
            Menu {
                if post.mine {
                    Button(role: .destructive, action: onDelete) { Label("Delete post", systemImage: "trash") }
                } else {
                    Button { onFollow(!isFollowing) } label: {
                        if isFollowing {
                            Label("Unfollow \(post.author.displayName)", systemImage: "person.badge.minus")
                        } else {
                            Label("Follow \(post.author.displayName)", systemImage: "person.badge.plus")
                        }
                    }
                    Button(action: onReport) { Label("Report post", systemImage: "flag") }
                    Button(role: .destructive, action: onBlock) { Label("Block \(post.author.displayName)", systemImage: "hand.raised") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More"))
            .accessibilityIdentifier("feed.more.\(post.id)")
        }
    }

    private var who: some View {
        HStack(spacing: 10) {
            FeedAvatar(author: post.author)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: post.author.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(verbatim: FeedTime.label(post.created)).font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
            }
        }
    }

    /// The author's avatar and name, a button to their profile where there is one to open.
    @ViewBuilder private var author: some View {
        if let onOpenProfile {
            Button(action: onOpenProfile) { who.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text("Opens their profile."))
                .accessibilityIdentifier("feed.author.\(post.id)")
        } else {
            who
        }
    }

    private var actions: some View {
        HStack(spacing: 22) {
            Button(action: onLike) {
                HStack(spacing: 6) {
                    Image(systemName: post.likedByMe ? "heart.fill" : "heart")
                        .foregroundStyle(post.likedByMe ? Theme.route : Color.primary)
                        .symbolEffect(.bounce, value: reduceMotion ? false : post.likedByMe)
                    Text(verbatim: post.likes.formatted()).monospacedDigit()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: post.likedByMe)
            .accessibilityLabel(post.likedByMe ? Text("Unlike") : Text("Like"))
            .accessibilityValue(Text("Likes: \(post.likes)"))
            .accessibilityIdentifier("feed.like.\(post.id)")

            Button(action: onComments) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.right")
                    Text(verbatim: post.comments.formatted()).monospacedDigit()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Comments"))
            .accessibilityValue(Text("Comments: \(post.comments)"))
            .accessibilityIdentifier("feed.comments.\(post.id)")
            Spacer()
        }
        .font(.subheadline.weight(.semibold))
    }
}

/// Round initial on one of six colours, the same for a person everywhere.
struct FeedAvatar: View {
    var author: FeedAuthor
    var size: CGFloat = 36

    private var colour: Color {
        [Theme.route, Theme.sky, Theme.ok, Theme.warn, Color.indigo, Color.teal][FeedRules.avatarHue(for: author.id)]
    }

    var body: some View {
        Text(verbatim: FeedRules.initial(of: author.displayName))
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(colour.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The flight under a photo: number, route in the app's airport-code type, aircraft and day.
struct FeedFlightStrip: View {
    var tag: FeedFlightTag

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: tag.number)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.route, in: Capsule())
            HStack(spacing: 4) {
                Text(verbatim: tag.from)
                Image(systemName: "airplane").font(.caption2).foregroundStyle(Theme.route).accessibilityHidden(true)
                Text(verbatim: tag.to)
            }
            .font(.system(.subheadline, design: .rounded).weight(.heavy))
            VStack(alignment: .leading, spacing: 0) {
                if let aircraft = tag.aircraft { Text(verbatim: aircraft).lineLimit(1) }
                Text(verbatim: tag.displayDate()).monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Theme.route.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Flight \(tag.number), \(tag.from) to \(tag.to), \(tag.displayDate())"))
    }
}

enum FeedTime {
    /// "2 hr. ago" style, from the system's formatter in the reader's language.
    static func label(_ date: Date, now: Date = .now) -> String {
        if now.timeIntervalSince(date) < 60 { return String(localized: "Just now") }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - Photos

/// One post's photo: the server's thumbnail (or full photo when there is none yet), a photo just posted in local
/// mode, or a drawn sample for screenshots.
struct FeedPhotoView: View {
    let photo: FeedPhoto
    let postID: String
    @ObservedObject private var store = FlightFeedStore.shared

    var body: some View {
        Group {
            if photo.url.hasPrefix("sample:") {
                SampleFlightArt(index: Int(photo.url.dropFirst("sample:".count)) ?? 0)
            } else if photo.url.hasPrefix("local:"), store.canLoad(photo.url), let data = store.localImages[postID], let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if store.canLoad(photo.feedURL), let url = URL(string: photo.feedURL) {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    case .failure:
                        // No thumbnail after all (or it went): fall back to the full photo once.
                        if photo.thumbURL != nil, store.canLoad(photo.url), let full = URL(string: photo.url) {
                            AsyncImage(url: full) { img in img.resizable().scaledToFill() } placeholder: { placeholder }
                        } else {
                            placeholder
                        }
                    default: placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var placeholder: some View {
        ZStack {
            Theme.line.opacity(0.5)
            Image(systemName: "photo").font(.title).foregroundStyle(Theme.muted)
        }
    }
}

/// Drawn stand-ins for photos in screenshots: a sky seen past a wing, in five lights. Original artwork.
struct SampleFlightArt: View {
    var index: Int

    private struct Palette {
        var top: Color, middle: Color, bottom: Color, sun: Color, wing: Color, sunY: CGFloat
    }

    private var palette: Palette {
        switch index % 5 {
        case 0: return Palette(top: Color(red: 0.16, green: 0.22, blue: 0.48), middle: Color(red: 0.93, green: 0.48, blue: 0.42),
                               bottom: Color(red: 0.99, green: 0.78, blue: 0.48), sun: Color(red: 1, green: 0.9, blue: 0.62),
                               wing: Color(red: 0.13, green: 0.14, blue: 0.2), sunY: 0.62)
        case 1: return Palette(top: Color(red: 0.03, green: 0.05, blue: 0.14), middle: Color(red: 0.1, green: 0.12, blue: 0.3),
                               bottom: Color(red: 0.3, green: 0.2, blue: 0.38), sun: Color(red: 0.98, green: 0.82, blue: 0.5),
                               wing: Color(red: 0.05, green: 0.05, blue: 0.08), sunY: 0.9)
        case 2: return Palette(top: Color(red: 0.2, green: 0.55, blue: 0.9), middle: Color(red: 0.55, green: 0.8, blue: 0.97),
                               bottom: Color(red: 0.93, green: 0.97, blue: 1), sun: Color(red: 1, green: 1, blue: 0.92),
                               wing: Color(red: 0.72, green: 0.76, blue: 0.82), sunY: 0.22)
        case 3: return Palette(top: Color(red: 0.32, green: 0.15, blue: 0.4), middle: Color(red: 0.85, green: 0.3, blue: 0.35),
                               bottom: Color(red: 1, green: 0.62, blue: 0.3), sun: Color(red: 1, green: 0.85, blue: 0.5),
                               wing: Color(red: 0.16, green: 0.1, blue: 0.16), sunY: 0.7)
        default: return Palette(top: Color(red: 0.12, green: 0.4, blue: 0.75), middle: Color(red: 0.38, green: 0.68, blue: 0.92),
                                bottom: Color(red: 0.8, green: 0.9, blue: 0.98), sun: Color.white,
                                wing: Color(red: 0.6, green: 0.65, blue: 0.72), sunY: 0.3)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, p = palette
            ZStack {
                LinearGradient(colors: [p.top, p.middle, p.bottom], startPoint: .top, endPoint: .bottom)
                // The sun (or moon) with a soft glow.
                Circle().fill(p.sun.opacity(0.45)).frame(width: w * 0.42, height: w * 0.42).blur(radius: w * 0.08)
                    .position(x: w * 0.68, y: h * p.sunY)
                Circle().fill(p.sun).frame(width: w * 0.12, height: w * 0.12)
                    .position(x: w * 0.68, y: h * p.sunY)
                // Bands of cloud below the horizon.
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(Color.white.opacity(0.18 + 0.08 * Double(i)))
                        .frame(width: w * (0.7 + 0.15 * CGFloat(i)), height: h * 0.05)
                        .blur(radius: 6)
                        .position(x: w * (0.35 + 0.12 * CGFloat(i)), y: h * (0.74 + 0.07 * CGFloat(i)))
                }
                if index % 5 == 1 {
                    // City lights for the night arrival.
                    ForEach(0..<40, id: \.self) { i in
                        Circle().fill(Color(red: 1, green: 0.8, blue: 0.45).opacity(0.85))
                            .frame(width: 2.5, height: 2.5)
                            .position(x: w * CGFloat((i * 37) % 100) / 100, y: h * (0.8 + CGFloat((i * 13) % 17) / 100))
                    }
                }
                // The wing, from the lower left.
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h * 0.62))
                    path.addLine(to: CGPoint(x: w * 0.78, y: h * 0.9))
                    path.addLine(to: CGPoint(x: w * 0.83, y: h * 0.86))
                    path.addLine(to: CGPoint(x: w * 0.86, y: h * 0.94))
                    path.addLine(to: CGPoint(x: w * 0.7, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.closeSubpath()
                }
                .fill(LinearGradient(colors: [p.wing.opacity(0.95), p.wing], startPoint: .top, endPoint: .bottom))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Composer

/// New post: a photo from the library, one of your flights (number, route, aircraft and day filled in), and words.
struct FeedComposer: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.dismiss) private var dismiss
    /// The flight to start from, when opened from a flight's menu.
    var initialFlightID: UUID?

    @State private var flightID: UUID?
    @State private var caption = ""
    @State private var displayName = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var preview: UIImage?
    @State private var jpeg: Data?
    @State private var pixelSize: CGSize = .zero
    @State private var loadingPhoto = false
    @State private var posting = false
    @State private var failure: String?
    @State private var started = false

    private var flights: [Flight] { FeedRules.postableFlights(model.flights) }
    private var selectedFlight: Flight? { flights.first { $0.id == flightID } ?? model.flights.first { $0.id == flightID && !$0.isFriend } }
    private var needsName: Bool { store.account == nil }
    /// The feed rules come first, in place of the form, until this device has agreed to them.
    private var needsRules: Bool { FeedAgreement.needsAgreement(settings: model.settings) }
    private var canPost: Bool {
        !posting && !loadingPhoto && !needsRules && FeedRules.canPost(caption: caption, hasPhoto: jpeg != nil)
            && (!needsName || FeedRules.cleanName(displayName) != nil)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch store.mode {
                case .unavailable(let reason):
                    EmptyStateView(symbol: "photo.stack", title: String(localized: "Flight feed"), message: reason.localizedDescription)
                        .padding(24)
                case .local, .remote:
                    if needsRules { rulesStep } else { form }
                }
            }
            .navigationTitle(needsRules ? Text(String(localized: "Flight feed rules")) : Text("New post"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await post() }
                    } label: {
                        if posting { ProgressView() } else { Text("Post").bold() }
                    }
                    .disabled(!canPost)
                    .accessibilityIdentifier("feed.composer.post")
                }
            }
            .task {
                guard !started else { return }
                started = true
                await store.connect()
                flightID = initialFlightID ?? flights.first?.id
                if ScreenshotScenario.feedScreen == "compose" { fillForScreenshot() }
            }
            .onChange(of: pickerItem) { _, item in
                Task { await load(item) }
            }
        }
    }

    private var form: some View {
        Form {
            if needsName {
                Section {
                    TextField("Display name", text: $displayName)
                        .textContentType(.nickname)
                        .accessibilityIdentifier("feed.composer.name")
                } header: {
                    Text("Your name on the feed")
                } footer: {
                    Text("No sign-in needed: this device gets its own feed account, and others see only this name.")
                }
                Section {
                    NavigationLink {
                        PrivacyPolicyView()
                    } label: {
                        Label(String(localized: "Privacy policy"), systemImage: "lock.shield")
                    }
                    .accessibilityIdentifier("feed.composer.privacy")
                }
            }

            Section {
                if let preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 260)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel(Text("Chosen photo"))
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    if loadingPhoto {
                        HStack { ProgressView(); Text("Preparing the photo…") }
                    } else {
                        Label(preview == nil ? String(localized: "Choose a photo") : String(localized: "Choose another photo"), systemImage: "photo.on.rectangle")
                    }
                }
                .accessibilityIdentifier("feed.composer.photo")
                if preview != nil {
                    Button(role: .destructive) {
                        pickerItem = nil
                        preview = nil
                        jpeg = nil
                    } label: { Label("Remove photo", systemImage: "xmark.circle") }
                }
            } footer: {
                Text("Contrail sends a smaller copy without the photo's location or camera details.")
            }

            Section {
                Picker(selection: $flightID) {
                    Text("No flight").tag(UUID?.none)
                    ForEach(flights) { f in
                        Text(verbatim: "\(f.number)  \(f.departure.airport.code) → \(f.arrival.airport.code)  \(f.departure.scheduled.formatted(date: .abbreviated, time: .omitted))")
                            .tag(Optional(f.id))
                    }
                } label: {
                    Text("Flight")
                }
                if let f = selectedFlight, let tag = FeedFlightTag(flight: f) {
                    FeedFlightStrip(tag: tag)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }
            } header: {
                Text("From your flights")
            } footer: {
                Text("The flight number, route, aircraft and day go with the post. Your seat, booking code and notes never do.")
            }

            Section {
                TextField("Say something about the flight", text: $caption, axis: .vertical)
                    .lineLimit(3...8)
                    .accessibilityIdentifier("feed.composer.caption")
                Text(verbatim: "\(caption.count)/\(FeedRules.maxCaption)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(caption.count > FeedRules.maxCaption ? Theme.bad : Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } footer: {
                Text("Everyone on this Contrail server's feed can see your post.")
            }

            if let failure {
                Section {
                    Text(failure).foregroundStyle(Theme.bad)
                }
            }
        }
    }

    /// The rules with I agree, before a first post.
    private var rulesStep: some View {
        List {
            FeedRulesSections(asksAgreement: true)
        }
        .safeAreaInset(edge: .bottom) {
            FeedRulesAgreeBar { model.settings.feedRulesAgreed = FeedAgreement.rulesVersion }
        }
    }

    private func load(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        loadingPhoto = true
        defer { loadingPhoto = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                failure = FlightFeedError.photoUnreadable.localizedDescription
                return
            }
            use(image)
        } catch {
            failure = FlightFeedError.photoUnreadable.localizedDescription
        }
    }

    @MainActor private func use(_ image: UIImage) {
        guard let out = FeedPhotoEncoder.jpeg(from: image) else {
            failure = FlightFeedError.photoTooLarge.localizedDescription
            return
        }
        jpeg = out.data
        pixelSize = out.size
        preview = UIImage(data: out.data)
        failure = nil
    }

    private func post() async {
        posting = true
        defer { posting = false }
        if needsName {
            guard let name = FeedRules.cleanName(displayName) else {
                failure = FlightFeedError.nameNotAllowed.localizedDescription
                return
            }
            guard await store.setDisplayName(name) else {
                failure = store.lastError
                return
            }
        }
        let tag = selectedFlight.flatMap { FeedFlightTag(flight: $0) }
        do {
            try await store.createPost(caption: FeedRules.cleanCaption(caption) ?? "", jpeg: jpeg,
                                       pixelWidth: Int(pixelSize.width), pixelHeight: Int(pixelSize.height), flight: tag)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// The composer's screenshot: a drawn photo, the newest flight and a caption, as if just filled in.
    @MainActor private func fillForScreenshot() {
        let renderer = ImageRenderer(content: SampleFlightArt(index: 3).frame(width: 800, height: 600))
        renderer.scale = 1
        if let image = renderer.uiImage { use(image) }
        caption = String(localized: "Golden hour somewhere over the Bay of Bengal.")
    }
}

/// Shrinks a photo for upload: long side at most 1600 pixels, upright, re-encoded as JPEG. Re-encoding drops the
/// original's metadata (location, camera), which is the point.
enum FeedPhotoEncoder {
    static func jpeg(from image: UIImage) -> (data: Data, size: CGSize)? {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let target = FeedRules.uploadSize(for: pixels)
        guard target.width > 0, target.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        for quality in [FeedRules.jpegQuality, 0.55, 0.4] {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= FeedRules.maxPhotoBytes {
                return (data, target)
            }
        }
        return nil
    }
}

// MARK: - Display name

struct FeedNameSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var failure: String?

    /// A display name is the first thing others see, so the feed rules come first until this device agrees.
    private var needsRules: Bool { FeedAgreement.needsAgreement(settings: model.settings) }
    private var detents: Set<PresentationDetent> { needsRules ? [.large] : [.medium] }

    var body: some View {
        NavigationStack {
            Group {
                if needsRules { rulesStep } else { form }
            }
            .navigationTitle(needsRules ? Text(String(localized: "Flight feed rules")) : Text("Your name on the feed"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await save() }
                    }
                    .disabled(saving || needsRules || FeedRules.cleanName(name) == nil)
                    .accessibilityIdentifier("feed.name.save")
                }
            }
            .onAppear { name = store.account?.displayName ?? "" }
        }
        .presentationDetents(detents)
    }

    private var rulesStep: some View {
        List {
            FeedRulesSections(asksAgreement: true)
        }
        .safeAreaInset(edge: .bottom) {
            FeedRulesAgreeBar { model.settings.feedRulesAgreed = FeedAgreement.rulesVersion }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        guard let clean = FeedRules.cleanName(name) else {
            failure = FlightFeedError.nameNotAllowed.localizedDescription
            return
        }
        if await store.setDisplayName(clean) { dismiss() } else { failure = store.lastError }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Display name", text: $name)
                    .textContentType(.nickname)
                    .submitLabel(.done)
                    .accessibilityIdentifier("feed.name.field")
            } footer: {
                Text("No sign-in needed: this device gets its own feed account, and others see only this name. 2 to 30 characters.")
            }
            if let failure {
                Section { Text(failure).foregroundStyle(Theme.bad) }
            }
        }
    }
}

// MARK: - Comments

struct FeedCommentsSheet: View {
    let post: FeedPost
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [FeedComment] = []
    @State private var loading = true
    @State private var text = ""
    @State private var sending = false
    @State private var naming = false
    @State private var showsRules = false
    @State private var reporting: FeedComment?
    @State private var blocking: FeedAuthor?
    @State private var failure: String?
    /// What to do once a display name is set (a report or a block tapped before there was an account).
    @State private var afterName: (() -> Void)?

    /// The feed rules come before a first comment.
    private var needsRules: Bool { FeedAgreement.needsAgreement(settings: model.settings) }

    var body: some View {
        NavigationStack {
            list
                .listStyle(.plain)
                .safeAreaInset(edge: .bottom) { inputBar }
                .navigationTitle(Text("Comments"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
                .task {
                    comments = await store.comments(for: post)
                    loading = false
                }
                .sheet(isPresented: $naming, onDismiss: {
                    if store.account != nil { afterName?() }
                    afterName = nil
                }) {
                    FeedNameSheet().environmentObject(model)
                }
                .sheet(isPresented: $showsRules) {
                    FeedRulesSheet().environmentObject(model)
                }
                .confirmationDialog(Text("Report this comment?"), isPresented: present($reporting),
                                    titleVisibility: .visible, presenting: reporting) { c in
                    ForEach(FeedReportReason.allCases) { reason in
                        Button(reason.title) { Task { await report(c, reason: reason) } }
                    }
                }
                .alert(Text("Block this person?"), isPresented: present($blocking), presenting: blocking) { author in
                    Button("Block", role: .destructive) { Task { await block(author) } }
                    Button("Cancel", role: .cancel) {}
                } message: { author in
                    Text("You won't see \(author.displayName)'s posts or comments, and they won't see yours. You can unblock them from the feed's menu.")
                }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("feed.commentsSheet")
    }

    private var list: some View {
        List {
            if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if comments.isEmpty {
                Text("No comments yet. Say something nice.").foregroundStyle(Theme.muted)
            }
            ForEach(comments) { c in
                row(c)
                    .swipeActions {
                        if c.canDelete {
                            Button("Delete", role: .destructive) { Task { await remove(c) } }
                        }
                        if !c.mine {
                            Button("Report") { withAccount { reporting = c } }
                        }
                    }
                    .contextMenu { menu(for: c) }
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(Theme.bad)
            }
        }
    }

    /// Touch and hold a comment: delete it (yours, or one on your post), or report it and block its author.
    @ViewBuilder private func menu(for c: FeedComment) -> some View {
        if c.canDelete {
            Button(role: .destructive) { Task { await remove(c) } } label: {
                Label(String(localized: "Delete comment"), systemImage: "trash")
            }
        }
        if !c.mine {
            Button { withAccount { reporting = c } } label: {
                Label(String(localized: "Report comment"), systemImage: "flag")
            }
            Button(role: .destructive) { withAccount { blocking = c.author } } label: {
                Label(String(localized: "Block \(c.author.displayName)"), systemImage: "hand.raised")
            }
        }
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

    private func report(_ c: FeedComment, reason: FeedReportReason) async {
        if await store.report(kind: "comment", id: c.id, reason: reason) {
            failure = nil
        } else {
            failure = store.lastError
        }
    }

    private func block(_ author: FeedAuthor) async {
        if await store.block(author) {
            comments.removeAll { $0.author.id == author.id }
            failure = nil
        } else {
            failure = store.lastError
        }
    }

    private func row(_ c: FeedComment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            FeedAvatar(author: c.author, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: c.author.displayName).font(.subheadline.weight(.semibold))
                    Text(verbatim: FeedTime.label(c.created)).font(.caption).foregroundStyle(Theme.muted)
                }
                Text(verbatim: c.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            if needsRules {
                Button { showsRules = true } label: {
                    Label(String(localized: "Agree to the feed rules to comment"), systemImage: "list.bullet.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("feed.comment.rules")
            } else if store.account == nil {
                Button { naming = true } label: {
                    Label("Pick a display name to comment", systemImage: "person.crop.circle.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            } else {
                TextField("Add a comment", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("feed.comment.field")
                Button {
                    Task { await send() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                        .frame(width: 44, height: 44)
                }
                .disabled(sending || FeedRules.cleanComment(text) == nil)
                .accessibilityLabel(Text("Send"))
                .accessibilityIdentifier("feed.comment.send")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() async {
        guard let clean = FeedRules.cleanComment(text) else { return }
        sending = true
        defer { sending = false }
        do {
            let c = try await store.addComment(clean, to: post)
            comments.append(c)
            text = ""
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    private func remove(_ c: FeedComment) async {
        if await store.deleteComment(c, on: post) { comments.removeAll { $0.id == c.id } }
    }
}

// MARK: - Blocked people

struct FeedBlockedSheet: View {
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var people: [FeedAuthor] = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                if loaded && people.isEmpty {
                    Text("You haven't blocked anyone.").foregroundStyle(Theme.muted)
                }
                ForEach(people) { p in
                    HStack {
                        FeedAvatar(author: p, size: 30)
                        Text(verbatim: p.displayName)
                        Spacer()
                        Button("Unblock") {
                            Task {
                                await store.unblock(p)
                                people.removeAll { $0.id == p.id }
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .navigationTitle(Text("Blocked people"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                people = await store.blockedAccounts()
                loaded = true
            }
        }
    }
}
