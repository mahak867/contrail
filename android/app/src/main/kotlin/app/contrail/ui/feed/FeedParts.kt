@file:OptIn(ExperimentalFoundationApi::class)

package app.contrail.ui.feed

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Flight
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contrail.core.feed.FeedAuthor
import app.contrail.core.feed.FeedFlightTag
import app.contrail.core.feed.FeedImage
import app.contrail.core.feed.FeedPhoto
import app.contrail.core.feed.FeedText
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.LocalPhotos
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

// What a post, a comment and a person look like, wherever they show.

/** Side by side no longer fits: pairs stack and chips leave the photo. */
val largeText: Boolean @Composable get() = LocalDensity.current.fontScale >= 1.4f

// People

/** The photo, or the first letter on a colour that stays the same for that account. Silent: the name is always beside it. */
@Composable
fun Avatar(id: String, name: String, image: FeedImage?, size: Dp, modifier: Modifier = Modifier) {
    val (top, bottom) = AVATAR_COLOURS[Math.floorMod(id.hashCode(), AVATAR_COLOURS.size)]
    Box(
        modifier.size(size).clip(CircleShape).background(Brush.verticalGradient(listOf(top, bottom))).clearAndSetSemantics { },
        contentAlignment = Alignment.Center,
    ) {
        val letter = name.trim().takeIf { it.isNotEmpty() }?.let { String(Character.toChars(it.codePointAt(0))).uppercase() } ?: "?"
        val letterSize = (size.value * 0.44f).sp / LocalDensity.current.fontScale
        Text(letter, style = Contrail.type.small.copy(fontSize = letterSize, lineHeight = letterSize * 1.2f), color = Color.White, maxLines = 1)
        if (image != null) LocalPhotos.current.Photo(image.small, null, ContentScale.Crop, Modifier.fillMaxSize())
    }
}

@Composable
fun Avatar(author: FeedAuthor, size: Dp, modifier: Modifier = Modifier) = Avatar(author.id, author.displayName, author.avatar, size, modifier)

/** All dark enough for a white letter. None is the app's magenta, which means you. */
private val AVATAR_COLOURS = listOf(
    0xFF5B7CFA to 0xFF3A55C9, 0xFF1FA3B8 to 0xFF0E7386, 0xFFE0823D to 0xFFB05518, 0xFF8A63D8 to 0xFF6240AC,
    0xFF2E9E6B to 0xFF1B7049, 0xFFD6604F to 0xFFA83C2E, 0xFF5E7A94 to 0xFF3F586F, 0xFFB08A1E to 0xFF856410,
).map { (a, b) -> Color(a) to Color(b) }

// Flights

/** "VL 12  LHR ✈ DEL": the flight a post is about, said once per post. */
@Composable
private fun FlightWords(tag: FeedFlightTag, number: Color, route: Color) {
    val style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.Bold)
    Text(tag.number, style = style, color = number, maxLines = 1)
    Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(tag.from, style = style, color = route, maxLines = 1)
        Icon(Icons.Rounded.Flight, null, Modifier.size(14.dp).rotate(90f), tint = route.copy(alpha = 0.75f))
        Text(tag.to, style = style, color = route, maxLines = 1)
    }
}

/** On a photo: dark glass in both themes, so it reads over any picture. */
@Composable
fun FlightChip(tag: FeedFlightTag, modifier: Modifier = Modifier) {
    Row(
        modifier.clip(Corner.pill).background(Color(0xD10B1320)).border(1.dp, Color(0x2EFFFFFF), Corner.pill)
            .padding(horizontal = 13.dp, vertical = 7.dp).clearAndSetSemantics { contentDescription = FeedText.spokenFlight(tag) },
        horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically,
    ) { FlightWords(tag, Color(0xFF6FDBFF), Color.White) }
}

/** In a post with words only, or below the photo at large text. */
@Composable
fun FlightLine(tag: FeedFlightTag, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Row(
        modifier.clip(Corner.pill).background(c.raised).padding(horizontal = 13.dp, vertical = 7.dp)
            .clearAndSetSemantics { contentDescription = FeedText.spokenFlight(tag) },
        horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically,
    ) { FlightWords(tag, c.sky, c.ink) }
}

/** The same words without a chip around them, for a list of flights. */
@Composable
fun FlightTitle(tag: FeedFlightTag, modifier: Modifier = Modifier) =
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) { FlightWords(tag, Contrail.colors.sky, Contrail.colors.ink) }

/** "Airbus A350-900 · Dec 24, 2026": what the chip leaves out. */
fun flightMeta(tag: FeedFlightTag): String? =
    listOfNotNull(tag.aircraft, tag.date.takeIf { it.isNotEmpty() }?.let { FeedText.flightDay(it) }).joinToString(" · ").ifEmpty { null }

// Photos

fun photoTint(photo: FeedPhoto): Color? =
    photo.tint?.removePrefix("#")?.takeIf { it.length == 6 }?.toLongOrNull(16)?.let { Color(0xFF000000 or it) }

/** Full width at the photo's own shape, but never taller than [cap]: the like row stays on screen. */
private fun Modifier.photoFrame(aspect: Float, cap: Dp) = layout { measurable, constraints ->
    val width = constraints.maxWidth
    val height = (width / aspect).roundToInt().coerceAtMost(cap.roundToPx())
    val placed = measurable.measure(Constraints.fixed(width, height))
    layout(width, height) { placed.place(0, 0) }
}

/** The post's photo. A tap opens the post, two taps like it (and never take a like back). */
@Composable
fun PostPhoto(photo: FeedPhoto, description: String, cap: Dp, onOpen: (() -> Unit)?, onLike: (() -> Unit)?, modifier: Modifier = Modifier, overlay: @Composable BoxScope.() -> Unit = {}) {
    var burst by remember { mutableStateOf(0) }
    Box(
        modifier.photoFrame(photo.displayAspect, cap).clipToBounds().background(photoTint(photo) ?: Contrail.colors.raised).combinedClickable(
            interactionSource = remember { MutableInteractionSource() }, indication = null,
            onClickLabel = if (onOpen != null) tr("Open the post") else null, onClick = { onOpen?.invoke() },
            onDoubleClick = onLike?.let { like -> { burst++; like() } },
        ),
    ) {
        LocalPhotos.current.Photo(photo.feedURL, description, ContentScale.Crop, Modifier.fillMaxSize())
        overlay()
        HeartBurst(burst, Modifier.align(Alignment.Center))
    }
}

/** The heart that answers a double tap, where the finger's attention is. */
@Composable
private fun HeartBurst(count: Int, modifier: Modifier) {
    val reduce = LocalReduceMotion.current
    val scale = remember { Animatable(0f) }
    val alpha = remember { Animatable(0f) }
    LaunchedEffect(count) {
        if (count == 0) return@LaunchedEffect
        scale.snapTo(if (reduce) 1f else 0.4f)
        alpha.snapTo(1f)
        scale.animateTo(1f, Motion.bouncy(reduce))
        alpha.animateTo(0f, tween(220, delayMillis = 180))
    }
    if (alpha.value > 0f) Icon(
        Icons.Rounded.Favorite, null,
        modifier.size(96.dp).graphicsLayer { scaleX = scale.value; scaleY = scale.value; this.alpha = alpha.value; shadowElevation = 0f },
        tint = Color.White,
    )
}

// Counts

/** A count that rolls the way it changed. */
@Composable
fun RollingCount(n: Int, style: TextStyle, color: Color, modifier: Modifier = Modifier) {
    val reduce = LocalReduceMotion.current
    AnimatedContent(
        n, modifier.clipToBounds(),
        transitionSpec = {
            val up = targetState > initialState
            if (reduce) fadeIn(tween(120)) togetherWith fadeOut(tween(120))
            else (slideInVertically(Motion.snappy(false)) { if (up) it else -it } + fadeIn()) togetherWith (slideOutVertically(Motion.snappy(false)) { if (up) -it else it } + fadeOut())
        },
        label = "count",
    ) { Text(FeedText.count(it), style = style.copy(fontFeatureSettings = "tnum"), color = color, maxLines = 1) }
}

@Composable
fun LikeButton(liked: Boolean, likes: Int, onLike: () -> Unit, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val reduce = LocalReduceMotion.current
    val device = LocalDevice.current
    val scale = remember { Animatable(1f) }
    val scope = rememberCoroutineScope()
    var shown by remember { mutableStateOf(liked) }
    LaunchedEffect(liked) {
        if (liked && !shown && !reduce) scope.launch {
            scale.snapTo(0.6f)
            scale.animateTo(1f, Motion.bouncy(false))
        }
        shown = liked
    }
    Row(
        modifier.clip(Corner.pill).toggleable(liked, role = Role.Button) { device.tap(); onLike() }.heightIn(min = Space.touch).padding(horizontal = 10.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = if (likes > 0) "${tr("Like")}, ${FeedText.spokenLikes(likes)}" else tr("Like")
                stateDescription = if (liked) tr("Liked") else tr("Not liked")
            },
        horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            if (liked) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, null,
            Modifier.size(24.dp).graphicsLayer { scaleX = scale.value; scaleY = scale.value }, tint = if (liked) c.route else c.ink,
        )
        if (likes > 0) RollingCount(likes, MaterialTheme.typography.labelLarge, c.ink, Modifier.clearAndSetSemantics { })
    }
}

/** An icon with a count beside it, as wide as it needs to be. */
@Composable
fun CountButton(icon: androidx.compose.ui.graphics.vector.ImageVector, count: Int, description: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Row(
        modifier.clip(Corner.pill).clickable(role = Role.Button, onClick = onClick).heightIn(min = Space.touch).padding(horizontal = 10.dp)
            .clearAndSetSemantics { contentDescription = description },
        horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(23.dp), tint = c.ink)
        if (count > 0) RollingCount(count, MaterialTheme.typography.labelLarge, c.ink)
    }
}

/** A quiet row across a list's end. */
@Composable
fun CentredLine(modifier: Modifier = Modifier, content: @Composable () -> Unit) =
    Box(modifier.fillMaxWidth().heightIn(min = 64.dp).padding(Space.m), contentAlignment = Alignment.Center) { content() }
