package app.contrail.core.plan

import app.contrail.core.i18n.tr
import app.contrail.core.model.ContrailJson
import app.contrail.core.store.Clock
import app.contrail.core.store.SecretStore
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

/**
 * What this person's plan unlocks. Only the server's answer unlocks anything; a purchase on the device is just
 * something to send to it. The last answer is kept in the secret store and holds until its `offlineUntil`, and no
 * error ever locks what it allowed. While the server never said that plans are on, everything is open and nothing
 * about Premium shows.
 *
 * [scope] runs on one thread, like the feed's. The app calls [connect] at start and when the server changes, and
 * [refresh] with force when the feed account changes (linking a device can bring a plan with it).
 */
class PlanStore(
    private val scope: CoroutineScope,
    private val secrets: SecretStore,
    private val billing: BillingGateway,
    private val productIds: List<String>,
    private val clock: Clock,
    private val io: CoroutineDispatcher,
    private val serverApi: (url: String) -> PlanApi,
) : PlanModel {
    @Serializable
    private data class Saved(val server: String, val answer: PlanAnswer, val at: Long)

    private val mutableState = MutableStateFlow(PlanState())
    override val state: StateFlow<PlanState> = mutableState.asStateFlow()

    private var server: String? = null
    private var api: PlanApi? = null
    private var saved: Saved? = null
    private var loading: Job? = null
    private var again = false
    private var acting: Job? = null
    /** Purchases the server has recorded since the app started. */
    private val recorded = HashSet<String>()
    /** Purchases Play still waits to be paid for. */
    private val unpaid = HashSet<String>()
    private val writing = Mutex()
    private val badgeLine = Mutex()

    init {
        scope.launch { billing.updates.collect { purchase -> bought(purchase) } }
    }

    /** The plan of this server, or nothing at all without one (no address, sample mode). */
    fun connect(url: String?) {
        if (url == server) return
        server = url
        loading?.cancel()
        acting?.cancel()
        recorded.clear()
        unpaid.clear()
        saved = null
        api = url?.let(serverApi)
        mutableState.value = PlanState()
        if (url == null) return
        loading = scope.launch {
            val text = withContext(io) { secrets.read(KEY) }
            saved = text?.let { runCatching { ContrailJson.decodeFromString<Saved>(it) }.getOrNull() }?.takeIf { it.server == url }
            show()
            load()
        }
    }

    override fun refresh(force: Boolean) {
        show()
        if (api == null) return
        val age = clock.now().toEpochMilli() - (saved?.at ?: 0)
        if (!force && age in 0 until FRESH_FOR) return
        if (loading?.isActive == true) {
            // What is on its way may have been asked before the change this is about.
            if (force) again = true
            return
        }
        loading = scope.launch { load() }
    }

    private suspend fun load() {
        do {
            again = false
            try {
                keep(call { plan() })
            } catch (_: PlanException) {
                // The last answer still holds, and [show] knows for how long.
                show()
            }
        } while (again)
        if (!state.value.enabled) return
        sendUnrecorded()
        loadOffers()
    }

    /** What Play has and the server hasn't confirmed: a payment made just before the app or the connection went. */
    private suspend fun sendUnrecorded() {
        val purchases = billing.purchases() ?: return
        // A payment that was called off is no longer listed.
        unpaid.retainAll(purchases.mapTo(HashSet()) { it.token })
        mutableState.update { it.copy(pending = unpaid.isNotEmpty()) }
        for (purchase in purchases) {
            if (purchase.token in recorded) continue
            try {
                record(purchase, restore = false)
            } catch (e: PlanException) {
                // Nobody asked for this just now, so nothing is said. Restore explains it.
                if (e.passing) return
            }
        }
    }

    private suspend fun loadOffers() {
        if (state.value.offers.isNotEmpty()) return
        val offers = billing.offers(productIds).sortedBy { it.period }
        val problem = if (offers.isEmpty()) tr("Google Play couldn't be reached. Try again in a moment.") else null
        mutableState.update { it.copy(offers = offers, offersProblem = problem) }
    }

    override fun buy(offer: PlayOffer) = act {
        // Asked again first, so nobody pays twice for a plan they already have from another device.
        val current = call { plan() }.also { keep(it) }
        when {
            !current.enabled -> return@act null
            state.value.premium && current.renews -> return@act alreadyPremium(current)
        }
        val account = call { googleAccountId() }
        when (billing.launch(offer, account)) {
            // The purchase itself comes through updates, sometimes a moment later.
            PlayResult.Done, PlayResult.Cancelled -> null
            PlayResult.AlreadyOwned -> tr("This Google account already has a subscription. Tap Restore to use it here.")
            PlayResult.Failed -> tr("Google Play couldn't start the purchase. You haven't been charged.")
        }
    }

    private suspend fun bought(purchase: PlayPurchase) {
        if (api == null) return
        val message = try {
            record(purchase, restore = false)
            if (state.value.premium) tr("Premium is on.") else null
        } catch (e: PlanException) {
            when {
                e.passing -> tr("Your purchase is safe with Google Play. Contrail turns Premium on as soon as it reaches the server.")
                else -> refusal(e)
            }
        }
        if (message != null) mutableState.update { it.copy(message = message) }
    }

    override fun restore() = act {
        val purchases = billing.purchases() ?: return@act tr("Google Play couldn't be reached. Try again in a moment.")
        purchases.forEach { record(it, restore = true) }
        // The plan may also come from another device on the same account.
        if (purchases.isEmpty()) keep(call { plan() })
        when {
            state.value.premium -> tr("Premium is on.")
            state.value.pending -> null
            else -> tr("There is no subscription to restore on this Google account.")
        }
    }

    /** Hands a purchase to the server. Never acknowledged here, whatever it says. */
    private suspend fun record(purchase: PlayPurchase, restore: Boolean) {
        val answer = call { google(purchase.token, restore) }
        if (answer == null) unpaid += purchase.token else unpaid -= purchase.token
        mutableState.update { it.copy(pending = unpaid.isNotEmpty()) }
        if (answer == null) return
        recorded += purchase.token
        keep(answer)
    }

    override fun manage() {
        val answer = saved?.answer ?: return
        if (answer.source == null || answer.source == "google") billing.openSubscriptions()
        else mutableState.update { it.copy(message = managedElsewhere) }
    }

    /** Where it was bought is all that is said: Play's rules allow no pointer to another way to pay. */
    private val managedElsewhere get() = tr("This plan wasn't bought through Google Play. You can manage it where you started it.")

    private fun alreadyPremium(answer: PlanAnswer): String =
        if (answer.source == "google") tr("You already have Premium.") else managedElsewhere

    override fun setBadge(show: Boolean) {
        val before = saved ?: return
        if (before.answer.badge == show) return
        // Shown at once, so a quick second tap starts from what is on screen.
        saved = before.copy(answer = before.answer.copy(badge = show))
        show()
        scope.launch {
            badgeLine.withLock {
                try {
                    call { setBadge(show) }
                } catch (_: PlanException) {
                    saved = saved?.let { it.copy(answer = it.answer.copy(badge = !show)) }
                    show()
                    mutableState.update { it.copy(message = tr("That didn't go through. Try again when you're connected.")) }
                }
                write()
            }
        }
    }

    override fun clearMessage() = mutableState.update { it.copy(message = null) }

    /** One purchase or restore at a time; the message is what it returns or why it failed. */
    private fun act(block: suspend () -> String?) {
        if (api == null || acting?.isActive == true) return
        mutableState.update { it.copy(busy = true, message = null) }
        acting = scope.launch {
            val message = try {
                block()
            } catch (e: PlanException) {
                refusal(e)
            }
            mutableState.update { it.copy(busy = false, message = message ?: it.message) }
        }
    }

    private fun refusal(e: PlanException): String = when {
        e.code == "on_another_account" ->
            tr("This subscription belongs to another Contrail account. Tap Restore to move it to this one.")
        e.code == "test_purchase" -> tr("Test purchases don't work with this server.")
        e.code == "bad_token" -> tr("The server couldn't confirm this purchase with Google Play.")
        e.status == 0 -> tr("Couldn't reach the server.")
        e.passing -> tr("The server is busy. Try again in a minute.")
        else -> tr("The server answered %@ (%@).", e.status, e.code ?: "error")
    }

    private suspend fun <T> call(block: suspend PlanApi.() -> T): T {
        val to = api ?: throw PlanException(0, null)
        return withContext(io) { to.block() }
    }

    private suspend fun keep(answer: PlanAnswer) {
        saved = Saved(server ?: return, answer, clock.now().toEpochMilli())
        show()
        write()
    }

    private suspend fun write() = writing.withLock {
        val now = saved ?: return
        withContext(io) { secrets.write(KEY, ContrailJson.encodeToString(now)) }
    }

    /** Works out what is unlocked right now from the last answer and the time. */
    private fun show() {
        val answer = saved?.answer
        val holds = answer != null && (answer.offlineUntil == null || clock.now().toEpochMilli() < answer.offlineUntil)
        // Kept past its time without word from the server, a paid plan counts as free until it answers.
        val current = if (answer == null || holds) answer else answer.copy(plan = "free", features = emptyList())
        mutableState.update {
            it.copy(enabled = current?.enabled == true, premium = current?.enabled == true && current.plan == "premium", answer = current)
        }
    }

    private companion object {
        const val KEY = "plan.answer"
        /** The app asks again on coming to the front when the last answer is older than this. */
        const val FRESH_FOR = 3600_000L
    }
}
