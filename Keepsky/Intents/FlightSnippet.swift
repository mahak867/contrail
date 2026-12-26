import SwiftUI

// The card Siri and Shortcuts show under a spoken answer: the flight, its status and the facts the question was
// about (the gate for "What's my gate", the landing time for "When does my flight land"). `FlightSnippet` is pure and
// tested in IntentAndWidgetTimelineTests; `FlightSnippetView` only draws it.

struct FlightSnippet: Equatable {
    /// What the question was about, which decides the facts shown and which one is highlighted.
    enum Focus: Equatable { case status, gate, landing, delay }
    enum Tone: Equatable { case ok, warn, bad, live }

    struct Fact: Equatable, Identifiable {
        var id: String { label }
        var label: String
        var value: String
        /// The answer to the question, drawn larger.
        var highlight = false
    }

    var number: String
    var from: String
    var to: String
    var fromCity: String
    var toCity: String
    var status: String
    var tone: Tone
    /// How far along the flight is, while in the air.
    var progress: Double?
    /// At most three.
    var facts: [Fact]

    static func make(_ f: Flight, now: Date, focus: Focus) -> FlightSnippet {
        let ph = FlightClock.phase(f, at: now)
        let dTZ = f.departure.airport.timeZone, aTZ = (f.divertedTo ?? f.arrival.airport).timeZone
        let dep = Fmt.time(f.departure.best, tz: dTZ)
        let arr = Fmt.time(f.arrival.best, tz: aTZ)
        let landing = Fmt.time(FlightLanding.landedAt(f, now: now) ?? FlightClock.landing(f), tz: aTZ)
        let delay = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
        let tone: Tone = ph == .cancelled || ph == .diverted ? .bad : delay >= 15 ? .warn : ph == .enRoute || ph == .taxiOut ? .live : .ok

        func gate(_ e: FlightEndpoint) -> String { e.gate ?? "\u{2014}" }
        let depGate = Fact(label: String(localized: "Gate"), value: gate(f.departure))
        let terminal = f.departure.terminal.map { Fact(label: String(localized: "Terminal"), value: $0) }
        let departs = Fact(label: ph.hasDeparted ? String(localized: "Departed") : String(localized: "Departs"), value: dep)
        let arrives = Fact(label: String(localized: "Arrives"), value: arr)
        let lands = Fact(label: FlightLanding.landedAt(f, now: now) != nil ? String(localized: "Landed") : String(localized: "Lands"), value: landing)

        var facts: [Fact]
        switch focus {
        case .gate:
            if ph.hasDeparted {
                facts = [Fact(label: String(localized: "Arrival gate"), value: gate(f.arrival), highlight: true), lands]
                if let t = f.arrival.terminal { facts.insert(Fact(label: String(localized: "Terminal"), value: t), at: 0) }
            } else {
                facts = [terminal, Fact(label: depGate.label, value: depGate.value, highlight: true), departs].compactMap { $0 }
            }
        case .landing:
            var l = lands
            l.highlight = true
            facts = [l, Fact(label: String(localized: "Arrival gate"), value: gate(f.arrival))]
            if let b = f.arrival.baggageBelt { facts.append(Fact(label: String(localized: "Belt"), value: b)) }
            else if !ph.hasDeparted { facts.insert(departs, at: 0) }
        case .delay:
            let late = Fact(label: String(localized: "Delay"), value: ph == .cancelled ? String(localized: "Cancelled") : Fmt.delay(delay), highlight: true)
            facts = [late, departs, arrives]
        case .status:
            facts = ph.hasDeparted ? [lands, Fact(label: String(localized: "Arrival gate"), value: gate(f.arrival))]
                                   : [departs, depGate, arrives]
        }
        let progress: Double? = ph == .enRoute ? min(1, max(0, FlightClock.airProgress(f, at: now))) : nil
        return FlightSnippet(number: f.number, from: f.departure.airport.code, to: (f.divertedTo ?? f.arrival.airport).code,
                             fromCity: FlightSpeech.place(f.departure.airport), toCity: FlightSpeech.place(f.divertedTo ?? f.arrival.airport),
                             status: f.statusLine(now: now), tone: tone, progress: progress, facts: Array(facts.prefix(3)))
    }
}

/// Draws a `FlightSnippet` in Siri, Shortcuts and Spotlight. Nil draws a short "nothing to show" line, because an
/// intent always returns the same kind of view.
struct FlightSnippetView: View {
    var snippet: FlightSnippet?

    private func colour(_ t: FlightSnippet.Tone) -> Color {
        switch t {
        case .ok: return Theme.ok
        case .warn: return Theme.warn
        case .bad: return Theme.bad
        case .live: return Theme.sky
        }
    }

    var body: some View {
        if let s = snippet {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(s.number).font(.system(.title3, design: .rounded).weight(.heavy))
                    Spacer(minLength: 8)
                    Text(s.status)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(colour(s.tone))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.from).font(.system(.title2, design: .rounded).weight(.bold))
                        Text(s.fromCity).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    route(s)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(s.to).font(.system(.title2, design: .rounded).weight(.bold))
                        Text(s.toCity).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    ForEach(s.facts) { fact in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(fact.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(fact.value)
                                .font(.system(fact.highlight ? .title2 : .headline, design: .rounded).weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(fact.highlight ? colour(s.tone) : .primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(14)
        } else {
            Label("No flights to show", systemImage: "airplane")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(14)
        }
    }

    /// A line between the airports with the plane at the flight's progress (or in the middle before departure).
    private func route(_ s: FlightSnippet) -> some View {
        GeometryReader { g in
            let p = s.progress ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25)).frame(height: 3)
                Capsule().fill(Theme.route).frame(width: max(0, g.size.width * p), height: 3)
                Image(systemName: "airplane")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Theme.route)
                    .offset(x: max(0, min(g.size.width - 14, g.size.width * (s.progress ?? 0.5) - 7)))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }
}
