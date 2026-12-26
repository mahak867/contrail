import Foundation
import CoreGraphics
import CryptoKit
import ImageIO

// The flight feed's photo maths, kept pure so it is unit-tested (FeedMediaTests): how big a photo leaves the phone,
// how its JPEG quality steps down, which copy the feed loads and at what pixel size, how the image caches evict,
// and how an upload retries. The image work itself is in FeedMediaPipeline.swift and FeedImageLoader.swift.

/// Which stored copy of a feed photo to load.
enum FeedPhotoVariant: String, Equatable {
    case thumb, full
}

/// Where a photo was taken, kept only when the person chooses to share it. Rounded to about 10 metres.
struct FeedPhotoLocation: Equatable, Sendable {
    var latitude: Double
    var longitude: Double
}

/// One cached file on disk, for the eviction plan.
struct FeedDiskEntry: Equatable {
    var key: String
    var bytes: Int
    var lastUsed: Date
}

enum FeedMediaRules {
    // MARK: Server limits (backend/src/photos.ts and media.ts). The app stays strictly inside them.

    static let serverMaxPhotoBytes = 1_500_000
    static let serverMinSide = 16
    static let serverMaxSide = 4096
    static let serverMaxPixels = 4096 * 3072
    static let serverMaxThumbBytes = 250_000
    static let serverMaxThumbSide = 1080
    /// Longest-to-shortest side ratio the server takes (MAX_PHOTO_ASPECT).
    static let serverMaxAspect: CGFloat = 8

    // MARK: What the app sends

    /// Long side of the photo that is uploaded, in pixels.
    static let photoLongSide: CGFloat = 2048
    /// The JPEG's quality steps down until the photo is at most this big.
    static let photoTargetBytes = 900_000
    /// Long side of the feed-sized copy sent with it (the server's "thumb"): sharp in a full-width feed cell on a
    /// 3x phone, a fifth of the photo's weight.
    static let thumbLongSide: CGFloat = 1080
    static let thumbTargetBytes = 180_000
    static let photoQualities: [CGFloat] = [0.82, 0.74, 0.66, 0.58, 0.5, 0.42]
    static let thumbQualities: [CGFloat] = [0.72, 0.64, 0.56, 0.48, 0.4]
    /// When even the lowest quality is too big (a very noisy photo), the photo shrinks by this much and tries again,
    /// down to `minPhotoLongSide`.
    static let shrinkStep: CGFloat = 0.8
    static let minPhotoLongSide: CGFloat = 640

    /// `size` scaled so its long side is at most `longSide`, never enlarged, in whole pixels.
    static func fittedSize(_ size: CGSize, longSide: CGFloat) -> CGSize {
        guard longSide > 0 else { return .zero }
        return FeedRules.uploadSize(for: size, longSide: longSide)
    }

    /// True for a strip too long and narrow for the server (and for the feed): more than 8:1.
    static func isOddShape(_ size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return true }
        return max(size.width, size.height) / min(size.width, size.height) > serverMaxAspect
    }

    /// True when the server will take a photo of this size and weight.
    static func fitsServer(width: Int, height: Int, bytes: Int) -> Bool {
        let sides = width >= serverMinSide && height >= serverMinSide && width <= serverMaxSide && height <= serverMaxSide
        let shape = !isOddShape(CGSize(width: width, height: height))
        return sides && shape && width * height <= serverMaxPixels && bytes >= 100 && bytes <= serverMaxPhotoBytes
    }

    /// True when the server will take a thumbnail of this size and weight.
    static func fitsServerThumb(width: Int, height: Int, bytes: Int) -> Bool {
        min(width, height) >= serverMinSide && max(width, height) <= serverMaxThumbSide && bytes > 0 && bytes <= serverMaxThumbBytes
    }

    /// The result of `encodePlan`.
    struct Encoded: Equatable {
        var data: Data
        var size: CGSize
        var quality: CGFloat
    }

    /**
     Encodes at `start` with each quality in turn and keeps the first result of at most `target` bytes. When none
     fits, shrinks the long side by `shrinkStep` (keeping `start`'s shape) and tries again, down to `minLongSide`.
     If nothing ever gets under `target`, the smallest result under `hardCap` is used; nil when there is none.
     `encode` returns nil when it can't encode.
     */
    static func encodePlan(start: CGSize, qualities: [CGFloat], target: Int, hardCap: Int, minLongSide: CGFloat,
                           shrink: CGFloat = shrinkStep, encode: (CGSize, CGFloat) -> Data?) -> Encoded? {
        guard start.width > 0, start.height > 0, !qualities.isEmpty, shrink > 0, shrink < 1 else { return nil }
        var size = start
        var best: Encoded?
        while true {
            for q in qualities {
                guard let data = encode(size, q) else { continue }
                if data.count <= target { return Encoded(data: data, size: size, quality: q) }
                if data.count <= hardCap, data.count < (best?.data.count ?? Int.max) {
                    best = Encoded(data: data, size: size, quality: q)
                }
            }
            let long = max(size.width, size.height)
            guard long > minLongSide else { break }
            let next = max(minLongSide, (long * shrink).rounded(.down))
            size = fittedSize(start, longSide: next)
        }
        return best
    }

    // MARK: Showing photos

    /**
     Long side in pixels to decode a photo at so it fills a frame of `frame` points (scaled to fill, as the feed
     shows it) on a screen of `screenScale`. Rounded up to `bucket` pixels, so small layout changes reuse the same
     decoded image, and never more than the photo's own long side. 0 until the frame has a size.
     */
    static func decodeLongSide(frame: CGSize, screenScale: CGFloat, image: CGSize, bucket: CGFloat = 128) -> Int {
        guard frame.width > 0, frame.height > 0, image.width > 0, image.height > 0, bucket > 0 else { return 0 }
        let fill = max(frame.width / image.width, frame.height / image.height)
        let needed = max(image.width, image.height) * fill * max(1, screenScale)
        let bucketed = (needed / bucket).rounded(.up) * bucket
        return Int(min(bucketed, max(image.width, image.height)))
    }

    /// The copy to load for a decode of `longSide` pixels: the thumbnail when there is one and it is sharp enough
    /// (a little upscaling is invisible), otherwise the full photo.
    static func variant(forLongSide longSide: Int, hasThumb: Bool, thumbLongSide: CGFloat = FeedMediaRules.thumbLongSide) -> FeedPhotoVariant {
        hasThumb && longSide > 0 && CGFloat(longSide) <= thumbLongSide * 1.15 ? .thumb : .full
    }

    /// The URLs to try, in order, for a cell that decodes at `longSide` pixels: the copy that is sharp enough and
    /// smallest first, then the other one in case the first is gone (a thumbnail a moderator removed, a full photo
    /// that won't load). Empty strings are skipped.
    static func sources(thumbURL: String?, fullURL: String, longSide: Int) -> [String] {
        let full = fullURL.isEmpty ? nil : fullURL
        guard let thumb = thumbURL, !thumb.isEmpty, thumb != fullURL else { return full.map { [$0] } ?? [] }
        let order = variant(forLongSide: longSide, hasThumb: true) == .thumb ? [thumb, full] : [full, thumb]
        return order.compactMap { $0 }
    }

    // MARK: Placeholder colour

    /// "#rrggbb" for a colour with components from 0 to 1.
    static func tintHex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
    }

    /// The average colour of 8-bit RGBA (or RGBX) pixels as "#rrggbb", or nil when there are none. The fourth byte
    /// of each pixel is skipped.
    static func averageTint(rgba: [UInt8]) -> String? {
        let pixels = rgba.count / 4
        guard pixels > 0 else { return nil }
        var r = 0, g = 0, b = 0
        for i in 0..<pixels {
            r += Int(rgba[i * 4])
            g += Int(rgba[i * 4 + 1])
            b += Int(rgba[i * 4 + 2])
        }
        let n = Double(pixels) * 255
        return tintHex(red: Double(r) / n, green: Double(g) / n, blue: Double(b) / n)
    }

    /// The components (0 to 1) of a "#rrggbb" colour, or nil for anything else.
    static func tintComponents(_ hex: String?) -> (red: Double, green: Double, blue: Double)? {
        guard let hex, hex.count == 7, hex.hasPrefix("#"), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
    }

    // MARK: Location

    /// Where the photo was taken, from its GPS metadata, rounded to 4 decimal places (about 10 metres). Nil when there
    /// is no usable position. Altitude, heading, speed and time are never read, so they can't go with the photo.
    static func location(fromGPS gps: [String: Any]?) -> FeedPhotoLocation? {
        guard let gps,
              let lat = (gps[kCGImagePropertyGPSLatitude as String] as? NSNumber)?.doubleValue,
              let lon = (gps[kCGImagePropertyGPSLongitude as String] as? NSNumber)?.doubleValue,
              lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        let latRef = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String)?.uppercased() ?? "N"
        let lonRef = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String)?.uppercased() ?? "E"
        let signedLat = latRef == "S" ? -abs(lat) : abs(lat)
        let signedLon = lonRef == "W" ? -abs(lon) : abs(lon)
        func round4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        return FeedPhotoLocation(latitude: round4(signedLat), longitude: round4(signedLon))
    }

    /// The only GPS metadata written into a shared photo: the rounded position, nothing else.
    static func gpsProperties(for location: FeedPhotoLocation) -> [String: Any] {
        [
            kCGImagePropertyGPSLatitude as String: abs(location.latitude),
            kCGImagePropertyGPSLatitudeRef as String: location.latitude < 0 ? "S" : "N",
            kCGImagePropertyGPSLongitude as String: abs(location.longitude),
            kCGImagePropertyGPSLongitudeRef as String: location.longitude < 0 ? "W" : "E",
        ]
    }

    // MARK: Caches

    /// Cache key for a photo URL: "<photo id>-<full|thumb>" for the server's signed photo URLs, so the cache keeps
    /// hitting when the signature rolls over every few hours; SHA-256 of the URL for anything else.
    static func cacheKey(for url: URL) -> String {
        let parts = url.path.split(separator: "/").map(String.init)
        if parts.count >= 3, parts[parts.count - 3] == "ph", FeedRules.isValidID(parts[parts.count - 2]),
           let variant = FeedPhotoVariant(rawValue: parts[parts.count - 1]) {
            return "\(parts[parts.count - 2])-\(variant.rawValue)"
        }
        return Data(SHA256.hash(data: Data(url.absoluteString.utf8))).hexString
    }

    /// Bytes kept on disk, and what a clean-up brings it down to.
    static let diskLimitBytes = 200 * 1024 * 1024
    static let diskTargetBytes = 150 * 1024 * 1024
    /// Photos not shown for this long are dropped from disk whatever the total.
    static let diskMaxAge: TimeInterval = 14 * 86400
    /// Decoded images kept in memory (4 bytes a pixel).
    static let memoryLimitBytes = 64 * 1024 * 1024
    /// The largest photo the app will download.
    static let maxDownloadBytes = 6_000_000

    /// Keys to delete from the disk cache: everything older than `maxAge`, then, if the rest is still over `limit`,
    /// the least recently used until it is at most `target`.
    static func diskEvictions(_ entries: [FeedDiskEntry], limit: Int, target: Int, maxAge: TimeInterval, now: Date) -> [String] {
        var out: [String] = []
        var kept: [FeedDiskEntry] = []
        for e in entries {
            if now.timeIntervalSince(e.lastUsed) > maxAge { out.append(e.key) } else { kept.append(e) }
        }
        var total = kept.reduce(0) { $0 + $1.bytes }
        guard total > limit else { return out }
        for e in kept.sorted(by: { $0.lastUsed < $1.lastUsed }) {
            if total <= target { break }
            out.append(e.key)
            total -= e.bytes
        }
        return out
    }

    /// Indices of the posts whose photos to fetch ahead once the post at `index` has appeared.
    static func prefetchRange(after index: Int, count: Int, ahead: Int = 4) -> Range<Int> {
        let start = min(max(0, index + 1), max(0, count))
        let end = min(count, start + max(0, ahead))
        return start < end ? start..<end : start..<start
    }

    // MARK: Uploads

    /// Tries per upload step before giving up (the person can still tap Try again).
    static let maxAttempts = 3

    /// Seconds to wait before try `attempt + 1`: 0.8, 1.6, 3.2 ... at most 8.
    static func retryDelay(afterAttempt attempt: Int) -> TimeInterval {
        min(8, 0.8 * pow(2, Double(max(0, attempt - 1))))
    }

    /// HTTP answers worth trying again a moment later. 429 is not: the limits are per hour.
    static func isRetryable(status: Int) -> Bool {
        status == 408 || status == 500 || status == 502 || status == 503 || status == 504
    }

    /// The steps of posting with a photo, for one progress bar.
    enum UploadStage: Equatable {
        case ticket, photo, thumbnail, post, done
    }

    /// Progress from 0 to 1 for the whole post: the photo's bytes are most of it.
    static func overallProgress(stage: UploadStage, fraction: Double) -> Double {
        let f = min(1, max(0, fraction))
        switch stage {
        case .ticket: return 0.04 * f
        case .photo: return 0.04 + 0.84 * f
        case .thumbnail: return 0.88 + 0.06 * f
        case .post: return 0.94 + 0.06 * f
        case .done: return 1
        }
    }
}

// MARK: - A small LRU

/// A least-recently-used store with a cost limit (bytes, for images) and a count limit. Not thread-safe: wrap it.
struct FeedLRU<Key: Hashable, Value> {
    private struct Slot {
        var value: Value
        var cost: Int
        var tick: UInt64
    }

    let costLimit: Int
    let countLimit: Int
    private var slots: [Key: Slot] = [:]
    private var clock: UInt64 = 0
    private(set) var totalCost = 0

    init(costLimit: Int, countLimit: Int = .max) {
        self.costLimit = max(0, costLimit)
        self.countLimit = max(0, countLimit)
    }

    var count: Int { slots.count }

    /// The value, which also becomes the most recently used.
    mutating func value(for key: Key) -> Value? {
        guard var slot = slots[key] else { return nil }
        clock += 1
        slot.tick = clock
        slots[key] = slot
        return slot.value
    }

    /// The value without touching its place in the order.
    func peek(_ key: Key) -> Value? { slots[key]?.value }

    /// Stores a value and returns the keys evicted to make room. A value bigger than the whole limit isn't kept.
    @discardableResult
    mutating func insert(_ value: Value, for key: Key, cost: Int) -> [Key] {
        removeValue(for: key)
        let c = max(0, cost)
        guard c <= costLimit, countLimit > 0 else { return [] }
        clock += 1
        slots[key] = Slot(value: value, cost: c, tick: clock)
        totalCost += c
        var evicted: [Key] = []
        while totalCost > costLimit || slots.count > countLimit {
            guard let oldest = slots.min(by: { $0.value.tick < $1.value.tick })?.key, oldest != key else { break }
            removeValue(for: oldest)
            evicted.append(oldest)
        }
        return evicted
    }

    mutating func removeValue(for key: Key) {
        if let old = slots.removeValue(forKey: key) { totalCost -= old.cost }
    }

    mutating func removeAll() {
        slots.removeAll()
        totalCost = 0
    }
}
