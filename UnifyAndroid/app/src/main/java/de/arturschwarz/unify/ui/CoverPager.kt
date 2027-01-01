package de.arturschwarz.unify.ui

import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.playback.Player
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * The large player's picture, which a swipe to the left or right takes to the next song or the one before.
 * The picture follows the finger, with the neighbouring song's cover beside it. Each swipe plays one song;
 * where there is none, the picture gives a little and springs back. [cover] is the size of a cover and
 * [pitch] how far apart two are: the screen's width, so that the others are out of sight. A [video] takes
 * the current cover's place.
 */
@Composable
fun CoverPager(cover: Dp, pitch: Dp, video: (@Composable () -> Unit)?) {
    val scope = rememberCoroutineScope()
    val view = LocalView.current
    val swipe = remember { Animatable(0f) }
    // While the picture slides to its place, another swipe waits.
    var settling by remember { mutableStateOf(false) }
    val width = with(LocalDensity.current) { pitch.toPx() }
    val quick = with(LocalDensity.current) { 400.dp.toPx() }

    fun letGo(velocity: Float) {
        if (settling) return
        val step = coverStep(swipe.value, velocity, width, quick)
        if (step == 0 || (if (step > 0) Player.upcoming else Player.preceding) == null) {
            scope.launch { swipe.animateTo(0f, spring(stiffness = Spring.StiffnessMediumLow)) }
            return
        }
        settling = true
        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        scope.launch {
            try {
                swipe.animateTo(-step * width, tween(200))
                // The new song's cover is in the middle already: it stays there as the current one.
                if (step > 0) Player.next() else Player.playPreceding()
                swipe.snapTo(0f)
            } finally {
                settling = false
            }
        }
    }

    Box(Modifier.fillMaxSize().pointerInput(width) {
        val tracker = VelocityTracker()
        detectHorizontalDragGestures(
            onDragStart = { tracker.resetTracking() },
            onDragEnd = { letGo(tracker.calculateVelocity().x) },
            onDragCancel = { letGo(0f) },
        ) { change, amount ->
            change.consume()
            tracker.addPosition(change.uptimeMillis, change.position)
            if (!settling) scope.launch {
                val to = swipe.value + amount
                val free = (if (to < 0) Player.upcoming else Player.preceding) != null
                swipe.snapTo(swipe.value + if (free) amount else amount * 0.25f)
            }
        }
    }, contentAlignment = Alignment.Center) {
        val index = Player.index
        val shown = buildList {
            Player.preceding?.let { add(Triple(-1, index!! - 1, it)) }
            add(Triple(0, index ?: 0, Player.current))
            // With Repeat All the song after the last one is the first, which may be the one before too.
            Player.upcoming?.let { add(Triple(1, if (index!! + 1 < Player.queue.size) index + 1 else Player.queue.size, it)) }
        }
        for ((side, place, music) in shown) key(place) {
            Box(Modifier.offset { IntOffset((side * width + swipe.value).roundToInt(), 0) }) {
                if (side == 0 && video != null) video() else Cover(music, cover)
            }
        }
    }
}

@Composable
private fun Cover(music: Music?, size: Dp) {
    Box(Modifier.shadow(20.dp, RoundedCornerShape(12.dp))) { Artwork(music?.imageURL, size, radius = 12.dp) }
}

/**
 * What a swipe let go of means: 1 for the next song, -1 for the one before, 0 for neither. It counts from a
 * quarter of the way, or when it is [quick] and not on its way back.
 */
internal fun coverStep(distance: Float, velocity: Float, width: Float, quick: Float): Int = when {
    abs(velocity) > quick -> if (velocity * distance <= 0) 0 else if (distance < 0) 1 else -1
    abs(distance) > width / 4 -> if (distance < 0) 1 else -1
    else -> 0
}
