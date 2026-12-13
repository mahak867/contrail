import Foundation
import TipKit

/// Debug-only launch arguments that put the app on a known screen with demo data, so CI can take screenshots
/// without a person tapping through it. Release builds ignore them.
///
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.tab passport
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.flight "CB 515" -contrail.shot.detent full -contrail.shot.card rights
enum ScreenshotScenario {
    static var isActive: Bool {
        #if DEBUG
        return UserDefaults.standard.object(forKey: "contrail.shot") != nil
        #else
        return false
        #endif
    }

    /// Tab of the iPhone shell to open: flights, friends or passport.
    static var tab: ShellTab? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.tab").flatMap(ShellTab.init(rawValue:))
    }

    /// Display number of a flight to open, e.g. "CB 515".
    static var flightNumber: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.flight")
    }

    static var detent: DetailDetent? {
        guard isActive else { return nil }
        switch UserDefaults.standard.string(forKey: "contrail.shot.detent") {
        case "collapsed": return .collapsed
        case "half": return .half
        case "full": return .full
        default: return nil
        }
    }

    /// Card of the flight details to scroll to, e.g. "rights".
    static var card: DetailCardKind? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.card").flatMap(DetailCardKind.init(rawValue:))
    }

    /// File the app writes once the requested screen is on show, so tools/screenshots.sh captures it then and not on a
    /// fixed timer: on a busy simulator the first frame can take far longer than usual (a white launch screen otherwise).
    static var readyFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("contrail-shot-ready")
    }

    /// Tells tools/screenshots.sh that the screen is ready. Does nothing outside screenshot runs.
    @MainActor static func markReady() {
        guard isActive else { return }
        try? Data().write(to: readyFile)
    }

    /// Call before `Tips.configure`: tips would cover the screens being captured.
    static func prepareTips() {
        guard isActive else { return }
        Tips.hideAllTipsForTesting()
    }

    /// Opens the requested flight once the shell is on screen.
    @MainActor static func apply(to model: AppModel) async {
        guard isActive else { return }
        if let d = detent { DetailPanelMemory.lastDetent = d }
        // Approximate positions of two Chicago O'Hare gates used by the demo connection, so the gate-to-gate
        // estimate shows without a network request.
        await GateLocator.shared.seed(airportCode: "ORD", gates: [
            GateRecord(ref: "C18", terminal: "1", lat: 41.9790, lon: -87.9047),
            GateRecord(ref: "M11", terminal: "5", lat: 41.9741, lon: -87.8926),
        ])
        guard let number = flightNumber else {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            markReady()
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        model.selectedFlightID = model.flights.first { $0.number == number && !$0.isFriend }?.id
        // With a card to scroll to, the detail panel marks the screen ready once it has scrolled there.
        guard card == nil else { return }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        markReady()
    }
}
