import Foundation

// Posting a prepared photo (FeedMediaPipeline.swift): a signed upload ticket, the photo's bytes with upload progress,
// the app's own thumbnail, then the post. Each step that went through is written down in a FeedUploadJournal, so
// Try again carries on where the last try stopped instead of uploading the photo twice (and using up one of the
// ten unposted uploads the server allows). Network failures and 5xx answers are retried a couple of times on their
// own, with backoff (FeedMediaRules.retryDelay).

/// The steps of one post that already went through. Thread-safe; shared by the composer and the upload.
final class FeedUploadJournal: @unchecked Sendable {
    struct State: Equatable {
        var ticket: FeedUploadTicket?
        var photoUploaded = false
        var thumbDone = false
        /// The post was sent but no answer came back, so it may be up already.
        var postAttempted = false
    }

    private var state = State()
    private let lock = NSLock()

    var current: State {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func update(_ change: (inout State) -> Void) {
        lock.lock()
        change(&state)
        lock.unlock()
    }

    func reset() {
        update { $0 = State() }
    }
}

/// Posting with a prepared photo, upload progress and resumable retries. Implemented by both feed services.
protocol FlightFeedMediaService: Sendable {
    /// Uploads what `journal` says hasn't gone yet (ticket, photo, thumbnail), then posts. `progress` gets 0 to 1
    /// for the whole post. Returns nil when an earlier try had already posted it (its answer was lost on the way).
    func publish(caption: String, photo: PreparedFeedPhoto?, flight: FeedFlightTag?, journal: FeedUploadJournal,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> FeedPost?
}

/// A step that failed in a way worth trying again: no answer (status 0), or a 408 or 5xx.
struct FeedTransientError: Error, Equatable {
    var status: Int
    var code: String?

    /// What the person sees once the retries are used up.
    var final: Error {
        status == 0 ? BackendError.unreachable : FlightFeedError.from(status: status, code: code)
    }
}

// MARK: - Requests

extension FlightFeedClient {
    /// The upload ticket for a prepared photo, with its main colour.
    func mediaTicketRequest(_ photo: PreparedFeedPhoto) -> URLRequest {
        struct Body: Encodable {
            var type: String
            var bytes: Int
            var width: Int
            var height: Int
            var tint: String?
        }
        let body = Body(type: "image/jpeg", bytes: photo.jpeg.count, width: photo.pixelWidth, height: photo.pixelHeight, tint: photo.tint)
        return request("POST", "/v1/social/uploads", json: Self.encode(body))
    }

    /// The PUT of the thumbnail to the ticket's signed thumbnail URL. Nil when the server sent none (an older server)
    /// or it isn't this server's own `/v1/social/uploads/<id>/thumb`.
    func thumbUploadRequest(ticket: FeedUploadTicket, jpeg: Data) -> URLRequest? {
        guard let raw = ticket.thumbUploadURL, let url = URL(string: raw), url.path.hasSuffix("/\(ticket.photoId)/thumb") else { return nil }
        let asTicket = FeedUploadTicket(photoId: ticket.photoId, uploadURL: raw, expiresAt: ticket.expiresAt)
        return uploadRequest(ticket: asTicket, jpeg: jpeg)
    }
}

// MARK: - Sending with progress

/// Reports how much of a request's body has gone.
final class FeedUploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void

    init(_ onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}

enum FeedUploadSender {
    private struct ErrorBody: Decodable { var error: String }

    /// PUTs `body` to `request`, reporting progress. A 409 means the server has it already (an earlier try's answer
    /// was lost), which counts as done.
    static func put(_ request: URLRequest, body: Data, progress: @escaping @Sendable (Double) -> Void) async throws {
        var r = request
        r.httpBody = nil
        let data: Data, response: URLResponse
        do {
            (data, response) = try await HTTP.session.upload(for: r, from: body, delegate: FeedUploadProgressDelegate(progress))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw FeedTransientError(status: 0, code: nil)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) || status == 409 {
            progress(1)
            return
        }
        let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
        if FeedMediaRules.isRetryable(status: status) { throw FeedTransientError(status: status, code: code) }
        throw FlightFeedError.from(status: status, code: code)
    }

    /// Runs a step, trying again after a transient failure, up to FeedMediaRules.maxAttempts in all.
    static func retrying<T>(_ step: () async throws -> T) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await step()
            } catch let e as FeedTransientError {
                guard attempt < FeedMediaRules.maxAttempts else { throw e.final }
                let seconds = FeedMediaRules.retryDelay(afterAttempt: attempt)
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                attempt += 1
            }
        }
    }

    /// A JSON step through FlightFeedClient.send, with "couldn't reach the server" made retryable.
    static func json<T: Decodable>(_ client: FlightFeedClient, _ request: URLRequest?, as type: T.Type) async throws -> T {
        do {
            return try await client.send(request, as: type)
        } catch BackendError.unreachable {
            if Task.isCancelled { throw CancellationError() }
            throw FeedTransientError(status: 0, code: nil)
        }
    }
}

// MARK: - Your server

extension RemoteFlightFeedService: FlightFeedMediaService {
    private struct MediaPostBody: Decodable { var post: FeedPost }

    func publish(caption: String, photo: PreparedFeedPhoto?, flight: FeedFlightTag?, journal: FeedUploadJournal,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> FeedPost? {
        var photoID: String?
        if let photo { photoID = try await uploadPhoto(photo, journal: journal, progress: progress) }

        progress(FeedMediaRules.overallProgress(stage: .post, fraction: 0))
        let triedBefore = journal.current.postAttempted
        journal.update { $0.postAttempted = true }
        do {
            // Not retried on its own: a post whose answer was lost may be up already.
            let post = try await client.send(client.createPostRequest(caption: caption, photoID: photoID, flight: flight), as: MediaPostBody.self).post
            journal.reset()
            progress(1)
            return post
        } catch BackendError.unreachable {
            throw BackendError.unreachable
        } catch {
            // The photo is in a post already: the last try did post, and only its answer went missing.
            if triedBefore, photoID != nil, (error as? FlightFeedError) == FlightFeedError.from(status: 400, code: "bad_photo") {
                journal.reset()
                return nil
            }
            journal.update { $0.postAttempted = false }
            throw error
        }
    }

    /// The photo and its thumbnail, skipping whatever went up on an earlier try. Returns the photo id.
    private func uploadPhoto(_ photo: PreparedFeedPhoto, journal: FeedUploadJournal, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard photo.jpeg.count <= FeedRules.maxPhotoBytes,
              FeedMediaRules.fitsServer(width: photo.pixelWidth, height: photo.pixelHeight, bytes: photo.jpeg.count) else {
            throw FlightFeedError.photoTooLarge
        }
        let now = Date().timeIntervalSince1970
        // A ticket that ran out before the photo went up is no use: start again with a new one.
        if let old = journal.current.ticket, !journal.current.photoUploaded, old.expiresAt / 1000 < now + 30 { journal.reset() }

        let ticket: FeedUploadTicket
        if let existing = journal.current.ticket {
            ticket = existing
        } else {
            progress(FeedMediaRules.overallProgress(stage: .ticket, fraction: 0))
            let c = client
            ticket = try await FeedUploadSender.retrying {
                try await FeedUploadSender.json(c, c.mediaTicketRequest(photo), as: FeedUploadTicket.self)
            }
            guard FeedRules.isValidID(ticket.photoId) else { throw FlightFeedError.server(BackendError.decoding.localizedDescription) }
            journal.update { $0.ticket = ticket }
        }

        if !journal.current.photoUploaded {
            guard let put = client.uploadRequest(ticket: ticket, jpeg: photo.jpeg) else { throw FlightFeedError.server(BackendError.decoding.localizedDescription) }
            try await FeedUploadSender.retrying {
                try await FeedUploadSender.put(put, body: photo.jpeg) { f in
                    progress(FeedMediaRules.overallProgress(stage: .photo, fraction: f))
                }
            }
            journal.update { $0.photoUploaded = true }
        }

        // The thumbnail helps but isn't needed: if it fails, the server's helper (if any) makes one, or the app shows
        // the full photo. Its URL shares the photo's 15-minute signature.
        let stillSigned = ticket.expiresAt / 1000 > Date().timeIntervalSince1970 + 10
        if !journal.current.thumbDone, stillSigned, let thumb = photo.thumbnail,
           FeedMediaRules.fitsServerThumb(width: photo.thumbWidth, height: photo.thumbHeight, bytes: thumb.count),
           let put = client.thumbUploadRequest(ticket: ticket, jpeg: thumb) {
            do {
                try await FeedUploadSender.retrying {
                    try await FeedUploadSender.put(put, body: thumb) { f in
                        progress(FeedMediaRules.overallProgress(stage: .thumbnail, fraction: f))
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Left to the helper.
            }
        }
        journal.update { $0.thumbDone = true }
        return ticket.photoId
    }
}

// MARK: - Made-up feed (screenshots, UI tests)

extension LocalFlightFeedService: FlightFeedMediaService {
    func publish(caption: String, photo: PreparedFeedPhoto?, flight: FeedFlightTag?, journal: FeedUploadJournal,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> FeedPost? {
        if photo != nil {
            // A short, steady fill so the progress bar is seen working in UI tests, with no network.
            for step in 1...4 {
                try await Task.sleep(nanoseconds: 50_000_000)
                progress(FeedMediaRules.overallProgress(stage: .photo, fraction: Double(step) / 4))
            }
        }
        var post = try await createPost(caption: caption, jpeg: photo?.jpeg, pixelWidth: photo?.pixelWidth ?? 0,
                                        pixelHeight: photo?.pixelHeight ?? 0, flight: flight)
        // The placeholder colour, as the server would send it back.
        if var shown = post.photo {
            shown.tint = photo?.tint
            post.photo = shown
        }
        journal.reset()
        progress(1)
        return post
    }
}
