import AppIntents

// The widget extension compiles the same intent types so its buttons and controls can name them. The system runs
// these intents in the app's process (a Live Activity intent, and an intent that opens the app), so these bodies
// are not expected to run; they only satisfy the protocol in this target.

extension RefreshFlightsIntent {
    func perform() async throws -> some IntentResult { .result() }
}

extension OpenNextFlightIntent {
    func perform() async throws -> some IntentResult { .result() }
}

@available(iOS 18.0, *)
extension ToggleFlightLiveActivityIntent {
    func perform() async throws -> some IntentResult { .result() }
}
