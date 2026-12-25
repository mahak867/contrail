package app.contrail.ui.kit

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import app.contrail.core.feed.PreparedPhoto
import app.contrail.ui.theme.Contrail

/** Draws a photo that was just picked and has no address yet. The app decodes it; without that only a plain tile shows. */
fun interface PickedPhotos {
    @Composable
    fun Photo(photo: PreparedPhoto, description: String?, scale: ContentScale, modifier: Modifier)
}

val LocalPickedPhotos = staticCompositionLocalOf<PickedPhotos> {
    PickedPhotos { _, _, _, modifier -> Box(modifier.background(Contrail.colors.raised)) }
}

/**
 * Who hears about Back before the screen closes. The app's back handler asks [handle] first and only leaves the screen
 * when nobody took it, so an unfinished post isn't lost to one swipe.
 */
class BackGuards {
    private val guards = ArrayList<() -> Unit>()

    /** True when a screen took it. The one that came up last is asked. */
    fun handle(): Boolean {
        val last = guards.lastOrNull() ?: return false
        last()
        return true
    }

    fun add(guard: () -> Unit): () -> Unit {
        guards += guard
        return { guards -= guard }
    }
}

val LocalBackGuards = staticCompositionLocalOf { BackGuards() }

/** While [on], Back does [instead] and the screen stays. */
@Composable
fun GuardBack(on: Boolean, instead: () -> Unit) {
    val guards = LocalBackGuards.current
    val act by rememberUpdatedState(instead)
    DisposableEffect(guards, on) {
        val remove = if (on) guards.add { act() } else null
        onDispose { remove?.invoke() }
    }
}
