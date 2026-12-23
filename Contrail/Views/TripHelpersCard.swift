import SwiftUI

/// One place for the hand-offs around a flight: the weather when you land, a ride, sending the flight to a chat,
/// and check-in. Every button opens another app or site only when you tap it.
struct TripHelpersCard: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    var flight: Flight
    var phase: FlightPhase
    var now: Date
    @State private var weather: ArrivalWeather.Forecast?

    var body: some View {
        let f = flight
        let departed = phase.hasDeparted
        DetailCard(title: String(localized: "Trip helpers"), systemImage: "square.grid.2x2") {
            if let w = weather {
                Label {
                    Text(Self.weatherLine(w, city: f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city))
                } icon: { Image(systemName: w.symbol) }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
                OpenMeteoCredit()
            }

            let rides = TripLinks.rides(for: f, departed: departed)
            if !rides.isEmpty {
                Text(departed ? String(localized: "Ride from \(f.arrival.airport.code)") : String(localized: "Ride to \(f.departure.airport.code)"))
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                HStack {
                    ForEach(rides, id: \.service) { r in
                        Button { openURL(r.url) } label: { Label(r.service.name, systemImage: "car.fill") }
                            .modifier(HelperButton())
                    }
                }
            }

            if !f.isFriend {
                let link = model.shareURL(for: f, from: model.settings.displayName)
                let text = f.shareText(now: now) + "\n\n" + String(localized: "Track it in Contrail: ") + link.absoluteString
                Text("Send your flight").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                HStack {
                    if let u = TripLinks.whatsApp(text: text) {
                        Button { openURL(u) } label: { Label("WhatsApp", systemImage: "bubble.left.fill") }.modifier(HelperButton())
                    }
                    if let u = TripLinks.telegram(text: f.shareText(now: now), link: link) {
                        Button { openURL(u) } label: { Label("Telegram", systemImage: "paperplane.fill") }.modifier(HelperButton())
                    }
                }

                if !departed {
                    if TripLinks.checkInOpen(for: f, now: now), let u = TripLinks.checkIn(for: f) {
                        Button { openURL(u) } label: { Label("Find \(f.airlineName.isEmpty ? f.airlineIATA : f.airlineName) check-in", systemImage: "checkmark.seal") }
                            .modifier(HelperButton())
                    }
                    if TripLinks.digiYatraApplies(to: f) {
                        Button { openURL(TripLinks.digiYatraAppStore) } label: { Label("DigiYatra for faster entry", systemImage: "faceid") }
                            .modifier(HelperButton())
                    }
                }
            }
        }
        .task(id: f.id.uuidString + "\(Int(f.arrival.best.timeIntervalSince1970 / 1800))") {
            weather = await ArrivalWeather.fetch(for: f.arrival.airport, at: f.arrival.best)
        }
    }

    static func weatherLine(_ w: ArrivalWeather.Forecast, city: String) -> String {
        let temp = Measurement(value: w.tempC, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
        if let p = w.precipitationChance, p >= 30 {
            return String(localized: "\(w.summary) and \(temp) in \(city) when you land, \(p)% chance of rain")
        }
        return String(localized: "\(w.summary) and \(temp) in \(city) when you land")
    }
}

/// Every helper the same: an icon and its name in one bordered capsule of one size.
private struct HelperButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
    }
}