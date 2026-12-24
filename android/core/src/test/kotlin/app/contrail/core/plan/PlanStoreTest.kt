package app.contrail.core.plan

import app.contrail.core.store.Clock
import app.contrail.core.store.MemorySecretStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

private const val DAY = 86_400_000L

@OptIn(ExperimentalCoroutinesApi::class)
class PlanStoreTest {
    private val monthly = PlayOffer("premium_monthly", PlayOffer.Period.Monthly, "₹99.00", 99_000_000, "INR")
    private val start = Instant.parse("2026-12-24T12:00:00Z")
    private val free = PlanAnswer(enabled = true)
    private fun premium(source: String = "google", renews: Boolean = true) = PlanAnswer(
        enabled = true, plan = "premium", features = PremiumFeature.entries.map { it.id }, state = "active", source = source, renews = renews,
        offlineUntil = (start.toEpochMilli() + 7 * DAY).toDouble(),
    )

    private inner class Server : PlanApi {
        val log = mutableListOf<String>()
        var answer = free
        var down: PlanException? = null
        var refuse: PlanException? = null
        var pending = false

        private fun note(what: String) {
            log += what
            down?.let { throw it }
        }

        override suspend fun plan() = note("plan").let { answer }
        override suspend fun googleAccountId() = note("account").let { "hashed-account" }
        override suspend fun google(purchaseToken: String, restore: Boolean): PlanAnswer? {
            note("google $purchaseToken${if (restore) " restore" else ""}")
            if (!restore) refuse?.let { throw it }
            if (pending) return null
            answer = premium()
            return answer
        }
        override suspend fun setBadge(show: Boolean) = note("badge $show")
    }

    private inner class Play : BillingGateway {
        val log = mutableListOf<String>()
        var owned: List<PlayPurchase>? = emptyList()
        var result = PlayResult.Done
        override val updates = MutableSharedFlow<PlayPurchase>(extraBufferCapacity = 4)
        override suspend fun offers(productIds: List<String>) = listOf(monthly)
        override suspend fun launch(offer: PlayOffer, accountId: String): PlayResult {
            log += "launch ${offer.productId} $accountId"
            return result
        }
        override suspend fun purchases() = owned
        override fun openSubscriptions() { log += "manage" }
    }

    private inner class Rig(val test: TestScope) {
        val secrets = MemorySecretStore()
        val server = Server()
        val play = Play()
        var later = 0L
        private val scopes = mutableListOf<CoroutineScope>()
        lateinit var store: PlanStore
        val state get() = store.state.value

        fun launch(url: String? = "https://feed.example.com"): PlanStore {
            scopes.forEach { it.cancel() }
            val dispatcher = StandardTestDispatcher(test.testScheduler)
            val scope = CoroutineScope(dispatcher + Job()).also { scopes += it }
            store = PlanStore(scope, secrets, play, listOf(monthly.productId), Clock { start.plusMillis(later) }, dispatcher) { server }
            store.connect(url)
            return store
        }

        fun close() = scopes.forEach { it.cancel() }
    }

    private fun plan(block: suspend TestScope.(Rig) -> Unit) = runTest {
        val rig = Rig(this)
        try {
            block(rig)
        } finally {
            rig.close()
        }
    }

    private fun PlanState.allOpen() = PremiumFeature.entries.all(::unlocked)

    @Test fun `with plans off or never heard of, everything is open and nothing is sold`() = plan { rig ->
        rig.server.answer = PlanAnswer(enabled = false)
        rig.launch()
        advanceUntilIdle()
        assertFalse(rig.state.enabled)
        assertTrue(rig.state.allOpen())
        assertEquals(emptyList<PlayOffer>(), rig.state.offers)

        rig.secrets.write("plan.answer", null)
        rig.server.down = PlanException(404, "not_found")
        rig.launch()
        advanceUntilIdle()
        assertTrue(!rig.state.enabled && rig.state.allOpen())
        rig.launch(url = null)
        advanceUntilIdle()
        assertTrue(!rig.state.enabled && rig.state.allOpen())
    }

    @Test fun `free locks what the server doesn't list, and offers carry Play's price`() = plan { rig ->
        rig.server.answer = free.copy(features = listOf("plane_history", "from_the_future"))
        rig.launch()
        advanceUntilIdle()
        assertTrue(rig.state.enabled && !rig.state.premium)
        assertTrue(rig.state.unlocked(PremiumFeature.PlaneHistory))
        assertFalse(rig.state.unlocked(PremiumFeature.EarlyWarnings))
        assertEquals("₹99.00", rig.state.offers.single().price)
    }

    @Test fun `offline a plan holds for its days, survives a restart, then waits for the server`() = plan { rig ->
        rig.server.answer = premium()
        rig.launch()
        advanceUntilIdle()
        assertTrue(rig.state.premium)
        for (error in listOf(PlanException(0, null), PlanException(500, null), PlanException(429, "rate_limited"))) {
            rig.server.down = error
            rig.store.refresh(force = true)
            advanceUntilIdle()
            assertTrue(rig.state.premium && rig.state.allOpen())
        }
        rig.later = 6 * DAY
        rig.launch()
        advanceUntilIdle()
        assertTrue(rig.state.premium)
        rig.later = 8 * DAY
        rig.store.refresh()
        advanceUntilIdle()
        assertFalse(rig.state.premium)
        assertTrue(rig.state.enabled && !rig.state.allOpen())
        rig.server.down = null
        rig.server.answer = premium().copy(offlineUntil = (start.toEpochMilli() + 15 * DAY).toDouble())
        rig.store.refresh()
        advanceUntilIdle()
        assertTrue(rig.state.premium)
    }

    @Test fun `asks again only when the answer is an hour old`() = plan { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.store.refresh()
        advanceUntilIdle()
        assertEquals(1, rig.server.log.count { it == "plan" })
        rig.later = 3_700_000
        rig.store.refresh()
        advanceUntilIdle()
        assertEquals(2, rig.server.log.count { it == "plan" })
    }

    @Test fun `buying asks for the account first and unlocks only on the server's word`() = plan { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.store.buy(monthly)
        rig.store.buy(monthly)
        assertTrue(rig.state.busy)
        advanceUntilIdle()
        assertEquals(listOf("launch premium_monthly hashed-account"), rig.play.log)
        assertFalse(rig.state.premium || rig.state.busy)
        rig.play.updates.emit(PlayPurchase("tok", listOf(monthly.productId)))
        advanceUntilIdle()
        assertTrue(rig.state.premium)
        assertEquals("Premium is on.", rig.state.message)
        assertEquals("google tok", rig.server.log.last())
        assertFalse(PlayPurchase("tok", emptyList()).toString().contains("tok"))
    }

    @Test fun `nobody pays twice for a plan from somewhere else, and nothing points to another way to pay`() = plan { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.answer = premium("razorpay")
        rig.store.buy(monthly)
        advanceUntilIdle()
        assertEquals(emptyList<String>(), rig.play.log)
        assertTrue(rig.state.premium)
        rig.store.clearMessage()
        rig.store.manage()
        val said = rig.state.message!!
        for (word in listOf("web", "http", "Razorpay", "Stripe", "price")) assertFalse(said.contains(word, ignoreCase = true))
        rig.server.answer = premium("google")
        rig.store.refresh(force = true)
        advanceUntilIdle()
        rig.store.manage()
        assertEquals(listOf("manage"), rig.play.log)
    }

    @Test fun `no purchase starts while the server can't be reached`() = plan { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.down = PlanException(0, null)
        rig.store.buy(monthly)
        advanceUntilIdle()
        assertEquals(emptyList<String>(), rig.play.log)
        assertEquals("Couldn't reach the server.", rig.state.message)
        assertFalse(rig.state.busy)
    }

    @Test fun `a slow payment is pending until Play says it went through`() = plan { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.pending = true
        rig.play.updates.emit(PlayPurchase("upi", listOf(monthly.productId), pending = true))
        advanceUntilIdle()
        assertTrue(rig.state.pending && !rig.state.premium)
        rig.server.pending = false
        rig.play.updates.emit(PlayPurchase("upi", listOf(monthly.productId)))
        advanceUntilIdle()
        assertTrue(!rig.state.pending && rig.state.premium)
    }

    @Test fun `a payment the server missed is sent at the next start`() = plan { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.server.down = PlanException(503, null)
        rig.play.updates.emit(PlayPurchase("tok", listOf(monthly.productId)))
        advanceUntilIdle()
        assertTrue(rig.state.message!!.startsWith("Your purchase is safe"))
        rig.server.down = null
        rig.play.owned = listOf(PlayPurchase("tok", listOf(monthly.productId)))
        rig.launch()
        advanceUntilIdle()
        assertTrue(rig.state.premium)
        assertNull(rig.state.message)
    }

    @Test fun `a subscription on another account moves only when asked to`() = plan { rig ->
        rig.server.refuse = PlanException(409, "on_another_account")
        rig.play.owned = listOf(PlayPurchase("tok", listOf(monthly.productId)))
        rig.launch()
        advanceUntilIdle()
        assertFalse(rig.state.premium)
        assertNull(rig.state.message)
        rig.play.updates.emit(rig.play.owned!!.single())
        advanceUntilIdle()
        assertTrue(rig.state.message!!.contains("Tap Restore"))
        assertFalse(rig.server.log.any { it.endsWith("restore") })
        rig.store.restore()
        advanceUntilIdle()
        assertTrue(rig.state.premium)
        assertEquals("google tok restore", rig.server.log.last())
    }

    @Test fun `restoring nothing says so, and Play being away is not nothing`() = plan { rig ->
        rig.launch()
        advanceUntilIdle()
        rig.store.restore()
        advanceUntilIdle()
        assertEquals("There is no subscription to restore on this Google account.", rig.state.message)
        rig.play.owned = null
        rig.store.restore()
        advanceUntilIdle()
        assertEquals("Google Play couldn't be reached. Try again in a moment.", rig.state.message)
    }

    @Test fun `the badge switches at once and back when it didn't go through`() = plan { rig ->
        rig.server.answer = premium()
        rig.launch()
        advanceUntilIdle()
        rig.store.setBadge(false)
        assertFalse(rig.state.answer!!.badge)
        advanceUntilIdle()
        assertFalse(rig.state.answer!!.badge)
        rig.server.down = PlanException(0, null)
        rig.store.setBadge(true)
        advanceUntilIdle()
        assertFalse(rig.state.answer!!.badge)
        assertTrue(rig.state.premium)
    }

    @Test fun `a plan saved for one server is not used on another`() = plan { rig ->
        rig.server.answer = premium()
        rig.launch()
        advanceUntilIdle()
        rig.server.down = PlanException(0, null)
        rig.store.connect("https://other.example.com")
        advanceUntilIdle()
        assertNull(rig.state.answer)
    }

    @Test fun `the plan API speaks the server's language`() = runBlocking {
        val web = MockWebServer()
        try {
            val key = "a".repeat(64)
            val api = HttpPlanApi(web.url("/").toString(), { key }, OkHttpClient())
            web.enqueue(MockResponse().setBody("""{"enabled":true,"plan":"premium","features":["early_warnings"],"state":"active","source":"apple","period":"yearly","expiresAt":1829600000000,"renews":true,"offlineUntil":1798700000000,"badge":true,"test":false}"""))
            assertEquals("apple", api.plan().source)
            assertEquals("Bearer $key", web.takeRequest().getHeader("Authorization"))
            web.enqueue(MockResponse().setBody("""{"appleAccountToken":"u","googleAccountId":"g"}"""))
            assertEquals("g", api.googleAccountId())
            assertEquals("/v1/plan/account", web.takeRequest().path)
            web.enqueue(MockResponse().setResponseCode(202).setBody("""{"pending":true}"""))
            assertNull(api.google("tok", restore = false))
            assertEquals("""{"purchaseToken":"tok"}""", web.takeRequest().body.readUtf8())
            web.enqueue(MockResponse().setResponseCode(409).setBody("""{"error":"on_another_account"}"""))
            val e = runCatching { api.google("tok", restore = true) }.exceptionOrNull() as PlanException
            assertEquals("on_another_account", e.code)
            assertFalse(e.passing)
            assertEquals("""{"purchaseToken":"tok","restore":true}""", web.takeRequest().body.readUtf8())
            web.enqueue(MockResponse().setBody("{}"))
            api.setBadge(false)
            web.takeRequest().let { assertEquals("""PUT /v1/plan/badge {"show":false}""", "${it.method} ${it.path} ${it.body.readUtf8()}") }
        } finally {
            web.shutdown()
        }
    }
}
