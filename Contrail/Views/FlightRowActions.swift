import SwiftUI
import MapKit
import UIKit

/// Long-press menu for a flight row: Share, Copy flight number, Open in Maps, Add to Calendar, Post to flight feed, Delete.
struct FlightRowActions: ViewModifier {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    var onDelete: (Flight) -> Void
    @State private var message: String?
    @State private var postingToFeed = false

    private func openInMaps(_ a: AirportRef) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: a.coordinate.cl))
        item.name = a.name.isEmpty ? a.code : a.name
        item.openInMaps()
    }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ShareLink(item: flight.shareText() + "\n\n" + String(localized: "Track it in Contrail: ") + model.shareURL(for: flight, from: model.settings.displayName).absoluteString) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button { UIPasteboard.general.string = flight.number } label: {
                    Label("Copy flight number", systemImage: "doc.on.doc")
                }
                Button { openInMaps(flight.departure.airport) } label: {
                    Label("Open \(flight.departure.airport.code) in Maps", systemImage: "map")
                }
                Button { openInMaps(flight.arrival.airport) } label: {
                    Label("Open \(flight.arrival.airport.code) in Maps", systemImage: "map")
                }
                Button {
                    Task {
                        do { try await CalendarSync.add(flight); message = String(localized: "Added \(flight.number) to your calendar.") }
                        catch { message = error.localizedDescription }
                    }
                } label: { Label("Add to Calendar", systemImage: "calendar.badge.plus") }
                if !flight.isFriend {
                    Button { postingToFeed = true } label: { Label("Post to flight feed", systemImage: "photo.stack") }
                }
                Divider()
                Button(role: .destructive) { onDelete(flight) } label: { Label("Delete", systemImage: "trash") }
            }
            .sheet(isPresented: $postingToFeed) {
                FeedComposer(initialFlightID: flight.id).environmentObject(model)
            }
            .alert("Calendar", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") {}
            } message: { Text(message ?? "") }
    }
}

extension View {
    func flightRowActions(_ flight: Flight, onDelete: @escaping (Flight) -> Void) -> some View {
        modifier(FlightRowActions(flight: flight, onDelete: onDelete))
    }
}

/// "Flight removed · Undo" bar that sits above the tab bar.
struct UndoSnackbar: View {
    var message: String
    var onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message).font(.subheadline)
            Spacer(minLength: 8)
            Button(action: onUndo) {
                Text("Undo")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.route)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .contrailGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .padding(.horizontal, 16).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }
}
