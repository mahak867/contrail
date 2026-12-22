import Foundation
import ImageIO
import Network
import UIKit

// Loading the flight feed's photos the way a busy feed needs:
//
//   - Memory: decoded images in an LRU by bytes (64 MB), emptied when the system is short of memory.
//   - Disk: the downloaded bytes in Caches/FeedImages (200 MB, least recently shown first out, nothing kept past two
//     weeks), keyed by photo id and variant, so the cache keeps hitting when a photo's signed URL rolls over.
//   - Downsampling: ImageIO decodes straight to the pixel size of the cell (FeedMediaRules.decodeLongSide), so a
//     2,048-pixel photo in a 1,100-pixel cell costs a quarter of the memory and no main-thread work.
//   - One download per photo: requests for the same photo share it. When every view waiting for it goes (a cell
//     scrolled away and its task was cancelled), the download is cancelled too.
//   - Prefetching: FeedImagePrefetcher fetches the next few posts' photos to disk while the person scrolls.
//   - Revalidation is never needed: a photo id's bytes never change, so the disk copy is used as long as it is kept,
//     whatever the URL's signature. (The server also sends a strong ETag and answers If-None-Match with 304.)

enum FeedImageError: Error, Equatable {
    case http(Int)
    case notAnImage
    case tooLarge
}

/// Decoded images by key, least recently used out first. Thread-safe.
final class FeedImageMemoryCache: @unchecked Sendable {
    private var lru: FeedLRU<String, UIImage>
    private let lock = NSLock()

    init(costLimit: Int) {
        lru = FeedLRU(costLimit: costLimit, countLimit: 400)
    }

    func image(for key: String) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        return lru.value(for: key)
    }

    func insert(_ image: UIImage, for key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        lock.lock()
        lru.insert(image, for: key, cost: cost)
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        lru.removeAll()
        lock.unlock()
    }
}

/// Downloaded photo bytes on disk, in the app's Caches folder (never backed up; the system may empty it).
actor FeedImageDiskCache {
    private let directory: URL
    private var approxBytes: Int?

    init(directory: URL) {
        self.directory = directory
    }

    private func fileURL(_ key: String) -> URL {
        directory.appendingPathComponent(key, isDirectory: false)
    }

    /// The bytes, marking them as just used.
    func data(for key: String) -> Data? {
        let url = fileURL(key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    func contains(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(key).path)
    }

    func store(_ data: Data, for key: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try data.write(to: fileURL(key), options: .atomic)
        } catch {
            return
        }
        if let known = approxBytes {
            approxBytes = known + data.count
            if known + data.count > FeedMediaRules.diskLimitBytes { trim(now: Date()) }
        } else {
            // First write since launch: measure, and drop anything too old or over the limit.
            trim(now: Date())
        }
    }

    /// Deletes what FeedMediaRules.diskEvictions says, and re-measures.
    func trim(now: Date) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        var entries: [FeedDiskEntry] = []
        for file in files {
            let values = try? file.resourceValues(forKeys: Set(keys))
            entries.append(FeedDiskEntry(key: file.lastPathComponent, bytes: values?.fileSize ?? 0,
                                         lastUsed: values?.contentModificationDate ?? .distantPast))
        }
        let doomed = FeedMediaRules.diskEvictions(entries, limit: FeedMediaRules.diskLimitBytes, target: FeedMediaRules.diskTargetBytes,
                                                  maxAge: FeedMediaRules.diskMaxAge, now: now)
        let doomedSet = Set(doomed)
        for key in doomed { try? FileManager.default.removeItem(at: fileURL(key)) }
        approxBytes = entries.filter { !doomedSet.contains($0.key) }.reduce(0) { $0 + $1.bytes }
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        approxBytes = 0
    }
}

/// One download per photo, shared by everyone who asks for it, cancelled when the last of them stops waiting.
actor FeedImageFetcher {
    private struct Flight {
        var task: Task<Data, Error>
        var waiters: Set<UUID>
    }

    private var flights: [String: Flight] = [:]

    func data(for url: URL, key: String, session: URLSession) async throws -> Data {
        let waiter = UUID()
        let task: Task<Data, Error>
        if var flight = flights[key] {
            flight.waiters.insert(waiter)
            flights[key] = flight
            task = flight.task
        } else {
            task = Task { try await FeedImageFetcher.download(url, session: session) }
            flights[key] = Flight(task: task, waiters: [waiter])
        }
        do {
            let data = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                Task { await self.leave(key, waiter: waiter) }
            }
            leave(key, waiter: waiter)
            return data
        } catch {
            leave(key, waiter: waiter)
            throw error
        }
    }

    /// Drops one waiter; with none left, the download stops (if it's still running) and is forgotten.
    private func leave(_ key: String, waiter: UUID) {
        guard var flight = flights[key], flight.waiters.contains(waiter) else { return }
        flight.waiters.remove(waiter)
        if flight.waiters.isEmpty {
            flight.task.cancel()
            flights[key] = nil
        } else {
            flights[key] = flight
        }
    }

    static func download(_ url: URL, session: URLSession) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("image/jpeg, image/webp, image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw FeedImageError.http(status) }
        guard data.count <= FeedMediaRules.maxDownloadBytes else { throw FeedImageError.tooLarge }
        let type = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.isEmpty || type.hasPrefix("image/") else { throw FeedImageError.notAnImage }
        return data
    }
}

final class FeedImageLoader: @unchecked Sendable {
    static let shared = FeedImageLoader()

    let memory = FeedImageMemoryCache(costLimit: FeedMediaRules.memoryLimitBytes)
    let disk: FeedImageDiskCache
    let session: URLSession
    private let fetcher = FeedImageFetcher()
    private var memoryWarning: NSObjectProtocol?

    private init() {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Our own disk cache keys by photo id, which survives the URL's signature rolling over; URLCache wouldn't.
        c.urlCache = nil
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: c)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        disk = FeedImageDiskCache(directory: caches.appendingPathComponent("FeedImages", isDirectory: true))
        let memory = self.memory
        memoryWarning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                               object: nil, queue: nil) { _ in memory.removeAll() }
    }

    static func memoryKey(_ url: URL, longSide: Int) -> String {
        "\(FeedMediaRules.cacheKey(for: url))@\(longSide)"
    }

    /// The decoded image if it is in memory already: cheap enough to call while drawing a cell.
    func cachedImage(_ url: URL, longSide: Int) -> UIImage? {
        memory.image(for: Self.memoryKey(url, longSide: longSide))
    }

    /// The photo decoded at `longSide` pixels, from memory, disk or the server. Throws CancellationError when the
    /// caller's task is cancelled (the cell went away).
    func image(_ url: URL, longSide: Int) async throws -> UIImage {
        let key = Self.memoryKey(url, longSide: longSide)
        if let hit = memory.image(for: key) { return hit }
        let data = try await bytes(url)
        try Task.checkCancellation()
        // This runs on the shared concurrency pool, never the main thread.
        guard let image = Self.downsample(data, longSide: longSide) else { throw FeedImageError.notAnImage }
        memory.insert(image, for: key)
        return image
    }

    /// The photo's bytes from disk, or downloaded (once, however many ask) and kept on disk.
    func bytes(_ url: URL) async throws -> Data {
        let key = FeedMediaRules.cacheKey(for: url)
        if let data = await disk.data(for: key) { return data }
        let data = try await fetcher.data(for: url, key: key, session: session)
        await disk.store(data, for: key)
        return data
    }

    /// Fetches to disk without decoding, for prefetching. Errors are ignored: the cell will try again.
    func warm(_ url: URL) async {
        let key = FeedMediaRules.cacheKey(for: url)
        if await disk.contains(key) { return }
        _ = try? await bytes(url)
    }

    /// Decodes straight to at most `longSide` pixels, upright, without ever holding the full-size bitmap.
    static func downsample(_ data: Data, longSide: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, longSide),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Prefetching

/// Fetches the photos of the next few posts while the person scrolls, so they are on disk by the time their cells
/// appear. The feed copy (what a phone's cell shows) always; for a post without one, the full photo only on Wi-Fi or
/// wired networks without Low Data Mode or Low Power Mode.
@MainActor
final class FeedImagePrefetcher {
    static let shared = FeedImagePrefetcher()

    private var tasks: [String: Task<Void, Never>] = [:]
    private let monitor = NWPathMonitor()
    private var roomy = false

    private init() {
        monitor.pathUpdateHandler = { path in
            let ok = path.status == .satisfied && !path.isExpensive && !path.isConstrained
            Task { @MainActor in FeedImagePrefetcher.shared.roomy = ok }
        }
        monitor.start(queue: DispatchQueue(label: "contrail.feed.prefetch.path", qos: .utility))
    }

    /// Call when the post at `index` appears. Fetches ahead and drops fetches for posts that are no longer ahead.
    func didShow(index: Int, of posts: [FeedPost], canLoad: (String) -> Bool) {
        let range = FeedMediaRules.prefetchRange(after: index, count: posts.count)
        let full = roomy && !ProcessInfo.processInfo.isLowPowerModeEnabled
        var wanted: [String: URL] = [:]
        for post in posts[range] {
            guard let photo = post.photo else { continue }
            if let thumb = photo.thumbURL, canLoad(thumb), let url = URL(string: thumb) {
                wanted[FeedMediaRules.cacheKey(for: url)] = url
            } else if full, canLoad(photo.url), let url = URL(string: photo.url) {
                wanted[FeedMediaRules.cacheKey(for: url)] = url
            }
        }
        for (key, task) in tasks where wanted[key] == nil {
            task.cancel()
            tasks[key] = nil
        }
        for (key, url) in wanted where tasks[key] == nil {
            tasks[key] = Task(priority: .utility) { [weak self] in
                await FeedImageLoader.shared.warm(url)
                self?.finished(key)
            }
        }
    }

    private func finished(_ key: String) {
        tasks[key] = nil
    }

    /// Stops every prefetch (the feed closed).
    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
