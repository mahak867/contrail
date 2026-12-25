package app.contrail.core.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale

class FeedTextTest {
    private val now = Instant.parse("2026-12-24T12:00:00Z")
    private fun label(at: String, locale: Locale = Locale.US) = FeedText.time(Instant.parse(at), now, ZoneOffset.UTC, locale)

    @Test fun `times are short, then dates`() {
        assertEquals("Just now", label("2026-12-24T11:59:30Z"))
        // A server clock a little ahead of the phone's.
        assertEquals("Just now", label("2026-12-24T12:02:00Z"))
        assertEquals("12m", label("2026-12-24T11:48:00Z"))
        assertEquals("2h", label("2026-12-24T09:01:00Z"))
        assertEquals("6d", label("2026-12-17T12:01:00Z"))
        assertEquals("Dec 14", label("2026-12-14T12:00:00Z"))
        assertEquals("Dec 14, 2025", label("2025-12-14T12:00:00Z"))
        assertEquals("14 déc.", label("2026-12-14T12:00:00Z", Locale.FRANCE))
        assertEquals("12/14", label("2026-12-14T12:00:00Z", Locale.JAPAN))
        for (tag in listOf("pt-BR", "de", "es", "hi", "zh-CN", "ko", "ar", "ru")) {
            assertFalse(tag, label("2026-12-14T12:00:00Z", Locale.forLanguageTag(tag)).contains("26"))
        }
        assertEquals("1 hour ago", FeedText.spokenTime(Instant.parse("2026-12-24T11:00:00Z"), now, ZoneOffset.UTC, Locale.US))
    }

    @Test fun `counts are short and never rounded up`() {
        assertEquals("999", FeedText.count(999, Locale.US))
        assertEquals("1K", FeedText.count(1_099, Locale.US))
        assertEquals("1.2K", FeedText.count(1_299, Locale.US))
        assertEquals("1,2K", FeedText.count(1_299, Locale.GERMANY))
        assertEquals("999K", FeedText.count(999_999, Locale.US))
        assertEquals("3.4M", FeedText.count(3_450_000, Locale.US))
    }

    private fun group(kind: ActivityKind, count: Int, vararg names: String, mentionIn: String? = null, unread: Boolean = false, at: String = "2026-12-24T10:00:00Z") =
        ActivityGroup("$kind", kind, names.map { ActivityActor(it, it) }, count, mentionIn = mentionIn, text = "Nice!", createdAt = Instant.parse(at).toEpochMilli().toDouble(), unread = unread)

    @Test fun `activity lines name people, then count the rest`() {
        assertEquals("Ana liked your post.", FeedText.headline(group(ActivityKind.Like, 1, "Ana")))
        assertEquals("Ana and Kenji liked your post.", FeedText.headline(group(ActivityKind.Like, 2, "Ana", "Kenji")))
        assertEquals("Ana and 12 others liked your post.", FeedText.headline(group(ActivityKind.Like, 13, "Ana", "Kenji", "Mei")))
        assertEquals("Ana mentioned you in a comment.", FeedText.headline(group(ActivityKind.Mention, 1, "Ana", mentionIn = "comment")))
        assertEquals("Someone started following you.", FeedText.headline(group(ActivityKind.Follow, 1)))
        assertEquals("Ana commented on your post., 2 hours ago, Nice!", FeedText.spoken(group(ActivityKind.Comment, 1, "Ana"), now))
        assertNull(FeedText.quote(group(ActivityKind.Like, 1, "Ana")))
        assertTrue(FeedText.offersFollowBack(group(ActivityKind.Follow, 1, "Ana")))
    }

    @Test fun `activity splits into new, this week and earlier`() {
        val split = ActivitySection.split(
            listOf(
                group(ActivityKind.Like, 1, "a", unread = true, at = "2026-11-01T00:00:00Z"),
                group(ActivityKind.Like, 1, "b"),
                group(ActivityKind.Like, 1, "c", at = "2026-12-01T00:00:00Z"),
            ), now,
        )
        assertEquals(listOf(ActivitySection.New, ActivitySection.ThisWeek, ActivitySection.Earlier), split.map { it.first })
    }

    @Test fun `suggestions say why`() {
        fun reason(reason: String?, code: String? = null) = FeedText.suggestionReason(FeedPerson("a", "Ana", reason = reason, reasonCode = code))
        assertEquals("Based at MAA", reason("home", "MAA"))
        assertEquals("Flies BOM\u2013MAA", reason("route", "BOM-MAA"))
        assertEquals("Popular on the feed", reason("popular"))
        assertNull(reason("something new"))
    }

    @Test fun `the badge stops at 99`() {
        assertNull(FeedText.badge(ActivityUnread(0)))
        assertEquals("7", FeedText.badge(ActivityUnread(7)))
        assertEquals("99+", FeedText.badge(ActivityUnread(99, more = true)))
    }
}
