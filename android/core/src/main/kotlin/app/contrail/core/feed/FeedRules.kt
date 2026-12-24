package app.contrail.core.feed

import app.contrail.core.model.Flight
import java.text.Normalizer
import java.time.Duration
import java.time.Instant

/** What may be posted, checked on the device first with the server's own rules (backend/src/moderation.ts). */
object FeedRules {
    /** Routes the server takes for Your routes. */
    const val MAX_ROUTES = 40
    private const val MAX_BIO_LINES = 4

    /** Control and invisible formatting characters, except the line break. */
    private val INVISIBLE = Regex("[\\u0000-\\u0008\\u000B-\\u001F\\u007F-\\u009F\\u200B-\\u200F\\u202A-\\u202E\\u2060-\\u2069\\uFEFF]")
    private val SPACES = Regex("[ \\t]+")
    private val AROUND_BREAK = Regex(" *\\n *")
    private val BREAKS = Regex("\\n{3,}")
    private val FLIGHT_NUMBER = Regex("([A-Z][A-Z0-9][A-Z]?|[0-9][A-Z])0*([0-9]{1,4})[A-Z]?")
    private val AIRPORT = Regex("[A-Z]{3}")

    /** Trimmed, single spaces, at most one empty line in a row, nothing invisible. */
    fun tidy(raw: String): String = Normalizer.normalize(raw, Normalizer.Form.NFC)
        .replace("\r\n", "\n").replace('\r', '\n')
        .replace(INVISIBLE, "")
        .replace(SPACES, " ")
        .replace(AROUND_BREAK, "\n")
        .replace(BREAKS, "\n\n")
        .trim()

    /** Characters as the server counts them: an emoji outside the basic plane is one, not two. */
    fun length(text: String): Int = text.codePointCount(0, text.length)

    fun cleanName(raw: String): String? =
        tidy(raw).takeIf { '\n' !in it && length(it) in FeedLimits.MIN_NAME..FeedLimits.MAX_NAME }

    fun cleanCaption(raw: String): String? = tidy(raw).takeIf { length(it) <= FeedLimits.MAX_CAPTION }
    fun cleanComment(raw: String): String? = tidy(raw).takeIf { length(it) in 1..FeedLimits.MAX_COMMENT }
    fun cleanBio(raw: String): String? =
        tidy(raw).takeIf { length(it) <= FeedLimits.MAX_BIO && it.count { c -> c == '\n' } < MAX_BIO_LINES }

    /** "maa " as "MAA", an empty field as "", anything else null. */
    fun cleanAirport(raw: String): String? = raw.trim().uppercase().takeIf { it.isEmpty() || AIRPORT.matches(it) }

    /** A code as someone copied it, without the spaces and dashes that only make it easier to read. */
    fun cleanLinkCode(raw: String): String = raw.filterNot { it.isWhitespace() || it == '-' || it == '\u2013' }.uppercase()

    /** A post needs a photo or some words. */
    fun canPost(caption: String, hasPhoto: Boolean): Boolean {
        val clean = cleanCaption(caption) ?: return false
        return hasPhoto || clean.isNotEmpty()
    }

    /**
     * Your own routes for Your routes and suggestions: newest first, each once whichever way it was flown. Sample
     * trips count only on the [sampleFeed].
     */
    fun routes(flights: List<Flight>, sampleFeed: Boolean = false): List<String> = flights.asSequence()
        .filter { sampleFeed || !it.isSample }
        .sortedByDescending { it.departure.scheduled }
        .mapNotNull { f -> routeKey(f.departure.airport.iata.uppercase(), f.arrival.airport.iata.uppercase()) }
        .distinct().take(MAX_ROUTES).toList()

    /**
     * Flights you can post from: flown in the last year or leaving within a day, newest first, at most 30. A sample
     * trip never goes on a real feed, where nobody could tell it was made up.
     */
    fun postable(flights: List<Flight>, now: Instant, sampleFeed: Boolean = false): List<Flight> = flights
        .filter { sampleFeed || !it.isSample }
        .filter { it.departure.scheduled in now.minus(Duration.ofDays(366))..now.plus(Duration.ofDays(1)) && tagFor(it) != null }
        .sortedByDescending { it.departure.scheduled }.take(30)

    /**
     * What a post says about one of your flights. Seat, cabin, booking code and notes have no place in it. Null when
     * the flight has no route or number the feed understands.
     */
    fun tagFor(flight: Flight): FeedFlightTag? {
        val from = flight.departure.airport.iata.uppercase()
        val to = flight.arrival.airport.iata.uppercase()
        if (routeKey(from, to) == null) return null
        val number = FLIGHT_NUMBER.matchEntire(flight.number.uppercase().filter { it in 'A'..'Z' || it in '0'..'9' }) ?: return null
        val registration = flight.aircraft?.registration?.uppercase()?.filter { it in 'A'..'Z' || it in '0'..'9' || it == '-' }
        return FeedFlightTag(
            number = "${number.groupValues[1]} ${number.groupValues[2]}",
            airline = short(flight.airlineName),
            from = from,
            to = to,
            date = flight.departure.scheduled.atZone(flight.departure.airport.zone).toLocalDate().toString(),
            aircraft = short(flight.aircraft?.model.orEmpty()),
            registration = registration?.takeIf { it.length in 2..10 },
        )
    }

    private fun short(text: String): String? = tidy(text).replace('\n', ' ').take(60).trim().ifEmpty { null }

    private fun routeKey(a: String, b: String): String? {
        if (!AIRPORT.matches(a) || !AIRPORT.matches(b) || a == b) return null
        return if (a < b) "$a-$b" else "$b-$a"
    }
}
