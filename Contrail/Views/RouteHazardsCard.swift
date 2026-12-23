import SwiftUI

extension RouteHazards.Kind {
    var systemImage: String {
        switch self {
        case .turbulence: return "wind"
        case .icing: return "snowflake"
        case .thunderstorms: return "cloud.bolt.fill"
        case .ash: return "smoke.fill"
        }
    }
}

extension RouteHazards.Severity {
    var color: Color {
        switch self {
        case .light: return Theme.sky
        case .moderate: return Theme.warn
        case .severe: return Theme.bad
        }
    }

    /// Fill of the three-bar mark next to the words, so severity never rests on colour alone.
    var bars: Double {
        switch self {
        case .light: return 0.33
        case .moderate: return 0.66
        case .severe: return 1
        }
    }
}

/// Words for the hazards card. Kept apart from the view so they are easy to test.
enum HazardText {
    static func title(_ kind: RouteHazards.Kind, _ severity: RouteHazards.Severity?) -> String {
        switch (kind, severity ?? .moderate) {
        case (.turbulence, .light): return String(localized: "Light turbulence")
        case (.turbulence, .moderate): return String(localized: "Moderate turbulence")
        case (.turbulence, .severe): return String(localized: "Severe turbulence")
        case (.icing, .light): return String(localized: "Light icing")
        case (.icing, .moderate): return String(localized: "Moderate icing")
        case (.icing, .severe): return String(localized: "Severe icing")
        case (.thunderstorms, _): return String(localized: "Thunderstorms")
        case (.ash, _): return String(localized: "Volcanic ash")
        }
    }

    /// Heights in feet, as the crew announce them, not pilots' flight levels: "Between 30,000 and 39,000 ft",
    /// "Up to 24,000 ft", "At 35,000 ft". Nil when the report gives no heights.
    static func levels(_ r: RouteHazards.Report) -> String? {
        func ft(_ v: Double) -> String { Fmt.number((v / 100).rounded() * 100) }
        switch (r.baseFt, r.topFt) {
        case (let b?, let t?) where abs(b - t) < 100: return String(localized: "At \(ft(b)) ft", comment: "Hazard height, e.g. At 35,000 ft")
        case (let b?, let t?) where b <= 0: return String(localized: "Up to \(ft(t)) ft", comment: "Hazard height from the ground up, e.g. Up to 24,000 ft")
        case (let b?, let t?): return String(localized: "Between \(ft(b)) and \(ft(t)) ft", comment: "Hazard heights, e.g. Between 30,000 and 39,000 ft")
        case (nil, let t?): return String(localized: "Up to \(ft(t)) ft", comment: "Hazard height from the ground up, e.g. Up to 24,000 ft")
        case (let b?, nil): return String(localized: "Above \(ft(b)) ft", comment: "Hazard height, e.g. Above 30,000 ft")
        default: return nil
        }
    }

    /// Where a report comes from, in words: a warning or a forecast issued for pilots, or a report from a crew.
    static func sourceName(_ s: RouteHazards.Source) -> String {
        switch s {
        case .sigmet: return String(localized: "Pilot warning", comment: "An official weather warning issued for pilots (a SIGMET)")
        case .gairmet: return String(localized: "Pilot forecast", comment: "A US weather forecast issued for pilots (a G-AIRMET)")
        case .pirep: return String(localized: "Pilot report")
        }
    }

    /// Where the route meets it: before takeoff counted from takeoff, in the air counted from now.
    static func timing(_ f: RouteHazards.Finding, takeoff: Date, now: Date, airborne: Bool) -> String {
        let at = takeoff.addingTimeInterval(Double(f.startMinutes) * 60)
        let lead: String
        if airborne {
            let ahead = at.timeIntervalSince(now)
            lead = ahead < 5 * 60 ? String(localized: "On your route now", comment: "Hazard timing: the plane is at it already")
                : String(localized: "In about \(Fmt.duration(ahead))", comment: "Hazard timing, e.g. In about 1h 10m")
        } else {
            lead = f.startMinutes < 5 ? String(localized: "Soon after takeoff")
                : String(localized: "About \(Fmt.duration(Double(f.startMinutes) * 60)) after takeoff", comment: "Hazard timing, e.g. About 1h 10m after takeoff")
        }
        guard f.durationMinutes >= 10 else { return lead }
        return String(localized: "\(lead), for about \(Fmt.duration(Double(f.durationMinutes) * 60))", comment: "Hazard timing and how long, e.g. About 1h 10m after takeoff, for about 20m")
    }

    /// "Near Denver · Pilot warning · Between 30,000 and 39,000 ft" or
    /// "Near Denver · Pilot report, Boeing 737-800, 38m ago · At 35,000 ft".
    static func detail(_ f: RouteHazards.Finding, place: String?, now: Date) -> String {
        let r = f.report
        var parts: [String] = []
        if let place { parts.append(String(localized: "Near \(place)")) }
        switch r.source {
        case .sigmet, .gairmet: parts.append(sourceName(r.source))
        case .pirep:
            var s = f.count > 1 ? String(localized: "\(f.count) pilot reports") : String(localized: "Pilot report")
            // The plane's model in words ("Boeing 737-800"), not its type code ("B738"); unknown codes are left out.
            if let name = AircraftTypeNames.name(for: r.aircraftType) { s += ", \(name)" }
            if let o = r.observed { s += ", " + Fmt.ago(o, now: now) }
            parts.append(s)
        }
        if let l = levels(r) { parts.append(l) }
        return parts.joined(separator: " · ")
    }

    /// "Checked pilot warnings worldwide, US pilot forecasts and recent pilot reports."
    static func checked(_ c: RouteHazards.Coverage) -> String {
        var parts = [String(localized: "pilot warnings worldwide")]
        if c.gairmet { parts.append(String(localized: "US pilot forecasts")) }
        if c.pireps { parts.append(String(localized: "recent pilot reports")) }
        return String(localized: "Checked \(ListFormatter.localizedString(byJoining: parts)).", comment: "Which hazard feeds were checked")
    }
}

/// Flight detail: SIGMETs, G-AIRMETs and pilot reports of turbulence, icing, storms and ash along the planned route,
/// in plain words. Labelled as forecasts and reports, never as a promise of a smooth flight.
struct RouteHazardsCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    var now: Date
    @State private var result: HazardFeed.Result?
    @State private var checkedAt: Date?
    @State private var loading = false

    /// `-contrail.shot.hazards YES`: made-up hazards instead of the live feeds, for screenshots.
    private var usesDemo: Bool { ScreenshotScenario.isActive && UserDefaults.standard.bool(forKey: "contrail.shot.hazards") }

    var body: some View {
        let f = flight
        let takeoff = FlightClock.takeoff(f)
        let tooEarly = takeoff.timeIntervalSince(now) > RouteHazards.lookahead
        let findings = result.map { RouteHazards.findings($0.reports, for: f, now: now) } ?? []
        let worst = RouteHazards.worst(findings)
        DetailCard(title: String(localized: "Turbulence and hazards"), systemImage: "wind",
                   accent: worst.flatMap { $0 >= .moderate ? $0.color : nil }) {
            if !model.settings.useWeather && !usesDemo {
                Text("Weather data is off in Settings.").font(.footnote).foregroundStyle(Theme.muted)
            } else if tooEarly {
                Text("Hazard forecasts only reach a few hours ahead. This card fills in from about 12 hours before takeoff.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            } else if let r = result {
                loaded(r, findings: findings, takeoff: takeoff, airborne: FlightClock.phase(f, at: now).hasDeparted)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Checking forecasts and pilot reports along your route…").font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            Text("From the Aviation Weather Center (aviationweather.gov). Forecasts change, and many bumps are never reported, so your crew always has the latest.")
                .font(.caption2).foregroundStyle(Theme.muted)
        }
        .task(id: "\(f.id)-\(tooEarly)") {
            guard !tooEarly else { return }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: UInt64(HazardFeed.ttl * 1_000_000_000))
            }
        }
    }

    @ViewBuilder
    private func loaded(_ r: HazardFeed.Result, findings: [RouteHazards.Finding], takeoff: Date, airborne: Bool) -> some View {
        if r.failed.contains(.sigmet) && findings.isEmpty {
            Label("Couldn't reach the Aviation Weather Center. It will try again in a while.", systemImage: "exclamationmark.icloud")
                .font(.footnote).foregroundStyle(Theme.muted)
        } else if findings.isEmpty {
            Label("Nothing reported on your route right now", systemImage: "info.circle")
                .font(.subheadline.weight(.semibold))
            Text("No forecast hazard areas or recent pilot reports cross your planned route. That isn't a promise of a smooth ride.")
                .font(.footnote).foregroundStyle(Theme.muted)
        } else {
            ForEach(findings.prefix(5)) { finding in
                HazardRow(finding: finding,
                          timing: HazardText.timing(finding, takeoff: takeoff, now: now, airborne: airborne),
                          detail: HazardText.detail(finding, place: HazardFeed.nearestPlace(finding.coord), now: now))
            }
            if findings.count > 5 {
                Text("and \(findings.count - 5) more").font(.caption).foregroundStyle(Theme.muted)
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(HazardText.checked(r.coverage))
            if !r.coverage.pireps {
                Text("Pilot reports come mainly from the US and the North Atlantic, so this route has none to check.")
            }
            if r.failed.contains(.pirep) { Text("Pilot reports couldn't be loaded this time.") }
            if r.failed.contains(.gairmet) { Text("US pilot forecasts couldn't be loaded this time.") }
            if let at = checkedAt { Text("Checked \(Fmt.time(at, tz: .current))") }
        }
        .font(.caption).foregroundStyle(Theme.muted)
    }

    private func load() async {
        if usesDemo {
            let at = Date.now
            result = HazardFeed.Result(reports: RouteHazards.demoReports(for: flight, now: at), failed: [],
                                       coverage: RouteHazards.Coverage(gairmet: true, pireps: true))
            checkedAt = at
            return
        }
        guard model.settings.useWeather, !loading else { return }
        loading = true
        let r = await HazardFeed.load(for: flight)
        loading = false
        result = r
        checkedAt = .now
    }
}

/// One hazard: what and how strong (in words and a three-bar mark), when the route meets it, and where it comes from.
struct HazardRow: View {
    var finding: RouteHazards.Finding
    var timing: String
    var detail: String

    var body: some View {
        let r = finding.report
        let sev = r.severity ?? .moderate
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: r.kind.systemImage)
                .foregroundStyle(sev.color)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(HazardText.title(r.kind, r.severity)).font(.subheadline.weight(.semibold))
                    Image(systemName: "cellularbars", variableValue: sev.bars)
                        .font(.caption)
                        .foregroundStyle(sev.color)
                        .accessibilityHidden(true)
                }
                Text(timing).font(.footnote.monospacedDigit())
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
