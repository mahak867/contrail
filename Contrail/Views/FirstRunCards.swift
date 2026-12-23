import SwiftUI

/// Says that the demo trip is on screen, and takes it away in one tap. Shown on My Flights and Passport.
struct SampleTripBanner: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                DemoBadge()
                Text("Sample trip. These flights are made up so you can look around.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button {
                withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { model.removeSampleTrip() }
            } label: { Text("Remove") }
                .buttonStyle(.bordered).tint(Theme.route)
                .frame(minHeight: 44)
                .accessibilityLabel("Remove sample trip")
                .accessibilityIdentifier("sampleTrip.remove")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sampleTrip.banner")
    }
}

/// The one-time ask for notification permission, shown on My Flights once there is a real flight to be alerted about
/// (FirstRun.offersAlerts). The system prompt appears only after "Turn on alerts".
struct AlertsAskCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    var answered: (FirstRun.AlertStatus) -> Void
    @State private var asking = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Get alerts for \(flight.number)?").font(.headline)
            } icon: {
                Image(systemName: "bell.badge").foregroundStyle(Theme.route)
            }
            .accessibilityAddTraits(.isHeader)
            Text("Contrail checks your flights in the background and tells you when the gate, time or aircraft changes, when boarding starts and when you land.")
                .font(.footnote).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Button {
                    Task { await turnOn() }
                } label: { Text("Turn on alerts") }
                    .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                    .disabled(asking)
                Button("Not now") {
                    model.settings.alertsAskDone = true
                    answered(.notDetermined)
                }
                .buttonStyle(.bordered).tint(Theme.route)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func turnOn() async {
        asking = true
        let ok = await Notifier.requestAuthorization()
        model.settings.alertsAskDone = true
        asking = false
        answered(ok ? .allowed : .denied)
    }
}
