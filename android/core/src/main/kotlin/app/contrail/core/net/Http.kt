package app.contrail.core.net

import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Response
import java.io.IOException
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneOffset
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal class HttpAnswer(val code: Int, val body: String)

/** Runs the call, reads the whole answer, and drops the connection when the coroutine is cancelled. */
internal suspend fun Call.answer(): HttpAnswer = suspendCancellableCoroutine { waiting ->
    waiting.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) {
            if (!waiting.isCancelled) waiting.resumeWithException(e)
        }

        override fun onResponse(call: Call, response: Response) {
            val result = runCatching { response.use { HttpAnswer(it.code, it.body?.string().orEmpty()) } }
            if (!waiting.isCancelled) result.fold(waiting::resume, waiting::resumeWithException)
        }
    })
}

// Loose reading of other people's JSON: a missing or odd field is null, never a failure.

internal fun JsonElement?.obj(key: String): JsonObject? = (this as? JsonObject)?.get(key) as? JsonObject
internal fun JsonElement?.list(key: String): List<JsonElement> = ((this as? JsonObject)?.get(key) as? JsonArray).orEmpty()
internal fun JsonElement?.str(key: String): String? = primitive(key)?.contentOrNull?.trim()?.ifEmpty { null }
internal fun JsonElement?.num(key: String): Double? = primitive(key)?.doubleOrNull?.takeIf { it.isFinite() }
internal fun JsonElement?.flag(key: String): Boolean = primitive(key)?.booleanOrNull == true
private fun JsonElement?.primitive(key: String): JsonPrimitive? = (this as? JsonObject)?.get(key) as? JsonPrimitive

private val timestamp = Regex("(\\d{4}-\\d{2}-\\d{2})[T ](\\d{2}:\\d{2}(?::\\d{2}(?:\\.\\d+)?)?) ?(Z|[+-]\\d{2}(?::?\\d{2})?)")

/** "2026-06-01 10:00Z", "2026-06-01T10:00:00+01:00". Null without a zone, since the moment would be a guess. */
internal fun parseTimestamp(text: String?): Instant? {
    val (day, time, zone) = timestamp.matchEntire(text ?: return null)?.destructured ?: return null
    return runCatching { LocalDateTime.parse("${day}T$time").toInstant(ZoneOffset.of(zone)) }.getOrNull()
}
