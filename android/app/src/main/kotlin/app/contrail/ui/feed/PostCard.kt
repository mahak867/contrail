package app.contrail.ui.feed

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.ChatBubbleOutline
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.PersonRemove
import androidx.compose.material.icons.rounded.HourglassEmpty
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contrail.core.feed.FeedPost
import app.contrail.core.feed.FeedText
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.PillButton
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.StatusPill
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import java.time.Instant

/** What the list knows about a post that the post itself doesn't say. */
class PostContext(val now: Instant, val sample: Boolean, val photoCap: Dp, val followingIds: Set<String>, val myId: String?)

/** One post in a list. The photo leads; everything else is quiet. */
@Composable
fun PostCard(post: FeedPost, context: PostContext, actions: FeedActions, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Column(modifier.fillMaxWidth().clip(Corner.card).background(c.card).border(1.dp, c.line.copy(alpha = if (c.isDark) 0.55f else 0.9f), Corner.card)) {
        PostBody(post, context, actions, onOpen = { actions.openPost(post.id) })
    }
}

/** A post's own content, for the card and for the top of its screen. [onOpen] null is the post's own screen: the whole caption, no "more". */
@Composable
fun PostBody(post: FeedPost, context: PostContext, actions: FeedActions, onOpen: (() -> Unit)?, onComment: () -> Unit = onOpen ?: {}, onDeleted: () -> Unit = {}) {
    val c = Contrail.colors
    val big = largeText
    PostHeader(post, context, actions, onDeleted)
    val photo = post.photo
    val flight = post.flight
    if (photo != null) PostPhoto(
        photo, listOfNotNull(tr("Photo from %@", post.author.displayName), flight?.let(FeedText::spokenFlight)).joinToString(", "),
        context.photoCap, onOpen, onLike = { actions.like(post) },
    ) {
        if (flight != null && !big) FlightChip(flight, Modifier.align(Alignment.BottomStart).padding(Space.m))
    }
    Column(Modifier.padding(start = Space.l, end = Space.l, top = if (photo != null) Space.m else 0.dp)) {
        if (photo == null && post.caption.isNotEmpty()) Caption(post.caption, lead = true, whole = onOpen == null, onOpen)
        if (flight != null && (photo == null || big)) FlightLine(flight, Modifier.padding(top = if (photo == null) Space.m else 0.dp, bottom = Space.xs))
        if (photo != null && post.caption.isNotEmpty()) Caption(post.caption, lead = false, whole = onOpen == null, onOpen)
        flight?.let(::flightMeta)?.let { Text(it, Modifier.padding(top = 6.dp), style = MaterialTheme.typography.bodySmall, color = c.muted) }
        if (post.isHeld) Held(Modifier.padding(top = Space.m))
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        LikeButton(post.likedByMe, post.likes, { actions.toggleLike(post) })
        CountButton(
            Icons.Rounded.ChatBubbleOutline, post.comments,
            if (post.comments > 0) "${tr("Comments")}, ${FeedText.spokenComments(post.comments)}" else tr("Add a comment"), onComment,
        )
    }
}

@Composable
private fun PostHeader(post: FeedPost, context: PostContext, actions: FeedActions, onDeleted: () -> Unit) {
    val c = Contrail.colors
    val author = post.author
    val mine = post.mine || author.id == context.myId
    // Only offered, never "Following" on every post: that belongs on the profile and in the menu.
    var followedHere by remember(author.id) { mutableStateOf(false) }
    val following = author.id in context.followingIds
    Row(Modifier.fillMaxWidth().padding(start = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier.weight(1f).clip(Corner.tile).clickable(onClickLabel = tr("Open the profile"), role = Role.Button) { actions.openProfile(author.id) }
                .heightIn(min = 60.dp).padding(horizontal = 10.dp, vertical = Space.s),
            horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
        ) {
            Avatar(author, 40.dp)
            Column(Modifier.weight(1f)) {
                Text(author.displayName, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val time = FeedText.time(post.created, context.now)
                val spoken = FeedText.spokenTime(post.created, context.now)
                Text(
                    if (context.sample) "$time · ${tr("Sample")}" else time, Modifier.semantics { contentDescription = if (context.sample) "$spoken, ${tr("Sample data")}" else spoken },
                    style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = 1,
                )
            }
        }
        if (!mine && (!following || followedHere) && !largeText) {
            if (following) PillButton(tr("Following"), { actions.follow(author.id, false) }, icon = Icons.Rounded.Check, quiet = true, description = tr("Unfollow %@", author.displayName))
            else PillButton(tr("Follow"), { followedHere = true; actions.follow(author.id, true) }, tint = c.ink, quiet = false, description = tr("Follow %@", author.displayName))
        }
        OverflowMenu(tr("More about %@'s post", author.displayName), postMenu(post, mine, following, actions, onDeleted))
    }
}

private fun postMenu(post: FeedPost, mine: Boolean, following: Boolean, actions: FeedActions, onDeleted: () -> Unit): List<MenuItem> =
    if (mine) listOf(MenuItem(tr("Delete post"), Icons.Rounded.Delete, danger = true) { actions.askDeletePost(post, onDeleted) })
    else listOf(
        if (following) MenuItem(tr("Unfollow %@", post.author.displayName), Icons.Rounded.PersonRemove) { actions.follow(post.author.id, false) }
        else MenuItem(tr("Follow %@", post.author.displayName), Icons.Rounded.Person) { actions.follow(post.author.id, true) },
        MenuItem(tr("Report post"), Icons.Rounded.Flag) { actions.askReport("post", post.id) },
        MenuItem(tr("Block %@", post.author.displayName), Icons.Rounded.Block, danger = true) { actions.askBlock(post.author, onDeleted) },
    )

/** At most four lines in the feed, with "more" when there is more. Words without a photo are the post, so they are larger. */
@Composable
private fun Caption(text: String, lead: Boolean, whole: Boolean, onOpen: (() -> Unit)?) {
    val c = Contrail.colors
    val style = MaterialTheme.typography.bodyLarge.copy(letterSpacing = 0.1.sp, fontSize = if (lead) 16.sp else 15.sp, lineHeight = if (lead) 24.sp else 21.sp)
    var open by rememberSaveable(text) { mutableStateOf(false) }
    var cut by remember(text) { mutableStateOf(false) }
    val lines = if (whole || open) Int.MAX_VALUE else if (lead) 8 else 4
    Column(Modifier.animateContentSize(Motion.snappy(LocalReduceMotion.current))) {
        Text(
            text, if (onOpen != null) Modifier.clickable(remember { MutableInteractionSource() }, indication = null, onClick = onOpen) else Modifier,
            style = style, color = c.ink, maxLines = lines, overflow = TextOverflow.Ellipsis, onTextLayout = { if (it.hasVisualOverflow) cut = true },
        )
        if (cut && !open && !whole) Text(
            tr("more"), Modifier.clip(Corner.tile).clickable(role = Role.Button) { open = true }.heightIn(min = 32.dp).padding(top = Space.xs, end = Space.l, bottom = Space.xs)
                .semantics { contentDescription = tr("Show the whole caption") },
            style = MaterialTheme.typography.labelLarge, color = c.muted,
        )
    }
}

@Composable
private fun Held(modifier: Modifier) = Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
    StatusPill(tr("Held for review"), Contrail.colors.warn, Icons.Rounded.HourglassEmpty)
    Text(tr("Only you can see this post until it's checked."), style = MaterialTheme.typography.bodySmall, color = Contrail.colors.muted)
}

/** Posts on their way, in the shape they will have, so nothing jumps when they come. */
@Composable
fun PostSkeleton(photoCap: Dp, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Column(modifier.fillMaxWidth().clip(Corner.card).background(c.card).border(1.dp, c.line.copy(alpha = 0.55f), Corner.card)) {
        Row(Modifier.padding(horizontal = Space.l, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
            Skeleton(Modifier.size(40.dp), Corner.pill)
            Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
                Skeleton(Modifier.size(120.dp, 13.dp))
                Skeleton(Modifier.size(52.dp, 10.dp))
            }
        }
        Box(Modifier.fillMaxWidth().height(minOf(photoCap, 290.dp)).background(c.raised))
        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(9.dp)) {
            Skeleton(Modifier.fillMaxWidth(0.86f).height(13.dp))
            Skeleton(Modifier.fillMaxWidth(0.5f).height(13.dp))
            Spacer(Modifier.height(Space.xs))
            Row(horizontalArrangement = Arrangement.spacedBy(Space.l)) {
                Skeleton(Modifier.size(46.dp, 18.dp))
                Skeleton(Modifier.width(46.dp).height(18.dp))
            }
        }
    }
}
