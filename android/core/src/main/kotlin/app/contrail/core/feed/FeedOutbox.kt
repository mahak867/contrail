package app.contrail.core.feed

import app.contrail.core.feed.FeedProblem.Kind
import app.contrail.core.store.Clock
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.util.UUID

@Serializable
internal data class OutboxItem(
    /** Also the Idempotency-Key, so the server makes one post of it however often it is sent. */
    val id: String,
    val caption: String,
    val flight: FeedFlightTag? = null,
    val photo: Photo? = null,
    val createdAt: Long,
    /** The photo on the server, once its bytes are there: a retry doesn't send them again. */
    val photoId: String? = null,
    /** When the post itself was first sent. Its answer may be all that is missing. */
    val sentAt: Long? = null,
    /** Set when the server refused it and the person has to do something. */
    val failure: String? = null,
    /** The refusal was for want of a name or the rules, so it goes by itself once they are there. */
    val needsAccount: Boolean = false,
) {
    @Serializable
    data class Photo(val width: Int, val height: Int, val tint: String? = null)
}

/**
 * Posts on their way out. Each is on disk before it is sent, they go up one at a time in the order they were written,
 * and a lost connection or a busy server only makes them wait. One stops for good only when the server refuses it.
 */
internal class FeedOutbox(
    private val disk: FeedDisk,
    private val clock: Clock,
    private val io: CoroutineDispatcher,
    private val calls: FeedCalls,
    private val isOnline: () -> Boolean,
    /** 0.5 to 1, so phones that come back online together don't all ask at the same moment. */
    private val jitter: () -> Double,
    private val changed: (List<PendingPost>) -> Unit,
    private val posted: (FeedPost) -> Unit,
) {
    private var items: List<OutboxItem> = emptyList()
    private var sending: String? = null
    private var waitingFor: String? = null
    private var tries = 0
    /** Before this moment the first item in line isn't tried again by itself. */
    var notBefore: Long = 0
        private set
    private val loaded = CompletableDeferred<Unit>()
    private val line = Mutex()
    private val writing = Mutex()
    /** Photos this run of the app was given, in case the disk is full. */
    private val photos = HashMap<String, PreparedPhoto>()

    val hasWaiting: Boolean get() = items.any { it.failure == null }

    suspend fun load() {
        val saved = withContext(io) { runCatching { disk.outbox() }.getOrDefault(emptyList()) }
        items = saved + items
        loaded.complete(Unit)
        show()
    }

    /**
     * Puts a post in line, stopped already when there is a [problem]. Null for a double tap on Post: the same words,
     * flight and kind of photo within ten seconds.
     */
    fun add(post: NewPost, problem: FeedProblem?): OutboxItem? {
        val now = clock.now().toEpochMilli()
        val caption = FeedRules.tidy(post.caption)
        val twice = items.any {
            it.failure == null && now - it.createdAt < 10_000 && it.caption == caption && it.flight == post.flight && (it.photo != null) == (post.photo != null)
        }
        if (twice) return null
        val item = OutboxItem(
            id = UUID.randomUUID().toString(), caption = caption, flight = post.flight,
            photo = post.photo?.let { OutboxItem.Photo(it.width, it.height, it.tint) }, createdAt = now,
            failure = problem?.message, needsAccount = problem?.kind == Kind.SignedOut,
        )
        post.photo?.let { photos[item.id] = it }
        items = items + item
        show()
        return item
    }

    /** Puts a new item on disk: the photo first, so a saved item always has one. */
    suspend fun keep(item: OutboxItem) {
        val photo = photos[item.id]
        if (photo != null) withContext(io) { runCatching { disk.savePhoto(item.id, photo) } }
        save()
        // Sent or discarded in the meantime: its photo has no one left to delete it.
        if (photo != null && items.none { it.id == item.id }) withContext(io) { disk.deletePhoto(item.id) }
    }

    suspend fun discard(id: String) {
        if (id == sending || items.none { it.id == id }) return
        remove(id)
        save()
        withContext(io) { disk.deletePhoto(id) }
    }

    private suspend fun refuse(id: String, problem: FeedProblem) {
        update(id) { it.copy(failure = problem.message, needsAccount = problem.kind == Kind.SignedOut) }
        save()
    }

    suspend fun retry(id: String) {
        update(id) { it.copy(failure = null, needsAccount = false) }
        notBefore = 0
        save()
    }

    /** A name was picked or the rules agreed to: posts that only waited for that may go. */
    suspend fun accountReady() {
        if (items.none { it.needsAccount }) return
        items.filter { it.needsAccount }.forEach { i -> update(i.id) { it.copy(failure = null, needsAccount = false) } }
        save()
    }

    /** Sends what may go now. True when nothing is left waiting. [now] skips the pause after a failed try. */
    suspend fun send(now: Boolean = false): Boolean {
        loaded.await()
        return line.withLock {
            while (hasWaiting && sendNext(now)) Unit
            !hasWaiting
        }
    }

    /** Sends the first item in line. False when the line has to wait. */
    private suspend fun sendNext(now: Boolean): Boolean {
        val item = items.firstOrNull { it.failure == null } ?: return true
        if (!isOnline() || (!now && clock.now().toEpochMilli() < notBefore)) return false
        sending = item.id
        waitingFor = null
        show()
        val failed = try {
            deliver(item.id)
            null
        } catch (e: FeedException) {
            e.problem
        } finally {
            sending = null
            show()
        }
        return failed == null || settle(item.id, failed)
    }

    /** What a failed try means for the item. True when the line can move on past it. */
    private suspend fun settle(id: String, problem: FeedProblem): Boolean {
        when (problem.kind) {
            Kind.Offline, Kind.RateLimited, Kind.Server -> {
                tries++
                val pause = (BASE_PAUSE shl (tries - 1).coerceAtMost(10)).coerceAtMost(LONGEST_PAUSE)
                val wait = maxOf((pause * jitter()).toLong(), (problem.retryAfterSeconds ?: 0) * 1000L)
                notBefore = clock.now().toEpochMilli() + wait
                waitingFor = problem.message
                show()
                return false
            }
            Kind.Refused, Kind.NotFound, Kind.SignedOut, Kind.Suspended -> {
                refuse(id, problem)
                return true
            }
        }
    }

    private suspend fun deliver(id: String) {
        val post = try {
            publish(id, mayStartOver = true)
        } catch (e: FeedException) {
            // The first try did post, and the post was deleted or removed since. It isn't posted a second time.
            if (e.code != "post_not_found") throw e
            null
        }
        tries = 0
        notBefore = 0
        remove(id)
        if (post != null) posted(post)
        save()
        withContext(io) { disk.deletePhoto(id) }
    }

    private suspend fun publish(id: String, mayStartOver: Boolean): FeedPost {
        val item = items.first { it.id == id }
        val now = clock.now().toEpochMilli()
        // The server forgets idempotency keys after a day; after that, look before posting again.
        if (item.sentAt != null && now - item.sentAt > KEY_LIFE) alreadyPosted(item)?.let { return it }
        val photoId = item.photo?.let { item.photoId ?: upload(item, it) }
        if (item.sentAt == null) {
            update(id) { it.copy(sentAt = now) }
            save()
        }
        return try {
            calls.run(Limit.Post) { createPost(item.caption, photoId, item.flight, id) }
        } catch (e: FeedException) {
            if (e.code != "bad_photo" || item.photoId == null || !mayStartOver) throw e
            // The photo is in a post already (this one), or the server cleaned it up before the post came.
            if (item.sentAt != null) alreadyPosted(item)?.let { return it }
            update(id) { it.copy(photoId = null) }
            publish(id, mayStartOver = false)
        }
    }

    private suspend fun upload(item: OutboxItem, size: OutboxItem.Photo): String {
        val photo = photos[item.id] ?: withContext(io) {
            disk.photo(item.id)?.let { PreparedPhoto(it, size.width, size.height, disk.thumb(item.id), size.tint) }
        } ?: throw FeedException(FeedProblems.badPhoto)
        val photoId = calls.run(Limit.Post) { uploadPhoto(photo, "${item.id}-photo") }
        update(item.id) { it.copy(photoId = photoId) }
        save()
        return photoId
    }

    /** This item among your newest posts. Device and server clocks differ, so a few minutes early still counts. */
    private suspend fun alreadyPosted(item: OutboxItem): FeedPost? {
        val mine = calls.run(Limit.Read) { posts(FeedScope.Mine, null, emptyList(), null) }
        return mine.posts.firstOrNull {
            it.mine && it.createdAt >= item.createdAt - 600_000 && it.caption == item.caption &&
                it.flight?.number == item.flight?.number && it.flight?.date == item.flight?.date && (it.photo != null) == (item.photo != null)
        }
    }

    /** The JPEG behind a waiting post's `pending:` address. */
    suspend fun photo(id: String): ByteArray? = photos[id]?.jpeg ?: withContext(io) { disk.photo(id) }

    private fun update(id: String, change: (OutboxItem) -> OutboxItem) {
        items = items.map { if (it.id == id) change(it) else it }
        show()
    }

    private fun remove(id: String) {
        items = items.filterNot { it.id == id }
        photos.remove(id)
        show()
    }

    /** One write at a time, each with the list as it is by then, so an older list never lands last. */
    private suspend fun save() {
        loaded.await()
        writing.withLock {
            val now = items
            // A full disk mustn't stop the post itself from going.
            withContext(io) { runCatching { disk.saveOutbox(now) } }
        }
    }

    private fun show() {
        val firstWaiting = items.firstOrNull { it.failure == null }?.id
        changed(items.map { item ->
            PendingPost(
                id = item.id, caption = item.caption, flight = item.flight,
                photo = item.photo?.let { FeedPhoto("$SCHEME${item.id}", null, it.width, it.height, it.tint) },
                createdAt = item.createdAt.toDouble(),
                state = when {
                    item.failure != null -> PendingPost.State.Failed
                    item.id == sending -> PendingPost.State.Sending
                    else -> PendingPost.State.Waiting
                },
                problem = item.failure ?: waitingFor.takeIf { item.id == firstWaiting && item.id != sending },
            )
        })
    }

    companion object {
        const val SCHEME = "pending:"
        /** First pause after a failed try, doubling up to ten minutes. */
        private const val BASE_PAUSE = 5_000L
        private const val LONGEST_PAUSE = 600_000L
        /** A little under the server's 24 hours. */
        private const val KEY_LIFE = 20 * 3600 * 1000L
    }
}
