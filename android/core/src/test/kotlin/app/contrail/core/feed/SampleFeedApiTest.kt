package app.contrail.core.feed

import app.contrail.core.store.Clock
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

class SampleFeedApiTest {
    private val now = Instant.parse("2026-12-24T12:00:00Z")
    private val api = SampleFeedApi({ now })

    @Test fun `the same clock gives the same feed, with every kind of post`() = runBlocking {
        val first = api.posts(FeedScope.Everyone, null, emptyList(), null)
        assertEquals(first, SampleFeedApi({ now }).posts(FeedScope.Everyone, null, emptyList(), null))
        val all = first.posts + api.posts(FeedScope.Everyone, null, emptyList(), first.next).posts
        assertTrue(all.size >= 12 && all.map { it.id }.toSet().size == all.size)
        assertEquals((0..5).map { "sample:$it" }.toSet(), all.mapNotNull { it.photo?.url }.toSet())
        assertTrue(all.any { it.photo == null } && all.any { it.isHeld && it.mine })
        assertTrue(all.all { FeedRules.cleanCaption(it.caption) == it.caption })
        assertTrue(all.any { it.caption.length > 300 })
        // Counts match what opens behind them.
        for (p in all) assertEquals(p.id, p.comments, api.comments(p.id, null).comments.size)
        assertTrue(all.mapNotNull { it.photo }.map { it.displayAspect }.toSet().size >= 4)
    }

    @Test fun `every person, line and suggestion leads somewhere`() = runBlocking {
        val activity = api.activity(null).groups
        assertEquals(ActivitySection.entries, ActivitySection.split(activity, now).map { it.first })
        for (g in activity) {
            g.post?.let { api.post(it.id) }
            g.actors.forEach { api.profile(it.id) }
        }
        for (p in api.suggestions()) assertTrue(FeedText.suggestionReason(p) != null && !p.followedByMe)
        val me = api.profile("sample-me")
        assertEquals(me.stats.posts, api.profilePosts("sample-me", null).posts.count { it.status == "visible" })
        assertEquals(me.stats.following, api.people("sample-me", PeopleKind.Following, null).accounts.size)
        assertTrue(api.posts(FeedScope.MyRoutes, null, listOf("BOM-MAA"), null).posts.isNotEmpty())
    }

    @Test fun `trending topics open posts`() = runBlocking {
        val trending = api.trending()
        assertTrue(trending.airports.isNotEmpty() && trending.aircraft.isNotEmpty())
        for (t in trending.aircraft) assertTrue(api.posts(FeedScope.ForYou, FeedTopic(FeedTopic.Kind.Aircraft, t.key), emptyList(), null).posts.isNotEmpty())
    }
}
