import SwiftUI

/// Screenshot runs only: `-contrail.shot.widgets trip` (or `more`) opens a page that draws the trip widgets' faces
/// (Shared/WidgetFaces.swift) at Home Screen sizes over a wallpaper, with the demo flights, because the simulator's
/// screenshots can't capture a real Home Screen widget. Release builds and normal launches never show it.
private struct WidgetGalleryShot: ViewModifier {
    @EnvironmentObject var model: AppModel
    @State private var mode: String?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding(get: { mode != nil }, set: { if !$0 { mode = nil } })) {
                WidgetGalleryPage(mode: mode ?? "trip", flights: model.flights, now: .now)
            }
            .task {
                guard ScreenshotScenario.isActive, let m = UserDefaults.standard.string(forKey: "contrail.shot.widgets") else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                mode = m
            }
    }
}

extension View {
    /// The widget preview page for screenshot runs (see `WidgetGalleryShot`).
    func widgetGalleryShot() -> some View { modifier(WidgetGalleryShot()) }
}

struct WidgetGalleryPage: View {
    var mode: String
    var flights: [Flight]
    var now: Date

    /// iPhone Home Screen widget sizes (6.1-inch class), in points.
    private let small = CGSize(width: 158, height: 158)
    private let medium = CGSize(width: 338, height: 158)
    private let large = CGSize(width: 338, height: 354)

    /// The demo trip's SFO → ORD → FRA connection, so the large widget shows a connection check.
    private var day: TodayTrip.Day? {
        let mine = flights.filter { !$0.isFriend }
        let pair = mine.filter { $0.number == "HY 431" || $0.number == "HY 88" }
        return TodayTrip.day(pair.count == 2 ? pair : mine, now: now)
    }

    /// The next trip that leaves on a later day (the demo's Tokyo flight), so the countdown shows a number.
    private var countdown: TripCountdown.State? {
        let later = flights.filter { !$0.isFriend && $0.departure.best > now.addingTimeInterval(20 * 3600) }
        return TripCountdown.state(later, now: now)
    }

    private var sketch: PrintSketch? { PrintSketch.newest(flights, now: now) }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.30), Color(red: 0.36, green: 0.10, blue: 0.34)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 18) {
                if mode == "more" {
                    tile(medium) { countdownFace(wide: true) }
                    tile(medium, background: AnyView(PrintSketchFace.background(sketch))) { PrintSketchFace(sketch: sketch, wide: true) }
                    HStack(spacing: 22) {
                        tile(small, background: AnyView(PrintSketchFace.background(sketch))) { PrintSketchFace(sketch: sketch, wide: false) }
                        tile(small) { countdownFace(wide: false) }
                    }
                } else {
                    tile(large) { TodayTripFace(day: day, now: now) }
                    HStack(spacing: 22) {
                        tile(small) { countdownFace(wide: false) }
                        tile(small, background: AnyView(PrintSketchFace.background(sketch))) { PrintSketchFace(sketch: sketch, wide: false) }
                    }
                }
            }
            .padding(.top, 24)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                ScreenshotScenario.markReady()
            }
        }
    }

    @ViewBuilder private func countdownFace(wide: Bool) -> some View {
        if let s = countdown, case .countdown(let days) = s.mode {
            CountdownFace(state: s, days: days, wide: wide)
        } else {
            Text("No trip coming up").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func tile<V: View>(_ size: CGSize, background: AnyView = AnyView(WidgetPalette.bg), @ViewBuilder _ content: () -> V) -> some View {
        content()
            .padding(16)
            .frame(width: size.width, height: size.height)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
