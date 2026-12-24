import SwiftUI
import UserNotifications
import UIKit

// The two long pages Settings' first page leads to: every alert switch, and where flight data comes from (keys,
// live positions, plane lookups and airport notices). The first page keeps only a summary row for each, so someone new
// sees alerts and trip planning first instead of API keys.

// MARK: - Alerts

struct AlertsSettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationsDenied = false
    @State private var testSent = false
    @ObservedObject private var plans = PlanStore.shared
    @State private var paywall = false

    /// Early warnings are part of Premium and not of this plan. Never while plans are off.
    private var earlyLocked: Bool { plans.isLocked(.earlyWarnings) }

    var body: some View {
        Form {
            if notificationsDenied {
                Section {
                    Label("Notifications are off", systemImage: "bell.slash.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.warn)
                    Text("Contrail can't warn you about delays, gate changes or when to leave until you allow notifications.")
                        .font(.footnote)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: { Label("Open Settings", systemImage: "gearshape") }
                    .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                }
                .accessibilityElement(children: .contain)
            }

            changesSection
            scheduleSection
            journeySection
            friendsSection

            Section {
                Button {
                    Task { await sendTestAlert() }
                } label: { Label("Send test alert", systemImage: "bell.badge") }
                .sensoryFeedback(.success, trigger: testSent)
                if testSent && !notificationsDenied {
                    Text("Sent. It should appear in a moment.").font(.footnote).foregroundStyle(Theme.muted)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            } footer: { Text("Posts a notification right now so you can check that sound, banners and Focus filters let Contrail through.") }

            Section {
                Toggle("Crew mode", isOn: $model.settings.crewMode)
            } footer: { Text("For pilots and cabin crew: turns off check-in and baggage alerts.") }
        }
        .readableList(background: Color(.systemGroupedBackground))
        .accessibilityIdentifier("settings.alertsPage")
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .premiumPaywall($paywall)
        .task { await refreshAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshAuthorization() } }
        }
    }

    private var changesSection: some View {
        Section {
            Toggle(earlyLocked ? String(localized: "Delays") : String(localized: "Delays and delay forecasts"), isOn: $model.settings.alertDelays)
            Toggle("Gate and terminal changes", isOn: $model.settings.alertGates)
            if earlyLocked {
                PremiumLockedRow(title: String(localized: "Where's my plane (late inbound)")) { paywall = true }
                    .accessibilityIdentifier("settings.alerts.inboundLocked")
            } else {
                Toggle("Where's my plane (late inbound)", isOn: $model.settings.alertInbound)
            }
            Toggle("Aircraft swaps", isOn: $model.settings.alertAircraftSwap)
            Toggle("Connection risk", isOn: $model.settings.alertConnections)
        } header: { Text("Alerts: changes to your flight").accessibilityAddTraits(.isHeader) } footer: {
            Text(earlyLocked
                 ? String(localized: "Delays: tells you when the airline announces one. Gates: a new gate or terminal. Aircraft swaps: a different plane is assigned. Connection risk: a delay puts a tight connection in danger. Premium warns you earlier: when a delay looks likely, and when the plane that will operate your flight is running behind.")
                 : String(localized: "Delays: tells you when your flight slips, and early when one looks likely. Gates: a new gate or terminal. Late inbound: the plane that will operate your flight is running behind. Aircraft swaps: a different plane is assigned. Connection risk: a delay puts a tight connection in danger."))
        }
    }

    private var scheduleSection: some View {
        Section {
            Toggle("Schedule changes", isOn: $model.settings.alertScheduleChanges)
            if earlyLocked {
                PremiumLockedRow(title: String(localized: "Holding and go-arounds")) { paywall = true }
                    .accessibilityIdentifier("settings.alerts.patternsLocked")
            } else {
                Toggle("Holding and go-arounds", isOn: $model.settings.alertArrivalPatterns)
            }
        } header: { Text("Alerts: schedule and arrival").accessibilityAddTraits(.isHeader) } footer: {
            Text(earlyLocked
                 ? String(localized: "Schedule changes: the airline moves your flight's time, number or airports, checked up to 120 days ahead with your own data key. Holding and go-arounds are part of Premium: the flight's ADS-B track shows it circling, climbing away from a low approach or flying well below cruise speed near the arrival.")
                 : String(localized: "Schedule changes: the airline moves your flight's time, number or airports, checked up to 120 days ahead with your own data key. Holding and go-arounds: the flight's ADS-B track shows it circling, climbing away from a low approach or flying well below cruise speed near the arrival."))
        }
    }

    private var journeySection: some View {
        Section {
            Toggle("Morning-of summary", isOn: $model.settings.alertMorningBrief)
            Toggle("When to leave", isOn: $model.settings.alertWhenToLeave)
            Toggle("Check-in opens", isOn: $model.settings.alertCheckIn)
            Toggle("Boarding", isOn: $model.settings.alertBoarding)
            Toggle("Gate departure, takeoff, landing, arrival", isOn: $model.settings.alertTakeoffLanding)
            Toggle("Baggage belt", isOn: $model.settings.alertBaggage)
        } header: { Text("Alerts: your journey").accessibilityAddTraits(.isHeader) } footer: {
            Text("A short briefing on the day of your flight, a nudge when it's time to leave for the airport, then check-in, boarding, each milestone in the air, and which belt your bags arrive on.")
        }
    }

    private var friendsSection: some View {
        Section {
            Toggle("Friends' flights", isOn: $model.settings.alertFriends)
            Toggle("Start Live Activities automatically", isOn: $model.settings.autoLiveActivities)
        } header: { Text("Alerts: friends and live view").accessibilityAddTraits(.isHeader) } footer: {
            Text("Friends: alerts for flights people share with you, at the level you set for each person. Live Activities: a countdown on your Lock Screen and Dynamic Island that starts for your next flight.")
        }
    }

    private func refreshAuthorization() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        notificationsDenied = s.authorizationStatus == .denied
    }

    private func sendTestAlert() async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined { _ = await Notifier.requestAuthorization() }
        await refreshAuthorization()
        guard !notificationsDenied else { return }
        Notifier.postGeneral(String(localized: "Test alert from Contrail"), String(localized: "Alerts are working. This is what a delay or gate change looks like."), thread: "contrail-test")
        testSent = true
    }
}

// MARK: - Flight data

struct FlightDataSettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var key = ""
    @State private var keySaved = false
    @State private var notamID = ""
    @State private var notamSecret = ""
    @State private var notamSaved = false

    private var hasKey: Bool { model.apiKey?.isEmpty == false }

    var body: some View {
        Form {
            keySection
            Section {
                Toggle("Airport weather", isOn: $model.settings.useWeather)
                Toggle("US airport delays from the FAA", isOn: $model.settings.useFAA)
            } header: { Text("Airports").accessibilityAddTraits(.isHeader) } footer: {
                Text("Weather adds each airport's forecast (METAR and TAF) to your flights. The FAA flags ground stops and delay programs at US airports.")
            }
            liveSection
            Section {
                Toggle(String(localized: "Look up routes and aircraft"), isOn: $model.settings.skyRouteLookup)
            } header: { Text(String(localized: "Plane details")).accessibilityAddTraits(.isHeader) } footer: {
                Text(String(localized: "When you open a plane in What's that plane? that isn't on a flight in Contrail, Contrail asks adsbdb, then hexdb.io, for the route listed for its callsign, and adsbdb for its aircraft. Both are free community databases; only the callsign and transponder address are sent. A listed route is drawn only when the plane is where that route would put it."))
            }
            notamSection
        }
        .readableList(background: Color(.systemGroupedBackground))
        .accessibilityIdentifier("settings.flightDataPage")
        .navigationTitle("Flight data")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            key = model.apiKey ?? ""
            notamID = model.notamClientID ?? ""
            notamSecret = model.notamClientSecret ?? ""
        }
    }

    /// The flight-data key. The demo switch only shows once a key is saved: without one, Contrail runs on demo data
    /// whatever the switch says, so it would be a switch that does nothing.
    private var keySection: some View {
        Section {
            LabeledContent {
                if model.provider.isDemo { DemoBadge() } else { Text(model.provider.displayName) }
            } label: {
                Text("Flight times")
            }
            .accessibilityElement(children: .combine)
            SecureField("AeroDataBox API key", text: $key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.done)
            Button(keySaved ? String(localized: "Saved") : String(localized: "Save key")) {
                model.apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty { model.settings.useDemoData = false }
                keySaved = true
                Task { await model.refreshAll(force: true) }
            }
            .disabled(key.isEmpty)
            .sensoryFeedback(.success, trigger: keySaved)
            if hasKey {
                Toggle("Use demo data", isOn: $model.settings.useDemoData)
            }
            Link("Get a free key from AeroDataBox", destination: URL(string: "https://rapidapi.com/aedbx-aedbx/api/aerodatabox")!)
                .accessibilityHint("Opens the AeroDataBox page in your browser")
        } header: { Text("Flight data").accessibilityAddTraits(.isHeader) } footer: {
            Text(hasKey
                 ? String(localized: "A key is stored in your Keychain. Data now comes from \(model.provider.displayName).")
                 : String(localized: "Without a key, Contrail runs on simulated flights so you can try everything. The free AeroDataBox tier covers a few hundred lookups a month."))
        }
    }

    private var liveSection: some View {
        Section {
            Toggle("Live positions from adsb.fi", isOn: $model.settings.useADSBFi)
            Toggle("Also ask adsb.lol", isOn: $model.settings.useADSBLol)
            Toggle("Also ask OpenSky", isOn: $model.settings.useOpenSky)
            Toggle("Heads-up when a plane is about to pass over you", isOn: $model.settings.skyHeadsUp)
            Link("adsb.fi open data", destination: ADSBNetwork.adsbFi.homepage)
                .accessibilityHint("Opens the adsb.fi website in your browser")
        } header: { Text("Live positions").accessibilityAddTraits(.isHeader) } footer: {
            Text("Contrail asks adsb.fi first, then adsb.lol, then OpenSky, and keeps the freshest fix. adsb.fi shares its community receivers' data free for personal, non-commercial use. adsb.lol is off unless you switch it on, because its terms for apps like this aren't confirmed yet. Fixes for your flights and friends' shared flights are kept on this device as a track for 30 days, or for good for flights in your Passport.")
        }
    }

    private var notamSection: some View {
        Section {
            TextField("FAA NOTAM client ID", text: $notamID)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.done)
            SecureField("FAA NOTAM client secret", text: $notamSecret)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.done)
            Button(notamSaved ? String(localized: "Saved") : String(localized: "Save NOTAM keys")) {
                model.notamClientID = notamID.trimmingCharacters(in: .whitespacesAndNewlines)
                model.notamClientSecret = notamSecret.trimmingCharacters(in: .whitespacesAndNewlines)
                notamSaved = true
                Task { await model.refreshAll(force: true) }
            }
            .disabled(notamID.isEmpty != notamSecret.isEmpty)
            .sensoryFeedback(.success, trigger: notamSaved)
            Link("Get free FAA API keys", destination: URL(string: "https://api.faa.gov")!)
                .accessibilityHint("Opens the FAA API portal in your browser")
        } header: { Text("Airport notices (NOTAMs)").accessibilityAddTraits(.isHeader) } footer: {
            Text(model.hasNOTAMCredentials ? String(localized: "Your FAA keys are stored in your Keychain. Runway closures, landing-aid outages and other notices that matter appear in plain words under Airport conditions.") : String(localized: "Optional. With your own free FAA NOTAM API keys, Contrail shows runway closures, landing-aid outages and other notices that matter in plain words under Airport conditions. Without keys, no notices are requested."))
        }
    }
}
