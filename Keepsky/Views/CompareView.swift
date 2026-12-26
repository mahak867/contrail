import SwiftUI

struct CompareRoute: Hashable { var id: String; var name: String }

/// You and one friend, side by side. Only totals: the server never has either person's flights.
struct CompareView: View {
    private enum Span: Hashable { case all, year }

    let route: CompareRoute
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var friends = FriendsModel.shared
    @ObservedObject private var store = FlightFeedStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var comparison: FriendComparison?
    @State private var failure: FeedFailure?
    @State private var span = Span.all
    @State private var confirmsStop = false

    private var name: String { FriendRules.firstName(comparison?.friend.displayName ?? route.name) }
    private var friend: FeedAuthor { comparison?.friend ?? FeedAuthor(id: route.id, displayName: route.name) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let c = comparison {
                    Picker("Time", selection: $span) {
                        Text("All time").tag(Span.all)
                        Text(verbatim: String(c.year)).tag(Span.year)
                    }
                    .pickerStyle(.segmented)
                    sides(c)
                    if !c.bothBeenTo.isEmpty { both(c.bothBeenTo) }
                    PrivacyLine(text: String(localized: "\(name) sees this same page and nothing more. Either of you can stop at any time."))
                    if let problem = friends.problem { FeedLinkFailureLabel(failure: problem) }
                } else if let failure {
                    FeedLinkFailureLabel(failure: failure)
                    if failure.isRetryable { Button("Try again") { Task { await load() } }.buttonStyle(.bordered) }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 240).accessibilityLabel(Text("Loading the comparison"))
                }
            }
            .padding(16)
            .readableWidth()
        }
        .background(Theme.ground)
        .navigationTitle(Text("You and \(name)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Stop comparing", systemImage: "xmark", role: .destructive) { confirmsStop = true }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("compare.more")
            }
        }
        .alert(Text("Stop comparing with \(name)?"), isPresented: $confirmsStop) {
            Button("Stop comparing", role: .destructive) {
                Task { if await friends.stop(route.id, flights: model.myFlights) { dismiss() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Neither of you sees the other's totals any more. You stay connected.")
        }
        .refreshable { await load() }
        .task {
            await load()
            if ScreenshotScenario.friendsScreen == "compare" {
                try? await Task.sleep(nanoseconds: 900_000_000)
                ScreenshotScenario.markReady()
            }
        }
    }

    private func load() async {
        do {
            comparison = try await friends.comparison(with: route.id)
            failure = nil
        } catch {
            failure = FriendsError.failure(error)
            // Totals that may no longer be seen don't stay on the screen.
            if case .permanent? = failure { comparison = nil }
        }
    }

    // MARK: Totals

    @ViewBuilder private func sides(_ c: FriendComparison) -> some View {
        if let mine = span == .all ? c.me.all : c.me.year, let theirs = span == .all ? c.them.all : c.them.year {
            hero(mine, theirs)
            Card(title: String(localized: "Side by side"), systemImage: "chart.bar.xaxis") { rows(mine, theirs) }
        } else {
            let year = String(c.year)
            Card {
                Text(c.me.year == nil ? String(localized: "You haven't opened Keepsky in \(year) yet, so there's nothing to compare for this year.")
                                      : String(localized: "\(name) hasn't opened Keepsky in \(year) yet, so there's nothing to compare for this year."))
                    .font(.subheadline)
            }
        }
    }

    private func distance(_ km: Int) -> String { Fmt.distance(Double(km), miles: model.settings.usesMiles) }

    private func hero(_ mine: FriendTotals, _ theirs: FriendTotals) -> some View {
        HeroCard(style: .routes, shareTitle: nil) {
            CompareOrbitsView(mineKm: mine.km, theirsKm: theirs.km)
                .padding(.horizontal, -12)
                .padding(.bottom, 12)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout {
                side(String(localized: "You"), me, mine, Theme.route)
                side(name, friend, theirs, Theme.sky)
            }
        }
    }

    private var me: FeedAuthor { FeedAuthor(id: store.account?.id ?? "me", displayName: store.account?.displayName ?? String(localized: "You")) }

    private func side(_ title: String, _ who: FeedAuthor, _ t: FriendTotals, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                FeedAvatarImage(author: who, size: 28)
                Text(verbatim: title).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            Text(distance(t.km)).font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
            Text(FriendRules.laps(km: t.km)).font(.footnote).foregroundStyle(Theme.Hero.routes.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func rows(_ a: FriendTotals, _ b: FriendTotals) -> some View {
        let number = { (n: Int) in Fmt.number(Double(n)) }
        return VStack(spacing: 18) {
            row(String(localized: "Flights"), a.flights, b.flights, number)
            row(String(localized: "Hours in the air"), a.hours, b.hours, number)
            row(String(localized: "Countries"), a.countries, b.countries, number)
            row(String(localized: "Airports"), a.airports, b.airports, number)
            row(String(localized: "Longest flight"), a.longestKm, b.longestKm, distance)
        }
        .padding(.top, 4)
    }

    /// Two bars that grow from the middle: yours to the left, theirs to the right.
    private func row(_ label: String, _ a: Int, _ b: Int, _ show: (Int) -> String) -> some View {
        let most = Double(max(a, b, 1))
        return VStack(spacing: 6) {
            ZStack {
                Text(verbatim: label).font(.footnote).foregroundStyle(Theme.muted)
                if !typeSize.isAccessibilitySize { values(show(a), show(b)) }
            }
            if typeSize.isAccessibilitySize { values(show(a), show(b)) }
            HStack(spacing: 4) {
                bar(Double(a) / most, Theme.route, .trailing)
                bar(Double(b) / most, Theme.sky, .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text("You: \(show(a)). \(name): \(show(b))."))
    }

    private func values(_ a: String, _ b: String) -> some View {
        HStack {
            Text(verbatim: a)
            Spacer()
            Text(verbatim: b)
        }
        .font(.system(.headline, design: .rounded).monospacedDigit())
    }

    private func bar(_ share: Double, _ color: Color, _ from: Alignment) -> some View {
        Capsule().fill(Theme.line)
            .frame(height: 6)
            .overlay(alignment: from) {
                GeometryReader { g in
                    Capsule().fill(color).frame(width: g.size.width * share)
                        .frame(maxWidth: .infinity, alignment: from)
                }
            }
    }

    private func both(_ countries: [String]) -> some View {
        Card(title: countries.count == 1 ? String(localized: "1 country you've both flown to") : String(localized: "\(countries.count) countries you've both flown to"), systemImage: "globe") {
            Text(verbatim: ListFormatter.localizedString(byJoining: countries)).font(.subheadline)
        }
    }
}

/// A lock and one sentence on who sees what.
struct PrivacyLine: View {
    var text: String

    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "lock")
        }
        .font(.footnote)
        .foregroundStyle(Theme.muted)
    }
}
