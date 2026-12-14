import Foundation

/// Facts the iPhone works out for the Apple Watch, which has neither the airport database (connections) nor the
/// airline directory (passenger rights). Sent in the watch context next to the flights, keyed by flight ID.
struct WatchFlightInfo: Codable, Hashable {
    /// The connection out of this flight's arrival airport, when the next flight on the list connects there.
    var connection: WatchConnection?
    /// The strongest passenger-rights headline, e.g. "Up to €600 compensation", when the flight is cancelled or
    /// delayed past the threshold. Already in the phone's language.
    var rightsHeadline: String?
    /// The rules that headline comes from, e.g. "EU rules (EU261)".
    var rightsRegime: String?

    var isEmpty: Bool { connection == nil && rightsHeadline == nil }
}

/// One connection, reduced to what fits on the wrist.
struct WatchConnection: Codable, Hashable {
    enum Risk: String, Codable, CaseIterable {
        case relaxed, normal, tight, risky

        var label: String {
            switch self {
            case .relaxed: return String(localized: "Relaxed connection")
            case .normal: return String(localized: "Normal connection")
            case .tight: return String(localized: "Tight connection")
            case .risky: return String(localized: "Risky connection")
            }
        }

        /// Same glyphs as the iPhone's connection card, so the state is never carried by colour alone.
        var symbol: String {
            switch self {
            case .risky: return "exclamationmark.triangle.fill"
            case .tight: return "exclamationmark.circle.fill"
            case .relaxed, .normal: return "checkmark.circle.fill"
            }
        }

        var needsAttention: Bool { self == .tight || self == .risky }
    }

    /// The connecting flight's number, e.g. "BA 117".
    var nextNumber: String
    var nextGate: String?
    var risk: Risk
    /// Minutes left over once every step of the connection is done; negative when it is short.
    var marginMinutes: Int
    /// Arrival gate to departure gate, in minutes. Nil when the connection changes airport.
    var walkMinutes: Int?
    /// True when the walk was timed from the two gates' map positions rather than the usual guess.
    var walkMeasured: Bool = false
    /// The gates are far enough apart that the airport most likely has a train or walkway between them.
    var likelyTrain: Bool = false

    /// "25m to spare" or "10m short".
    var marginText: String {
        let d = Fmt.duration(Double(abs(marginMinutes)) * 60)
        return marginMinutes >= 0 ? String(localized: "\(d) to spare", comment: "Connection margin, e.g. 25m to spare")
                                  : String(localized: "\(d) short", comment: "Connection shortfall, e.g. 10m short")
    }

    /// "Gate to gate 12m", or "about 10m" when it is the usual guess rather than measured. Nil when unknown.
    var walkText: String? {
        guard let m = walkMinutes else { return nil }
        let d = Fmt.duration(Double(m) * 60)
        return walkMeasured ? String(localized: "Gate to gate \(d)", comment: "Walking time between two gates, e.g. Gate to gate 12m")
                            : String(localized: "Gate to gate about \(d)", comment: "Estimated walking time between two gates")
    }

    var walkSymbol: String { likelyTrain ? "tram.fill" : "figure.walk" }

    /// "Then BA 117 from gate C3", or "Then BA 117" before the gate is published.
    var nextText: String {
        if let g = nextGate, !g.isEmpty {
            return String(localized: "Then \(nextNumber) from gate \(g)", comment: "Connecting flight number and its departure gate")
        }
        return String(localized: "Then \(nextNumber)", comment: "Connecting flight number")
    }
}

/// Smart Stack ranking for the watch complication. From 3 hours before departure until landing the next flight
/// ranks high; it ranks highest when something needs a look: a gate that just moved, a tight or risky connection,
/// or a delay or cancellation that gives you passenger rights. Nothing outside that window.
enum WatchRelevance {
    static let lead: TimeInterval = 3 * 3600
    static let gateWindow: TimeInterval = 30 * 60

    /// Score from 0 to 100 and how long it holds from `d`.
    static func score(_ f: Flight, info: WatchFlightInfo?, at d: Date) -> (score: Float, duration: TimeInterval) {
        guard !f.isFriend, FlightClock.phase(f, at: d) != .cancelled else { return (0, 0) }
        let start = f.departure.best.addingTimeInterval(-lead), end = FlightClock.landing(f)
        guard d >= start, d < end else { return (0, 0) }
        let gateMoved = f.lastDepartureGateMove.map { d.timeIntervalSince($0) < gateWindow } ?? false
        let attention = gateMoved || info?.connection?.risk.needsAttention == true || info?.rightsHeadline != nil
        return (attention ? 100 : 90, end.timeIntervalSince(d))
    }
}

extension SharedStore {
    static var watchInfoURL: URL { directory.appendingPathComponent("watch-info.json") }

    /// The phone's extra facts as the watch last received them, keyed by flight ID.
    static func loadWatchInfo() -> [String: WatchFlightInfo] {
        guard let data = try? Data(contentsOf: watchInfoURL),
              let info = try? decoder.decode([String: WatchFlightInfo].self, from: data) else { return [:] }
        return info
    }
}
