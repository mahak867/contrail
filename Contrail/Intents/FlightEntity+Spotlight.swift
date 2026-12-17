import AppIntents
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

// Spotlight with actions: on iOS 18 and later each saved flight is indexed as a `FlightEntity` (an `IndexedEntity`),
// so Spotlight on iPhone, iPad and Mac can find it, open it with `OpenFlightIntent` and pass it to Shortcuts actions.
// iOS 17 keeps the hand-built `CSSearchableItem`s (`Spotlight` in SystemServices.swift).

/// What Spotlight shows and searches for one flight. Pure: built from the flight alone, and the status part doesn't
/// depend on the minute, so an unchanged flight isn't indexed again (`EfficiencyPolicy.spotlightDigest`).
struct FlightSpotlightCard: Equatable {
    /// "BA 117 LHR → JFK".
    var title: String
    /// "London to New York, Tue 2 Jun. On time".
    var description: String
    /// Number, digits, airline, cities, codes (and the friend's name on a friend's flight), without blanks or repeats.
    var keywords: [String]
    var start: Date
    var end: Date

    static func make(_ f: Flight, now: Date) -> FlightSpotlightCard {
        let day = Fmt.day(f.departure.scheduled, tz: f.departure.airport.timeZone)
        let status = EfficiencyPolicy.spotlightStatus(f, now: now)
        let fromCity = FlightSpeech.place(f.departure.airport), toCity = FlightSpeech.place(f.arrival.airport)
        var seen = Set<String>()
        let words = [f.number, f.flightNumberDigits, f.airlineName, f.airlineIATA, f.departure.airport.city, f.arrival.airport.city,
                     f.departure.airport.code, f.arrival.airport.code, f.friendName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return FlightSpotlightCard(title: "\(f.number) \(f.departure.airport.code) → \(f.arrival.airport.code)",
                                   description: String(localized: "\(fromCity) to \(toCity), \(day). \(status)"),
                                   keywords: words, start: f.departure.best, end: f.arrival.best)
    }

    /// The Core Spotlight attributes for the card.
    func attributeSet() -> CSSearchableItemAttributeSet {
        let a = CSSearchableItemAttributeSet(contentType: .content)
        a.title = title
        a.displayName = title
        a.contentDescription = description
        a.keywords = keywords
        a.startDate = start
        a.endDate = end
        return a
    }
}

@available(iOS 18.0, *)
extension FlightEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet { spotlightCard.attributeSet() }
}

/// Opens a flight in Contrail. Spotlight uses it when you tap an indexed flight; Siri and Shortcuts can too.
struct OpenFlightIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open flight"
    static var description = IntentDescription("Opens one of your flights in Contrail.")

    @Parameter(title: "Flight", requestValueDialog: "Which flight?")
    var target: FlightEntity

    init() {}

    init(target: FlightEntity) {
        self.target = target
    }

    func perform() async throws -> some IntentResult {
        let id = target.id
        await MainActor.run {
            let model = AppModel.shared
            if model.flight(id) != nil { model.selectedFlightID = id }
        }
        return .result()
    }
}

/// Keeps Spotlight in step with the saved flights: new and changed ones indexed, deleted ones removed. Only what
/// changed since the last save is sent, and the index is touched by one task at a time.
@MainActor
enum FlightSpotlight {
    /// What was last handed to the index, per flight. Empty at launch, so the first save indexes everything once.
    private static var indexed: [UUID: Int] = [:]
    /// The last index job; the next one waits for it (Core Spotlight wants one writer at a time).
    private static var queue: Task<Void, Never>?
    /// Set once the hand-built items of earlier versions have been cleared, so a flight isn't listed twice.
    private static let migratedKey = "spotlight.entities.v1"

    /// `sharedBy` is the name the shared flight files carry. Takes everything it needs as arguments: the model calls it
    /// from its own initializer, before `AppModel.shared` exists.
    static func sync(_ flights: [Flight], sharedBy: String, now: Date = .now) {
        if #available(iOS 18.0, *) {
            syncEntities(flights, sharedBy: sharedBy, now: now)
        } else {
            Spotlight.sync(flights, now: now)
        }
    }

    @available(iOS 18.0, *)
    private static func syncEntities(_ flights: [Flight], sharedBy: String, now: Date) {
        let change = EfficiencyPolicy.spotlightChanges(flights, indexed: indexed, now: now)
        indexed = change.digests
        let migrate = !SharedStore.defaults.bool(forKey: migratedKey)
        guard migrate || !change.index.isEmpty || !change.remove.isEmpty else { return }
        if migrate { SharedStore.defaults.set(true, forKey: migratedKey) }
        let store = FlightIntentStore.snapshot(flights: flights, sharedBy: sharedBy, now: now)
        let entities = change.index.map(store.entity(for:))
        let remove = change.remove
        let previous = queue
        queue = Task {
            await previous?.value
            let index = CSSearchableIndex.default()
            if migrate { try? await index.deleteSearchableItems(withDomainIdentifiers: ["flights"]) }
            if !entities.isEmpty { try? await index.indexAppEntities(entities, priority: 0) }
            if !remove.isEmpty { try? await index.deleteAppEntities(identifiedBy: remove, ofType: FlightEntity.self) }
        }
    }
}
