@file:OptIn(ExperimentalFoundationApi::class)

package app.contrail.ui.feed

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.HourglassEmpty
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contrail.core.feed.CommentsState
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedComment
import app.contrail.core.feed.FeedLimits
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedProblem
import app.contrail.core.feed.FeedRules
import app.contrail.core.feed.FeedText
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import kotlinx.coroutines.launch
import java.time.Instant

/** One post with everything said under it, and a place to add to that. */
@Composable
fun PostScreen(id: String, feed: FeedModel, nav: Navigator, modifier: Modifier = Modifier) {
    val thread by remember(feed, id) { feed.comments(id) }.collectAsState()
    val state by feed.state.collectAsState()
    val now by rememberNow(60_000)
    FeedFrame(feed, nav, modifier, bottom = 72.dp) { actions ->
        val post = thread.post
        val problem = thread.comments.problem
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val context = PostContext(now, state.availability == FeedAvailability.Sample, photoCap(maxHeight), state.followingIds, state.account?.id)
            Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
                ScreenBar(tr("Post"), { nav.back() }, Modifier.widthIn(max = Space.reading))
                if (post == null && problem != null) {
                    val gone = problem.kind == FeedProblem.Kind.NotFound
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                        if (gone) EmptyState(Icons.Rounded.PhotoCamera, tr("This post is gone"), tr("Its author deleted it, or it was taken down."), action = tr("Back to the feed"), onAction = { nav.back() })
                        else FeedTrouble(problem, state.online, { feed.loadMoreComments(id) })
                    }
                    return@Column
                }
                val list = rememberLazyListState()
                val focus = remember { FocusRequester() }
                val scope = rememberCoroutineScope()
                LoadMoreAtEnd(list, thread.comments.items.size, thread.comments.hasMore && problem == null) { feed.loadMoreComments(id) }
                LazyColumn(Modifier.weight(1f).widthIn(max = Space.reading).fillMaxWidth(), list, contentPadding = PaddingValues(bottom = Space.l)) {
                    item("post", "post") {
                        if (post == null) PostSkeleton(context.photoCap)
                        else Column { PostBody(post, context, actions, onOpen = null, onComment = { focus.requestFocus() }, onDeleted = { nav.back() }) }
                    }
                    item("line", "line") { Box(Modifier.fillMaxWidth().height(1.dp).background(Contrail.colors.line.copy(alpha = 0.7f))) }
                    comments(id, thread, now, state.online, actions)
                }
                CommentBar(thread, state.account?.let { it.id to it.displayName }, focus) { text, sent ->
                    actions.join.run(JoinFor.Comment) {
                        scope.launch {
                            if (feed.addComment(id, text) == null) {
                                sent()
                                list.animateScrollToItem(list.layoutInfo.totalItemsCount - 1)
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun LazyListScope.comments(postId: String, thread: CommentsState, now: Instant, online: Boolean, actions: FeedActions) {
    val list = thread.comments
    val retry = { actions.feed.loadMoreComments(postId) }
    item("heading", "heading") {
        Text(
            tr("Comments"), Modifier.padding(start = Space.l, end = Space.l, top = Space.l, bottom = Space.xs).semantics { heading() },
            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = Contrail.colors.muted,
        )
    }
    items(list.items, { it.id }, { "comment" }) { CommentRow(it, postId, now, actions) }
    when {
        list.items.isNotEmpty() -> if (list.loadingMore || list.problem != null) item("end") { ListEnd(list.loadingMore, list.problem, list.hasMore, tr("Couldn't load more comments."), retry) }
        list.problem != null -> item("problem") { ListEnd(false, list.problem, false, if (online) tr("Couldn't load the comments.") else tr("You're offline."), retry) }
        list.loaded -> item("none") {
            Column(Modifier.fillMaxWidth().padding(horizontal = Space.l, vertical = Space.s)) {
                Text(tr("No comments yet"), style = MaterialTheme.typography.bodyLarge, color = Contrail.colors.ink)
                Text(tr("Say something nice."), style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.muted)
            }
        }
        else -> items(3, { "waiting-$it" }) {
            Row(Modifier.padding(horizontal = Space.l, vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                Skeleton(Modifier.size(34.dp), Corner.pill)
                Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                    Skeleton(Modifier.size(96.dp, 12.dp))
                    Skeleton(Modifier.size(210.dp, 12.dp))
                }
            }
        }
    }
}

/** Holding a comment opens the same menu its dots do. */
@Composable
private fun CommentRow(comment: FeedComment, postId: String, now: Instant, actions: FeedActions) {
    val c = Contrail.colors
    var menu by remember(comment.id) { mutableStateOf(false) }
    val author = comment.author
    val items = buildList {
        if (comment.canDelete || comment.mine) add(MenuItem(tr("Delete comment"), Icons.Rounded.Delete, danger = true) { actions.askDeleteComment(postId, comment.id) })
        if (!comment.mine) {
            add(MenuItem(tr("Report comment"), Icons.Rounded.Flag) { actions.askReport("comment", comment.id) })
            add(MenuItem(tr("Block %@", author.displayName), Icons.Rounded.Block, danger = true) { actions.askBlock(author) })
        }
    }
    Row(
        Modifier.fillMaxWidth().combinedClickable(onLongClickLabel = tr("More"), onLongClick = { menu = true }, onClick = {}).padding(start = Space.l, end = Space.xs, top = 6.dp, bottom = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(Space.m),
    ) {
        Avatar(author, 34.dp, Modifier.padding(top = 2.dp).clip(CircleShape).clickable(role = Role.Button) { actions.openProfile(author.id) })
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    author.displayName, Modifier.weight(1f, fill = false).clickable(role = Role.Button) { actions.openProfile(author.id) },
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                val spoken = FeedText.spokenTime(comment.created, now)
                Text(FeedText.time(comment.created, now), Modifier.semantics { contentDescription = spoken }, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = 1)
            }
            Text(comment.text, style = MaterialTheme.typography.bodyLarge.copy(fontSize = 15.sp, lineHeight = 21.sp, letterSpacing = 0.1.sp), color = c.ink)
            if (comment.status == "held") Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Rounded.HourglassEmpty, null, Modifier.size(14.dp), tint = c.warn)
                Text(tr("Held for review"), style = MaterialTheme.typography.bodySmall, color = c.warn)
            }
        }
        OverflowMenu(tr("More about %@'s comment", author.displayName), items, open = menu, onOpen = { menu = it })
    }
}

/** Stays over the keyboard. The words stay in it until the server has them. */
@Composable
private fun CommentBar(thread: CommentsState, me: Pair<String, String>?, focus: FocusRequester, onSend: (String, sent: () -> Unit) -> Unit) {
    val c = Contrail.colors
    val device = LocalDevice.current
    var text by rememberSaveable { mutableStateOf("") }
    val left = FeedLimits.MAX_COMMENT - FeedRules.length(FeedRules.tidy(text))
    val ready = FeedRules.cleanComment(text) != null && !thread.sending
    Column(Modifier.fillMaxWidth().background(c.sheet).imePadding().navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.line.copy(alpha = 0.7f)))
        val problem = thread.sendProblem?.takeIf { it.kind != FeedProblem.Kind.SignedOut && text.isNotEmpty() }
        if (problem != null) Row(
            Modifier.widthIn(max = Space.reading).fillMaxWidth().padding(start = Space.l, end = Space.l, top = 10.dp).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
            horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Rounded.ErrorOutline, null, Modifier.size(18.dp), tint = c.bad)
            Text(tr("Couldn't send. %@", problem.message), style = MaterialTheme.typography.bodySmall, color = c.ink)
        }
        Row(
            Modifier.widthIn(max = Space.reading).fillMaxWidth().padding(start = Space.l, end = Space.s, top = Space.s, bottom = Space.s),
            horizontalArrangement = Arrangement.spacedBy(Space.xs), verticalAlignment = Alignment.Bottom,
        ) {
            if (me != null && !largeText) Avatar(me.first, me.second, null, 34.dp, Modifier.padding(end = 0.dp, bottom = 7.dp))
            BasicTextField(
                text, { text = it }, Modifier.weight(1f).padding(start = if (me != null) Space.s else 0.dp).focusRequester(focus).semantics { contentDescription = tr("Add a comment") },
                textStyle = MaterialTheme.typography.bodyLarge.copy(color = c.ink), maxLines = 5, cursorBrush = SolidColor(c.route),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            ) { inner ->
                Row(
                    Modifier.heightIn(min = 48.dp).clip(RoundedCornerShape(24.dp)).background(c.raised).padding(horizontal = Space.l, vertical = Space.m),
                    horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.Bottom,
                ) {
                    Box(Modifier.weight(1f)) {
                        if (text.isEmpty()) Text(tr("Add a comment"), Modifier.clearAndSetSemantics { }, style = MaterialTheme.typography.bodyLarge, color = c.muted, maxLines = 1)
                        inner()
                    }
                    if (left <= countFrom(FeedLimits.MAX_COMMENT)) CharactersLeft(left)
                }
            }
            SendButton(ready, thread.sending) {
                device.tap()
                onSend(text) { text = ""; device.tap(Device.Tap.Success) }
            }
        }
    }
}

@Composable
private fun SendButton(ready: Boolean, sending: Boolean, onClick: () -> Unit) {
    val c = Contrail.colors
    val fill by animateColorAsState(if (ready || sending) c.routeFill else c.raised, Motion.snappy(LocalReduceMotion.current))
    Box(
        Modifier.size(Space.touch).clip(CircleShape).clickable(enabled = ready, role = Role.Button, onClick = onClick).semantics { contentDescription = if (sending) tr("Sending…") else tr("Send") },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(40.dp).background(fill, CircleShape), contentAlignment = Alignment.Center) {
            if (sending) CircularProgressIndicator(Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
            else Icon(Icons.Rounded.ArrowUpward, null, Modifier.size(22.dp), tint = if (ready) Color.White else c.muted)
        }
    }
}
