import SwiftUI
import UIKit

// Shared pieces for every feed-like screen (the flight feed, comments, profiles, activity), so they all behave the
// same on a bad network: placeholders while the first load runs, an empty state, an error with Try again, offline,
// and "Try again in N min" after a 429. Also the offline banner, the quiet "Updated 5 min ago" line, the list
// footer, the toast, the "New posts" pill, the "Waiting to post" card and the "Waiting to send" mark. The decisions
// behind them are in Services/FeedResilience.swift and Services/FeedOutbox.swift.

// MARK: - Whole-screen states

/// What a feed-like screen shows when it has nothing to list: placeholders, an empty state or a failure.
/// Use with `FeedScreenState.resolve(...)`; for `.content` it draws nothing.
struct FeedStateView: View {
    enum Placeholder {
        /// Post-shaped cards (feeds, a profile's posts).
        case cards(Int)
        /// Avatar-and-lines rows (comments, activity, people).
        case rows(Int)
    }

    var state: FeedScreenState
    var placeholder: Placeholder = .cards(2)
    var emptySymbol: String
    var emptyTitle: String
    var emptyMessage: String
    var retry: () async -> Void

    var body: some View {
        switch state {
        case .content:
            EmptyView()
        case .loading:
            placeholderView
        case .empty:
            EmptyStateView(symbol: emptySymbol, title: emptyTitle, message: emptyMessage)
                .padding(.top, 40)
        case .failed(let failure):
            FeedFailureView(failure: failure, retry: retry)
                .padding(.top, 32)
        }
    }

    @ViewBuilder private var placeholderView: some View {
        switch placeholder {
        case .cards(let n):
            FeedSkeletonList(count: n)
        case .rows(let n):
            LookupSkeleton(rows: n, label: String(localized: "Loading"))
                .padding(.vertical, 8)
        }
    }
}

/// Offline, rate limited or failed, with what to do about it.
struct FeedFailureView: View {
    var failure: FeedFailure
    var retry: () async -> Void
    @State private var retrying = false
    @ScaledMetric(relativeTo: .largeTitle) private var symbolSize: CGFloat = 40

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .regular))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            message
            if showsRetry { retryButton }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("feed.state.failure")
    }

    private var symbol: String {
        switch failure {
        case .offline: return "wifi.slash"
        case .timedOut: return "clock.badge.exclamationmark"
        case .rateLimited: return "hourglass"
        case .serverDown, .failed: return "exclamationmark.icloud"
        case .permanent: return "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        switch failure {
        case .offline: return Theme.muted
        case .rateLimited, .timedOut: return Theme.warn
        case .serverDown, .failed, .permanent: return Theme.route
        }
    }

    private var title: String {
        switch failure {
        case .offline: return String(localized: "You're offline")
        case .timedOut: return String(localized: "The connection is slow")
        case .rateLimited: return String(localized: "Taking a short break")
        case .serverDown: return String(localized: "The server is having trouble")
        case .failed, .permanent: return String(localized: "Couldn't load this")
        }
    }

    private var showsRetry: Bool { failure.isRetryable }

    @ViewBuilder private var message: some View {
        switch failure {
        case .offline:
            bodyText(String(localized: "Posts you've seen before show here once they've loaded. Connect to see what's new."))
        case .rateLimited(let until):
            // Counts down by itself, so the wait shown is never stale.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                bodyText(String(localized: "The server asked for a pause after a lot of activity.") + " " + FeedRetryAfter.label(until: until, now: context.date))
            }
        case .timedOut:
            bodyText(failure.message())
        case .serverDown:
            // The title already says the server is having trouble; the body says what that means for you.
            bodyText(String(localized: "It's not your connection. Try again in a few minutes."))
        case .failed(let m), .permanent(let m):
            bodyText(m)
        }
    }

    private func bodyText(_ s: String) -> some View {
        Text(s)
            .font(.footnote)
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var retryButton: some View {
        Button {
            Task {
                retrying = true
                await retry()
                retrying = false
            }
        } label: {
            HStack(spacing: 8) {
                if retrying { ProgressView().controlSize(.small) }
                Text("Try again").font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(Theme.route)
        .disabled(retrying)
        .accessibilityIdentifier("feed.state.retry")
    }
}

// MARK: - Placeholders

/// Post-shaped placeholder cards with the app's loading sweep (the same light as `LookupSkeleton`; still under
/// Reduce Motion).
struct FeedSkeletonList: View {
    var count: Int = 2

    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<max(1, count), id: \.self) { i in
                FeedSkeletonCard(photoAspect: i % 2 == 0 ? 0.8 : 1.6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading posts"))
        .accessibilityIdentifier("feed.state.loading")
    }
}

struct FeedSkeletonCard: View {
    var photoAspect: CGFloat = 4.0 / 3.0
    @State private var sweep = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let loops = MotionPlan.loops(active: !ScreenshotScenario.calmMotion, reduceMotion: reduceMotion)
        shapes(Theme.line)
            .overlay {
                if loops {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, Color.white.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.5)
                            .offset(x: sweep ? geo.size.width : -geo.size.width * 0.5)
                    }
                    .mask { shapes(.black) }
                    .allowsHitTesting(false)
                }
            }
            .opacity(loops ? 1 : 0.7)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .onAppear {
                guard loops else { return }
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { sweep = true }
            }
            .onDisappear { sweep = false }
    }

    /// The same frame as a post card: header, the photo edge to edge, two lines of caption and the action row.
    private func shapes(_ fill: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(fill).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().fill(fill).frame(width: 120, height: 11)
                    Capsule().fill(fill).frame(width: 84, height: 8)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Rectangle()
                .fill(fill)
                .aspectRatio(photoAspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().fill(fill).frame(width: 220, height: 10)
                Capsule().fill(fill).frame(width: 150, height: 10)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            HStack(spacing: 22) {
                Capsule().fill(fill.opacity(0.6)).frame(width: 44, height: 12)
                Capsule().fill(fill.opacity(0.6)).frame(width: 44, height: 12)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 4)
        }
    }
}

// MARK: - Freshness

/// The quiet line under the scopes: "Updated 5 min ago", and why when the feed couldn't refresh (offline, a wait
/// after a 429, an error), with Try again. Hidden while the posts on show are fresh.
struct FeedFreshnessLine: View {
    var updated: Date?
    var isRefreshing: Bool
    var failure: FeedFailure?
    var isOnline: Bool
    var retry: () async -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let updated, FeedFreshness.showsLine(updated: updated, now: context.date, failure: failure, isOnline: isOnline) {
                line(updated: updated, now: context.date)
            }
        }
    }

    private func line(updated: Date, now: Date) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(symbolTint)
                .accessibilityHidden(true)
            Text(text(updated: updated, now: now))
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .monospacedDigit()
                .lineLimit(2)
            Spacer(minLength: 4)
            if isRefreshing {
                RefreshPlane()
            } else if showsRetry {
                Button {
                    Task { await retry() }
                } label: {
                    Text("Try again").font(.caption.weight(.semibold)).foregroundStyle(Theme.route)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("feed.freshness.retry")
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.freshness")
    }

    private var symbol: String {
        if !isOnline { return "wifi.slash" }
        guard let failure else { return "clock" }
        switch failure {
        case .offline: return "wifi.slash"
        case .timedOut: return "clock.badge.exclamationmark"
        case .rateLimited: return "hourglass"
        case .serverDown, .failed, .permanent: return "exclamationmark.triangle"
        }
    }

    private var symbolTint: Color {
        guard let failure, isOnline else { return Theme.muted }
        switch failure {
        case .offline: return Theme.muted
        case .timedOut, .rateLimited, .serverDown, .failed, .permanent: return Theme.warn
        }
    }

    private var showsRetry: Bool {
        guard let failure, isOnline else { return false }
        if failure.isRateLimited { return false }
        return failure.isRetryable
    }

    private func text(updated: Date, now: Date) -> String {
        let when = FeedFreshness.label(updated: updated, now: now)
        if !isOnline { return String(localized: "Offline") + " · " + when }
        guard let failure else { return when }
        switch failure {
        case .offline: return String(localized: "Offline") + " · " + when
        case .rateLimited(let until): return FeedRetryAfter.label(until: until, now: now) + " · " + when
        case .timedOut: return String(localized: "Slow connection") + " · " + when
        case .serverDown, .failed, .permanent: return String(localized: "Couldn't refresh") + " · " + when
        }
    }
}

// MARK: - Offline banner

/// A calm card at the top of the feed while the device has no connection: the posts on show are the saved ones, and
/// what you do now goes out later. No red, no alert: being offline on a plane is normal for a flight app.
struct FeedOfflineBanner: View {
    var updated: Date?
    var waiting: Int

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            card(now: context.date)
        }
    }

    private func card(now: Date) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.sky)
                .frame(width: 34, height: 34)
                .background(Theme.sky.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("You're offline")
                    .font(.subheadline.weight(.semibold))
                Text(savedLine(now: now))
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if waiting > 0 {
                    Label(String(localized: "Waiting to send: \(waiting)"), systemImage: "clock.arrow.circlepath")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.offline")
    }

    private func savedLine(now: Date) -> String {
        let later = String(localized: "Likes, comments and posts you make now go out when you're back online.")
        guard let updated else { return later }
        return FeedFreshness.label(updated: updated, now: now) + ". " + later
    }
}

// MARK: - Waiting to send

/// The small mark on a post whose like or comment is still waiting to go out.
struct FeedWaitingMark: View {
    var body: some View {
        Label {
            Text("Waiting to send")
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Theme.line.opacity(0.55), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.waitingMark")
    }
}

// MARK: - List footer

/// The end of a paged list: a placeholder card while the next page loads, Try again when it didn't, and a quiet
/// end mark when there's nothing more.
struct FeedLoadMoreFooter: View {
    var isLoading: Bool
    var failure: FeedFailure?
    var hasMore: Bool
    var showsEnd: Bool
    var retry: () async -> Void

    var body: some View {
        Group {
            if isLoading {
                FeedSkeletonCard(photoAspect: 2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Loading more posts"))
            } else if let failure {
                HStack(spacing: 10) {
                    Image(systemName: failure.isOffline ? "wifi.slash" : "exclamationmark.triangle")
                        .foregroundStyle(Theme.warn)
                        .accessibilityHidden(true)
                    Text(footerText(failure))
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: 8)
                    if failure.isRetryable, !failure.isRateLimited {
                        Button {
                            Task { await retry() }
                        } label: {
                            Text("Try again").font(.footnote.weight(.semibold)).frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("feed.more.retry")
                    }
                }
                .padding(.horizontal, 12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if !hasMore && showsEnd {
                Label("You're all caught up", systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func footerText(_ f: FeedFailure) -> String {
        switch f {
        case .offline: return String(localized: "You're offline. More posts load when you're connected.")
        case .rateLimited(let until): return FeedRetryAfter.label(until: until)
        case .timedOut, .serverDown: return String(localized: "Couldn't load more posts.") + " " + f.message()
        case .failed, .permanent: return String(localized: "Couldn't load more posts.")
        }
    }
}

// MARK: - Toast

/// A short message that slides up from the bottom and goes by itself (longer under VoiceOver, which also reads it).
struct FeedToastView: View {
    var toast: FeedToast
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(toast.style == .warning ? Theme.warn : Theme.sky)
                .accessibilityHidden(true)
            Text(toast.message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.leading, 16)
        .padding(.vertical, 2)
        .contrailGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("feed.toast")
    }
}

private struct FeedToastModifier: ViewModifier {
    @Binding var toast: FeedToast?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let motion = Theme.Motion.resolve(Theme.Motion.sheet, reduceMotion: reduceMotion)
        content
            .safeAreaInset(edge: .bottom) {
                if let t = toast {
                    FeedToastView(toast: t) { withAnimation(motion) { toast = nil } }
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(motion, value: toast?.id)
            .task(id: toast?.id) {
                guard let t = toast else { return }
                AccessibilityNotification.Announcement(t.message).post()
                let seconds: UInt64 = UIAccessibility.isVoiceOverRunning ? 9 : 4
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                if !Task.isCancelled, toast?.id == t.id { withAnimation(motion) { toast = nil } }
            }
    }
}

extension View {
    /// Shows `toast` at the bottom and clears it after a few seconds.
    func feedToast(_ toast: Binding<FeedToast?>) -> some View {
        modifier(FeedToastModifier(toast: toast))
    }
}

// MARK: - New posts pill

/// "3 new posts" at the top of a list scrolled down after a refresh brought posts in above. Tapping it goes to the top.
struct FeedNewPostsPill: View {
    var count: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(String(localized: "New posts: \(count)"), systemImage: "arrow.up")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(Theme.routeFill, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityIdentifier("feed.newPosts")
    }
}

// MARK: - Waiting to post

/// A post in the outbox, at the top of the feed: what was written, "Waiting to post" (or "Posting…", or why it
/// stopped), and Cancel.
struct FeedOutboxCard: View {
    var item: FeedOutboxItem
    var photo: Data?
    var isOnline: Bool
    var onCancel: () -> Void
    var onRetry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 6) {
                status
                if !item.caption.isEmpty {
                    Text(verbatim: item.caption)
                        .font(.subheadline)
                        .lineLimit(2)
                }
                if let tag = item.flight {
                    Text(verbatim: "\(tag.number) · \(tag.from) → \(tag.to)")
                        .font(.system(.caption, design: .rounded).weight(.heavy))
                        .foregroundStyle(Theme.sky)
                }
                buttons
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(item.state == .failed ? Theme.warn : Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: item.state == .failed ? [] : [5, 4]))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("feed.outbox.\(item.id.uuidString)")
    }

    @ViewBuilder private var thumbnail: some View {
        if let photo, let image = UIImage(data: photo) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .opacity(0.85)
                .accessibilityLabel(Text("Photo"))
        } else {
            Image(systemName: "text.bubble")
                .font(.title3)
                .foregroundStyle(Theme.muted)
                .frame(width: 64, height: 64)
                .background(Theme.line.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private var status: some View {
        HStack(spacing: 6) {
            switch item.state {
            case .sending:
                ProgressView().controlSize(.mini)
                Text("Posting…")
            case .waiting:
                Image(systemName: isOnline ? "clock.arrow.circlepath" : "wifi.slash").accessibilityHidden(true)
                Text(isOnline ? String(localized: "Waiting to post") : String(localized: "Waiting to post · offline"))
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                Text(item.failure ?? String(localized: "Couldn't post"))
                    .lineLimit(3)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(item.state == .failed ? Theme.warn : Theme.muted)
    }

    private var buttons: some View {
        HStack(spacing: 16) {
            if item.state == .failed {
                Button(action: onRetry) {
                    Text("Try again").font(.footnote.weight(.semibold)).frame(minHeight: 36)
                }
                .accessibilityIdentifier("feed.outbox.retry")
            }
            Button(role: .destructive, action: onCancel) {
                Text(item.state == .failed ? String(localized: "Delete") : String(localized: "Cancel"))
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 36)
            }
            .disabled(item.state == .sending)
            .accessibilityLabel(item.state == .failed ? Text("Delete waiting post") : Text("Cancel waiting post"))
            .accessibilityIdentifier("feed.outbox.cancel")
        }
        .buttonStyle(.borderless)
    }
}
