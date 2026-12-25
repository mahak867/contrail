package app.contrail.core.plan

import app.contrail.core.feed.FeedServer
import app.contrail.core.model.ContrailJson
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** A plan request that didn't work. [status] 0 means no answer came. */
class PlanException(val status: Int, val code: String?) : Exception("plan request failed ($status)") {
    /** The server or the network had trouble, so the same request may work later. */
    val passing: Boolean get() = status == 0 || status == 408 || status == 429 || status >= 500
}

/** The plan routes of a Contrail server. Every call throws [PlanException] and nothing else. */
interface PlanApi {
    suspend fun plan(): PlanAnswer
    /** Makes sure there is an account to buy for, and gives the id to attach to a Play purchase. */
    suspend fun googleAccountId(): String
    /** Null while Play still waits for the payment. [restore] moves the subscription here from another account. */
    suspend fun google(purchaseToken: String, restore: Boolean): PlanAnswer?
    suspend fun setBadge(show: Boolean)
}

/** Uses the feed's key, which goes only to [baseUrl]'s origin. Nothing here logs. */
class HttpPlanApi(baseUrl: String, private val token: () -> String, client: OkHttpClient) : PlanApi {
    private val base = requireNotNull(FeedServer.parse(baseUrl)) { "Not a server address" }
    private val http = client.newBuilder().followRedirects(false).followSslRedirects(false).cache(null)
        .callTimeout(30, TimeUnit.SECONDS).build()

    override suspend fun plan(): PlanAnswer = answer(send("GET", "plan").second)

    override suspend fun googleAccountId(): String = answer<Accounts>(send("POST", "plan/account", "{}").second).googleAccountId

    override suspend fun google(purchaseToken: String, restore: Boolean): PlanAnswer? {
        val body = buildJsonObject {
            put("purchaseToken", purchaseToken)
            if (restore) put("restore", true)
        }
        val (status, text) = send("POST", "plan/google", body.toString())
        return if (status == 202) null else answer(text)
    }

    override suspend fun setBadge(show: Boolean) {
        send("PUT", "plan/badge", buildJsonObject { put("show", show) }.toString())
    }

    private suspend fun send(method: String, path: String, body: String? = null): Pair<Int, String> {
        val request = Request.Builder().url(base.newBuilder().addPathSegments("v1/$path").build())
            .header("Authorization", "Bearer ${token()}")
            .header("Accept", "application/json")
            .header("User-Agent", "Contrail-Android/1.0")
            .method(method, body?.toRequestBody(JSON)).build()
        val (status, text) = try {
            http.newCall(request).answer()
        } catch (e: IOException) {
            throw PlanException(0, null)
        }
        if (status in 200..299) return status to text
        throw PlanException(status, runCatching { ContrailJson.decodeFromString<Refusal>(text).error }.getOrNull())
    }

    private inline fun <reified T> answer(text: String): T = try {
        ContrailJson.decodeFromString<T>(text)
    } catch (e: IllegalArgumentException) {
        // Something between the phone and the server answered in its place.
        throw PlanException(0, null)
    }

    private suspend fun Call.answer(): Pair<Int, String> = suspendCancellableCoroutine { waiting ->
        waiting.invokeOnCancellation { cancel() }
        enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                if (!waiting.isCancelled) waiting.resumeWithException(e)
            }

            override fun onResponse(call: Call, response: Response) {
                val answer = try {
                    response.use { it.code to it.body?.string().orEmpty() }
                } catch (e: IOException) {
                    return onFailure(call, e)
                }
                waiting.resume(answer)
            }
        })
    }

    @Serializable private data class Accounts(val googleAccountId: String)
    @Serializable private data class Refusal(val error: String? = null)

    private companion object {
        val JSON = "application/json; charset=utf-8".toMediaType()
    }
}
