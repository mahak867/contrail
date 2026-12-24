import SwiftUI

// The top of the flight feed: For You, Following and Everyone as segments with Your routes and Yours in a menu, and
// under For You a row of what is trending in the last day. Tapping a chip narrows For You to that airport or
// aircraft; tapping it again shows everything. The state is in App/FeedForYouStore.swift.

/// The scope picker along the top of the feed.
struct FeedScopeBar: View {
    @Binding var scope: FeedScope

    var body: some View {
        HStack(spacing: 8) {
            Picker(selection: $scope) {
                ForEach(FeedScope.segments) { s in
                    Text(s.title).tag(s)
                }
            } label: {
                Text("Show")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("feed.scope")

            moreMenu
        }
    }

    private var isMore: Bool { FeedScope.more.contains(scope) }

    private var moreMenu: some View {
        Menu {
            ForEach(FeedScope.more) { s in
                Button {
                    scope = s
                } label: {
                    if scope == s {
                        Label(s.title, systemImage: "checkmark")
                    } else {
                        Text(s.title)
                    }
                }
            }
        } label: {
            Image(systemName: isMore ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.title3)
                .foregroundStyle(isMore ? Theme.sky : Theme.muted)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("More feeds"))
        .accessibilityValue(Text(isMore ? scope.title : ""))
        .accessibilityIdentifier("feed.scope.more")
    }
}

/// What is trending in the last day, as chips. Shows nothing until there is something to show.
struct FeedTrendingRow: View {
    @ObservedObject private var trends = FeedTrendingStore.shared
    /// Called after a chip is picked or cleared, to load For You again.
    var onChange: () -> Void

    var body: some View {
        let chips: [FeedTrendChip] = trends.chips
        if !chips.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                header
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips) { chip in
                            FeedTrendChipButton(chip: chip, selected: trends.topic == chip.topic) {
                                trends.toggle(chip.topic)
                                onChange()
                            }
                        }
                    }
                }
                .chipRowBleed()
            }
            .padding(.bottom, 12)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Trending"))
            .accessibilityIdentifier("feed.trending")
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.caption.weight(.bold))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
            Text("Trending")
                .font(.footnote.weight(.semibold))
            Text(String(localized: "Last \(trends.trending.hours) hours"))
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One trending airport or aircraft family: its symbol, code and post count, in the app's shared chip style.
private struct FeedTrendChipButton: View {
    let chip: FeedTrendChip
    var selected: Bool
    var action: () -> Void

    var body: some View {
        FilterChip(title: chip.label, systemImage: chip.symbol, count: chip.posts, symbolTint: tint, codeStyle: true,
                   selected: selected, action: action)
            .accessibilityLabel(chip.spokenLabel)
            .accessibilityHint(selected ? String(localized: "Shows every post again") : String(localized: "Shows only these posts in For You"))
            .accessibilityIdentifier("feed.trend.\(chip.id)")
    }

    /// Aircraft in the sky cyan the feed uses for flights; airports in the quiet ink, so magenta stays for posting,
    /// a liked heart and the unread badge.
    private var tint: Color { chip.isAirport ? Theme.muted : Theme.sky }
}
