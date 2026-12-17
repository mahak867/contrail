#if os(watchOS)
import AppIntents
import Foundation

/// The watch's "Refresh flights" control (watchOS 26 controls, in ContrailWatchWidgets): opens Contrail on the
/// watch, which asks the iPhone to check every flight and send back what it found. Declared here so both the
/// watch app and its widget extension compile it; the app sets `onRun`.
struct WatchRefreshIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh flights"
    static var description = IntentDescription("Asks Contrail on your iPhone to check your flights now.")
    static var openAppWhenRun: Bool = true

    /// Set by the watch app at launch; nil in the widget extension, where nothing runs.
    static var onRun: (() -> Void)?

    init() {}

    func perform() async throws -> some IntentResult {
        await MainActor.run { Self.onRun?() }
        return .result()
    }
}
#endif
