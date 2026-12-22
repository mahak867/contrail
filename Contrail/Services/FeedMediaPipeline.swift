import Foundation
import CoreGraphics
import ImageIO

// The photo pipeline that runs on the phone before a feed photo is uploaded:
//
//   1. Decode HEIC, JPEG or PNG (anything ImageIO reads) at no more than 2,048 pixels on the long side, straight from
//      the file, so a 48-megapixel photo is never fully decoded in memory.
//   2. Turn it upright from its orientation flag.
//   3. Redraw it into a plain 8-bit sRGB bitmap on white. Only pixels survive: the location, camera, lens, dates and
//      every other piece of metadata stay behind, and transparency or wide colour can't surprise the server. The
//      one exception is the position the photo was taken at, written back (rounded, nothing else from GPS) only
//      when the person turns on "Share where it was taken" in the composer.
//   4. Encode a JPEG, stepping the quality down until it is under about 900 KB (FeedMediaRules.encodePlan).
//   5. Make a 1,080-pixel feed copy (the server's "thumb") and measure the average colour for the placeholder.
//
// All of it is plain ImageIO and Core Graphics (no UIKit), so it runs off the main thread and in unit tests.

/// A photo ready to post: everything the server is sent.
struct PreparedFeedPhoto: Equatable, Sendable {
    var jpeg: Data
    var pixelWidth: Int
    var pixelHeight: Int
    /// The thumbnail, or nil when it couldn't be made small enough (the server's helper may still make one).
    var thumbnail: Data?
    var thumbWidth: Int
    var thumbHeight: Int
    /// The photo's average colour, "#rrggbb".
    var tint: String?
    /// Where the original was taken, when its metadata said. Only written into `jpeg` when `sharesLocation`.
    var location: FeedPhotoLocation? = nil
    var sharesLocation = false
}

enum FeedPhotoProcessor {
    /// Prepares a photo off the main thread.
    static func prepareInBackground(_ data: Data, shareLocation: Bool = false) async throws -> PreparedFeedPhoto {
        try await Task.detached(priority: .userInitiated) { try FeedPhotoProcessor.prepare(data: data, shareLocation: shareLocation) }.value
    }

    /// Prepares a photo from a file's bytes (HEIC, JPEG, PNG and the rest of what ImageIO reads). The location goes
    /// with it only when `shareLocation` is true and the file has one.
    static func prepare(data: Data, shareLocation: Bool = false) throws -> PreparedFeedPhoto {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions), CGImageSourceGetCount(source) > 0 else {
            throw FlightFeedError.photoUnreadable
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(FeedMediaRules.photoLongSide),
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw FlightFeedError.photoUnreadable
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        let gps = properties?[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        let location = FeedMediaRules.location(fromGPS: gps)
        return try prepare(cgImage: decoded, location: location, shareLocation: shareLocation)
    }

    /// Prepares a photo that is already decoded and upright (the screenshot composer's drawn sky).
    static func prepare(cgImage: CGImage, location: FeedPhotoLocation? = nil, shareLocation: Bool = false) throws -> PreparedFeedPhoto {
        let source = CGSize(width: cgImage.width, height: cgImage.height)
        guard !FeedMediaRules.isOddShape(source) else { throw FlightFeedError.photoShape }
        let size = FeedMediaRules.fittedSize(source, longSide: FeedMediaRules.photoLongSide)
        guard Int(min(size.width, size.height)) >= FeedMediaRules.serverMinSide else { throw FlightFeedError.photoUnreadable }
        guard let base = redraw(cgImage, to: size) else { throw FlightFeedError.photoUnreadable }
        let gps: [String: Any]? = shareLocation ? location.map { FeedMediaRules.gpsProperties(for: $0) } : nil

        // Shrunk copies are made only for a photo that won't compress (rare), and kept while its qualities are tried.
        var shrunk: (size: CGSize, image: CGImage)?
        let plan = FeedMediaRules.encodePlan(start: size, qualities: FeedMediaRules.photoQualities, target: FeedMediaRules.photoTargetBytes,
                                             hardCap: FeedMediaRules.serverMaxPhotoBytes, minLongSide: FeedMediaRules.minPhotoLongSide) { target, quality in
            if target == size { return jpeg(base, quality: quality, gps: gps) }
            if shrunk?.size != target, let image = redraw(base, to: target) { shrunk = (target, image) }
            guard let image = shrunk?.image else { return nil }
            return jpeg(image, quality: quality, gps: gps)
        }
        guard let plan else { throw FlightFeedError.photoTooLarge }
        let width = Int(plan.size.width), height = Int(plan.size.height)
        guard FeedMediaRules.fitsServer(width: width, height: height, bytes: plan.data.count) else { throw FlightFeedError.photoTooLarge }

        // The feed copy never carries the location, even when the photo does.
        let thumb = thumbnail(of: base, within: plan.size)
        var prepared = PreparedFeedPhoto(jpeg: plan.data, pixelWidth: width, pixelHeight: height,
                                         thumbnail: thumb?.data, thumbWidth: Int(thumb?.size.width ?? 0), thumbHeight: Int(thumb?.size.height ?? 0),
                                         tint: averageColour(of: thumb?.image ?? base))
        prepared.location = location
        prepared.sharesLocation = shareLocation && location != nil
        return prepared
    }

    /// The feed copy, or nil when it can't be made within the server's limits. Never bigger than the photo that is
    /// sent (`within`), which is smaller than `image` only for a photo that wouldn't compress.
    private static func thumbnail(of image: CGImage, within limit: CGSize) -> (data: Data, size: CGSize, image: CGImage)? {
        let longSide = min(FeedMediaRules.thumbLongSide, max(limit.width, limit.height))
        let size = FeedMediaRules.fittedSize(CGSize(width: image.width, height: image.height), longSide: longSide)
        guard let small = redraw(image, to: size) else { return nil }
        // The first quality under the target; failing that, the last one the server still takes.
        var fallback: Data?
        for quality in FeedMediaRules.thumbQualities {
            guard let data = jpeg(small, quality: quality),
                  FeedMediaRules.fitsServerThumb(width: small.width, height: small.height, bytes: data.count) else { continue }
            if data.count <= FeedMediaRules.thumbTargetBytes { return (data, size, small) }
            fallback = data
        }
        guard let data = fallback else { return nil }
        return (data, size, small)
    }

    /// The image drawn into an opaque 8-bit sRGB bitmap of `size` pixels, on white (for transparent PNGs).
    static func redraw(_ image: CGImage, to size: CGSize) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// A baseline JPEG with nothing but the pixels: no EXIF or TIFF dictionaries are given, so none are written, and
    /// GPS only when `gps` is given (the rounded position from FeedMediaRules.gpsProperties).
    static func jpeg(_ image: CGImage, quality: CGFloat, gps: [String: Any]? = nil) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let gps { props[kCGImagePropertyGPSDictionary] = gps }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// The average colour: the image drawn down to 8 by 8 pixels, then those 64 averaged (FeedMediaRules.averageTint).
    /// Drawing straight to one pixel would sample a few pixels rather than average them all.
    static func averageColour(of image: CGImage) -> String? {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        return FeedMediaRules.averageTint(rgba: pixels)
    }
}
