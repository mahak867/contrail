package app.contrail.core.feed

import app.contrail.core.feed.FeedProblem.Kind
import app.contrail.core.store.Clock
import app.contrail.core.store.Connectivity
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.withContext

/** What the server counts separately, so being told to wait with one doesn't hold up the others. */
internal enum class Limit { Read, Post, Like, Comment, Follow, Report, Account }

/**
 * Every request goes through here: off the main thread, never before a Retry-After has passed, and with "You're
 * offline" said only when the device itself has no connection. Fails with [FeedException] and nothing else.
 */
internal class FeedCalls(
    val api: FeedApi,
    private val clock: Clock,
    private val connectivity: Connectivity,
    private val io: CoroutineDispatcher,
    private val answered: () -> Unit,
    private val failed: (FeedException) -> Unit,
) {
    private val until = HashMap<Limit, Long>()

    suspend fun <T> run(limit: Limit, block: suspend FeedApi.() -> T): T {
        val left = (until[limit] ?: 0) - clock.now().toEpochMilli()
        if (left > 0) throw FeedException(FeedProblems.rateLimited(((left + 999) / 1000).toInt()))
        try {
            return withContext(io) { api.block() }.also { answered() }
        } catch (e: FeedException) {
            val problem = e.problem
            if (problem.kind == Kind.RateLimited) {
                until[limit] = clock.now().toEpochMilli() + (problem.retryAfterSeconds ?: 60) * 1000L
            }
            val shown = if (problem.kind == Kind.Offline && connectivity.isOnline()) FeedException(FeedProblems.unreachable, e.code) else e
            failed(shown)
            throw shown
        }
    }
}
