package app.contrail.core.feed

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.emptyFlow

/** Why something from the feed didn't work, in the terms a screen needs. [message] is ready to show. */
data class FeedProblem(val kind: Kind, val message: String, val retryAfterSeconds: Int? = null) {
    enum class Kind { Offline, RateLimited, Refused, NotFound, SignedOut, Suspended, Server }
}

/** Is there a feed to show at all? */
enum class FeedAvailability { NotConfigured, Checking, Ready, TurnedOff, Sample }

/** One list on screen. [items] stay visible while [loading] or after a [problem]; [stale] says they are saved ones. */
data class Listing<T>(
    val items: List<T> = emptyList(),
    val loading: Boolean = false,
    val loadingMore: Boolean = false,
    val loaded: Boolean = false,
    val hasMore: Boolean = false,
    val stale: Boolean = false,
    val problem: FeedProblem? = null,
)

/** A post or comment written here that hasn't reached the server yet. */
data class PendingPost(
    val id: String,
    val caption: String,
    val flight: FeedFlightTag?,
    /** `pending:<id>`, readable through the app's photo loader. Null for a post with words only. */
    val photo: FeedPhoto?,
    val createdAt: Double,
    val state: State,
    val problem: String? = null,
) {
    enum class State { Waiting, Sending, Failed }
}

data class FeedState(
    val availability: FeedAvailability = FeedAvailability.Checking,
    val online: Boolean = true,
    val account: FeedAccount? = null,
    val agreedToRules: Boolean = false,
    val scope: FeedScope = FeedScope.ForYou,
    /** An airport ("DEL") or aircraft family ("A350") picked from Trending; For You only. */
    val topic: FeedTopic? = null,
    val posts: Listing<FeedPost> = Listing(),
    val pending: List<PendingPost> = emptyList(),
    val trending: FeedTrending = FeedTrending(),
    val followingIds: Set<String> = emptySet(),
    val unread: ActivityUnread = ActivityUnread(),
    /** Suggested people, shown when Following is empty. */
    val suggestions: List<FeedPerson> = emptyList(),
)

data class FeedTopic(val kind: Kind, val key: String) {
    enum class Kind { Airport, Aircraft }
}

data class CommentsState(
    val post: FeedPost? = null,
    val comments: Listing<FeedComment> = Listing(),
    val sending: Boolean = false,
    /** Set when the last comment couldn't be sent; the text is kept by the screen. */
    val sendProblem: FeedProblem? = null,
)

data class ProfileState(
    val profile: FeedProfile? = null,
    val loading: Boolean = false,
    val problem: FeedProblem? = null,
    val posts: Listing<FeedGridPost> = Listing(),
)

data class ActivityState(val groups: Listing<ActivityGroup> = Listing())

data class NewPost(
    val caption: String,
    /** A prepared JPEG: upright, at most 2,048 pixels on the long side, no location or camera details. */
    val photo: PreparedPhoto?,
    val flight: FeedFlightTag?,
)

class PreparedPhoto(val jpeg: ByteArray, val width: Int, val height: Int, val thumb: ByteArray?, val tint: String?)

data class ProfileEdit(
    val displayName: String? = null,
    val bio: String? = null,
    /** Empty clears it, null leaves it. */
    val homeAirport: String? = null,
    val avatar: PreparedPhoto? = null,
    val removeAvatar: Boolean = false,
    val isPrivate: Boolean? = null,
)

/** The answer to an action: null means it worked. */
typealias Outcome = FeedProblem?

/**
 * Everything the feed screens read and do. `FeedStore` is the real one, on the server or on sample posts;
 * screens never see which. Flows for one post, person or list start loading when first asked for.
 */
interface FeedModel {
    val state: StateFlow<FeedState>

    /**
     * Something that was put back on screen because it didn't go through (a like, say), for a short message.
     * [FeedProblem.Kind.SignedOut] means the person has to pick a name or agree to the rules first.
     */
    val notices: Flow<FeedProblem> get() = emptyFlow()

    fun setScope(scope: FeedScope)
    fun setTopic(topic: FeedTopic?)
    fun refresh()
    fun loadMore()
    /** Routes of your own flights, for Your routes and for suggestions. */
    fun setMyRoutes(routes: List<String>)

    fun toggleLike(postId: String)
    suspend fun deletePost(postId: String): Outcome
    suspend fun report(kind: String, id: String, reason: ReportReason): Outcome
    suspend fun setFollowing(accountId: String, on: Boolean): Outcome
    suspend fun setBlocked(accountId: String, on: Boolean): Outcome
    suspend fun blocked(): List<FeedPerson>

    /** Queued on the device first, so it survives a lost connection or the app closing. */
    fun submit(post: NewPost)
    fun retryPending(id: String)
    fun discardPending(id: String)

    fun comments(postId: String): StateFlow<CommentsState>
    fun loadMoreComments(postId: String)
    suspend fun addComment(postId: String, text: String): Outcome
    suspend fun deleteComment(postId: String, commentId: String): Outcome

    /** `accountId` "me" is your own profile. */
    fun profile(accountId: String): StateFlow<ProfileState>
    fun refreshProfile(accountId: String)
    fun loadMoreProfilePosts(accountId: String)
    fun people(accountId: String, kind: PeopleKind): StateFlow<Listing<FeedPerson>>
    fun loadMorePeople(accountId: String, kind: PeopleKind)
    suspend fun saveProfile(edit: ProfileEdit): Outcome

    fun activity(): StateFlow<ActivityState>
    fun loadMoreActivity()
    fun markActivitySeen()

    fun agreeToRules()
    suspend fun setDisplayName(name: String): Outcome
    suspend fun deleteAccount(): Outcome

    /** Linking: this device shows a code, or joins the account another device showed a code for. */
    suspend fun makeLinkCode(): Result<LinkCode>
    suspend fun claimLinkCode(code: String, deviceName: String): Outcome
    suspend fun linkedDevices(): Result<List<LinkedDevice>>
    suspend fun removeDevice(id: String): Outcome
}
