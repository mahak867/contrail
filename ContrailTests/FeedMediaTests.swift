import XCTest
import CoreGraphics
import ImageIO
@testable import Contrail

private let base = URL(string: "https://contrail.example.workers.dev")!
private let identity = FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!
private let client = FlightFeedClient(baseURL: base, identity: identity)
private let photoID = "AAECAwQFBgcICQoLDA0ODw"

/// A plain image of one colour, for the pipeline tests.
private func solidImage(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    // The fill is given in the context's own sRGB space; CGColor(red:green:blue:alpha:) would be converted from
    // another RGB space and land on different pixel values.
    guard let fill = CGColor(colorSpace: space, components: [red, green, blue, 1]) else { return nil }
    ctx.setFillColor(fill)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()
}

/// The image properties ImageIO reads back from encoded bytes.
private func properties(of data: Data) -> [String: Any] {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [:] }
    return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
}

final class FeedMediaTests: XCTestCase {
    // MARK: Sizes and server limits

    func testFitsPhotosToTheLongSideWithoutEnlarging() {
        XCTAssertEqual(FeedMediaRules.fittedSize(CGSize(width: 8064, height: 6048), longSide: 2048), CGSize(width: 2048, height: 1536))
        XCTAssertEqual(FeedMediaRules.fittedSize(CGSize(width: 3024, height: 4032), longSide: 1080), CGSize(width: 810, height: 1080))
        XCTAssertEqual(FeedMediaRules.fittedSize(CGSize(width: 900, height: 600), longSide: 2048), CGSize(width: 900, height: 600))
        XCTAssertEqual(FeedMediaRules.fittedSize(CGSize(width: 900, height: 600), longSide: 0), .zero)
        XCTAssertEqual(FeedMediaRules.fittedSize(.zero, longSide: 2048), .zero)
    }

    func testStaysInsideTheServersLimits() {
        XCTAssertTrue(FeedMediaRules.fitsServer(width: 2048, height: 1536, bytes: 800_000))
        XCTAssertFalse(FeedMediaRules.fitsServer(width: 2048, height: 1536, bytes: 1_500_001))
        XCTAssertFalse(FeedMediaRules.fitsServer(width: 2048, height: 1536, bytes: 50))
        XCTAssertFalse(FeedMediaRules.fitsServer(width: 4097, height: 1000, bytes: 800_000))
        XCTAssertFalse(FeedMediaRules.fitsServer(width: 15, height: 1000, bytes: 800_000))
        XCTAssertFalse(FeedMediaRules.fitsServer(width: 4096, height: 4096, bytes: 800_000), "more pixels than the server takes")
        // A panorama is fine; a strip past 8:1 is not.
        XCTAssertTrue(FeedMediaRules.fitsServer(width: 2048, height: 384, bytes: 300_000))
        XCTAssertFalse(FeedMediaRules.fitsServer(width: 2048, height: 200, bytes: 300_000))

        XCTAssertTrue(FeedMediaRules.fitsServerThumb(width: 1080, height: 810, bytes: 150_000))
        XCTAssertFalse(FeedMediaRules.fitsServerThumb(width: 1200, height: 900, bytes: 150_000))
        XCTAssertFalse(FeedMediaRules.fitsServerThumb(width: 1080, height: 810, bytes: 250_001))
        XCTAssertFalse(FeedMediaRules.fitsServerThumb(width: 1080, height: 10, bytes: 10_000))
    }

    func testOddShapes() {
        XCTAssertFalse(FeedMediaRules.isOddShape(CGSize(width: 4000, height: 500)))
        XCTAssertTrue(FeedMediaRules.isOddShape(CGSize(width: 4000, height: 499)))
        XCTAssertTrue(FeedMediaRules.isOddShape(CGSize(width: 100, height: 900)))
        XCTAssertTrue(FeedMediaRules.isOddShape(.zero))
        XCTAssertEqual(FlightFeedError.from(status: 400, code: "odd_shape"), .photoShape)
        XCTAssertEqual(FlightFeedError.from(status: 400, code: "dimensions_mismatch"), .photoUnreadable)
    }

    // MARK: Encoding plan

    /// A fake encoder whose output size is pixels × quality ÷ `perByte`.
    private func fakeEncoder(perByte: Double) -> (CGSize, CGFloat) -> Data? {
        { size, quality in
            Data(count: Int(Double(size.width * size.height) * Double(quality) / perByte))
        }
    }

    func testStepsQualityDownUntilThePhotoFits() throws {
        // 2048 × 1536 at 0.82 is about 1.03 MB with this encoder, at 0.66 about 830 KB.
        let plan = try XCTUnwrap(FeedMediaRules.encodePlan(start: CGSize(width: 2048, height: 1536), qualities: FeedMediaRules.photoQualities,
                                                           target: 900_000, hardCap: 1_500_000, minLongSide: 640,
                                                           encode: fakeEncoder(perByte: 2.5)))
        XCTAssertEqual(plan.size, CGSize(width: 2048, height: 1536))
        XCTAssertEqual(plan.quality, 0.66)
        XCTAssertLessThanOrEqual(plan.data.count, 900_000)
    }

    func testShrinksAPhotoThatWontCompress() throws {
        // So noisy that even 0.42 is over the target at full size.
        let plan = try XCTUnwrap(FeedMediaRules.encodePlan(start: CGSize(width: 2048, height: 1536), qualities: [0.82, 0.42],
                                                           target: 400_000, hardCap: 1_500_000, minLongSide: 640,
                                                           encode: fakeEncoder(perByte: 1)))
        XCTAssertLessThan(plan.size.width, 2048)
        XCTAssertEqual(plan.size.width / plan.size.height, 2048.0 / 1536.0, accuracy: 0.01, "keeps its shape")
        XCTAssertLessThanOrEqual(plan.data.count, 400_000)
    }

    func testFallsBackToTheSmallestUnderTheHardCap() throws {
        // Never under the target, even at the smallest size, but under the hard cap.
        let plan = try XCTUnwrap(FeedMediaRules.encodePlan(start: CGSize(width: 800, height: 600), qualities: [0.8, 0.5],
                                                           target: 1_000, hardCap: 400_000, minLongSide: 640,
                                                           encode: fakeEncoder(perByte: 1)))
        XCTAssertEqual(plan.size, CGSize(width: 640, height: 480))
        XCTAssertEqual(plan.quality, 0.5)
        XCTAssertNil(FeedMediaRules.encodePlan(start: CGSize(width: 800, height: 600), qualities: [0.8], target: 1_000, hardCap: 2_000,
                                               minLongSide: 640, encode: fakeEncoder(perByte: 1)))
        XCTAssertNil(FeedMediaRules.encodePlan(start: CGSize(width: 800, height: 600), qualities: [0.8], target: 1_000, hardCap: 2_000,
                                               minLongSide: 640) { _, _ in nil })
        XCTAssertNil(FeedMediaRules.encodePlan(start: .zero, qualities: [0.8], target: 1_000, hardCap: 2_000, minLongSide: 640,
                                               encode: fakeEncoder(perByte: 1)))
    }

    // MARK: Showing photos

    func testDecodesAtTheCellsPixelSize() {
        // A 4:3 photo filling a 390 × 292.5 point cell on a 3x screen: 1170 pixels, rounded up to 1280.
        XCTAssertEqual(FeedMediaRules.decodeLongSide(frame: CGSize(width: 390, height: 292.5), screenScale: 3,
                                                     image: CGSize(width: 2048, height: 1536)), 1280)
        // Never more than the photo has.
        XCTAssertEqual(FeedMediaRules.decodeLongSide(frame: CGSize(width: 1000, height: 750), screenScale: 3,
                                                     image: CGSize(width: 2048, height: 1536)), 2048)
        // A small cell decodes small.
        XCTAssertEqual(FeedMediaRules.decodeLongSide(frame: CGSize(width: 100, height: 75), screenScale: 2,
                                                     image: CGSize(width: 2048, height: 1536)), 256)
        XCTAssertEqual(FeedMediaRules.decodeLongSide(frame: .zero, screenScale: 3, image: CGSize(width: 2048, height: 1536)), 0)
        XCTAssertEqual(FeedMediaRules.decodeLongSide(frame: CGSize(width: 100, height: 75), screenScale: 3, image: .zero), 0)
    }

    func testPicksTheFeedCopyWhenItIsSharpEnough() {
        XCTAssertEqual(FeedMediaRules.variant(forLongSide: 1080, hasThumb: true), .thumb)
        XCTAssertEqual(FeedMediaRules.variant(forLongSide: 1240, hasThumb: true), .thumb, "a little upscaling is invisible")
        XCTAssertEqual(FeedMediaRules.variant(forLongSide: 2048, hasThumb: true), .full)
        XCTAssertEqual(FeedMediaRules.variant(forLongSide: 600, hasThumb: false), .full)
        XCTAssertEqual(FeedMediaRules.variant(forLongSide: 0, hasThumb: true), .full)

        XCTAssertEqual(FeedMediaRules.sources(thumbURL: "t", fullURL: "f", longSide: 1024), ["t", "f"])
        XCTAssertEqual(FeedMediaRules.sources(thumbURL: "t", fullURL: "f", longSide: 2048), ["f", "t"])
        XCTAssertEqual(FeedMediaRules.sources(thumbURL: nil, fullURL: "f", longSide: 1024), ["f"])
        XCTAssertEqual(FeedMediaRules.sources(thumbURL: "", fullURL: "f", longSide: 1024), ["f"])
        XCTAssertEqual(FeedMediaRules.sources(thumbURL: "f", fullURL: "f", longSide: 1024), ["f"])
        XCTAssertEqual(FeedMediaRules.sources(thumbURL: "t", fullURL: "", longSide: 1024), ["t"])
    }

    // MARK: Placeholder colour

    func testPlaceholderColours() throws {
        XCTAssertEqual(FeedMediaRules.tintHex(red: 1, green: 0.5, blue: 0), "#ff8000")
        XCTAssertEqual(FeedMediaRules.tintHex(red: 2, green: -1, blue: 0.2), "#ff0033")
        let c = try XCTUnwrap(FeedMediaRules.tintComponents("#3a5f8c"))
        XCTAssertEqual(c.red, 0x3a / 255.0, accuracy: 0.0001)
        XCTAssertEqual(c.blue, 0x8c / 255.0, accuracy: 0.0001)
        for bad in [nil, "", "3a5f8c", "#3a5f8", "#3a5f8cc", "#zz5f8c"] as [String?] {
            XCTAssertNil(FeedMediaRules.tintComponents(bad), "\(bad ?? "nil")")
        }
        // Two pixels, red and blue, average to purple; the fourth byte is ignored.
        XCTAssertEqual(FeedMediaRules.averageTint(rgba: [255, 0, 0, 7, 0, 0, 255, 99]), "#800080")
        XCTAssertNil(FeedMediaRules.averageTint(rgba: []))
        XCTAssertNil(FeedMediaRules.averageTint(rgba: [1, 2, 3]))
    }

    // MARK: Location

    func testReadsOnlyARoundedPositionFromGPS() throws {
        let gps: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: 12.987654,
            kCGImagePropertyGPSLatitudeRef as String: "N",
            kCGImagePropertyGPSLongitude as String: 80.123456,
            kCGImagePropertyGPSLongitudeRef as String: "E",
            kCGImagePropertyGPSAltitude as String: 9000.0,
        ]
        XCTAssertEqual(FeedMediaRules.location(fromGPS: gps), FeedPhotoLocation(latitude: 12.9877, longitude: 80.1235))

        let southWest: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: 33.8688,
            kCGImagePropertyGPSLatitudeRef as String: "S",
            kCGImagePropertyGPSLongitude as String: 151.2093,
            kCGImagePropertyGPSLongitudeRef as String: "w",
        ]
        let loc = try XCTUnwrap(FeedMediaRules.location(fromGPS: southWest))
        XCTAssertEqual(loc, FeedPhotoLocation(latitude: -33.8688, longitude: -151.2093))

        // Written back with nothing but the position and its hemispheres.
        let written = FeedMediaRules.gpsProperties(for: loc)
        XCTAssertEqual(Set(written.keys), [kCGImagePropertyGPSLatitude as String, kCGImagePropertyGPSLatitudeRef as String,
                                           kCGImagePropertyGPSLongitude as String, kCGImagePropertyGPSLongitudeRef as String])
        XCTAssertEqual(written[kCGImagePropertyGPSLatitudeRef as String] as? String, "S")
        XCTAssertEqual(written[kCGImagePropertyGPSLongitudeRef as String] as? String, "W")
        XCTAssertEqual(FeedMediaRules.location(fromGPS: written), loc)

        XCTAssertNil(FeedMediaRules.location(fromGPS: nil))
        XCTAssertNil(FeedMediaRules.location(fromGPS: [kCGImagePropertyGPSLatitude as String: 10.0]))
        XCTAssertNil(FeedMediaRules.location(fromGPS: [kCGImagePropertyGPSLatitude as String: 95.0, kCGImagePropertyGPSLongitude as String: 10.0]))
    }

    // MARK: Caches

    func testCacheKeysSurviveTheSignatureRollingOver() {
        let a = URL(string: "https://contrail.example.workers.dev/ph/\(photoID)/thumb?exp=100&sig=aa")!
        let b = URL(string: "https://contrail.example.workers.dev/ph/\(photoID)/thumb?exp=200&sig=bb")!
        let full = URL(string: "https://contrail.example.workers.dev/ph/\(photoID)/full?exp=200&sig=bb")!
        XCTAssertEqual(FeedMediaRules.cacheKey(for: a), "\(photoID)-thumb")
        XCTAssertEqual(FeedMediaRules.cacheKey(for: a), FeedMediaRules.cacheKey(for: b))
        XCTAssertEqual(FeedMediaRules.cacheKey(for: full), "\(photoID)-full")
        // Anything else is hashed whole, so it can't collide with a photo key or escape the folder.
        let other = FeedMediaRules.cacheKey(for: URL(string: "https://example.com/../x.jpg")!)
        XCTAssertEqual(other.count, 64)
        XCTAssertFalse(other.contains("/"))
        XCTAssertEqual(FeedMediaRules.cacheKey(for: URL(string: "https://example.com/ph/short/thumb")!).count, 64)
    }

    func testDiskCacheDropsOldThenLeastRecentlyUsed() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let entries = [
            FeedDiskEntry(key: "ancient", bytes: 10, lastUsed: now.addingTimeInterval(-20 * 86400)),
            FeedDiskEntry(key: "old", bytes: 50, lastUsed: now.addingTimeInterval(-3600)),
            FeedDiskEntry(key: "middle", bytes: 50, lastUsed: now.addingTimeInterval(-60)),
            FeedDiskEntry(key: "new", bytes: 50, lastUsed: now),
        ]
        XCTAssertEqual(FeedMediaRules.diskEvictions(entries, limit: 200, target: 150, maxAge: 14 * 86400, now: now), ["ancient"])
        XCTAssertEqual(FeedMediaRules.diskEvictions(entries, limit: 120, target: 60, maxAge: 14 * 86400, now: now), ["ancient", "old", "middle"])
        XCTAssertEqual(FeedMediaRules.diskEvictions([], limit: 1, target: 0, maxAge: 1, now: now), [])
    }

    func testPrefetchesTheNextFewPosts() {
        XCTAssertEqual(FeedMediaRules.prefetchRange(after: 0, count: 20), 1..<5)
        XCTAssertEqual(FeedMediaRules.prefetchRange(after: 17, count: 20), 18..<20)
        XCTAssertTrue(FeedMediaRules.prefetchRange(after: 19, count: 20).isEmpty)
        XCTAssertTrue(FeedMediaRules.prefetchRange(after: 3, count: 0).isEmpty)
        XCTAssertEqual(FeedMediaRules.prefetchRange(after: -5, count: 3, ahead: 2), 0..<2)
    }

    func testLRUEvictsTheLeastRecentlyUsedByCost() {
        var lru = FeedLRU<String, Int>(costLimit: 100, countLimit: 3)
        lru.insert(1, for: "a", cost: 40)
        lru.insert(2, for: "b", cost: 40)
        let hit = lru.value(for: "a")  // "a" is now the most recent
        XCTAssertEqual(hit, 1)
        let evicted = lru.insert(3, for: "c", cost: 40)
        XCTAssertEqual(evicted, ["b"])
        XCTAssertNil(lru.peek("b"))
        XCTAssertEqual(lru.totalCost, 80)
        // Too big for the whole cache: not kept, nothing evicted.
        let none = lru.insert(4, for: "huge", cost: 101)
        XCTAssertEqual(none, [])
        XCTAssertNil(lru.peek("huge"))
        // The count limit evicts too.
        lru.insert(5, for: "d", cost: 1)
        let byCount = lru.insert(6, for: "e", cost: 1)
        XCTAssertEqual(byCount, ["a"])
        XCTAssertEqual(lru.count, 3)
        // Replacing a key adjusts the cost instead of counting it twice.
        lru.insert(7, for: "e", cost: 10)
        XCTAssertEqual(lru.totalCost, 40 + 1 + 10)
        lru.removeAll()
        XCTAssertEqual(lru.count, 0)
        XCTAssertEqual(lru.totalCost, 0)
    }

    // MARK: Uploads

    func testRetriesOnlyWhatIsWorthRetrying() {
        XCTAssertEqual(FeedMediaRules.retryDelay(afterAttempt: 1), 0.8, accuracy: 0.0001)
        XCTAssertEqual(FeedMediaRules.retryDelay(afterAttempt: 2), 1.6, accuracy: 0.0001)
        XCTAssertEqual(FeedMediaRules.retryDelay(afterAttempt: 10), 8)
        for status in [408, 500, 502, 503, 504] { XCTAssertTrue(FeedMediaRules.isRetryable(status: status), "\(status)") }
        for status in [200, 400, 401, 403, 404, 409, 413, 415, 429] { XCTAssertFalse(FeedMediaRules.isRetryable(status: status), "\(status)") }
    }

    func testProgressOnlyMovesForwardThroughTheSteps() {
        let steps: [(FeedMediaRules.UploadStage, Double)] = [(.ticket, 0), (.ticket, 1), (.photo, 0), (.photo, 0.5), (.photo, 1),
                                                             (.thumbnail, 0), (.thumbnail, 1), (.post, 0), (.post, 1), (.done, 0)]
        var last = -1.0
        for (stage, fraction) in steps {
            let p = FeedMediaRules.overallProgress(stage: stage, fraction: fraction)
            XCTAssertGreaterThanOrEqual(p, last)
            XCTAssertTrue((0...1).contains(p))
            last = p
        }
        XCTAssertEqual(last, 1)
        XCTAssertEqual(FeedMediaRules.overallProgress(stage: .photo, fraction: 7), FeedMediaRules.overallProgress(stage: .photo, fraction: 1))
    }

    func testTicketCarriesTheColourAndThumbnailURL() throws {
        let photo = PreparedFeedPhoto(jpeg: Data(count: 500_000), pixelWidth: 2048, pixelHeight: 1536, thumbnail: Data(count: 100_000),
                                      thumbWidth: 1080, thumbHeight: 810, tint: "#3a5f8c")
        let r = client.mediaTicketRequest(photo)
        XCTAssertEqual(r.url?.path, "/v1/social/uploads")
        let body = try XCTUnwrap(r.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["tint"] as? String, "#3a5f8c")
        XCTAssertEqual(body["width"] as? Int, 2048)
        XCTAssertEqual(body["bytes"] as? Int, 500_000)

        let json = """
        {"photoId":"\(photoID)","uploadURL":"https://contrail.example.workers.dev/v1/social/uploads/\(photoID)?exp=1&sig=ab",
         "thumbUploadURL":"https://contrail.example.workers.dev/v1/social/uploads/\(photoID)/thumb?exp=1&sig=ab","expiresAt":1000}
        """
        let ticket = try JSONDecoder().decode(FeedUploadTicket.self, from: Data(json.utf8))
        let put = try XCTUnwrap(client.thumbUploadRequest(ticket: ticket, jpeg: Data(count: 10)))
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(put.url?.path, "/v1/social/uploads/\(photoID)/thumb")

        // An older server sends no thumbnail URL; a tampered one can't send the thumbnail elsewhere.
        var old = ticket
        old.thumbUploadURL = nil
        XCTAssertNil(client.thumbUploadRequest(ticket: old, jpeg: Data(count: 10)))
        var elsewhere = ticket
        elsewhere.thumbUploadURL = "https://evil.example.com/v1/social/uploads/\(photoID)/thumb"
        XCTAssertNil(client.thumbUploadRequest(ticket: elsewhere, jpeg: Data(count: 10)))
        var otherPhoto = ticket
        otherPhoto.thumbUploadURL = "https://contrail.example.workers.dev/v1/social/uploads/BBECAwQFBgcICQoLDA0ODw/thumb"
        XCTAssertNil(client.thumbUploadRequest(ticket: otherPhoto, jpeg: Data(count: 10)))
    }

    func testJournalRemembersWhatWentUp() {
        let journal = FeedUploadJournal()
        journal.update {
            $0.photoUploaded = true
            $0.thumbDone = true
        }
        XCTAssertTrue(journal.current.photoUploaded)
        journal.reset()
        XCTAssertEqual(journal.current, FeedUploadJournal.State())
    }

    // MARK: The pipeline on real pixels

    func testPreparesASmallStrippedPhotoWithAFeedCopy() throws {
        let image = try XCTUnwrap(solidImage(width: 3000, height: 2000, red: 0.2, green: 0.4, blue: 0.8))
        let location = FeedPhotoLocation(latitude: 12.98, longitude: 80.16)
        let photo = try FeedPhotoProcessor.prepare(cgImage: image, location: location, shareLocation: false)
        XCTAssertEqual(photo.pixelWidth, 2048)
        XCTAssertEqual(photo.pixelHeight, 1365)
        XCTAssertLessThanOrEqual(photo.jpeg.count, FeedMediaRules.photoTargetBytes)
        XCTAssertEqual(photo.thumbWidth, 1080)
        XCTAssertEqual(photo.thumbHeight, 720)
        XCTAssertNotNil(photo.thumbnail)
        XCTAssertFalse(photo.sharesLocation)
        XCTAssertNil(properties(of: photo.jpeg)[kCGImagePropertyGPSDictionary as String], "no location unless asked")
        let tint = try XCTUnwrap(FeedMediaRules.tintComponents(photo.tint))
        XCTAssertEqual(tint.red, 0.2, accuracy: 0.03)
        XCTAssertEqual(tint.blue, 0.8, accuracy: 0.03)
    }

    func testSharesOnlyTheRoundedPositionWhenAsked() throws {
        let image = try XCTUnwrap(solidImage(width: 1200, height: 900, red: 0.9, green: 0.5, blue: 0.3))
        let location = FeedPhotoLocation(latitude: -33.8688, longitude: 151.2093)
        let photo = try FeedPhotoProcessor.prepare(cgImage: image, location: location, shareLocation: true)
        XCTAssertTrue(photo.sharesLocation)
        let gps = try XCTUnwrap(properties(of: photo.jpeg)[kCGImagePropertyGPSDictionary as String] as? [String: Any])
        XCTAssertEqual(FeedMediaRules.location(fromGPS: gps), location)
        XCTAssertNil(gps[kCGImagePropertyGPSAltitude as String])
        // The feed copy never carries it.
        let thumb = try XCTUnwrap(photo.thumbnail)
        XCTAssertNil(properties(of: thumb)[kCGImagePropertyGPSDictionary as String])
        // Nothing to share without a location.
        XCTAssertFalse(try FeedPhotoProcessor.prepare(cgImage: image, location: nil, shareLocation: true).sharesLocation)
    }

    func testRefusesStripsAndKeepsSmallPhotosSmall() throws {
        let strip = try XCTUnwrap(solidImage(width: 2000, height: 100, red: 0, green: 0, blue: 0))
        XCTAssertThrowsError(try FeedPhotoProcessor.prepare(cgImage: strip)) { error in
            XCTAssertEqual(error as? FlightFeedError, .photoShape)
        }
        let small = try XCTUnwrap(solidImage(width: 640, height: 480, red: 1, green: 1, blue: 1))
        let photo = try FeedPhotoProcessor.prepare(cgImage: small)
        XCTAssertEqual(photo.pixelWidth, 640)
        // The feed copy is never bigger than the photo.
        XCTAssertEqual(photo.thumbWidth, 640)
        XCTAssertEqual(photo.thumbHeight, 480)
    }
}
