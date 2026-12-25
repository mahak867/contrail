package app.contrail.core.feed

import app.contrail.core.i18n.tr
import app.contrail.core.i18n.trCount
import java.text.DecimalFormatSymbols
import java.text.NumberFormat
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.chrono.IsoChronology
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.time.format.FormatStyle
import java.util.Locale

/** The feed's wording: what a line says, how long ago it was, and what a screen reader says for it. */
object FeedText {
    // Time

    /** "Just now", "12m", "2h", "3d", then the date, with the year once it is another year. */
    fun time(at: Instant, now: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String {
        val minutes = Duration.between(at, now).toMinutes()
        return when {
            minutes < 1 -> tr("Just now")
            minutes < 60 -> tr("%@m", minutes)
            minutes < 24 * 60 -> tr("%@h", minutes / 60)
            minutes < 7 * 24 * 60 -> tr("%@d", minutes / (24 * 60))
            else -> {
                val day = at.atZone(zone).toLocalDate()
                day.format(formatter(withYear = day.year != now.atZone(zone).year, locale))
            }
        }
    }

    /** The same moment in full words: "2 hours ago". */
    fun spokenTime(at: Instant, now: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String {
        val minutes = Duration.between(at, now).toMinutes().toInt()
        return when {
            minutes < 1 -> tr("Just now")
            minutes < 60 -> trCount(minutes, "%@ minute ago", "%@ minutes ago")
            minutes < 24 * 60 -> trCount(minutes / 60, "%@ hour ago", "%@ hours ago")
            minutes < 7 * 24 * 60 -> trCount(minutes / (24 * 60), "%@ day ago", "%@ days ago")
            else -> at.atZone(zone).toLocalDate().format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG).withLocale(locale))
        }
    }

    /** A post's flight day, "2026-12-18" as "Dec 18, 2026"; whatever the server sent when it isn't a day. */
    fun flightDay(date: String, locale: Locale = Locale.getDefault()): String =
        runCatching { LocalDate.parse(date) }.getOrNull()?.format(formatter(withYear = true, locale)) ?: date

    /** The locale's own medium date, without the year when [withYear] is off. */
    private fun formatter(withYear: Boolean, locale: Locale): DateTimeFormatter {
        val full = DateTimeFormatterBuilder.getLocalizedDateTimePattern(FormatStyle.MEDIUM, null, IsoChronology.INSTANCE, locale)
        if (withYear) return DateTimeFormatter.ofPattern(full, locale)
        val short = full.replace(YEAR, "").trim(' ', ',', '/', '-', '.')
        return DateTimeFormatter.ofPattern(short, locale)
    }

    /** The year with the comma or word that only belongs to it, as in "d 'de' MMM 'de' y" or "y年M月d日". */
    private val YEAR = Regex("[ ,/.-]*('[^']*')?[ ,/.-]*[yu]+(년|年| ?'[^']*'\\.?)?")

    // Numbers

    /** "940", "1.2K", "12K", "3.4M". Rounded down, so a count never claims more than there are. */
    fun count(n: Int, locale: Locale = Locale.getDefault()): String {
        val (unit, suffix) = when {
            n < 1_000 -> return NumberFormat.getIntegerInstance(locale).format(n)
            n < 1_000_000 -> 1_000 to "K"
            else -> 1_000_000 to "M"
        }
        val tenths = n / (unit / 10)
        val whole = tenths / 10
        val number = if (whole < 10 && tenths % 10 != 0) "$whole${DecimalFormatSymbols.getInstance(locale).decimalSeparator}${tenths % 10}" else "$whole"
        return number + suffix
    }

    fun spokenLikes(n: Int): String = trCount(n, "%@ like", "%@ likes")
    fun spokenComments(n: Int): String = trCount(n, "%@ comment", "%@ comments")

    /** The badge's text, or null when there is nothing new. */
    fun badge(unread: ActivityUnread): String? = when {
        unread.more -> "99+"
        unread.unread > 0 -> unread.unread.toString()
        else -> null
    }

    fun spokenBadge(unread: ActivityUnread): String? = when {
        unread.more -> tr("More than 99 new")
        unread.unread > 0 -> tr("%@ new", unread.unread)
        else -> null
    }

    // Activity

    /** The name an activity line starts with, for setting it in bold. */
    fun leadName(group: ActivityGroup): String = group.actors.firstOrNull()?.displayName ?: tr("Someone")

    /** "Ana Lima and 12 others liked your post." */
    fun headline(group: ActivityGroup): String {
        val first = leadName(group)
        val second = group.actors.getOrNull(1)?.displayName
        val others = (group.count - 1).coerceAtLeast(0)
        return when (group.kind) {
            ActivityKind.Like -> when {
                others == 0 -> tr("%@ liked your post.", first)
                others == 1 && second != null -> tr("%@ and %@ liked your post.", first, second)
                else -> tr("%@ and %@ others liked your post.", first, others)
            }
            ActivityKind.Follow -> when {
                others == 0 -> tr("%@ started following you.", first)
                others == 1 && second != null -> tr("%@ and %@ started following you.", first, second)
                else -> tr("%@ and %@ others started following you.", first, others)
            }
            ActivityKind.Comment -> tr("%@ commented on your post.", first)
            ActivityKind.Mention ->
                if (group.mentionIn == "comment") tr("%@ mentioned you in a comment.", first) else tr("%@ mentioned you in a post.", first)
        }
    }

    /** The comment or caption under an activity line, or null. */
    fun quote(group: ActivityGroup): String? =
        group.text?.trim()?.takeIf { it.isNotEmpty() && (group.kind == ActivityKind.Comment || group.kind == ActivityKind.Mention) }

    fun spoken(group: ActivityGroup, now: Instant): String =
        listOfNotNull(headline(group), spokenTime(group.created, now), quote(group)).joinToString(", ")

    /** One new follower: the line can offer to follow them back. */
    fun offersFollowBack(group: ActivityGroup): Boolean =
        group.kind == ActivityKind.Follow && group.count == 1 && group.actors.singleOrNull()?.following == false

    // People, flights and topics

    /** Why someone is suggested: "Based at MAA", "Flies BOM–MAA". Null for a reason this app doesn't know. */
    fun suggestionReason(person: FeedPerson): String? {
        val code = person.reasonCode.orEmpty()
        return when (person.reason) {
            "home" -> if (code.isEmpty()) tr("From your airport") else tr("Based at %@", code)
            "airport" -> if (code.isEmpty()) tr("Posts from your airport") else tr("Posts from %@", code)
            "route" -> if (code.isEmpty()) tr("Flies your routes") else tr("Flies %@", code.replace('-', '\u2013'))
            "popular" -> tr("Popular on the feed")
            else -> null
        }
    }

    fun spokenFlight(tag: FeedFlightTag): String = tr("Flight %@, %@ to %@, %@", tag.number, tag.from, tag.to, flightDay(tag.date))

    fun spokenTopic(topic: FeedTopic, posts: Int): String = when (topic.kind) {
        FeedTopic.Kind.Airport -> tr("Airport %@, %@ posts in the last day", topic.key, posts)
        FeedTopic.Kind.Aircraft -> tr("Aircraft %@, %@ posts in the last day", topic.key, posts)
    }
}

/** The Activity screen's headings: what is new since the last look, then by age. */
enum class ActivitySection {
    New, ThisWeek, Earlier;

    val title: String
        get() = when (this) {
            New -> tr("New")
            ThisWeek -> tr("This week")
            Earlier -> tr("Earlier")
        }

    companion object {
        fun of(group: ActivityGroup, now: Instant): ActivitySection = when {
            group.unread -> New
            Duration.between(group.created, now) < Duration.ofDays(7) -> ThisWeek
            else -> Earlier
        }

        /** The lines under each heading, empty headings left out, each keeping its newest-first order. */
        fun split(groups: List<ActivityGroup>, now: Instant): List<Pair<ActivitySection, List<ActivityGroup>>> {
            val bySection = groups.groupBy { of(it, now) }
            return entries.mapNotNull { s -> bySection[s]?.let { s to it } }
        }
    }
}
