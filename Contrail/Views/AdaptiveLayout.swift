import Foundation
import CoreGraphics

/// Layout decisions for iPad, Split View, Stage Manager and Macs, kept pure so they can be tested without a screen.
/// The views measure their size and size class, then ask here what to show.
enum AdaptiveLayout {
    /// SwiftUI's horizontal size class, without importing SwiftUI into the tests.
    enum WidthClass { case compact, regular }

    /// The app's top-level layout.
    enum Mode: Equatable {
        /// Map-first shell: a draggable sheet over a full-screen map and a floating tab bar (iPhone, Slide Over,
        /// the narrow side of Split View).
        case shell
        /// A sidebar of sections. My Flights shows its list and the open flight side by side.
        case split
    }

    /// Below this width a regular-width window (a small Mac window, say) still gets the iPhone shell.
    static let minimumSplitWidth: CGFloat = 600

    /// `width` is the window width, or 0 while it has not been measured yet.
    static func mode(widthClass: WidthClass?, width: CGFloat) -> Mode {
        guard widthClass == .regular else { return .shell }
        if width > 0 && width < minimumSplitWidth { return .shell }
        return .split
    }

    // MARK: Flights list beside the open flight

    static let minimumListWidth: CGFloat = 320
    static let maximumListWidth: CGFloat = 420
    /// Width the sections sidebar takes when it sits beside the other columns.
    static let sidebarWidth: CGFloat = 320

    /// Ideal width of the flights list column: about a third of the window, within comfortable bounds.
    static func listWidth(for windowWidth: CGFloat) -> CGFloat {
        min(max((windowWidth * 0.38).rounded(), minimumListWidth), maximumListWidth)
    }

    // MARK: Flight details

    /// Where the flight's details sit over its map.
    enum PanelPlacement: Equatable {
        /// A draggable panel along the bottom (iPhone, narrow columns).
        case bottom
        /// A fixed panel down the leading side, the map filling the rest.
        case side
    }

    /// The side panel is 380 points wide; this leaves the map at least 300 beside it.
    static let sidePanelMinimumWidth: CGFloat = 700

    /// `width` is the width the flight's screen has (a whole iPhone screen, or the detail column on iPad).
    static func detailPanel(widthClass: WidthClass?, width: CGFloat) -> PanelPlacement {
        widthClass == .regular && width >= sidePanelMinimumWidth ? .side : .bottom
    }

    // MARK: Sections sidebar

    enum Sidebar: Equatable {
        /// The system decides: beside the content in landscape, over it in portrait.
        case automatic
        /// Tucked away; the sidebar button brings it back over the content.
        case hidden
    }

    /// My Flights needs room for its list and the open flight's map, so the sidebar steps aside unless the window is
    /// wide enough for all three with the flight's details down the side. Other sections leave it to the system.
    static func sidebar(isFlights: Bool, windowWidth: CGFloat) -> Sidebar {
        guard isFlights else { return .automatic }
        let rest = windowWidth - sidebarWidth
        let detail = rest - listWidth(for: windowWidth)
        return detail >= sidePanelMinimumWidth ? .automatic : .hidden
    }

    // MARK: Reading width

    /// Cards and forms stop growing here, so lines stay readable on a wide iPad or Mac window.
    static let readableWidth: CGFloat = 720

    /// Space left on each side when content of `readableWidth` is centred in `width`.
    static func readableMargin(for width: CGFloat) -> CGFloat {
        max(0, ((width - readableWidth) / 2).rounded(.down))
    }

    // MARK: Selection

    /// The flight to open when the list and details show together and none is chosen yet: the one the Next up card
    /// features, else the first upcoming one. A choice that still exists is kept.
    static func flightToShow(current: UUID?, featured: UUID?, upcoming: [UUID], all: Set<UUID>) -> UUID? {
        if let current, all.contains(current) { return current }
        if let featured, all.contains(featured) { return featured }
        return upcoming.first
    }
}

/// Typed filter for the flights list ("Find in your flights", Command-F on iPad).
enum FlightFilter {
    /// Folds case and accents so "zurich" finds Zürich.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Every word of the query has to appear in the flight number (spaces ignored, so "ba117" finds BA 117),
    /// the airline, or either airport's code, name or city.
    static func matches(_ f: Flight, query: String) -> Bool {
        let words = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return true }
        var fields = [f.number, f.number.replacingOccurrences(of: " ", with: ""), f.airlineName, f.airlineIATA]
        for a in [f.departure.airport, f.arrival.airport] {
            fields.append(contentsOf: [a.code, a.name, a.city])
        }
        let haystack = fields.map(fold)
        return words.allSatisfy { w in haystack.contains { $0.contains(w) } }
    }

    static func apply(_ flights: [Flight], query: String) -> [Flight] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return flights }
        return flights.filter { matches($0, query: q) }
    }
}

/// Keyboard commands (shown in the iPad shortcut overlay and the menu bar on a Mac).
enum AppCommand: String, CaseIterable, Identifiable, Equatable {
    case addFlight, find, refresh

    var id: String { rawValue }

    /// Pressed together with Command.
    var key: Character {
        switch self {
        case .addFlight: return "n"
        case .find: return "f"
        case .refresh: return "r"
        }
    }

    var title: String {
        switch self {
        case .addFlight: return String(localized: "Add Flight")
        case .find: return String(localized: "Find in Your Flights", comment: "Keyboard command: search the flights list")
        case .refresh: return String(localized: "Refresh All Flights", comment: "Keyboard command: refresh every flight now")
        }
    }

    var symbol: String {
        switch self {
        case .addFlight: return "plus"
        case .find: return "magnifyingglass"
        case .refresh: return "arrow.clockwise"
        }
    }
}
