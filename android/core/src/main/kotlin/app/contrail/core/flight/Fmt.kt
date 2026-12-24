package app.contrail.core.flight

import app.contrail.core.i18n.tr
import java.text.NumberFormat
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.chrono.IsoChronology
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.time.format.FormatStyle
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlin.math.roundToInt

/** Times, dates and amounts as the reader's language writes them. A clock time is always the airport's, never the phone's. */
object Fmt {
    /** The phone's own 12 or 24-hour choice. The app sets it at start; null follows the language. */
    @Volatile var clock24: Boolean? = null

    // Patterns

    private enum class Shape { Time12, Time24, Day, DayYear }

    private val formatters = ConcurrentHashMap<Pair<Shape, Locale>, DateTimeFormatter>()

    private fun formatter(shape: Shape, locale: Locale): DateTimeFormatter = formatters.getOrPut(shape to locale) {
        val pattern = when (shape) {
            Shape.Time12 -> clockPattern(locale).takeIf { 'a' in it } ?: "h:mm a"
            Shape.Time24 -> clockPattern(locale).takeIf { 'H' in it } ?: "HH:mm"
            Shape.Day -> datePattern(locale, year = false)
            Shape.DayYear -> datePattern(locale, year = true)
        }
        DateTimeFormatter.ofPattern(pattern, locale)
    }

    private fun clockPattern(locale: Locale): String =
        DateTimeFormatterBuilder.getLocalizedDateTimePattern(null, FormatStyle.SHORT, IsoChronology.INSTANCE, locale)
            .replace('\u202F', ' ').replace('\u00A0', ' ')
            .replace('B', 'a') // "in the evening" markers, which older phones can't format

    /** Day and month in the order the language uses. */
    private fun datePattern(locale: Locale, year: Boolean): String {
        val cjk = when (locale.language) {
            "zh", "ja" -> "M月d日" to "yyyy年M月d日"
            "ko" -> "M월 d일" to "yyyy년 M월 d일"
            else -> null
        }
        if (cjk != null) return if (year) cjk.second else "${cjk.first} EEE"
        val short = DateTimeFormatterBuilder.getLocalizedDateTimePattern(FormatStyle.SHORT, null, IsoChronology.INSTANCE, locale)
        val monthFirst = short.indexOf('M') < short.indexOf('d') && !short.startsWith("y")
        return when {
            monthFirst -> if (year) "MMM d, yyyy" else "EEE, MMM d"
            else -> if (year) "d MMM yyyy" else "EEE d MMM"
        }
    }

    // Clock and calendar

    fun uses24Hour(locale: Locale = Locale.getDefault()): Boolean = 'a' !in clockPattern(locale)

    /** "14:05" or "2:05 PM" on the clock at [zone]. */
    fun time(at: Instant, zone: ZoneId, use24Hour: Boolean? = clock24, locale: Locale = Locale.getDefault()): String {
        val shape = if (use24Hour ?: uses24Hour(locale)) Shape.Time24 else Shape.Time12
        return formatter(shape, locale).format(at.atZone(zone))
    }

    /** "Mon 1 Jun". */
    fun day(at: Instant, zone: ZoneId, locale: Locale = Locale.getDefault()): String = formatter(Shape.Day, locale).format(at.atZone(zone))

    /** "1 Jun 2026". */
    fun dayYear(at: Instant, zone: ZoneId, locale: Locale = Locale.getDefault()): String = formatter(Shape.DayYear, locale).format(at.atZone(zone))

    /** "+1" when the arrival is on a later local date than the departure, "-1" for an earlier one, null for the same day. */
    fun dayOffset(from: Instant, fromZone: ZoneId, to: Instant, toZone: ZoneId): String? {
        val days = ChronoUnit.DAYS.between(from.atZone(fromZone).toLocalDate(), to.atZone(toZone).toLocalDate())
        return if (days == 0L) null else if (days > 0) "+$days" else "$days"
    }

    // Zones

    private val zoneNames = DateTimeFormatter.ofPattern("zzz", Locale.US)
    private val americanNames = setOf("EST", "EDT", "CST", "CDT", "MST", "MDT", "PST", "PDT", "AKST", "AKDT", "HST")
    // Older names still in use for cities that have since changed them in English.
    private val renamed = mapOf("Calcutta" to "Kolkata", "Saigon" to "Ho Chi Minh", "Katmandu" to "Kathmandu", "Rangoon" to "Yangon", "Kiev" to "Kyiv")

    /**
     * Names the clock a time is on: "EDT", "BST" or "GMT" where people use those, otherwise the place ("Delhi time")
     * rather than a raw offset. Short names shared by several countries ("IST") are never used.
     */
    fun zoneLabel(at: Instant, zone: ZoneId, place: String? = null): String {
        val id = zone.id
        val offset = zone.rules.getOffset(at)
        if (id == "Europe/London") return if (offset == ZoneOffset.UTC) "GMT" else "BST"
        if (id.startsWith("America/") || id.startsWith("US/") || id.startsWith("Canada/") || id == "Pacific/Honolulu") {
            val name = zoneNames.format(at.atZone(zone))
            if (name in americanNames) return name
        }
        if (offset == ZoneOffset.UTC) return "GMT"
        val named = place?.trim()?.ifEmpty { null } ?: zoneCity(id) ?: return "GMT${offset.id}"
        return tr("%@ time", named)
    }

    /** "Asia/Tokyo" is "Tokyo"; null for a zone that names no place. */
    fun zoneCity(id: String): String? {
        val parts = id.split('/')
        if (parts.size < 2 || parts[0] == "Etc" || parts[0] == "SystemV") return null
        return (renamed[parts.last()] ?: parts.last()).replace('_', ' ').ifEmpty { null }
    }

    /** "3:52 AM" when that clock matches the phone's, "3:52 AM Amsterdam time" when the airport is somewhere else. */
    fun timeNamingZone(at: Instant, zone: ZoneId, place: String? = null, device: ZoneId = ZoneId.systemDefault()): String {
        val text = time(at, zone)
        return if (zone.rules.getOffset(at) == device.rules.getOffset(at)) text else "$text ${zoneLabel(at, zone, place)}"
    }

    // Spans of time

    /** "45m" or "2h 05m", without a sign. */
    fun duration(span: Duration): String {
        val m = (abs(span.seconds) / 60.0).roundToInt()
        return if (m < 60) tr("%@m", m) else tr("%@h %@m", m / 60, (m % 60).toString().padStart(2, '0'))
    }

    /** "38 min" under an hour, "2h 30m" from there. */
    fun minutes(count: Int): String {
        val m = maxOf(0, count)
        return if (m < 60) tr("%@ min", m) else duration(Duration.ofMinutes(m.toLong()))
    }

    /** "in 2h 05m", "now" or "2h 05m ago". */
    fun relative(at: Instant, now: Instant): String {
        val left = Duration.between(now, at)
        return if (abs(left.seconds) < 60) tr("now") else if (left.isNegative) tr("%@ ago", duration(left)) else tr("in %@", duration(left))
    }

    /** "just now" or "4m ago", for "as of" labels. */
    fun ago(at: Instant, now: Instant): String {
        val age = Duration.between(at, now)
        return if (age.seconds < 60) tr("just now") else tr("%@ ago", duration(age))
    }

    /** "25m late", "10m early", or "On time" within five minutes. */
    fun delay(minutes: Int): String {
        val span = duration(Duration.ofMinutes(minutes.toLong()))
        return if (minutes >= 5) tr("%@ late", span) else if (minutes <= -5) tr("%@ early", span) else tr("On time")
    }

    // Amounts

    fun number(value: Double, digits: Int = 0, locale: Locale = Locale.getDefault()): String =
        NumberFormat.getNumberInstance(locale).apply { minimumFractionDigits = digits; maximumFractionDigits = digits }.format(value)

    /** "5,540 km" or "3,442 mi". */
    fun distance(km: Double, miles: Boolean, locale: Locale = Locale.getDefault()): String =
        if (miles) tr("%@ mi", number(km / 1.609344, locale = locale)) else tr("%@ km", number(km, locale = locale))
}
