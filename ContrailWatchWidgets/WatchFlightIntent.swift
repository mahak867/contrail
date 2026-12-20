import AppIntents
import CoreLocation
import RelevanceKit
import SwiftUI
import WidgetKit

// What the watch's "Next flight" complication follows: your next flight (the default, and what it always showed) or
// one flight you pick. On watchOS 26 you choose it when you edit the face; earlier versions list ready-made choices
// (`recommendations()`). The choice is resolved by `WidgetFlightPick` (Shared, unit tested), like the iPhone widget.

/// The two things the complication can follow.
enum WatchFlightSourceAppEnum: String, AppEnum {
    case next, chosen

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Flight to show"
    static var caseDisplayRepresentations: [WatchFlightSourceAppEnum: DisplayRepresentation] = [
        .next: "My next flight",
        .chosen: "A flight I pick"
    ]

    var source: WidgetFlightSource { self == .chosen ? .chosen : .next }
}

/// A flight saved in Contrail, as the complication's flight picker lists it.
struct WatchFlightEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Flight"
    static var defaultQuery = WatchFlightQuery()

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

struct WatchFlightQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [UUID]) async throws -> [WatchFlightEntity] {
        let flights = SharedStore.loadFlights()
        return identifiers.compactMap { id in flights.first { $0.id == id }.map(WatchFlightEntity.init) }
    }

    /// In the air, then upcoming, then just landed; yours before your friends'.
    func suggestedEntities() async throws -> [WatchFlightEntity] {
        WidgetFlightPick.pickable(SharedStore.loadFlights(), now: Date()).map(WatchFlightEntity.init)
    }
}

/// The complication's settings.
struct WatchFlightIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Flight to show"
    static var description = IntentDescription("Choose the flight this complication follows.")
    static var isDiscoverable: Bool = false

    @Parameter(title: "Show", default: .next)
    var source: WatchFlightSourceAppEnum

    @Parameter(title: "Flight")
    var flight: WatchFlightEntity?

    static var parameterSummary: some ParameterSummary {
        When(\WatchFlightIntent.$source, .equalTo, .chosen) {
            Summary("Show \(\WatchFlightIntent.$source): \(\WatchFlightIntent.$flight)")
        } otherwise: {
            Summary("Show \(\WatchFlightIntent.$source)")
        }
    }

    init() {}

    /// Follows one flight.
    init(flight f: Flight) {
        self.init()
        source = .chosen
        flight = WatchFlightEntity(f)
    }

    func resolve(_ flights: [Flight], at d: Date) -> Flight? {
        WidgetFlightPick.resolve(source: source.source, flightID: flight?.id, friend: nil, flights: flights, now: d).flight
    }

    func relevant(_ flights: [Flight]) -> [Flight] {
        WidgetFlightPick.relevant(source: source.source, flightID: flight?.id, friend: nil, flights: flights)
    }
}

/// The "Next flight" complication's timeline, with the flight it follows resolved again at every entry, so "next
/// flight" moves on by itself. Same entry dates and Smart Stack ranking as `ComplicationTimeline`.
struct ConfigurableComplicationTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry { ComplicationEntry(date: .now, flight: nil, face: nil, relevance: nil) }

    func snapshot(for configuration: WatchFlightIntent, in context: Context) async -> ComplicationEntry {
        let now = Date()
        let flights = SharedStore.loadFlights()
        return ComplicationTimeline.entry(for: configuration.resolve(flights, at: now), info: SharedStore.loadWatchInfo(), at: now)
    }

    func timeline(for configuration: WatchFlightIntent, in context: Context) async -> Timeline<ComplicationEntry> {
        let flights = SharedStore.loadFlights()
        let info = SharedStore.loadWatchInfo()
        let now = Date()
        let entries = ComplicationTimeline.dates(around: configuration.relevant(flights), now: now)
            .map { ComplicationTimeline.entry(for: configuration.resolve(flights, at: $0), info: info, at: $0) }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(3 * 3600)))
    }

    /// watchOS 26 lets people configure the complication on the face, so no ready-made choices there. Earlier
    /// versions can't edit it, so they list "Next flight" and a few flights to follow.
    func recommendations() -> [AppIntentRecommendation<WatchFlightIntent>] {
        if #available(watchOS 26.0, *) { return [] }
        var out = [AppIntentRecommendation(intent: WatchFlightIntent(), description: Text("Next flight"))]
        for f in WidgetFlightPick.pickable(SharedStore.loadFlights(), now: Date()).prefix(3) {
            out.append(AppIntentRecommendation(intent: WatchFlightIntent(flight: f), description: Text(verbatim: f.number)))
        }
        return out
    }
}

// MARK: - Smart Stack card (watchOS 26)

@available(watchOS 26.0, *)
struct FlightRelevanceEntry: RelevanceEntry {
    let entry: ComplicationEntry
}

/// One card per upcoming flight of yours (`WatchSmartStack`, unit tested): relevant from 3 hours before departure
/// until landing, and near the departure airport.
@available(watchOS 26.0, *)
struct FlightRelevanceProvider: RelevanceEntriesProvider {
    func relevance() async -> WidgetRelevance<WatchFlightIntent> {
        let flights = SharedStore.loadFlights()
        var attributes: [WidgetRelevanceAttribute<WatchFlightIntent>] = []
        for card in WatchSmartStack.cards(for: flights, now: Date()) {
            guard let f = flights.first(where: { $0.id == card.flightID }) else { continue }
            let intent = WatchFlightIntent(flight: f)
            attributes.append(WidgetRelevanceAttribute(configuration: intent,
                                                       context: .date(interval: DateInterval(start: card.start, end: card.end), kind: .scheduled)))
            if let lat = card.latitude, let lon = card.longitude {
                let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                              radius: WatchSmartStack.airportRadius, identifier: card.flightID.uuidString)
                attributes.append(WidgetRelevanceAttribute(configuration: intent, context: .location(region)))
            }
        }
        return WidgetRelevance(attributes)
    }

    func entry(configuration: WatchFlightIntent, context: Context) async throws -> FlightRelevanceEntry {
        let now = Date()
        let flights = SharedStore.loadFlights()
        if context.isPreview {
            return FlightRelevanceEntry(entry: ComplicationTimeline.entry(for: SharedStore.featuredFlight(in: flights, now: now),
                                                                          info: SharedStore.loadWatchInfo(), at: now))
        }
        return FlightRelevanceEntry(entry: ComplicationTimeline.entry(for: configuration.resolve(flights, at: now),
                                                                      info: SharedStore.loadWatchInfo(), at: now))
    }

    func placeholder(context: Context) -> FlightRelevanceEntry {
        FlightRelevanceEntry(entry: ComplicationEntry(date: .now, flight: nil, face: nil, relevance: nil))
    }
}

/// "At the airport": the flight's card in the Smart Stack while it matters, without adding anything to the stack.
/// It stands in for the "Next flight" complication there, so the two don't both show.
@available(watchOS 26.0, *)
struct FlightSmartStackWidget: Widget {
    static let kind = "FlightSmartStackCard"

    var body: some WidgetConfiguration {
        RelevanceConfiguration(kind: Self.kind, provider: FlightRelevanceProvider()) { entry in
            ComplicationView(entry: entry.entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("At the airport")
        .description("Your flight in the Smart Stack from 3 hours before departure until landing.")
        .supportedFamilies([.accessoryRectangular])
        .associatedKind(NextFlightComplication.kind)
    }
}
