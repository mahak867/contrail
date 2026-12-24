package app.contrail.core.feed

import app.contrail.core.model.ContrailJson
import app.contrail.core.store.FileStore
import kotlinx.serialization.Serializable

/** What the feed keeps between runs. Every file names its server, so nothing from one shows up on another. */
internal class FeedDisk(private val files: FileStore, private val server: String) {
    @Serializable
    data class SavedPage(val server: String, val savedAt: Long, val posts: List<FeedPost>, val next: String? = null)

    @Serializable
    data class SavedAccount(val server: String, val account: FeedAccount? = null, val following: List<String> = emptyList())

    @Serializable
    private data class SavedOutbox(val server: String, val items: List<OutboxItem>)

    fun page(scope: FeedScope, now: Long): SavedPage? {
        val name = pageName(scope) ?: return null
        return load<SavedPage>(name)?.takeIf { it.server == server && now - it.savedAt < MAX_AGE && it.posts.isNotEmpty() }
    }

    fun savePage(scope: FeedScope, posts: List<FeedPost>, next: String?, now: Long) {
        val name = pageName(scope) ?: return
        if (posts.isEmpty()) return files.delete(name)
        // The cursor only continues a list that was kept whole.
        save(name, SavedPage(server, now, posts.take(MAX_POSTS), next.takeIf { posts.size <= MAX_POSTS }))
    }

    fun account(): SavedAccount? = load<SavedAccount>(ACCOUNT)?.takeIf { it.server == server }
    fun saveAccount(account: FeedAccount?, following: Set<String>) = save(ACCOUNT, SavedAccount(server, account, following.toList()))

    /** Waiting posts. Those written for another server are dropped with their photos. */
    fun outbox(): List<OutboxItem> {
        val saved = load<SavedOutbox>(OUTBOX) ?: return emptyList()
        if (saved.server == server) return saved.items
        saved.items.forEach { deletePhoto(it.id) }
        files.delete(OUTBOX)
        return emptyList()
    }

    fun saveOutbox(items: List<OutboxItem>) =
        if (items.isEmpty()) files.delete(OUTBOX) else save(OUTBOX, SavedOutbox(server, items))

    fun savePhoto(id: String, photo: PreparedPhoto) {
        files.writeBytes(photoName(id), photo.jpeg)
        photo.thumb?.let { files.writeBytes(thumbName(id), it) }
    }

    fun photo(id: String): ByteArray? = files.readBytes(photoName(id))
    fun thumb(id: String): ByteArray? = files.readBytes(thumbName(id))

    fun deletePhoto(id: String) {
        files.delete(photoName(id))
        files.delete(thumbName(id))
    }

    fun clear() {
        FeedScope.entries.mapNotNull(::pageName).forEach(files::delete)
        files.delete(ACCOUNT)
        load<SavedOutbox>(OUTBOX)?.items?.forEach { deletePhoto(it.id) }
        files.delete(OUTBOX)
    }

    private inline fun <reified T> load(name: String): T? =
        files.read(name)?.let { runCatching { ContrailJson.decodeFromString<T>(it) }.getOrNull() }

    private inline fun <reified T> save(name: String, value: T) = files.write(name, ContrailJson.encodeToString(value))

    private fun pageName(scope: FeedScope): String? = when (scope) {
        FeedScope.ForYou -> "feed-foryou.json"
        FeedScope.Following -> "feed-following.json"
        else -> null
    }

    private fun photoName(id: String) = "feed-outbox-$id.jpg"
    private fun thumbName(id: String) = "feed-outbox-$id-small.jpg"

    companion object {
        /** The version of the feed rules agreed to; kept apart from any server. */
        const val RULES = "feed-rules"
        private const val ACCOUNT = "feed-account.json"
        private const val OUTBOX = "feed-outbox.json"
        private const val MAX_POSTS = 60
        /** An older page would confuse more than it helps. */
        private const val MAX_AGE = 7 * 24 * 3600 * 1000L
    }
}
