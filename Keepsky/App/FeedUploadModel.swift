import Foundation
import SwiftUI
import UIKit

/// The composer's photo and its upload: prepares the chosen photo off the main thread (FeedMediaPipeline.swift),
/// keeps the original so "Share where it was taken" can be turned on or off without choosing it again, and posts
/// through FlightFeedMediaService with progress. A post refused for what it is (words not allowed, say) keeps its
/// FeedUploadJournal, so tapping Post again carries on from the step that failed instead of uploading the photo
/// twice. A post made offline, or one the connection drops, goes into the outbox (FeedOutboxCenter) like any other
/// and goes up by itself later, so the composer can close.
@MainActor
final class FeedUploadModel: ObservableObject {
    @Published private(set) var prepared: PreparedFeedPhoto?
    @Published private(set) var preview: UIImage?
    @Published private(set) var isPreparing = false
    @Published private(set) var isPosting = false
    /// 0 to 1 for the whole post while it is being sent.
    @Published private(set) var progress: Double = 0
    @Published private(set) var shareLocation = false

    /// The file as picked, kept only while the composer is open.
    private var original: Data?
    private let journal = FeedUploadJournal()

    var hasPhoto: Bool { prepared != nil }
    /// True when the picked photo has a location that could be shared.
    var canShareLocation: Bool { prepared?.location != nil }

    /// Prepares a photo picked from the library. Throws the reason it can't be posted.
    func choose(data: Data) async throws {
        isPreparing = true
        defer { isPreparing = false }
        let photo = try await FeedPhotoProcessor.prepareInBackground(data, shareLocation: false)
        original = data
        shareLocation = false
        apply(photo)
    }

    /// Prepares an image drawn in the app (the screenshot composer). It has no location.
    func use(cgImage: CGImage) throws {
        let photo = try FeedPhotoProcessor.prepare(cgImage: cgImage)
        original = nil
        shareLocation = false
        apply(photo)
    }

    /// Turns the photo's location on or off. The photo is prepared again from the original, because the location
    /// is written into the JPEG itself; the feed copy never carries it.
    func setShareLocation(_ on: Bool) async {
        guard on != shareLocation, let original, canShareLocation else { return }
        shareLocation = on
        isPreparing = true
        defer { isPreparing = false }
        do {
            let photo = try await FeedPhotoProcessor.prepareInBackground(original, shareLocation: on)
            // The switch may have moved again while this was running.
            if photo.sharesLocation == shareLocation { apply(photo) }
        } catch {
            shareLocation = false
        }
    }

    func clear() {
        original = nil
        prepared = nil
        preview = nil
        shareLocation = false
        journal.reset()
    }

    /// Posts with the prepared photo (if any) and puts the post at the top of the feed. When an earlier try had
    /// already posted it (only its answer was lost), the feed is refreshed instead, so it shows once.
    func post(caption: String, flight: FeedFlightTag?, store: FlightFeedStore, routes: [String]) async throws {
        isPosting = true
        progress = 0
        defer { isPosting = false }
        let photo = prepared
        // Offline, told to wait, or behind posts already waiting: the store puts it in the outbox.
        guard let media = store.service as? any FlightFeedMediaService, !store.newPostWaits else {
            try await store.createPost(caption: caption, jpeg: photo?.jpeg, pixelWidth: photo?.pixelWidth ?? 0,
                                       pixelHeight: photo?.pixelHeight ?? 0, flight: flight)
            progress = 1
            return
        }
        let post: FeedPost?
        do {
            post = try await media.publish(caption: caption, photo: photo, flight: flight, journal: journal) { value in
                Task { @MainActor [weak self] in self?.advance(to: value) }
            }
        } catch {
            // Refused for what it is (words not allowed, say): the composer stays open with the reason.
            guard store.classify(error).queuesForLater else { throw error }
            try store.queueUnsentPost(caption: caption, jpeg: photo?.jpeg, pixelWidth: photo?.pixelWidth ?? 0,
                                      pixelHeight: photo?.pixelHeight ?? 0, flight: flight,
                                      alreadyTried: journal.current.postAttempted)
            journal.reset()
            progress = 1
            return
        }
        progress = 1
        if let post {
            store.didPublish(post, localImage: photo?.jpeg)
        } else {
            await store.refresh(routes: routes)
        }
    }

    /// Progress only moves forward, so late updates from a retried step can't make the bar jump back.
    private func advance(to value: Double) {
        guard isPosting else { return }
        progress = max(progress, min(1, value))
    }

    private func apply(_ photo: PreparedFeedPhoto) {
        // A different photo (or the same one with or without its location) is a new upload.
        if photo.jpeg != prepared?.jpeg { journal.reset() }
        prepared = photo
        preview = UIImage(data: photo.thumbnail ?? photo.jpeg)
    }
}
