import SwiftUI

/// Passport's entry to the prints: the three newest as small tiles and a count. Opens the gallery.
struct PrintGalleryLink: View {
    @EnvironmentObject private var model: AppModel
    @State private var open = false

    var body: some View {
        let prints = PrintLibrary.all(model)
        Button { open = true } label: {
            Card(title: String(localized: "Contrail Prints"), systemImage: "scribble.variable") {
                if prints.isEmpty {
                    Text("Each of your flights leaves a print here about 15 minutes after it lands.")
                        .font(.footnote).foregroundStyle(Theme.muted)
                } else {
                    HStack(spacing: 8) {
                        ForEach(prints.prefix(3)) { p in
                            PrintArt(print: p, format: .thumbnail)
                                .aspectRatio(PrintFormat.thumbnail.aspect, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        if prints.count < 3 { Spacer(minLength: 0) }
                    }
                    .frame(maxHeight: 120)
                    HStack {
                        Text("\(prints.count) in your collection").font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).accessibilityHidden(true)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Contrail Prints, \(prints.count) in your collection"))
        .accessibilityAddTraits(.isButton)
        .navigationDestination(isPresented: $open) { PrintGalleryView() }
        .onAppear {
            // Screenshot runs: -contrail.shot.prints YES opens the gallery from Passport.
            if ScreenshotScenario.isActive, UserDefaults.standard.bool(forKey: "contrail.shot.prints") { open = true }
        }
    }
}

/// Every print, newest first, filterable by trait. Tap one to see it large and share or save it.
struct PrintGalleryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: PrintTrait?
    @State private var selected: ContrailPrint?

    var body: some View {
        let all = PrintLibrary.all(model)
        let shown = PrintGallery.filter(all, by: filter)
        let traits = PrintGallery.traits(in: all)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if all.isEmpty {
                    EmptyStateView(symbol: "scribble.variable", title: String(localized: "No prints yet"),
                                   message: String(localized: "After each of your flights lands, Contrail draws its print from the real path, the sky outside and the weather you flew into."))
                        .padding(.vertical, 40)
                } else {
                    Text("Drawn from each flight's real path, the sky along the way and the weather on arrival.")
                        .font(.footnote).foregroundStyle(Theme.muted)
                    if !traits.isEmpty { chips(traits) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(shown) { p in
                            Button { selected = p } label: {
                                ContrailPrintView(print: p, format: .thumbnail, miles: model.settings.usesMiles)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .transition(.opacity)
                        }
                    }
                    .animation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion), value: filter)
                    if shown.isEmpty {
                        Text("No prints with this trait yet.").font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
            }
            .padding(16)
            .readableWidth()
        }
        .background(Theme.ground)
        .navigationTitle(String(localized: "Contrail Prints"))
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: filter)
        .sheet(item: $selected) { p in
            NavigationStack { PrintDetailSheet(print: p) }
                .presentationDetents([.large])
        }
        .onAppear { ScreenshotScenario.markReady() }
    }

    private func chips(_ traits: [PrintTrait]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(String(localized: "All"), symbol: nil, on: filter == nil) { filter = nil }
                ForEach(traits) { t in
                    chip(t.title, symbol: t.symbol, on: filter == t) { filter = filter == t ? nil : t }
                }
            }
        }
    }

    private func chip(_ title: String, symbol: String?, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).frame(minHeight: 36)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(Capsule().fill(on ? Theme.route : Theme.card))
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: on ? 0 : 1))
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One print, large, with what earned its traits and the share and save actions.
struct PrintDetailSheet: View {
    var print: ContrailPrint
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ContrailPrintView(print: print, format: .card, miles: model.settings.usesMiles)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                ForEach(print.traits) { PrintTraitRow(trait: $0) }
                PrintActions(print: print, miles: model.settings.usesMiles)
            }
            .padding(16)
            .readableWidth()
        }
        .background(Theme.ground)
        .navigationTitle(Text(verbatim: "\(print.fromCode) \u{2192} \(print.toCode)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}
