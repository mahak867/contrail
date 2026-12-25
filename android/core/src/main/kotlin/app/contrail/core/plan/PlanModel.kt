package app.contrail.core.plan

import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.Serializable

/** What Premium adds. The ids are the server's (GET /v1/plan); an id this app doesn't know is ignored. */
enum class PremiumFeature(val id: String) {
    EarlyWarnings("early_warnings"),
    PlaneHistory("plane_history"),
    FullReplays("full_replays"),
    DetailedStats("detailed_stats"),
    FeedExtras("feed_extras"),
}

/** The answer of GET /v1/plan. */
@Serializable
data class PlanAnswer(
    val enabled: Boolean = false,
    val plan: String = "free",
    val features: List<String> = emptyList(),
    val state: String = "none",
    val source: String? = null,
    val period: String? = null,
    val expiresAt: Double? = null,
    val renews: Boolean = false,
    val offlineUntil: Double? = null,
    val badge: Boolean = true,
    val test: Boolean = false,
)

/** One subscription as Google Play describes it. The price always comes from Play, never from the app. */
data class PlayOffer(val productId: String, val period: Period, val price: String, val priceMicros: Long, val currency: String) {
    enum class Period { Monthly, Yearly }
}

data class PlanState(
    /** False until a server says plans are on: then no lock, price or Premium screen shows anywhere. */
    val enabled: Boolean = false,
    val premium: Boolean = false,
    val answer: PlanAnswer? = null,
    val offers: List<PlayOffer> = emptyList(),
    val offersProblem: String? = null,
    val busy: Boolean = false,
    /** A payment Play is still waiting for (cash or a slow UPI payment). */
    val pending: Boolean = false,
    val message: String? = null,
) {
    fun unlocked(feature: PremiumFeature): Boolean = !enabled || answer?.features?.contains(feature.id) == true
}

interface PlanModel {
    val state: StateFlow<PlanState>
    /** Asks the server when the last answer is over an hour old, or always with [force]. */
    fun refresh(force: Boolean = false)
    fun buy(offer: PlayOffer)
    fun restore()
    /** Opens Play's own subscriptions page, or says where the plan is managed. */
    fun manage()
    fun setBadge(show: Boolean)
    fun clearMessage()
}
