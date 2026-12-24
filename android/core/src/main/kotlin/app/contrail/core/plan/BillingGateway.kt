package app.contrail.core.plan

import kotlinx.coroutines.flow.Flow

/** One subscription Google Play knows this Google account bought. [token] is what the server checks it with. */
class PlayPurchase(val token: String, val productIds: List<String>, /** Cash or a slow UPI payment Play still waits for. */ val pending: Boolean = false) {
    /** Without the token, so it can't end up in a log. */
    override fun toString() = "PlayPurchase($productIds, pending=$pending)"
}

/** How Play's payment sheet ended. What was bought arrives through [BillingGateway.updates]. */
enum class PlayResult { Done, Cancelled, AlreadyOwned, Failed }

/**
 * Google Play Billing, as much of it as the core needs. It never acknowledges a purchase: the Contrail server does
 * that once it has recorded it, and Play refunds one nobody acknowledged.
 */
interface BillingGateway {
    /** The subscriptions on sale with Play's own prices. Empty when Play can't be reached. */
    suspend fun offers(productIds: List<String>): List<PlayOffer>
    /** Shows Play's sheet and returns when it closes. [accountId] goes with the purchase as the obfuscated account id. */
    suspend fun launch(offer: PlayOffer, accountId: String): PlayResult
    /** What this Google account has now. Null when Play can't be reached, which is not the same as nothing. */
    suspend fun purchases(): List<PlayPurchase>?
    /** Purchases as Play reports them: a new one, or a pending one that went through. */
    val updates: Flow<PlayPurchase>
    /** Opens Play's own page for this app's subscriptions. */
    fun openSubscriptions()
}
