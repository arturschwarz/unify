package de.arturschwarz.unify.ui

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.ActivityInfo
import android.media.MediaRouter2
import androidx.compose.foundation.layout.heightIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.transformWhile
import androidx.compose.runtime.snapshotFlow
import de.arturschwarz.unify.playback.SonosRoom
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.rememberScrollState
import android.media.AudioManager
import android.media.AudioDeviceInfo
import android.media.AudioDeviceCallback
import android.media.AudioAttributes
import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.ViewGroup
import androidx.activity.compose.BackHandler
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.ListItem
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import kotlin.math.roundToInt
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.layout.layout
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.core.formatDuration
import de.arturschwarz.unify.playback.MusicVideo
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.playback.RepeatMode
import de.arturschwarz.unify.playback.Sonos
import de.arturschwarz.unify.playback.VideoPreference
import kotlinx.coroutines.delay

/** The large player: the cover or the music video, the song, its controls, and what plays next. It slides down to close. */
@Composable
fun NowPlayingScreen() {
    val palette = Theme.palette
    var showingQueue by remember { mutableStateOf(false) }
    var fullScreen by remember { mutableStateOf(false) }
    var drag by remember { mutableFloatStateOf(0f) }
    val byDefault = Prefs.bool(Preferences.VIDEO_BY_DEFAULT)
    val showsVideo = VideoPreference(byDefault, Player.current?.source, Player.videoChoice).shows
    val hasVideo = !MusicVideo.failed && (Player.hasMusicVideo || MusicVideo.ready)
    BackHandler { AppModel.setNowPlaying(false) }

    Box(Modifier.fillMaxSize().background(palette.background).clickable(enabled = false) {}) {
        // The cover, blurred and dimmed behind the large player.
        AsyncImage(Player.current?.imageURL, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize().blur(60.dp).alpha(0.6f))
        Box(Modifier.fillMaxSize().background(palette.background.copy(alpha = 0.6f)))
        BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).padding(horizontal = 24.dp)
            .pointerInput(Unit) {
                detectVerticalDragGestures(onDragEnd = {
                    if (drag > 220) AppModel.setNowPlaying(false)
                    drag = 0f
                }) { _, amount -> drag = (drag + amount).coerceAtLeast(0f) }
            }) {
            val width = maxWidth
            val height = maxHeight
            Column(Modifier.fillMaxSize().padding(top = drag.coerceAtMost(400f).dp / 3)) {
                TopBar()
                Spacer(Modifier.weight(0.1f))
                Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                    // One surface shows the video at a time: the full-screen one takes it while it is open.
                    Picture(width, height * 0.45f, showsVideo && hasVideo && !fullScreen) { fullScreen = true }
                }
                Spacer(Modifier.height(12.dp))
                Details()
                Spacer(Modifier.height(8.dp))
                BottomBar(hasVideo, showsVideo, showingQueue, onVideo = { Player.videoChoice = !showsVideo }, onQueue = { showingQueue = !showingQueue })
            }
        }
    }
    if (showingQueue) QueueSheet { showingQueue = false }
    if (fullScreen) FullScreenVideo { fullScreen = false }
}

@Composable
private fun TopBar() {
    var menuShown by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = { AppModel.setNowPlaying(false) }) { Icon(Symbols.KeyboardArrowDown, "Close Now Playing", modifier = Modifier.size(30.dp)) }
        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
            Text("Playing from", style = MaterialTheme.typography.labelSmall, color = Theme.palette.secondary)
            Text(Player.context?.title ?: Player.current?.source?.label ?: "", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Box {
            IconButton(onClick = { menuShown = true }, enabled = Player.current != null) { Icon(Symbols.MoreVert, "More") }
            DropdownMenu(menuShown, { menuShown = false }) {
                Player.current?.let { music ->
                    TrackMenuItems(music) {
                        menuShown = false
                    }
                }
            }
        }
    }
}

/** The video once it can be shown, in its own shape; otherwise the cover. A tap on the video fills the screen with it. */
@OptIn(UnstableApi::class)
@Composable
private fun Picture(width: androidx.compose.ui.unit.Dp, height: androidx.compose.ui.unit.Dp, showsPicture: Boolean, onFullScreen: () -> Unit) {
    val cover = minOf(width, height)
    Box(contentAlignment = Alignment.Center) {
        if (!showsPicture) {
            Box(Modifier.shadow(20.dp, RoundedCornerShape(12.dp))) { Artwork(Player.current?.imageURL, cover, radius = 12.dp) }
        } else {
            Box(Modifier.width(width).aspectRatio(MusicVideo.aspect.toFloat()).shadow(20.dp, RoundedCornerShape(12.dp)).clip(RoundedCornerShape(12.dp))
                .background(Color.Black).clickable(onClick = onFullScreen), contentAlignment = Alignment.Center) {
                VideoSurface()
                if (!MusicVideo.ready) CircularProgressIndicator(color = Color.White)
                IconButton(onClick = onFullScreen, modifier = Modifier.align(Alignment.BottomEnd).padding(10.dp).size(32.dp).clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.55f))) {
                    Icon(Symbols.Fullscreen, "Full Screen Video", tint = Color.White, modifier = Modifier.size(20.dp))
                }
            }
        }
    }
}

/** The music video's frames, drawn by the video engine. */
@OptIn(UnstableApi::class)
@Composable
fun VideoSurface(modifier: Modifier = Modifier) {
    AndroidView(factory = { context ->
        PlayerView(context).apply {
            useController = false
            resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
            setShutterBackgroundColor(android.graphics.Color.BLACK)
            layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            player = MusicVideo.engine
            keepScreenOn = true
        }
    }, onRelease = { it.player = null }, modifier = modifier.fillMaxSize())
}

@Composable
private fun Details() {
    val palette = Theme.palette
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(Player.current?.title ?: "Not playing", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, maxLines = 2,
                    overflow = TextOverflow.Ellipsis)
                NowPlayingSubtitle()
            }
            Player.current?.let { LikeButton(it, 26.dp) }
        }
        PlaybackScrubber()
        TransportControls(1.6f, showsModes = true)
        Player.message?.let { Text(it, color = Color(0xFFFF6B6B), style = MaterialTheme.typography.bodySmall, maxLines = 3) }
    }
}

/** The artists of the song playing, each a link to their page. */
@Composable
fun NowPlayingSubtitle() {
    val music = Player.current ?: return
    val names = music.artistNames
    if (names.isEmpty()) {
        Text(music.source.label, color = Theme.palette.secondary)
        return
    }
    Row {
        names.forEachIndexed { index, name ->
            Text(name + if (index < names.size - 1) ", " else "", color = Theme.palette.ink, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.clickable { AppModel.openArtist(name, music) })
        }
    }
}

/** How many light ticks the phone gives while the handle is dragged from one end of the song to the other. */
private const val SCRUB_TICKS = 60

/**
 * Where the song is, with the time played and the time left; dragging seeks once let go. While the
 * handle is dragged the phone ticks lightly each time it passes one of [SCRUB_TICKS] even steps.
 */
@Composable
fun PlaybackScrubber(onScrubbing: (Boolean) -> Unit = {}) {
    val palette = Theme.palette
    val view = LocalView.current
    var dragging by remember { mutableStateOf<Float?>(null) }
    var lastStep by remember { mutableIntStateOf(-1) }
    val duration = Player.duration.coerceAtLeast(0.0)
    val position = dragging?.toDouble() ?: Player.position
    Column {
        Slider(
            value = position.toFloat().coerceIn(0f, duration.toFloat().coerceAtLeast(0.001f)),
            onValueChange = { value ->
                val step = if (duration > 0) (value / duration.toFloat() * SCRUB_TICKS).toInt() else 0
                if (dragging == null) {
                    lastStep = step
                    onScrubbing(true)
                } else if (step != lastStep) {
                    lastStep = step
                    view.performHapticFeedback(if (Build.VERSION.SDK_INT >= 34) HapticFeedbackConstants.SEGMENT_FREQUENT_TICK
                        else HapticFeedbackConstants.CLOCK_TICK)
                }
                dragging = value
            },
            onValueChangeFinished = {
                dragging?.let { Player.seek(it.toDouble()) }
                dragging = null
                onScrubbing(false)
            },
            valueRange = 0f..duration.toFloat().coerceAtLeast(0.001f),
            enabled = duration > 0,
            colors = SliderDefaults.colors(),
        )
        Row {
            Text(formatDuration((position * 1000).toInt()).ifEmpty { "0:00" }, style = MaterialTheme.typography.labelSmall, color = palette.secondary)
            Spacer(Modifier.weight(1f))
            val left = ((duration - position) * 1000).toInt()
            Text(if (duration > 0) "-" + formatDuration(left).ifEmpty { "0:00" } else "", style = MaterialTheme.typography.labelSmall,
                color = palette.secondary)
        }
    }
}

/** Previous, play or pause, next; with shuffle and repeat on either side. */
@Composable
fun TransportControls(scale: Float, showsModes: Boolean = false) {
    val palette = Theme.palette
    val tint = palette.text
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceEvenly) {
        if (showsModes) {
            IconButton(onClick = Player::toggleShuffle) {
                Icon(Symbols.Shuffle, if (Player.isShuffled) "Shuffle On" else "Shuffle Off", tint = if (Player.isShuffled) palette.ink else tint.copy(alpha = 0.7f))
            }
        }
        IconButton(onClick = Player::previous, modifier = Modifier.size((28 * scale).dp)) {
            Icon(Symbols.SkipPrevious, "Previous", tint = tint, modifier = Modifier.size((22 * scale).dp))
        }
        Box(Modifier.size((44 * scale).dp).clip(CircleShape).background(palette.accent).clickable(onClick = Player::togglePlayPause),
            contentAlignment = Alignment.Center) {
            if (Player.isLoading) CircularProgressIndicator(Modifier.size((22 * scale).dp), color = palette.onAccent, strokeWidth = 2.dp)
            else Icon(if (Player.isPlaying) Symbols.Pause else Symbols.PlayArrow, if (Player.isPlaying) "Pause" else "Play",
                tint = palette.onAccent, modifier = Modifier.size((26 * scale).dp))
        }
        IconButton(onClick = Player::next, enabled = Player.hasNext, modifier = Modifier.size((28 * scale).dp)) {
            Icon(Symbols.SkipNext, "Next", tint = tint.copy(alpha = if (Player.hasNext) 1f else 0.4f), modifier = Modifier.size((22 * scale).dp))
        }
        if (showsModes) {
            IconButton(onClick = Player::cycleRepeat) {
                val mode = Player.repeatMode
                Icon(if (mode == RepeatMode.one) Symbols.RepeatOne else Symbols.Repeat,
                    when (mode) { RepeatMode.off -> "Repeat Off"; RepeatMode.all -> "Repeat All"; RepeatMode.one -> "Repeat One" },
                    tint = if (mode == RepeatMode.off) tint.copy(alpha = 0.7f) else palette.ink)
            }
        }
    }
}

@Composable
private fun BottomBar(hasVideo: Boolean, showsVideo: Boolean, showingQueue: Boolean, onVideo: () -> Unit, onQueue: () -> Unit) {
    val palette = Theme.palette
    Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) { OutputButton() }
        if (hasVideo) {
            IconButton(onClick = onVideo) { Icon(if (showsVideo) Symbols.Image else Symbols.SmartDisplay, if (showsVideo) "Show the Cover" else "Show the Video") }
        }
        IconButton(onClick = onQueue) { Icon(Symbols.QueueMusic, "Up Next", tint = if (showingQueue) palette.ink else palette.text) }
    }
}

/**
 * Shows where the music plays, and chooses it: the phone, headphones, a Cast device or a Sonos room, all in one sheet.
 * Without a Sonos room a tap opens the system's own list right away.
 */
@Composable
private fun OutputButton() {
    val context = LocalContext.current
    val palette = Theme.palette
    val playing = Player.sonosRoom
    // The room playing stays listed while the server cannot be asked.
    val rooms = Sonos.rooms + listOfNotNull(playing?.takeIf { room -> Sonos.rooms.none { it.id == room.id } })
    var choosing by remember { mutableStateOf(false) }
    val name = playing?.name ?: connectedOutput(context) ?: "This phone"
    val tint = if (playing == null) palette.text else palette.ink
    Row(Modifier.clip(CircleShape).clickable(role = Role.Button) { if (rooms.isEmpty()) showOutputSwitcher(context) else choosing = true }
        .heightIn(min = 48.dp).padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(if (playing == null) Symbols.Headphones else Symbols.SpeakerGroup, "Play On", tint = tint)
        Text(name, style = MaterialTheme.typography.labelLarge, color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(start = 8.dp))
    }
    if (choosing && rooms.isNotEmpty()) OutputSheet(rooms, playing) { choosing = false }
}

/** Every place the music can play. Cast devices are in the system's list, which the second row opens. */
@kotlin.OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun OutputSheet(rooms: List<SonosRoom>, playing: SonosRoom?, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val state = rememberModalBottomSheetState()
    val connected = connectedOutput(context)
    fun choose(action: () -> Unit) {
        action()
        scope.launch { state.hide() }.invokeOnCompletion { onDismiss() }
    }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = state) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
            Text("Play on", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(start = 24.dp, end = 24.dp, bottom = 8.dp))
            OutputRow(connected ?: "This phone", if (connected == null) Symbols.Smartphone else Symbols.Headphones, playing == null) {
                choose { Player.playOn(null) }
            }
            OutputRow("Headphones & other devices", Symbols.Headphones, chosen = null) {
                // What is chosen there is an output of the phone.
                choose {
                    Player.playOn(null)
                    showOutputSwitcher(context)
                }
            }
            Text("Sonos", style = MaterialTheme.typography.titleSmall, color = Theme.palette.secondary,
                modifier = Modifier.padding(start = 24.dp, end = 24.dp, top = 12.dp, bottom = 4.dp))
            for (room in rooms) OutputRow(room.name, Symbols.SpeakerGroup, room.id == playing?.id) { choose { Player.playOn(room) } }
        }
    }
}

/** One place to play; [chosen] is null for a row that only leads on. */
@Composable
private fun OutputRow(name: String, icon: ImageVector, chosen: Boolean?, onClick: () -> Unit) {
    val palette = Theme.palette
    ListItem(
        headlineContent = { Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis, color = if (chosen == true) palette.ink else palette.text) },
        leadingContent = { Icon(icon, null, tint = if (chosen == true) palette.ink else palette.text) },
        trailingContent = if (chosen == true) { { Icon(Symbols.Check, null, tint = palette.ink) } } else null,
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = if (chosen == null) Modifier.clickable(onClick = onClick) else Modifier.selectable(chosen, role = Role.RadioButton, onClick = onClick),
    )
}

/** The headphones or speaker connected to the phone that its music goes to, if any; Android tells from version 13. */
@Composable
private fun connectedOutput(context: Context): String? {
    fun now(): String? {
        if (Build.VERSION.SDK_INT < 33) return null
        val music = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build()
        return context.getSystemService(AudioManager::class.java).getAudioDevicesForAttributes(music).firstNotNullOfOrNull {
            when (it.type) {
                // A plug has no name of its own.
                AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Headphones"
                in CONNECTED_OUTPUTS -> it.productName?.toString()?.ifBlank { null }
                else -> null
            }
        }
    }
    var name by remember { mutableStateOf(now()) }
    DisposableEffect(context) {
        val audio = context.getSystemService(AudioManager::class.java)
        val changes = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<AudioDeviceInfo>) { name = now() }
            override fun onAudioDevicesRemoved(removed: Array<AudioDeviceInfo>) { name = now() }
        }
        audio.registerAudioDeviceCallback(changes, null)
        onDispose { audio.unregisterAudioDeviceCallback(changes) }
    }
    // Another of the connected ones may have been chosen in the system's list, which was in front.
    val focused = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(focused) {
        name = now()
        delay(1000)
        name = now()
    }
    return name
}

private val CONNECTED_OUTPUTS = setOf(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLE_SPEAKER,
    AudioDeviceInfo.TYPE_HEARING_AID, AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE)

/** The system's choice of where the sound plays: the phone, headphones, a speaker or a Cast device. */
fun showOutputSwitcher(context: Context) {
    if (Build.VERSION.SDK_INT >= 34 && runCatching { MediaRouter2.getInstance(context).showSystemOutputSwitcher() }.getOrDefault(false)) return
    val intent = Intent("com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG").setPackage("com.android.systemui")
        .putExtra("package_name", context.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    runCatching { context.sendBroadcast(intent) }
}

/** How high a song with two lines is in the list. */
private val QUEUE_ROW = 72.dp

/**
 * Up Next, in a bottom sheet over the large player: the songs already played greyed out above the
 * current one, which the list opens with in its middle, and those to come. A tap plays a song.
 */
@kotlin.OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun QueueSheet(onDismiss: () -> Unit) {
    val palette = Theme.palette
    val current = Player.index
    val sheet = rememberModalBottomSheetState()
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheet) {
        Text("Up Next", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(start = 24.dp, end = 24.dp, bottom = 8.dp))
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val half = LocalWindowInfo.current.containerSize.height / 2f
            val state = with(LocalDensity.current) {
                val above = ((constraints.maxHeight - half - QUEUE_ROW.toPx()) / 2).coerceAtLeast(0f)
                rememberLazyListState((current ?: 0).coerceAtLeast(0), -above.roundToInt())
            }
            fun middle(row: Int) = -((state.layoutInfo.viewportSize.height - row) / 2).coerceAtLeast(0)
            fun row() = state.layoutInfo.visibleItemsInfo.firstOrNull()?.size ?: 0
            var shown by remember { mutableStateOf(current) }
            // The room for the list changes a little as the sheet slides in: the song stays in its middle until it is there.
            LaunchedEffect(state) {
                snapshotFlow { middle(row()) to (sheet.isVisible && sheet.currentValue == sheet.targetValue) }.transformWhile { (offset, open) ->
                    emit(offset)
                    !open
                }.collect { offset -> shown?.let { state.scrollToItem(it, offset) } }
            }
            LaunchedEffect(current) {
                if (current == null || current == shown) return@LaunchedEffect
                shown = current
                state.animateScrollToItem(current, middle(row()))
            }
            LazyColumn(state = state, contentPadding = PaddingValues(bottom = 24.dp), modifier = Modifier.layout { measurable, constraints ->
                // Only as high as is on the screen: the sheet opens half way, its lower half below the edge.
                val below = runCatching { sheet.requireOffset() }.getOrDefault(half).coerceIn(0f, half).roundToInt()
                val list = measurable.measure(constraints.copy(minHeight = 0, maxHeight = (constraints.maxHeight - below).coerceAtLeast(0)))
                layout(list.width, constraints.maxHeight) { list.place(0, 0) }
            }) {
                itemsIndexed(Player.queue, key = { index, music -> "$index:${music.id}" }) { position, music ->
                    val played = current != null && position < current
                    ListItem(
                        headlineContent = {
                            Text(music.title, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                fontWeight = if (position == current) FontWeight.SemiBold else FontWeight.Normal,
                                color = if (position == current) palette.ink else palette.text)
                        },
                        supportingContent = { Text(music.subtitle, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        leadingContent = { Artwork(music.imageURL, 44.dp) },
                        trailingContent = if (position == current) { { Icon(Symbols.GraphicEq, null, tint = palette.ink) } } else null,
                        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                        modifier = Modifier.alpha(if (played) 0.45f else 1f).clickable { Player.jump(position) },
                    )
                }
            }
        }
    }
}

private fun Context.activity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.activity()
    else -> null
}

/** The music video over the whole screen, turned sideways. A tap shows the controls, which fade out again after a few seconds. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FullScreenVideo(onClose: () -> Unit) {
    val context = LocalContext.current
    var controlsShown by remember { mutableStateOf(true) }
    var touches by remember { mutableStateOf(0) }
    BackHandler(onBack = onClose)
    DisposableEffect(Unit) {
        val activity = context.activity()
        val window = activity?.window
        activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        val insets = window?.let { WindowCompat.getInsetsController(it, it.decorView) }
        insets?.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        insets?.hide(WindowInsetsCompat.Type.systemBars())
        onDispose {
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            insets?.show(WindowInsetsCompat.Type.systemBars())
        }
    }
    var scrubbing by remember { mutableStateOf(false) }
    // The controls fade out a few seconds after the last touch, but never while the seek bar is dragged.
    LaunchedEffect(controlsShown, touches, scrubbing) {
        if (controlsShown && !scrubbing) {
            delay(3000)
            controlsShown = false
        }
    }
    Box(Modifier.fillMaxSize().background(Color.Black).clickable {
        controlsShown = !controlsShown
        touches++
    }) {
        VideoSurface()
        AnimatedVisibility(controlsShown, enter = fadeIn(), exit = fadeOut()) {
            Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.5f), Color.Transparent, Color.Transparent,
                Color.Black.copy(alpha = 0.6f))))) {
                Column(Modifier.fillMaxSize().padding(16.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = onClose, modifier = Modifier.clip(CircleShape).background(Color.Black.copy(alpha = 0.4f))) {
                            Icon(Symbols.Close, "Close", tint = Color.White)
                        }
                        Column(Modifier.padding(start = 12.dp)) {
                            Text(Player.current?.title ?: "", color = Color.White, fontWeight = FontWeight.SemiBold, maxLines = 1)
                            Text(Player.current?.subtitle ?: "", color = Color.White.copy(alpha = 0.7f), maxLines = 1)
                        }
                    }
                    Spacer(Modifier.weight(1f))
                    // The controls in the app's own colours, as in the large player: always the dark scheme over the video.
                    CompositionLocalProvider(LocalPalette provides DarkPalette) {
                        MaterialTheme(colorScheme = DarkPalette.scheme) {
                            CompositionLocalProvider(LocalContentColor provides DarkPalette.text) {
                                PlaybackScrubber(onScrubbing = { scrubbing = it })
                                TransportControls(1.3f)
                            }
                        }
                    }
                }
            }
        }
    }
}
