package app.contrail.ui.kit

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CalendarMonth
import androidx.compose.material.icons.rounded.KeyboardArrowLeft
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.Fmt
import app.contrail.core.i18n.tr
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import java.time.LocalDate
import java.time.LocalTime
import java.time.YearMonth
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle as NameStyle
import java.time.temporal.WeekFields
import java.util.Locale

private const val AHEAD = 10

private fun LocalDate.spoken(): String = Fmt.dayYear(atStartOfDay().toInstant(ZoneOffset.UTC), ZoneOffset.UTC)
private fun LocalDate.weekday(): String = dayOfWeek.getDisplayName(NameStyle.SHORT, Locale.getDefault())

/** The days people add flights for, one tap each, and a calendar for every other day. [edge] lets it scroll out to the screen's edges. */
@Composable
fun DayStrip(label: String, day: LocalDate, today: LocalDate, onPick: (LocalDate) -> Unit, modifier: Modifier = Modifier, edge: Dp = Space.edge) {
    val near = (-1..AHEAD).map { today.plusDays(it.toLong()) }
    var calendar by rememberSaveable { mutableStateOf(false) }
    val list = rememberLazyListState()
    val other = day.takeIf { it !in near }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(Space.xs)) {
        Row(Modifier.padding(start = edge, end = edge - Space.xs), verticalAlignment = Alignment.CenterVertically) {
            Text(if (other == null) label else "$label · ${other.weekday()}, ${other.spoken()}", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = Contrail.colors.muted)
            PillButton(tr("Calendar"), { calendar = !calendar }, icon = Icons.Rounded.CalendarMonth, quiet = true, description = tr("Pick another date"))
        }
        LazyRow(Modifier.fillMaxWidth().selectableGroup(), list, PaddingValues(horizontal = edge), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            items(near.size, key = { near[it].toEpochDay() }) { i ->
                val d = near[i]
                val word = when (d) { today -> tr("Today"); today.plusDays(1) -> tr("Tomorrow"); today.minusDays(1) -> tr("Yesterday"); else -> d.weekday() }
                DayCell(word, d.dayOfMonth.toString(), "$word, ${d.spoken()}", d == day) { calendar = false; onPick(d) }
            }
        }
        if (calendar) MonthGrid(day, today, { onPick(it); calendar = false }, Modifier.padding(horizontal = edge).padding(top = Space.s))
    }
}

@Composable
private fun DayCell(word: String, number: String, spoken: String, selected: Boolean, onClick: () -> Unit) {
    val c = Contrail.colors
    val reduce = LocalReduceMotion.current
    val fill by animateColorAsState(if (selected) c.ink else c.raised, Motion.snappy(reduce))
    val ink by animateColorAsState(if (selected) c.ground else c.ink, Motion.snappy(reduce))
    Column(
        Modifier.defaultMinSize(minWidth = 64.dp, minHeight = 64.dp).clip(Corner.inner).background(fill).selectable(selected, role = Role.RadioButton, onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = spoken }.padding(horizontal = 10.dp, vertical = 9.dp),
        Arrangement.spacedBy(2.dp, Alignment.CenterVertically), Alignment.CenterHorizontally,
    ) {
        Text(word, Modifier.clearAndSetSemantics { }, style = MaterialTheme.typography.labelMedium, color = ink.copy(alpha = 0.75f), maxLines = 1)
        Text(number, Modifier.clearAndSetSemantics { }, style = Contrail.type.figure, color = ink, maxLines = 1)
    }
}

@Composable
@Suppress("DEPRECATION")
private fun MonthGrid(day: LocalDate, today: LocalDate, onPick: (LocalDate) -> Unit, modifier: Modifier) {
    val c = Contrail.colors
    var shown by rememberSaveable { mutableStateOf(YearMonth.from(day).toString()) }
    val month = YearMonth.parse(shown)
    val first = WeekFields.of(Locale.getDefault()).firstDayOfWeek
    ContrailCard(modifier, padding = PaddingValues(Space.s)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconTap(Icons.Rounded.KeyboardArrowLeft, tr("Previous month"), { shown = month.minusMonths(1).toString() })
            Text(
                month.format(DateTimeFormatter.ofPattern("LLLL yyyy")), Modifier.weight(1f).semantics { heading() },
                style = MaterialTheme.typography.titleMedium, color = c.ink, textAlign = TextAlign.Center,
            )
            IconTap(Glyph.Forward, tr("Next month"), { shown = month.plusMonths(1).toString() })
        }
        Column {
            Row(Modifier.clearAndSetSemantics { }) {
                for (i in 0L..6L) Text(first.plus(i).getDisplayName(NameStyle.NARROW, Locale.getDefault()), Modifier.weight(1f).padding(vertical = Space.xs), style = MaterialTheme.typography.labelMedium, color = c.muted, textAlign = TextAlign.Center)
            }
            val lead = (month.atDay(1).dayOfWeek.value - first.value + 7) % 7
            for (week in 0..(lead + month.lengthOfMonth() - 1) / 7) Row {
                for (i in 0..6) {
                    val n = week * 7 + i - lead + 1
                    if (n !in 1..month.lengthOfMonth()) { Box(Modifier.weight(1f)); continue }
                    val d = month.atDay(n)
                    Box(
                        Modifier.weight(1f).heightIn(min = 46.dp).clip(CircleShape).selectable(d == day, role = Role.RadioButton) { onPick(d) }
                            .semantics(mergeDescendants = true) { contentDescription = "${d.weekday()}, ${d.spoken()}" },
                        Alignment.Center,
                    ) {
                        Box(
                            Modifier.defaultMinSize(38.dp, 38.dp).clip(CircleShape).background(if (d == day) c.ink else Color.Transparent)
                                .then(if (d == today) Modifier.border(1.5.dp, c.muted, CircleShape) else Modifier),
                            Alignment.Center,
                        ) { Text(n.toString(), Modifier.clearAndSetSemantics { }, style = Contrail.type.small, color = if (d == day) c.ground else c.ink) }
                    }
                }
            }
        }
    }
}

/** "930" or "1430" as typed, with AM and PM beside it where people say those. Null while it isn't a time. */
data class TypedTime(val digits: String = "", val pm: Boolean = false) {
    fun time(use24: Boolean): LocalTime? {
        if (digits.isEmpty()) return null
        val hour = (if (digits.length <= 2) digits else digits.dropLast(2)).toInt()
        val minute = if (digits.length <= 2) 0 else digits.takeLast(2).toInt()
        if (minute > 59) return null
        return if (use24) { if (hour > 23) null else LocalTime.of(hour, minute) }
        else if (hour !in 1..12) null else LocalTime.of(hour % 12 + if (pm) 12 else 0, minute)
    }
}

private object ClockMask : VisualTransformation {
    override fun filter(text: AnnotatedString): TransformedText {
        if (text.length < 3) return TransformedText(text, OffsetMapping.Identity)
        val split = text.length - 2
        return TransformedText(
            AnnotatedString(text.text.substring(0, split) + ":" + text.text.substring(split)),
            object : OffsetMapping {
                override fun originalToTransformed(offset: Int) = if (offset <= split) offset else offset + 1
                override fun transformedToOriginal(offset: Int) = if (offset <= split) offset else offset - 1
            },
        )
    }
}

@Composable
fun TimeField(label: String, value: TypedTime, onChange: (TypedTime) -> Unit, modifier: Modifier = Modifier, use24: Boolean = Fmt.clock24 ?: Fmt.uses24Hour()) {
    val wrong = value.digits.length >= 3 && value.time(use24) == null
    Field(
        label, value.digits, { typed -> onChange(value.copy(digits = typed.filter(Char::isDigit).take(4))) }, modifier,
        hint = if (use24) "14:30" else "2:30", problem = if (wrong) tr("Not a time") else null, style = Contrail.type.figure,
        options = KeyboardOptions(keyboardType = KeyboardType.Number), visual = ClockMask,
        trailing = if (use24) null else { { Meridiem(value.pm) { onChange(value.copy(pm = it)) } } },
    )
}

@Composable
private fun Meridiem(pm: Boolean, onChange: (Boolean) -> Unit) {
    val c = Contrail.colors
    Row(Modifier.selectableGroup()) {
        for (option in listOf(false, true)) Box(
            Modifier.defaultMinSize(minWidth = 40.dp, minHeight = Space.touch).clip(Corner.tile).selectable(pm == option, role = Role.RadioButton) { onChange(option) }, Alignment.Center,
        ) {
            Text(
                if (option) tr("PM") else tr("AM"), Modifier.clip(Corner.tile).background(if (pm == option) c.ink else Color.Transparent).padding(horizontal = 7.dp, vertical = 5.dp),
                style = MaterialTheme.typography.labelMedium, color = if (pm == option) c.ground else c.muted, maxLines = 1,
            )
        }
    }
}
