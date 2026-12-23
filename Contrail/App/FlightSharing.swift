import SwiftUI
import UIKit

// Sharing a flight from its detail screen, and receiving one. Messages, Mail and the rest get the text with the link
// (the live web page when one runs, else the contrail:// follow link). AirDrop gets the live page when one runs, else a
// `.contrailflight` file that opens Contrail on the other phone with "Follow this flight". Seat and booking code are
// never part of either.

/// Hands each share-sheet destination its own item: AirDrop the link or the flight file, everything else the text.
final class FlightShareSource: NSObject, UIActivityItemSource {
    let message: String
    let subject: String
    let route: FlightShareRoute
    let file: FlightFile

    init(message: String, subject: String, route: FlightShareRoute, file: FlightFile) {
        self.message = message
        self.subject = subject
        self.route = route
        self.file = file
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { message }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        guard activityType == .airDrop else { return message }
        switch route {
        case .link(let url): return url
        case .file: return (try? file.write(in: FileManager.default.temporaryDirectory)) ?? message
        }
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String { subject }
}

enum FlightSharing {
    /// The share item for a flight: `sharedBy` is your name (Settings), `livePage` the flight's live page when one runs.
    static func source(for f: Flight, sharedBy name: String, livePage: URL?, now: Date = .now) -> FlightShareSource {
        let page = FlightFile.safePage(livePage)
        let follow = FlightEntity.followLink(for: f, sharedBy: name)
        return FlightShareSource(message: FlightEntity.shareMessage(for: f, now: now, link: page ?? follow, isLivePage: page != nil),
                                 subject: "\(f.number) \(f.departure.airport.code) → \(f.arrival.airport.code)",
                                 route: FlightSharePlan.airDrop(livePage: page),
                                 file: FlightFile(flight: f, sharedBy: name, livePage: page))
    }
}

/// The flight detail's share button: opens the share sheet with `FlightShareSource`.
struct FlightShareButton<Label: View>: View {
    @EnvironmentObject private var model: AppModel
    let flight: Flight
    private let label: () -> Label
    @State private var sharing = false

    init(flight: Flight, @ViewBuilder label: @escaping () -> Label) {
        self.flight = flight
        self.label = label
    }

    var body: some View {
        let f = flight
        let name = model.settings.displayName
        let page = LiveShareManager.shared.record(for: f.id)?.link
        return Button { sharing = true } label: { label() }
            .sheet(isPresented: $sharing) {
                ActivitySheet(items: [FlightSharing.source(for: f, sharedBy: name, livePage: page)])
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
    }
}

/// A flight someone sent you (AirDrop or a file): who sent it, the route and day, and "Follow this flight".
struct FollowFlightSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let offer: FlightOffer
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 54
    /// The content's measured height, so the sheet ends just under the buttons instead of leaving half a screen empty.
    /// Starts from a typical height and is measured on first layout.
    @State private var contentHeight: CGFloat = 520
    /// Room for the bar with Not now, the grabber and the home indicator above and below the content.
    @ScaledMetric(relativeTo: .body) private var chrome: CGFloat = 96

    var body: some View {
        let f = offer.flight
        let existing = offer.existing(in: model.flights)
        let dTZ = f.departure.airport.timeZone
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "airplane.circle.fill")
                        .font(.system(size: iconSize))
                        .foregroundStyle(Theme.route)
                        .accessibilityHidden(true)
                    VStack(spacing: 6) {
                        Text("Follow this flight").font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text("Sent by \(f.friendName ?? String(localized: "A friend"))")
                            .font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    route(f)
                    Text("\(Fmt.day(f.departure.scheduled, tz: dTZ)), departs \(Fmt.timeWithZone(f.departure.scheduled, tz: dTZ))")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Theme.muted)
                    Text("You'll get their gate, delay and landing alerts, and a pickup plan for when they arrive. Seat and booking code are never shared.")
                        .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
                    if let existing {
                        Text("Already in your flights").font(.footnote.weight(.semibold))
                        Button {
                            let id = existing.id, m = model
                            dismiss()
                            // Opened once this sheet has gone, so the flight's own sheet can come up.
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 600_000_000)
                                m.selectedFlightID = id
                            }
                        } label: { Text("Show flight").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.routeFill)
                    } else {
                        Button {
                            model.add(f)
                            dismiss()
                        } label: { Text("Follow this flight").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.routeFill)
                    }
                    if let page = offer.livePage {
                        Link(destination: page) {
                            Label("Open live page", systemImage: "dot.radiowaves.left.and.right").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered).controlSize(.large)
                    }
                }
                .padding(24)
                .background {
                    GeometryReader { g in
                        Color.clear
                            .onAppear { contentHeight = g.size.height }
                            .onChange(of: g.size.height) { _, h in contentHeight = h }
                    }
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } } }
        }
        .presentationDetents([.height(contentHeight + chrome), .large])
        .presentationBackground(Theme.sheet)
        .onAppear { ScreenshotScenario.markReady() }
    }

    /// "LHR → JFK" large, with the cities and the airline under it.
    private func route(_ f: Flight) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                Text(f.departure.airport.code)
                Image(systemName: "airplane").font(.title2).foregroundStyle(Theme.route).accessibilityHidden(true)
                Text(f.arrival.airport.code)
            }
            .font(.system(.largeTitle, design: .rounded).weight(.bold))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(FlightSpeech.place(f.departure.airport)) to \(FlightSpeech.place(f.arrival.airport))"))
            Text("\(FlightSpeech.place(f.departure.airport)) to \(FlightSpeech.place(f.arrival.airport))")
                .font(.subheadline).foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
            Text(f.airlineName.isEmpty ? f.number : "\(f.number) · \(f.airlineName)")
                .font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.route.opacity(0.12)))
    }
}
