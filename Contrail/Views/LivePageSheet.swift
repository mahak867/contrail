import SwiftUI
import UIKit

/// Share one flight as a live web page (see LiveShare.swift): make the page, share or copy its link, stop it.
struct LivePageSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var shares = LiveShareManager.shared
    @Environment(\.dismiss) private var dismiss
    var flightID: UUID
    @State private var working = false
    @State private var errorText: String?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Group {
                if let f = model.flight(flightID) {
                    content(f)
                } else {
                    ContentUnavailableView("Flight removed", systemImage: "airplane.slash")
                }
            }
            .navigationTitle("Live page")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func content(_ f: Flight) -> some View {
        List {
            Section {
                Label {
                    Text("Anyone with the link can follow \(f.number) in a web browser, without the app.")
                } icon: { Image(systemName: "globe").foregroundStyle(Theme.sky) }
                Label {
                    Text("The flight is encrypted on this device. Your server stores only ciphertext; the key is part of the link.")
                } icon: { Image(systemName: "lock.fill").foregroundStyle(Theme.ok) }
                Label {
                    Text("The page updates when Contrail refreshes and ends 6 hours after landing. Seat, booking code and notes are never included.")
                } icon: { Image(systemName: "clock").foregroundStyle(Theme.muted) }
            }
            .font(.subheadline)

            if let r = shares.record(for: f.id), let url = r.link {
                Section {
                    Text(url.absoluteString)
                        .font(.footnote.monospaced())
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .accessibilityLabel("Link to the live page")
                    ShareLink(item: url, subject: Text("Follow \(f.number) live"), message: Text("Follow \(f.number) live")) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.url = url
                        copied = true
                    } label: {
                        Label(copied ? String(localized: "Copied") : String(localized: "Copy link"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                } header: {
                    Text("Live now")
                } footer: {
                    Text("Ends \(r.expiresAt.formatted(.dateTime.weekday(.abbreviated).hour().minute())).")
                }
                Section {
                    Button(role: .destructive) {
                        Task { await stop(f) }
                    } label: { Label("Stop sharing", systemImage: "stop.circle") }
                    .disabled(working)
                }
            } else {
                Section {
                    Button {
                        Task { await start(f) }
                    } label: {
                        HStack {
                            Label("Create live page", systemImage: "dot.radiowaves.left.and.right")
                            Spacer()
                            if working { ProgressView() }
                        }
                    }
                    .disabled(working)
                }
            }

            if let errorText {
                Section { Text(errorText).foregroundStyle(Theme.warn).font(.subheadline) }
            }
        }
        .sensoryFeedback(.success, trigger: shares.record(for: f.id) != nil) { _, on in on }
    }

    private func start(_ f: Flight) async {
        working = true
        defer { working = false }
        errorText = nil
        do { _ = try await shares.start(f) } catch { errorText = error.localizedDescription }
    }

    private func stop(_ f: Flight) async {
        working = true
        defer { working = false }
        errorText = nil
        copied = false
        do { try await shares.stop(flightID: f.id) } catch { errorText = error.localizedDescription }
    }
}
