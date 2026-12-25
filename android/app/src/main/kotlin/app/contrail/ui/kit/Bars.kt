package app.contrail.ui.kit

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.Logbook
import app.contrail.core.i18n.trCount
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import java.time.Month
import java.time.format.TextStyle
import java.util.Locale

/** What you flew most, each with a thin bar against the first. The number is the fact; the bar only helps the eye. */
@Composable
fun TopList(entries: List<Logbook.Entry>, modifier: Modifier = Modifier, shown: Int = 5, name: (Logbook.Entry) -> String = { it.name }, detail: (Logbook.Entry) -> String = { "" }) {
    val c = Contrail.colors
    val most = entries.maxOfOrNull { it.count } ?: return
    // Bars that are all the same length say nothing.
    val differ = entries.take(shown).any { it.count != most }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(14.dp)) {
        for (e in entries.take(shown)) Column(
            Modifier.clearAndSetSemantics { contentDescription = listOf(name(e), detail(e), trCount(e.count, "%@ flight", "%@ flights")).filter { it.isNotEmpty() }.joinToString(", ") },
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
                    Text(name(e), Modifier.weight(1f, fill = false), style = Contrail.type.small, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (detail(e).isNotEmpty()) Text(detail(e), Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyMedium, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Text(e.count.toString(), style = Contrail.type.small, color = c.ink)
            }
            if (differ) Bar(e.count / most.toFloat())
        }
    }
}

@Composable
fun Bar(share: Float, modifier: Modifier = Modifier, tint: Color = Contrail.colors.sky) {
    val shown by animateFloatAsState(share.coerceIn(0f, 1f), Motion.smooth(LocalReduceMotion.current))
    Box(modifier.fillMaxWidth().height(6.dp).clip(Corner.pill).background(Contrail.colors.raised)) {
        Box(Modifier.fillMaxWidth(shown).fillMaxHeight().clip(Corner.pill).background(tint))
    }
}

/** Twelve columns, January first. Each month with flights carries its number. */
@Composable
fun MonthBars(counts: List<Int>, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val most = counts.maxOrNull()?.coerceAtLeast(1) ?: return
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.Bottom) {
        counts.forEachIndexed { i, count ->
            val month = Month.of(i + 1)
            val full by animateFloatAsState(count / most.toFloat(), Motion.smooth(LocalReduceMotion.current))
            Column(
                Modifier.weight(1f).clearAndSetSemantics { contentDescription = "${month.getDisplayName(TextStyle.FULL, Locale.getDefault())}, ${trCount(count, "%@ flight", "%@ flights")}" },
                verticalArrangement = Arrangement.spacedBy(Space.xs), horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(if (count > 0) count.toString() else "", style = Contrail.type.tiny, color = c.ink, maxLines = 1, softWrap = false)
                Box(
                    Modifier.widthIn(max = 28.dp).fillMaxWidth().height(if (count == 0) 3.dp else 8.dp + 88.dp * full)
                        .clip(RoundedCornerShape(topStart = 5.dp, topEnd = 5.dp)).background(if (count == 0) c.line else c.sky),
                )
                Text(month.getDisplayName(TextStyle.NARROW, Locale.getDefault()), style = MaterialTheme.typography.labelSmall, color = c.muted, maxLines = 1)
            }
        }
    }
}
