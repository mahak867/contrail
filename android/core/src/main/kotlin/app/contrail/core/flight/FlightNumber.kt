package app.contrail.core.flight

/** "ua841", "UA 0841", "6E-2045": an airline code (two characters, one may be a digit, or three letters) and a number. */
object FlightNumber {
    data class Parts(val airline: String, val number: String)

    private val junk = Regex("[^A-Z0-9]")
    private val shape = Regex("([A-Z]{3}|[A-Z][A-Z0-9]|[0-9][A-Z])([0-9]{1,4})[A-Z]?")

    /** Null when it isn't a flight number. Leading zeros and a trailing letter are dropped from the number. */
    fun parse(raw: String): Parts? {
        val (airline, digits) = shape.matchEntire(junk.replace(raw.uppercase(), ""))?.destructured ?: return null
        return Parts(airline, digits.trimStart('0').ifEmpty { "0" })
    }

    /** "UA 841". */
    fun display(raw: String): String = parse(raw)?.let { "${it.airline} ${it.number}" } ?: raw.trim().uppercase()

    /** "UA841". */
    fun compact(raw: String): String = parse(raw)?.let { it.airline + it.number } ?: raw.uppercase().filterNot(Char::isWhitespace)
}
