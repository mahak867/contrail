package app.contrail.ui.profile

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridItemSpanScope
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Flight
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.HourglassEmpty
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.PersonOff
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedGridPost
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedProblem
import app.contrail.core.feed.FeedProfile
import app.contrail.core.feed.FeedProfileStats
import app.contrail.core.feed.FeedText
import app.contrail.core.feed.ProfileState
import app.contrail.core.i18n.tr
import app.contrail.core.plan.PlanModel
import app.contrail.ui.feed.Avatar
import app.contrail.ui.feed.FeedActions
import app.contrail.ui.feed.FeedFrame
import app.contrail.ui.feed.FeedJoin
import app.contrail.ui.feed.FeedTrouble
import app.contrail.ui.feed.ListEnd
import app.contrail.ui.feed.MenuItem
import app.contrail.ui.feed.OverflowMenu
import app.contrail.ui.feed.largeText
import app.contrail.ui.feed.photoTint
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.LocalPhotos
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.SampleBadge
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space

private val WIDE = 600.dp

/**
 * Someone on the feed, or you ("me"). [plan] is here for the Premium mark beside a name, which shows once the
 * server's profiles say who has it; until then nobody gets one.
 */
@Suppress("UNUSED_PARAMETER")
@Composable
fun ProfileScreen(id: String, feed: FeedModel, plan: PlanModel, nav: Navigator, modifier: Modifier = Modifier) {
    val state by feed.state.collectAsState()
    val shown by remember(feed, id) { feed.profile(id) }.collectAsState()
    val me = id == "me" || id == state.account?.id
    FeedFrame(feed, nav, modifier) { actions ->
        Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
            val profile = shown.profile
            ProfileBar(profile, me, state.availability == FeedAvailability.Sample, actions)
            val joining = id == "me" && state.account == null && state.availability != FeedAvailability.Checking
            when {
                joining -> FeedJoin(feed, tr("Then your posts, followers and routes show here."), onClose = null, onJoined = { feed.refreshProfile("me") })
                profile != null -> ProfileGrid(profile, shown, me, state.online, actions, id)
                shown.problem != null -> Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { NoProfile(shown.problem, state.online, nav) { feed.refreshProfile(id) } }
                else -> ProfileSkeleton()
            }
        }
    }
}

@Composable
private fun ProfileBar(profile: FeedProfile?, me: Boolean, sample: Boolean, actions: FeedActions) {
    val nav = actions.nav
    // Their name is right below, large; the bar says it only for a screen reader's sake of a title on your own.
    ScreenBar(if (me) tr("Your profile") else tr("Profile"), { nav.back() }, Modifier.widthIn(max = Space.reading)) {
        if (sample) SampleBadge(Modifier.padding(end = Space.xs))
        if (me) IconTap(Icons.Rounded.Settings, tr("Feed account"), { nav.open(Screen.FeedAccount) })
        else if (profile != null) OverflowMenu(
            tr("More about %@", profile.displayName),
            listOf(
                MenuItem(tr("Report %@", profile.displayName), Icons.Rounded.Flag) { actions.askReport("account", profile.id) },
                if (profile.viewer.blockedByMe) MenuItem(tr("Unblock %@", profile.displayName), Icons.Rounded.Block) { actions.unblock(profile.id) }
                else MenuItem(tr("Block %@", profile.displayName), Icons.Rounded.Block, danger = true) { actions.askBlock(profile.author) },
            ),
            tint = Contrail.colors.ink,
        )
    }
}

@Composable
private fun NoProfile(problem: FeedProblem?, online: Boolean, nav: Navigator, onRetry: () -> Unit) {
    if (problem == null) return
    if (problem.kind == FeedProblem.Kind.NotFound) EmptyState(
        Icons.Rounded.PersonOff, tr("Not available"), tr("This account was deleted, or it isn't open to you."), action = tr("Go back"), onAction = { nav.back() },
    ) else FeedTrouble(problem, online, onRetry)
}

@Composable
private fun ProfileGrid(profile: FeedProfile, state: ProfileState, me: Boolean, online: Boolean, actions: FeedActions, id: String) = BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
    val columns = if (maxWidth >= WIDE) 4 else 3
    val grid = rememberLazyGridState()
    val posts = state.posts
    val feed = actions.feed
    val blocked = profile.viewer.blockedByMe
    val nearEnd by remember(grid) { derivedStateOf { (grid.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0) >= grid.layoutInfo.totalItemsCount - 7 } }
    LaunchedEffect(nearEnd, posts.items.size, posts.hasMore) { if (nearEnd && posts.hasMore && posts.problem == null) feed.loadMoreProfilePosts(id) }
    val all: LazyGridItemSpanScope.() -> GridItemSpan = { GridItemSpan(maxLineSpan) }

    LazyVerticalGrid(
        GridCells.Fixed(columns), Modifier.widthIn(max = Space.reading).fillMaxSize().navigationBarsPadding(), grid, contentPadding = PaddingValues(horizontal = Space.edge),
        horizontalArrangement = Arrangement.spacedBy(3.dp), verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        if (state.problem != null) item("problem", all) {
            Notice(
                if (!online) tr("You're offline. This may be out of date.") else tr("Couldn't refresh. %@", state.problem?.message), Modifier.padding(bottom = Space.m),
                offline = !online, action = if (online) tr("Try again") else null, onAction = { feed.refreshProfile(id) },
            )
        }
        item("header", all) { Header(profile, me, actions) }
        if (blocked) {
            item("blocked", all) { Notice(tr("You blocked %@. You don't see each other's posts or comments.", profile.displayName), Modifier.padding(top = Space.l), action = tr("Unblock"), onAction = { actions.unblock(profile.id) }) }
            return@LazyVerticalGrid
        }
        travel(profile.stats)?.let { counts -> item("travel", all) { Travel(counts, Modifier.padding(top = Space.l)) } }
        if (profile.isPrivate) item("private", all) { Private(me, Modifier.padding(top = Space.l)) }
        item("posts", all) {
            Text(tr("Posts"), Modifier.padding(top = Space.xl, bottom = 5.dp).semantics { heading() }, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = Contrail.colors.muted)
        }
        items(posts.items, { it.id }) { Tile(it) { actions.openPost(it.id) } }
        when {
            posts.items.isNotEmpty() -> if (posts.loadingMore || posts.problem != null) item("end", all) { ListEnd(posts.loadingMore, posts.problem, posts.hasMore, tr("Couldn't load more posts."), { feed.loadMoreProfilePosts(id) }) }
            posts.problem != null -> item("posts-problem", all) { ListEnd(false, posts.problem, false, tr("Couldn't load the posts."), { feed.loadMoreProfilePosts(id) }) }
            posts.loaded && me -> item("none", all) {
                EmptyState(Icons.Rounded.PhotoCamera, tr("You haven't posted yet"), tr("Your posts show here. Start with a photo from one of your flights."), action = tr("New post"), onAction = { actions.nav.open(Screen.NewPost()) })
            }
            posts.loaded -> item("none", all) { Text(tr("No posts yet."), Modifier.padding(vertical = Space.m), style = MaterialTheme.typography.bodyLarge, color = Contrail.colors.muted) }
            else -> items(columns * 2) { Skeleton(Modifier.aspectRatio(1f), Corner.tile) }
        }
        item("room", all) { Spacer(Modifier.height(Space.xl)) }
    }
}

@Composable
private fun Header(profile: FeedProfile, me: Boolean, actions: FeedActions) {
    val c = Contrail.colors
    val nav = actions.nav
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Space.l)) {
        val face: @Composable () -> Unit = { RingedAvatar(profile, 88.dp) }
        val words: @Composable (Modifier) -> Unit = { m ->
            Column(m, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(profile.displayName, Modifier.semantics { heading() }, style = Contrail.type.time, color = c.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val home = profile.homeAirport
                if (!home.isNullOrEmpty()) Row(
                    Modifier.clearAndSetSemantics { contentDescription = tr("Home airport: %@", home) }, horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Rounded.Home, null, Modifier.size(17.dp), tint = c.sky)
                    Text(home, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Bold), color = c.sky)
                }
                if (profile.viewer.followsMe) Text(tr("Follows you"), style = MaterialTheme.typography.bodyMedium, color = c.muted)
            }
        }
        if (largeText) {
            face()
            words(Modifier)
        } else Row(horizontalArrangement = Arrangement.spacedBy(Space.l), verticalAlignment = Alignment.CenterVertically) {
            face()
            words(Modifier.weight(1f))
        }
        if (profile.bio.isNotEmpty()) Text(profile.bio, style = MaterialTheme.typography.bodyLarge, color = c.ink)
        val open = !profile.viewer.blockedByMe && (me || profile.viewer.canSeeDetails)
        Row(Modifier.fillMaxWidth()) {
            Count(profile.stats.posts, tr("Posts"), Modifier.weight(1f), null)
            Count(profile.stats.followers, tr("Followers"), Modifier.weight(1f), if (open) ({ nav.open(Screen.People(profile.id, followers = true)) }) else null)
            Count(profile.stats.following, tr("Following"), Modifier.weight(1f), if (open) ({ nav.open(Screen.People(profile.id, followers = false)) }) else null)
        }
        when {
            me -> SoftButton(tr("Edit profile"), { nav.open(Screen.EditProfile) }, Modifier.fillMaxWidth().border(1.dp, c.line, Corner.pill), Icons.Rounded.Edit)
            profile.viewer.blockedByMe -> Unit
            profile.viewer.following -> SoftButton(tr("Following"), { actions.follow(profile.id, false) }, Modifier.fillMaxWidth().border(1.dp, c.line, Corner.pill).semantics { contentDescription = tr("Unfollow %@", profile.displayName) }, Icons.Rounded.Check)
            else -> PrimaryButton(if (profile.viewer.followsMe) tr("Follow back") else tr("Follow"), { actions.follow(profile.id, true) }, Modifier.fillMaxWidth(), Icons.Rounded.Add)
        }
    }
}

/** The route's magenta running into live cyan: the one ornament on the screen. */
@Composable
private fun RingedAvatar(profile: FeedProfile, size: Dp) {
    val c = Contrail.colors
    Box(Modifier.size(size).background(Brush.linearGradient(listOf(c.route, c.sky)), CircleShape), contentAlignment = Alignment.Center) {
        Box(Modifier.size(size - 5.dp).background(c.ground, CircleShape), contentAlignment = Alignment.Center) { Avatar(profile.author, size - 11.dp) }
    }
}

@Composable
private fun Count(n: Int, label: String, modifier: Modifier, onClick: (() -> Unit)?) {
    val c = Contrail.colors
    Column(
        modifier.clip(Corner.tile).then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier).heightIn(min = Space.touch)
            .semantics(mergeDescendants = true) { contentDescription = "$n $label" }.padding(vertical = Space.xs),
    ) {
        Text(FeedText.count(n), Modifier.clearAndSetSemantics { }, style = Contrail.type.figure, color = c.ink, maxLines = 1)
        Text(label, Modifier.clearAndSetSemantics { }, style = MaterialTheme.typography.bodyMedium, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** The counts the server sent. A private profile sends none, and then there is no card. */
private fun travel(stats: FeedProfileStats): List<Pair<String, Int>>? = listOfNotNull(
    stats.flights?.let { tr("Flights") to it }, stats.airports?.let { tr("Airports") to it },
    stats.routes?.let { tr("Routes") to it }, stats.countries?.let { tr("Countries") to it },
).takeIf { counts -> counts.any { it.second > 0 } }

@Composable
private fun Travel(counts: List<Pair<String, Int>>, modifier: Modifier) {
    val c = Contrail.colors
    val rows = if (largeText) counts.chunked(2) else listOf(counts)
    Column(
        modifier.fillMaxWidth().clip(Corner.inner).background(c.card).border(1.dp, c.line.copy(alpha = if (c.isDark) 0.6f else 1f), Corner.inner).padding(horizontal = Space.xs, vertical = Space.m),
        verticalArrangement = Arrangement.spacedBy(Space.m),
    ) {
        rows.forEach { row ->
            Row {
                row.forEach { (label, n) ->
                    Column(Modifier.weight(1f).clearAndSetSemantics { contentDescription = "$n $label" }, horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(FeedText.count(n), style = Contrail.type.figure.copy(fontSize = Contrail.type.figure.fontSize * 0.9f), color = c.ink, maxLines = 1)
                        Text(label, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = 1)
                    }
                }
            }
        }
    }
}

@Composable
private fun Private(me: Boolean, modifier: Modifier) {
    val c = Contrail.colors
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Icon(Icons.Rounded.Lock, null, Modifier.padding(top = 2.dp).size(18.dp), tint = c.muted)
        Text(
            if (me) tr("Only people you follow see your followers, who you follow, your routes and your travel counts. Your posts stay in the public feed.")
            else tr("Their followers, routes and travel counts show only to people they follow. Their posts are public."),
            style = MaterialTheme.typography.bodyMedium, color = c.muted,
        )
    }
}

@Composable
private fun Tile(post: FeedGridPost, onClick: () -> Unit) {
    val c = Contrail.colors
    val spoken = listOfNotNull(if (post.photo != null) tr("Photo") else tr("Post"), post.flight?.let(FeedText::spokenFlight), FeedText.spokenLikes(post.likes), if (post.status == "held") tr("Held for review") else null)
    Box(
        Modifier.aspectRatio(1f).clip(Corner.tile).background(post.photo?.let(::photoTint) ?: c.raised).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = spoken.joinToString(", ") },
    ) {
        val photo = post.photo
        if (photo != null) LocalPhotos.current.Photo(photo.feedURL, null, ContentScale.Crop, Modifier.fillMaxSize()) else RouteTile(post)
        if (post.status == "held") Box(Modifier.align(Alignment.TopEnd).padding(6.dp).size(26.dp).background(Color(0xD10B1320), CircleShape), contentAlignment = Alignment.Center) {
            Icon(Icons.Rounded.HourglassEmpty, null, Modifier.size(15.dp), tint = Color(0xFFFFB547))
        }
        if (post.likes > 0) {
            // The only picture-side text in the grid, so it brings its own shade.
            if (photo != null) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(38.dp).background(Brush.verticalGradient(listOf(Color.Transparent, Color(0x99000000)))))
            Row(Modifier.align(Alignment.BottomStart).padding(horizontal = Space.s, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(Space.xs), verticalAlignment = Alignment.CenterVertically) {
                val ink = if (photo != null) Color.White else c.muted
                Icon(Icons.Rounded.Favorite, null, Modifier.size(13.dp), tint = ink)
                Text(FeedText.count(post.likes), style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Bold), color = ink, maxLines = 1)
            }
        }
    }
}

/** A post with words only, as the route it was about. */
@Composable
private fun RouteTile(post: FeedGridPost) {
    val c = Contrail.colors
    val flight = post.flight
    Column(Modifier.fillMaxSize().padding(Space.s), Arrangement.Center, Alignment.CenterHorizontally) {
        if (flight == null) Icon(Icons.Rounded.PhotoCamera, null, Modifier.size(24.dp), tint = c.muted)
        else {
            Text(flight.from, style = Contrail.type.small, color = c.ink, maxLines = 1)
            Icon(Icons.Rounded.Flight, null, Modifier.size(16.dp).rotate(180f), tint = c.sky)
            Text(flight.to, style = Contrail.type.small, color = c.ink, maxLines = 1)
        }
    }
}

@Composable
private fun ProfileSkeleton() = Column(
    Modifier.widthIn(max = Space.reading).fillMaxWidth().padding(horizontal = Space.edge).semantics { contentDescription = tr("Loading") }, verticalArrangement = Arrangement.spacedBy(Space.l),
) {
    Row(horizontalArrangement = Arrangement.spacedBy(Space.l), verticalAlignment = Alignment.CenterVertically) {
        Skeleton(Modifier.size(88.dp), CircleShape)
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Skeleton(Modifier.size(160.dp, 24.dp))
            Skeleton(Modifier.size(64.dp, 14.dp))
        }
    }
    Skeleton(Modifier.size(260.dp, 14.dp))
    Skeleton(Modifier.fillMaxWidth().height(44.dp))
    Skeleton(Modifier.fillMaxWidth().height(52.dp), Corner.pill)
    repeat(2) { Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) { repeat(3) { Skeleton(Modifier.weight(1f).aspectRatio(1f), Corner.tile) } } }
}
