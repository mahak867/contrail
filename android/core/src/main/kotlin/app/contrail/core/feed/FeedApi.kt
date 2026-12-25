package app.contrail.core.feed

/** A feed request that didn't work. [problem] is what the screen shows; [code] is the server's own word for it. */
class FeedException(val problem: FeedProblem, val code: String? = null) : Exception(problem.message)

/** What to change on your own profile. Only the fields that are set are sent; [Avatar.Remove] clears the photo. */
data class ProfileChange(
    val displayName: String? = null,
    val bio: String? = null,
    /** Empty clears it. */
    val homeAirport: String? = null,
    val avatar: Avatar? = null,
    val isPrivate: Boolean? = null,
) {
    sealed interface Avatar {
        data class Uploaded(val photoId: String) : Avatar
        data object Remove : Avatar
    }

    val isEmpty: Boolean
        get() = displayName == null && bio == null && homeAirport == null && avatar == null && isPrivate == null
}

/**
 * Every call the feed makes. [HttpFeedApi] is a Contrail server, [SampleFeedApi] the made-up feed. A call that fails
 * throws [FeedException] and nothing else (apart from cancellation).
 */
interface FeedApi {
    /** Null when this device has no feed account yet, or one that was never given a name. */
    suspend fun account(): FeedAccount?
    suspend fun setDisplayName(name: String): FeedAccount
    suspend fun deleteAccount()

    suspend fun posts(scope: FeedScope, topic: FeedTopic?, routes: List<String>, before: String?): FeedPage
    suspend fun trending(): FeedTrending
    suspend fun post(id: String): FeedPost
    /** Sends the photo and its small copy; the answer is the id to post or to use as an avatar. */
    suspend fun uploadPhoto(photo: PreparedPhoto, key: String): String
    /** [key] makes a repeat after a lost answer safe: the server gives the first result back. */
    suspend fun createPost(caption: String, photoId: String?, flight: FeedFlightTag?, key: String): FeedPost
    suspend fun deletePost(id: String)
    suspend fun setLiked(postId: String, on: Boolean): FeedLikeResult

    suspend fun comments(postId: String, after: String?): FeedCommentPage
    suspend fun addComment(postId: String, text: String, key: String): FeedComment
    suspend fun deleteComment(id: String)

    /** [kind] is "post", "comment" or "account". */
    suspend fun report(kind: String, id: String, reason: ReportReason)
    suspend fun setFollowing(accountId: String, on: Boolean)
    suspend fun following(): List<FeedAuthor>
    suspend fun setBlocked(accountId: String, on: Boolean)
    suspend fun blocked(): List<FeedAuthor>

    suspend fun profile(accountId: String): FeedProfile
    suspend fun saveProfile(change: ProfileChange): FeedProfile
    suspend fun profilePosts(accountId: String, before: String?): FeedGridPage
    suspend fun people(accountId: String, kind: PeopleKind, after: String?): FeedPeoplePage
    suspend fun suggestions(): List<FeedPerson>

    suspend fun activity(before: String?): ActivityPage
    suspend fun unread(): ActivityUnread
    suspend fun markSeen(upTo: Long): ActivityUnread

    suspend fun makeLinkCode(): LinkCode
    suspend fun claimLinkCode(code: String, deviceName: String): FeedAccount
    suspend fun devices(): List<LinkedDevice>
    suspend fun removeDevice(id: String)

    /** True for a photo address this feed gave out itself, so nothing else is ever loaded. */
    fun ownsPhoto(url: String): Boolean
    /** The bytes of a photo that never left the device (the made-up feed's "local:" photos). */
    fun localPhoto(url: String): ByteArray? = null
}
