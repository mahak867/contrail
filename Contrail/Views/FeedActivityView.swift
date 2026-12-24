import SwiftUI

// The flight feed's Activity screen: who liked or commented on your posts, who followed you and who mentioned you,
// grouped like "Ana Lima and 6 others liked your post.", newest first under New, Today, This week and Earlier.
// Opened from the heart in the feed's toolbar, which carries the unread badge. State in App/FeedActivityStore.swift,
// models in Services/FeedActivity.swift.

// MARK: - Toolbar button

/// The feed toolbar's Activity button: a heart with the number of new things on a magenta badge.
struct FeedActivityButton: View {
    var action: () -> Void
    @ObservedObject private var activity = FeedActivityStore.shared

    var body: some View {
        Button(action: action) {
            // The badge sits inside the button's own frame, so the toolbar's rounded background never cuts it off.
            ZStack(alignment: .topTrailing) {
                Image(systemName: activity.badgeText == nil ? "heart" : "heart.fill")
                    .font(.title3)
                    .foregroundStyle(Color.primary)
                    .frame(width: 36, height: 32)
                    // The toolbar draws its items slightly see-through, so the heart is cut away under the badge
                    // instead of showing through it.
                    .mask {
                        Rectangle()
                            .overlay(alignment: .topTrailing) {
                                if let text = activity.badgeText {
                                    Capsule()
                                        .frame(width: text.count > 1 ? 32 : 23, height: 23)
                                        .offset(x: 2.5, y: -2.5)
                                        .blendMode(.destinationOut)
                                }
                            }
                            .compositingGroup()
                    }
                badge
            }
            .contrailAnimation(Theme.Motion.snappy, value: activity.badgeText)
        }
        .accessibilityLabel(Text(String(localized: "Activity")))
        .accessibilityValue(Text(verbatim: FeedActivityText.badgeSpoken(activity.badge) ?? ""))
        .accessibilityIdentifier("feed.activity")
        .task { await activity.watchBadge() }
    }

    @ViewBuilder private var badge: some View {
        if let text = activity.badgeText {
            Text(verbatim: text)
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Theme.routeFill, in: Capsule())
                .overlay(Capsule().stroke(Theme.sheet, lineWidth: 1.5))
                // Scale only: a fade left the badge half see-through in the toolbar.
                .transition(.scale)
                .accessibilityHidden(true)
                .accessibilityIdentifier("feed.activity.badge")
        }
    }
}

// MARK: - Screen

struct FeedActivityView: View {
    @ObservedObject private var store = FeedActivityStore.shared
    @ObservedObject private var feed = FlightFeedStore.shared
    /// Handed on to the sheets: the name sheet and comments read the feed rules from the app's settings.
    @EnvironmentObject private var app: AppModel
    @State private var naming = false
    @State private var commentsFor: FeedPost?
    /// The profile of whoever followed you, opened from their line.
    @State private var profileFor: FeedAuthor?
    /// Rows fade in once on first load; rows scrolled to later just appear.
    @State private var settled = false

    var body: some View {
        content
            .background(Theme.sheet)
            .navigationTitle(Text(String(localized: "Activity")))
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await store.refresh()
                try? await Task.sleep(nanoseconds: 800_000_000)
                settled = true
            }
            .sheet(isPresented: $naming, onDismiss: {
                Task { await store.refresh() }
            }) {
                FeedNameSheet().environmentObject(app)
            }
            .sheet(item: $commentsFor) { post in
                FeedCommentsSheet(post: post).environmentObject(app)
            }
            .navigationDestination(item: $profileFor) { author in FeedProfileView(author: author) }
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle, .loading:
            loading
        case .needsAccount:
            FeedActivityStateView(
                symbol: "person.crop.circle.badge.plus",
                title: String(localized: "Activity"),
                message: String(localized: "Pick a display name to see who likes and comments on your posts."),
                buttonTitle: String(localized: "Pick a display name"),
                action: { naming = true },
                identifier: "feed.activity.needsName",
                onRefresh: { await store.refresh() }
            )
        case .notOnServer:
            FeedActivityStateView(
                symbol: "server.rack",
                title: String(localized: "Activity"),
                message: String(localized: "Your Contrail server doesn't have activity yet. Update it and apply its new migration (see its README)."),
                buttonTitle: nil,
                action: nil,
                identifier: "feed.activity.notOnServer",
                onRefresh: { await store.refresh() }
            )
        case .failed(let message):
            FeedActivityStateView(
                symbol: "exclamationmark.icloud",
                title: String(localized: "Activity couldn't be loaded."),
                message: message,
                buttonTitle: String(localized: "Try again"),
                action: { Task { await store.refresh() } },
                identifier: "feed.activity.error",
                onRefresh: { await store.refresh() }
            )
        case .loaded:
            if store.groups.isEmpty {
                FeedActivityStateView(
                    symbol: "heart",
                    title: String(localized: "No activity yet"),
                    message: String(localized: "When people like or comment on your posts, follow you or mention you, it shows here."),
                    buttonTitle: nil,
                    action: nil,
                    identifier: "feed.activity.empty",
                    onRefresh: { await store.refresh() }
                )
            } else {
                list
            }
        }
    }

    private var loading: some View {
        ScrollView {
            LookupSkeleton(rows: 7, label: String(localized: "Loading activity"))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .accessibilityIdentifier("feed.activity.loading")
    }

    private var list: some View {
        let parts = FeedActivitySection.split(store.groups)
        return List {
            if let notice = store.notice {
                noticeRow(notice)
            }
            ForEach(parts) { part in
                Section {
                    ForEach(Array(part.groups.enumerated()), id: \.element.key) { index, group in
                        row(group, index: index)
                    }
                } header: {
                    Text(part.section.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            if store.hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .task { await store.loadMore() }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await store.refresh() }
        .accessibilityIdentifier("feed.activity.list")
    }

    private func row(_ group: FeedActivityGroup, index: Int) -> some View {
        var open: (() -> Void)? = nil
        if let post = store.loadedPost(for: group) {
            open = { commentsFor = post }
        } else if group.kind == .follow, let lead = group.leadActor {
            // A new follower has no post to open: their line opens their profile.
            open = { profileFor = lead.author }
        }
        var following = false
        if let lead = group.leadActor {
            following = store.isFollowing(lead)
        }
        return FeedActivityRow(
            group: group,
            isFollowing: following,
            onFollow: { on in
                guard let actor = group.leadActor else { return }
                Task { await store.setFollowing(on, actor) }
            },
            onOpen: open
        )
        .listRowBackground(group.unread ? Theme.route.opacity(0.07) : Color.clear)
        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 16))
        .staggeredAppear(index, active: !settled)
    }

    private func noticeRow(_ message: String) -> some View {
        HStack(alignment: .top) {
            Text(message).font(.footnote).foregroundStyle(Theme.warn)
            Spacer(minLength: 8)
            Button {
                store.notice = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text(String(localized: "Dismiss")))
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

// MARK: - Row

/// One line: faces with a small sign for what happened, the sentence, how long ago, the comment, and the post's
/// photo or a Follow back button.
struct FeedActivityRow: View {
    let group: FeedActivityGroup
    let isFollowing: Bool
    let onFollow: (Bool) -> Void
    /// Opens the post's comments; nil when the post isn't loaded.
    let onOpen: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            summary
            Spacer(minLength: 6)
            trailing
        }
        .padding(.vertical, 2)
        .accessibilityIdentifier("feed.activity.row.\(group.key)")
    }

    private var summary: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(Theme.route)
                .frame(width: 7, height: 7)
                .opacity(group.unread ? 1 : 0)
                .accessibilityHidden(true)
            FeedActivityFaces(group: group)
            VStack(alignment: .leading, spacing: 3) {
                Text(FeedActivityText.styledHeadline(group))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                if let quote = FeedActivityText.quote(group) {
                    Text(verbatim: quote)
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                }
                Text(verbatim: FeedTime.label(group.created))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .monospacedDigit()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onOpen?() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: FeedActivityText.spoken(group)))
        .accessibilityValue(Text(group.unread ? String(localized: "New") : ""))
        .accessibilityAddTraits(onOpen == nil ? [] : .isButton)
        .accessibilityHint(Text(onOpen == nil ? "" : hint))
    }

    private var hint: String {
        group.kind == .follow ? String(localized: "Opens their profile.") : String(localized: "Opens the post's comments.")
    }

    @ViewBuilder private var trailing: some View {
        if FeedActivityText.offersFollowBack(group) {
            FeedFollowButton(isFollowing: isFollowing, compact: true, followTitle: String(localized: "Follow back")) {
                onFollow(!isFollowing)
            }
            .accessibilityIdentifier("feed.activity.follow.\(group.key)")
        } else if let post = group.post, let thumb = post.thumbURL {
            FeedPhotoView(photo: FeedPhoto(url: thumb, thumbURL: nil, width: 1, height: 1), postID: post.id)
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                .accessibilityHidden(true)
        }
    }
}

/// One face, or two overlapping for a grouped line, with a small round sign for the kind of activity.
struct FeedActivityFaces: View {
    let group: FeedActivityGroup
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            faces
                .frame(width: size, height: size)
            sign
                .offset(x: 3, y: 3)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var faces: some View {
        if group.actors.count >= 2 {
            ZStack {
                FeedAvatar(author: group.actors[1].author, size: size * 0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                FeedAvatar(author: group.actors[0].author, size: size * 0.7)
                    .overlay(Circle().stroke(Theme.sheet, lineWidth: 2))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        } else if let lead = group.leadActor {
            FeedAvatar(author: lead.author, size: size)
        }
    }

    private var sign: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.2, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size * 0.4, height: size * 0.4)
            .background(tint, in: Circle())
            .overlay(Circle().stroke(Theme.sheet, lineWidth: 2))
    }

    private var symbol: String {
        switch group.kind {
        case .like: return "heart.fill"
        case .comment: return "bubble.left.fill"
        case .follow: return "person.fill.badge.plus"
        case .mention: return "at"
        }
    }

    private var tint: Color {
        switch group.kind {
        case .like: return Theme.route
        case .comment: return Theme.sky
        case .follow: return Theme.ok
        case .mention: return Color.indigo
        }
    }
}

// MARK: - Empty, error and account states

struct FeedActivityStateView: View {
    var symbol: String
    var title: String
    var message: String
    var buttonTitle: String?
    var action: (() -> Void)?
    var identifier: String
    var onRefresh: () async -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                EmptyStateView(symbol: symbol, title: title, message: message)
                if let buttonTitle, let action {
                    Button(action: action) {
                        Text(buttonTitle)
                            .font(.body.weight(.semibold))
                            .frame(minHeight: 30)
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.routeFill)
                    .accessibilityIdentifier("\(identifier).button")
                }
            }
            .padding(.top, 60)
            .padding(.horizontal, 24)
        }
        .refreshable { await onRefresh() }
        .accessibilityIdentifier(identifier)
    }
}
