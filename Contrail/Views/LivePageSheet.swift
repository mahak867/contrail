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
    @State private var showQR = false
    @State private var sending = false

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
        .presentationBackground(Theme.sheet)
    }

    @ViewBuilder
    private func content(_ f: Flight) -> some View {
        List {
            if let r = shares.record(for: f.id), let url = r.link {
                Section {
                    // The link's address in short, on one line, with Copy beside it; the long key stays out of sight.
                    HStack(spacing: 12) {
                        Text(verbatim: LiveLinkText.short(url))
                            .font(.footnote)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityLabel("Link to the live page")
                            .accessibilityValue(Text(verbatim: LiveLinkText.short(url)))
                        Spacer(minLength: 0)
                        Button {
                            UIPasteboard.general.url = url
                            copied = true
                        } label: {
                            Label(copied ? String(localized: "Copied") : String(localized: "Copy link"), systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(Theme.route)
                    }
                    ShareLink(item: url, subject: Text("Follow \(f.number) live"), message: Text("Follow \(f.number) live")) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                    }
                    DisclosureGroup(isExpanded: $showQR) {
                        qrCode(url)
                    } label: {
                        Label("QR code", systemImage: "qrcode")
                    }
                } header: {
                    Text("Live now")
                } footer: {
                    Text("Ends \(r.expiresAt.formatted(.dateTime.weekday(.abbreviated).hour().minute())).")
                }
                .listRowBackground(Theme.card)
                previewSection(f, title: String(localized: "What the page shows now"), record: r)
                Section {
                    Button(role: .destructive) {
                        Task { await stop(f) }
                    } label: { Label("Stop sharing", systemImage: "stop.circle") }
                    .disabled(working)
                }
                .listRowBackground(Theme.card)
                about(f)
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
                .listRowBackground(Theme.card)
                about(f)
                previewSection(f, title: String(localized: "What the page will show"), record: nil)
            }

            if let errorText {
                Section { Text(errorText).foregroundStyle(Theme.warn).font(.subheadline) }
                    .listRowBackground(Theme.card)
            }
        }
        // The app's sheet colours instead of the system's grouped grey.
        .scrollContentBackground(.hidden)
        .background(Theme.sheet)
        .sensoryFeedback(.success, trigger: shares.record(for: f.id) != nil) { _, on in on }
    }

    /// What a live page is, shows and keeps private.
    private func about(_ f: Flight) -> some View {
        Section {
            Label {
                Text("Anyone with the link can follow \(f.number) in a web browser, without the app.")
            } icon: { Image(systemName: "globe").foregroundStyle(Theme.sky) }
            Label {
                Text("The page shows a map with the live position and the path flown, the status, gates, delays and a landing estimate, and updates by itself.")
            } icon: { Image(systemName: "map").foregroundStyle(Theme.route) }
            Label {
                Text("The flight is encrypted on this device. Your server stores only ciphertext; the key is part of the link.")
            } icon: { Image(systemName: "lock.fill").foregroundStyle(Theme.ok) }
            Label {
                Text("The page updates when Contrail refreshes and ends 6 hours after landing. Seat, booking code and notes are never included.")
            } icon: { Image(systemName: "clock").foregroundStyle(Theme.muted) }
        }
        .font(.subheadline)
        .listRowBackground(Theme.card)
    }

    /// The page's content as rows, from the very summary that is sent, with when it was last sent.
    @ViewBuilder
    private func previewSection(_ f: Flight, title: String, record: LiveShareRecord?) -> some View {
        let preview = LivePagePreview.make(LiveShare.summary(for: f, track: TrackStore.shared.track(f.id)))
        Section {
            ForEach(preview.rows) { row in
                LabeledContent(row.label) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(row.value).multilineTextAlignment(.trailing)
                        ForEach(row.details, id: \.self) { line in
                            Text(line).font(.subheadline).multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            if let record {
                if let at = shares.lastSent[record.shareID] {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        LabeledContent("Last sent", value: Fmt.ago(at, now: context.date))
                    }
                }
                Button {
                    Task { await send(f) }
                } label: {
                    HStack {
                        Label("Send update now", systemImage: "arrow.up.circle")
                        Spacer()
                        if sending { ProgressView() }
                    }
                }
                .disabled(sending || working)
            }
        } header: {
            Text(title)
        } footer: {
            if record != nil {
                Text("Contrail sends the page the flight after each refresh in which it changed. Between updates the page moves the plane on at its last speed and marks it as estimated.")
            }
        }
        .listRowBackground(Theme.card)
    }

    private func qrCode(_ url: URL) -> some View {
        VStack(spacing: 8) {
            if let qr = QRCode.image(for: url.absoluteString) {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("QR code of the live page link")
            }
            Text("Anyone who scans this can follow the flight, so show it only to people you'd send the link to.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 6)
    }

    private func send(_ f: Flight) async {
        sending = true
        defer { sending = false }
        errorText = nil
        do { try await shares.sendNow(f) } catch { errorText = error.localizedDescription }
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

/// How the live page's link reads on screen: the host and the start of the path ("contrail.example.dev/s/…"),
/// since the rest is an encryption key nobody needs to read.
enum LiveLinkText {
    static func short(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        let first = url.path.split(separator: "/").first.map(String.init)
        guard let first else { return host }
        return "\(host)/\(first)/\u{2026}"
    }
}