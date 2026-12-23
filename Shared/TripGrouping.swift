import Foundation

/// Your own flights grouped into trips, for My Flights and Passport. Pure, so it is easy to test.
///
/// The chaining rule is `TripOverview`'s (the Mac app and the desktop widget): a leg joins the trip before it when it
/// leaves within `TripOverview.defaultMaxGap` of that trip's last arrival. Two checks keep apart flights that can't be
/// one person's journey: a leg that leaves before the last one has landed, and a leg that leaves from an airport too far
/// from where the last one landed to reach on the ground. When two open trips could take a leg, the one that landed at
/// the leg's own airport wins, then the shortest gap. The user's renames, splits and joins (`TripOverrides`) are applied
/// on top.
enum TripGrouping {
    /// The same two days as the Mac and widget trips.
    static let maxGap: TimeInterval = TripOverview.defaultMaxGap
    /// Farthest apart a landing and the next departure may be and still be one trip (an open jaw by train or car).
    static let maxGroundKm: Double = 800
    /// A next departure may sit this far before the last landing (sources disagree by a few minutes) and still link.
    static let overlapTolerance: TimeInterval = 15 * 60

    struct Layover: Equatable {
        /// Where the earlier leg landed.
        var airport: AirportRef
        /// Where the next leg leaves from: the same airport, or another one nearby.
        var nextAirport: AirportRef
        var duration: TimeInterval
        var changesAirport: Bool { airport.code != nextAirport.code }
    }

    struct Trip: Identifiable, Equatable {
        /// Every leg, earliest first. Never empty.
        var legs: [Flight]
        /// The name the user gave it, if any.
        var customName: String?

        /// The first leg's id, so a trip keeps its identity while later legs come and go.
        var id: UUID { legs[0].id }
        var start: Date { legs[0].departure.best }
        var end: Date { legs[legs.count - 1].arrival.best }
        /// First departure to last arrival, layovers included.
        var doorToDoor: TimeInterval { max(0, end.timeIntervalSince(start)) }
        var totalKm: Double { legs.reduce(0) { $0 + $1.distanceKm } }
        var isMultiLeg: Bool { legs.count > 1 }
        var route: String { TripOverview.routeTitle(legs) }
        var origin: AirportRef { legs[0].departure.airport }

        /// True when the last leg comes back to where the first one left.
        var isRoundTrip: Bool {
            guard isMultiLeg else { return false }
            let a = legs[0].departure.airport, b = legs[legs.count - 1].arrival.airport
            return a.code == b.code || (!a.city.isEmpty && a.city == b.city)
        }

        /// Where the trip goes: the farthest stop from home on a round trip, the last landing otherwise.
        var destination: AirportRef {
            guard isRoundTrip else { return legs[legs.count - 1].arrival.airport }
            let home = origin.coordinate
            return legs.map(\.arrival.airport).max { GeoMath.distanceKm(home, $0.coordinate) < GeoMath.distanceKm(home, $1.coordinate) }
                ?? legs[0].arrival.airport
        }

        /// The time on the ground between each pair of legs.
        var layovers: [Layover] {
            zip(legs, legs.dropFirst()).map { a, b in
                Layover(airport: a.arrival.airport, nextAirport: b.departure.airport,
                        duration: max(0, b.departure.best.timeIntervalSince(a.arrival.best)))
            }
        }

        /// Cities the trip lands in, in order, without repeats.
        var cities: [String] {
            var seen = Set<String>()
            return legs.map { $0.arrival.airport.city.isEmpty ? $0.arrival.airport.code : $0.arrival.airport.city }
                .filter { seen.insert($0).inserted }
        }

        /// The leg that matters now: the first one that hasn't reached its gate yet, else the last.
        func currentIndex(now: Date) -> Int {
            legs.firstIndex { $0.arrival.best > now } ?? legs.count - 1
        }

        func isPast(now: Date) -> Bool { end <= now }
    }

    /// One line of My Flights: a flight on its own, or a trip with the legs of it that are on show.
    enum Section: Identifiable, Equatable {
        case single(Flight)
        case trip(Trip, visible: [Flight])

        var id: String {
            switch self {
            case .single(let f): return f.id.uuidString
            case .trip(let t, _): return "trip-" + t.id.uuidString
            }
        }
    }

    /// True when `b` can follow `a` in one trip without any override.
    static func linked(_ a: Flight, _ b: Flight, maxGap: TimeInterval = maxGap) -> Bool {
        let gap = b.departure.best.timeIntervalSince(a.arrival.best)
        guard gap <= maxGap, gap >= -overlapTolerance else { return false }
        return a.arrival.airport.code == b.departure.airport.code
            || GeoMath.distanceKm(a.arrival.airport.coordinate, b.departure.airport.coordinate) <= maxGroundKm
    }

    /// Every trip among your own flights (friends' flights are left out), earliest first.
    static func trips(_ flights: [Flight], overrides: TripOverrides = TripOverrides(), maxGap: TimeInterval = maxGap) -> [Trip] {
        let mine = flights.filter { !$0.isFriend }
            .sorted { ($0.departure.best, $0.id.uuidString) < ($1.departure.best, $1.id.uuidString) }
        var groups: [[Flight]] = []
        var groupOf: [UUID: Int] = [:]
        // Groups that may still take a leg, by index, lowest first. Legs come in departure order, so a group whose last
        // leg landed more than `maxGap` before this one leaves can't take any later leg either, and is dropped; a join
        // that adds to it puts it back. A logbook of thousands of flights then checks a few groups a leg, not all.
        var open: [Int] = []
        for leg in mine {
            let key = leg.id.uuidString
            let departs = leg.departure.best
            open.removeAll { i in
                guard let last = groups[i].last else { return true }
                return departs.timeIntervalSince(last.arrival.best) > maxGap
            }
            var target: Int?
            if !overrides.splitBefore.contains(key) {
                if let anchor = overrides.joins[key].flatMap(UUID.init(uuidString:)), let g = groupOf[anchor] {
                    target = g
                } else {
                    var best: (index: Int, sameAirport: Bool, gap: TimeInterval)?
                    for i in open {
                        guard let last = groups[i].last, linked(last, leg, maxGap: maxGap) else { continue }
                        let same = last.arrival.airport.code == leg.departure.airport.code
                        let gap = leg.departure.best.timeIntervalSince(last.arrival.best)
                        if let b = best {
                            if (same && !b.sameAirport) || (same == b.sameAirport && gap < b.gap) { best = (i, same, gap) }
                        } else {
                            best = (i, same, gap)
                        }
                    }
                    target = best?.index
                }
            }
            if let t = target {
                groups[t].append(leg)
                groupOf[leg.id] = t
                if !open.contains(t) {
                    open.append(t)
                    open.sort()
                }
            } else {
                groups.append([leg])
                groupOf[leg.id] = groups.count - 1
                open.append(groups.count - 1)
            }
        }
        return groups.map { legs in
            Trip(legs: legs, customName: legs.lazy.compactMap { overrides.names[$0.id.uuidString] }.first)
        }
        .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
    }

    /// My Flights in order: each flight on its own, except legs of a trip of two or more, which come together under
    /// the trip at the place of its first leg on show. `visible` keeps its order; legs not on show stay out.
    static func sections(visible: [Flight], trips: [Trip]) -> [Section] {
        var tripOf: [UUID: Trip] = [:]
        for t in trips where t.isMultiLeg { for leg in t.legs { tripOf[leg.id] = t } }
        let visibleIDs = Set(visible.map(\.id))
        var done = Set<UUID>()
        var out: [Section] = []
        for f in visible where !done.contains(f.id) {
            if let t = tripOf[f.id] {
                let legs = t.legs.filter { visibleIDs.contains($0.id) }
                legs.forEach { done.insert($0.id) }
                out.append(.trip(t, visible: legs))
            } else {
                done.insert(f.id)
                out.append(.single(f))
            }
        }
        return out
    }

    /// The trip a flight belongs to.
    static func trip(containing id: UUID, in trips: [Trip]) -> Trip? {
        trips.first { $0.legs.contains { $0.id == id } }
    }

    /// The leg of `earlier` that `later`'s first leg can be joined to: its last leg that leaves before `later` does.
    static func joinAnchor(earlier: Trip, later: Trip) -> UUID? {
        earlier.legs.last { $0.departure.best < later.start && $0.id != later.id }?.id
    }
}

/// What the user changed about the automatic trips, kept in its own small file so the flights themselves stay as they
/// are. Keys are flight ids.
struct TripOverrides: Codable, Equatable {
    /// A trip's own name, stored on the leg that was first in it when it was named.
    var names: [String: String] = [:]
    /// Legs that always start a new trip.
    var splitBefore: Set<String> = []
    /// Leg → leg: the first always joins the trip that holds the second, whatever the gap.
    var joins: [String: String] = [:]

    static let maxNameLength = 60

    init() {}

    var isEmpty: Bool { names.isEmpty && splitBefore.isEmpty && joins.isEmpty }

    /// Names a trip; an empty name goes back to the automatic one.
    mutating func rename(_ trip: TripGrouping.Trip, to name: String) {
        for leg in trip.legs { names[leg.id.uuidString] = nil }
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
        if !clean.isEmpty { names[trip.legs[0].id.uuidString] = clean }
    }

    /// Starts a new trip at this leg.
    mutating func split(before leg: UUID) {
        splitBefore.insert(leg.uuidString)
        joins[leg.uuidString] = nil
    }

    /// Puts `leg` in the trip that holds `anchor`.
    mutating func join(_ leg: UUID, to anchor: UUID) {
        guard leg != anchor else { return }
        splitBefore.remove(leg.uuidString)
        joins[leg.uuidString] = anchor.uuidString
    }

    /// Forgets every change made to this trip's legs.
    mutating func reset(_ trip: TripGrouping.Trip) {
        for leg in trip.legs {
            let k = leg.id.uuidString
            names[k] = nil
            splitBefore.remove(k)
            joins[k] = nil
        }
    }

    /// True when the user changed this trip in any way.
    func touches(_ trip: TripGrouping.Trip) -> Bool {
        trip.legs.contains { leg in
            let k = leg.id.uuidString
            return names[k] != nil || splitBefore.contains(k) || joins[k] != nil
        }
    }

    /// Without entries for flights that no longer exist.
    func pruned(keeping ids: Set<UUID>) -> TripOverrides {
        let keep = Set(ids.map(\.uuidString))
        var out = self
        out.names = names.filter { keep.contains($0.key) }
        out.splitBefore = splitBefore.filter { keep.contains($0) }
        out.joins = joins.filter { keep.contains($0.key) && keep.contains($0.value) }
        return out
    }

    private enum CodingKeys: String, CodingKey { case names, splitBefore, joins }

    /// Tolerant: a missing or unreadable part is empty, so one bad entry never loses the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        names = (try? c.decodeIfPresent([String: String].self, forKey: .names)) ?? [:]
        splitBefore = (try? c.decodeIfPresent(Set<String>.self, forKey: .splitBefore)) ?? []
        joins = (try? c.decodeIfPresent([String: String].self, forKey: .joins)) ?? [:]
    }
}
