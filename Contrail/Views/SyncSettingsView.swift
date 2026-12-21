import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins

/// Settings › Sync and email import: the optional server you deploy yourself (backend/README.md).
struct SyncSettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var sync = BackendSync.shared
    @State private var urlText = ""
    @State private var connecting = false
    @State private var joining = false
    @State private var joinText = ""
    @State private var joinFailed = false
    @State private var scanning = false
    @State private var scanProblem = false
    @State private var copied = false
    @State private var confirmForget = false
    @State private var confirmDelete = false

    var body: some View {
        Form {
            serverSection
            if sync.baseURL != nil { keySection }
            if sync.isConfigured {
                checksSection
                emailSection
            }
        }
        .navigationTitle("Sync and email import")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { urlText = sync.serverURL }
        .sheet(isPresented: $scanning) { scanner }
        .alert("Camera not available", isPresented: $scanProblem) {
            Button("OK", role: .cancel) {}
        } message: { Text("Paste the key instead. On the other device, tap Copy key.") }
    }

    // MARK: Server

    private var serverSection: some View {
        Section {
            TextField("https://contrail.example.workers.dev" as String, text: $urlText)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(connect)
                .accessibilityIdentifier("sync.url")
            Button(connecting ? String(localized: "Connecting…") : String(localized: "Connect"), action: connect)
                .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty || connecting)
            if let info = sync.info, sync.baseURL != nil {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.ok)
                featureRow(String(localized: "Device sync"), on: info.features.sync)
                featureRow(String(localized: "Server flight checks"), on: info.features.watch)
                featureRow(String(localized: "Email import"), on: info.features.email)
            }
            if let error = sync.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.warn)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if !sync.serverURL.isEmpty {
                Button("Disconnect this device", role: .destructive) {
                    sync.disconnect()
                    urlText = ""
                }
            }
        } header: { Text("Your server").accessibilityAddTraits(.isHeader) } footer: {
            Text("Optional. Deploy the free Contrail server to your own Cloudflare account (the steps are in backend/README.md), then paste its address. Without a server, Contrail works exactly as before and nothing leaves your phone except flight-data requests.")
        }
    }

    private func featureRow(_ title: String, on: Bool) -> some View {
        LabeledContent(title) {
            Text(on ? String(localized: "On") : String(localized: "Not set up"))
                .foregroundStyle(on ? Theme.ok : Theme.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private func connect() {
        guard !connecting else { return }
        connecting = true
        Task {
            if await sync.connect(to: urlText) { urlText = sync.serverURL }
            connecting = false
        }
    }

    // MARK: Sync key

    @ViewBuilder private var keySection: some View {
        Section {
            if let id = sync.identity {
                if let qr = QRCode.image(for: id.exportString) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 220)
                        .padding(10)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("QR code of your sync key")
                        .accessibilityHint("Scan it from Contrail on your other device")
                }
                Text(id.exportString)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                Button(copied ? String(localized: "Copied") : String(localized: "Copy key")) {
                    UIPasteboard.general.string = id.exportString
                    copied = true
                }
                .sensoryFeedback(.success, trigger: copied)
                Button {
                    Task { await sync.syncIfConfigured(model: model, force: true) }
                } label: {
                    Label(sync.isSyncing ? String(localized: "Syncing…") : String(localized: "Sync now"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(sync.isSyncing)
                if let last = sync.lastSync {
                    Text("Last synced \(last.formatted(.relative(presentation: .named)))")
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }
                Button("Stop syncing on this device", role: .destructive) { confirmForget = true }
                    .confirmationDialog("Stop syncing on this device?", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("Stop syncing", role: .destructive) { sync.forgetKey() }
                    } message: { Text("Your flights stay on this device and your other devices keep syncing. To join again, scan or paste the key.") }
                Button("Delete my data from the server", role: .destructive) { confirmDelete = true }
                    .confirmationDialog("Delete everything on the server?", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("Delete from server", role: .destructive) { Task { _ = await sync.deleteServerData() } }
                    } message: { Text("This removes the synced flights, checked flights and waiting emails for this key. Flights on your devices stay.") }
            } else {
                Button {
                    sync.createKey()
                    Task { await sync.syncIfConfigured(model: model, force: true) }
                } label: { Label("Create a sync key", systemImage: "key.fill") }
                Button {
                    joining.toggle()
                } label: { Label("Join with a key from another device", systemImage: "iphone.and.arrow.forward") }
                if joining {
                    TextField("CS1-…" as String, text: $joinText)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.join)
                        .onSubmit(join)
                    Button("Join", action: join)
                        .disabled(joinText.isEmpty)
                    Button {
                        Task {
                            if await CameraAccess.check() == nil { scanning = true } else { scanProblem = true }
                        }
                    } label: { Label("Scan QR code", systemImage: "qrcode.viewfinder") }
                    if joinFailed {
                        Text("That isn't a Contrail sync key. Copy it again from the other device.")
                            .font(.footnote)
                            .foregroundStyle(Theme.warn)
                    }
                }
            }
        } header: { Text("Sync key").accessibilityAddTraits(.isHeader) } footer: {
            Text("Devices with the same key share your flights and settings. Anyone with the key can read and change them, so share it only between your own devices. Everything is encrypted on the device first: the server stores only ciphertext and never sees the key.")
        }
    }

    private func join() {
        joinFailed = !sync.join(joinText)
        if !joinFailed {
            joining = false
            joinText = ""
            Task { await sync.syncIfConfigured(model: model, force: true) }
        }
    }

    private var scanner: some View {
        NavigationStack {
            BarcodeScanner(onPayload: { payload in
                guard SyncIdentity(exported: payload) != nil else { return false }
                Task { @MainActor in
                    joinText = payload
                    scanning = false
                    join()
                }
                return true
            }, onFailure: {
                scanning = false
                scanProblem = true
            })
            .ignoresSafeArea()
            .navigationTitle("Scan sync key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
        }
    }

    // MARK: Flight checks

    private var checksSection: some View {
        Section {
            Toggle("Let my server check my flights", isOn: $sync.watchEnabled)
                .disabled(sync.info?.features.watch != true)
            if sync.info?.features.watchNeedsKey == true {
                Toggle("Share my AeroDataBox key with my server", isOn: $sync.shareProviderKey)
                    .disabled(!sync.watchEnabled || model.apiKey?.isEmpty != false)
            }
        } header: { Text("Faster flight checks").accessibilityAddTraits(.isHeader) } footer: {
            Text("Your server checks each flight on a schedule (every 15 minutes around departure) and all your devices read the same fresh copy, so updates don't wait for iOS to wake each phone. It isn't instant push: that needs Apple's push service and a paid developer account. The server sees flight numbers and dates, never your seat or booking code.")
        }
    }

    // MARK: Email import

    @ViewBuilder private var emailSection: some View {
        Section {
            if sync.info?.features.email == true {
                if let address = sync.importAddress {
                    Text(address)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Button("Copy address") { UIPasteboard.general.string = address }
                } else {
                    Text("Your address appears after the next sync.")
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Text("Email import isn't set up on this server.")
                    .foregroundStyle(Theme.muted)
            }
        } header: { Text("Email import").accessibilityAddTraits(.isHeader) } footer: {
            Text("Forward a booking confirmation to this address. Your server reads the flights, encrypts them for your devices and discards the email. They appear in Add from file the next time Contrail refreshes.")
        }
    }
}

/// A QR code image for a short text, drawn with Core Image.
enum QRCode {
    static func image(for text: String, scale: CGFloat = 8) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
