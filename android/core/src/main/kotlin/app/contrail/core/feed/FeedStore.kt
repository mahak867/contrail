package app.contrail.core.feed

import app.contrail.core.feed.FeedProblem.Kind
import app.contrail.core.store.Clock
import app.contrail.core.store.Connectivity
import app.contrail.core.store.FileStore
import app.contrail.core.store.MemoryFileStore
import app.contrail.core.store.SecretStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.UUID
import kotlin.random.Random

/**
 * The feed's state, from a server or from sample posts. [scope] must run on one thread (the main one in the app):
 * everything here is read and changed on it, and [io] does the disk and network work. The app calls [connect] at
 * start and whenever the server address or sample mode changes, and [connectivityChanged] when the network comes or
 * goes. Nothing is asked of any server before [connect].
 */
class FeedStore(
    private val scope: CoroutineScope,
    private val files: FileStore,
    private val secrets: SecretStore,
    private val clock: Clock,
    private val connectivity: Connectivity,
    private val io: CoroutineDispatcher,
    private val jitter: () -> Double = { Random.nextDouble(0.5, 1.0) },
    /** Makes the api for a server address and the key to use there. */
    private val serverApi: (url: String, key: FeedKey) -> FeedApi,
) : FeedModel {
    private val mutableState = MutableStateFlow(FeedState(online = connectivity.isOnline()))
    override val state: StateFlow<FeedState> = mutableState.asStateFlow()
    private val mutableNotices = MutableSharedFlow<FeedProblem>(extraBufferCapacity = 8)
    override val notices: Flow<FeedProblem> = mutableNotices.asSharedFlow()

    private var source: FeedSource? = null
    private var session: Session? = null
    private var myRoutes: List<String> = emptyList()

    /** What screens hold on to outlives a change of server: they are emptied, not replaced. */
    private val commentFlows = HashMap<String, MutableStateFlow<CommentsState>>()
    private val profileFlows = HashMap<String, MutableStateFlow<ProfileState>>()
    private val peopleFlows = HashMap<Pair<String, PeopleKind>, MutableStateFlow<Listing<FeedPerson>>>()
    private val activityFlow = MutableStateFlow(ActivityState())

    /** Starts over with another place to get the feed from. The same one again changes nothing. */
    fun connect(to: FeedSource) {
        val next = if (to is FeedSource.Server) FeedServer.clean(to.url)?.let(FeedSource::Server) ?: FeedSource.None else to
        if (next == source) return
        source = next
        open(next)
    }

    private fun open(from: FeedSource, signedIn: Boolean = true) {
        session?.close()
        session = null
        commentFlows.values.forEach { it.value = CommentsState() }
        profileFlows.values.forEach { it.value = ProfileState() }
        peopleFlows.values.forEach { it.value = Listing() }
        activityFlow.value = ActivityState()
        val online = connectivity.isOnline()
        when (from) {
            FeedSource.None -> mutableState.value = FeedState(FeedAvailability.NotConfigured, online)
            is FeedSource.Server -> {
                mutableState.value = FeedState(FeedAvailability.Checking, online)
                val key = FeedKey(secrets, from.url)
                begin(Session(serverApi(from.url, key), FeedDisk(files, from.url), key))
            }
            FeedSource.Sample -> {
                mutableState.value = FeedState(FeedAvailability.Sample, online, agreedToRules = true)
                // In memory, so nothing invented is ever saved among real posts.
                begin(Session(SampleFeedApi(clock, signedIn), FeedDisk(MemoryFileStore(), "sample"), key = null))
            }
        }
    }

    /** Assigned before it starts: its first steps already check that it is the current one. */
    private fun begin(s: Session) {
        session = s
        s.start()
    }

    /** The network came or went. Back online, waiting posts go and lists that are out of date load again. */
    fun connectivityChanged() {
        val online = connectivity.isOnline()
        val back = online && !state.value.online
        mutableState.update { it.copy(online = online) }
        if (back) session?.backOnline()
    }

    // The feed

    override fun setScope(scope: FeedScope) = show(scope, null)
    override fun setTopic(topic: FeedTopic?) = show(FeedScope.ForYou, topic)

    private fun show(scope: FeedScope, topic: FeedTopic?) {
        if (state.value.scope == scope && state.value.topic == topic) return
        mutableState.update { it.copy(scope = scope, topic = topic) }
        session?.showCurrent()
    }

    override fun refresh() {
        connectivityChanged()
        session?.refresh()
    }

    override fun loadMore() { session?.current?.loadMore() }

    override fun setMyRoutes(routes: List<String>) {
        if (routes == myRoutes) return
        myRoutes = routes
        session?.routesChanged()
    }

    override fun toggleLike(postId: String) { session?.toggleLike(postId) }
    override suspend fun deletePost(postId: String): Outcome = act { deletePost(postId) }

    override suspend fun report(kind: String, id: String, reason: ReportReason): Outcome = act {
        needAccount()
        calls.run(Limit.Report) { report(kind, id, reason) }
    }

    override suspend fun setFollowing(accountId: String, on: Boolean): Outcome = act { follow(accountId, on) }
    override suspend fun setBlocked(accountId: String, on: Boolean): Outcome = act { block(accountId, on) }

    override suspend fun blocked(): List<FeedPerson> {
        var people = emptyList<FeedPerson>()
        act {
            needAccount()
            people = calls.run(Limit.Read) { blocked() }.map { FeedPerson(it.id, it.displayName, it.avatar) }
        }?.let(mutableNotices::tryEmit)
        return people
    }

    // Posting

    override fun submit(post: NewPost) { session?.submit(post) }
    override fun retryPending(id: String) { session?.withOutbox { retry(id) } }
    /** A post being sent this moment stays: it may already be on the server. */
    override fun discardPending(id: String) { session?.withOutbox { discard(id) } }

    /** Sends waiting posts, for the background worker. False when some still wait and it should come back. */
    suspend fun flushOutbox(): Boolean = withContext(scope.coroutineContext.minusKey(Job)) {
        mutableState.update { it.copy(online = connectivity.isOnline()) }
        val s = session ?: return@withContext true
        s.scope.async { s.outbox.send(now = true) }.awaitOr(false)
    }

    /** Bytes of a photo only this device has: `pending:` for a waiting post, `local:` on the sample feed. */
    suspend fun localPhoto(url: String): ByteArray? = withContext(scope.coroutineContext.minusKey(Job)) {
        val s = session
        when {
            s == null -> null
            url.startsWith(FeedOutbox.SCHEME) -> s.outbox.photo(url.removePrefix(FeedOutbox.SCHEME))
            else -> s.calls.api.localPhoto(url)
        }
    }

    /** True for a photo address the app may load: only ones this feed gave out. */
    fun canLoadPhoto(url: String): Boolean = session?.calls?.api?.ownsPhoto(url) == true

    // Comments, people and activity

    override fun comments(postId: String): StateFlow<CommentsState> {
        val flow = commentFlows.getOrPut(postId) { MutableStateFlow(CommentsState()) }
        session?.openComments(postId)
        return flow.asStateFlow()
    }

    /** The next page, or the first one again when it didn't load. */
    override fun loadMoreComments(postId: String) { session?.commentPager(postId)?.loadMore() }
    override suspend fun addComment(postId: String, text: String): Outcome = act { addComment(postId, text) }
    override suspend fun deleteComment(postId: String, commentId: String): Outcome = act { deleteComment(postId, commentId) }

    override fun profile(accountId: String): StateFlow<ProfileState> {
        val flow = profileFlows.getOrPut(accountId) { MutableStateFlow(ProfileState()) }
        session?.openProfile(accountId, force = false)
        return flow.asStateFlow()
    }

    override fun refreshProfile(accountId: String) { session?.openProfile(accountId, force = true) }
    override fun loadMoreProfilePosts(accountId: String) { session?.gridPager(accountId)?.loadMore() }

    override fun people(accountId: String, kind: PeopleKind): StateFlow<Listing<FeedPerson>> {
        val flow = peopleFlows.getOrPut(accountId to kind) { MutableStateFlow(Listing()) }
        session?.openPeople(accountId, kind)
        return flow.asStateFlow()
    }

    override fun loadMorePeople(accountId: String, kind: PeopleKind) { session?.peoplePager(accountId to kind)?.loadMore() }

    override suspend fun saveProfile(edit: ProfileEdit): Outcome = act { saveProfile(edit) }

    override fun activity(): StateFlow<ActivityState> {
        session?.openActivity()
        return activityFlow.asStateFlow()
    }

    override fun loadMoreActivity() { session?.activity?.loadMore() }
    override fun markActivitySeen() { session?.markActivitySeen() }

    /** Asks how much is new, for the badge. The app calls it when it opens and now and then after that. */
    suspend fun refreshUnread() { act { loadUnread() } }

    // The account

    override fun agreeToRules() {
        mutableState.update { it.copy(agreedToRules = true) }
        if (source != FeedSource.Sample) scope.launch(io) { runCatching { files.write(FeedDisk.RULES, RULES_VERSION) } }
        session?.agreed()
    }

    override suspend fun setDisplayName(name: String): Outcome = act { rename(name) }

    override suspend fun deleteAccount(): Outcome {
        val ended = session
        act { calls.run(Limit.Account) { deleteAccount() } }?.let { return it }
        // From here on it is gone from the server, so clearing this device finishes whatever happens to the screen.
        withContext(scope.coroutineContext.minusKey(Job) + NonCancellable) {
            if (ended == null || ended !== session) return@withContext
            ended.erase()
            source?.let { open(it, signedIn = false) }
        }
        return null
    }

    override suspend fun makeLinkCode(): Result<LinkCode> = answer {
        needAccount()
        calls.run(Limit.Account) { makeLinkCode() }
    }

    override suspend fun claimLinkCode(code: String, deviceName: String): Outcome = act { joinAccount(code, deviceName) }

    override suspend fun linkedDevices(): Result<List<LinkedDevice>> = answer {
        needAccount()
        calls.run(Limit.Read) { devices() }
    }

    override suspend fun removeDevice(id: String): Outcome = act { calls.run(Limit.Account) { removeDevice(id) } }

    // Running an action

    /** Runs in the session, so leaving the screen doesn't stop it and changing the server does. */
    private suspend fun act(block: suspend Session.() -> Unit): Outcome =
        answer(block).exceptionOrNull()?.let { (it as FeedException).problem }

    private suspend fun <T> answer(block: suspend Session.() -> T): Result<T> = withContext(scope.coroutineContext.minusKey(Job)) {
        val s = session ?: return@withContext Result.failure(FeedException(FeedProblems.notConfigured))
        s.scope.async {
            try {
                Result.success(s.block())
            } catch (e: FeedException) {
                Result.failure(e)
            }
        }.awaitOr(Result.failure(FeedException(FeedProblems.notConfigured)))
    }

    /** The result, or [instead] when the session ended first. The caller's own cancellation still counts. */
    private suspend fun <T> Deferred<T>.awaitOr(instead: T): T = try {
        await()
    } catch (e: CancellationException) {
        currentCoroutineContext().ensureActive()
        instead
    }

    /** Everything that belongs to one feed. Closing it stops all its work, so nothing late lands on the next one. */
    private inner class Session(api: FeedApi, private val disk: FeedDisk, private val key: FeedKey?) {
        val scope: CoroutineScope = this@FeedStore.scope + SupervisorJob(this@FeedStore.scope.coroutineContext.job)
        private val open get() = session === this
        val calls = FeedCalls(api, clock, connectivity, io, ::answered, ::failed)

        private val pagers = HashMap<Pair<FeedScope, FeedTopic?>, Pager<FeedPost>>()
        private val grids = HashMap<String, Pager<FeedGridPost>>()
        private val commentPagers = HashMap<String, Pager<FeedComment>>()
        private val peoplePagers = HashMap<Pair<String, PeopleKind>, Pager<FeedPerson>>()
        private val openedAt = HashMap<Any, Long>()
        private val profileJobs = HashMap<String, Job>()

        /** False until the server said whether there is an account; until then the saved one is shown. */
        private var accountKnown = false
        /** Posts made since the app opened. For You leaves your own out, so they are kept on top for a while. */
        private var justPosted: List<FeedPost> = emptyList()
        private var trendingAt = 0L
        private var wake: Job? = null
        private val saving = Mutex()

        fun start() {
            scope.launch {
                val now = clock.now().toEpochMilli()
                val saved = withContext(io) {
                    if (key != null && !key.exists) disk.saveAccount(null, emptySet())
                    Triple(disk.account(), listOf(FeedScope.ForYou, FeedScope.Following).associateWith { disk.page(it, now) }, files.read(FeedDisk.RULES))
                }
                val (account, pages, rules) = saved
                mutableState.update {
                    it.copy(
                        account = account?.account, followingIds = account?.following.orEmpty().toSet(),
                        agreedToRules = it.agreedToRules || rules == RULES_VERSION,
                        availability = if (it.availability == FeedAvailability.Checking && account?.account != null) FeedAvailability.Ready else it.availability,
                    )
                }
                for ((scope, page) in pages) {
                    if (page == null) continue
                    pager(scope, null).restore(page.posts, page.next)
                    ready()
                }
                outbox.load()
                launch { checkAccount() }
                refresh()
            }
        }

        fun close() = scope.cancel()

        private fun ready() {
            if (state.value.availability != FeedAvailability.Sample) mutableState.update { it.copy(availability = FeedAvailability.Ready) }
        }

        private fun answered() {
            if (open && state.value.availability != FeedAvailability.Ready) ready()
        }

        private fun failed(e: FeedException) {
            if (!open) return
            when {
                e.code == "social_disabled" -> mutableState.update { it.copy(availability = FeedAvailability.TurnedOff) }
                e.code == "no_account" -> {
                    accountKnown = true
                    setAccount(null)
                }
                // There is a feed; it just can't be reached now, and the lists say why.
                state.value.availability == FeedAvailability.Checking -> ready()
            }
        }

        private fun problemOf(e: Exception): FeedProblem = (e as? FeedException ?: throw e).problem

        // Lists of posts

        val current: Pager<FeedPost> get() = pager(state.value.scope, state.value.topic)

        private fun pager(scope: FeedScope, topic: FeedTopic?): Pager<FeedPost> = pagers.getOrPut(scope to topic) {
            Pager(
                scope = this.scope,
                fetch = { cursor ->
                    val asked = likeClock
                    val page = calls.run(Limit.Read) { posts(scope, topic, myRoutes, cursor) }
                    Page(page.posts.map { withMyLike(it, asked) }, page.next)
                },
                problemOf = ::problemOf,
                changed = { list -> if (open && state.value.scope == scope && state.value.topic == topic) mutableState.update { it.copy(posts = list) } },
                join = { shown, page -> Paging.append(shown, page) { it.id } },
                first = { fresh, shown, next ->
                    val page = Paging.refreshed(fresh, shown, next) { it.id }
                    if (scope == FeedScope.ForYou && topic == null) page.copy(items = keepingOwn(page.items)) else page
                },
            )
        }

        fun showCurrent() {
            val shown = current
            pagers.values.forEach { if (it !== shown) it.cancel() }
            mutableState.update { it.copy(posts = shown.listing) }
            loadCurrent()
        }

        fun refresh() {
            loadCurrent()
            if (!accountKnown) scope.launch { checkAccount() }
            sendWaiting()
        }

        private fun loadCurrent() {
            val scope = state.value.scope
            val topic = state.value.topic
            val pager = pager(scope, topic)
            this.scope.launch {
                pager.refresh().join()
                if (pager.listing.problem != null || !open) return@launch
                savePage(scope, topic)
                if (scope == FeedScope.Following && pager.listing.items.isEmpty()) loadSuggestions()
            }
            if (scope == FeedScope.ForYou) loadTrending()
        }

        private fun savePage(scope: FeedScope, topic: FeedTopic?) {
            if (topic != null) return
            val pager = pager(scope, null)
            this.scope.launch {
                saving.withLock {
                    val (items, next) = pager.listing.items to pager.next
                    withContext(io) { runCatching { disk.savePage(scope, items, next, clock.now().toEpochMilli()) } }
                }
            }
        }

        private fun keepingOwn(posts: List<FeedPost>): List<FeedPost> {
            val since = clock.now().toEpochMilli() - 3600_000.0
            justPosted = justPosted.filter { it.createdAt >= since }.map { mine -> find(mine.id) ?: mine }
            return (justPosted + posts).distinctBy { it.id }
        }

        private fun loadTrending() {
            val now = clock.now().toEpochMilli()
            if (now - trendingAt < 300_000) return
            trendingAt = now
            scope.launch {
                try {
                    val trending = calls.run(Limit.Read) { trending() }
                    mutableState.update { it.copy(trending = trending) }
                } catch (_: FeedException) {
                    // The row just stays as it was; the posts below say what is wrong.
                    trendingAt = 0
                }
            }
        }

        private suspend fun loadSuggestions() {
            try {
                val people = calls.run(Limit.Read) { suggestions() }
                mutableState.update { it.copy(suggestions = people) }
            } catch (_: FeedException) {
                // The empty Following screen is complete without them.
            }
        }

        fun routesChanged() {
            pagers.remove(FeedScope.MyRoutes to null)?.cancel()
            if (state.value.scope == FeedScope.MyRoutes) showCurrent()
        }

        fun backOnline() {
            if (current.listing.problem != null || current.listing.stale) loadCurrent()
            if (!accountKnown) scope.launch { checkAccount() }
            sendWaiting()
        }

        private fun find(postId: String): FeedPost? =
            pagers.values.firstNotNullOfOrNull { p -> p.listing.items.firstOrNull { it.id == postId } }
                ?: commentFlows[postId]?.value?.post ?: justPosted.firstOrNull { it.id == postId }

        /** Changes a post wherever it is on show. */
        private fun edit(postId: String, change: (FeedPost) -> FeedPost) {
            pagers.values.forEach { p -> p.edit { list -> list.map { if (it.id == postId) change(it) else it } } }
            justPosted = justPosted.map { if (it.id == postId) change(it) else it }
            commentFlows[postId]?.update { s -> s.copy(post = s.post?.let(change)) }
        }

        private fun drop(which: (FeedPost) -> Boolean) {
            pagers.values.forEach { p -> p.edit { list -> list.filterNot(which) } }
            justPosted = justPosted.filterNot(which)
            savePage(FeedScope.ForYou, null)
            savePage(FeedScope.Following, null)
        }

        suspend fun deletePost(postId: String) {
            calls.run(Limit.Post) { deletePost(postId) }
            drop { it.id == postId }
            grids.values.forEach { g -> g.edit { list -> list.filterNot { it.id == postId } } }
            refreshMyProfile()
        }

        // Likes

        /** Counts settled likes, so a list asked for before one settled can't show the older state after it. */
        private var likeClock = 0L
        private inner class Like(val liked: Boolean, val likes: Int, val at: Long)
        private val settledLikes = HashMap<String, Like>()

        private val likes = Wishes(
            scope,
            send = { id, on ->
                val r = calls.run(Limit.Like) { setLiked(id, on) }
                settledLikes[id] = Like(r.liked, r.likes, ++likeClock)
            },
            show = ::showLike,
            problemOf = ::problemOf,
        )

        fun toggleLike(postId: String) {
            val post = find(postId) ?: return
            missing(rules = true)?.let {
                mutableNotices.tryEmit(it)
                return
            }
            val first = likes.wanted(postId) == null
            if (first) settledLikes[postId] = Like(post.likedByMe, post.likes, likeClock)
            val done = likes.set(postId, !post.likedByMe, post.likedByMe)
            if (first) scope.launch { done.await()?.let(mutableNotices::tryEmit) }
        }

        private fun showLike(postId: String, on: Boolean) {
            if (!open) return
            val known = settledLikes[postId] ?: return
            val count = known.likes + if (known.liked == on) 0 else if (on) 1 else -1
            edit(postId) { it.copy(likedByMe = on, likes = count.coerceAtLeast(0)) }
            grids.values.forEach { g -> g.edit { list -> list.map { if (it.id == postId) it.copy(likes = count.coerceAtLeast(0)) else it } } }
        }

        /** A post from the server, with a like of mine it doesn't know about yet. [asked] is [likeClock] at the request. */
        private fun withMyLike(post: FeedPost, asked: Long): FeedPost {
            val known = settledLikes[post.id]?.takeIf { it.at > asked }
            val base = if (known == null) post else post.copy(likedByMe = known.liked, likes = known.likes)
            val wanted = likes.wanted(post.id) ?: return base
            if (known == null) settledLikes[post.id] = Like(post.likedByMe, post.likes, asked)
            return if (wanted == base.likedByMe) base
            else base.copy(likedByMe = wanted, likes = (base.likes + if (wanted) 1 else -1).coerceAtLeast(0))
        }

        // Following and blocking

        private val follows = Wishes(
            scope,
            send = { id, on -> calls.run(Limit.Follow) { setFollowing(id, on) } },
            show = ::showFollow,
            problemOf = ::problemOf,
        )

        suspend fun follow(accountId: String, on: Boolean) {
            needAccount()
            // Sent even when this device thinks it's so already: its list of follows may be the older one.
            follows.set(accountId, on, before = !on).await()?.let { throw FeedException(it) }
            if (state.value.scope == FeedScope.Following) loadCurrent()
        }

        private fun showFollow(accountId: String, on: Boolean) {
            if (!open) return
            val changes = (accountId in state.value.followingIds) != on
            mutableState.update { s ->
                s.copy(
                    followingIds = if (on) s.followingIds + accountId else s.followingIds - accountId,
                    suggestions = s.suggestions.map { it.following(accountId, on) },
                )
            }
            peoplePagers.values.forEach { p -> p.edit { list -> list.map { it.following(accountId, on) } } }
            activity.edit { groups -> groups.map { g -> g.copy(actors = g.actors.map { if (it.id == accountId) it.copy(following = on) else it }) } }
            editProfiles { p ->
                when {
                    p.id == accountId && p.viewer.following != on -> p.copy(
                        viewer = p.viewer.copy(following = on),
                        stats = p.stats.copy(followers = (p.stats.followers + if (on) 1 else -1).coerceAtLeast(0)),
                    )
                    p.viewer.isMe && changes -> p.copy(stats = p.stats.copy(following = (p.stats.following + if (on) 1 else -1).coerceAtLeast(0)))
                    else -> p
                }
            }
            saveAccount()
        }

        private fun FeedPerson.following(accountId: String, on: Boolean): FeedPerson = if (id != accountId || followedByMe == on) this
        else copy(followedByMe = on, followers = (followers + if (on) 1 else -1).coerceAtLeast(0))

        suspend fun block(accountId: String, on: Boolean) {
            needAccount()
            calls.run(Limit.Follow) { setBlocked(accountId, on) }
            editProfiles { if (it.id == accountId) it.copy(viewer = it.viewer.copy(blockedByMe = on, following = it.viewer.following && !on)) else it }
            if (on) {
                drop { it.author.id == accountId }
                commentPagers.values.forEach { p -> p.edit { list -> list.filterNot { it.author.id == accountId } } }
                peoplePagers.values.forEach { p -> p.edit { list -> list.filterNot { it.id == accountId } } }
                activity.edit { groups -> groups.filterNot { g -> g.actors.all { it.id == accountId } } }
                grids[accountId]?.edit { emptyList() }
                mutableState.update { s ->
                    s.copy(followingIds = s.followingIds - accountId, suggestions = s.suggestions.filterNot { it.id == accountId })
                }
                saveAccount()
            } else if (accountId in profileFlows) {
                openProfile(accountId, force = true)
            }
        }

        // Posting

        val outbox: FeedOutbox = FeedOutbox(
            disk, clock, io, calls, isOnline = connectivity::isOnline, jitter = jitter,
            changed = { list -> if (open) mutableState.update { it.copy(pending = list) } },
            posted = ::posted,
        )

        fun submit(post: NewPost) {
            val item = outbox.add(post, missing(rules = true)) ?: return
            scope.launch {
                outbox.keep(item)
                sendWaiting()
            }
        }

        fun withOutbox(change: suspend FeedOutbox.() -> Unit) {
            scope.launch {
                outbox.change()
                sendWaiting()
            }
        }

        /** Sends what waits, and comes back by itself when a pause is over. Offline, [backOnline] does that. */
        private fun sendWaiting() {
            if (!outbox.hasWaiting) return
            wake?.cancel()
            wake = scope.launch {
                // Not part of [wake]: a request on its way isn't cut off by the next call.
                while (!this@Session.scope.async { outbox.send() }.await() && connectivity.isOnline()) {
                    delay((outbox.notBefore - clock.now().toEpochMilli()).coerceAtLeast(1_000))
                }
            }
        }

        private fun posted(post: FeedPost) {
            justPosted = listOf(post) + justPosted.filterNot { it.id == post.id }
            for (scope in listOf(FeedScope.ForYou, FeedScope.Everyone, FeedScope.Mine)) {
                pagers[scope to null]?.edit { list -> listOf(post) + list.filterNot { it.id == post.id } }
            }
            savePage(FeedScope.ForYou, null)
            refreshMyProfile()
        }

        // Comments

        fun commentPager(postId: String): Pager<FeedComment> = commentPagers.getOrPut(postId) {
            Pager(
                scope, problemOf = ::problemOf,
                fetch = { cursor -> calls.run(Limit.Read) { comments(postId, cursor) }.let { Page(it.comments, it.next) } },
                changed = { list -> if (open) commentFlows[postId]?.update { it.copy(comments = list) } },
                // A comment written here sits at the end before the ones in between are loaded.
                join = { shown, page -> Paging.append(shown, page) { it.id }.sortedBy { it.createdAt } },
            )
        }

        fun openComments(postId: String) {
            if (!due(postId)) return
            val known = find(postId)
            commentFlows[postId]?.update { it.copy(post = known ?: it.post) }
            commentPager(postId).refresh()
            if (known == null) scope.launch {
                try {
                    val asked = likeClock
                    val post = calls.run(Limit.Read) { post(postId) }
                    commentFlows[postId]?.update { it.copy(post = withMyLike(post, asked)) }
                } catch (_: FeedException) {
                    // The comments fail for the same reason, and that is what the screen shows.
                }
            }
        }

        /** Keys of comments whose answer was lost, so sending the same words again can't post them twice. */
        private val commentKeys = HashMap<Pair<String, String>, String>()
        private val commentsInFlight = HashMap<Pair<String, String>, Deferred<FeedProblem?>>()

        suspend fun addComment(postId: String, raw: String) {
            val flow = commentFlows.getOrPut(postId) { MutableStateFlow(CommentsState()) }
            val text = FeedRules.cleanComment(raw)
            val refusal = missing(rules = true) ?: if (text == null) FeedProblems.badText else null
            if (refusal != null || text == null) {
                flow.update { it.copy(sendProblem = refusal) }
                throw FeedException(refusal ?: FeedProblems.badText)
            }
            val what = postId to text
            // A double tap on Send waits for the first one.
            val sending = commentsInFlight.getOrPut(what) { scope.async { sendComment(postId, text, flow) } }
            val problem = try {
                sending.await()
            } finally {
                commentsInFlight.remove(what)
            }
            if (problem != null) throw FeedException(problem)
        }

        private suspend fun sendComment(postId: String, text: String, flow: MutableStateFlow<CommentsState>): FeedProblem? {
            flow.update { it.copy(sending = true, sendProblem = null) }
            val what = postId to text
            val key = commentKeys.getOrPut(what) { UUID.randomUUID().toString() }
            try {
                val comment = calls.run(Limit.Comment) { addComment(postId, text, key) }
                commentKeys.remove(what)
                commentPager(postId).edit { list -> Paging.append(list, listOf(comment)) { it.id } }
                countComment(postId, 1)
                flow.update { it.copy(sending = false) }
                return null
            } catch (e: FeedException) {
                flow.update { it.copy(sending = false, sendProblem = e.problem) }
                return e.problem
            }
        }

        suspend fun deleteComment(postId: String, commentId: String) {
            calls.run(Limit.Comment) { deleteComment(commentId) }
            val gone = commentPager(postId).listing.items.firstOrNull { it.id == commentId }
            commentPager(postId).edit { list -> list.filterNot { it.id == commentId } }
            // A held comment was never counted.
            if (gone?.status == "visible") countComment(postId, -1)
        }

        private fun countComment(postId: String, by: Int) {
            edit(postId) { it.copy(comments = (it.comments + by).coerceAtLeast(0)) }
            grids.values.forEach { g -> g.edit { list -> list.map { if (it.id == postId) it.copy(comments = (it.comments + by).coerceAtLeast(0)) else it } } }
        }

        // Profiles

        /** The server's id for a profile asked for as "me". */
        private fun realId(accountId: String): String = if (accountId != ME) accountId else state.value.account?.id ?: throw FeedException(FeedProblems.noAccount)

        fun gridPager(accountId: String): Pager<FeedGridPost> = grids.getOrPut(accountId) {
            Pager(
                scope, problemOf = ::problemOf,
                fetch = { cursor -> realId(accountId).let { id -> calls.run(Limit.Read) { profilePosts(id, cursor) } }.let { Page(it.posts, it.next) } },
                changed = { list -> if (open) profileFlows[accountId]?.update { it.copy(posts = list) } },
                join = { shown, page -> Paging.append(shown, page) { it.id } },
                first = { fresh, shown, next -> Paging.refreshed(fresh, shown, next) { it.id } },
            )
        }

        fun openProfile(accountId: String, force: Boolean) {
            if (!due(accountId to "profile", force)) return
            val flow = profileFlows[accountId] ?: return
            if (profileJobs[accountId]?.isActive == true) return
            flow.update { it.copy(loading = true, problem = null) }
            profileJobs[accountId] = scope.launch {
                try {
                    val id = realId(accountId)
                    val profile = calls.run(Limit.Read) { profile(id) }
                    val wanted = follows.wanted(id) ?: profile.viewer.following
                    flow.update { it.copy(profile = profile, loading = false) }
                    if (wanted != profile.viewer.following) showFollow(id, wanted)
                } catch (e: FeedException) {
                    openedAt.remove(accountId to "profile")
                    flow.update { it.copy(loading = false, problem = e.problem) }
                }
            }
            if (accountId != ME || state.value.account != null) gridPager(accountId).refresh()
        }

        private fun editProfiles(change: (FeedProfile) -> FeedProfile) =
            profileFlows.values.forEach { flow -> flow.update { it.copy(profile = it.profile?.let(change)) } }

        private fun refreshMyProfile() {
            for (id in listOfNotNull(ME, state.value.account?.id)) if (id in profileFlows) openProfile(id, force = true)
        }

        suspend fun saveProfile(edit: ProfileEdit) {
            needAccount()
            val name = edit.displayName?.let { FeedRules.cleanName(it) ?: throw FeedException(FeedProblems.badName) }
            val bio = edit.bio?.let { FeedRules.cleanBio(it) ?: throw FeedException(FeedProblems.badBio) }
            val home = edit.homeAirport?.let { FeedRules.cleanAirport(it) ?: throw FeedException(FeedProblems.badAirport) }
            val avatar = when {
                edit.avatar != null -> {
                    val photo = edit.avatar
                    ProfileChange.Avatar.Uploaded(calls.run(Limit.Post) { uploadPhoto(photo, UUID.randomUUID().toString()) })
                }
                edit.removeAvatar -> ProfileChange.Avatar.Remove
                else -> null
            }
            val change = ProfileChange(name, bio, home, avatar, edit.isPrivate)
            if (change.isEmpty) return
            val saved = calls.run(Limit.Account) { saveProfile(change) }
            editProfiles { if (it.id == saved.id) saved else it }
            setAccount(state.value.account?.copy(displayName = saved.displayName))
            signPosts(saved.author)
        }

        /** Your posts carry your new name and photo at once. */
        private fun signPosts(me: FeedAuthor) =
            pagers.values.forEach { p -> p.edit { list -> list.map { if (it.author.id == me.id) it.copy(author = me) else it } } }

        // Followers and following

        fun peoplePager(of: Pair<String, PeopleKind>): Pager<FeedPerson> = peoplePagers.getOrPut(of) {
            Pager(
                scope, problemOf = ::problemOf,
                fetch = { cursor ->
                    val id = realId(of.first)
                    val page = calls.run(Limit.Read) { people(id, of.second, cursor) }
                    if (page.hidden) throw FeedException(FeedProblems.hiddenList)
                    Page(page.accounts.map { p -> follows.wanted(p.id)?.let { p.following(p.id, it) } ?: p }, page.next)
                },
                changed = { list -> if (open) peopleFlows[of]?.value = list },
                join = { shown, page -> Paging.append(shown, page) { it.id } },
            )
        }

        fun openPeople(accountId: String, kind: PeopleKind) {
            if (due(accountId to kind)) peoplePager(accountId to kind).refresh()
        }

        // Activity

        val activity: Pager<ActivityGroup> = Pager(
            scope, problemOf = ::problemOf,
            fetch = { cursor ->
                needAccount()
                calls.run(Limit.Read) { activity(cursor) }.let { Page(it.groups, it.next) }
            },
            changed = { list -> if (open) activityFlow.value = ActivityState(list) },
            join = Paging::appendActivity,
        )

        fun openActivity() {
            // The badge may say there is more than the list shows.
            val behind = state.value.unread.unread > 0 && activity.listing.items.none { it.unread }
            if (due("activity", freshFor = if (behind) FRESH_FOR / 6 else FRESH_FOR)) activity.refresh()
        }

        /** The lines keep their "new" look until the list loads again; only the badge goes. */
        fun markActivitySeen() {
            val newest = activity.listing.items.maxOfOrNull { it.newestId } ?: return
            if (state.value.unread == ActivityUnread() && activity.listing.items.none { it.unread }) return
            scope.launch {
                try {
                    val left = calls.run(Limit.Read) { markSeen(newest) }
                    mutableState.update { it.copy(unread = left) }
                } catch (_: FeedException) {
                    // The badge stays, which is the truth: the server doesn't know yet.
                }
            }
        }

        suspend fun loadUnread() {
            if (state.value.account == null) return
            val unread = calls.run(Limit.Read) { unread() }
            mutableState.update { it.copy(unread = unread) }
        }

        // The account

        /** What is missing before writing anything, or null. Unknown (offline at start) is left to the server. */
        private fun missing(rules: Boolean): FeedProblem? = when {
            state.value.account == null && accountKnown -> FeedProblems.noAccount
            rules && !state.value.agreedToRules -> FeedProblems.noAgreement
            else -> null
        }

        fun needAccount() {
            missing(rules = false)?.let { throw FeedException(it) }
        }

        private suspend fun checkAccount() {
            try {
                val account = calls.run(Limit.Read) { account() }
                accountKnown = true
                setAccount(account)
                if (account == null) return
                val ids = calls.run(Limit.Read) { following() }.mapTo(HashSet()) { it.id }
                // A follow on its way right now counts as what was asked for.
                val asked = (ids + state.value.followingIds).filter { follows.wanted(it) ?: (it in ids) }.toSet()
                mutableState.update { it.copy(followingIds = asked) }
                saveAccount()
                loadUnread()
            } catch (_: FeedException) {
                // The saved account stays, and the next refresh asks again.
            }
        }

        private fun setAccount(account: FeedAccount?) {
            val before = state.value.account
            if (account == before) return
            mutableState.update {
                if (account == null) it.copy(account = null, followingIds = emptySet(), unread = ActivityUnread()) else it.copy(account = account)
            }
            if (account?.id != before?.id) forgetProfile(ME)
            saveAccount()
        }

        /** "me" is someone else now (or nobody). */
        private fun forgetProfile(id: String) {
            profileJobs.remove(id)?.cancel()
            grids.remove(id)?.cancel()
            openedAt.remove(id to "profile")
            PeopleKind.entries.forEach { kind ->
                peoplePagers.remove(id to kind)?.cancel()
                openedAt.remove(id to kind)
                peopleFlows[id to kind]?.value = Listing()
            }
            val flow = profileFlows[id] ?: return
            flow.value = ProfileState()
            openProfile(id, force = true)
        }

        private fun saveAccount() {
            scope.launch {
                saving.withLock {
                    val now = state.value
                    withContext(io) { runCatching { disk.saveAccount(now.account, now.followingIds) } }
                }
            }
        }

        fun agreed() {
            scope.launch { accountReady() }
        }

        private suspend fun accountReady() {
            if (missing(rules = true) != null) return
            outbox.accountReady()
            sendWaiting()
        }

        suspend fun rename(raw: String) {
            val name = FeedRules.cleanName(raw) ?: throw FeedException(FeedProblems.badName)
            val account = calls.run(Limit.Account) { setDisplayName(name) }
            accountKnown = true
            setAccount(account)
            pagers.values.forEach { p -> p.edit { list -> list.map { if (it.author.id == account.id) it.copy(author = it.author.copy(displayName = account.displayName)) else it } } }
            editProfiles { if (it.id == account.id) it.copy(displayName = account.displayName) else it }
            accountReady()
        }

        suspend fun joinAccount(code: String, deviceName: String) {
            val clean = FeedRules.cleanLinkCode(code)
            if (clean.isEmpty()) throw FeedException(FeedProblems.badLinkCode)
            val account = calls.run(Limit.Account) { claimLinkCode(clean, deviceName.trim().take(40)) }
            accountKnown = true
            setAccount(account)
            // Everything on show was read as someone else: likes, follows, your own posts.
            pagers.values.forEach { it.cancel() }
            pagers.clear()
            openedAt.clear()
            scope.launch { checkAccount() }
            showCurrent()
            accountReady()
        }

        /** Stops, waits for what is being written, and then removes the key and everything saved. */
        suspend fun erase() {
            scope.coroutineContext.job.cancelAndJoin()
            withContext(io) {
                disk.clear()
                key?.forget()
            }
        }

        /** True when a screen's list should load: never asked for, last time failed, or a while ago. */
        private fun due(what: Any, force: Boolean = false, freshFor: Long = FRESH_FOR): Boolean {
            val now = clock.now().toEpochMilli()
            val last = openedAt[what]
            if (!force && last != null && now - last < freshFor) return false
            openedAt[what] = now
            return true
        }
    }

    private companion object {
        const val ME = "me"
        /** Bump when the feed's rules change enough that everyone should agree again. */
        const val RULES_VERSION = "1"
        /** Going back to a screen within this time shows what it had, without asking again. */
        const val FRESH_FOR = 30_000L
    }
}
