import SwiftUI

/// The privacy policy inside the app (App Review guideline 5.1.1(i) asks for it to be easy to reach). The same
/// policy as docs/PRIVACY.md, in plain language and without its placeholders, with links to the online copy and the
/// developer's contact address (`AppLinks`). Opened from Settings › About, the feed rules and the feed's menu.
enum PrivacyPolicy {
    /// One titled part of the policy; each paragraph is one string in the catalog.
    struct Part: Identifiable, Equatable {
        var id: String
        var title: String
        var paragraphs: [String]
    }

    static var parts: [Part] {
        [
            Part(id: "short", title: String(localized: "In short"), paragraphs: [
                String(localized: "Contrail has no ads, no analytics, no tracking and no sign-in. Your flights stay on your device. The app talks to public flight and weather services to show live data, and to a Contrail server for sync, live pages, the flight feed and Contrail Premium."),
            ]),
            Part(id: "device", title: String(localized: "On your device"), paragraphs: [
                String(localized: "Your flights, trips, notes, seat numbers, booking codes, Passport stats, badges, prints and recorded flight tracks stay on your device, with your settings and alert history. Keys you enter are kept in the iOS Keychain."),
                String(localized: "Calendar, camera, motion sensors, photos and text you paste are read on the device only: to find flights and add events to your calendar, scan a boarding pass, point the sky view and read confirmation emails. Saving a print uses add-only access to Photos, so the app can't see your library."),
                String(localized: "Location is used on the device to work out when to leave for the airport and to find the planes above you. For that second feature, your position is sent to a public plane-position service. Contrail never stores your location history."),
                String(localized: "Maps, directions and phrase translation come from Apple, under Apple's privacy policy."),
            ]),
            Part(id: "services", title: String(localized: "Public services the app contacts"), paragraphs: [
                String(localized: "To show live data, Contrail calls these services directly from your device: AeroDataBox, with your own key, for schedules and gates; adsb.fi, adsb.lol and the OpenSky Network for live plane positions; adsbdb and hexdb.io for the routes of planes near you; NOAA and the FAA for weather, delays and notices; Open-Meteo for the weather when you land; OpenStreetMap servers for gates and airport places; and Nager.Date for public holidays."),
                String(localized: "Each one sees only what the request needs (flight numbers, airport codes, a map area or, for planes overhead, your coordinates) and your IP address, as with any website. Contrail sends them no name, account, device ID or advertising ID. Each service has its own privacy policy."),
            ]),
            Part(id: "server", title: String(localized: "The Contrail server"), paragraphs: [
                String(localized: "Sync, server flight checks, email import, live pages and the flight feed need a Contrail server. Nothing is sent to one for these until you enter its address in Settings."),
                String(localized: "Synced flights, email import results and live pages are encrypted on your device with keys the server never has, so it can't read them. For flights you ask the server to watch, it keeps the flight number, date and airports until 6 hours after landing."),
                String(localized: "The flight feed is public to everyone on the same server. The server keeps your display name and a random account ID (no email, phone number or password), your posts with their photo, caption and flight, and your comments, likes, follows, blocks and reports. Photos are re-encoded on your device first, which removes their location and camera details. Your seat, booking code and notes are never sent."),
                String(localized: "To keep the feed safe, new posts may be checked automatically for spam and offensive words, reported posts are reviewed by the developer, and an optional helper may make thumbnails of new photos on a rented cloud server. To stop abuse, the server counts requests per IP address and keeps those counts for at most 2 days. The server is hosted on Cloudflare."),
                String(localized: "Contrail Premium: the app asks the Contrail server it came with, or the one you entered, whether plans are on. If they are, it asks for your plan with this device's random key, and sends the receipts Apple signed for your Premium purchases. The server keeps the subscription's ID, state, period and dates with your account, and never sees your card details. If you delete the account, that record stays without it, so the subscription can be restored."),
            ]),
            Part(id: "keeping", title: String(localized: "Keeping and deleting data"), paragraphs: [
                String(localized: "Anything on your device stays until you delete it or the app. Synced data is removed after 400 days without an update, or at once with Delete my data from the server in Settings. Live pages end 6 hours after landing, or when you stop sharing."),
                String(localized: "Feed posts and comments stay until you delete them. Delete my feed account, in the flight feed's account menu, removes your account and everything it posted at once. Content removed by a moderator is deleted within 30 days, and photos uploaded but never posted within a day."),
                String(localized: "A feed account belongs to the device that made it and any devices you link to it; for those, the server also keeps the name each one gives itself, which only your own devices see. Delete the account in the app before you delete the app from all of them. If you can't, write to the address below with your display name and the posts, and they will be removed."),
            ]),
            Part(id: "sharing", title: String(localized: "Sharing and selling"), paragraphs: [
                String(localized: "Your data is never sold, shared for advertising, or used to track you across apps or websites. It is shared only with the hosting providers named above, which process it for the app, and when the law requires it."),
            ]),
            Part(id: "children", title: String(localized: "Children"), paragraphs: [
                String(localized: "Contrail is not made for children under 13, and the flight feed must not be used by anyone under 13. If you believe a child has posted to the feed, write to the address below and the account will be deleted."),
            ]),
            Part(id: "rights", title: String(localized: "Your rights"), paragraphs: [
                String(localized: "Depending on where you live, you may have the right to access, correct or delete your data, or to object to how it is used. Most of it is on your device and in your hands. For anything on a server, use the delete options in the app or write to the address below; you will get an answer within 30 days. You can also complain to your local data protection authority."),
            ]),
            Part(id: "safety", title: String(localized: "Keeping data safe"), paragraphs: [
                String(localized: "Connections use HTTPS, and keys on your device are kept in the Keychain."),
            ]),
            Part(id: "changes", title: String(localized: "Changes to this policy"), paragraphs: [
                String(localized: "If this policy changes, the online copy is updated, and significant changes are mentioned in the app's release notes."),
            ]),
        ]
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            ForEach(PrivacyPolicy.parts) { part in
                PrivacyPolicyPartSection(part: part)
            }
            PrivacyContactSection()
        }
        .readableList(background: Color(.systemGroupedBackground))
        .navigationTitle(Text(String(localized: "Privacy policy")))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("privacy.screen")
    }
}

private struct PrivacyPolicyPartSection: View {
    let part: PrivacyPolicy.Part

    var body: some View {
        Section {
            ForEach(part.paragraphs, id: \.self) { paragraph in
                Text(paragraph)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 2)
            }
        } header: {
            Text(part.title).accessibilityAddTraits(.isHeader)
        }
    }
}

/// The developer's address, the online copy of the policy and the support page.
private struct PrivacyContactSection: View {
    var body: some View {
        Section {
            if let mail = AppLinks.mail(subject: String(localized: "Contrail privacy question")) {
                Link(destination: mail) {
                    Label {
                        Text(verbatim: AppLinks.contactEmail)
                    } icon: {
                        Image(systemName: "envelope")
                    }
                }
                .accessibilityIdentifier("privacy.contact")
            }
            Link(destination: AppLinks.privacyPolicy) {
                Label(String(localized: "Read the policy online"), systemImage: "safari")
            }
            Link(destination: AppLinks.support) {
                Label(String(localized: "Support website"), systemImage: "questionmark.circle")
            }
        } header: {
            Text(String(localized: "Contact")).accessibilityAddTraits(.isHeader)
        } footer: {
            Text(String(localized: "Questions and deletion requests go to the developer at this address."))
        }
    }
}

/// Settings › About: the privacy policy, a mail to the developer and the support page.
struct SettingsHelpRows: View {
    var body: some View {
        NavigationLink {
            PrivacyPolicyView()
        } label: {
            Label(String(localized: "Privacy policy"), systemImage: "lock.shield")
        }
        .accessibilityIdentifier("settings.privacy")
        if let mail = AppLinks.mail(subject: String(localized: "Contrail support")) {
            Link(destination: mail) {
                Label(String(localized: "Contact the developer"), systemImage: "envelope")
            }
            .accessibilityIdentifier("settings.contact")
        }
        Link(destination: AppLinks.support) {
            Label(String(localized: "Support website"), systemImage: "questionmark.circle")
        }
        .accessibilityIdentifier("settings.support")
    }
}
