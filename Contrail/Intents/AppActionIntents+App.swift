import AppIntents
import Foundation

// The app's side of the intents declared in Shared/AppActionIntents.swift.

extension RefreshFlightsIntent {
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = await MainActor.run { AppModel.shared }
        await model.refreshAll(force: true)
        let error = await MainActor.run { model.lastError }
        let msg = error ?? String(localized: "Your flights are up to date.")
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

extension OpenNextFlightIntent {
    func perform() async throws -> some IntentResult {
        await MainActor.run {
            let model = AppModel.shared
            if let f = SharedStore.featuredFlight(in: model.flights) { model.selectedFlightID = f.id }
        }
        return .result()
    }
}

@available(iOS 18.0, *)
extension ToggleFlightLiveActivityIntent {
    /// On: starts the Live Activity for the current or next flight (also the demo trip, as the detail button does).
    /// Off: ends it. Then the control and widgets redraw with the new state.
    func perform() async throws -> some IntentResult {
        let flights = await MainActor.run { AppModel.shared.flights }
        if let f = SharedStore.featuredFlight(in: flights) {
            if value {
                LiveActivities.start(f)
                // `start` asks the system in a task; give it a moment so the control redraws as on.
                try? await Task.sleep(nanoseconds: 400_000_000)
            } else {
                await LiveActivities.stop(f)
            }
        }
        LiveActivities.publishRunning()
        Widgets.reload()
        return .result()
    }
}
