import Foundation
import SwiftUI

// Handoff: the flight you're looking at on the iPhone shows up on your iPad or Mac (and the other way round), and the
// same activity feeds Siri suggestions and Spotlight. The flight detail sets it with `.flightHandoff(f)`;
// `ContrailApp` opens it again with `onContinueUserActivity`. The parts that decide what goes in and which flight comes
// out are pure, so the tests cover them.

enum FlightHandoff {
    /// Declared in Info.plist under NSUserActivityTypes.
    static let activityType = "app.contrail.flight"

    enum Key {
        static let id = "flightID"
        static let number = "number"
        static let from = "from"
        static let departure = "dep"
    }

    /// The flight's id, and enough to find the same flight on another device, where it was saved under its own id.
    static func userInfo(for f: Flight) -> [String: String] {
        [Key.id: f.id.uuidString, Key.number: f.number, Key.from: f.departure.airport.code,
         Key.departure: String(Int(f.departure.scheduled.timeIntervalSince1970))]
    }

    /// The saved flight an activity points at: the same id, else the same number from the same airport leaving within
    /// 12 hours of the same time (yours before a friend's). Nil when there's no such flight here.
    static func flightID(from info: [AnyHashable: Any]?, in flights: [Flight]) -> UUID? {
        guard let info else { return nil }
        if let id = (info[Key.id] as? String).flatMap(UUID.init(uuidString:)), flights.contains(where: { $0.id == id }) { return id }
        guard let number = info[Key.number] as? String, !number.isEmpty, number.count <= 12,
              let from = info[Key.from] as? String,
              let dep = (info[Key.departure] as? String).flatMap(Double.init), dep.isFinite else { return nil }
        let when = Date(timeIntervalSince1970: dep)
        let matches = flights.filter { $0.matches(number: number) && $0.departure.airport.code == from
            && abs($0.departure.scheduled.timeIntervalSince(when)) < 12 * 3600 }
        return (matches.first { !$0.isFriend } ?? matches.first)?.id
    }

    /// "BA 117 · LHR → JFK", or "Sam · BA 117 · LHR → JFK" for a friend's flight.
    static func title(for f: Flight) -> String {
        var parts = [f.number, "\(f.departure.airport.code) → \(f.arrival.airport.code)"]
        if let name = f.friendName { parts.insert(name, at: 0) }
        return parts.joined(separator: " · ")
    }

    /// Words the activity can be found by in Spotlight.
    static func keywords(for f: Flight) -> Set<String> {
        Set([f.number, f.flightNumberDigits, f.airlineName, f.departure.airport.code, f.arrival.airport.code,
             f.departure.airport.city, f.arrival.airport.city].filter { !$0.isEmpty })
    }

    /// Fills the activity. The live page, when one runs, is also its web address, so a device without Contrail opens
    /// the page in the browser.
    static func configure(_ a: NSUserActivity, flight f: Flight, livePage: URL?) {
        a.title = title(for: f)
        a.userInfo = userInfo(for: f)
        a.requiredUserInfoKeys = Set(userInfo(for: f).keys)
        a.keywords = keywords(for: f)
        a.isEligibleForHandoff = true
        a.isEligibleForSearch = true
        a.isEligibleForPrediction = true
        a.persistentIdentifier = f.id.uuidString
        a.webpageURL = FlightFile.safePage(livePage)
    }
}

extension View {
    /// Advertises this flight for Handoff, Siri suggestions and Spotlight while the view is on screen.
    func flightHandoff(_ f: Flight) -> some View { modifier(FlightHandoffModifier(flight: f)) }
}

struct FlightHandoffModifier: ViewModifier {
    var flight: Flight

    func body(content: Content) -> some View {
        let f = flight
        let page = LiveShareManager.shared.record(for: f.id)?.link
        return content.userActivity(FlightHandoff.activityType) { activity in
            FlightHandoff.configure(activity, flight: f, livePage: page)
        }
    }
}
