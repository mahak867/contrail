package app.contrail.core.feed

import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Where the feed comes from. */
sealed interface FeedSource {
    /** No server address: nothing is asked and the screen says so. */
    data object None : FeedSource
    data class Server(val url: String) : FeedSource
    /** Invented people and posts, in memory. */
    data object Sample : FeedSource
}

object FeedServer {
    /** The address with no trailing slash, or null unless it is https (plain http only on this machine, for tests). */
    fun clean(raw: String): String? = parse(raw)?.toString()?.trimEnd('/')

    internal fun parse(raw: String): HttpUrl? {
        val url = raw.trim().toHttpUrlOrNull() ?: return null
        val local = url.host == "localhost" || url.host == "127.0.0.1"
        if (!url.isHttps && !local) return null
        if (url.username.isNotEmpty() || url.password.isNotEmpty() || url.query != null || url.fragment != null) return null
        return url
    }

    internal fun sameOrigin(a: HttpUrl, b: HttpUrl): Boolean = a.scheme == b.scheme && a.host == b.host && a.port == b.port
}
