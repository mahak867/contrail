package app.contrail.ui.feed

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedPerson
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.PillButton
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space

/** One person in a list, with the one thing you'd want to do. */
@Composable
fun PersonRow(person: FeedPerson, actions: FeedActions, modifier: Modifier = Modifier, detail: String? = person.bio.ifEmpty { null }) {
    val c = Contrail.colors
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier.weight(1f).clip(Corner.tile).clickable(role = Role.Button) { actions.openProfile(person.id) }.heightIn(min = 68.dp).padding(vertical = Space.s),
            horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
        ) {
            Avatar(person.author, 46.dp)
            Column(Modifier.weight(1f)) {
                Text(person.displayName, style = MaterialTheme.typography.titleMedium, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (detail != null) Text(detail, style = MaterialTheme.typography.bodyMedium, color = c.muted, maxLines = if (largeText) 2 else 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (person.isMe) Text(tr("You"), Modifier.padding(horizontal = Space.m), style = MaterialTheme.typography.labelLarge, color = c.route)
        else FollowPill(person.id, person.displayName, person.followedByMe, actions)
    }
}

@Composable
fun FollowPill(id: String, name: String, following: Boolean, actions: FeedActions, modifier: Modifier = Modifier, follow: String = tr("Follow")) {
    if (following) PillButton(tr("Following"), { actions.follow(id, false) }, modifier, icon = Icons.Rounded.Check, quiet = true, description = tr("Unfollow %@", name))
    else PillButton(follow, { actions.follow(id, true) }, modifier, tint = Contrail.colors.ink, description = tr("Follow %@", name))
}
