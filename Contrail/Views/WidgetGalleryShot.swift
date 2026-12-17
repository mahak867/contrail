import SwiftUI

/// Screenshot runs only: `-contrail.shot.widgets trip` (or `more`) opens a page that draws the trip widgets' faces
/// (Shared/WidgetFaces.swift) at Home Screen sizes over a wallpaper, with the demo flights, because the simulator's
/// screenshots can't capture a real Home Screen widget. `lock` and `lockTrip` draw a Lock Screen mock-up instead, with
/// the trip countdown's and Today's trip's accessory faces in one colour, as the Lock Screen shows them. Release builds
/// and normal launches never show it.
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
        if mode == "lock" || mode == "lockTrip" {
            lockScreen
        } else {
            homeScreen
        }
    }

    private var homeScreen: some View {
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
        .onAppear(perform: ready)
    }

    private func ready() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            ScreenshotScenario.markReady()
        }
    }

    // MARK: Lock Screen mock-up

    /// Lock Screen accessory sizes (6.1-inch class), in points.
    private let circular = CGSize(width: 72, height: 72)
    private let rectangular = CGSize(width: 160, height: 72)

    /// The date line with the inline widget beside it, the clock, then the widget row: `lock` shows the trip
    /// countdown (circular, rectangular) beside Today's trip's circular gauge; `lockTrip` shows Today's trip
    /// (rectangular, inline) beside the countdown's rectangular face.
    private var lockScreen: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.16, blue: 0.32), Color(red: 0.30, green: 0.12, blue: 0.42),
                                    Color(red: 0.62, green: 0.26, blue: 0.36)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    Text(now.formatted(.dateTime.weekday(.abbreviated).day()))
                    lockInline
                }
                .font(.system(size: 19, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: 300)
                Text(now.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                    .font(.system(size: 96, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .padding(.bottom, 8)
                HStack(spacing: 14) { lockRow }
                    .frame(height: circular.height)
            }
            .foregroundStyle(.white)
            .saturation(0)
            .opacity(0.92)
            .padding(.top, 70)
            .frame(maxHeight: .infinity, alignment: .top)
            VStack(spacing: 6) {
                Text(mode == "lock" ? LocalizedStringKey("Trip countdown") : LocalizedStringKey("Today's trip"))
                    .font(.headline)
                Text("Lock Screen widgets").font(.subheadline).foregroundStyle(Color.white.opacity(0.7))
            }
            .foregroundStyle(.white)
            .padding(.bottom, 60)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .environment(\.colorScheme, .dark)
        .onAppear(perform: ready)
    }

    @ViewBuilder private var lockInline: some View {
        if mode == "lock", let s = countdown, case .countdown(let days) = s.mode {
            CountdownInlineFace(state: s, days: days)
        } else if let d = day {
            TodayTripInlineFace(day: d, now: now)
        }
    }

    @ViewBuilder private var lockRow: some View {
        if mode == "lock" {
            if let s = countdown, case .countdown(let days) = s.mode {
                accessory(circular, background: true) { CountdownCircularFace(state: s, days: days) }
                accessory(rectangular) { CountdownRectangularFace(state: s, days: days) }
            }
            if let d = day {
                accessory(circular) { TodayTripCircularFace(day: d, now: now) }
            }
        } else {
            if let d = day {
                accessory(rectangular) { TodayTripRectangularFace(day: d, now: now) }
            }
            if let s = countdown, case .countdown(let days) = s.mode {
                accessory(rectangular) { CountdownRectangularFace(state: s, days: days) }
            }
        }
    }

    /// One accessory face at its Lock Screen size; `background` stands in for `AccessoryWidgetBackground`.
    private func accessory<V: View>(_ size: CGSize, background: Bool = false, @ViewBuilder _ content: () -> V) -> some View {
        content()
            .frame(width: size.width, height: size.height)
            .background {
                if background { Circle().fill(Color.white.opacity(0.18)) }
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
