package app.contrail.ui.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CloudUpload
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.PendingPost
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.LocalPhotos
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space

/** A post that is still only on this phone. The dashed edge says it isn't in the feed yet. */
@Composable
fun PendingRow(post: PendingPost, online: Boolean, feed: FeedModel, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    var asking by remember { mutableStateOf(false) }
    val failed = post.state == PendingPost.State.Failed
    val edge = if (failed) c.bad.copy(alpha = 0.7f) else c.muted.copy(alpha = 0.5f)
    Row(
        modifier.fillMaxWidth().clip(Corner.card).background(c.card).drawBehind {
            val w = 1.5.dp.toPx()
            drawRoundRect(edge, style = Stroke(w * 2, pathEffect = PathEffect.dashPathEffect(floatArrayOf(6.dp.toPx(), 5.dp.toPx()))), cornerRadius = CornerRadius(20.dp.toPx()))
        }.padding(start = Space.m, top = Space.m, bottom = Space.m, end = Space.xs),
        horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(56.dp).clip(Corner.tile).background(post.photo?.let(::photoTint) ?: c.raised), contentAlignment = Alignment.Center) {
            val photo = post.photo
            if (photo != null) LocalPhotos.current.Photo(photo.feedURL, null, ContentScale.Crop, Modifier.fillMaxSize())
            else Icon(Icons.Rounded.CloudUpload, null, Modifier.size(22.dp), tint = c.muted)
        }
        Column(Modifier.weight(1f).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }, verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                when (post.state) {
                    PendingPost.State.Sending -> CircularProgressIndicator(Modifier.size(14.dp), color = c.sky, strokeWidth = 2.dp)
                    PendingPost.State.Waiting -> Icon(Icons.Rounded.Schedule, null, Modifier.size(16.dp), tint = c.muted)
                    PendingPost.State.Failed -> Icon(Icons.Rounded.ErrorOutline, null, Modifier.size(16.dp), tint = c.bad)
                }
                Text(
                    when (post.state) {
                        PendingPost.State.Sending -> tr("Posting…")
                        PendingPost.State.Waiting -> if (online) tr("Waiting to post") else tr("Waiting to post · offline")
                        PendingPost.State.Failed -> tr("Couldn't post")
                    },
                    style = MaterialTheme.typography.titleSmall, color = c.ink,
                )
            }
            val detail = if (failed) post.problem else post.caption.ifEmpty { post.flight?.let { "${it.number} · ${it.from}\u2013${it.to}" } }
            if (!detail.isNullOrEmpty()) Text(detail, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = if (failed) 4 else 1, overflow = TextOverflow.Ellipsis)
        }
        if (failed) IconTap(Icons.Rounded.Refresh, tr("Try again"), { feed.retryPending(post.id) })
        if (post.state != PendingPost.State.Sending) IconTap(Icons.Rounded.Delete, tr("Delete waiting post"), { asking = true }, tint = c.muted)
    }
    if (asking) ConfirmDialog(tr("Delete this post?"), tr("It hasn't been posted. The photo stays in your phone's photos."), tr("Delete"), { asking = false }) {
        asking = false
        feed.discardPending(post.id)
    }
}
