package app.contrail.platform

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import app.contrail.core.plan.BillingGateway
import app.contrail.core.plan.PlayOffer
import app.contrail.core.plan.PlayPurchase
import app.contrail.core.plan.PlayResult
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.resume

/**
 * Subscriptions through Google Play. It never acknowledges a purchase: the server does once it has recorded it, and
 * Play gives the money back for one nobody acknowledged.
 */
class PlayBilling(private val context: Context) : BillingGateway, PurchasesUpdatedListener {
    private class OnSale(val details: ProductDetails, val offerToken: String)

    /** The activity on screen, which Play's sheet opens over. Held weakly: this outlives every activity. */
    private var activity = WeakReference<Activity>(null)
    private val onSale = ConcurrentHashMap<String, OnSale>()
    private val connecting = Mutex()
    @Volatile private var sheet: CompletableDeferred<PlayResult>? = null

    private val mutableUpdates = MutableSharedFlow<PlayPurchase>(extraBufferCapacity = 16)
    override val updates: Flow<PlayPurchase> = mutableUpdates.asSharedFlow()

    /** Made on first use, so nothing touches Play until a server says plans are on. */
    private val client: BillingClient by lazy {
        BillingClient.newBuilder(context)
            .setListener(this)
            .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
            .enableAutoServiceReconnection()
            .build()
    }

    fun onScreen(shown: Activity) { activity = WeakReference(shown) }

    override suspend fun offers(productIds: List<String>): List<PlayOffer> {
        if (productIds.isEmpty() || !connected()) return emptyList()
        val products = productIds.map {
            QueryProductDetailsParams.Product.newBuilder().setProductId(it).setProductType(BillingClient.ProductType.SUBS).build()
        }
        val params = QueryProductDetailsParams.newBuilder().setProductList(products).build()
        val found = suspendCancellableCoroutine<List<ProductDetails>> { waiting ->
            client.queryProductDetailsAsync(params) { result, answer ->
                if (waiting.isActive) waiting.resume(if (result.isOk) answer.productDetailsList else emptyList())
            }
        }
        return found.mapNotNull(::offer)
    }

    /** The plain base plan at its full price. A trial or a discount would need its own words on the Premium screen. */
    private fun offer(details: ProductDetails): PlayOffer? {
        val plan = details.subscriptionOfferDetails?.firstOrNull { it.offerId == null } ?: return null
        val price = plan.pricingPhases.pricingPhaseList.lastOrNull { it.recurrenceMode == ProductDetails.RecurrenceMode.INFINITE_RECURRING } ?: return null
        val period = when (price.billingPeriod) {
            "P1M" -> PlayOffer.Period.Monthly
            "P1Y" -> PlayOffer.Period.Yearly
            else -> return null
        }
        onSale[details.productId] = OnSale(details, plan.offerToken)
        return PlayOffer(details.productId, period, price.formattedPrice, price.priceAmountMicros, price.priceCurrencyCode)
    }

    override suspend fun launch(offer: PlayOffer, accountId: String): PlayResult = withContext(Dispatchers.Main) {
        val over = activity.get()?.takeUnless { it.isFinishing || it.isDestroyed }
        val sale = onSale[offer.productId]
        if (over == null || sale == null || !connected()) return@withContext PlayResult.Failed
        val product = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(sale.details).setOfferToken(sale.offerToken).build()
        val params = BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(product)).setObfuscatedAccountId(accountId).build()
        val closing = CompletableDeferred<PlayResult>().also { sheet = it }
        val opened = client.launchBillingFlow(over, params)
        if (!opened.isOk) {
            sheet = null
            return@withContext outcome(opened)
        }
        closing.await()
    }

    override fun onPurchasesUpdated(result: BillingResult, purchases: MutableList<Purchase>?) {
        if (result.isOk) purchases.orEmpty().mapNotNull(::read).forEach { mutableUpdates.tryEmit(it) }
        // Nobody waits when a payment made earlier goes through.
        sheet?.complete(outcome(result))
        sheet = null
    }

    override suspend fun purchases(): List<PlayPurchase>? {
        if (!connected()) return null
        val params = QueryPurchasesParams.newBuilder().setProductType(BillingClient.ProductType.SUBS).build()
        return suspendCancellableCoroutine<List<PlayPurchase>?> { waiting ->
            client.queryPurchasesAsync(params) { result, purchases ->
                if (waiting.isActive) waiting.resume(if (result.isOk) purchases.mapNotNull(::read) else null)
            }
        }
    }

    private fun read(purchase: Purchase): PlayPurchase? = when (purchase.purchaseState) {
        Purchase.PurchaseState.PURCHASED -> PlayPurchase(purchase.purchaseToken, purchase.products)
        Purchase.PurchaseState.PENDING -> PlayPurchase(purchase.purchaseToken, purchase.products, pending = true)
        else -> null
    }

    private fun outcome(result: BillingResult): PlayResult = when (result.responseCode) {
        BillingClient.BillingResponseCode.OK -> PlayResult.Done
        BillingClient.BillingResponseCode.USER_CANCELED -> PlayResult.Cancelled
        BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED -> PlayResult.AlreadyOwned
        else -> PlayResult.Failed
    }

    private val BillingResult.isOk: Boolean get() = responseCode == BillingClient.BillingResponseCode.OK

    /** The library reconnects by itself later on; only the first connection is made here. False without Google Play. */
    private suspend fun connected(): Boolean = connecting.withLock {
        if (client.isReady) return@withLock true
        withTimeoutOrNull(CONNECT_MILLIS) {
            suspendCancellableCoroutine<Boolean> { waiting ->
                client.startConnection(object : BillingClientStateListener {
                    override fun onBillingSetupFinished(result: BillingResult) {
                        if (waiting.isActive) waiting.resume(result.isOk)
                    }

                    override fun onBillingServiceDisconnected() {
                        if (waiting.isActive) waiting.resume(false)
                    }
                })
            }
        } ?: false
    }

    override fun openSubscriptions() {
        val page = Uri.parse("https://play.google.com/store/account/subscriptions?package=${context.packageName}")
        try {
            context.startActivity(Intent(Intent.ACTION_VIEW, page).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: ActivityNotFoundException) {
            // A phone without a browser or Play has no subscriptions to show either.
        }
    }

    private companion object {
        const val CONNECT_MILLIS = 10_000L
    }
}
