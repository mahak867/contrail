package app.contrail.core.i18n

/**
 * Every sentence a person reads goes through [tr], keyed by its English text, the same way the iPhone app's
 * Localizable.xcstrings is keyed. `%@` marks an argument (`%1$@` when a language needs another order), so a translation
 * made for one app can serve the other. A sentence with no translation shows in English.
 */
object Translations {
    @Volatile var table: Map<String, String> = emptyMap()
}

fun tr(english: String, vararg args: Any?): String = fill(Translations.table[english] ?: english, args)

/** "1 flight" or "3 flights". Both forms carry `%@` for the number. */
fun trCount(count: Int, one: String, many: String): String = tr(if (count == 1) one else many, count)

private val slot = Regex("%(?:(\\d+)\\$)?@")

private fun fill(pattern: String, args: Array<out Any?>): String {
    if (args.isEmpty()) return pattern
    var next = 0
    return slot.replace(pattern) { m ->
        val index = m.groupValues[1].toIntOrNull()?.minus(1) ?: next++
        args.getOrNull(index)?.toString().orEmpty()
    }
}
