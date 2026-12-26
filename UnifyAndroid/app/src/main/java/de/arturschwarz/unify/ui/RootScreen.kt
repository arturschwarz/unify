package de.arturschwarz.unify.ui

import android.content.Intent
import androidx.activity.BackEventCompat
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedContentTransitionScope
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FastOutLinearInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.SeekableTransitionState
import androidx.compose.animation.core.animateDp
import androidx.compose.animation.core.rememberTransition
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.tween
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import de.arturschwarz.unify.MainActivity
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.playback.MusicVideo
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.playback.VideoPreference
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

enum class Tab { home, library }

/** The height the floating mini player takes over the bottom of a page, or nothing while no song is loaded. */
val LocalMiniPlayerHeight = compositionLocalOf { 0.dp }

/**
 * The room below a scrolling page's last row: the mini player floats over the page, so each list ends
 * this far above the tab bar, with the same gap above the mini player on every page.
 */
@Composable
fun bottomSpace(): Dp = LocalMiniPlayerHeight.current + 16.dp

/** A page inside a tab: its top bar keeps clear of the status bar, and the tab bar keeps clear of the navigation bar. */
val PageInsets = WindowInsets(0, 0, 0, 0)

/**
 * Home and the Library in tabs, each with its own stack of pages, and the mini player floating over
 * them. Search and every page opened anywhere through the model (an artist's name, an account button)
 * are pushed on the tab shown; the large player slides up over everything.
 */
@Composable
fun RootScreen() {
    var tab by rememberSaveable { mutableStateOf(Tab.home) }
    val stacks = remember { Tab.entries.associateWith { mutableStateListOf<Page>() } }
    val states = rememberSaveableStateHolder()
    val stack: SnapshotStateList<Page> = stacks.getValue(tab)
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    var miniPlayerHeight by remember { mutableStateOf(0.dp) }
    val destination = Destination(tab, stack.size, stack.lastOrNull())
    val navigation = remember { SeekableTransitionState(destination) }
    // The side a back gesture started from: the page leaving moves away from it.
    var backEdge by remember { mutableIntStateOf(BackEventCompat.EDGE_LEFT) }

    // Follows a page the model opened: Home is a tab, every other page is pushed on the tab shown.
    LaunchedEffect(AppModel.openings) {
        if (AppModel.openings == 0) return@LaunchedEffect
        when (val item = AppModel.selection) {
            Page.Home -> {
                tab = Tab.home
                stacks.getValue(Tab.home).clear()
            }
            else -> {
                val current = stacks.getValue(tab)
                if (current.lastOrNull() != item) {
                    // Settings open at their top, where an update shows, not where they were last left.
                    if (item == Page.Settings) states.removeState(Destination(tab, current.size + 1, item).key)
                    current.add(item)
                }
            }
        }
    }

    // The model's snackbars, one after another.
    val snackbars = remember { SnackbarHostState() }
    LaunchedEffect(AppModel.snack) {
        val snack = AppModel.snack ?: return@LaunchedEffect
        snackbars.currentSnackbarData?.dismiss()
        snackbars.showSnackbar(snack.message)
        if (AppModel.snack == snack) AppModel.snack = null
    }

    // Each change of page animates there; a back gesture has already brought the transition along.
    LaunchedEffect(destination) { navigation.animateTo(destination) }

    // Predictive back: while the gesture lasts the page follows it, shrinking towards the side it came
    // from and showing the page below; letting go finishes the way back, or returns if it was cancelled.
    PredictiveBackHandler(enabled = stack.isNotEmpty() && !AppModel.nowPlayingShown) { events ->
        val previous = Destination(tab, stack.size - 1, stack.getOrNull(stack.size - 2))
        backEdge = BackEventCompat.EDGE_LEFT
        try {
            events.collect { event ->
                backEdge = event.swipeEdge
                navigation.seekTo(event.progress, previous)
            }
            if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex)
        } catch (cancelled: CancellationException) {
            scope.launch { navigation.animateTo(navigation.currentState) }
            throw cancelled
        }
    }

    VideoLoader()
    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface)) {
        Scaffold(
            // Each page places itself below the status bar; the tab bar keeps clear of the navigation bar.
            contentWindowInsets = PageInsets,
            bottomBar = {
                NavigationBar {
                    for ((item, icons, label) in listOf(Triple(Tab.home, Symbols.HomeFilled to Symbols.Home, "Home"),
                        Triple(Tab.library, Symbols.LibraryMusicFilled to Symbols.LibraryMusic, "Library"))) {
                        val selected = tab == item
                        NavigationBarItem(
                            selected = selected,
                            onClick = {
                                // Choosing the tab shown again goes back to its first page.
                                if (selected) stacks.getValue(item).clear() else tab = item
                            },
                            icon = { Icon(if (selected) icons.first else icons.second, null) },
                            label = { Text(label) },
                        )
                    }
                }
            },
        ) { padding ->
            Box(Modifier.padding(padding).fillMaxSize()) {
                val inset = if (Player.current != null) miniPlayerHeight else 0.dp
                val shift = with(density) { 30.dp.roundToPx() }
                val transition = rememberTransition(navigation, label = "navigation")
                CompositionLocalProvider(LocalMiniPlayerHeight provides inset) {
                    transition.AnimatedContent(
                        transitionSpec = { navigationTransition(initialState, targetState, shift, backEdge) },
                        contentKey = { it.key },
                    ) { shown ->
                        // The page leaving by back rounds its corners as it shrinks, as a card would.
                        val backward = transition.targetState.depth < transition.currentState.depth &&
                            transition.targetState.tab == transition.currentState.tab
                        val corner by this.transition.animateDp(label = "corner") { state ->
                            if (state == EnterExitState.PostExit && backward) 28.dp else 0.dp
                        }
                        Box(Modifier.fillMaxSize()
                            .graphicsLayer {
                                shape = RoundedCornerShape(corner)
                                clip = corner > 0.dp
                            }
                            .background(MaterialTheme.colorScheme.surface)) {
                            states.SaveableStateProvider(shown.key) {
                                when (val page = shown.page) {
                                    null -> when (shown.tab) {
                                        Tab.home -> HomeScreen()
                                        Tab.library -> LibraryScreen()
                                    }
                                    else -> PageScreen(page, onBack = { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) })
                                }
                            }
                        }
                    }
                }
                // The mini player floats over the page, with nothing behind it but the page itself.
                if (Player.current != null) {
                    MiniPlayer(Modifier.align(Alignment.BottomCenter).onSizeChanged { miniPlayerHeight = with(density) { it.height.toDp() } })
                }
                SnackbarHost(snackbars, Modifier.align(Alignment.BottomCenter).padding(bottom = inset))
            }
        }

        AnimatedVisibility(AppModel.nowPlayingShown, enter = slideInVertically(tween(300)) { it }, exit = slideOutVertically(tween(300)) { it }) {
            NowPlayingScreen()
        }
        if (AppModel.onboarding) OnboardingScreen()
    }
    ModelPresentations()
}

/** A place in the app: a tab, how deep into its stack, and the page there (none for the tab's first page). */
private data class Destination(val tab: Tab, val depth: Int, val page: Page?) {
    val key: String get() = "${tab.name}/$depth/${page?.identity ?: "root"}"
}

/** Material 3's emphasized easing curves. */
private val Emphasized = CubicBezierEasing(0.2f, 0f, 0f, 1f)
private val EmphasizedDecelerate = CubicBezierEasing(0.05f, 0.7f, 0.1f, 1f)
private val EmphasizedAccelerate = CubicBezierEasing(0.3f, 0f, 0.8f, 0.15f)

/**
 * The Material 3 motion between pages: a shared axis sideways into a page, the predictive back
 * transition out of it (the page shrinks and moves away from the edge the gesture began at, over the
 * page below, and fades as it is let go), and fade through between the tabs.
 */
private fun AnimatedContentTransitionScope<Destination>.navigationTransition(from: Destination, to: Destination, shift: Int,
    backEdge: Int): ContentTransform = when {
    from.tab != to.tab ->
        (fadeIn(tween(210, delayMillis = 90, easing = LinearOutSlowInEasing)) + scaleIn(tween(210, delayMillis = 90, easing = Emphasized), 0.92f))
            .togetherWith(fadeOut(tween(90, easing = FastOutLinearInEasing)))
    to.depth > from.depth ->
        (slideInHorizontally(tween(400, easing = Emphasized)) { shift } + fadeIn(tween(210, delayMillis = 90, easing = LinearOutSlowInEasing)))
            .togetherWith(slideOutHorizontally(tween(400, easing = Emphasized)) { -shift } + fadeOut(tween(90, easing = FastOutLinearInEasing)))
    to.depth < from.depth -> {
        val away = if (backEdge == BackEventCompat.EDGE_RIGHT) -1 else 1
        (slideInHorizontally(tween(350, easing = EmphasizedDecelerate)) { -shift } + fadeIn(tween(350, easing = LinearOutSlowInEasing), 0.6f))
            .togetherWith(scaleOut(tween(350, easing = LinearEasing), 0.9f) +
                slideOutHorizontally(tween(350, easing = EmphasizedAccelerate)) { away * shift * 2 } +
                fadeOut(tween(110, delayMillis = 240, easing = LinearEasing)))
            .apply { targetContentZIndex = -1f }
    }
    else -> fadeIn(tween(200)).togetherWith(fadeOut(tween(200)))
}.using(null)

/** A page pushed on a tab's stack. */
@Composable
fun PageScreen(page: Page, onBack: () -> Unit) {
    when (page) {
        Page.Settings -> SettingsScreen(onBack)
        Page.Accounts -> AccountsScreen(onBack)
        Page.Equalizer -> EqualizerScreen(onBack)
        is Page.Artist -> ArtistScreen(page.artist, onBack)
        Page.Search -> SearchScreen(onBack)
        Page.Home -> {}
        else -> CollectionScreen(page, onBack)
    }
}

/** Keeps the music video loaded while it is wanted: by default for YouTube Music, or while the large player shows it. */
@Composable
private fun VideoLoader() {
    val byDefault = remember { mutableStateOf(Prefs.bool(Preferences.VIDEO_BY_DEFAULT)) }
    LaunchedEffect(AppModel.nowPlayingShown) { byDefault.value = Prefs.bool(Preferences.VIDEO_BY_DEFAULT) }
    val preference = VideoPreference(byDefault.value, Player.current?.source, Player.videoChoice)
    val wanted = if (preference.loads(AppModel.nowPlayingShown)) Player.videoID else null
    LaunchedEffect(wanted) { MusicVideo.follow(wanted) { MainActivity.visible } }
}

/** The song playing, floating above the tabs: a tap opens the large player. */
@Composable
private fun MiniPlayer(modifier: Modifier = Modifier) {
    val palette = Theme.palette
    val current = Player.current ?: return
    Surface(
        onClick = { AppModel.setNowPlaying(true) },
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        shape = MaterialTheme.shapes.large,
        shadowElevation = 6.dp,
        modifier = modifier.padding(horizontal = 10.dp, vertical = 6.dp).fillMaxWidth(),
    ) {
        Box {
            Row(Modifier.padding(start = 8.dp, end = 6.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Artwork(current.imageURL, 44.dp)
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text(current.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
                    val message = Player.message
                    Text(message ?: listOf(current.subtitle, current.source.label).filter { it.isNotEmpty() }.joinToString(" · "),
                        color = if (message == null) palette.secondary else MaterialTheme.colorScheme.error, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                }
                IconButton(onClick = Player::togglePlayPause) {
                    if (Player.isLoading) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                    else Icon(if (Player.isPlaying) Symbols.Pause else Symbols.PlayArrow, if (Player.isPlaying) "Pause" else "Play",
                        modifier = Modifier.size(30.dp))
                }
                IconButton(onClick = Player::next, enabled = Player.hasNext) { Icon(Symbols.SkipNext, "Next") }
            }
            // How far the song has played, as a thin line in the primary colour along the bottom.
            val fraction = if (Player.duration > 0) (Player.position / Player.duration).toFloat().coerceIn(0f, 1f) else 0f
            Box(Modifier.align(Alignment.BottomStart).padding(horizontal = 12.dp).fillMaxWidth(fraction).height(2.dp).background(palette.ink))
        }
    }
}

/** The model's dialogs and sheets, the file choosers it asks for, and its notices. */
@Composable
private fun ModelPresentations() {
    val context = LocalContext.current
    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val files = uris.mapNotNull { uri ->
            val name = uri.lastPathSegment?.substringAfterLast("/") ?: "Playlist.csv"
            runCatching { context.contentResolver.openInputStream(uri)?.use { it.readBytes() } }.getOrNull()?.let { name to it }
        }
        if (files.isNotEmpty()) AppModel.importPlaylists(files)
    }
    LaunchedEffect(AppModel.importingPlaylist) {
        if (AppModel.importingPlaylist) {
            AppModel.importingPlaylist = false
            importer.launch(arrayOf("text/csv", "text/comma-separated-values", "text/plain", "application/csv"))
        }
    }

    AppModel.notice?.let { notice ->
        AlertDialog(onDismissRequest = { AppModel.notice = null }, title = { Text(notice.title) }, text = { Text(notice.message) },
            confirmButton = { TextButton(onClick = { AppModel.notice = null }) { Text("OK") } })
    }
    if (AppModel.creatingPlaylist) {
        NameDialog("New Playlist", "", "Create", onDismiss = { AppModel.creatingPlaylist = false }) { name ->
            AppModel.creatingPlaylist = false
            AppModel.createLocalPlaylist(name)
        }
    }
    AppModel.playlistToRename?.let { playlist ->
        NameDialog("Rename Playlist", AppModel.local.playlist(playlist.id)?.name ?: playlist.title, "Rename",
            onDismiss = { AppModel.playlistToRename = null }) { name ->
            AppModel.playlistToRename = null
            AppModel.renameLocalPlaylist(playlist.id, name)
        }
    }
    AppModel.playlistToRemove?.let { playlist ->
        Confirmation("Delete “${playlist.title}”?", "The playlist is deleted from this phone. Its songs stay where they are.", "Delete Playlist",
            onDismiss = { AppModel.playlistToRemove = null }) {
            AppModel.playlistToRemove = null
            AppModel.removeLocalPlaylist(playlist.id)
        }
    }
    AppModel.localFolderToRemove?.let { folder ->
        Confirmation("Remove “${folder.title}” from Unify?", "Its songs leave Unify and your playlists. The files stay on this phone.", "Remove Folder",
            onDismiss = { AppModel.localFolderToRemove = null }) {
            AppModel.localFolderToRemove = null
            AppModel.removeLocalFolder(folder.id)
        }
    }
    AppModel.localFilesToRemove?.let { files ->
        val title = if (files.size == 1) "Remove “${files[0].title}” from Unify?" else "Remove ${files.size} songs from Unify?"
        Confirmation(title, "They leave Unify and your playlists. The files stay on this phone.", "Remove",
            onDismiss = { AppModel.localFilesToRemove = null }) {
            AppModel.localFilesToRemove = null
            AppModel.removeLocalFiles(files)
        }
    }
    AppModel.addingToPlaylist?.let { addition -> AddToPlaylistSheet(addition) { AppModel.addingToPlaylist = null } }
}

@Composable
fun NameDialog(title: String, initial: String, action: String, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var name by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { OutlinedTextField(name, { name = it }, label = { Text("Playlist Name") }, singleLine = true) },
        confirmButton = { TextButton(onClick = { onDone(name) }) { Text(action) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
fun Confirmation(title: String, message: String, action: String, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(message) },
        confirmButton = { TextButton(onClick = onConfirm) { Text(action, color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

/** Shares a local playlist as a CSV file in Melo's format. */
fun exportPlaylist(context: android.content.Context, id: String) {
    val (name, fileName, text) = AppModel.playlistCsv(id) ?: return
    val folder = File(context.cacheDir, "exports").apply { mkdirs() }
    val file = File(folder, fileName)
    file.writeText(text)
    val uri = FileProvider.getUriForFile(context, "de.arturschwarz.unify.files", file)
    val send = Intent(Intent.ACTION_SEND).setType("text/csv").putExtra(Intent.EXTRA_STREAM, uri).putExtra(Intent.EXTRA_TITLE, name)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, "Export “$name”"))
}
