import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads flights out of text with Apple's on-device language model (iOS 26 with Apple Intelligence on), when the
/// rule-based `ImportParser` found nothing or left gaps. The text never leaves the phone. The model only proposes:
/// `SmartImport` checks every proposal and the user confirms each flight in the review list. On any other phone,
/// or when the model isn't ready, this quietly returns what the rules found.
enum OnDeviceFlightReader {
    /// True when the on-device model can be used right now.
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// Whether reading `rule` results with the model could add anything here.
    static func shouldRead(after rule: [ImportCandidate]) -> Bool {
        SmartImport.needsModel(rule) && isAvailable
    }

    /// The rule-based results, with the model's checked proposals merged in when the rules missed something.
    static func candidates(in text: String, source: String, rule: [ImportCandidate], now: Date = .now) async -> [ImportCandidate] {
        guard shouldRead(after: rule) else { return rule }
        let proposals = await propose(from: text, now: now)
        guard !proposals.isEmpty else { return rule }
        let checked = proposals.compactMap { SmartImport.validate($0, source: source, now: now) }
        return SmartImport.merge(rule: rule, proposed: checked)
    }

    /// Raw proposals from the model, or none when it isn't available or fails for any reason.
    static func propose(from text: String, now: Date = .now) async -> [ProposedFlight] {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard isAvailable, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            do {
                let session = LanguageModelSession(instructions: SmartImport.instructions)
                let response = try await session.respond(to: SmartImport.prompt(for: text, now: now), generating: GeneratedBooking.self)
                return response.content.flights.prefix(SmartImport.maxProposals).map {
                    ProposedFlight(flightNumber: $0.flightNumber, date: $0.date, origin: $0.origin, destination: $0.destination,
                                   departureTime: $0.departureTime, bookingReference: $0.bookingReference)
                }
            } catch {
                return []
            }
        }
        #endif
        return []
    }
}

#if canImport(FoundationModels)
/// What the model is asked to generate. Plain strings only; `SmartImport.validate` decides what is real.
@available(iOS 26.0, *)
@Generable(description: "The flights in a travel booking or itinerary")
struct GeneratedBooking {
    @Guide(description: "Every flight the text states, in the order they appear")
    var flights: [GeneratedFlight]
}

@available(iOS 26.0, *)
@Generable(description: "One flight from a booking")
struct GeneratedFlight {
    @Guide(description: "Airline IATA code and number, like BA 117 or 6E 2134")
    var flightNumber: String
    @Guide(description: "Local departure date as yyyy-MM-dd")
    var date: String
    @Guide(description: "Three-letter IATA code of the departure airport, like LHR")
    var origin: String
    @Guide(description: "Three-letter IATA code of the arrival airport, like JFK")
    var destination: String
    @Guide(description: "Local departure time as HH:mm, or empty when not given")
    var departureTime: String
    @Guide(description: "Booking reference or PNR, or empty when not given")
    var bookingReference: String
}
#endif
