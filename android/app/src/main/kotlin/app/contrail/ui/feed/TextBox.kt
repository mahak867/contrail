package app.contrail.ui.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedRules
import app.contrail.core.i18n.tr
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space

/**
 * A box to type in. With a [limit] it counts the characters the way the server does, and says how many are left only
 * once that matters. [label] is what TalkBack calls it, and shows above the box with [showLabel].
 */
@Composable
fun TextBox(
    value: String, onChange: (String) -> Unit, label: String, modifier: Modifier = Modifier, hint: String = label, showLabel: Boolean = false,
    problem: String? = null, limit: Int? = null, lines: IntRange = 1..1, style: TextStyle = MaterialTheme.typography.bodyLarge,
    keyboard: KeyboardOptions = KeyboardOptions.Default, actions: KeyboardActions = KeyboardActions.Default,
) {
    val c = Contrail.colors
    val touches = remember { MutableInteractionSource() }
    val focused by touches.collectIsFocusedAsState()
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (showLabel) Text(label, Modifier.clearAndSetSemantics { }, style = MaterialTheme.typography.bodyMedium, color = c.muted)
        BasicTextField(
            value, onChange,
            Modifier.fillMaxWidth().semantics {
                contentDescription = label
                if (problem != null) error(problem)
            },
            textStyle = style.copy(color = c.ink), singleLine = lines.last == 1, minLines = lines.first, maxLines = lines.last,
            keyboardOptions = keyboard, keyboardActions = actions, interactionSource = touches, cursorBrush = SolidColor(c.route),
        ) { inner ->
            Box(
                Modifier.fillMaxWidth().heightIn(min = 52.dp).clip(Corner.inner).background(if (c.isDark) c.raised else c.card)
                    .border(if (focused || problem != null) 1.5.dp else 1.dp, if (problem != null) c.bad else if (focused) c.muted else c.line, Corner.inner).padding(horizontal = Space.l, vertical = 14.dp),
                contentAlignment = if (lines.last == 1) Alignment.CenterStart else Alignment.TopStart,
            ) {
                if (value.isEmpty()) Text(hint, Modifier.clearAndSetSemantics { }, style = style, color = c.muted)
                inner()
            }
        }
        val left = limit?.let { it - FeedRules.length(FeedRules.tidy(value)) }
        val counts = left != null && left <= countFrom(limit)
        if (problem != null || counts) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
            Text(problem.orEmpty(), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = c.bad)
            if (counts && left != null) CharactersLeft(left)
        }
    }
}

/** "12" while there is room, "-3" in red when it is too long. */
@Composable
fun CharactersLeft(left: Int, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Text(
        left.toString(), modifier.clearAndSetSemantics { contentDescription = if (left >= 0) tr("%@ characters left", left) else tr("%@ characters too many", -left) },
        style = MaterialTheme.typography.labelMedium, color = if (left < 0) c.bad else c.muted,
    )
}

/** The count shows for the last fifth, or the last 60 of a long text. */
fun countFrom(limit: Int): Int = (limit / 5).coerceAtMost(60)
