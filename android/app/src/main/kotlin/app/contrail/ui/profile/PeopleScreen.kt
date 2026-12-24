package app.contrail.ui.profile

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Group
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedProblem
import app.contrail.core.feed.PeopleKind
import app.contrail.core.i18n.tr
import app.contrail.ui.feed.FeedFrame
import app.contrail.ui.feed.FeedTrouble
import app.contrail.ui.feed.ListEnd
import app.contrail.ui.feed.LoadMoreAtEnd
import app.contrail.ui.feed.PersonRow
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.nav.Navigator
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space

/** Who follows someone, or who they follow. */
@Composable
fun PeopleScreen(id: String, followers: Boolean, feed: FeedModel, nav: Navigator, modifier: Modifier = Modifier) {
    val kind = if (followers) PeopleKind.Followers else PeopleKind.Following
    val state by feed.state.collectAsState()
    val people by remember(feed, id, kind) { feed.people(id, kind) }.collectAsState()
    val list = rememberLazyListState()
    val more = { feed.loadMorePeople(id, kind) }
    FeedFrame(feed, nav, modifier) { actions ->
        Column(Modifier.fillMaxSize().navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
            ScreenBar(if (followers) tr("Followers") else tr("Following"), { nav.back() }, Modifier.widthIn(max = Space.reading))
            val problem = people.problem
            when {
                people.items.isNotEmpty() -> {
                    LoadMoreAtEnd(list, people.items.size, people.hasMore && problem == null, more)
                    LazyColumn(Modifier.weight(1f).widthIn(max = Space.reading).fillMaxWidth(), list, contentPadding = PaddingValues(start = Space.edge, end = Space.edge, bottom = Space.xl)) {
                        items(people.items, { it.id }) { PersonRow(it, actions) }
                        if (people.loadingMore || problem != null) item("end") { ListEnd(people.loadingMore, problem, people.hasMore, tr("Couldn't load more people."), more) }
                    }
                }
                problem != null -> Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    if (problem.kind == FeedProblem.Kind.Refused) EmptyState(Icons.Rounded.Lock, tr("Private"), problem.message) else FeedTrouble(problem, state.online, more)
                }
                people.loaded -> Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    EmptyState(
                        Icons.Rounded.Group, if (followers) tr("No followers yet.") else tr("Not following anyone yet."),
                        if (followers) tr("People who follow this account show here.") else tr("People this account follows show here."),
                    )
                }
                else -> Column(Modifier.widthIn(max = Space.reading).fillMaxWidth().padding(horizontal = Space.edge)) {
                    repeat(7) {
                        Row(Modifier.padding(vertical = 11.dp), horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
                            Skeleton(Modifier.size(46.dp), Corner.pill)
                            Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                                Skeleton(Modifier.size(130.dp, 14.dp))
                                Skeleton(Modifier.size(190.dp, 12.dp))
                            }
                        }
                    }
                }
            }
        }
    }
}
