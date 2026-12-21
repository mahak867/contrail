import SwiftUI

/// "Your flight changed": the schedule the source lists now against the one first saved, with what the passenger
/// rules may offer. Shown at the top of the details until the flight leaves.
struct ScheduleChangeCard: View {
    var flight: Flight
    var change: ScheduleChange

    var body: some View {
        let f = flight
        let c = change
        let depTZ = f.departure.airport.timeZone, arrTZ = f.arrival.airport.timeZone
        let rights = ScheduleWatch.rights(c, flight: f)
        DetailCard(title: String(localized: "Your flight changed"), systemImage: "calendar.badge.exclamationmark",
                   accent: c.isReal ? Theme.warn : nil) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ScheduleWatch.headline(c, tz: depTZ))
                    .font(.title3.bold())
                    .foregroundStyle(c.isReal ? Theme.warn : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Noticed \(c.noticeDays) days before departure")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
            .accessibilityElement(children: .combine)

            VStack(spacing: 10) {
                if c.departureMinutes != 0 || c.cancelled {
                    ScheduleChangeRow(title: String(localized: "Departs"), was: Self.dayTime(c.booked.departure, depTZ),
                                      now: c.cancelled ? String(localized: "Cancelled") : Self.dayTime(c.latest.departure, depTZ))
                }
                if c.arrivalMinutes != 0, !c.cancelled {
                    ScheduleChangeRow(title: String(localized: "Arrives"), was: Self.dayTime(c.booked.arrival, arrTZ),
                                      now: Self.dayTime(c.latest.arrival, arrTZ))
                }
                if c.renumbered {
                    ScheduleChangeRow(title: String(localized: "Flight"), was: c.booked.number, now: c.latest.number)
                }
                if c.rerouted {
                    ScheduleChangeRow(title: String(localized: "Route"), was: "\(c.booked.from) → \(c.booked.to)",
                                      now: "\(c.latest.from) → \(c.latest.to)")
                }
                if c.aircraftChanged, let was = c.booked.aircraftType, let now = c.latest.aircraftType {
                    ScheduleChangeRow(title: String(localized: "Aircraft"), was: was, now: now)
                }
            }

            ForEach(rights, id: \.regime) { r in
                Divider().overlay(Theme.hairline)
                VStack(alignment: .leading, spacing: 6) {
                    Text(r.regime.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                    ForEach(r.items, id: \.self) { item in
                        Label(item, systemImage: "circle.fill").font(.footnote).labelStyle(BulletLabel())
                    }
                }
                .accessibilityElement(children: .combine)
            }

            Text("Compared with the schedule first saved for this flight. The airline may have told you sooner than Contrail noticed. This is a guide to the published rules, not legal advice.")
                .font(.caption2)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Tue 9 Jan 9:40 AM EST".
    static func dayTime(_ d: Date, _ tz: TimeZone) -> String {
        "\(Fmt.day(d, tz: tz)) \(Fmt.timeWithZone(d, tz: tz))"
    }
}

/// One before-and-after line: the booked value struck through above the new one.
struct ScheduleChangeRow: View {
    var title: String
    var was: String
    var now: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.subheadline).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(was)
                    .font(.footnote.monospacedDigit())
                    .strikethrough()
                    .foregroundStyle(Theme.muted)
                Text(now)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
            }
            .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(title): was \(was), now \(now)", comment: "Schedule change row: field, old value, new value"))
    }
}

/// Holding, go-arounds and slow stretches near the arrival, read from the ADS-B track, inside the arrival forecast.
struct ArrivalPatternsNote: View {
    var flight: Flight
    var now: Date
    @ObservedObject private var trackStore = TrackStore.shared

    /// `-contrail.shot.holding YES`: a made-up approach with a hold and a go-around, for screenshots.
    private var usesDemo: Bool { ScreenshotScenario.isActive && UserDefaults.standard.bool(forKey: "contrail.shot.holding") }

    var body: some View {
        let f = flight
        let dest = f.divertedTo ?? f.arrival.airport
        let track = usesDemo ? TrackPatterns.demoTrack(arrival: dest.coordinate, now: now) : trackStore.track(f.id)
        let s = TrackPatterns.summary(track, flight: f, now: now)
        if !s.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Divider().overlay(Theme.hairline)
                ForEach(Array(s.patterns.enumerated()), id: \.offset) { i, p in
                    let ongoing = s.ongoing && i == s.patterns.count - 1 && p.kind != .goAround
                    Label {
                        Text(TrackPatterns.sentence(p, code: dest.code, tz: dest.timeZone, ongoing: ongoing))
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: TrackPatterns.symbol(p.kind)).foregroundStyle(Theme.warn)
                    }
                }
                if f.arrival.actual == nil, f.arrival.runway == nil,
                   let adjusted = TrackPatterns.adjustedLanding(scheduleLanding: FlightClock.landing(f),
                                                                scheduleObservedAt: f.stamp(.arrTime)?.observedAt, summary: s) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Landing with this added").font(.subheadline)
                        Spacer(minLength: 8)
                        Text(Fmt.timeWithZone(adjusted, tz: dest.timeZone))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                    Text("About \(s.addedMinutes) min later than the airline's time, which was last confirmed before this began.")
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                }
                Text("Seen in the ADS-B track: circling of 360° or more near the arrival, a climb away from a low approach, or a long stretch well below cruise speed.")
                    .font(.caption2)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
