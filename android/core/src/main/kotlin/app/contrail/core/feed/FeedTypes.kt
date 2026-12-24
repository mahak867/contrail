package app.contrail.core.feed

import app.contrail.core.i18n.tr
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant

// What the server sends and takes (backend/src/social.ts, profiles.ts, activity.ts, ranking.ts).
// Times are milliseconds since 1970.

@Serializable
data class FeedImage(val url: String, val thumbURL: String? = null) {
    val small: String get() = thumbURL ?: url
}

@Serializable
data class FeedAuthor(val id: String, val displayName: String, val avatar: FeedImage? = null)

/** The flight a post is about. Never the seat or the booking code. */
@Serializable
data class FeedFlightTag(
    val number: String,
    val airline: String? = null,
    val from: String,
    val to: String,
    /** Local departure day, "2026-12-20". */
    val date: String = "",
    val aircraft: String? = null,
    val registration: String? = null,
)

@Serializable
data class FeedPhoto(
    val url: String,
    val thumbURL: String? = null,
    val width: Int,
    val height: Int,
    /** The photo's main colour, "#rrggbb", shown while it loads. */
    val tint: String? = null,
) {
    val feedURL: String get() = thumbURL ?: url
    /** Width over height, kept between 4:5 and 2:1 so one photo never fills the whole screen. */
    val displayAspect: Float
        get() = if (width <= 0 || height <= 0) 4f / 3f else (width.toFloat() / height).coerceIn(0.8f, 2f)
}

@Serializable
data class FeedPost(
    val id: String,
    val author: FeedAuthor,
    val caption: String = "",
    val flight: FeedFlightTag? = null,
    val photo: FeedPhoto? = null,
    val likes: Int = 0,
    val comments: Int = 0,
    val likedByMe: Boolean = false,
    val mine: Boolean = false,
    /** "visible", or "held": your own post, hidden from others until it is reviewed. */
    val status: String = "visible",
    val createdAt: Double,
) {
    val isHeld: Boolean get() = status == "held"
    val created: Instant get() = Instant.ofEpochMilli(createdAt.toLong())
}

@Serializable data class FeedPage(val posts: List<FeedPost> = emptyList(), val next: String? = null)

@Serializable
data class FeedComment(
    val id: String,
    val author: FeedAuthor,
    val text: String,
    val status: String = "visible",
    val createdAt: Double,
    val mine: Boolean = false,
    val canDelete: Boolean = false,
) {
    val created: Instant get() = Instant.ofEpochMilli(createdAt.toLong())
}

@Serializable data class FeedCommentPage(val comments: List<FeedComment> = emptyList(), val next: String? = null)
@Serializable data class FeedAccount(val id: String, val displayName: String, val createdAt: Double = 0.0)
@Serializable data class FeedLikeResult(val liked: Boolean, val likes: Int)

@Serializable
data class FeedTrending(val airports: List<FeedTrend> = emptyList(), val aircraft: List<FeedTrend> = emptyList(), val hours: Int = 24)

/** Check the field names against backend/src/ranking.ts. */
@Serializable data class FeedTrend(val key: String, val posts: Int = 0)

@Serializable
data class FeedProfileStats(
    val posts: Int = 0,
    val followers: Int = 0,
    val following: Int = 0,
    /** Null where a private profile keeps its travel counts to the people it follows. */
    val flights: Int? = null,
    val airports: Int? = null,
    val routes: Int? = null,
    val countries: Int? = null,
)

@Serializable
data class FeedViewer(
    val isMe: Boolean = false,
    val following: Boolean = false,
    val followsMe: Boolean = false,
    val blockedByMe: Boolean = false,
    val canSeeDetails: Boolean = true,
)

@Serializable
data class FeedProfile(
    val id: String,
    val displayName: String,
    val bio: String = "",
    val homeAirport: String? = null,
    val avatar: FeedImage? = null,
    val isPrivate: Boolean = false,
    val createdAt: Double = 0.0,
    val stats: FeedProfileStats = FeedProfileStats(),
    val viewer: FeedViewer = FeedViewer(),
) {
    val author: FeedAuthor get() = FeedAuthor(id, displayName, avatar)
}

@Serializable
data class FeedPerson(
    val id: String,
    val displayName: String,
    val avatar: FeedImage? = null,
    val bio: String = "",
    val homeAirport: String? = null,
    val followers: Int = 0,
    val posts: Int = 0,
    val followedByMe: Boolean = false,
    val isMe: Boolean = false,
    /** Suggested people only: home, airport, route or popular, and the airport or route behind it. */
    val reason: String? = null,
    val reasonCode: String? = null,
) {
    val author: FeedAuthor get() = FeedAuthor(id, displayName, avatar)
}

@Serializable data class FeedPeoplePage(val accounts: List<FeedPerson> = emptyList(), val next: String? = null, val hidden: Boolean = false)

@Serializable
data class FeedGridPost(
    val id: String,
    val photo: FeedPhoto? = null,
    val flight: FeedFlightTag? = null,
    val likes: Int = 0,
    val comments: Int = 0,
    val status: String = "visible",
    val createdAt: Double = 0.0,
)

@Serializable data class FeedGridPage(val posts: List<FeedGridPost> = emptyList(), val next: String? = null)

@Serializable
enum class ActivityKind {
    @SerialName("like") Like,
    @SerialName("comment") Comment,
    @SerialName("follow") Follow,
    @SerialName("mention") Mention,
}

@Serializable data class ActivityActor(val id: String, val displayName: String, val following: Boolean = false, val avatar: FeedImage? = null)
@Serializable data class ActivityPost(val id: String, val thumbURL: String? = null)

/** One line on the Activity screen; the server groups likes and follows. */
@Serializable
data class ActivityGroup(
    val key: String,
    val kind: ActivityKind,
    val actors: List<ActivityActor> = emptyList(),
    val count: Int = 1,
    val post: ActivityPost? = null,
    val text: String? = null,
    /** "comment" or "post", for a mention. */
    val mentionIn: String? = null,
    val createdAt: Double,
    val unread: Boolean = false,
    val newestId: Long = 0,
    val oldestId: Long = 0,
) {
    val created: Instant get() = Instant.ofEpochMilli(createdAt.toLong())
}

@Serializable data class ActivityPage(val groups: List<ActivityGroup> = emptyList(), val next: String? = null, val seenId: Long = 0)
@Serializable data class ActivityUnread(val unread: Int = 0, val more: Boolean = false)

/** One device signed in to this feed account (backend, feature/link-devices). */
@Serializable data class LinkedDevice(val id: String, val name: String = "", val createdAt: Double = 0.0, val current: Boolean = false)
@Serializable data class LinkCode(val code: String, val expiresAt: Double)

enum class FeedScope {
    ForYou, Following, Everyone, MyRoutes, Mine;

    val title: String
        get() = when (this) {
            ForYou -> tr("For You")
            Following -> tr("Following")
            Everyone -> tr("Everyone")
            MyRoutes -> tr("Your routes")
            Mine -> tr("Yours")
        }
}

enum class ReportReason(val wire: String) {
    Spam("spam"), Offensive("offensive"), Unsafe("unsafe"), Other("other");

    val title: String
        get() = when (this) {
            Spam -> tr("Spam or a scam")
            Offensive -> tr("Offensive or hateful")
            Unsafe -> tr("Unsafe or private information")
            Other -> tr("Something else")
        }
}

enum class PeopleKind { Followers, Following }

/** The server's limits, checked first on the device so a button can say why it's off. */
object FeedLimits {
    const val MAX_CAPTION = 500
    const val MAX_COMMENT = 300
    const val MIN_NAME = 2
    const val MAX_NAME = 30
    const val MAX_BIO = 160
}
