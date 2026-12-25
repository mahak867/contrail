package app.contrail.core.flight

/** Different feeds write one gate as "A36", "36" or "Gate 036". Compares what they mean, not how they are written. */
object GateNormalizer {
    fun normalize(gate: String?, terminal: String? = null): String {
        var g = gate.orEmpty().uppercase().replace("GATE", "").filterNot { it.isWhitespace() || it == '-' || it == '_' }
        val t = normalizeTerminal(terminal)
        // Terminal A's gate "A36" is also written "36".
        if (t.length == 1 && t[0].isLetter() && g.length > 1 && g[0] == t[0] && g[1].isDigit()) g = g.drop(1)
        val i = g.indexOfFirst(Char::isDigit)
        if (i < 0) return g
        var rest = g.substring(i)
        while (rest.length > 1 && rest[0] == '0' && rest[1].isDigit()) rest = rest.drop(1)
        return g.substring(0, i) + rest
    }

    /** "Terminal 5" is "5". */
    fun normalizeTerminal(terminal: String?): String =
        terminal.orEmpty().uppercase().replace("TERMINAL", "").filterNot { it.isWhitespace() || it == '-' }

    fun same(gateA: String?, terminalA: String?, gateB: String?, terminalB: String?): Boolean =
        normalize(gateA, terminalA) == normalize(gateB, terminalB)
}
