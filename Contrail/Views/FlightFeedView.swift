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
    @State private var showsLinks = false
    @State private var notice: String?
    /// The profile pushed from a post's author or the account menu (FeedProfileView.swift).
    @State private var profileFor: FeedAuthor?
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What to do once a display name is set (a like or a follow tapped before there was an account).
    @State private var afterName: (() -> Void)?
    @ObservedObject private var outbox = FeedOutboxCenter.shared
    @ObservedObject private var network = FeedConnectivity.shared
    /// The topmost item on screen, kept while posts arrive above it (so a refresh never moves what you're reading).
    @State private var anchor: String?
    private static let topID = "feed.top"

    private var routes: [String] { FeedRules.routes(of: model.flights) }
    private var isAvailable: Bool { store.mode == .local || store.mode == .remote }

    var body: some View {
        screen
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
            .sheet(isPresented: $showsLinks) { FeedLinksSheet(routes: routes) }
            .navigationDestination(item: $profileFor) { author in FeedProfileView(author: author) }
            .feedInfoSheets(rules: $showsRules, privacy: $showsPrivacy, model: model)
            .confirmationDialog(Text("Report this post?"), isPresented: present($reporting), titleVisibility: .visible, presenting: reporting) { post in
                ForEach(FeedReportReason.allCases) { reason in
                    Button(reason.title) {
                        Task {
                            if await store.report(post, reason: reason) {
                                store.toast = FeedToast.reported(String(localized: "Thanks. Posts reported by several people are hidden until they're checked."))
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

    /// The feed with its toolbar, loading and navigation; the sheets and dialogs are added in `body`.
    private var screen: some View {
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
                anchor = Self.topID
                Task { await store.refresh(routes: routes) }
            }
            .navigationDestination(isPresented: $showsActivity) { FeedActivityView() }
            .onChange(of: network.isOnline) { _, online in
                if online { catchUpAfterReconnect() }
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
                topRows
                statusRows

                ForEach(store.posts) { post in
                    postCard(post)
                }

                if !store.posts.isEmpty {
                    FeedLoadMoreFooter(isLoading: store.isLoadingMore, failure: store.loadMoreFailure, hasMore: store.hasMore,
                                       showsEnd: store.posts.count > 3,
                                       retry: { await store.retryLoadMore(routes: routes) })
                        .id("feed.footer")
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollPosition(id: $anchor, anchor: .top)
        .refreshable { await store.refresh(routes: routes) }
        .onDisappear { FeedImagePrefetcher.shared.cancelAll() }
        .overlay(alignment: .top) { newPostsPill }
        .onChange(of: anchor) { _, id in
            if id == nil || id == Self.topID { store.newOnTop = 0 }
        }
        .feedToast($store.toast)
        .accessibilityIdentifier("feed.screen")
    }

    /// The scope bar (the scroll-to-top anchor), For You's trending chips and any notice.
    @ViewBuilder private var topRows: some View {
        FeedScopeBar(scope: $store.scope)
            .id(Self.topID)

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
            .id("feed.notice")
        }
    }

    /// How fresh the posts are (or the offline banner), posts waiting to go up, people to follow under Following,
    /// and the loading, empty or error state while there are no posts.
    @ViewBuilder private var statusRows: some View {
        if network.isOnline {
            FeedFreshnessLine(updated: store.lastUpdated,
                              isRefreshing: store.isLoading && !store.posts.isEmpty,
                              failure: store.failure,
                              isOnline: network.isOnline,
                              retry: { await store.refresh(routes: routes) })
                .id("feed.freshness")
        } else {
            FeedOfflineBanner(updated: store.posts.isEmpty ? nil : store.lastUpdated, waiting: waitingCount)
                .id("feed.offline")
        }

        ForEach(waitingPosts) { item in
            FeedOutboxCard(item: item, photo: outbox.photo(for: item), isOnline: network.isOnline,
                           onCancel: { outbox.cancel(item.id) },
                           onRetry: { outbox.retry(item.id) })
                .id("outbox.\(item.id.uuidString)")
        }

        if store.scope == .following {
            FeedSuggestedPeople(onOpen: { profileFor = $0 }, withAccount: { withAccount($0) })
        }

        if store.posts.isEmpty {
            FeedStateView(state: screenState, placeholder: .cards(2), emptySymbol: "photo.on.rectangle.angled",
                          emptyTitle: emptyTitle, emptyMessage: emptyMessage,
                          retry: { await store.refresh(routes: routes) })
                .id("feed.state")
        }
    }

    /// One post, with the waiting mark while a like or comment on it is still to send. Appearing loads the next
    /// page near the end (FeedPaging) and fetches the next few photos.
    private func postCard(_ post: FeedPost) -> some View {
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
        .overlay(alignment: .bottomTrailing) {
            if outbox.isWaiting(onPost: post.id) {
                FeedWaitingMark().padding(.trailing, 16).padding(.bottom, 26)
            }
        }
        .onAppear {
            prefetch(after: post)
            prefetchPhotos(after: post)
        }
    }

    /// Posts waiting to go up, on top of every scope, so a post made offline is never out of sight (For You, where a
    /// new person starts, keeps your new posts on top too).
    private var waitingPosts: [FeedOutboxItem] {
        outbox.posts
    }

    /// Likes, comments and posts still to send, for the offline banner.
    private var waitingCount: Int {
        outbox.items.filter { $0.state != .failed }.count
    }

    private var screenState: FeedScreenState {
        FeedScreenState.resolve(hasContent: !store.posts.isEmpty, isLoading: store.isLoading,
                                hasLoaded: store.loadedScope == store.scope, failure: store.failure)
    }

    /// Back online: refresh without being asked when the last refresh failed or the posts on show are a minute old.
    private func catchUpAfterReconnect() {
        let stale: Bool
        if let updated = store.lastUpdated {
            stale = Date().timeIntervalSince(updated) >= FeedFreshness.quietFor
        } else {
            stale = true
        }
        guard store.failure != nil || stale else { return }
        Task { await store.refresh(routes: routes) }
    }

    /// Loads the next page a few posts before the end, so scrolling rarely meets the footer.
    private func prefetch(after post: FeedPost) {
        guard store.hasMore, store.loadMoreFailure == nil, !store.isLoadingMore,
              FeedPaging.shouldPrefetch(appearedID: post.id, in: store.posts) else { return }
        Task { await store.loadMore(routes: routes) }
    }

    /// Starts fetching the next few posts' photos once `post` is on screen (FeedImagePrefetcher).
    private func prefetchPhotos(after post: FeedPost) {
        guard store.mode == .remote, let index = store.posts.firstIndex(where: { $0.id == post.id }) else { return }
        FeedImagePrefetcher.shared.didShow(index: index, of: store.posts, canLoad: { store.canLoad($0) })
    }

    @ViewBuilder private var newPostsPill: some View {
        if store.newOnTop > 0, let a = anchor, a != Self.topID {
            FeedNewPostsPill(count: store.newOnTop) {
                withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { anchor = Self.topID }
                store.newOnTop = 0
            }
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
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
        case .following: return String(localized: "Tap Follow on a post or a profile and their posts show here.")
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
            Button { showsLinks = true } label: { Label("Linked devices", systemImage: "laptopcomputer.and.iphone") }
                .accessibilityIdentifier("feed.menu.links")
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
            FeedAvatarImage(author: post.author)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: post.author.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(verbatim: FeedTime.label(post.created)).font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                    .accessibilityLabel(Text(verbatim: FeedTime.spoken(post.created)))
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
                .background(Theme.routeFill, in: Capsule())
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
    /// Compact, the way social apps show it: "Just now", "12m", "2h", "3d", then the date ("Dec 14", with the year
    /// once it is another year). The units come from the system in the reader's language.
    static func label(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return String(localized: "Just now") }
        let minutes = Int(s / 60)
        if minutes < 60 { return narrow(minutes * 60, .minutes, locale: locale) }
        let hours = minutes / 60
        if hours < 24 { return narrow(hours * 3_600, .hours, locale: locale) }
        let days = hours / 24
        if days < 7 { return narrow(days * 86_400, .days, locale: locale) }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().locale(locale)
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// "12m", "2h", "3d": one unit, narrow, in the given language.
    private static func narrow(_ seconds: Int, _ unit: Duration.UnitsFormatStyle.Unit, locale: Locale) -> String {
        var style = Duration.UnitsFormatStyle(allowedUnits: [unit], width: .narrow)
        style.locale = locale
        return Duration.seconds(seconds).formatted(style)
    }

    /// The same moment in full words for VoiceOver: "2 hours ago", "12 minutes ago".
    static func spoken(_ date: Date, now: Date = .now) -> String {
        if now.timeIntervalSince(date) < 60 { return String(localized: "Just now") }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - Photos

/// One post's photo: the server's feed copy or full photo (FeedRemoteImage), a photo just posted in local mode, or a
/// drawn sample for screenshots.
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
            } else if store.canLoad(photo.feedURL) || store.canLoad(photo.url) {
                FeedRemoteImage(photo: photo, canLoad: { store.canLoad($0) })
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var placeholder: some View {
        FeedPhotoPlaceholder(tint: photo.tint, showsSymbol: true)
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
    @StateObject private var upload = FeedUploadModel()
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
        !posting && !loadingPhoto && !needsRules && !upload.isPreparing && FeedRules.canPost(caption: caption, hasPhoto: upload.hasPhoto)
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
                if let preview = upload.preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 260)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel(Text("Chosen photo"))
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    if loadingPhoto || upload.isPreparing {
                        HStack { ProgressView(); Text("Preparing the photo…") }
                    } else {
                        Label(upload.preview == nil ? String(localized: "Choose a photo") : String(localized: "Choose another photo"), systemImage: "photo.on.rectangle")
                    }
                }
                .accessibilityIdentifier("feed.composer.photo")
                if upload.preview != nil {
                    Button(role: .destructive) {
                        pickerItem = nil
                        upload.clear()
                    } label: { Label("Remove photo", systemImage: "xmark.circle") }
                }
                if upload.canShareLocation {
                    FeedLocationToggle(upload: upload)
                }
                if posting && upload.hasPhoto {
                    FeedUploadProgressRow(progress: upload.progress)
                }
            } footer: {
                Text(verbatim: FeedComposerText.photoFooter(sharesLocation: upload.prepared?.sharesLocation ?? false))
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
        let data: Data?
        do {
            data = try await item.loadTransferable(type: Data.self)
        } catch {
            data = nil
        }
        guard let data else {
            failure = FlightFeedError.photoUnreadable.localizedDescription
            return
        }
        do {
            // Resized, upright, stripped and with its feed copy, off the main thread.
            try await upload.choose(data: data)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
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
            // A failed try keeps what already went up, so Post carries on from there.
            try await upload.post(caption: FeedRules.cleanCaption(caption) ?? "", flight: tag, store: store,
                                  routes: FeedRules.routes(of: model.flights))
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// The composer's screenshot: a drawn photo, the newest flight and a caption, as if just filled in.
    @MainActor private func fillForScreenshot() {
        let renderer = ImageRenderer(content: SampleFlightArt(index: 3).frame(width: 800, height: 600))
        renderer.scale = 1
        if let image = renderer.cgImage { try? upload.use(cgImage: image) }
        caption = String(localized: "Golden hour somewhere over the Bay of Bengal.")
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
    /// Why the comments couldn't be loaded (offline, a wait after a 429): shown with Try again.
    @State private var loadFailure: FeedFailure?
    @State private var toast: FeedToast?
    @ObservedObject private var outbox = FeedOutboxCenter.shared

    /// Comments shown before the server confirms them carry this prefix in their id.
    private static let pendingPrefix = "pending-"
    /// Comments waiting in the outbox carry this one, then the outbox item's id.
    private static let outboxPrefix = "outbox-"

    /// The feed rules come before a first comment.
    private var needsRules: Bool { FeedAgreement.needsAgreement(settings: model.settings) }

    /// The server's comments, then the ones the outbox sent since, then those still waiting (or being sent now).
    private var shown: [FeedComment] {
        let delivered = (store.deliveredComments[post.id] ?? []).filter { d in !comments.contains(where: { $0.id == d.id }) }
        return comments + delivered + waitingRows
    }

    private var waitingRows: [FeedComment] {
        guard let me = store.account else { return [] }
        let author = FeedAuthor(id: me.id, displayName: me.displayName)
        return outbox.comments(postID: post.id).map { item in
            FeedComment(id: Self.outboxPrefix + item.id.uuidString, author: author, text: item.text ?? "",
                        status: item.state.rawValue, createdAt: item.createdAt.timeIntervalSince1970 * 1000, mine: true, canDelete: false)
        }
    }

    private var listState: FeedScreenState {
        FeedScreenState.resolve(hasContent: !shown.isEmpty, isLoading: loading, hasLoaded: true, failure: loadFailure)
    }

    var body: some View {
        NavigationStack {
            list
                .listStyle(.plain)
                // The app's night navy (or light sheet), opaque, instead of see-through glass over the post.
                .scrollContentBackground(.hidden)
                .background(Theme.sheet)
                .safeAreaInset(edge: .bottom) { inputBar }
                .feedToast($toast)
                .navigationTitle(Text("Comments"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
                .task { await load() }
                .sheet(isPresented: $naming, onDismiss: {
                    if store.account != nil { afterName?() }
                    afterName = nil
                }) {
                    FeedNameSheet().environmentObject(model)
                }
                .sheet(isPresented: $showsRules, onDismiss: {
                    // Agreed and still without a name: straight on to picking one, the last step before commenting.
                    if !needsRules && store.account == nil { naming = true }
                }) {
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
        .presentationBackground(Theme.sheet)
        .accessibilityIdentifier("feed.commentsSheet")
    }

    private var list: some View {
        List {
            listStatus
                .listRowBackground(Color.clear)
            ForEach(shown) { c in
                row(c)
                    .swipeActions { swipeButtons(c) }
                    .contextMenu { menu(for: c) }
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Theme.hairline)
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(Theme.bad)
                    .listRowBackground(Color.clear)
            }
        }
    }

    /// The loading, empty or error state while nothing is on show, or a short line when only waiting comments are.
    @ViewBuilder private var listStatus: some View {
        if shown.isEmpty {
            FeedStateView(state: listState, placeholder: .rows(3), emptySymbol: "bubble.left.and.bubble.right",
                          emptyTitle: String(localized: "No comments yet"), emptyMessage: String(localized: "Say something nice."),
                          retry: { await load() })
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        } else if let loadFailure, comments.isEmpty {
            // Waiting comments are on show but the server's couldn't load.
            Label(loadFailure.message(), systemImage: loadFailure.isOffline ? "wifi.slash" : "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .listRowSeparator(.hidden)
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
            toast = FeedToast.reported(String(localized: "Thanks. Comments reported by several people are hidden until they're checked."))
        } else {
            failure = store.lastError
        }
    }

    private func block(_ author: FeedAuthor) async {
        if await store.block(author) {
            comments.removeAll { $0.author.id == author.id }
            failure = nil
        } else if let shown = store.toast {
            // The store's toast would show behind this sheet, so it shows here instead.
            toast = shown
            store.toast = nil
        }
    }

    private func row(_ c: FeedComment) -> some View {
        let pending = isPending(c) || isWaiting(c)
        return HStack(alignment: .top, spacing: 10) {
            FeedAvatarImage(author: c.author, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: c.author.displayName).font(.subheadline.weight(.semibold))
                    rowStatus(c)
                }
                Text(verbatim: c.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .opacity(pending && !isStopped(c) ? 0.6 : 1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func rowStatus(_ c: FeedComment) -> some View {
        if isPending(c) || c.status == FeedOutboxItem.State.sending.rawValue {
            Text("Sending…").font(.caption).foregroundStyle(Theme.muted)
        } else if isStopped(c) {
            Label("Couldn't send", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.warn)
        } else if isWaiting(c) {
            FeedWaitingMark()
        } else {
            Text(verbatim: FeedTime.label(c.created)).font(.caption).foregroundStyle(Theme.muted)
                .accessibilityLabel(Text(verbatim: FeedTime.spoken(c.created)))
        }
    }

    @ViewBuilder private func swipeButtons(_ c: FeedComment) -> some View {
        if let id = outboxID(c) {
            Button(role: .destructive) { outbox.cancel(id) } label: { Text("Delete") }
            if isStopped(c) {
                Button { outbox.retry(id) } label: { Text("Try again") }
                    .tint(Theme.routeFill)
            }
        } else if !isPending(c) {
            if c.canDelete {
                Button("Delete", role: .destructive) { Task { await remove(c) } }
            }
            if !c.mine {
                Button("Report") { withAccount { reporting = c } }
            }
        }
    }

    private func isPending(_ c: FeedComment) -> Bool { c.id.hasPrefix(Self.pendingPrefix) }
    private func isWaiting(_ c: FeedComment) -> Bool { c.id.hasPrefix(Self.outboxPrefix) }
    private func isStopped(_ c: FeedComment) -> Bool { isWaiting(c) && c.status == FeedOutboxItem.State.failed.rawValue }

    private func outboxID(_ c: FeedComment) -> UUID? {
        guard isWaiting(c) else { return nil }
        return UUID(uuidString: String(c.id.dropFirst(Self.outboxPrefix.count)))
    }

    private func load() async {
        loading = true
        defer { loading = false }
        switch await store.loadComments(for: post) {
        case .success(let list):
            // Keep comments still being sent below the ones the server has.
            let pending = comments.filter { isPending($0) }
            comments = list + pending
            loadFailure = nil
            store.forgetDelivered(postID: post.id)
        case .failure(let f):
            loadFailure = f
        }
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
                let canSend = FeedRules.cleanComment(text) != nil
                TextField("Add a comment", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                    .accessibilityIdentifier("feed.comment.field")
                Button {
                    Task { await send() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                        .foregroundStyle(canSend ? Theme.route : Theme.muted)
                        .frame(width: 44, height: 44)
                }
                .disabled(!canSend)
                .accessibilityLabel(Text("Send"))
                .accessibilityIdentifier("feed.comment.send")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.sheet)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1).accessibilityHidden(true) }
    }

    /// Shows the comment at once (dimmed, "Sending…"), then swaps in the server's copy. Offline (or while the server
    /// asks to wait) it stays as "Waiting to send" and goes by itself later. If the server refuses it, it comes out
    /// again, the words go back in the field, and a toast says why.
    private func send() async {
        guard let clean = FeedRules.cleanComment(text), let me = store.account else { return }
        let pending = FeedComment(id: Self.pendingPrefix + UUID().uuidString, author: FeedAuthor(id: me.id, displayName: me.displayName),
                                  text: clean, status: "pending", createdAt: Date().timeIntervalSince1970 * 1000, mine: true, canDelete: false)
        comments.append(pending)
        text = ""
        failure = nil
        sending = true
        defer { sending = false }
        switch await store.submitComment(clean, to: post) {
        case .sent(let c):
            if let i = comments.firstIndex(where: { $0.id == pending.id }) { comments[i] = c } else { comments.append(c) }
        case .queued:
            // The outbox's row takes its place.
            comments.removeAll { $0.id == pending.id }
            toast = FeedToast.queued(FeedConnectivity.shared.isOnline
                ? String(localized: "Saved. Your comment goes out by itself in a moment.")
                : String(localized: "Saved. Your comment goes out when you're back online."))
        case .refused(let f):
            comments.removeAll { $0.id == pending.id }
            if text.isEmpty { text = clean }
            toast = FeedToast.failure(f)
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
                        FeedAvatarImage(author: p, size: 30)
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
