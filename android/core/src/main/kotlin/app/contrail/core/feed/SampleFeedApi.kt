package app.contrail.core.feed

import app.contrail.core.i18n.tr
import app.contrail.core.store.Clock
import java.time.Duration
import java.time.Instant
import java.time.ZoneOffset
import kotlin.math.log10
import kotlin.math.max

/**
 * A made-up feed in memory, for sample mode, previews and screenshots: invented people, airlines and photos, with the
 * server's rules that matter on screen. The same clock always gives the same feed.
 *
 * Photos are scenes the app draws itself: `sample:0` sunrise over mountains, `1` a city at night, `2` a coast by day,
 * `3` a sunset, `4` open sky above the clouds, `5` northern lights.
 */
class SampleFeedApi(private val clock: Clock, signedIn: Boolean = true) : FeedApi {
    private val start = clock.now()
    private val world = SampleWorld(start)
    private var me: FeedAccount? = if (signedIn) world.me else null
    private val people = world.people.associateByTo(LinkedHashMap()) { it.id }
    private val posts = world.posts.toMutableList()
    private val comments = world.comments.mapValuesTo(HashMap()) { it.value.toMutableList() }
    private val follows = linkedSetOf("sample-ana", "sample-kenji", "sample-mei")
    private val blocks = linkedSetOf<String>()
    private var activity = world.activity
    private val uploads = HashMap<String, PreparedPhoto>()
    private val answers = HashMap<String, Any>()
    private var made = 0

    private inline fun <T> locked(block: () -> T): T = synchronized(world, block)
    private fun myself(): FeedAccount = me ?: throw FeedException(FeedProblems.noAccount, "no_account")
    private fun gone(): Nothing = throw FeedException(FeedProblems.postGone, "post_not_found")
    private fun nextId(kind: String) = "sample-$kind-new-${++made}"
    private fun nowMillis() = clock.now().toEpochMilli().toDouble()
    private fun at(postId: String) = posts.indexOfFirst { it.id == postId }.also { if (it < 0) gone() }

    override suspend fun account() = locked { me }

    override suspend fun setDisplayName(name: String) = locked {
        val account = (me ?: world.me).copy(displayName = name)
        me = account
        rename(account.id) { it.copy(displayName = name) }
        account
    }

    override suspend fun deleteAccount() = locked {
        val id = myself().id
        posts.removeAll { it.author.id == id }
        people.remove(id)
        follows.clear()
        me = null
    }

    override suspend fun posts(scope: FeedScope, topic: FeedTopic?, routes: List<String>, before: String?) = locked {
        val shown = posts.filter { p ->
            p.author.id !in blocks && (p.status == "visible" || p.mine) && when (scope) {
                FeedScope.ForYou -> !p.mine && (topic == null || matches(p, topic))
                FeedScope.Everyone -> true
                FeedScope.Following -> p.author.id in follows
                FeedScope.Mine -> p.mine
                FeedScope.MyRoutes -> p.flight?.let { "${it.from}-${it.to}" in routes || "${it.to}-${it.from}" in routes } == true
            }
        }
        val ordered = if (scope == FeedScope.ForYou) shown.sortedByDescending(::score) else shown.sortedByDescending { it.createdAt }
        val from = if (before == null) 0 else ordered.indexOfFirst { it.id == before } + 1
        val page = ordered.drop(from).take(PAGE)
        FeedPage(page, page.lastOrNull()?.id?.takeIf { from + page.size < ordered.size })
    }

    /** Newer and livelier posts first, and people you follow a little higher. */
    private fun score(p: FeedPost): Double {
        val hours = (start.toEpochMilli() - p.createdAt) / 3_600_000
        return log10(1.0 + p.likes + 2 * p.comments) - hours / 12.5 + if (p.author.id in follows) 0.9 else 0.0
    }

    private fun family(aircraft: String?): String? = aircraft?.let { FAMILY.find(it)?.value }

    private fun matches(p: FeedPost, topic: FeedTopic): Boolean = when (topic.kind) {
        FeedTopic.Kind.Airport -> p.flight?.from == topic.key || p.flight?.to == topic.key
        FeedTopic.Kind.Aircraft -> family(p.flight?.aircraft) == topic.key
    }

    override suspend fun trending() = locked {
        val today = posts.filter { it.status == "visible" && it.author.id !in blocks && start.toEpochMilli() - it.createdAt < 86_400_000 }.mapNotNull { it.flight }
        fun top(keys: List<String>) = keys.groupingBy { it }.eachCount().entries
            .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key }).take(6).map { FeedTrend(it.key, it.value) }
        FeedTrending(top(today.flatMap { listOf(it.from, it.to) }), top(today.mapNotNull { family(it.aircraft) }))
    }

    override suspend fun post(id: String) = locked { posts[at(id)] }

    override suspend fun uploadPhoto(photo: PreparedPhoto, key: String) = locked {
        once(key) { nextId("photo").also { uploads[it] = photo } }
    }

    override suspend fun createPost(caption: String, photoId: String?, flight: FeedFlightTag?, key: String) = locked {
        once(key) {
            val account = myself()
            val photo = photoId?.let { id -> uploads[id]?.let { FeedPhoto("local:$id", null, it.width, it.height, it.tint) } }
            FeedPost(
                id = nextId("post"), author = FeedAuthor(account.id, account.displayName, people[account.id]?.avatar),
                caption = caption, flight = flight, photo = photo, mine = true, createdAt = nowMillis(),
            ).also { posts += it }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun <T : Any> once(key: String, make: () -> T): T = answers.getOrPut(key, make) as T

    override suspend fun deletePost(id: String) = locked {
        posts.removeAll { it.id == id && it.mine }
        Unit
    }

    override suspend fun setLiked(postId: String, on: Boolean) = locked {
        myself()
        val i = at(postId)
        val p = posts[i]
        if (p.likedByMe != on) posts[i] = p.copy(likedByMe = on, likes = max(0, p.likes + if (on) 1 else -1))
        FeedLikeResult(on, posts[i].likes)
    }

    override suspend fun comments(postId: String, after: String?) = locked {
        at(postId)
        FeedCommentPage(comments[postId].orEmpty().filter { it.author.id !in blocks })
    }

    override suspend fun addComment(postId: String, text: String, key: String) = locked {
        once(key) {
            val account = myself()
            val i = at(postId)
            posts[i] = posts[i].copy(comments = posts[i].comments + 1)
            FeedComment(
                nextId("comment"), FeedAuthor(account.id, account.displayName, people[account.id]?.avatar), text,
                createdAt = nowMillis(), mine = true, canDelete = true,
            ).also { comments.getOrPut(postId) { mutableListOf() } += it }
        }
    }

    override suspend fun deleteComment(id: String) = locked {
        for ((postId, list) in comments) if (list.removeAll { it.id == id && it.canDelete }) {
            val i = at(postId)
            posts[i] = posts[i].copy(comments = max(0, posts[i].comments - 1))
        }
    }

    override suspend fun report(kind: String, id: String, reason: ReportReason) = locked {
        myself()
        Unit
    }

    override suspend fun setFollowing(accountId: String, on: Boolean) = locked {
        myself()
        val person = people[accountId] ?: gone()
        if (if (on) follows.add(accountId) else follows.remove(accountId)) {
            people[accountId] = person.copy(stats = person.stats.copy(followers = max(0, person.stats.followers + if (on) 1 else -1)))
        }
    }

    override suspend fun following() = locked { follows.mapNotNull { people[it]?.author } }

    override suspend fun setBlocked(accountId: String, on: Boolean) = locked {
        myself()
        if (on) blocks += accountId else blocks -= accountId
        if (on) follows -= accountId
    }

    override suspend fun blocked() = locked { blocks.mapNotNull { people[it]?.author } }

    override suspend fun profile(accountId: String) = locked { profileOf(accountId) }

    private fun profileOf(id: String): FeedProfile {
        val p = people[id] ?: throw FeedException(FeedProblems.of(404, "profile_not_found", null, start), "profile_not_found")
        val mine = id == me?.id
        val details = !p.isPrivate || mine
        val stats = p.stats.copy(following = if (mine) follows.size else p.stats.following)
        return p.copy(
            homeAirport = p.homeAirport.takeIf { details },
            stats = if (details) stats else stats.copy(flights = null, airports = null, routes = null, countries = null),
            viewer = FeedViewer(mine, id in follows, id in world.followMe, id in blocks, details),
        )
    }

    override suspend fun saveProfile(change: ProfileChange) = locked {
        val id = myself().id
        rename(id) { p ->
            p.copy(
                displayName = change.displayName ?: p.displayName,
                bio = change.bio ?: p.bio,
                homeAirport = if (change.homeAirport == null) p.homeAirport else change.homeAirport.ifEmpty { null },
                avatar = when (val a = change.avatar) {
                    is ProfileChange.Avatar.Uploaded -> FeedImage("local:${a.photoId}")
                    ProfileChange.Avatar.Remove -> null
                    null -> p.avatar
                },
                isPrivate = change.isPrivate ?: p.isPrivate,
            )
        }
        me = me?.copy(displayName = people.getValue(id).displayName)
        profileOf(id)
    }

    /** Changes one person, and how their posts are signed. */
    private fun rename(id: String, change: (FeedProfile) -> FeedProfile) {
        val person = change(people[id] ?: FeedProfile(id, ""))
        people[id] = person
        posts.replaceAll { if (it.author.id == id) it.copy(author = person.author) else it }
    }

    override suspend fun profilePosts(accountId: String, before: String?) = locked {
        FeedGridPage(posts.filter { it.author.id == accountId && accountId !in blocks && (it.status == "visible" || it.mine) }
            .sortedByDescending { it.createdAt }
            .map { FeedGridPost(it.id, it.photo, it.flight, it.likes, it.comments, it.status, it.createdAt) })
    }

    override suspend fun people(accountId: String, kind: PeopleKind, after: String?) = locked {
        val owner = people[accountId] ?: gone()
        val mine = accountId == me?.id
        if (owner.isPrivate && !mine) return@locked FeedPeoplePage(hidden = true)
        val ids = when {
            mine && kind == PeopleKind.Following -> follows.toList().asReversed()
            kind == PeopleKind.Followers -> world.followersOf[accountId].orEmpty()
            else -> world.followersOf.filterValues { accountId in it }.keys
        }
        FeedPeoplePage(ids.filter { it !in blocks }.mapNotNull(::personOf))
    }

    private fun personOf(id: String): FeedPerson? = people[id]?.let { p ->
        FeedPerson(
            id, p.displayName, p.avatar, p.bio.lineSequence().first(), p.homeAirport.takeIf { !p.isPrivate },
            p.stats.followers, posts.count { it.author.id == id }, id in follows, isMe = id == me?.id,
        )
    }

    override suspend fun suggestions() = locked {
        world.suggested.filter { (id, _, _) -> id !in follows && id !in blocks }
            .mapNotNull { (id, reason, code) -> personOf(id)?.copy(reason = reason, reasonCode = code) }
    }

    override suspend fun activity(before: String?) = locked {
        myself()
        ActivityPage(activity
            .filter { g -> g.actors.none { it.id in blocks } }
            .map { g -> g.copy(actors = g.actors.map { it.copy(following = it.id in follows) }) })
    }

    override suspend fun unread() = locked { ActivityUnread(activity.count { it.unread }) }

    override suspend fun markSeen(upTo: Long) = locked {
        activity = activity.map { if (it.newestId <= upTo) it.copy(unread = false) else it }
        ActivityUnread(activity.count { it.unread })
    }

    override suspend fun makeLinkCode() = LinkCode("7KQ4M2XD", clock.now().plus(Duration.ofMinutes(10)).toEpochMilli().toDouble())
    override suspend fun claimLinkCode(code: String, deviceName: String) = locked { (me ?: world.me).also { me = it } }
    override suspend fun devices() = locked { world.devices.toList() }
    override suspend fun removeDevice(id: String) = locked { world.devices.removeAll { it.id == id && !it.current }; Unit }

    override fun ownsPhoto(url: String) = url.startsWith("sample:") || url.startsWith("local:")
    override fun localPhoto(url: String) = locked { uploads[url.removePrefix("local:")]?.jpeg }

    private companion object {
        const val PAGE = 10
        val FAMILY = Regex("A[23]\\d\\d|7\\d7")
    }
}

/** Who and what is in the made-up feed, laid out backwards from [now]. */
private class SampleWorld(private val now: Instant) {
    private fun ago(hours: Double) = (now.toEpochMilli() - (hours * 3_600_000).toLong()).toDouble()
    private fun day(hours: Double) = now.minusSeconds((hours * 3600).toLong()).atZone(ZoneOffset.UTC).toLocalDate().toString()

    val me = FeedAccount("sample-me", "Tara Menon", ago(24.0 * 210))

    private fun person(
        id: String, name: String, home: String, bio: String, scene: Int?, followers: Int, following: Int,
        flights: Int, airports: Int, routes: Int, countries: Int, private: Boolean = false,
    ) = FeedProfile(
        "sample-$id", name, bio, home, scene?.let { FeedImage("sample:$it") }, private, ago(24.0 * (100 + flights)),
        FeedProfileStats(0, followers, following, flights, airports, routes, countries),
    )

    private val seeds = listOf(
        person("me", me.displayName, "MAA", tr("Window seat, always. Logging every flight since 2019."), null, 128, 3, 46, 21, 27, 8),
        person("ana", "Ana Lima", "LHR", tr("Chasing sunrises from 35,000 feet.\nLong-haul photos, mostly over the Alps."), 0, 1284, 310, 212, 74, 118, 31),
        person("kenji", "Kenji", "HND", tr("Night arrivals and city lights."), 1, 842, 120, 98, 40, 52, 14),
        person("mei", "Mei Tan", "SIN", tr("Plane spotter at Changi on weekends."), 2, 2210, 140, 150, 52, 80, 22),
        person("priya", "Priya S", "DEL", tr("Delays happen. Sunsets make up for them."), 3, 356, 401, 61, 25, 33, 9),
        person("sam", "Sam Rivera", "JFK", tr("Coast to coast, window seat."), 4, 97, 88, 37, 19, 22, 3),
        person("nora", "Nora Berg", "OSL", tr("Mostly northern lights."), 5, 89, 75, 52, 18, 24, 9, private = true),
        person("luca", "Luca Bianchi", "FCO", tr("Alps, always the Alps."), 0, 512, 233, 80, 33, 41, 17),
        person("arjun", "Arjun", "MAA", tr("Chennai based. Short hops, big views."), null, 64, 70, 29, 12, 15, 4),
        person("grace", "Grace O", "LOS", tr("Cabin crew. Views from the jump seat."), 2, 1530, 410, 640, 88, 140, 35),
    )
    private val authors = seeds.associate { it.id to it.author }

    private data class Scene(val width: Int, val height: Int, val tint: String)

    private val scenes = listOf(
        Scene(1600, 1200, "#c86a5a"), Scene(1200, 1500, "#1c1d38"), Scene(1600, 1000, "#8fc2ec"),
        Scene(1600, 1200, "#a4434a"), Scene(1920, 960, "#5f97d0"), Scene(1200, 1600, "#1f6f63"),
    )

    private fun post(
        id: String, by: String, hours: Double, scene: Int?, caption: String, flight: FeedFlightTag?, likes: Int,
        liked: Boolean = false, held: Boolean = false,
    ) = FeedPost(
        "sample-post-$id", authors.getValue("sample-$by"), caption, flight,
        scene?.let { n -> scenes[n].let { FeedPhoto("sample:$n", null, it.width, it.height, it.tint) } },
        likes, comments["sample-post-$id"]?.size ?: 0, liked, by == "me", if (held) "held" else "visible", ago(hours),
    )

    private fun flight(number: String, airline: String, from: String, to: String, hours: Double, aircraft: String, registration: String? = null) =
        FeedFlightTag(number, airline, from, to, day(hours), aircraft, registration)

    private fun comment(id: String, by: String, hours: Double, text: String) = FeedComment(
        "sample-comment-$id", authors.getValue("sample-$by"), text, createdAt = ago(hours), mine = by == "me", canDelete = by == "me",
    )

    val comments: Map<String, List<FeedComment>> = mapOf(
        "sample-post-1" to listOf(
            comment("1", "kenji", 1.8, tr("That light! Which side of the plane?")),
            comment("2", "ana", 1.5, tr("Left side, heading east.")),
            comment("3", "priya", 1.0, tr("Adding this route to my list.")),
        ),
        "sample-post-2" to listOf(comment("4", "sam", 8.0, tr("Haneda at night never gets old."))),
        "sample-post-3" to listOf(
            comment("5", "arjun", 20.0, tr("I was on the one after this. Same view!")),
            comment("6", "me", 19.5, tr("The left side wins on this route.")),
        ),
        "sample-post-5" to listOf(comment("7", "luca", 3.0, tr("Worth staying awake for."))),
    )

    val posts: List<FeedPost> = listOf(
        post("1", "ana", 2.0, 0, tr("Sunrise over the Alps. Worth the 5 a.m. alarm."),
            flight("VL 12", "Vela Airlines", "LHR", "DEL", 5.0, "Airbus A350-900", "G-VLAA"), 42, liked = true),
        post("2", "kenji", 9.0, 1, tr("Night arrival into Haneda. The whole bay lit up."),
            flight("HY 431", "Hyperion Air", "SFO", "HND", 20.0, "Boeing 787-9", "N431HY"), 18),
        post("3", "me", 22.0, 2, tr("First time on the A321neo. Quiet cabin, great views of the coast."),
            flight("CB 515", "Cobalt", "MAA", "BOM", 24.0, "Airbus A321neo", "VT-CBA"), 7),
        post("4", "priya", 6.0, 3, tr("Delayed two hours but the sunset made up for it."),
            flight("VL 3", "Vela Airlines", "DEL", "NRT", 8.0, "Boeing 777-300ER"), 25),
        post("5", "nora", 4.0, 5, tr("Northern lights off the right wing for almost an hour."),
            flight("HY 77", "Hyperion Air", "OSL", "KEF", 7.0, "Airbus A320neo"), 133),
        post("6", "sam", 11.0, 4, tr("Window seat, clear skies all the way across."),
            flight("HY 88", "Hyperion Air", "JFK", "LAX", 14.0, "Airbus A220-300"), 11),
        post("7", "grace", 13.0, null, tr(
            "Tip from the crew: if your connection is under an hour, tell us before landing. We can often let you off " +
                "first, and the gate agent usually knows already.\n\nAlso, drink some water. More than you think.",
        ), flight("VL 205", "Vela Airlines", "LOS", "LHR", 16.0, "Airbus A350-900"), 1240),
        post("8", "mei", 5.0, 2, tr("Haze lifting just as we turned onto final."),
            flight("VL 241", "Vela Airlines", "BOM", "DEL", 7.0, "Airbus A350-900"), 31),
        post("9", "luca", 15.0, 0, tr(
            "Snow on the Alps, all the way to London. We left Rome in rain, broke through the cloud a few minutes after " +
                "takeoff, and from there it was one mountain after another: the Dolomites far off to the right, Mont Blanc " +
                "almost underneath us, and then the lakes catching the last of the light. The captain came on to point it out, " +
                "which I love. If you ever fly this route in winter, sit on the right and keep your camera within reach.",
        ), flight("CB 88", "Cobalt", "FCO", "LHR", 18.0, "Airbus A320neo"), 58),
        post("10", "arjun", 26.0, 4, tr("Short hop, long sunset."),
            flight("CB 602", "Cobalt", "MAA", "BLR", 28.0, "Airbus A321neo"), 15),
        post("11", "kenji", 30.0, 1, tr("Morning departure while the city was still asleep."),
            flight("HY 12", "Hyperion Air", "HND", "SIN", 34.0, "Boeing 787-9"), 22),
        post("12", "ana", 50.0, 3, tr("Fifteen hours, and every one of them worth it."),
            flight("VL 90", "Vela Airlines", "LHR", "SIN", 66.0, "Airbus A350-1000"), 19),
        post("13", "mei", 74.0, 5, tr("Not a filter. Just a very lucky night over the Arctic."),
            flight("VL 77", "Vela Airlines", "SIN", "LHR", 90.0, "Airbus A350-900"), 87),
        post("14", "me", 98.0, 0, tr("Early start, good coffee, better view."),
            flight("VL 21", "Vela Airlines", "DEL", "MAA", 101.0, "Airbus A320neo"), 12),
        post("15", "me", 1.0, 3, tr("Golden hour at the gate."),
            flight("CB 207", "Cobalt", "BOM", "MAA", 3.0, "Airbus A321neo"), 0, held = true),
        post("16", "sam", 120.0, 2, tr("Cloud tops all the way down."),
            flight("HY 301", "Hyperion Air", "LAX", "SFO", 122.0, "Airbus A220-300"), 8),
    )

    val people: List<FeedProfile> = seeds.map { p -> p.copy(stats = p.stats.copy(posts = posts.count { it.author.id == p.id && it.status == "visible" })) }

    private fun ids(vararg names: String) = names.map { "sample-$it" }

    val followersOf: Map<String, List<String>> = mapOf(
        "sample-me" to ids("ana", "priya", "arjun", "mei", "grace"),
        "sample-ana" to ids("me", "kenji", "priya", "mei", "luca", "grace", "sam"),
        "sample-kenji" to ids("me", "ana", "mei", "sam", "nora"),
        "sample-mei" to ids("me", "ana", "kenji", "luca", "grace"),
        "sample-priya" to ids("ana", "arjun"),
        "sample-sam" to ids("kenji"),
        "sample-luca" to ids("ana", "mei", "grace"),
        "sample-arjun" to ids("priya"),
        "sample-grace" to ids("ana", "mei", "luca"),
    )
    val followMe = followersOf.getValue("sample-me").toSet()

    val suggested: List<Triple<String, String, String?>> = listOf(
        Triple("sample-arjun", "home", "MAA"),
        Triple("sample-priya", "airport", "MAA"),
        Triple("sample-luca", "route", "FCO-LHR"),
        Triple("sample-grace", "popular", null),
        Triple("sample-sam", "popular", null),
    )

    private fun line(
        id: Long, kind: ActivityKind, hours: Double, by: List<String>, count: Int = by.size, post: String? = null, scene: Int? = null,
        text: String? = null, mentionIn: String? = null, unread: Boolean = false,
    ) = ActivityGroup(
        "${kind.name.lowercase()}:$id", kind, by.map { n -> authors.getValue("sample-$n").let { ActivityActor(it.id, it.displayName, avatar = it.avatar) } },
        count, post?.let { p -> ActivityPost("sample-post-$p", scene?.let { "sample:$it" }) }, text, mentionIn, ago(hours), unread, id, id,
    )

    val activity: List<ActivityGroup> = listOf(
        line(90, ActivityKind.Like, 0.4, listOf("mei", "ana", "grace"), 7, "3", 2, unread = true),
        line(80, ActivityKind.Comment, 1.2, listOf("arjun"), post = "3", scene = 2, text = tr("I was on the one after this. Same view!"), unread = true),
        line(70, ActivityKind.Follow, 3.0, listOf("grace"), unread = true),
        line(60, ActivityKind.Mention, 30.0, listOf("ana"), post = "12", scene = 3, text = tr("@TaraMenon you would love this one."), mentionIn = "comment"),
        line(50, ActivityKind.Follow, 70.0, listOf("arjun", "priya")),
        line(40, ActivityKind.Like, 96.0, listOf("priya"), 12, "14", 0),
        line(30, ActivityKind.Comment, 24.0 * 9, listOf("mei"), post = "14", scene = 0, text = tr("That coffee looks as good as the view.")),
        line(20, ActivityKind.Follow, 24.0 * 16, listOf("ana", "mei")),
    )

    val devices = mutableListOf(
        LinkedDevice("sample-device-1", tr("This phone"), ago(24.0 * 210), current = true),
        LinkedDevice("sample-device-2", "iPad", ago(24.0 * 12)),
    )
}
