package app.contrail.ui.kit

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contrail.core.i18n.tr
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space

// The pieces every screen is built from. A screen that needs a new one adds it here, so the app stays one app.

/** The one main action on a screen: magenta, full width unless told otherwise. */
@Composable
fun PrimaryButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, icon: ImageVector? = null, enabled: Boolean = true, busy: Boolean = false) {
    val c = Contrail.colors
    val fill by animateColorAsState(if (enabled) c.routeFill else c.raised, Motion.snappy(LocalReduceMotion.current))
    ButtonShape(text, onClick, modifier, icon, enabled && !busy, busy, fill, if (enabled) Color.White else c.muted)
}

/** A second choice beside or under the main one. */
@Composable
fun SoftButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, icon: ImageVector? = null, enabled: Boolean = true, busy: Boolean = false, tint: Color = Contrail.colors.ink) {
    val c = Contrail.colors
    ButtonShape(text, onClick, modifier, icon, enabled && !busy, busy, c.raised, if (enabled) tint else c.muted)
}

@Composable
private fun ButtonShape(text: String, onClick: () -> Unit, modifier: Modifier, icon: ImageVector?, enabled: Boolean, busy: Boolean, fill: Color, ink: Color) {
    Row(
        modifier.defaultMinSize(minHeight = 52.dp).clip(Corner.pill).background(fill)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = Space.xl, vertical = Space.m),
        horizontalArrangement = Arrangement.spacedBy(Space.s, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (busy) CircularProgressIndicator(Modifier.size(18.dp), color = ink, strokeWidth = 2.dp)
        else if (icon != null) Icon(icon, null, Modifier.size(20.dp), tint = ink)
        Text(text, style = MaterialTheme.typography.labelLarge, color = ink, textAlign = TextAlign.Center)
    }
}

/** A small pill button inside a row, such as Follow. */
@Composable
fun PillButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, icon: ImageVector? = null, tint: Color = Contrail.colors.route, quiet: Boolean = false, description: String? = null) {
    val c = Contrail.colors
    Box(
        modifier.heightIn(min = Space.touch).clip(Corner.pill).clickable(role = Role.Button, onClick = onClick)
            .then(if (description != null) Modifier.clearAndSetSemantics { contentDescription = description } else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier.clip(Corner.pill).background(if (quiet) c.raised else tint.copy(alpha = 0.14f)).padding(horizontal = 14.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) Icon(icon, null, Modifier.size(15.dp), tint = if (quiet) c.muted else tint)
            Text(text, style = MaterialTheme.typography.labelLarge, color = if (quiet) c.muted else tint, maxLines = 1)
        }
    }
}

/** An icon that can be tapped. [description] is what TalkBack says, so it is required. */
@Composable
fun IconTap(icon: ImageVector, description: String, onClick: () -> Unit, modifier: Modifier = Modifier, tint: Color = Contrail.colors.ink, enabled: Boolean = true, onMap: Boolean = false) {
    val c = Contrail.colors
    IconButton(onClick, modifier.size(Space.touch), enabled = enabled) {
        Box(
            if (onMap) Modifier.size(42.dp).clip(CircleShape).background(Color(0xCC0F1826)).border(1.dp, Color(0x33FFFFFF), CircleShape) else Modifier,
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, description, Modifier.size(24.dp), tint = if (!enabled) c.muted.copy(alpha = 0.5f) else if (onMap) Color.White else tint)
        }
    }
}

@Composable
fun ContrailCard(modifier: Modifier = Modifier, onClick: (() -> Unit)? = null, shape: Shape = Corner.card, padding: PaddingValues = PaddingValues(Space.l), content: @Composable ColumnScope.() -> Unit) {
    val c = Contrail.colors
    Column(
        modifier.fillMaxWidth().clip(shape).background(c.card).border(1.dp, c.line.copy(alpha = if (c.isDark) 0.7f else 1f), shape)
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier).padding(padding),
        verticalArrangement = Arrangement.spacedBy(Space.m),
        content = content,
    )
}

/** A card's or a group's name. TalkBack can jump between them. */
@Composable
fun SectionTitle(text: String, modifier: Modifier = Modifier, icon: ImageVector? = null, trailing: @Composable RowScope.() -> Unit = {}) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
        if (icon != null) Icon(icon, null, Modifier.size(18.dp), tint = Contrail.colors.muted)
        Text(text, Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = Contrail.colors.muted)
        trailing()
    }
}

/** The word a status is said in, always with its symbol, so colour is never the only sign. */
@Composable
fun StatusPill(text: String, tint: Color, icon: ImageVector?, modifier: Modifier = Modifier, spoken: String = text) {
    val shown by animateColorAsState(tint, Motion.snappy(LocalReduceMotion.current))
    Row(
        modifier.clip(Corner.pill).background(shown.copy(alpha = 0.15f)).padding(horizontal = 10.dp, vertical = 5.dp).clearAndSetSemantics { contentDescription = spoken },
        horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) Icon(icon, null, Modifier.size(14.dp), tint = shown)
        Text(text, style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold), color = shown, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Marks everything made up. Never leave it off sample data. */
@Composable
fun SampleBadge(modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Text(
        tr("SAMPLE"), modifier.border(1.dp, c.warn, Corner.pill).padding(horizontal = 7.dp, vertical = 2.dp).semantics { contentDescription = tr("Sample data") },
        style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Bold, letterSpacing = 0.8.sp), color = c.warn, maxLines = 1,
    )
}

/** An airline as its two-letter code on a colour of its own: logos are the airlines' trademarks. */
@Composable
fun AirlineTile(code: String, modifier: Modifier = Modifier, size: Dp = 40.dp) {
    val hue = ((code.fold(7) { h, ch -> h * 31 + ch.code } % 360) + 360) % 360
    val top = Color.hsl(hue.toFloat(), 0.46f, 0.5f)
    val bottom = Color.hsl(((hue + 18) % 360).toFloat(), 0.5f, 0.34f)
    Box(
        modifier.size(size).clip(Corner.tile).background(Brush.verticalGradient(listOf(top, bottom))).clearAndSetSemantics { },
        contentAlignment = Alignment.Center,
    ) {
        Text(code.take(2), style = Contrail.type.small.copy(fontSize = (size.value * 0.38f).sp / androidx.compose.ui.platform.LocalDensity.current.fontScale), color = Color.White, maxLines = 1)
    }
}

/** The gate, as on the airport's own signs. */
@Composable
fun GateTile(gate: String, terminal: String?, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Row(
        modifier.clip(Corner.inner).background(c.gateTile).then(if (c.isDark) Modifier.border(1.dp, c.sky.copy(alpha = 0.55f), Corner.inner) else Modifier)
            .padding(horizontal = 14.dp, vertical = Space.s)
            .clearAndSetSemantics { contentDescription = if (terminal != null) tr("Terminal %@, gate %@", terminal, gate) else tr("Gate %@", gate) },
        horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.Bottom,
    ) {
        if (terminal != null) Labelled(tr("Terminal"), terminal, small = true)
        Labelled(tr("Gate"), gate, small = false)
    }
}

@Composable
private fun Labelled(label: String, value: String, small: Boolean) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(label, style = MaterialTheme.typography.labelSmall, color = Contrail.colors.gateInk.copy(alpha = 0.72f), maxLines = 1)
        Text(value, style = Contrail.type.time.copy(fontSize = if (small) 20.sp else 26.sp), color = Contrail.colors.gateInk, maxLines = 1)
    }
}

/** A name over its value. TalkBack reads both as one. */
@Composable
fun KeyValue(key: String, value: String, modifier: Modifier = Modifier, spoken: String = value, tint: Color = Contrail.colors.ink) {
    Column(modifier.clearAndSetSemantics { contentDescription = "$key, $spoken" }, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(key, style = MaterialTheme.typography.bodySmall, color = Contrail.colors.muted)
        Text(value, style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = tint)
    }
}

/** A choice in a row of filters. */
@Composable
fun ChoiceChip(text: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier, icon: ImageVector? = null, count: String? = null) {
    val c = Contrail.colors
    val reduce = LocalReduceMotion.current
    val fill by animateColorAsState(if (selected) c.ink else c.raised, Motion.snappy(reduce))
    val ink by animateColorAsState(if (selected) c.ground else c.ink, Motion.snappy(reduce))
    Box(modifier.heightIn(min = Space.touch).clip(Corner.pill).selectable(selected, role = Role.Tab, onClick = onClick), contentAlignment = Alignment.Center) {
        Row(
            Modifier.clip(Corner.pill).background(fill).padding(horizontal = 14.dp, vertical = Space.s),
            horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) Icon(icon, null, Modifier.size(16.dp), tint = ink)
            Text(text, style = MaterialTheme.typography.labelLarge, color = ink, maxLines = 1)
            if (count != null) Text(count, style = MaterialTheme.typography.labelMedium, color = ink.copy(alpha = 0.7f), maxLines = 1)
        }
    }
}

/** Nothing here yet, or it couldn't be loaded: what that means and the one thing to do about it. */
@Composable
fun EmptyState(icon: ImageVector, title: String, text: String, modifier: Modifier = Modifier, action: String? = null, onAction: () -> Unit = {}, second: String? = null, onSecond: () -> Unit = {}) {
    val c = Contrail.colors
    Column(
        modifier.fillMaxWidth().padding(horizontal = Space.xl, vertical = Space.xl), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Space.s),
    ) {
        Box(Modifier.size(72.dp).clip(CircleShape).background(c.raised), contentAlignment = Alignment.Center) {
            Icon(icon, null, Modifier.size(32.dp), tint = c.sky)
        }
        Spacer(Modifier.height(Space.xs))
        Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, color = c.ink, textAlign = TextAlign.Center)
        Text(text, Modifier.widthIn(max = 420.dp), style = MaterialTheme.typography.bodyMedium, color = c.muted, textAlign = TextAlign.Center)
        if (action != null) {
            Spacer(Modifier.height(Space.s))
            PrimaryButton(action, onAction, Modifier.widthIn(min = 220.dp))
        }
        if (second != null) SoftButton(second, onSecond, Modifier.widthIn(min = 220.dp))
    }
}

/** Something went wrong, but what was here stays. */
@Composable
fun Notice(text: String, modifier: Modifier = Modifier, offline: Boolean = false, tint: Color = Contrail.colors.warn, action: String? = null, onAction: () -> Unit = {}) {
    Row(
        modifier.fillMaxWidth().clip(Corner.inner).background(tint.copy(alpha = 0.12f)).padding(start = 14.dp, end = Space.xs).heightIn(min = Space.touch),
        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(if (offline) Icons.Rounded.CloudOff else Icons.Rounded.ErrorOutline, null, Modifier.size(20.dp), tint = tint)
        Text(text, Modifier.weight(1f).padding(vertical = 10.dp), style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.ink)
        if (action != null) PillButton(action, onAction, tint = tint)
    }
}

/** A placeholder in the shape of what is coming, with a light passing over it. Still when animations are off. */
@Composable
fun Skeleton(modifier: Modifier = Modifier, shape: Shape = Corner.inner) {
    val c = Contrail.colors
    if (LocalReduceMotion.current) { Box(modifier.clip(shape).background(c.raised)); return }
    val sweep by rememberInfiniteTransition().animateFloat(-1f, 2f, infiniteRepeatable(tween(1400, easing = LinearEasing), RepeatMode.Restart))
    Box(
        modifier.clip(shape).background(c.raised).drawBehind {
            drawRect(Brush.linearGradient(listOf(Color.Transparent, c.line, Color.Transparent), Offset(sweep * size.width, 0f), Offset((sweep + 0.6f) * size.width, size.height * 0.4f)))
        },
    )
}

/** The bar on top of a pushed screen. */
@Composable
fun ScreenBar(title: String, onBack: () -> Unit, modifier: Modifier = Modifier, backIcon: ImageVector = Glyph.Back, backLabel: String = tr("Back"), actions: @Composable RowScope.() -> Unit = {}) {
    Row(modifier.fillMaxWidth().heightIn(min = 60.dp).padding(horizontal = Space.xs), verticalAlignment = Alignment.CenterVertically) {
        IconTap(backIcon, backLabel, onBack)
        Text(title, Modifier.weight(1f).padding(horizontal = Space.xs).semantics { heading() }, style = MaterialTheme.typography.titleLarge, color = Contrail.colors.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
        actions()
    }
}

/** The large title a tab opens with. */
@Composable
fun TabTitle(title: String, modifier: Modifier = Modifier, actions: @Composable RowScope.() -> Unit = {}) {
    Row(modifier.fillMaxWidth().padding(start = Space.edge, end = Space.xs).heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, style = Contrail.type.title, color = Contrail.colors.ink)
        actions()
    }
}

/** Rows that belong together, on one card, with hairlines between them. */
@Composable
fun RowGroup(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    ContrailCard(modifier, padding = PaddingValues(vertical = Space.xs)) { Column(content = content) }
}

@Composable
fun LinkRow(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, icon: ImageVector? = null, detail: String? = null, value: String? = null, tint: Color = Contrail.colors.ink, arrow: Boolean = true) {
    val c = Contrail.colors
    Row(
        modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).heightIn(min = 60.dp).padding(horizontal = Space.l, vertical = Space.s),
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) Icon(icon, null, Modifier.size(22.dp), tint = if (tint == c.ink) c.sky else tint)
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = tint)
            if (detail != null) Text(detail, style = MaterialTheme.typography.bodySmall, color = c.muted)
        }
        if (value != null) Text(value, style = MaterialTheme.typography.bodyMedium, color = c.muted)
        if (arrow) Icon(Glyph.Forward, null, Modifier.size(20.dp), tint = c.muted)
    }
}

@Composable
fun SwitchRow(title: String, on: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier, detail: String? = null, enabled: Boolean = true) {
    val c = Contrail.colors
    Row(
        modifier.fillMaxWidth().toggleable(on, enabled = enabled, role = Role.Switch, onValueChange = onChange).heightIn(min = 60.dp).padding(horizontal = Space.l, vertical = Space.s),
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = if (enabled) c.ink else c.muted)
            if (detail != null) Text(detail, style = MaterialTheme.typography.bodySmall, color = c.muted)
        }
        Switch(on, null, enabled = enabled, colors = SwitchDefaults.colors(checkedTrackColor = c.routeFill, checkedThumbColor = Color.White, uncheckedTrackColor = c.raised, uncheckedThumbColor = c.muted, uncheckedBorderColor = c.line))
    }
}

/** The bar that says a sheet can be dragged. */
@Composable
fun Grabber(modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().padding(vertical = 10.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(36.dp, 4.dp).clip(Corner.pill).background(Contrail.colors.muted.copy(alpha = 0.5f)))
    }
}

@Composable
fun WithInk(color: Color, content: @Composable () -> Unit) = CompositionLocalProvider(LocalContentColor provides color, content = content)
