import SwiftUI

/// Screenshot runs only (Debug builds with `-contrail.shot 1`):
///   `-contrail.shot.livepage YES`  the Live page sheet for the demo flight in the air (VL 12), with a made-up page
///                                  that is never sent or saved
///   `-contrail.shot.story recap`   the Year in review story, opened on its last card (the year on one card)
///   `-contrail.shot.siri YES`      what Siri says and shows for "What's my gate", "When does my flight land",
///                                  "Is my flight on time" and "Track flight", on the demo trip (the simulator can't
///                                  capture Siri itself)
/// Normal launches and release builds never show any of them.
private struct ShareRecapSiriShots: ViewModifier {
    @EnvironmentObject var model: AppModel
    @State private var livePage: UUID?
    @State private var storyYear: Int?
    @State private var siri = false

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding(get: { livePage != nil }, set: { if !$0 { livePage = nil } })) {
                if let id = livePage { LivePageSheet(flightID: id).environmentObject(model) }
            }
            .fullScreenCover(isPresented: Binding(get: { storyYear != nil }, set: { if !$0 { storyYear = nil } })) {
                if let year = storyYear {
                    YearStoryView(year: year, flights: model.flights, miles: model.settings.usesMiles, startAtRecap: true)
                }
            }
            .fullScreenCover(isPresented: $siri) {
                SiriAnswersPage(flights: model.flights, now: .now)
            }
            .task {
                guard ScreenshotScenario.isActive else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                await open()
            }
    }

    @MainActor
    private func open() async {
        let d = UserDefaults.standard
        if d.bool(forKey: "contrail.shot.livepage"),
           let f = model.flights.first(where: { $0.number == "VL 12" && !$0.isFriend }) ?? model.flights.first {
            LiveShareManager.shared.seedForScreenshots(flightID: f.id)
            livePage = f.id
        } else if d.string(forKey: "contrail.shot.story") == "recap" {
            storyYear = PassportStats.years(in: model.flights).first { year in
                !YearStory(year: year, flights: model.flights).isEmpty
            } ?? Calendar.current.component(.year, from: .now)
        } else if d.bool(forKey: "contrail.shot.siri") {
            siri = true
        }
    }
}

extension View {
    /// The live page, year recap and Siri screenshots (see `ShareRecapSiriShots`).
    func shareRecapSiriShots() -> some View { modifier(ShareRecapSiriShots()) }
}

/// Screenshot runs only: each Siri answer as Siri shows it, the spoken line over the snippet card, for the demo trip.
struct SiriAnswersPage: View {
    var flights: [Flight]
    var now: Date

    private struct Answer: Identifiable {
        var id: String { question }
        var question: String
        var line: String
        var snippet: FlightSnippet?
    }

    private var answers: [Answer] {
        let gateFlight = flightForQuestion(flights, now: now)
        let landing = LandingAnswer.answer(flights: flights, now: now)
        let landingFlight = landing.flightID.flatMap { id in flights.first { $0.id == id } }
        let delayFlight = flightForQuestion(flights, now: now, includeCancelled: true)
        let tracked = flights.first { $0.number == "VL 3" } ?? flights.first
        let trackedNumber = tracked?.number ?? "VL 3"
        return [
            Answer(question: String(localized: "What's my gate?"), line: NextGateIntent.answer(flights: flights, now: now),
                   snippet: gateFlight.map { FlightSnippet.make($0, now: now, focus: .gate) }),
            Answer(question: String(localized: "When does my flight land?"), line: landing.line,
                   snippet: landingFlight.map { FlightSnippet.make($0, now: now, focus: .landing) }),
            Answer(question: String(localized: "Is my flight on time?"), line: IsMyFlightDelayedIntent.answer(flights: flights, now: now),
                   snippet: delayFlight.map { FlightSnippet.make($0, now: now, focus: .delay) }),
            Answer(question: String(localized: "Track flight \(trackedNumber)"),
                   line: tracked.map { FlightAnswers.trackedLine($0, demo: true) } ?? "",
                   snippet: tracked.map { FlightSnippet.make($0, now: now, focus: .status) }),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Siri and Shortcuts").font(.largeTitle.weight(.bold))
                ForEach(answers) { a in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: "\u{201C}\(a.question)\u{201D}").font(.headline).foregroundStyle(Theme.muted)
                        Text(a.line).font(.body.weight(.semibold))
                        FlightSnippetView(snippet: a.snippet)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                }
            }
            .padding(16)
        }
        .background(Theme.ground.ignoresSafeArea())
    }
}
