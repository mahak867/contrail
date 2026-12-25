package app.contrail.ui.profile

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AlternateEmail
import androidx.compose.material.icons.rounded.ChatBubble
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.ActivityGroup
import app.contrail.core.feed.ActivityKind
import app.contrail.core.feed.ActivitySection
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedText
import app.contrail.core.i18n.tr
import app.contrail.ui.feed.Avatar
import app.contrail.ui.feed.FeedActions
import app.contrail.ui.feed.FeedFrame
import app.contrail.ui.feed.FeedTrouble
import app.contrail.ui.feed.FollowPill
import app.contrail.ui.feed.JoinFor
import app.contrail.ui.feed.ListEnd
import app.contrail.ui.feed.LoadMoreAtEnd
import app.contrail.ui.feed.largeText
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.LocalPhotos
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.SampleBadge
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space
import java.time.Instant

/** What others did: likes, comments, follows and mentions, the new ones first. */
@Composable
fun ActivityScreen(feed: FeedModel, nav: Navigator, modifier: Modifier = Modifier) {
    val state by feed.state.collectAsState()
    val activity by remember(feed, state.account?.id) { feed.activity() }.collectAsState()
    val now by rememberNow(60_000)
    val groups = activity.groups
    val list = rememberLazyListState()
    // Seen once they are on screen. The lines keep their mark until the list loads again.
    LaunchedEffect(groups.loaded, groups.items.firstOrNull()?.newestId) { if (groups.items.isNotEmpty() && !groups.stale) feed.markActivitySeen() }

    FeedFrame(feed, nav, modifier) { actions ->
        Column(Modifier.fillMaxSize().navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
            ScreenBar(tr("Activity"), { nav.back() }, Modifier.widthIn(max = Space.reading)) {
                if (state.availability == FeedAvailability.Sample) SampleBadge(Modifier.padding(end = Space.l))
            }
            val problem = groups.problem
            when {
                state.account == null && state.availability != FeedAvailability.Checking -> Middle {
                    EmptyState(
                        Icons.Rounded.Notifications, tr("Join the feed first"), tr("Pick a display name to see who likes and comments on your posts."),
                        action = tr("Pick a display name"), onAction = { actions.join.run(JoinFor.Other) { } },
                    )
                }
                groups.items.isNotEmpty() -> {
                    LoadMoreAtEnd(list, groups.items.size, groups.hasMore && problem == null, feed::loadMoreActivity)
                    val sections = remember(groups.items, now) { ActivitySection.split(groups.items, now) }
                    LazyColumn(Modifier.weight(1f).widthIn(max = Space.reading).fillMaxWidth(), list, contentPadding = PaddingValues(bottom = Space.xl)) {
                        if (groups.stale) item("stale") {
                            Notice(if (state.online) tr("Couldn't refresh. %@", problem?.message.orEmpty()) else tr("You're offline. This may be out of date."), Modifier.padding(horizontal = Space.edge), offline = !state.online)
                        }
                        sections.forEach { (section, lines) ->
                            item("section-${section.name}", "section") {
                                Text(
                                    section.title, Modifier.padding(start = Space.edge, end = Space.edge, top = if (section == sections.first().first) Space.s else Space.xl, bottom = Space.xs).semantics { heading() },
                                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = Contrail.colors.muted,
                                )
                            }
                            items(lines, { it.key }, { "line" }) { ActivityRow(it, now, actions) }
                        }
                        if (groups.loadingMore || (problem != null && !groups.stale)) item("end") { ListEnd(groups.loadingMore, problem, groups.hasMore, tr("Couldn't load more activity."), feed::loadMoreActivity) }
                    }
                }
                problem != null -> Middle { FeedTrouble(problem, state.online, feed::loadMoreActivity) }
                groups.loaded -> Middle { EmptyState(Icons.Rounded.Notifications, tr("No activity yet"), tr("When people like or comment on your posts, follow you or mention you, it shows here.")) }
                else -> Waiting()
            }
        }
    }
}

@Composable
private fun Middle(content: @Composable () -> Unit) = Box(Modifier.fillMaxSize().padding(bottom = 60.dp), contentAlignment = Alignment.Center) { content() }

@Composable
private fun Waiting() = Column(Modifier.widthIn(max = Space.reading).fillMaxWidth().padding(horizontal = Space.edge).semantics { contentDescription = tr("Loading activity") }) {
    repeat(6) {
        Row(Modifier.padding(vertical = Space.m), horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
            Skeleton(Modifier.size(46.dp), Corner.pill)
            Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Skeleton(Modifier.size(230.dp, 14.dp))
                Skeleton(Modifier.size(60.dp, 11.dp))
            }
        }
    }
}

/** Where a line leads: the post it is about, one person, or everyone who followed you. */
private fun open(group: ActivityGroup, actions: FeedActions) {
    val post = group.post
    val only = group.actors.singleOrNull()
    when {
        post != null -> actions.openPost(post.id)
        group.count == 1 && only != null -> actions.openProfile(only.id)
        else -> actions.nav.open(Screen.People("me", followers = true))
    }
}

@Composable
private fun ActivityRow(group: ActivityGroup, now: Instant, actions: FeedActions) {
    val c = Contrail.colors
    val follower = group.actors.singleOrNull()?.takeIf { group.kind == ActivityKind.Follow && group.count == 1 }
    Row(
        Modifier.fillMaxWidth().background(if (group.unread) c.route.copy(alpha = if (c.isDark) 0.07f else 0.05f) else Color.Transparent).padding(end = Space.edge),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.weight(1f).clickable(role = Role.Button) { open(group, actions) }.semantics(mergeDescendants = true) { contentDescription = FeedText.spoken(group, now) }
                .padding(start = Space.edge, end = if (follower != null) Space.m else 0.dp, top = 10.dp, bottom = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
        ) {
            if (!largeText) Actors(group)
            Column(Modifier.weight(1f).clearAndSetSemantics { }, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(headline(group), style = MaterialTheme.typography.bodyMedium.copy(fontSize = MaterialTheme.typography.bodyMedium.fontSize * 1.05f), color = c.ink, maxLines = 4, overflow = TextOverflow.Ellipsis)
                FeedText.quote(group)?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = c.muted, maxLines = 2, overflow = TextOverflow.Ellipsis) }
                Text(FeedText.time(group.created, now), style = MaterialTheme.typography.bodySmall, color = c.muted)
            }
            val picture = group.post?.thumbURL
            if (picture != null) Box(Modifier.size(48.dp).clip(Corner.tile).background(c.raised)) { LocalPhotos.current.Photo(picture, null, ContentScale.Crop, Modifier.fillMaxSize()) }
        }
        if (follower != null) FollowPill(follower.id, follower.displayName, follower.following, actions, follow = tr("Follow back"))
    }
}

/** The names in bold, so a glance down the list reads who. */
private fun headline(group: ActivityGroup): AnnotatedString = buildAnnotatedString {
    val text = FeedText.headline(group)
    append(text)
    val names = listOfNotNull(FeedText.leadName(group), group.actors.getOrNull(1)?.displayName?.takeIf { group.count == 2 })
    var from = 0
    for (name in names) {
        val at = text.indexOf(name, from)
        if (at < 0) continue
        addStyle(SpanStyle(fontWeight = FontWeight.Bold), at, at + name.length)
        from = at + name.length
    }
}

/** One face, or two overlapping, with what they did in the corner. */
@Composable
private fun Actors(group: ActivityGroup) {
    val c = Contrail.colors
    val (icon, tint) = when (group.kind) {
        ActivityKind.Like -> Icons.Rounded.Favorite to c.routeFill
        ActivityKind.Comment -> Icons.Rounded.ChatBubble to Color(0xFF0A7396)
        ActivityKind.Follow -> Icons.Rounded.Person to Color(0xFF1A7F4B)
        ActivityKind.Mention -> Icons.Rounded.AlternateEmail to Color(0xFF6240AC)
    }
    Box(Modifier.size(50.dp).clearAndSetSemantics { }) {
        val first = group.actors.firstOrNull()
        val second = group.actors.getOrNull(1)
        if (second != null) Avatar(second.id, second.displayName, second.avatar, 32.dp, Modifier.align(Alignment.TopEnd))
        if (first != null) Avatar(first.id, first.displayName, first.avatar, if (second != null) 36.dp else 46.dp, Modifier.align(if (second != null) Alignment.BottomStart else Alignment.Center).then(if (second != null) Modifier.border(2.dp, c.ground, CircleShape) else Modifier))
        Box(Modifier.align(Alignment.BottomEnd).offset(1.dp, 1.dp).size(21.dp).background(c.ground, CircleShape), contentAlignment = Alignment.Center) {
            Box(Modifier.size(18.dp).background(tint, CircleShape), contentAlignment = Alignment.Center) { Icon(icon, null, Modifier.size(11.dp), tint = Color.White) }
        }
        if (group.unread) Box(Modifier.align(Alignment.TopStart).size(9.dp).background(c.route, CircleShape))
    }
}
