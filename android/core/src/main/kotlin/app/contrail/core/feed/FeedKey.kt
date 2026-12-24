package app.contrail.core.feed

import app.contrail.core.store.SecretStore
import okio.ByteString.Companion.encodeUtf8
import java.security.SecureRandom

/**
 * This device's key to its feed account on one server: 256 random bits, made when first needed. The server only ever
 * stores its SHA-256. Each server gets a key of its own, so one server can't act as you on another, and it is never
 * the flight-data key or anything worked out from one.
 */
class FeedKey(private val secrets: SecretStore, server: String, private val random: SecureRandom = SecureRandom()) {
    private val name = "feed.key." + server.encodeUtf8().sha256().hex().take(16)
    private var unsaved: String? = null

    /** The key as 64 hex digits, the way the server takes it. */
    fun token(): String = synchronized(lock) {
        stored() ?: unsaved ?: make()
    }

    val exists: Boolean get() = synchronized(lock) { stored() != null }

    /** After the account is deleted: the next account on this device starts with a new key. */
    fun forget() = synchronized(lock) {
        unsaved = null
        secrets.write(name, null)
    }

    private fun stored(): String? = secrets.read(name)?.takeIf { SHAPE.matches(it) }

    private fun make(): String {
        val bytes = ByteArray(32).also(random::nextBytes)
        val key = bytes.joinToString("") { "%02x".format(it) }
        secrets.write(name, key)
        // A store that can't keep it still gets one steady key for as long as the app runs.
        if (stored() == null) unsaved = key
        return key
    }

    private companion object {
        val SHAPE = Regex("[0-9a-f]{64}")
        /** Shared, so the feed and the plan asking at the same moment can't each make a key. */
        val lock = Any()
    }
}
