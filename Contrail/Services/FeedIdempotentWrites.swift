import Foundation

/// Writes the outbox may repeat after a lost answer. Each carries the outbox item's id as an Idempotency-Key header,
/// so a server that keeps these keys answers a repeat with the first result instead of acting twice. The outbox also
/// looks on the server before repeating (FeedOutbox.alreadyPosted, alreadyCommented), which works with servers that
/// don't keep the keys.
protocol FlightFeedIdempotentWrites {
    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?,
                    idempotencyKey: String) async throws -> FeedPost
    func addComment(_ text: String, postID: String, idempotencyKey: String) async throws -> FeedComment
}

extension FlightFeedClient {
    static let idempotencyHeader = "Idempotency-Key"

    /// The request with an Idempotency-Key header (keys are the outbox's lower-case UUIDs; anything else is left off).
    func withIdempotencyKey(_ request: URLRequest?, key: String) -> URLRequest? {
        guard var r = request else { return nil }
        let allowed = key.count <= 64 && !key.isEmpty
            && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        if allowed { r.setValue(key, forHTTPHeaderField: Self.idempotencyHeader) }
        return r
    }
}

// MARK: - Your server

extension RemoteFlightFeedService: FlightFeedIdempotentWrites {
    private struct OutboxPostAnswer: Decodable { var post: FeedPost }
    private struct OutboxCommentAnswer: Decodable { var comment: FeedComment }
    private struct OutboxNoAnswer: Decodable {}

    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?,
                    idempotencyKey: String) async throws -> FeedPost {
        var photoID: String?
        if let jpeg {
            guard jpeg.count <= FeedRules.maxPhotoBytes else { throw FlightFeedError.photoTooLarge }
            let ticketRequest = client.uploadTicketRequest(bytes: jpeg.count, width: pixelWidth, height: pixelHeight)
            let keyed = client.withIdempotencyKey(ticketRequest, key: idempotencyKey + "-photo")
            let ticket = try await client.send(keyed, as: FeedUploadTicket.self)
            guard let put = client.uploadRequest(ticket: ticket, jpeg: jpeg) else {
                throw FlightFeedError.server(BackendError.decoding.localizedDescription)
            }
            _ = try await client.send(put, as: OutboxNoAnswer.self)
            photoID = ticket.photoId
        }
        let request = client.createPostRequest(caption: caption, photoID: photoID, flight: flight)
        let answer = try await client.send(client.withIdempotencyKey(request, key: idempotencyKey), as: OutboxPostAnswer.self)
        return answer.post
    }

    func addComment(_ text: String, postID: String, idempotencyKey: String) async throws -> FeedComment {
        let request = client.addCommentRequest(postID: postID, text: text)
        let answer = try await client.send(client.withIdempotencyKey(request, key: idempotencyKey), as: OutboxCommentAnswer.self)
        return answer.comment
    }
}

// MARK: - Made-up feed

/// The made-up feed keeps the keys it has seen, like a server that honours them would.
final class FeedLocalKeyMemo: @unchecked Sendable {
    static let shared = FeedLocalKeyMemo()

    private let lock = NSLock()
    private var posts: [String: FeedPost] = [:]
    private var comments: [String: FeedComment] = [:]

    func post(_ key: String) -> FeedPost? {
        lock.lock()
        defer { lock.unlock() }
        return posts[key]
    }

    func remember(_ post: FeedPost, key: String) {
        lock.lock()
        posts[key] = post
        lock.unlock()
    }

    func comment(_ key: String) -> FeedComment? {
        lock.lock()
        defer { lock.unlock() }
        return comments[key]
    }

    func remember(_ comment: FeedComment, key: String) {
        lock.lock()
        comments[key] = comment
        lock.unlock()
    }
}

extension LocalFlightFeedService: FlightFeedIdempotentWrites {
    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?,
                    idempotencyKey: String) async throws -> FeedPost {
        if let done = FeedLocalKeyMemo.shared.post(idempotencyKey) { return done }
        let post = try await createPost(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight)
        FeedLocalKeyMemo.shared.remember(post, key: idempotencyKey)
        return post
    }

    func addComment(_ text: String, postID: String, idempotencyKey: String) async throws -> FeedComment {
        if let done = FeedLocalKeyMemo.shared.comment(idempotencyKey) { return done }
        let comment = try await addComment(text, postID: postID)
        FeedLocalKeyMemo.shared.remember(comment, key: idempotencyKey)
        return comment
    }
}

extension FaultyFlightFeedService: FlightFeedIdempotentWrites {
    func createPost(caption: String, jpeg: Data?, pixelWidth: Int, pixelHeight: Int, flight: FeedFlightTag?,
                    idempotencyKey: String) async throws -> FeedPost {
        if scenario == .offline { throw scenario.error() }
        if let keyed = base as? FlightFeedIdempotentWrites {
            return try await keyed.createPost(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                              flight: flight, idempotencyKey: idempotencyKey)
        }
        return try await base.createPost(caption: caption, jpeg: jpeg, pixelWidth: pixelWidth, pixelHeight: pixelHeight, flight: flight)
    }

    func addComment(_ text: String, postID: String, idempotencyKey: String) async throws -> FeedComment {
        if scenario == .offline { throw scenario.error() }
        if let keyed = base as? FlightFeedIdempotentWrites {
            return try await keyed.addComment(text, postID: postID, idempotencyKey: idempotencyKey)
        }
        return try await base.addComment(text, postID: postID)
    }
}
