import Foundation
import SwiftUI
import UIKit

/// One profile screen's state: the header, the photo grid page by page, and following from it. Following goes
/// through FlightFeedStore, so the feed's Follow buttons and this screen always agree.
@MainActor
final class FeedProfileModel: ObservableObject {
    let accountID: String
    @Published private(set) var profile: FeedProfile?
    @Published private(set) var tiles: [FeedGridPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = false
    @Published private(set) var isFollowing = false
    @Published var failure: String?
    /// Why the profile itself couldn't be loaded (offline, a wait after a 429, gone): shown with Try again.
    @Published private(set) var loadFailure: FeedFailure?
    /// Whether the reader followed this account when the profile was read: the follower count moves from there.
    private var followingWhenRead = false
    private var next: String?

    init(accountID: String) {
        self.accountID = accountID
    }

    private var store: FlightFeedStore { FlightFeedStore.shared }
    private var service: FeedProfileService? { store.service as? FeedProfileService }

    /// The follower count to show: the server's, moved by one when the reader followed or unfollowed here.
    var followers: Int {
        guard let profile else { return 0 }
        return FeedProfileRules.followers(server: profile.stats.followers, wasFollowing: followingWhenRead, isFollowing: isFollowing)
    }

    func load() async {
        guard let service else {
            failure = FlightFeedError.noServer.localizedDescription
            loadFailure = .permanent(FlightFeedError.noServer.localizedDescription)
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let p = try await service.profile(accountID: accountID)
            apply(p)
            let page = try await service.profilePosts(accountID: accountID, before: nil)
            tiles = page.posts
            next = page.next
            hasMore = page.next != nil
            failure = nil
            loadFailure = nil
        } catch {
            failure = error.localizedDescription
            loadFailure = store.classify(error)
        }
    }

    /// The next page of the grid, when its last tile appears.
    func loadMore() async {
        guard let service, let cursor = next, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await service.profilePosts(accountID: accountID, before: cursor)
            let known = Set(tiles.map(\.id))
            tiles += page.posts.filter { !known.contains($0.id) }
            next = page.next
            hasMore = page.next != nil
        } catch {
            failure = error.localizedDescription
        }
    }

    func apply(_ p: FeedProfile) {
        profile = p
        followingWhenRead = p.viewer.following
        isFollowing = p.viewer.following
    }

    /// Follows or unfollows at once on screen; puts it back if the server said no.
    func setFollowing(_ on: Bool) async {
        guard let p = profile, !p.viewer.isMe else { return }
        let before = isFollowing
        isFollowing = on
        await store.setFollowing(on, p.author)
        if store.followingIDs.contains(p.id) != on {
            isFollowing = before
            failure = store.lastError
        }
    }

    func setBlocked(_ on: Bool) async {
        guard let p = profile else { return }
        if on {
            await store.block(p.author)
        } else {
            await store.unblock(p.author)
        }
        await load()
    }

    /// Saves the edit sheet: the name through the feed account (so the feed shows it at once), the rest here.
    func save(name: String?, edit: FeedProfileEdit, avatar: UIImage?) async -> Bool {
        guard let service else { return false }
        do {
            if let name, name != store.account?.displayName {
                guard await store.setDisplayName(name) else { throw FlightFeedError.nameNotAllowed }
            }
            var change = edit
            if let avatar {
                guard let encoded = FeedAvatarEncoder.jpeg(from: avatar) else { throw FlightFeedError.photoUnreadable }
                let id = try await service.uploadAvatar(jpeg: encoded.data, side: encoded.side)
                if store.mode == .local { FeedAvatarImages.shared.local = avatar }
                change.avatarPhotoID = .set(id)
            }
            let saved: FeedProfile
            if change.isEmpty {
                saved = try await service.profile(accountID: accountID)
            } else {
                saved = try await service.editProfile(change)
            }
            apply(saved)
            failure = nil
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
}

/// One followers or following list, page by page.
@MainActor
final class FeedPeopleModel: ObservableObject {
    let kind: FeedPeopleKind
    let accountID: String
    @Published private(set) var people: [FeedPerson] = []
    @Published private(set) var isLoading = false
    @Published private(set) var loaded = false
    @Published private(set) var hidden = false
    @Published var failure: String?
    private var next: String?

    init(kind: FeedPeopleKind, accountID: String) {
        self.kind = kind
        self.accountID = accountID
    }

    private var service: FeedProfileService? { FlightFeedStore.shared.service as? FeedProfileService }

    func load() async {
        guard let service else { return }
        isLoading = true
        defer {
            isLoading = false
            loaded = true
        }
        do {
            let page = try await service.people(kind, accountID: accountID, after: nil)
            people = page.accounts
            hidden = page.hidden ?? false
            next = page.next
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    func loadMore() async {
        guard let service, let cursor = next, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await service.people(kind, accountID: accountID, after: cursor)
            let known = Set(people.map(\.id))
            people += page.accounts.filter { !known.contains($0.id) }
            next = page.next
        } catch {
            failure = error.localizedDescription
        }
    }

    var hasMore: Bool { next != nil }

    /// Follows or unfollows someone in the list, and keeps their row in step.
    func setFollowing(_ on: Bool, _ person: FeedPerson) async {
        let store = FlightFeedStore.shared
        await store.setFollowing(on, person.author)
        guard let i = people.firstIndex(where: { $0.id == person.id }) else { return }
        let now = store.followingIDs.contains(person.id)
        people[i].followers = FeedProfileRules.followers(server: people[i].followers, wasFollowing: people[i].followedByMe, isFollowing: now)
        people[i].followedByMe = now
        if now != on { failure = store.lastError }
    }
}

/// Avatars picked in local mode (screenshots, UI tests), which never leave the device.
@MainActor
final class FeedAvatarImages {
    static let shared = FeedAvatarImages()
    var local: UIImage?
    private init() {}
}

/// Crops a photo to the centred square and re-encodes it as a JPEG of at most 640 by 640 pixels. Re-encoding drops
/// the original's metadata (location, camera).
enum FeedAvatarEncoder {
    static func jpeg(from image: UIImage) -> (data: Data, side: Int)? {
        guard let cg = upright(image).cgImage else { return nil }
        let crop = FeedProfileRules.avatarCrop(for: CGSize(width: cg.width, height: cg.height))
        guard crop.width > 0, let square = cg.cropping(to: crop) else { return nil }
        let side = FeedProfileRules.avatarUploadSide(crop: crop)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: side, height: side)
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: square).draw(in: CGRect(origin: .zero, size: size))
        }
        for quality in [FeedRules.jpegQuality, 0.55] {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= FeedRules.maxPhotoBytes {
                return (data, Int(side))
            }
        }
        return nil
    }

    /// The photo drawn the right way up, so the crop is taken from what the person sees.
    private static func upright(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
