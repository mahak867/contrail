import Foundation

/// The short values on Settings' first page (how many alerts are on, where flight data comes from), so the page reads
/// at a glance and the long lists live a tap away. Pure, so it is unit-tested.
enum SettingsSummary {
    /// Every alert switch on the Alerts page, in the order the page shows them.
    static let alertSwitches: [WritableKeyPath<AppSettings, Bool>] = [
        \.alertDelays, \.alertGates, \.alertInbound, \.alertAircraftSwap, \.alertConnections,
        \.alertScheduleChanges, \.alertArrivalPatterns,
        \.alertMorningBrief, \.alertWhenToLeave, \.alertCheckIn, \.alertBoarding, \.alertTakeoffLanding, \.alertBaggage,
        \.alertFriends,
    ]

    /// How many alert switches are on, out of how many.
    static func alertCount(_ s: AppSettings) -> (on: Int, total: Int) {
        (alertSwitches.filter { s[keyPath: $0] }.count, alertSwitches.count)
    }

    /// "All on", "9 of 14 on", "All off", or "Off in iOS Settings" when iOS won't deliver them at all.
    static func alertsValue(_ s: AppSettings, notificationsDenied: Bool) -> String {
        if notificationsDenied { return String(localized: "Off in iOS Settings") }
        let c = alertCount(s)
        if c.on == c.total { return String(localized: "All on") }
        if c.on == 0 { return String(localized: "All off") }
        return String(localized: "\(c.on) of \(c.total) on", comment: "How many alert switches are on, e.g. 9 of 14 on")
    }

    /// Where flight times come from, in one or two words for the Flight data row.
    static func flightDataValue(isDemo: Bool) -> String {
        isDemo ? String(localized: "Demo") : String(localized: "Live")
    }

    /// One line under the Flight data row: what the person gets now, and the one step that changes it.
    static func flightDataFooter(isDemo: Bool, hasKey: Bool, providerName: String) -> String {
        if !isDemo { return String(localized: "Live times from \(providerName).") }
        if hasKey { return String(localized: "Your key is saved, but demo data is switched on.") }
        return String(localized: "Flights use simulated times marked Demo. Add a free key for live times.")
    }
}
