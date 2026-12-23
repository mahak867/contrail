import SwiftUI
#if canImport(Translation)
import Translation
#endif

// MARK: - Placement in the flight details

/// Puts the arrival phrasebook next to the "On arrival" card: before it while planning, after it once landed.
private struct PhrasebookSlot: ViewModifier {
    var flight: Flight

    func body(content: Content) -> some View {
        let place = Phrasebook.placement(for: FlightClock.phase(flight))
        VStack(spacing: 0) {
            if place == .beforeArrivalCard { PhrasebookSection(flight: flight, gap: .bottom) }
            content
            if place == .afterArrivalCard { PhrasebookSection(flight: flight, gap: .top) }
        }
    }
}

extension View {
    /// Shows the arrival phrasebook beside this card when the trip goes to a country with another language (iOS 18).
    func phrasebookSlot(_ flight: Flight) -> some View {
        modifier(PhrasebookSlot(flight: flight))
    }
}

/// Nothing at all on iOS 17, for friends' flights, trips within one country and languages you already read.
private struct PhrasebookSection: View {
    var flight: Flight
    var gap: Edge.Set

    var body: some View {
        if let target = Phrasebook.target(for: flight, preferred: Locale.preferredLanguages) {
            #if canImport(Translation)
            if #available(iOS 18.0, *) {
                PhrasebookCard(flight: flight, target: target, gap: gap)
            }
            #endif
        }
    }
}

// MARK: - The card

#if canImport(Translation)
@available(iOS 18.0, *)
struct PhrasebookCard: View {
    var flight: Flight
    var target: String
    var gap: Edge.Set

    enum Status: Equatable { case checking, translating, ready, failed, unsupported }

    @State private var status: Status = .checking
    @State private var translations: [Phrasebook.Phrase: String] = [:]
    @State private var config: TranslationSession.Configuration?
    @State private var showing: Phrasebook.Phrase?
    @AppStorage private var hotel: String

    init(flight: Flight, target: String, gap: Edge.Set) {
        self.flight = flight
        self.target = target
        self.gap = gap
        _hotel = AppStorage(wrappedValue: ScreenshotScenario.isActive ? Phrasebook.sampleHotel : "", Phrasebook.hotelKey(flight.id))
    }

    private var languageName: String { Phrasebook.languageName(target) }

    var body: some View {
        let src = Phrasebook.sourceLanguage()
        let tgt = target
        let requests = Phrasebook.Phrase.allCases.map { TranslationSession.Request(sourceText: $0.source, clientIdentifier: $0.rawValue) }
        VStack(spacing: 0) {
            // Always present, so the task below runs even while the card itself is hidden.
            Color.clear.frame(height: 0)
            if status != .checking && status != .unsupported {
                card.padding(gap, 14)
            }
        }
        .task(id: target) { await prepare(source: src) }
        .translationTask(config) { session in
            do {
                let responses = try await session.translations(from: requests)
                var out: [Phrasebook.Phrase: String] = [:]
                for r in responses {
                    if let id = r.clientIdentifier, let p = Phrasebook.Phrase(rawValue: id) { out[p] = r.targetText }
                }
                let done = out
                await MainActor.run { finish(done, source: src, target: tgt) }
            } catch {
                await MainActor.run { status = .failed }
            }
        }
        .fullScreenCover(item: $showing) { p in
            PhraseShowView(start: p, translations: translations, languageName: languageName, hotel: hotel)
        }
    }

    private func prepare(source: String) async {
        if ScreenshotScenario.isActive {
            // The simulator can't translate: fixed sample lines, and the full-screen view when the run asks for it.
            translations = target == "ja" ? Phrasebook.sampleJapanese : [:]
            status = translations.isEmpty ? .failed : .ready
            if ScreenshotScenario.phrasebook == "large" {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                showing = .taxi
            }
            return
        }
        if let saved = Phrasebook.cached(source: source, target: target) {
            translations = saved
            status = .ready
            return
        }
        let availability = LanguageAvailability()
        let st = await availability.status(from: Locale.Language(identifier: source), to: Locale.Language(identifier: target))
        if case .unsupported = st {
            status = .unsupported
            return
        }
        status = .translating
        config = TranslationSession.Configuration(source: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
    }

    private func finish(_ out: [Phrasebook.Phrase: String], source: String, target: String) {
        translations = out
        status = out.count == Phrasebook.Phrase.allCases.count ? .ready : .failed
        if status == .ready { Phrasebook.store(out, source: source, target: target) }
    }

    private func retry() {
        status = .translating
        if config == nil {
            config = TranslationSession.Configuration(source: Locale.Language(identifier: Phrasebook.sourceLanguage()),
                                                      target: Locale.Language(identifier: target))
        } else {
            config?.invalidate()
        }
    }

    private var card: some View {
        DetailCard(title: String(localized: "Phrasebook · \(languageName)"), systemImage: "character.bubble") {
            statusLine
            VStack(spacing: 0) {
                ForEach(Phrasebook.Phrase.allCases) { p in
                    Button { showing = p } label: { row(p) }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text("Shows the phrase full screen"))
                    if p != Phrasebook.Phrase.allCases.last { Divider().overlay(Theme.hairline) }
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "building.2").foregroundStyle(Theme.muted).accessibilityHidden(true)
                TextField("Hotel or address for the taxi", text: $hotel)
                    .textContentType(.fullStreetAddress)
                    .submitLabel(.done)
                    .font(.subheadline)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Theme.ground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("Your hotel stays on this device and is shown as you typed it, for the driver to read.")
                .font(.caption2).foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch status {
        case .translating:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Translating into \(languageName) on this iPhone…").font(.footnote).foregroundStyle(Theme.muted)
            }
        case .failed:
            VStack(alignment: .leading, spacing: 6) {
                Text("\(languageName) isn't ready on this iPhone yet, so the phrases show in your language.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                Button("Try again", action: retry).font(.footnote.weight(.semibold)).frame(minHeight: 44)
            }
        default:
            Text("Translated on this iPhone. Tap a phrase to show it full screen.").font(.footnote).foregroundStyle(Theme.muted)
        }
    }

    private func row(_ p: Phrasebook.Phrase) -> some View {
        let own = p.display(hotel: hotel)
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: p.systemImage)
                .font(.body)
                .foregroundStyle(Theme.route)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let t = translations[p] {
                    Text(t).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(own).font(.caption).foregroundStyle(Theme.muted)
                } else {
                    Text(own).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(languageName).font(.caption).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
#endif

// MARK: - Show to someone

/// One phrase as large as it fits, to turn the phone around and show. Swipe for the other phrases.
struct PhraseShowView: View {
    var translations: [Phrasebook.Phrase: String]
    var languageName: String
    var hotel: String
    @State private var page: Phrasebook.Phrase
    @Environment(\.dismiss) private var dismiss

    init(start: Phrasebook.Phrase, translations: [Phrasebook.Phrase: String], languageName: String, hotel: String) {
        self.translations = translations
        self.languageName = languageName
        self.hotel = hotel
        _page = State(initialValue: start)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            TabView(selection: $page) {
                ForEach(Phrasebook.Phrase.allCases) { p in
                    phrasePage(p).tag(p)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // Our own dots: the system's white current dot disappears on the light background.
            .overlay(alignment: .bottom) { pageDots }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contrailGlass(in: Circle(), interactive: true)
            }
            .accessibilityLabel(Text("Close"))
            .padding(.trailing, 16)
            .padding(.top, 8)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .persistentSystemOverlays(.hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onAppear { ScreenshotScenario.markReady() }
    }

    /// Current phrase as a magenta bar, the others as muted dots; VoiceOver can swipe up or down on it to turn pages.
    private var pageDots: some View {
        let all: [Phrasebook.Phrase] = Phrasebook.Phrase.allCases
        let index: Int = all.firstIndex(of: page) ?? 0
        return HStack(spacing: 8) {
            ForEach(all) { p in
                Capsule()
                    .fill(p == page ? Theme.route : Theme.muted.opacity(0.5))
                    .frame(width: p == page ? 18 : 7, height: 7)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contrailAnimation(Theme.Motion.snappy, value: page)
        .padding(.bottom, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Phrase \(index + 1) of \(all.count)"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if index + 1 < all.count { page = all[index + 1] }
            case .decrement: if index > 0 { page = all[index - 1] }
            @unknown default: break
            }
        }
    }

    private func phrasePage(_ p: Phrasebook.Phrase) -> some View {
        let shown = translations[p]
        let h = hotel.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 18) {
            Spacer(minLength: 60)
            Text(shown ?? p.display(hotel: hotel))
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.3)
                .lineLimit(6)
            if p == .taxi && !h.isEmpty {
                Text(h)
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.route)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.4)
                    .lineLimit(4)
            }
            Spacer(minLength: 24)
            VStack(spacing: 4) {
                if shown != nil {
                    Text(p.display(hotel: hotel)).font(.title3).multilineTextAlignment(.center)
                    Text(languageName).font(.footnote).foregroundStyle(Theme.muted)
                } else {
                    Text("Not translated into \(languageName) yet").font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .padding(.bottom, 56)
        }
        .padding(.horizontal, 28)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Translate any text

/// Long-press to translate text from somewhere else, such as an airline's message pasted into your notes, with the
/// system translation sheet (iOS 17.4 and later).
private struct OffersTranslation: ViewModifier {
    var text: String
    @State private var presented = false

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 17.4, *) {
            content
                .contextMenu {
                    Button { presented = true } label: { Label("Translate", systemImage: "translate") }
                }
                .translationPresentation(isPresented: $presented, text: text)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// Adds "Translate" to the long-press menu of a piece of text, which opens the system translation sheet.
    func offersTranslation(_ text: String) -> some View {
        modifier(OffersTranslation(text: text))
    }
}
