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
