package app.contrail.core.feed

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.launch

internal data class Page<T>(val items: List<T>, val next: String?)

/** Joining pages, where a post may turn up twice because newer ones pushed it down a page in between. */
internal object Paging {
    fun <T> append(shown: List<T>, page: List<T>, id: (T) -> String): List<T> = (shown + page).distinctBy(id)

    /**
     * A fresh first page over the list on screen. Where it reaches posts already there, the ones below stay with
     * their cursor, so refreshing neither moves the list nor throws away what was scrolled to. Otherwise there is a
     * gap, and the fresh page stands alone.
     */
    fun <T> refreshed(fresh: Page<T>, shown: List<T>, shownNext: String?, id: (T) -> String): Page<T> {
        val top = fresh.items.distinctBy(id)
        val last = top.lastOrNull() ?: return Page(emptyList(), null)
        if (fresh.next == null) return Page(top, null)
        val at = shown.indexOfFirst { id(it) == id(last) }
        if (at < 0) return Page(top, fresh.next)
        val known = top.mapTo(HashSet(), id)
        val below = shown.drop(at + 1).filter { id(it) !in known }
        return if (below.isEmpty()) Page(top, fresh.next) else Page(top + below, shownNext)
    }

    /** A post's likes split over two pages of activity become one line again. */
    fun appendActivity(shown: List<ActivityGroup>, page: List<ActivityGroup>): List<ActivityGroup> {
        val lines = LinkedHashMap<String, ActivityGroup>()
        for (g in shown + page) {
            val a = lines[g.key]
            lines[g.key] = if (a == null || (a.newestId == g.newestId && a.oldestId == g.oldestId)) g else a.copy(
                actors = (a.actors + g.actors).distinctBy { it.id }.take(3),
                count = maxOf(a.count, g.count),
                unread = a.unread || g.unread,
                createdAt = maxOf(a.createdAt, g.createdAt),
                newestId = maxOf(a.newestId, g.newestId),
                oldestId = minOf(a.oldestId, g.oldestId),
            )
        }
        return lines.values.toList()
    }
}

/**
 * One list that loads in pages. What is on screen survives any failure; one request of each sort runs at a time; and
 * a cancelled load can't write a late answer over what replaced it. Used from the store's own thread only.
 */
internal class Pager<T>(
    private val scope: CoroutineScope,
    private val fetch: suspend (cursor: String?) -> Page<T>,
    private val problemOf: (Exception) -> FeedProblem,
    private val changed: (Listing<T>) -> Unit,
    private val join: (shown: List<T>, page: List<T>) -> List<T>,
    private val first: (fresh: Page<T>, shown: List<T>, shownNext: String?) -> Page<T> = { fresh, _, _ -> fresh },
) {
    var listing = Listing<T>()
        private set
    var next: String? = null
        private set
    private var refreshing: Job? = null
    private var adding: Job? = null

    private fun set(value: Listing<T>) {
        if (value == listing) return
        listing = value
        changed(value)
    }

    /** Items kept from an earlier run of the app, until a load answers. */
    fun restore(items: List<T>, cursor: String?) {
        if (listing.loaded || listing.items.isNotEmpty()) return
        next = cursor
        set(listing.copy(items = items, hasMore = cursor != null, stale = true))
    }

    /** Loads the first page; a refresh already running is joined. */
    fun refresh(): Job {
        refreshing?.takeIf { it.isActive }?.let { return it }
        adding?.cancel()
        set(listing.copy(loading = true, loadingMore = false, problem = null))
        return scope.launch {
            try {
                val page = first(fetch(null), listing.items, next)
                next = page.next
                set(Listing(items = page.items, loaded = true, hasMore = page.next != null))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                set(listing.copy(loading = false, stale = listing.items.isNotEmpty(), problem = problemOf(e)))
            }
        }.also { refreshing = it }
    }

    fun loadMore() {
        if (refreshing?.isActive == true || adding?.isActive == true) return
        // Nothing ever arrived: this is "Try again".
        if (!listing.loaded && listing.items.isEmpty()) {
            refresh()
            return
        }
        if (next == null) return
        set(listing.copy(loadingMore = true, problem = null))
        adding = scope.launch {
            try {
                // A page of nothing but repeats would leave the list as it was, and nobody would ask for the next one.
                var tries = 0
                do {
                    val page = fetch(next)
                    val items = join(listing.items, page.items)
                    val grew = items.size > listing.items.size
                    next = page.next
                    set(listing.copy(items = items, hasMore = page.next != null))
                } while (!grew && next != null && ++tries < 4)
                set(listing.copy(loadingMore = false))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                set(listing.copy(loadingMore = false, problem = problemOf(e)))
            }
        }
    }

    /** Stops loading and keeps what is there. */
    fun cancel() {
        refreshing?.cancel()
        adding?.cancel()
        set(listing.copy(loading = false, loadingMore = false))
    }

    fun edit(change: (List<T>) -> List<T>) = set(listing.copy(items = change(listing.items)))

    val isLoading: Boolean get() = refreshing?.isActive == true
}

/**
 * On and off switches that show at once and settle on the server (a like, a follow). Each target has at most one
 * request in flight; taps meanwhile only change the wish, and when the answer comes the last wish is sent if it
 * still differs. A refusal puts back the last state the server confirmed.
 */
internal class Wishes(
    private val scope: CoroutineScope,
    private val send: suspend (id: String, on: Boolean) -> Unit,
    private val show: (id: String, on: Boolean) -> Unit,
    private val problemOf: (Exception) -> FeedProblem,
) {
    private class Wish(var confirmed: Boolean, var wanted: Boolean) {
        lateinit var done: Deferred<FeedProblem?>
    }

    private val wishes = HashMap<String, Wish>()

    /** What the person last asked for, while it isn't settled. */
    fun wanted(id: String): Boolean? = wishes[id]?.wanted

    fun set(id: String, on: Boolean, before: Boolean): Deferred<FeedProblem?> {
        wishes[id]?.let {
            it.wanted = on
            show(id, on)
            return it.done
        }
        val wish = Wish(confirmed = before, wanted = on)
        wishes[id] = wish
        show(id, on)
        wish.done = scope.async { settle(id, wish) }
        return wish.done
    }

    private suspend fun settle(id: String, wish: Wish): FeedProblem? {
        try {
            while (wish.wanted != wish.confirmed) {
                val sent = wish.wanted
                send(id, sent)
                wish.confirmed = sent
            }
            return null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return problemOf(e)
        } finally {
            wishes.remove(id)
            show(id, wish.confirmed)
        }
    }
}
