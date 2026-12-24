package app.contrail.ui.kit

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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space

/** One line or a few to type in, with its name above it and what is wrong with it below. */
@Composable
fun Field(
    label: String,
    value: String,
    onChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    hint: String = "",
    problem: String? = null,
    showLabel: Boolean = true,
    singleLine: Boolean = true,
    style: TextStyle = MaterialTheme.typography.bodyLarge,
    options: KeyboardOptions = KeyboardOptions.Default,
    actions: KeyboardActions = KeyboardActions.Default,
    visual: VisualTransformation = VisualTransformation.None,
    trailing: (@Composable () -> Unit)? = null,
) {
    val c = Contrail.colors
    val touches = remember { MutableInteractionSource() }
    val focused by touches.collectIsFocusedAsState()
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (showLabel) Text(label, style = MaterialTheme.typography.bodySmall, color = c.muted)
        BasicTextField(
            value, onChange,
            Modifier.fillMaxWidth().semantics {
                contentDescription = label
                if (problem != null) error(problem)
            },
            textStyle = style.copy(color = c.ink), singleLine = singleLine, minLines = if (singleLine) 1 else 3, keyboardOptions = options, keyboardActions = actions,
            visualTransformation = visual, interactionSource = touches, cursorBrush = SolidColor(c.route),
        ) { inner ->
            Row(
                Modifier.fillMaxWidth().heightIn(min = 52.dp).clip(Corner.inner).background(c.raised)
                    .border(1.5.dp, if (problem != null) c.bad else if (focused) c.route else c.raised, Corner.inner)
                    .padding(start = Space.l, end = if (trailing == null) Space.l else Space.xs),
                verticalAlignment = if (singleLine) Alignment.CenterVertically else Alignment.Top,
            ) {
                Box(Modifier.weight(1f).padding(vertical = Space.m)) {
                    if (value.isEmpty() && hint.isNotEmpty()) Text(hint, style = style, color = c.muted.copy(alpha = 0.7f), maxLines = 1)
                    inner()
                }
                trailing?.invoke()
            }
        }
        if (problem != null) Text(problem, style = MaterialTheme.typography.bodySmall, color = c.bad)
    }
}
