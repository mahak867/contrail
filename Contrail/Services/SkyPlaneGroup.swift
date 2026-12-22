import Foundation

// The kinds of plane in "What's that plane?" (airliners, business jets, private and light planes, helicopters,
// military), for the filter chips over the chart, map and list and the shield on military planes. Read from what
// adsb.fi sends: its database flags (bit 1 is military), the emitter category the transponder broadcasts (A1 to A7,
// B1 to B7, C1 to C7), the ICAO type designator and the callsign. The order of the tests and the callsign rules
// (an airline designator and a number for airline traffic, a registration for private planes, fractional jet
// operators that file like airlines) follow OSIRIS's classifyFlight (https://github.com/simplifaisoul/osiris, MIT
// licence, see THIRD_PARTY_NOTICES.md); the type lists are Contrail's own. Pure, for tests.

/// What kind of plane it is, in the order the filter chips show them.
enum SkyPlaneGroup: Int, CaseIterable, Hashable {
    case airliner
    case business
    case privateLight
    case helicopter
    case military
    /// Anything that fits none of the others: drones, space vehicles, planes that send nothing to go by.
    case other

    // MARK: Type lists

    /// Military types often seen overhead: transports, tankers, patrol and fighter jets, military helicopters.
    private static let militaryTypes: Set<String> = [
        "C17", "C5", "C5M", "C130", "C30J", "C2", "C27J", "C295", "A400", "KC10", "KC46", "K35R", "K35E", "KC35",
        "E3CF", "E3TF", "E6", "E8", "P3", "P8", "RC35", "B52", "B1", "B2", "F15", "F16", "F18", "F18S", "F22", "F35",
        "A10", "T38", "U2", "MQ9", "RQ4", "V22", "H47", "H60", "H64", "UH60", "CH47", "AH64", "EUFI", "RFAL",
        "TOR", "HAWK",
    ]

    /// Callsign starts used by military transport and tanker flights, each followed by a number.
    private static let militaryCallsigns = ["RCH", "REACH", "EVAC", "KING", "DUKE", "JAKE", "CONVOY"]

    /// Helicopter types. The type tables draw them as light aircraft, so they are picked out here.
    private static let helicopterTypes: Set<String> = [
        "R22", "R44", "R66", "B06", "B06T", "B105", "B212", "B222", "B230", "B407", "B412", "B427", "B429", "B430",
        "B505", "B525", "EC20", "EC25", "EC30", "EC35", "EC45", "EC55", "EC75", "H125", "H130", "H135", "H145",
        "H155", "H160", "H175", "H215", "H225", "AS32", "AS35", "AS50", "AS55", "AS65", "A109", "A119", "A139",
        "A169", "A189", "S61", "S76", "S92", "MD52", "MD60", "EXPL", "GAZL", "ALO3",
    ]

    /// Business jet types, exact.
    private static let businessTypes: Set<String> = [
        "GLEX", "GL5T", "GL7T", "GL8T", "G150", "G200", "G280", "GA5C", "GA6C", "GA7C", "GA8C", "F2TH", "F900", "PC24",
        "HDJT", "BE40", "PRM1", "H25B", "H25C", "E50P", "E55P", "E545", "E550", "E35L", "ASTR", "GALX", "SF50", "EA50",
    ]

    /// Business jet type starts: Gulfstream, Challenger, Learjet, Falcon and the Citation family.
    private static let businessPrefixes = [
        "GLF", "CL30", "CL35", "CL60", "LJ", "FA", "C25", "C50", "C51", "C52", "C55", "C56", "C65", "C68", "C70", "C75",
    ]

    /// Fractional and charter jet operators. They file under a three-letter designator like an airline does.
    private static let businessOperators: Set<String> = ["EJA", "EJM", "NJE", "LXJ", "VJT", "XOJ", "JTL", "FJO"]

    // MARK: Classifier

    /// The group for a plane. Military first (it may also be a helicopter or an airliner type), then helicopters,
    /// business jets, the type's size, the emitter category and last the callsign.
    static func of(_ p: SkyPlane) -> SkyPlaneGroup {
        of(typeCode: p.typeCode, emitterCategory: p.emitterCategory, dbFlags: p.dbFlags, callsign: p.callsign)
    }

    static func of(typeCode: String?, emitterCategory: String?, dbFlags: Int?, callsign: String?) -> SkyPlaneGroup {
        let type = clean(typeCode)
        let category = clean(emitterCategory)
        let call = clean(callsign)
        let flags: Int = dbFlags ?? 0

        if flags & 1 != 0 { return .military }
        if let t = type, militaryTypes.contains(t) { return .military }
        if let c = call, isMilitaryCallsign(c) { return .military }

        if category == "A7" { return .helicopter }
        if let t = type, helicopterTypes.contains(t) { return .helicopter }

        if let t = type, isBusinessType(t) { return .business }
        if let c = call, let op = airlineDesignator(c), businessOperators.contains(op) { return .business }

        if let t = type, let size = SkyAircraftCategory.known(typeCode: t) {
            return size == .light ? .privateLight : .airliner
        }

        if let c = category, let g = group(emitterCategory: c, callsign: call) { return g }

        if let c = call {
            if airlineDesignator(c) != nil { return .airliner }
            if looksLikeRegistration(c) { return .privateLight }
        }
        return .other
    }

    /// What the emitter category alone says, with the callsign to tell small airliners from private planes.
    private static func group(emitterCategory c: String, callsign: String?) -> SkyPlaneGroup? {
        switch c {
        // Large, large with a strong wake (the 757) and heavy: airliners and big freighters.
        case "A3", "A4", "A5": return .airliner
        // Under 15,500 lb; gliders, balloons, ultralights and parachutists' planes.
        case "A1", "B1", "B2", "B3", "B4": return .privateLight
        // 15,500 to 75,000 lb: regional airliners when they fly under an airline designator, else private.
        case "A2":
            if let call = callsign, airlineDesignator(call) != nil { return .airliner }
            return .privateLight
        default: return nil
        }
    }

    /// The three letters before the flight number when the callsign reads like an airline's ("UAL1544" → "UAL").
    static func airlineDesignator(_ callsign: String) -> String? {
        let chars = Array(callsign)
        guard chars.count >= 4, chars.count <= 8 else { return nil }
        let letters = chars.prefix(3)
        guard letters.allSatisfy({ $0.isASCII && $0.isLetter }), let fourth = chars.dropFirst(3).first,
              fourth.isASCII, fourth.isNumber else { return nil }
        return String(letters)
    }

    /// A callsign that is a registration with the dash taken out, as private planes send: N172SF, GABCD, DEMKG.
    static func looksLikeRegistration(_ callsign: String) -> Bool {
        guard (3...8).contains(callsign.count),
              callsign.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        return airlineDesignator(callsign) == nil
    }

    private static func isMilitaryCallsign(_ callsign: String) -> Bool {
        for start in militaryCallsigns where callsign.hasPrefix(start) {
            let rest = callsign.dropFirst(start.count)
            if let first = rest.first, first.isASCII, first.isNumber { return true }
        }
        return false
    }

    private static func isBusinessType(_ t: String) -> Bool {
        businessTypes.contains(t) || businessPrefixes.contains(where: { t.hasPrefix($0) })
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespaces).uppercased(), !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Filter

/// The filter chips: which groups are on screen and how many of each, and the planes a chip leaves showing.
enum SkyPlaneFilter {
    /// How many planes of each group, for the groups present.
    static func counts(_ planes: [SkyPlane]) -> [SkyPlaneGroup: Int] {
        var out: [SkyPlaneGroup: Int] = [:]
        for p in planes {
            let g = SkyPlaneGroup.of(p)
            out[g] = (out[g] ?? 0) + 1
        }
        return out
    }

    /// The groups that get a chip after "All", in order: those present, leaving out "other". None at all when fewer
    /// than two kinds are present, since one chip beside "All" would show the same planes.
    static func chips(_ counts: [SkyPlaneGroup: Int]) -> [SkyPlaneGroup] {
        let present = SkyPlaneGroup.allCases.filter { (counts[$0] ?? 0) > 0 }
        guard present.count >= 2 else { return [] }
        return present.filter { $0 != .other }
    }

    /// The group actually filtered by: the one picked while any of its planes are about, else none (all planes), so
    /// the chart never goes empty when the last plane of a kind flies off. The pick is kept, so the filter comes back
    /// on its own when another such plane appears.
    static func effective(_ picked: SkyPlaneGroup?, counts: [SkyPlaneGroup: Int]) -> SkyPlaneGroup? {
        guard let g = picked, chips(counts).contains(g) else { return nil }
        return g
    }

    /// The sightings a group leaves showing; all of them for none.
    static func apply(_ sightings: [SkySighting], group: SkyPlaneGroup?) -> [SkySighting] {
        guard let g = group else { return sightings }
        return sightings.filter { SkyPlaneGroup.of($0.plane) == g }
    }
}
