import AppIntents
import SwiftUI
import WidgetKit

// What the "Next flight" widget follows (iOS 17 App Intent configuration). Touch and hold the widget, Edit Widget:
// your next flight (the default), one flight you pick (yours or a friend's), or a friend's next flight, which moves on
// to their following flight by itself. The choice is resolved by `WidgetFlightPick` (Shared, unit tested); the types
// here only describe it to the system. They read the same App Group file the widgets already read.

/// The three things the widget can follow.
enum WidgetFlightSourceAppEnum: String, AppEnum {
    case next, chosen, friend

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Flight to show"
    static var caseDisplayRepresentations: [WidgetFlightSourceAppEnum: DisplayRepresentation] = [
        .next: "My next flight",
        .chosen: "A flight I pick",
        .friend: "A friend's next flight"
    ]

    var source: WidgetFlightSource { WidgetFlightSource(rawValue: rawValue) ?? .next }
}

/// A flight saved in Contrail, as the widget's flight picker lists it.
struct WidgetFlightEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Flight"
    static var defaultQuery = WidgetFlightQuery()

    var id: UUID
    var number: String
    var subtitle: String
    var isFriend: Bool

    init(_ f: Flight) {
        id = f.id
        number = f.number
        subtitle = WidgetFlightPick.subtitle(f)
        isFriend = f.isFriend
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: number),
                              subtitle: LocalizedStringResource(stringLiteral: subtitle),
                              image: DisplayRepresentation.Image(systemName: isFriend ? "person.crop.circle" : "airplane"))
    }
}

struct WidgetFlightQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [UUID]) async throws -> [WidgetFlightEntity] {
        let flights = SharedStore.loadFlights()
        return identifiers.compactMap { id in flights.first { $0.id == id }.map(WidgetFlightEntity.init) }
    }

    /// In the air, then upcoming, then just landed; yours before your friends'.
    func suggestedEntities() async throws -> [WidgetFlightEntity] {
        WidgetFlightPick.pickable(SharedStore.loadFlights(), now: .now).map(WidgetFlightEntity.init)
    }
}

/// A friend whose flights are in Contrail, by the name their flights carry.
struct WidgetFriendEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Friend"
    static var defaultQuery = WidgetFriendQuery()

    var id: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: id), subtitle: nil,
                              image: DisplayRepresentation.Image(systemName: "person.crop.circle"))
    }
}

struct WidgetFriendQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [String]) async throws -> [WidgetFriendEntity] {
        identifiers.map { WidgetFriendEntity(id: $0) }
    }

    func suggestedEntities() async throws -> [WidgetFriendEntity] {
        WidgetFlightPick.friends(in: SharedStore.loadFlights()).map { WidgetFriendEntity(id: $0) }
    }
}

/// The widget's settings.
struct FlightWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Flight to show"
    static var description = IntentDescription("Choose the flight this widget follows.")
    static var isDiscoverable: Bool = false

    @Parameter(title: "Show", default: .next)
    var source: WidgetFlightSourceAppEnum

    @Parameter(title: "Flight")
    var flight: WidgetFlightEntity?

    @Parameter(title: "Friend")
    var friend: WidgetFriendEntity?

    /// Only the setting that applies shows under "Show".
    static var parameterSummary: some ParameterSummary {
        When(\FlightWidgetIntent.$source, .equalTo, .chosen) {
            Summary("Show \(\FlightWidgetIntent.$source): \(\FlightWidgetIntent.$flight)")
        } otherwise: {
            When(\FlightWidgetIntent.$source, .equalTo, .friend) {
                Summary("Show \(\FlightWidgetIntent.$source): \(\FlightWidgetIntent.$friend)")
            } otherwise: {
                Summary("Show \(\FlightWidgetIntent.$source)")
            }
        }
    }

    init() {}

    var pick: (source: WidgetFlightSource, flightID: UUID?, friend: String?) {
        (source.source, flight?.id, friend?.id)
    }
}

/// Around a flight, one entry every 5 minutes for the next 2 hours, so progress and countdowns move without the
/// app running. With nothing close, hourly entries and a later rebuild (see `WidgetSchedule`). Each entry resolves the
/// setting again, so "next flight" moves on by itself.
struct ConfigurableFlightTimeline: AppIntentTimelineProvider {
    /// While loading, and in the widget gallery with nothing to show yet, a made-up flight (WidgetSample) instead of
    /// "No upcoming flights", so the gallery shows what the widget looks like.
    func placeholder(in context: Context) -> FlightEntry {
        let now = Date()
        return FlightEntry(date: now, flight: WidgetSample.today(now: now).first)
    }

    func snapshot(for configuration: FlightWidgetIntent, in context: Context) async -> FlightEntry {
        let now = Date()
        let entry = Self.entry(configuration, flights: SharedStore.loadFlights(), at: now, until: now.addingTimeInterval(3600))
        if context.isPreview && entry.flight == nil { return placeholder(in: context) }
        return entry
    }

    func timeline(for configuration: FlightWidgetIntent, in context: Context) async -> Timeline<FlightEntry> {
        let flights = SharedStore.loadFlights()
        let now = Date()
        let p = configuration.pick
        let relevant = WidgetFlightPick.relevant(source: p.source, flightID: p.flightID, friend: p.friend, flights: flights)
        let plan = WidgetSchedule.plan(relevant, now: now, includeFriends: true)
        let entries = plan.dates.indices.map { i -> FlightEntry in
            let until = i + 1 < plan.dates.count ? plan.dates[i + 1] : plan.reloadAfter
            return Self.entry(configuration, flights: flights, at: plan.dates[i], until: until)
        }
        return Timeline(entries: entries, policy: .after(plan.reloadAfter))
    }

    static func entry(_ configuration: FlightWidgetIntent, flights: [Flight], at d: Date, until: Date) -> FlightEntry {
        let p = configuration.pick
        let result = WidgetFlightPick.resolve(source: p.source, flightID: p.flightID, friend: p.friend, flights: flights, now: d)
        let f = result.flight
        // Only your own flights push the widget up the Smart Stack.
        let score = f?.isFriend == true ? 0 : WidgetSchedule.relevance(f, at: d)
        return FlightEntry(date: d, flight: f,
                           relevance: TimelineEntryRelevance(score: score, duration: max(60, until.timeIntervalSince(d))),
                           emptyText: emptyText(result), emptyHint: emptyHint(result))
    }

    /// The next step under the empty text, on the Home Screen only.
    static func emptyHint(_ r: WidgetFlightPick.Result) -> String? {
        switch r {
        case .nothingUpcoming: return String(localized: "Add one in Contrail and it shows here.")
        default: return nil
        }
    }

    static func emptyText(_ r: WidgetFlightPick.Result) -> String? {
        switch r {
        case .flight: return nil
        case .nothingUpcoming: return String(localized: "No upcoming flights")
        case .flightRemoved: return String(localized: "Edit the widget to pick a flight")
        case .friendQuiet(let name): return String(localized: "No flights for \(name) right now")
        case .noFriendChosen: return String(localized: "Edit the widget to pick a friend")
        }
    }
}
