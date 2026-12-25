import SwiftUI
import UIKit

// A feed photo from the server, loaded the way a busy feed needs (FeedImageLoader.swift): the photo's average colour
// shows at once, then the copy that is sharp enough for the cell (usually the 1,080-pixel feed copy), decoded at the
// cell's own pixel size off the main thread. When the cell scrolls away its task is cancelled, and with it the
// download if no other cell is waiting for the same photo.

/// What one cell asks the loader for. A new value (the cell changed size) starts a new load.
struct FeedImageRequest: Equatable {
    var sources: [String]
    var longSide: Int
}

struct FeedRemoteImage: View {
    let photo: FeedPhoto
    /// Only URLs this returns true for are loaded (the server's own signed photo URLs).
    var canLoad: (String) -> Bool

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { geo in
            let request = makeRequest(for: geo.size)
            let shown: UIImage? = image ?? memoryHit(request)
            ZStack {
                FeedPhotoPlaceholder(tint: photo.tint, showsSymbol: failed)
                if let shown {
                    Image(uiImage: shown)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(Theme.Motion.resolve(.easeOut(duration: 0.25), reduceMotion: reduceMotion), value: shown != nil)
            .task(id: request) { await load(request) }
        }
    }

    private func makeRequest(for size: CGSize) -> FeedImageRequest {
        let imageSize = CGSize(width: photo.width, height: photo.height)
        let longSide = FeedMediaRules.decodeLongSide(frame: size, screenScale: displayScale, image: imageSize)
        let all = FeedMediaRules.sources(thumbURL: photo.thumbURL, fullURL: photo.url, longSide: longSide)
        return FeedImageRequest(sources: all.filter(canLoad), longSide: longSide)
    }

    /// An image already decoded at this size: shown in the first frame, with no placeholder flash on scroll-back.
    private func memoryHit(_ request: FeedImageRequest) -> UIImage? {
        guard request.longSide > 0 else { return nil }
        for source in request.sources {
            guard let url = URL(string: source) else { continue }
            if let hit = FeedImageLoader.shared.cachedImage(url, longSide: request.longSide) { return hit }
        }
        return nil
    }

    private func load(_ request: FeedImageRequest) async {
        guard request.longSide > 0 else { return }
        guard !request.sources.isEmpty else {
            failed = true
            return
        }
        for source in request.sources {
            guard let url = URL(string: source) else { continue }
            do {
                let loaded = try await FeedImageLoader.shared.image(url, longSide: request.longSide)
                image = loaded
                failed = false
                return
            } catch {
                // Scrolled away: stop quietly. Anything else: try the other copy.
                if Task.isCancelled || error is CancellationError { return }
            }
        }
        if image == nil { failed = true }
    }
}

/// What a feed photo shows before it arrives: its average colour (or the plain card tone for older photos), and a
/// photo symbol only when it couldn't be loaded.
struct FeedPhotoPlaceholder: View {
    var tint: String?
    var showsSymbol: Bool

    private var fill: Color {
        guard let c = FeedMediaRules.tintComponents(tint) else { return Theme.line.opacity(0.5) }
        return Color(red: c.red, green: c.green, blue: c.blue)
    }

    var body: some View {
        ZStack {
            Rectangle().fill(fill)
            if showsSymbol {
                Image(systemName: "photo")
                    .font(.title)
                    .foregroundStyle(Theme.muted)
            }
        }
        .accessibilityHidden(true)
    }
}
