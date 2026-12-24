package app.contrail.core.feed

import app.contrail.core.feed.FeedProblem.Kind
import app.contrail.core.store.Clock
import app.contrail.core.store.MemorySecretStore
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.util.concurrent.TimeUnit

class HttpFeedApiTest {
    private val server = MockWebServer()
    private val elsewhere = MockWebServer()
    private val origin get() = server.url("/").toString().trimEnd('/')
    private val key = FeedKey(MemorySecretStore(), "https://feed.example.com")
    private val clock = Clock { Instant.parse("2026-12-24T12:00:00Z") }
    private val api by lazy { HttpFeedApi(origin, key::token, OkHttpClient(), clock) }
    private val post = "AbCdEfGhIjKlMnOpQrStUv"
    private val photo = PreparedPhoto(ByteArray(500) { 1 }, 2048, 1536, ByteArray(200) { 2 }, "#c86a5a")

    @After fun stop() {
        server.shutdown()
        elsewhere.shutdown()
    }

    private fun answer(body: String, status: Int = 200, vararg headers: Pair<String, String>) = server.enqueue(
        MockResponse().setResponseCode(status).setBody(body).apply { headers.forEach { (k, v) -> setHeader(k, v) } },
    )

    private fun problem(block: suspend FeedApi.() -> Unit): FeedException = runBlocking {
        try {
            api.block()
            throw AssertionError("should have failed")
        } catch (e: FeedException) {
            e
        }
    }

    @Test fun `reads a page the way the server writes it`() = runBlocking {
        answer(
            """{"posts":[{"id":"$post","author":{"id":"a","displayName":"Ana","avatar":null},"caption":"Hi","flight":{"number":"VL 12","airline":null,"from":"LHR","to":"DEL","date":"2026-12-20","aircraft":null,"registration":null},"photo":{"url":"$origin/ph/x/full?exp=1&sig=2","thumbURL":null,"width":1600,"height":1200,"tint":null},"likes":3,"comments":1,"likedByMe":true,"mine":false,"status":"visible","createdAt":1798000000000,"added_later":{"x":1}},{"id":"b","author":{"id":"a","displayName":"Ana"},"caption":"","flight":null,"photo":null,"likes":0,"comments":0,"likedByMe":false,"mine":true,"status":"held","createdAt":1798000000001}],"next":"cursor_1"}""",
        )
        val page = api.posts(FeedScope.ForYou, FeedTopic(FeedTopic.Kind.Airport, "DEL"), emptyList(), "c 0")
        assertEquals("LHR", page.posts[0].flight!!.from)
        assertNull(page.posts[0].flight!!.airline)
        assertTrue(page.posts[1].isHeld)
        assertEquals("cursor_1", page.next)
        val asked = server.takeRequest()
        assertEquals("/v1/social/posts?scope=foryou&airport=DEL&before=c%200&limit=20", asked.path)
        assertEquals("Bearer ${key.token()}", asked.getHeader("Authorization"))
        assertTrue(Regex("[0-9a-f]{64}").matches(key.token()))
    }

    @Test fun `each scope asks for what it shows`() = runBlocking {
        repeat(3) { answer("""{"posts":[],"next":null}""") }
        api.posts(FeedScope.Everyone, null, emptyList(), null)
        api.posts(FeedScope.MyRoutes, null, List(50) { "AAA-BBB" }, null)
        api.posts(FeedScope.Following, FeedTopic(FeedTopic.Kind.Aircraft, "A350"), emptyList(), null)
        assertEquals("/v1/social/posts?scope=all&limit=20", server.takeRequest().path)
        assertEquals(40, server.takeRequest().requestUrl!!.queryParameter("routes")!!.split(",").size)
        assertEquals("/v1/social/posts?scope=following&limit=20", server.takeRequest().path)
        // No routes: nothing to ask.
        assertEquals(FeedPage(), api.posts(FeedScope.MyRoutes, null, emptyList(), null))
        assertEquals(3, server.requestCount)
    }

    @Test fun `errors say what the person can do`() {
        fun kind(status: Int, code: String, vararg headers: Pair<String, String>): FeedProblem {
            answer("""{"error":"$code"}""", status, *headers)
            return problem { post(post) }.problem
        }
        assertEquals(Kind.SignedOut, kind(401, "unauthorized").kind)
        assertEquals(Kind.SignedOut, kind(403, "no_account").kind)
        assertEquals(Kind.Suspended, kind(403, "account_suspended").kind)
        assertEquals(Kind.NotFound, kind(404, "post_not_found").kind)
        assertEquals(Kind.Server, kind(409, "request_in_progress").kind)
        assertEquals("That photo is too large to post.", kind(413, "too_large").message)
        assertEquals("Web addresses can't be posted, to keep spam out.", kind(400, "links_not_allowed").message)
        assertEquals(Kind.Refused, kind(429, "too_many_follows").kind)
        assertEquals(Kind.Server, kind(501, "social_disabled").kind)
        assertEquals(Kind.Server, kind(503, "x").kind)
        assertEquals(FeedProblem(Kind.RateLimited, "Try again in 3 min", 150), kind(429, "rate_limited", "Retry-After" to "150"))
        assertEquals(3600, kind(429, "feed_budget", "Retry-After" to "40000").retryAfterSeconds)
        assertEquals(90, kind(429, "x", "Retry-After" to "Thu, 24 Dec 2026 12:01:30 GMT").retryAfterSeconds)
        assertEquals(60, kind(429, "x").retryAfterSeconds)
    }

    @Test fun `an answer that isn't the server's is an error, not a crash`() {
        answer("<html>Sign in to the airport Wi-Fi</html>")
        assertEquals(Kind.Server, problem { trending() }.problem.kind)
        answer("""{"unexpected":true}""")
        assertEquals(Kind.Server, problem { post(post) }.problem.kind)
        server.shutdown()
        assertEquals(Kind.Offline, problem { trending() }.problem.kind)
    }

    @Test fun `no account, or one without a name, is no account yet`() = runBlocking {
        answer("""{"error":"no_account"}""", 404)
        assertNull(api.account())
        answer("""{"account":{"id":"a","displayName":"","createdAt":1}}""")
        assertNull(api.account())
        answer("""{"account":{"id":"a","displayName":"Ana","createdAt":1,"signIn":["device"]}}""")
        assertEquals("Ana", api.account()!!.displayName)
    }

    @Test fun `a photo goes up in three steps with the key and both sizes`() = runBlocking {
        answer("""{"photoId":"p1","uploadURL":"$origin/v1/social/uploads/p1?exp=9&sig=s","thumbUploadURL":"$origin/v1/social/uploads/p1/thumb?exp=9&sig=s","expiresAt":9}""")
        answer("""{"photoId":"p1","bytes":500}""")
        answer("{}")
        assertEquals("p1", api.uploadPhoto(photo, "item-photo"))
        val ticket = server.takeRequest()
        assertEquals("item-photo", ticket.getHeader("Idempotency-Key"))
        assertEquals("""{"type":"image/jpeg","bytes":500,"width":2048,"height":1536,"tint":"#c86a5a"}""", ticket.body.readUtf8())
        val full = server.takeRequest()
        assertEquals("/v1/social/uploads/p1?exp=9&sig=s", full.path)
        assertEquals("image/jpeg", full.getHeader("Content-Type"))
        assertEquals("500", full.getHeader("Content-Length"))
        assertArrayEquals(photo.jpeg, full.body.readByteArray())
        assertArrayEquals(photo.thumb, server.takeRequest().body.readByteArray())
    }

    @Test fun `bytes that are there already count, and a small copy that fails doesn't matter`() = runBlocking {
        answer("""{"photoId":"p1","uploadURL":"$origin/v1/social/uploads/p1?exp=9","thumbUploadURL":"$origin/v1/social/uploads/p1/thumb?exp=9"}""")
        answer("""{"error":"already_uploaded"}""", 409)
        answer("""{"error":"not_found"}""", 404)
        assertEquals("p1", api.uploadPhoto(photo, "k"))
    }

    @Test fun `an upload address that ran out is worth another try`() {
        answer("""{"photoId":"p1","uploadURL":"$origin/v1/social/uploads/p1?exp=9"}""")
        answer("""{"error":"bad_signature"}""", 403)
        assertEquals(Kind.Server, problem { uploadPhoto(photo, "k") }.problem.kind)
    }

    @Test fun `the key and the photo never leave for another host`() {
        val foreign = elsewhere.url("/v1/social/uploads/p1?exp=9").toString()
        answer("""{"photoId":"p1","uploadURL":"$foreign"}""")
        problem { uploadPhoto(photo, "k") }
        answer("", 307, "Location" to elsewhere.url("/v1/social/me").toString())
        problem { setDisplayName("Ana") }
        answer("", 302, "Location" to foreign)
        problem { account() }
        assertNull(elsewhere.takeRequest(50, TimeUnit.MILLISECONDS))
        assertEquals(0, elsewhere.requestCount)
        assertTrue(api.ownsPhoto("$origin/ph/p1/full?exp=1"))
        assertFalse(api.ownsPhoto("$origin/v1/social/me"))
        assertFalse(api.ownsPhoto(elsewhere.url("/ph/p1/full").toString()))
    }

    @Test fun `errors never carry the key`() {
        answer("""{"error":"${key.token()}"}""", 401)
        val e = problem { account() }
        assertFalse(e.toString().contains(key.token()))
    }

    @Test fun `an id that isn't one never reaches an address`() {
        assertEquals(Kind.NotFound, problem { deletePost("../me") }.problem.kind)
        assertEquals(0, server.requestCount)
    }

    @Test fun `writes send what the server expects`() = runBlocking {
        answer("""{"post":{"id":"$post","author":{"id":"a","displayName":"Ana"},"createdAt":1}}""")
        api.createPost("Hi", "p1", FeedFlightTag("VL 12", null, "LHR", "DEL", "2026-12-20"), "item")
        val made = server.takeRequest()
        assertEquals("item", made.getHeader("Idempotency-Key"))
        assertEquals("""{"caption":"Hi","photoId":"p1","flight":{"number":"VL 12","from":"LHR","to":"DEL","date":"2026-12-20"}}""", made.body.readUtf8())

        val profile = """{"profile":{"id":"a","displayName":"Ana","bio":"","homeAirport":null,"avatar":null,"isPrivate":true,"createdAt":1,"stats":{"posts":0,"followers":0,"following":0,"flights":null,"airports":null,"routes":null,"countries":null},"viewer":{"isMe":true,"following":false,"followsMe":false,"blockedByMe":false,"canSeeDetails":true}}}"""
        answer(profile)
        assertNull(api.saveProfile(ProfileChange(homeAirport = "", avatar = ProfileChange.Avatar.Remove, isPrivate = true)).stats.flights)
        assertEquals("""{"homeAirport":"","avatarPhotoId":null,"isPrivate":true}""", server.takeRequest().body.readUtf8())

        answer("""{"liked":false,"likes":4}""")
        assertEquals(4, api.setLiked(post, false).likes)
        server.takeRequest().let { assertEquals("DELETE /v1/social/posts/$post/like", "${it.method} ${it.path}") }
        answer("""{"reported":true,"hidden":false}""")
        api.report("account", post, ReportReason.Unsafe)
        assertEquals("""{"kind":"account","id":"$post","reason":"unsafe"}""", server.takeRequest().body.readUtf8())
    }

    @Test fun `activity skips a kind it doesn't know`() = runBlocking {
        answer("""{"groups":[{"key":"poke:1","kind":"poke","createdAt":1},{"key":"like:p","kind":"like","actors":[{"id":"a","displayName":"Ana","following":true}],"count":3,"post":{"id":"p","thumbURL":null},"text":null,"mentionIn":null,"createdAt":5,"unread":true,"newestId":9,"oldestId":7}],"next":"7","seenId":4}""")
        val page = api.activity(null)
        assertEquals(listOf("like:p"), page.groups.map { it.key })
        assertEquals("7", page.next)
        assertEquals(4, page.seenId)
    }

    @Test fun `linking a device`() = runBlocking {
        answer("""{"code":"7KQ4M2XD","expiresAt":1798000000000}""")
        assertEquals("7KQ4M2XD", api.makeLinkCode().code)
        answer("""{"account":{"id":"a","displayName":"Ana","createdAt":1}}""")
        assertEquals("a", api.claimLinkCode("7KQ4M2XD", "Pixel").id)
        server.takeRequest()
        assertEquals("""{"code":"7KQ4M2XD","name":"Pixel"}""", server.takeRequest().body.readUtf8())
        answer("""{"error":"code_expired"}""", 410)
        assertTrue(problem { claimLinkCode("X", "Pixel") }.problem.message.startsWith("That code didn't work."))
    }

    @Test fun `each server has its own key, made once and kept`() {
        val secrets = MemorySecretStore()
        val a = FeedKey(secrets, "https://a.example")
        assertFalse(a.exists)
        assertEquals(a.token(), FeedKey(secrets, "https://a.example").token())
        assertNotEquals(a.token(), FeedKey(secrets, "https://b.example").token())
        val before = a.token()
        a.forget()
        assertNotEquals(before, a.token())
        // A store that can't keep anything still gives one steady key.
        val broken = FeedKey(object : app.contrail.core.store.SecretStore {
            override fun read(name: String): String? = null
            override fun write(name: String, value: String?) = Unit
        }, "https://a.example")
        assertEquals(broken.token(), broken.token())
    }
}
