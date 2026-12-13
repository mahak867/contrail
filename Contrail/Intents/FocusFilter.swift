import AppIntents
import Foundation

/// What the active Focus asks Contrail to do. Saved so a background refresh (which may start without the Focus
/// intent running in the same launch) still honours it.
struct FocusFilterState: Codable, Equatable {
    var hideFriends = false
    var muteFriendAlerts = false

    private static let key = "focus.filter"

    static func load(_ defaults: UserDefaults = SharedStore.defaults) -> FocusFilterState {
        guard let d = defaults.data(forKey: key), let s = try? JSONDecoder().decode(FocusFilterState.self, from: d) else { return FocusFilterState() }
        return s
    }

    func save(_ defaults: UserDefaults = SharedStore.defaults) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.key) }
    }

    /// Whether an alert about a friend's flight may go out under this Focus.
    func allowsFriendAlert() -> Bool { !muteFriendAlerts }

    /// Friends' flights to show under this Focus.
    func visibleFriendFlights(_ flights: [Flight]) -> [Flight] { hideFriends ? [] : flights }
}

/// Settings › Focus › (a Focus) › Focus filters › Contrail. When the Focus ends, iOS runs the filter again with the
/// default values (both off), which puts everything back.
struct ContrailFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Set Contrail filter"
    static var description = IntentDescription("Choose whether friends' flights and their alerts show while this Focus is on.")

    @Parameter(title: "Hide friends' flights", default: false)
    var hideFriends: Bool

    @Parameter(title: "Silence friends' alerts", default: false)
    var muteFriendAlerts: Bool

    var displayRepresentation: DisplayRepresentation {
        let title: LocalizedStringResource = hideFriends ? "Friends' flights hidden" : "Friends' flights shown"
        let subtitle: LocalizedStringResource = muteFriendAlerts ? "Friends' alerts silenced" : "Friends' alerts on"
        return DisplayRepresentation(title: title, subtitle: subtitle)
    }

    func perform() async throws -> some IntentResult {
        let state = FocusFilterState(hideFriends: hideFriends, muteFriendAlerts: muteFriendAlerts)
        state.save()
        await MainActor.run { AppModel.shared.focusFilter = state }
        return .result()
    }
}
