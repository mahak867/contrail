package app.contrail.core.data

import app.contrail.core.i18n.tr
import app.contrail.core.model.Airport
import app.contrail.core.model.ContrailJson
import kotlinx.serialization.Serializable
import java.text.Normalizer
import java.util.Locale

/**
 * Over 5,400 airports, on the device: OurAirports (public domain), with time zones and city names from OpenFlights (ODbL).
 * Large airports come first, so a search shows them before small ones.
 */
class AirportDatabase(val all: List<Airport>) {
    private class SearchKey(val airport: Airport, val city: String, val name: String)

    private val byIata = all.filter { it.iata.isNotEmpty() }.associateBy { it.iata }
    private val byIcao = all.filter { it.icao.isNotEmpty() }.associateBy { it.icao }
    private val keys = all.map { SearchKey(it, fold(it.city), fold(it.name)) }

    /** By IATA or ICAO code, in any case. */
    fun airport(code: String): Airport? {
        val c = code.trim().uppercase()
        return if (c.length == 4) byIcao[c] ?: byIata[c] else byIata[c] ?: byIcao[c]
    }

    /** An exact code first, then cities that start with the words, then any city or name with a word that does, then the rest. */
    fun search(query: String, limit: Int = 30): List<Airport> {
        val q = fold(query.trim())
        if (q.isEmpty()) return emptyList()
        val exact = if (q.length <= 4) airport(q) else null
        fun rank(k: SearchKey): Int? = when {
            k.airport === exact -> 0
            k.city.startsWith(q) -> 1
            // A code people typed on purpose isn't also a piece of other names.
            exact != null -> null
            " $q" in k.city || " $q" in " ${k.name}" -> 2
            q in k.city || q in k.name -> 3
            else -> null
        }
        return keys.mapNotNull { k -> rank(k)?.let { it to k } }
            // "lon" is London before Londrina.
            .sortedWith(compareBy({ it.first }, { if (it.first == 1) it.second.city.length else 0 }))
            .take(limit).map { it.second.airport }
    }

    /** The airport an API answer means: our own record when we have one, otherwise what the answer says. */
    fun resolve(
        iata: String?, icao: String?, name: String? = null, city: String? = null, countryCode: String? = null,
        lat: Double? = null, lon: Double? = null, tz: String? = null,
    ): Airport {
        iata?.let { byIata[it.uppercase()] }?.let { return it }
        icao?.let { byIcao[it.uppercase()] }?.let { return it }
        if (iata.isNullOrEmpty() && icao.isNullOrEmpty()) return unknown()
        return Airport(
            iata = iata.orEmpty(), icao = icao.orEmpty(), name = name ?: iata ?: icao.orEmpty(), city = city ?: name.orEmpty(),
            country = countryCode?.let { Locale("", it).getDisplayCountry(Locale.ENGLISH) }.orEmpty(),
            lat = lat ?: 0.0, lon = lon ?: 0.0, tz = tz ?: "UTC",
        )
    }

    @Serializable
    private class Row(val i: String, val c: String, val n: String, val t: String, val k: String, val la: Double, val lo: Double, val z: String)

    companion object {
        /** Read once, on first use. Touch it off the main thread. */
        val shared: Lazy<AirportDatabase> = lazy(::load)

        private fun load(): AirportDatabase {
            val json = checkNotNull(AirportDatabase::class.java.getResourceAsStream("/airports.json")) { "airports.json is missing" }
                .use { it.readBytes().toString(Charsets.UTF_8) }
            return AirportDatabase(ContrailJson.decodeFromString<List<Row>>(json).map { Airport(it.i, it.c, it.n, it.t, it.k, it.la, it.lo, it.z) })
        }

        private fun unknown() = Airport(iata = "???", name = tr("Unknown airport"), city = "", country = "", lat = 0.0, lon = 0.0, tz = "UTC")

        private val marks = Regex("\\p{Mn}+")
        // Letters that aren't a plain letter with a mark on it.
        private val letters = mapOf('ø' to "o", 'ł' to "l", 'đ' to "d", 'ð' to "d", 'ı' to "i", 'ß' to "ss", 'æ' to "ae", 'œ' to "oe")

        /** "Málaga" is "malaga" and "Tromsø" is "tromso", so plain typing finds them. */
        fun fold(text: String): String {
            val lower = text.lowercase()
            if (lower.all { it.code < 128 }) return lower
            val plain = marks.replace(Normalizer.normalize(lower, Normalizer.Form.NFD), "")
            return buildString(plain.length) { plain.forEach { append(letters[it] ?: it) } }
        }
    }
}
