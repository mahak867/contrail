import Foundation

// What the recorded ADS-B track says on its own: when the plane took off and landed, and when it should land at its
// current ground speed. Pure functions over `FlightTrack` and `LivePosition`, so they can be tested with recorded tracks.
// These values are labelled "ADS-B observed" and never replace a time the airline confirmed; the two are shown side by side.

/// A takeoff or landing seen in the track.
struct ADSBMilestone: Hashable {
    /// The first fix that showed the change.
    var time: Date
    /// Seconds between that fix and the one before it: the time is known to within this much.
    var bracket: TimeInterval
    var coord: Coord
    /// Where it landed (the arrival airport or the one it diverted to). Nil for a takeoff.
    var airportCode: String?
}

struct ADSBObservation: Hashable {
    var takeoff: ADSBMilestone?
    var landing: ADSBMilestone?

    static let empty = ADSBObservation()
    var isEmpty: Bool { takeoff == nil && landing == nil }
}

/// Landing time worked out from one fix: distance left over ground speed, plus time for slowing down on the approach.
struct ADSBArrivalEstimate: Hashable {
    var landing: Date
    /// When the fix it was worked out from was taken.
    var fixTime: Date
    var remainingKm: Double
    var groundSpeedKt: Double
    var source: String
}

/// The schedule feed and the ADS-B estimate differ by more than the threshold.
struct SourceDisagreement: Hashable {
    enum Newer: Hashable { case adsb, schedule }
    var adsbLanding: Date
    var scheduleLanding: Date
    /// ADS-B minus schedule, whole minutes; positive when ADS-B says later.
    var minutes: Int
    var newer: Newer
}

enum ADSBMilestones {
    /// A takeoff roll reaches this ground speed.
    static let rollSpeedKt = 60.0
    /// Without a recorded roll, the first airborne fix must already be this fast (and the next one airborne too).
    static let flyingSpeedKt = 100.0
    /// The ground fix before a takeoff must be this close to the departure airport.
    static let takeoffRadiusKm = 10.0
    /// A landing is the first on-ground fix this close to the arrival airport.
    static let landingRadiusKm = 5.0
    /// With a longer gap between the two fixes, the time isn't known well enough to show.
    static let maxBracket: TimeInterval = 5 * 60
    /// Sources more than this far apart are flagged.
    static let disagreementMinutes = 10

    // MARK: Takeoff and landing

    /// The first airborne fix after a ground roll of 60 kt or more near the departure airport. When the roll fell between
    /// two fixes, the airborne fix must already be flying (100 kt or more) and the next fix airborne too, so a brief
    /// glitch in the on-ground flag while taxiing doesn't count.
    static func takeoff(in pts: [TrackPoint], departure: Coord?) -> ADSBMilestone? {
        guard pts.count >= 2 else { return nil }
        for i in 1..<pts.count where !pts[i].gnd && pts[i - 1].gnd {
            let ground = pts[i - 1], air = pts[i]
            if let d = departure, GeoMath.distanceKm(ground.coord, d) > takeoffRadiusKm { continue }
            var rolled = false
            var j = i - 1
            while j >= 0, pts[j].gnd, air.t.timeIntervalSince(pts[j].t) <= 180 {
                if (pts[j].gs ?? 0) >= rollSpeedKt { rolled = true; break }
                j -= 1
            }
            let staysUp = i + 1 < pts.count && !pts[i + 1].gnd
            let flying = (air.gs ?? 0) >= flyingSpeedKt && staysUp
            guard rolled || flying else { continue }
            let gap = air.t.timeIntervalSince(ground.t)
            guard gap <= maxBracket else { return nil }
            return ADSBMilestone(time: air.t, bracket: gap, coord: air.coord, airportCode: nil)
        }
        return nil
    }

    /// The first on-ground fix within 5 km of one of the airports, after the plane was seen in the air.
    static func landing(in pts: [TrackPoint], airports: [AirportRef], after: Date? = nil) -> ADSBMilestone? {
        let targets = airports.filter { $0.code != "???" && !($0.lat == 0 && $0.lon == 0) }
        guard !targets.isEmpty else { return nil }
        var airborneSeen = false
        for (i, p) in pts.enumerated() {
            if let after, p.t <= after { if !p.gnd { airborneSeen = true }; continue }
            if !p.gnd { airborneSeen = true; continue }
            guard airborneSeen, i > 0 else { continue }
            guard let a = targets.first(where: { GeoMath.distanceKm(p.coord, $0.coordinate) <= landingRadiusKm }) else { continue }
            let gap = p.t.timeIntervalSince(pts[i - 1].t)
            // Seen on the ground, but too long after the last airborne fix to say when it touched down.
            guard gap <= maxBracket else { return nil }
            return ADSBMilestone(time: p.t, bracket: gap, coord: p.coord, airportCode: a.code)
        }
        return nil
    }

    /// Takeoff and landing for a flight from its track.
    static func observe(_ track: FlightTrack?, flight f: Flight) -> ADSBObservation {
        guard let pts = track?.points, pts.count >= 2 else { return .empty }
        let off = takeoff(in: pts, departure: f.departure.airport.code == "???" ? nil : f.departure.airport.coordinate)
        let airports = [f.arrival.airport] + [f.divertedTo].compactMap { $0 }
        let down = landing(in: pts, airports: airports, after: off?.time)
        return ADSBObservation(takeoff: off, landing: down)
    }

    // MARK: Independent arrival estimate

    /// Extra time for slowing down on descent and approach: up to 10 minutes while still at cruise speed, less when close.
    static func approachAllowance(remainingKm: Double, groundSpeedKt: Double) -> TimeInterval {
        guard groundSpeedKt > 250 else { return 0 }
        return 600 * min(1, max(0, remainingKm) / 180)
    }

    /// Landing time from one airborne fix at 100 kt or more. Nil on the ground, when slower, or already over the airport.
    static func arrivalEstimate(from p: LivePosition, to dest: Coord) -> ADSBArrivalEstimate? {
        guard !p.onGround, let gs = p.groundSpeedKt, gs >= flyingSpeedKt else { return nil }
        let km = GeoMath.distanceKm(p.coordinate, dest)
        guard km > landingRadiusKm else { return nil }
        let seconds = km / (gs * 1.852) * 3600 + approachAllowance(remainingKm: km, groundSpeedKt: gs)
        return ADSBArrivalEstimate(landing: p.reportedAt.addingTimeInterval(seconds), fixTime: p.reportedAt,
                                   remainingKm: km, groundSpeedKt: gs, source: p.source)
    }

    /// The estimate for a flight in the air, from a fix no older than 30 minutes.
    static func arrivalEstimate(_ f: Flight, now: Date) -> ADSBArrivalEstimate? {
        guard let p = f.position, now.timeIntervalSince(p.reportedAt) <= 30 * 60, f.phase != .cancelled,
              f.arrival.actual == nil else { return nil }
        return arrivalEstimate(from: p, to: (f.divertedTo ?? f.arrival.airport).coordinate)
    }

    /// Compares the ADS-B landing estimate with the schedule feed's landing time. Nil when they are 10 minutes or less apart.
    static func disagreement(_ est: ADSBArrivalEstimate, scheduleLanding: Date, scheduleObservedAt: Date?,
                             threshold: Int = disagreementMinutes) -> SourceDisagreement? {
        let minutes = Int((est.landing.timeIntervalSince(scheduleLanding) / 60).rounded())
        guard abs(minutes) > threshold else { return nil }
        let newer: SourceDisagreement.Newer = (scheduleObservedAt ?? .distantPast) > est.fixTime ? .schedule : .adsb
        return SourceDisagreement(adsbLanding: est.landing, scheduleLanding: scheduleLanding, minutes: minutes, newer: newer)
    }

    /// The disagreement for a flight in the air, against the landing time the schedule feed implies.
    static func disagreement(_ f: Flight, now: Date) -> SourceDisagreement? {
        guard f.divertedTo == nil, let est = arrivalEstimate(f, now: now) else { return nil }
        return disagreement(est, scheduleLanding: FlightClock.landing(f), scheduleObservedAt: f.stamp(.arrTime)?.observedAt)
    }
}
