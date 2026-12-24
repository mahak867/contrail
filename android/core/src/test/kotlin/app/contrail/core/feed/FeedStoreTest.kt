package app.contrail.core.feed

import app.contrail.core.feed.FeedProblem.Kind
import app.contrail.core.store.Clock
import app.contrail.core.store.MemoryFileStore
import app.contrail.core.store.MemorySecretStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

/** The made-up feed standing in for a server, with a log and with answers that can be held back or refused. */
private class FakeServer(private val real: FeedApi) : FeedApi by real {
    val log = mutableListOf<String>()
    private val gates = HashMap<String, CompletableDeferred<Unit>>()
    private val refusals = HashMap<String, ArrayDeque<FeedException>>()
    /** What every call fails with, like a dead connection. */
    var down: FeedException? = null
    /** Does the work, then loses the answer. */
    var loseAnswerOf: String? = null
    var key: FeedKey? = null
    var pages: ((FeedScope, String?) -> FeedPage)? = null

    fun hold(call: String) = CompletableDeferred<Unit>().also { gates[call] = it }
    fun refuse(call: String, status: Int, code: String, retryAfter: String? = null) {
        refusals.getOrPut(call) { ArrayDeque() } += FeedException(FeedProblems.of(status, code, retryAfter, Instant.EPOCH), code)
    }

    fun count(call: String) = log.count { it.startsWith(call) }

    private suspend fun <T> on(call: String, what: String = "", work: suspend () -> T): T {
        log += "$call $what".trim()
        key?.token()
        gates.remove(call)?.await()
        down?.let { throw it }
        refusals[call]?.removeFirstOrNull()?.let { throw it }
        val result = work()
        if (loseAnswerOf == call) {
            loseAnswerOf = null
            throw FeedException(FeedProblems.timedOut)
        }
        return result
    }

    override suspend fun account() = on("account") { real.account() }
    override suspend fun setDisplayName(name: String) = on("name", name) { real.setDisplayName(name) }
    override suspend fun deleteAccount() = on("deleteAccount") { real.deleteAccount() }
    override suspend fun posts(scope: FeedScope, topic: FeedTopic?, routes: List<String>, before: String?) =
        on("posts", listOfNotNull(scope, topic?.key, before).joinToString(" ")) { pages?.invoke(scope, before) ?: real.posts(scope, topic, routes, before) }
    override suspend fun setLiked(postId: String, on: Boolean) = on("like", "$postId $on") { real.setLiked(postId, on) }
    override suspend fun setFollowing(accountId: String, on: Boolean) = on("follow", "$accountId $on") { real.setFollowing(accountId, on) }
    override suspend fun uploadPhoto(photo: PreparedPhoto, key: String) = on("upload", key) { real.uploadPhoto(photo, key) }
    override suspend fun createPost(caption: String, photoId: String?, flight: FeedFlightTag?, key: String) =
        on("post", "$caption $key") { real.createPost(caption, photoId, flight, key) }
    override suspend fun addComment(postId: String, text: String, key: String) = on("comment", key) { real.addComment(postId, text, key) }
    override suspend fun comments(postId: String, after: String?) = on("comments", postId) { real.comments(postId, after) }
    override suspend fun unread() = on("unread") { real.unread() }
    override suspend fun trending() = on("trending") { real.trending() }
}

@OptIn(ExperimentalCoroutinesApi::class)
class FeedStoreTest {
    private val offline get() = FeedException(FeedProblems.offline)

    private inner class Rig(val test: TestScope, signedIn: Boolean = true) {
        val clock = Clock { Instant.parse("2026-12-24T12:00:00Z").plusMillis(test.testScheduler.currentTime) }
        val files = MemoryFileStore()
        val secrets = MemorySecretStore()
        var online = true
        val server = FakeServer(SampleFeedApi(clock, signedIn))
        val keys = mutableListOf<FeedKey>()
        private val scopes = mutableListOf<CoroutineScope>()
        lateinit var store: FeedStore

        /** The app starting, or starting again on what an earlier run left behind. */
        fun launch(connect: FeedSource = FeedSource.Server("https://feed.example.com"), agree: Boolean = true): FeedStore {
            scopes.forEach { it.cancel() }
            val dispatcher = StandardTestDispatcher(test.testScheduler)
            val scope = CoroutineScope(dispatcher + Job()).also { scopes += it }
            store = FeedStore(scope, files, secrets, clock, { online }, dispatcher, { 1.0 }) { _, key ->
                keys += key
                server.key = key
                server
            }
            if (agree) store.agreeToRules()
            store.connect(connect)
            return store
        }

        fun close() = scopes.forEach { it.cancel() }
        val state get() = store.state.value
        val shown get() = state.posts.items
        fun shown(id: String) = shown.first { it.id == id }

        fun goOffline() {
            online = false
            server.down = offline
            store.connectivityChanged()
        }

        fun goOnline() {
            online = true
            server.down = null
            store.connectivityChanged()
        }
    }

    private fun feed(signedIn: Boolean = true, block: suspend TestScope.(Rig) -> Unit) = runTest {
        val rig = Rig(this, signedIn)
        try {
            block(rig)
        } finally {
            rig.close()
        }
    }

    private fun post(id: String, by: String = "sample-ana", at: Double = 1.0) = FeedPost(id, FeedAuthor(by, by), id, createdAt = at)
    private fun photo() = PreparedPhoto(ByteArray(300) { 7 }, 1200, 900, null, "#102030")

    // Where the feed comes from

    @Test fun `without a server nothing is asked`() = feed { rig ->
        val store = rig.launch(FeedSource.None)
        store.refresh()
        store.submit(NewPost("Hi", null, null))
        store.comments("sample-post-1")
        advanceUntilIdle()
        assertEquals(FeedAvailability.NotConfigured, rig.state.availability)
        assertEquals(Kind.Refused, store.setFollowing("sample-ana", true)?.kind)
        assertTrue(store.flushOutbox())
        assertEquals(emptyList<String>(), rig.server.log)
        store.connect(FeedSource.Server("http://not-secure.example.com"))
        assertEquals(FeedAvailability.NotConfigured, rig.state.availability)
    }

    @Test fun `opens on For You with the account, follows, trending and the badge`() = feed { rig ->
        rig.launch()
        assertEquals(FeedAvailability.Checking, rig.state.availability)
        advanceUntilIdle()
        assertEquals(FeedAvailability.Ready, rig.state.availability)
        assertEquals("Tara Menon", rig.state.account?.displayName)
        assertEquals(setOf("sample-ana", "sample-kenji", "sample-mei"), rig.state.followingIds)
        assertEquals(3, rig.state.unread.unread)
        assertTrue(rig.state.trending.airports.isNotEmpty())
        assertTrue(rig.state.posts.loaded && rig.shown.isNotEmpty())
    }

    @Test fun `a server without the feed says so, and coming back works`() = feed { rig ->
        repeat(2) { rig.server.refuse("posts", 501, "social_disabled") }
        rig.server.refuse("account", 501, "social_disabled")
        rig.server.refuse("trending", 501, "social_disabled")
        rig.launch()
        advanceUntilIdle()
        assertEquals(FeedAvailability.TurnedOff, rig.state.availability)
        rig.store.refresh()
        advanceUntilIdle()
        rig.store.refresh()
        advanceUntilIdle()
        assertEquals(FeedAvailability.Ready, rig.state.availability)
    }

    @Test fun `another server starts from nothing with another key`() = feed { rig ->
        val store = rig.launch()
        advanceUntilIdle()
        store.setScope(FeedScope.Everyone)
        val held = rig.server.hold("posts")
        store.refresh()
        advanceUntilIdle()
        store.connect(FeedSource.Server("https://other.example.com/"))
        assertEquals(emptyList<FeedPost>(), rig.shown)
        assertNull(rig.state.account)
        assertEquals(FeedScope.ForYou, rig.state.scope)
        held.complete(Unit)
        advanceUntilIdle()
        assertEquals(2, rig.keys.size)
        assertNotEquals(rig.keys[0].token(), rig.keys[1].token())
        // The same address again, written differently, changes nothing.
        store.connect(FeedSource.Server("https://other.example.com"))
        assertEquals(2, rig.keys.size)
    }

    @Test fun `sample mode is labelled, complete and saves nothing`() = feed { rig ->
        val store = rig.launch(FeedSource.Sample, agree = false)
        store.submit(NewPost("From the sofa", photo(), null))
        advanceUntilIdle()
        assertEquals(FeedAvailability.Sample, rig.state.availability)
        assertTrue(rig.state.agreedToRules)
        val mine = rig.shown.first()
        assertEquals("From the sofa", mine.caption)
        assertArrayEquals(photo().jpeg, store.localPhoto(mine.photo!!.url))
        assertTrue(store.canLoadPhoto("sample:3"))
        assertFalse(store.canLoadPhoto("https://example.com/ph/x/full"))
        for (name in listOf("feed-foryou.json", "feed-account.json", "feed-outbox.json")) assertNull(rig.files.read(name))
    }

    // Lists

    @Test fun `a late answer never lands on another tab`() = feed { rig ->
        val store = rig.launch()
        advanceUntilIdle()
        val late = rig.server.hold("posts")
        store.setScope(FeedScope.Everyone)
        runCurrent()
        store.setScope(FeedScope.Following)
        advanceUntilIdle()
        val following = rig.shown
        assertTrue(following.isNotEmpty() && following.all { it.author.id in rig.state.followingIds })
        late.complete(Unit)
        advanceUntilIdle()
        assertEquals(following, rig.shown)
        store.setTopic(FeedTopic(FeedTopic.Kind.Airport, "HND"))
        assertEquals(FeedScope.ForYou, rig.state.scope)
        advanceUntilIdle()
        assertTrue(rig.shown.isNotEmpty() && rig.shown.all { it.flight!!.from == "HND" || it.flight!!.to == "HND" })
        store.setScope(FeedScope.Everyone)
        assertNull(rig.state.topic)
    }

    @Test fun `pages join without repeats, even a page of nothing else`() = feed { rig ->
        rig.server.pages = { _, before ->
            when (before) {
                null -> FeedPage(listOf(post("a"), post("b")), "1")
                "1" -> FeedPage(listOf(post("a"), post("b")), "2")
                else -> FeedPage(listOf(post("b"), post("c")), null)
            }
        }
        rig.launch()
        advanceUntilIdle()
        rig.store.loadMore()
        rig.store.loadMore()
        advanceUntilIdle()
        assertEquals(listOf("a", "b", "c"), rig.shown.map { it.id })
        assertFalse(rig.state.posts.hasMore)
        assertEquals(3, rig.server.count("posts"))
    }

    @Test fun `refreshing keeps what was scrolled to`() = feed { rig ->
        var first = FeedPage(listOf(post("a"), post("b")), "1")
        rig.server.pages = { _, before -> if (before == null) first else FeedPage(listOf(post("c"), post("d")), "2") }
        rig.launch()
        advanceUntilIdle()
        rig.store.loadMore()
        advanceUntilIdle()
        first = FeedPage(listOf(post("new"), post("a"), post("b")), "1")
        rig.store.refresh()
        advanceUntilIdle()
        assertEquals(listOf("new", "a", "b", "c", "d"), rig.shown.map { it.id })
        // Too many new posts to reach the old ones: there would be a hole, so the fresh page stands alone.
        first = FeedPage(listOf(post("x"), post("y")), "9")
        rig.store.refresh()
        advanceUntilIdle()
        assertEquals(listOf("x", "y"), rig.shown.map { it.id })
    }

    @Test fun `an error leaves the posts where they are`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val before = rig.shown
        rig.server.refuse("posts", 503, "x")
        rig.store.refresh()
        advanceUntilIdle()
        assertEquals(before, rig.shown)
        assertEquals(Kind.Server, rig.state.posts.problem?.kind)
        assertFalse(rig.state.posts.loading)
        rig.store.refresh()
        advanceUntilIdle()
        assertNull(rig.state.posts.problem)
        assertFalse(rig.state.posts.stale)
    }

    @Test fun `told to wait, it waits`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.refuse("posts", 429, "rate_limited", "120")
        rig.store.refresh()
        advanceUntilIdle()
        val asked = rig.server.count("posts")
        rig.store.refresh()
        advanceUntilIdle()
        assertEquals(asked, rig.server.count("posts"))
        assertEquals("Try again in 2 min", rig.state.posts.problem?.message)
        // Liking is counted separately on the server.
        rig.store.toggleLike("sample-post-2")
        advanceUntilIdle()
        assertEquals(1, rig.server.count("like"))
        advanceTimeBy(121_000)
        rig.store.refresh()
        advanceUntilIdle()
        assertNull(rig.state.posts.problem)
    }

    @Test fun `opens offline with the last pages and account, marked as saved`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.store.setScope(FeedScope.Following)
        advanceUntilIdle()
        rig.goOffline()
        rig.launch()
        advanceUntilIdle()
        assertEquals(FeedAvailability.Ready, rig.state.availability)
        assertEquals("Tara Menon", rig.state.account?.displayName)
        assertTrue(rig.state.agreedToRules)
        assertTrue(rig.state.posts.stale && rig.shown.isNotEmpty())
        assertEquals("You're offline.", rig.state.posts.problem?.message)
        rig.store.setScope(FeedScope.Following)
        advanceUntilIdle()
        assertTrue(rig.state.posts.stale && rig.shown.isNotEmpty())
        rig.goOnline()
        advanceUntilIdle()
        assertFalse(rig.state.posts.stale)
        assertNull(rig.state.posts.problem)
    }

    @Test fun `with a connection it doesn't claim to be offline`() = feed { rig ->
        rig.server.down = offline
        rig.launch()
        advanceUntilIdle()
        assertEquals("Couldn't reach the server.", rig.state.posts.problem?.message)
        assertEquals(FeedAvailability.Ready, rig.state.availability)
    }

    @Test fun `an empty Following suggests people`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        for (id in rig.state.followingIds) rig.store.setFollowing(id, false)
        rig.store.setScope(FeedScope.Following)
        advanceUntilIdle()
        assertTrue(rig.state.posts.loaded && rig.shown.isEmpty())
        assertEquals("sample-arjun", rig.state.suggestions.first().id)
        assertNull(rig.store.setFollowing("sample-arjun", true))
        assertTrue(rig.state.suggestions.first().followedByMe)
        advanceUntilIdle()
        assertTrue(rig.shown.isNotEmpty())
    }

    // Likes and follows

    @Test fun `a like shows at once and a refusal puts it back with a word about it`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val notices = mutableListOf<FeedProblem>()
        val watching = launch { rig.store.notices.collect { notices += it } }
        val before = rig.shown("sample-post-2")
        rig.server.refuse("like", 404, "post_not_found")
        rig.store.toggleLike(before.id)
        assertTrue(rig.shown(before.id).likedByMe)
        assertEquals(before.likes + 1, rig.shown(before.id).likes)
        advanceUntilIdle()
        assertEquals(before, rig.shown(before.id))
        assertEquals(listOf(Kind.NotFound), notices.map { it.kind })
        watching.cancel()
    }

    @Test fun `fast taps send one request at a time and end in the last wish`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val id = "sample-post-2"
        val likes = rig.shown(id).likes
        val held = rig.server.hold("like")
        rig.store.toggleLike(id)
        runCurrent()
        repeat(4) { rig.store.toggleLike(id) }
        runCurrent()
        assertEquals(1, rig.server.count("like"))
        held.complete(Unit)
        advanceUntilIdle()
        assertEquals(1, rig.server.count("like"))
        assertTrue(rig.shown(id).likedByMe)
        assertEquals(likes + 1, rig.shown(id).likes)
        // On and off again before anything was sent: nothing to send.
        rig.store.toggleLike(id)
        rig.store.toggleLike(id)
        advanceUntilIdle()
        assertEquals(1, rig.server.count("like"))
        rig.store.toggleLike(id)
        advanceUntilIdle()
        assertEquals(listOf("like $id true", "like $id false"), rig.server.log.filter { it.startsWith("like") })
        assertEquals(likes, rig.shown(id).likes)
    }

    @Test fun `a list asked for before a like doesn't undo it`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val id = "sample-post-2"
        val old = rig.shown(id)
        val held = rig.server.hold("posts")
        // The page was put together before the like and arrives after it.
        rig.server.pages = { _, _ -> FeedPage(listOf(old), null) }
        rig.store.refresh()
        runCurrent()
        rig.store.toggleLike(id)
        advanceUntilIdle()
        held.complete(Unit)
        advanceUntilIdle()
        assertTrue(rig.shown(id).likedByMe)
        assertEquals(old.likes + 1, rig.shown(id).likes)
        // A page asked for afterwards is the newer word.
        rig.store.refresh()
        advanceUntilIdle()
        assertFalse(rig.shown(id).likedByMe)
    }

    @Test fun `following twice quickly ends in the last wish and both callers hear about it`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.store.profile("sample-sam")
        advanceUntilIdle()
        val followers = rig.store.profile("sample-sam").value.profile!!.stats.followers
        val held = rig.server.hold("follow")
        val first = async { rig.store.setFollowing("sample-sam", true) }
        runCurrent()
        assertEquals(followers + 1, rig.store.profile("sample-sam").value.profile!!.stats.followers)
        val second = async { rig.store.setFollowing("sample-sam", false) }
        runCurrent()
        assertFalse("sample-sam" in rig.state.followingIds)
        held.complete(Unit)
        advanceUntilIdle()
        assertNull(first.await())
        assertNull(second.await())
        assertEquals(listOf("follow sample-sam true", "follow sample-sam false"), rig.server.log.filter { it.startsWith("follow") })
        assertEquals(followers, rig.store.profile("sample-sam").value.profile!!.stats.followers)

        rig.server.refuse("follow", 403, "blocked")
        assertEquals(Kind.Refused, rig.store.setFollowing("sample-sam", true)?.kind)
        assertFalse("sample-sam" in rig.state.followingIds)
        assertEquals(followers, rig.store.profile("sample-sam").value.profile!!.stats.followers)
    }

    @Test fun `blocking takes someone off every list`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.store.comments("sample-post-2")
        advanceUntilIdle()
        assertNull(rig.store.setBlocked("sample-sam", true))
        advanceUntilIdle()
        assertTrue(rig.shown.none { it.author.id == "sample-sam" })
        assertTrue(rig.store.comments("sample-post-2").value.comments.items.isEmpty())
        assertEquals(listOf("sample-sam"), rig.store.blocked().map { it.id })
    }

    // Name and rules

    @Test fun `writing without a name or the rules asks for them`() = feed(signedIn = false) { rig ->
        val store = rig.launch(agree = false)
        advanceUntilIdle()
        assertNull(rig.state.account)
        val notices = mutableListOf<FeedProblem>()
        val watching = launch { store.notices.collect { notices += it } }
        runCurrent()
        store.toggleLike("sample-post-2")
        assertEquals(Kind.SignedOut, store.addComment("sample-post-2", "Hi")?.kind)
        assertEquals(Kind.SignedOut, store.setFollowing("sample-ana", true)?.kind)
        store.submit(NewPost("Hello", null, null))
        advanceUntilIdle()
        assertEquals(listOf(Kind.SignedOut), notices.map { it.kind })
        assertEquals(PendingPost.State.Failed, rig.state.pending.single().state)
        assertEquals("Pick a display name first.", rig.state.pending.single().problem)
        assertEquals(0, rig.server.count("like") + rig.server.count("comment ") + rig.server.count("follow") + rig.server.count("post "))

        assertEquals(Kind.Refused, store.setDisplayName(" x ")?.kind)
        assertNull(store.setDisplayName(" Ana  Lima "))
        assertEquals("Ana Lima", rig.state.account?.displayName)
        assertEquals("Hello", rig.state.pending.single().caption)
        // The post that was waiting for this goes up by itself once the rules are agreed to as well.
        store.agreeToRules()
        advanceUntilIdle()
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
        assertEquals("Hello", rig.shown.first().caption)
        watching.cancel()
    }

    @Test fun `a lost key means no account, without a crash or someone else's name on screen`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        assertNotNull(rig.state.account)
        rig.keys.single().forget()
        rig.goOffline()
        rig.launch()
        advanceUntilIdle()
        // The saved account belonged to the old key, so it isn't shown as yours even before the server can say so.
        assertNull(rig.state.account)
        assertEquals(emptySet<String>(), rig.state.followingIds)
        assertTrue(rig.shown.isNotEmpty())
    }

    @Test fun `the server forgetting the account signs this device out`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.refuse("follow", 403, "no_account")
        assertEquals(Kind.SignedOut, rig.store.setFollowing("sample-sam", true)?.kind)
        assertNull(rig.state.account)
        assertEquals(emptySet<String>(), rig.state.followingIds)
        assertTrue(rig.shown.isNotEmpty())
    }

    @Test fun `deleting the account clears the key, the saved pages and waiting posts`() = feed { rig ->
        val store = rig.launch()
        advanceUntilIdle()
        val key = rig.keys.single().token()
        rig.server.refuse("post", 503, "x")
        store.submit(NewPost("Never mind", photo(), null))
        advanceTimeBy(1_000)
        val waiting = rig.state.pending.single()
        assertNotNull(rig.files.readBytes("feed-outbox-${waiting.id}.jpg"))

        rig.server.refuse("deleteAccount", 503, "x")
        assertEquals(Kind.Server, store.deleteAccount()?.kind)
        assertEquals(1, rig.state.pending.size)
        assertNotNull(rig.state.account)

        assertNull(store.deleteAccount())
        assertNull(rig.state.account)
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
        assertNull(rig.files.read("feed-outbox.json"))
        assertNull(rig.files.readBytes("feed-outbox-${waiting.id}.jpg"))
        advanceUntilIdle()
        assertNull(rig.state.account)
        assertNotEquals(key, rig.keys.last().token())
        assertEquals(1, rig.server.count("post Never"))
    }

    // Posting

    @Test fun `offline posts wait on disk and go in order after a restart, each once`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.goOffline()
        rig.store.submit(NewPost("One", photo(), null))
        advanceTimeBy(100)
        rig.store.submit(NewPost("Two", null, null))
        rig.store.submit(NewPost("Two", null, null))
        advanceUntilIdle()
        assertEquals(listOf("One", "Two"), rig.state.pending.map { it.caption })
        assertTrue(rig.state.pending.all { it.state == PendingPost.State.Waiting })
        val ids = rig.state.pending.map { it.id }
        assertEquals("pending:${ids[0]}", rig.state.pending[0].photo!!.url)
        assertFalse(rig.store.flushOutbox())

        rig.launch()
        advanceUntilIdle()
        assertEquals(ids, rig.state.pending.map { it.id })
        assertArrayEquals(photo().jpeg, rig.store.localPhoto("pending:${ids[0]}"))
        rig.goOnline()
        advanceUntilIdle()
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
        assertEquals(listOf("upload ${ids[0]}-photo", "post One ${ids[0]}", "post Two ${ids[1]}"), rig.server.log.filter { it.startsWith("upload") || it.startsWith("post ") })
        assertEquals(listOf("Two", "One"), rig.shown.take(2).map { it.caption })
        assertNull(rig.files.read("feed-outbox.json"))
        assertNull(rig.files.readBytes("feed-outbox-${ids[0]}.jpg"))
    }

    @Test fun `a lost answer is asked for again with the same key, without sending the photo twice`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.loseAnswerOf = "post"
        rig.store.submit(NewPost("Once", photo(), null))
        advanceTimeBy(1_000)
        assertEquals(PendingPost.State.Waiting, rig.state.pending.single().state)
        assertNotNull(rig.state.pending.single().problem)
        advanceTimeBy(3_000)
        assertEquals(1, rig.server.count("post "))
        advanceTimeBy(2_000)
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
        assertEquals(1, rig.server.count("upload"))
        assertEquals(1, rig.server.log.filter { it.startsWith("post Once") }.toSet().size)
        rig.store.setScope(FeedScope.Mine)
        advanceUntilIdle()
        assertEquals(1, rig.shown.count { it.caption == "Once" })
    }

    @Test fun `pauses grow, never fail the post, and respect the server's wait`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        repeat(12) { rig.server.refuse("post", 503, "x") }
        rig.store.submit(NewPost("Patience", null, null))
        advanceTimeBy(5_000 + 10_000 + 20_000 + 1_000)
        assertEquals(4, rig.server.count("post "))
        assertEquals(PendingPost.State.Waiting, rig.state.pending.single().state)
        advanceTimeBy(3 * 3600_000)
        assertEquals(emptyList<PendingPost>(), rig.state.pending)

        rig.server.refuse("post", 429, "rate_limited", "1800")
        rig.store.submit(NewPost("Later", null, null))
        advanceTimeBy(1_000)
        val asked = rig.server.count("post ")
        // The background worker doesn't get round it either.
        assertFalse(rig.store.flushOutbox())
        advanceTimeBy(1_700_000)
        assertEquals(asked, rig.server.count("post "))
        advanceTimeBy(200_000)
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
    }

    @Test fun `a refused post stops with the reason and lets the next one past`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.refuse("post", 400, "links_not_allowed")
        rig.store.submit(NewPost("See example.com", photo(), null))
        rig.store.submit(NewPost("Fine", null, null))
        advanceUntilIdle()
        val stopped = rig.state.pending.single()
        assertEquals(PendingPost.State.Failed, stopped.state)
        assertEquals("Web addresses can't be posted, to keep spam out.", stopped.problem)
        assertEquals("Fine", rig.shown.first().caption)
        assertTrue(rig.store.flushOutbox())
        rig.store.discardPending(stopped.id)
        advanceUntilIdle()
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
        assertNull(rig.files.readBytes("feed-outbox-${stopped.id}.jpg"))
    }

    @Test fun `a photo the server cleaned up meanwhile is sent again`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.refuse("post", 503, "x")
        rig.server.refuse("post", 400, "bad_photo")
        rig.store.submit(NewPost("Again", photo(), null))
        advanceTimeBy(6_000)
        assertEquals(2, rig.server.count("upload"))
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
    }

    @Test fun `a post deleted before its answer came is not posted again`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.refuse("post", 404, "post_not_found")
        rig.store.submit(NewPost("Gone", null, null))
        advanceUntilIdle()
        assertEquals(emptyList<PendingPost>(), rig.state.pending)
        assertTrue(rig.shown.none { it.caption == "Gone" })
    }

    @Test fun `a post being sent can't be discarded half way`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val held = rig.server.hold("post")
        rig.store.submit(NewPost("On its way", null, null))
        runCurrent()
        advanceTimeBy(10)
        assertEquals(PendingPost.State.Sending, rig.state.pending.single().state)
        rig.store.discardPending(rig.state.pending.single().id)
        rig.store.refresh()
        advanceTimeBy(10)
        assertEquals(1, rig.state.pending.size)
        held.complete(Unit)
        advanceUntilIdle()
        assertEquals("On its way", rig.shown.first().caption)
        assertEquals(1, rig.server.count("post "))
    }

    @Test fun `the background worker sends what waits right after the app starts`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.goOffline()
        rig.store.submit(NewPost("From the tunnel", null, null))
        advanceUntilIdle()
        rig.online = true
        rig.server.down = null
        rig.launch()
        assertTrue(rig.store.flushOutbox())
        assertEquals(1, rig.server.count("post "))
    }

    @Test fun `damaged files are ignored`() = feed { rig ->
        for (name in listOf("feed-foryou.json", "feed-account.json", "feed-outbox.json")) rig.files.write(name, "{\"server\":")
        rig.launch()
        advanceUntilIdle()
        assertTrue(rig.shown.isNotEmpty())
        rig.store.submit(NewPost("Works", null, null))
        advanceUntilIdle()
        assertEquals("Works", rig.shown.first().caption)
    }

    // Comments, profiles, activity

    @Test fun `comments are added, counted and removed`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val flow = rig.store.comments("sample-post-2")
        advanceUntilIdle()
        assertEquals("sample-post-2", flow.value.post?.id)
        assertEquals(1, flow.value.comments.items.size)
        assertEquals(Kind.Refused, rig.store.addComment("sample-post-2", " ")?.kind)
        val held = rig.server.hold("comment")
        val tap = async { rig.store.addComment("sample-post-2", "Lovely") }
        val doubleTap = async { rig.store.addComment("sample-post-2", "Lovely ") }
        runCurrent()
        assertTrue(flow.value.sending)
        held.complete(Unit)
        assertNull(tap.await())
        assertNull(doubleTap.await())
        assertEquals(listOf("Haneda at night never gets old.", "Lovely"), flow.value.comments.items.map { it.text })
        assertEquals(2, flow.value.post?.comments)
        assertEquals(2, rig.shown("sample-post-2").comments)
        assertNull(rig.store.deleteComment("sample-post-2", flow.value.comments.items.last().id))
        assertEquals(1, rig.shown("sample-post-2").comments)
    }

    @Test fun `a comment whose answer was lost isn't posted twice`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val flow = rig.store.comments("sample-post-2")
        advanceUntilIdle()
        rig.server.loseAnswerOf = "comment"
        assertEquals(Kind.Server, rig.store.addComment("sample-post-2", "Lovely")?.kind)
        assertEquals(Kind.Server, flow.value.sendProblem?.kind)
        assertNull(rig.store.addComment("sample-post-2", "Lovely"))
        assertNull(flow.value.sendProblem)
        val keys = rig.server.log.filter { it.startsWith("comment ") }
        assertEquals(1, keys.toSet().size)
        assertEquals(1, flow.value.comments.items.count { it.text == "Lovely" })
    }

    @Test fun `comments that didn't load try again`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.refuse("comments", 503, "x")
        val flow = rig.store.comments("sample-post-2")
        advanceUntilIdle()
        assertNotNull(flow.value.comments.problem)
        rig.store.loadMoreComments("sample-post-2")
        advanceUntilIdle()
        assertEquals(1, flow.value.comments.items.size)
    }

    @Test fun `my profile, edited, signs my posts`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val me = rig.store.profile("me")
        advanceUntilIdle()
        assertTrue(me.value.profile!!.viewer.isMe && me.value.posts.items.isNotEmpty())
        assertEquals(Kind.Refused, rig.store.saveProfile(ProfileEdit(bio = "a".repeat(161)))?.kind)
        assertEquals(Kind.Refused, rig.store.saveProfile(ProfileEdit(homeAirport = "Chennai"))?.kind)
        assertNull(rig.store.saveProfile(ProfileEdit(displayName = "Tara M", homeAirport = "", avatar = photo())))
        assertEquals("Tara M", me.value.profile!!.displayName)
        assertNull(me.value.profile!!.homeAirport)
        assertEquals("Tara M", rig.state.account?.displayName)
        rig.store.setScope(FeedScope.Mine)
        advanceUntilIdle()
        assertTrue(rig.shown.all { it.author.displayName == "Tara M" && it.author.avatar != null })
    }

    @Test fun `a private profile's lists say why they are empty`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val nora = rig.store.profile("sample-nora")
        val list = rig.store.people("sample-nora", PeopleKind.Followers)
        advanceUntilIdle()
        assertNull(nora.value.profile!!.stats.flights)
        assertFalse(nora.value.profile!!.viewer.canSeeDetails)
        assertEquals("This profile is private. Only people they follow see this list.", list.value.problem?.message)
    }

    @Test fun `seeing activity clears the badge but not what was new`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val activity = rig.store.activity()
        advanceUntilIdle()
        rig.store.markActivitySeen()
        advanceUntilIdle()
        assertEquals(0, rig.state.unread.unread)
        assertEquals(3, activity.value.groups.items.count { it.unread })
    }

    @Test fun `a like split over two pages of activity is one line`() {
        fun g(newest: Long, oldest: Long, vararg by: String) = ActivityGroup(
            "like:p", ActivityKind.Like, by.map { ActivityActor(it, it) }, by.size, createdAt = newest.toDouble(), newestId = newest, oldestId = oldest,
        )
        val joined = Paging.appendActivity(listOf(g(9, 7, "a", "b")), listOf(g(5, 5, "b", "c"), g(5, 5, "b", "c"))).single()
        assertEquals(listOf("a", "b", "c"), joined.actors.map { it.id })
        assertEquals(5L to 9L, joined.oldestId to joined.newestId)
    }

    @Test fun `joining another device's account shows the feed as that account`() = feed(signedIn = false) { rig ->
        rig.launch()
        advanceUntilIdle()
        assertNull(rig.state.account)
        assertEquals(Kind.Refused, rig.store.claimLinkCode(" - ", "Pixel")?.kind)
        assertTrue(rig.store.makeLinkCode().isFailure)
        assertNull(rig.store.claimLinkCode("7kq4-m2xd", "Pixel"))
        advanceUntilIdle()
        assertNotNull(rig.state.account)
        assertEquals(2, rig.store.linkedDevices().getOrThrow().size)
        assertEquals("7KQ4M2XD", rig.store.makeLinkCode().getOrThrow().code)
    }

    @Test fun `leaving the screen doesn't stop what was started`() = feed { rig ->
        rig.launch()
        advanceUntilIdle()
        val screen = launch { rig.store.setFollowing("sample-sam", true) }
        runCurrent()
        screen.cancel()
        advanceUntilIdle()
        assertEquals(1, rig.server.count("follow"))
        assertTrue("sample-sam" in rig.state.followingIds)
        delay(1)
    }
}
