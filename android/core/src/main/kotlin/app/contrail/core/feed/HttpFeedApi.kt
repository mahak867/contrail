package app.contrail.core.feed

import app.contrail.core.feed.FeedProblem.Kind
import app.contrail.core.model.ContrailJson
import app.contrail.core.store.Clock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.serializer
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.io.InterruptedIOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * The feed on a Contrail server (backend/README.md, "Feed API"). The key goes only to [baseUrl]'s own origin:
 * redirects are never followed and an upload address on another host is refused. Nothing here logs.
 */
class HttpFeedApi(
    baseUrl: String,
    private val token: () -> String,
    client: OkHttpClient,
    private val clock: Clock = Clock.system,
) : FeedApi {
    private val base: HttpUrl = requireNotNull(FeedServer.parse(baseUrl)) { "Not a server address" }
    private val http = client.newBuilder()
        .followRedirects(false).followSslRedirects(false).cache(null)
        .callTimeout(20, TimeUnit.SECONDS).build()
    /** A photo on a slow phone connection needs longer than a list does. */
    private val uploads = http.newBuilder().callTimeout(120, TimeUnit.SECONDS).writeTimeout(60, TimeUnit.SECONDS).build()

    override suspend fun account(): FeedAccount? = try {
        get<AccountAnswer>("social/me").account.takeIf { it.displayName.isNotBlank() }
    } catch (e: FeedException) {
        if (e.code == "no_account") null else throw e
    }

    override suspend fun setDisplayName(name: String): FeedAccount =
        send<AccountAnswer>("PUT", "social/me") { put("displayName", name) }.account

    override suspend fun deleteAccount() = run("DELETE", "social/me")

    override suspend fun posts(scope: FeedScope, topic: FeedTopic?, routes: List<String>, before: String?): FeedPage {
        if (scope == FeedScope.MyRoutes && routes.isEmpty()) return FeedPage()
        return get("social/posts") {
            addQueryParameter("scope", when (scope) {
                FeedScope.ForYou -> "foryou"
                FeedScope.Following -> "following"
                FeedScope.Mine -> "mine"
                FeedScope.Everyone, FeedScope.MyRoutes -> "all"
            })
            if (scope == FeedScope.ForYou && topic != null) {
                addQueryParameter(if (topic.kind == FeedTopic.Kind.Airport) "airport" else "aircraft", topic.key)
            }
            if (scope == FeedScope.MyRoutes) addQueryParameter("routes", routes.take(FeedRules.MAX_ROUTES).joinToString(","))
            before?.let { addQueryParameter("before", it) }
            addQueryParameter("limit", "20")
        }
    }

    override suspend fun trending(): FeedTrending = get("social/trending")
    override suspend fun post(id: String): FeedPost = get<PostAnswer>("social/posts/${path(id)}").post

    override suspend fun uploadPhoto(photo: PreparedPhoto, key: String): String {
        PhotoRules.problem(photo.width, photo.height, photo.jpeg.size)?.let { throw FeedException(it) }
        val ticket = send<Ticket>("POST", "social/uploads", key) {
            put("type", "image/jpeg")
            put("bytes", photo.jpeg.size)
            put("width", photo.width)
            put("height", photo.height)
            photo.tint?.let { put("tint", it) }
        }
        val full = uploadUrl(ticket.uploadURL) ?: throw FeedException(FeedProblems.unreadable)
        try {
            putJpeg(full, photo.jpeg)
        } catch (e: FeedException) {
            when {
                // The bytes are in already: only the last try's answer was lost.
                e.code == "already_uploaded" -> Unit
                // The address ran out or was cleaned up meanwhile. A new try gets a new one.
                e.code == "bad_signature" || e.problem.kind == Kind.NotFound -> throw FeedException(FeedProblems.unreachable, e.code)
                else -> throw e
            }
        }
        val small = photo.thumb?.takeIf { it.size <= PhotoRules.MAX_THUMB_BYTES }
        val smallUrl = ticket.thumbUploadURL?.let(::uploadUrl)
        if (small != null && smallUrl != null) {
            // The small copy only saves data. Without it the app shows the full photo.
            try { putJpeg(smallUrl, small) } catch (_: FeedException) { }
        }
        return ticket.photoId
    }

    override suspend fun createPost(caption: String, photoId: String?, flight: FeedFlightTag?, key: String): FeedPost =
        send<PostAnswer>("POST", "social/posts", key) {
            put("caption", caption)
            photoId?.let { put("photoId", it) }
            flight?.let { put("flight", ContrailJson.encodeToJsonElement(it)) }
        }.post

    override suspend fun deletePost(id: String) = run("DELETE", "social/posts/${path(id)}")

    override suspend fun setLiked(postId: String, on: Boolean): FeedLikeResult =
        send(if (on) "PUT" else "DELETE", "social/posts/${path(postId)}/like")

    override suspend fun comments(postId: String, after: String?): FeedCommentPage =
        get("social/posts/${path(postId)}/comments") { after?.let { addQueryParameter("after", it) } }

    override suspend fun addComment(postId: String, text: String, key: String): FeedComment =
        send<CommentAnswer>("POST", "social/posts/${path(postId)}/comments", key) { put("text", text) }.comment

    override suspend fun deleteComment(id: String) = run("DELETE", "social/comments/${path(id)}")

    override suspend fun report(kind: String, id: String, reason: ReportReason) = run("POST", "social/reports") {
        put("kind", kind)
        put("id", id)
        put("reason", reason.wire)
    }

    override suspend fun setFollowing(accountId: String, on: Boolean) = run(if (on) "PUT" else "DELETE", "social/follows/${path(accountId)}")
    override suspend fun following(): List<FeedAuthor> = get<Authors>("social/follows").accounts
    override suspend fun setBlocked(accountId: String, on: Boolean) = run(if (on) "PUT" else "DELETE", "social/blocks/${path(accountId)}")
    override suspend fun blocked(): List<FeedAuthor> = get<Authors>("social/blocks").accounts

    override suspend fun profile(accountId: String): FeedProfile = get<ProfileAnswer>("social/profiles/${path(accountId)}").profile

    override suspend fun saveProfile(change: ProfileChange): FeedProfile = send<ProfileAnswer>("PUT", "social/me/profile") {
        change.displayName?.let { put("displayName", it) }
        change.bio?.let { put("bio", it) }
        change.homeAirport?.let { put("homeAirport", it) }
        when (val avatar = change.avatar) {
            is ProfileChange.Avatar.Uploaded -> put("avatarPhotoId", avatar.photoId)
            ProfileChange.Avatar.Remove -> put("avatarPhotoId", JsonNull)
            null -> Unit
        }
        change.isPrivate?.let { put("isPrivate", it) }
    }.profile

    override suspend fun profilePosts(accountId: String, before: String?): FeedGridPage =
        get("social/profiles/${path(accountId)}/posts") { before?.let { addQueryParameter("before", it) } }

    override suspend fun people(accountId: String, kind: PeopleKind, after: String?): FeedPeoplePage {
        val list = if (kind == PeopleKind.Followers) "followers" else "following"
        return get("social/profiles/${path(accountId)}/$list") { after?.let { addQueryParameter("after", it) } }
    }

    override suspend fun suggestions(): List<FeedPerson> = get<FeedPeoplePage>("social/profiles/suggested").accounts

    override suspend fun activity(before: String?): ActivityPage {
        val page = get<JsonObject>("social/activity") { before?.let { addQueryParameter("before", it) } }
        // A kind of activity added to the server later is left out instead of failing the whole page.
        val groups = (page["groups"] as? JsonArray).orEmpty()
            .mapNotNull { runCatching { ContrailJson.decodeFromJsonElement<ActivityGroup>(it) }.getOrNull() }
        return ActivityPage(groups, page["next"]?.jsonPrimitive?.contentOrNull, page["seenId"]?.jsonPrimitive?.longOrNull ?: 0)
    }

    override suspend fun unread(): ActivityUnread = get("social/activity/unread")
    override suspend fun markSeen(upTo: Long): ActivityUnread = send("POST", "social/activity/seen") { put("upTo", upTo) }

    override suspend fun makeLinkCode(): LinkCode = send("POST", "social/links") {}

    override suspend fun claimLinkCode(code: String, deviceName: String): FeedAccount = try {
        send<AccountAnswer>("POST", "social/links/claim") {
            put("code", code)
            put("name", deviceName)
        }.account
    } catch (e: FeedException) {
        // Whatever the server calls a wrong, used or old code, the answer for the person is the same.
        val aboutTheCode = e.code != "no_account" && (e.problem.kind == Kind.Refused || e.problem.kind == Kind.NotFound)
        throw if (aboutTheCode) FeedException(FeedProblems.badLinkCode, e.code) else e
    }

    override suspend fun devices(): List<LinkedDevice> = get<Devices>("social/links").all
    override suspend fun removeDevice(id: String) = run("DELETE", "social/links/${path(id)}")

    /** Photos come from the server's own signed addresses only. */
    override fun ownsPhoto(url: String): Boolean {
        val u = url.toHttpUrlOrNull() ?: return false
        return FeedServer.sameOrigin(u, base) && u.encodedPath.startsWith("/ph/")
    }

    // Requests

    private suspend inline fun <reified T> get(path: String, noinline query: HttpUrl.Builder.() -> Unit = {}): T =
        decode(execute(http, request("GET", path, query = query)), serializer())

    private suspend inline fun <reified T> send(
        method: String, path: String, key: String? = null, noinline body: (JsonObjectBuilder.() -> Unit)? = null,
    ): T = decode(execute(http, request(method, path, key, body)), serializer())

    private suspend fun run(method: String, path: String, body: (JsonObjectBuilder.() -> Unit)? = null) {
        execute(http, request(method, path, null, body))
    }

    private fun request(
        method: String, path: String, key: String? = null, body: (JsonObjectBuilder.() -> Unit)? = null, query: HttpUrl.Builder.() -> Unit = {},
    ): Request {
        val json = body?.let { buildJsonObject(it).toString().toRequestBody(JSON) }
        val payload = json ?: if (method == "PUT" || method == "POST") EMPTY else null
        return authorized(base.newBuilder().addPathSegments("v1/$path").apply(query).build())
            .apply { if (key != null) header("Idempotency-Key", key) }
            .method(method, payload)
            .build()
    }

    private fun authorized(url: HttpUrl): Request.Builder {
        check(FeedServer.sameOrigin(url, base))
        return Request.Builder().url(url)
            .header("Authorization", "Bearer ${token()}")
            .header("Accept", "application/json")
            .header("User-Agent", "Contrail-Android/1.0")
    }

    private suspend fun putJpeg(url: HttpUrl, bytes: ByteArray) {
        execute(uploads, authorized(url).put(bytes.toRequestBody(JPEG)).build())
    }

    /** The signed upload address, or null unless it is on this same server. */
    private fun uploadUrl(raw: String): HttpUrl? = raw.toHttpUrlOrNull()
        ?.takeIf { FeedServer.sameOrigin(it, base) && it.encodedPath.contains("/v1/social/uploads/") }

    /** An id from the server, before it goes into an address. */
    private fun path(id: String): String =
        if (ID.matches(id)) id else throw FeedException(FeedProblems.postGone)

    private suspend fun execute(client: OkHttpClient, request: Request): String {
        val (status, retryAfter, text) = try {
            client.newCall(request).answer()
        } catch (e: InterruptedIOException) {
            throw FeedException(FeedProblems.timedOut)
        } catch (e: IOException) {
            throw FeedException(FeedProblems.offline)
        }
        if (status in 200..299) return text
        val code = runCatching { ContrailJson.decodeFromString<ErrorAnswer>(text).error }.getOrNull()
        throw FeedException(FeedProblems.of(status, code, retryAfter, clock.now()), code)
    }

    private fun <T> decode(text: String, type: KSerializer<T>): T = try {
        ContrailJson.decodeFromString(type, text)
    } catch (e: IllegalArgumentException) {
        throw FeedException(FeedProblems.unreadable)
    }

    private data class Answer(val status: Int, val retryAfter: String?, val body: String)

    private suspend fun Call.answer(): Answer = suspendCancellableCoroutine { waiting ->
        waiting.invokeOnCancellation { cancel() }
        enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                if (!waiting.isCancelled) waiting.resumeWithException(e)
            }

            override fun onResponse(call: Call, response: Response) {
                val answer = try {
                    response.use { Answer(it.code, it.header("Retry-After"), it.body?.string().orEmpty()) }
                } catch (e: IOException) {
                    return onFailure(call, e)
                }
                waiting.resume(answer)
            }
        })
    }

    @Serializable private data class ErrorAnswer(val error: String? = null)
    @Serializable private data class AccountAnswer(val account: FeedAccount)
    @Serializable private data class PostAnswer(val post: FeedPost)
    @Serializable private data class CommentAnswer(val comment: FeedComment)
    @Serializable private data class ProfileAnswer(val profile: FeedProfile)
    @Serializable private data class Authors(val accounts: List<FeedAuthor> = emptyList())
    @Serializable private data class Ticket(val photoId: String, val uploadURL: String, val thumbUploadURL: String? = null)
    @Serializable private data class Devices(val devices: List<LinkedDevice> = emptyList(), val links: List<LinkedDevice> = emptyList()) {
        val all: List<LinkedDevice> get() = devices.ifEmpty { links }
    }

    private companion object {
        val JSON = "application/json; charset=utf-8".toMediaType()
        val JPEG = "image/jpeg".toMediaType()
        val EMPTY = "{}".toRequestBody(JSON)
        val ID = Regex("[A-Za-z0-9_-]{1,64}")
    }
}
